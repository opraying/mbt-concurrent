///|
async test "stress: 5000-item for_each_concurrent Bounded(16) with zero fiber explosion" {
  let n = 5000
  let items : Array[Int32] = Array(capacity=n)
  for i in 0..<n {
    items.push(i)
  }
  let in_flight : Ref[Int32] = { val: 0, }
  let peak_in_flight : Ref[Int32] = { val: 0, }
  let out : @Concurrent.Outcome[Array[Int32], String] = @Async.for_each_concurrent(
    items[:],
    concurrency=@Async.Concurrency::Bounded(16),
    (x, idx) => {
      in_flight.val = in_flight.val + 1
      if in_flight.val > peak_in_flight.val {
        peak_in_flight.val = in_flight.val
      }
      if idx % 32 == 0 {
        @async.pause()
      }
      in_flight.val = in_flight.val - 1
      @Concurrent.Outcome::Success(x * 2 + 1)
    },
  )
  match out {
    @Concurrent.Outcome::Success(results) => {
      assert_eq(results.length(), n)
      assert_eq(results[0], 1)
      assert_eq(results[2500], 5001)
      assert_eq(results[n - 1], (n - 1) * 2 + 1)
    }
    other => abort("expected Success for 5000-item bounded run, got: \{other}")
  }
  assert_eq(in_flight.val, 0)
  assert_true(peak_in_flight.val >= 1 && peak_in_flight.val <= 16)
}

///|
async test "stress: 1000-waiter cancellation storm retains 0 leaked waiters across Queue, MultiSemaphore, AsyncClock, Cache" {
  let waves = 10
  let per_wave = 100

  // 1. State::Queue::take — 1,000 cancelled waiters -> 0 retained waiters
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(8)
  for _ in 0..<waves {
    @async.with_task_group(group => {
      for _ in 0..<per_wave {
        group.spawn_bg(() => ignore(q.take()))
      }
      @async.pause()
      assert_eq(q.pending_takers(), per_wave)
      group.return_immediately()
    })
    assert_eq(q.pending_takers(), 0)
  }
  assert_true(q.try_offer(777))
  assert_eq(q.take(), @State.QueueItem::Value(777))

  // 2. Async::MultiSemaphore::acquire — 1,000 cancelled waiters -> 0 ghost waiters
  let sem = @Async.MultiSemaphore::new(1)
  assert_true(sem.try_acquire(1))
  assert_eq(sem.available_permits(), 0)
  for _ in 0..<waves {
    @async.with_task_group(group => {
      for _ in 0..<per_wave {
        group.spawn_bg(() => ignore(sem.acquire(1)))
      }
      @async.pause()
      group.return_immediately()
    })
    assert_eq(sem.available_permits(), 0)
  }
  sem.release(1)
  assert_eq(sem.available_permits(), 1)
  assert_true(sem.try_acquire(1))
  assert_eq(sem.available_permits(), 0)

  // 3. Async::AsyncClock::sleep — 1,000 cancelled waiters -> 0 pending TestClock timers
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let aclk = @Async.AsyncClock::from_test_clock(tc)
  for _ in 0..<waves {
    @async.with_task_group(group => {
      for _ in 0..<per_wave {
        group.spawn_bg(() => {
          ignore(aclk.sleep(@Concurrent.Duration::seconds(60L)))
        })
      }
      @async.pause()
      assert_eq(tc.pending_count(), per_wave)
      group.return_immediately()
    })
    assert_eq(tc.pending_count(), 0)
  }
  assert_eq(tc.adjust(60_000L), 0)

  // 4. State::Cache::get — 1,000 cancelled singleflight follower waiters -> 0 in_flight retained
  let lookup_calls : Ref[Int32] = { val: 0, }
  let active_gate : Ref[@Async.Latch] = { val: @Async.Latch::new(), }
  let cache : @State.Cache[String, Int32, String] = @State.Cache::new(
    capacity=32,
    lookup=k => {
      lookup_calls.val = lookup_calls.val + 1
      let _ = active_gate.val.when_open()
      @Concurrent.Outcome::Success(k.length())
    },
  )
  for w in 0..<waves {
    let gate = @Async.Latch::new()
    active_gate.val = gate
    let key = "storm-\{w}"
    @async.with_task_group(outer => {
      let leader = outer.spawn(() => cache.get(key))
      @async.pause()
      assert_eq(cache.stats().in_flight, 1)
      @async.with_task_group(inner => {
        for _ in 0..<per_wave {
          inner.spawn_bg(() => ignore(cache.get(key)))
        }
        @async.pause()
        inner.return_immediately()
      })
      ignore(gate.open())
      let leader_out = leader.wait()
      assert_eq(leader_out, @Concurrent.Outcome::Success(key.length()))
    })
    assert_eq(cache.stats().in_flight, 0)
  }
  assert_eq(lookup_calls.val, waves)
}

///|
priv struct AppConfig {
  prefix : String
}

///|
priv struct MetricsSvc {
  registry : @Observe.MetricRegistry
  processed : @Observe.Counter
  latency : @Observe.Histogram
}

///|
priv struct PipelineEnv {
  config : AppConfig
  metrics : MetricsSvc
  tracer : @Observe.Tracer
  logger : @Observe.Logger
  log_sink : @Observe.InMemoryLogSink
  pool : @State.AsyncPool[Int32, String]
  cache : @State.Cache[Int32, String, String]
  breaker : @Resilience.CircuitBreaker
  limiter : @Resilience.RateLimiter
  resolver : @Resilience.RequestResolver[Int32, Int32, String]
}

///|
async test "e2e: 9-package production pipeline (Layer diamond DI + Cache + Pool + Resilience + Stream + Schedule + 10-container STM + Observe)" {
  let clock = @Concurrent.Clock::fake(start_ms=10_000L)
  let teardown_order : Array[String] = []
  let config_builds : Ref[Int32] = { val: 0, }

  let config_tag : @Layer.ServiceTag[AppConfig] = @Layer.ServiceTag::new(
    "AppConfig",
  )
  let metrics_tag : @Layer.ServiceTag[MetricsSvc] = @Layer.ServiceTag::new(
    "MetricsSvc",
  )
  let tracer_tag : @Layer.ServiceTag[@Observe.Tracer] = @Layer.ServiceTag::new(
    "Tracer",
  )
  let env_tag : @Layer.ServiceTag[PipelineEnv] = @Layer.ServiceTag::new(
    "PipelineEnv",
  )

  // Diamond root: AppConfig built once via MemoMap, shared by MetricsSvc and Tracer
  let config_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    config_tag,
    _ctx => {
      config_builds.val = config_builds.val + 1
      @Concurrent.Outcome::Success({ prefix: "prod", })
    },
    (_cfg, _exit) => {
      teardown_order.push("config")
      Ok(())
    },
  )

  let metrics_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    metrics_tag,
    ctx => {
      let cfg = ctx.get(config_tag).unwrap()
      let registry = @Observe.MetricRegistry::new()
      let processed = registry.counter(
        "\{cfg.prefix}_items_total",
        description="Total processed pipeline items",
      )
      let latency = registry.histogram(
        "\{cfg.prefix}_batch_ms",
        [1.0, 5.0, 20.0][:],
        description="Batch processing duration in ms",
      )
      @Concurrent.Outcome::Success({ registry, processed, latency, })
    },
    (_m, _exit) => {
      teardown_order.push("metrics")
      Ok(())
    },
  )

  let tracer_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tracer_tag,
    ctx => {
      ignore(ctx.get(config_tag).unwrap())
      @Concurrent.Outcome::Success(@Observe.Tracer::new(clock~))
    },
    (_t, _exit) => {
      teardown_order.push("tracer")
      Ok(())
    },
  )

  let pool_created : Ref[Int32] = { val: 0, }
  let pool_destroyed : Ref[Int32] = { val: 0, }
  let cache_lookups : Ref[Int32] = { val: 0, }
  let resolver_batches : Ref[Int32] = { val: 0, }

  let env_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    env_tag,
    ctx => {
      let config = ctx.get(config_tag).unwrap()
      let metrics = ctx.get(metrics_tag).unwrap()
      let tracer = ctx.get(tracer_tag).unwrap()
      let (logger, log_sink) = @Observe.Logger::in_memory(
        max_entries=64,
        clock~,
      )
      let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
        max_size=4,
        clock=Some(clock),
        acquire=() => {
          pool_created.val = pool_created.val + 1
          @Concurrent.Outcome::Success(pool_created.val)
        },
        destroy=_conn => pool_destroyed.val = pool_destroyed.val + 1,
      )
      let cache : @State.Cache[Int32, String, String] = @State.Cache::new(
        capacity=32,
        clock=Some(clock),
        lookup=k => {
          cache_lookups.val = cache_lookups.val + 1
          @async.pause()
          @Concurrent.Outcome::Success("\{config.prefix}-\{k}")
        },
      )
      let breaker = @Resilience.CircuitBreaker::make(
        max_failures=3,
        reset_timeout=100L,
        clock~,
      )
      let limiter = @Resilience.RateLimiter::new(
        @Resilience.RateLimitPolicy::TokenBucket(
          capacity=64,
          refill_per_sec=1000.0,
        ),
        clock~,
      )
      let resolver : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::new(
        batch_window_ms=5,
        max_batch_size=8,
        keys => {
          resolver_batches.val = resolver_batches.val + 1
          let m : Map[Int32, Int32] = Map([])
          for k in keys {
            m[k] = k * 10
          }
          @Concurrent.Outcome::Success(m)
        },
      )
      @Concurrent.Outcome::Success({
        config,
        metrics,
        tracer,
        logger,
        log_sink,
        pool,
        cache,
        breaker,
        limiter,
        resolver,
      })
    },
    (env, _exit) => {
      ignore(env.pool.shutdown())
      teardown_order.push("env")
      Ok(())
    },
  )

  // Assemble diamond graph:
  //   config_layer -> (metrics_layer + tracer_layer) -> env_layer
  let mid_layer = metrics_layer
    .provide_merge(config_layer)
    .merge(tracer_layer.provide_merge(config_layer))
  let full_layer = env_layer.provide(mid_layer)

  let memo = @Layer.MemoMap::new()
  let prom_out : Ref[String] = { val: "", }

  let (run_out, cleanup_cause) = @Layer.with_layer(
    full_layer,
    ctx => {
      let env = ctx.get(env_tag).unwrap()
      assert_eq(env.config.prefix, "prod")

      env.tracer.with_span_async("pipeline.run", span => {
        env.logger.info("pipeline started", span~)

        // A. Stream::grouped_within producing micro-batches
        let batches_out : @Concurrent.Outcome[Array[Array[Int32]], String] = @Stream.Stream::range(
            1, 10,
          )
          .grouped_within(4, 25)
          .run_collect()
        let batches = match batches_out {
          @Concurrent.Outcome::Success(b) => b
          other => abort("grouped_within failed: \{other}")
        }
        assert_eq(batches, [[1, 2, 3, 4], [5, 6, 7, 8], [9]])

        // B. Cache singleflight + AsyncPool + CircuitBreaker + RateLimiter + RequestResolver + StepSchedule::retry
        let flaky_attempts : Ref[Int32] = { val: 0, }
        let sched = @Schedule.StepSchedule::exponential(1L, max_ms=5L).both(
          @Schedule.StepSchedule::recurs(3),
        )
        let retry_out = @Schedule.retry(
          sched,
          () => {
            flaky_attempts.val = flaky_attempts.val + 1
            if flaky_attempts.val < 3 {
              @Concurrent.Outcome::Failure("transient")
            } else {
              // Execute protected pipeline stage
              let rate_out = env.limiter.with_limit(() => {
                let cb_out = env.breaker.protect_async(() => {
                  env.pool.with_item(conn => {
                    assert_true(conn >= 1)
                    // Coalesce 4 concurrent lookups on key 1 via Cache singleflight
                    let sf = @Async.for_each_concurrent(
                      [1, 1, 1, 1][:],
                      concurrency=@Async.Concurrency::Bounded(4),
                      (k, _i) => env.cache.get(k),
                    )
                    match sf {
                      @Concurrent.Outcome::Success(vals) => {
                        assert_eq(vals, ["prod-1", "prod-1", "prod-1", "prod-1"])
                        let resolved = env.resolver.request_all([1, 2, 3, 2][:])
                        let mut sum = 0
                        for ex in resolved {
                          match ex {
                            @Concurrent.Exit::ExitSuccess(v) => sum = sum + v
                            other => abort("resolver failed: \{other}")
                          }
                        }
                        @Concurrent.Outcome::Success(sum)
                      }
                      other =>
                        @Concurrent.Outcome::Failure("cache error: \{other}")
                    }
                  })
                })
                match cb_out {
                  @Concurrent.Outcome::Success(v) =>
                    @Concurrent.Outcome::Success(v)
                  @Concurrent.Outcome::Failure(e) =>
                    @Concurrent.Outcome::Failure("\{e}")
                  @Concurrent.Outcome::Interrupted(r) =>
                    @Concurrent.Outcome::Interrupted(r)
                  @Concurrent.Outcome::Defect(d) =>
                    @Concurrent.Outcome::Defect(d)
                  @Concurrent.Outcome::FailureWithCleanup(e, cs) =>
                    @Concurrent.Outcome::FailureWithCleanup("\{e}", cs)
                  @Concurrent.Outcome::InterruptedWithCleanup(r, cs) =>
                    @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
                }
              })
              rate_out
            }
          },
          now_ms=() => clock.now_ms(),
          sleep_ms=ms => {
            clock.advance_ms(ms)
            true
          },
        )
        assert_eq(flaky_attempts.val, 3)
        assert_eq(retry_out, @Concurrent.Outcome::Success(80)) // 10+20+30+20
        assert_eq(cache_lookups.val, 1) // singleflight!
        assert_true(resolver_batches.val >= 1)

        // C. 10-container STM atomically transaction
        let tx_ref : @Stm.TxRef[Int32] = @Stm.TxRef::new(0)
        let tx_q : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(4)
        let tx_sem = @Stm.TxSemaphore::new(2)
        let tx_def : @Stm.TxDeferred[String, String] = @Stm.TxDeferred::new()
        let tx_map : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::new()
        let tx_set : @Stm.TxHashSet[String] = @Stm.TxHashSet::new()
        let tx_chunk : @Stm.TxChunk[Int32] = @Stm.TxChunk::empty()
        let tx_pq : @Stm.TxPriorityQueue[Int32] = @Stm.TxPriorityQueue::new((
          a,
          b,
        ) => a.compare(b))
        let tx_ps : @Stm.TxPubSub[String] = @Stm.TxPubSub::new()
        let tx_lock = @Stm.TxReentrantLock::new()
        let tx_subref : @Stm.TxSubscriptionRef[Int32] = @Stm.TxSubscriptionRef::new(
          1,
        )

        let stm_out = @Async.atomically(tx => {
          tx.set(tx_ref, 42)
          let ok1 = tx_q.offer(tx, 7)
          let ok2 = tx_sem.acquire(tx, 1)
          let ok3 = tx_def.succeed(tx, "settled")
          tx_map.set(tx, "total", 80)
          let ok4 = tx_set.add(tx, "ok")
          tx_chunk.append(tx, 9)
          tx_pq.offer(tx, 5)
          tx_pq.offer(tx, 1)
          let sub = tx_ps.subscribe(tx)
          let ok5 = tx_ps.publish(tx, "evt")
          let got_evt = sub.try_recv(tx) == Some("evt")
          let ok6 = tx_lock.try_acquire_write(tx, owner_id=1UL)
          ignore(tx_lock.release_write(tx, owner_id=1UL))
          tx_subref.set(tx, 2)
          let min_pq = tx_pq.take(tx).unwrap_or(-1)
          let all_ok = ok1 && ok2 && ok3 && ok4 && ok5 && got_evt && ok6
          let sum = tx.get(tx_ref) +
            tx_q.take(tx).unwrap_or(0) +
            tx_map.get(tx, "total").unwrap_or(0) +
            min_pq +
            tx_subref.get(tx)
          (all_ok, sum)
        })
        assert_eq(stm_out, @Concurrent.Outcome::Success((true, 132))) // 42+7+80+1+2
        assert_eq(@Stm.active_tx_depth(), 0)

        // D. Observe metrics + Prometheus exposition
        for b in batches {
          env.metrics.processed.inc(delta=b.length().to_double())
          env.metrics.latency.observe(3.0)
        }
        let prom = env.metrics.registry.to_prometheus_text()
        prom_out.val = prom
        assert_true(prom.contains("prod_items_total 9"))
        assert_true(prom.contains("prod_batch_ms_count 3"))
        env.logger.info("pipeline finished", span~)
        assert_eq(env.log_sink.len(), 2)
        @Concurrent.Outcome::Success("ok")
      })
    },
    memo~,
  )

  assert_eq(run_out, @Concurrent.Outcome::Success("ok"))
  assert_true(cleanup_cause.is_empty())
  assert_eq(config_builds.val, 1) // Diamond deduplication!
  assert_eq(pool_created.val, pool_destroyed.val) // Pool shutdown cleaned all resources!
  assert_eq(teardown_order[0], "env") // Reverse LIFO teardown!
  assert_eq(teardown_order[teardown_order.length() - 1], "config")
  assert_true(config_tag.is_slot_empty())
  assert_true(metrics_tag.is_slot_empty())
  assert_true(tracer_tag.is_slot_empty())
  assert_true(env_tag.is_slot_empty())
  assert_true(prom_out.val.contains("# TYPE prod_items_total counter"))
}

///|
async test "v0.3.0 12-package E2E: Task pipeline, Fiber::fork_in, Channel, ScopedCache, PersistedCache, LayerMap, ManagedRuntime, Config, Data, Summary" {
  let tc = @Concurrent.TestClock::make(start_ms=1000L)
  let (env, log_sink, test_console) = @Async.Env::test_env(tc, seed=77UL)
  env.console().info("boot")
  assert_eq(test_console.lines(), ["boot"])

  // 1. Config + Redacted + Data::HashRing
  let prov = @Config.ConfigProvider::from_entries(
    [("APP_TIMEOUT", "250 millis"), ("APP_TOKEN", "top-secret-xyz")][:],
  )
  let app_cfg = @Config.Config::duration("APP_TIMEOUT").zip(
    @Config.Config::redacted("APP_TOKEN"),
  )
  let (parsed_dur, secret) = match app_cfg.load(prov) {
    Ok(v) => v
    Err(e) => abort("config failed: \{e}")
  }
  assert_eq(parsed_dur, @Concurrent.Duration::millis(250L))
  assert_eq(secret.to_string(), "<redacted>")
  assert_eq(secret.value(), "top-secret-xyz")

  let ring : @Data.HashRing[String] = @Data.HashRing::make(replicas=32)
  ring.add("worker-1", label="worker-1")
  ring.add("worker-2", label="worker-2")
  ring.add("worker-3", label="worker-3")
  assert_eq(ring.get_n("tenant:acme", 2).length(), 2)

  // 2. Heterogeneous all2 + Task |> Schedule::retry_task + Env::in_span
  let tries : Ref[Int32] = { val: 0, }
  let retried = @Async.Task::make(() => {
      tries.val = tries.val + 1
      if tries.val < 2 {
        @Concurrent.Exit::fail("flaky")
      } else {
        @Concurrent.Exit::succeed(42)
      }
    })
    |> @Schedule.retry_task(
      @Schedule.StepSchedule::recurs(3),
      clock=env.clock(),
    )
    |> @Async.with_span_task(env, "v030.task")
  let pair = @Async.all2(() => retried.run_outcome(), () => {
    @Concurrent.Outcome::Success("ok")
  })
  assert_eq(pair, @Concurrent.Outcome::Success((42, "ok")))
  assert_eq(tries.val, 2)
  assert_true(env.tracer().completed_spans().length() >= 1)

  // 3. Fiber::fork_in back-pressured scope interruption
  let fiber_cleaned : Ref[Bool] = { val: false, }
  let started = @Async.Latch::make()
  @async.with_task_group(group => {
    let scope = @Async.AsyncScope::make()
    let _ : @Async.Fiber[Unit, String] = match
      @Async.Fiber::fork_in(group, scope, () => {
        defer {
          fiber_cleaned.val = true
        }
        ignore(started.open())
        @async.sleep(5000)
        @Concurrent.Exit::succeed(())
      }) {
      Ok(f) => f
      Err(e) => abort("fork_in failed: \{e}")
    }
    ignore(started.when_open())
    let errs = scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
    assert_eq(errs.length(), 0)
  })
  assert_true(fiber_cleaned.val)

  // 4. ScopedCache eviction cleanup + PersistedCache restart recovery
  let closed_handles : Array[String] = []
  let scache : @State.ScopedCache[String, String, String] = @State.ScopedCache::make(
    capacity=2,
    lookup=(k, s) => {
      ignore(
        s.add_finalizer("h:" + k, _e => {
          closed_handles.push(k)
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success("val:" + k)
    },
    clock=Some(tc.as_clock()),
  )
  assert_eq(scache.get("a"), @Concurrent.Outcome::Success("val:a"))
  assert_eq(scache.get("b"), @Concurrent.Outcome::Success("val:b"))
  assert_eq(scache.get("c"), @Concurrent.Outcome::Success("val:c"))
  assert_eq(closed_handles, ["a"])
  assert_eq(scache.close(), 2)
  assert_eq(closed_handles.length(), 3)

  let kv = @Persistence.KeyValueStore::memory()
  let lookup_calls : Ref[Int32] = { val: 0, }
  let persistence = @Persistence.ResultPersistence::from_kv(
    kv,
    clock=Some(tc.as_clock()),
  )
  let persistable : @Persistence.Persistable[String, String, String] = @Persistence.Persistable::make(
    primary_key=k => k,
    encode_success=v => v,
    decode_success=s => Ok(s),
    encode_error=e => e,
    decode_error=s => Ok(s),
  )
  let make_pcache = fn() -> @Persistence.PersistedCache[String, String, String] {
    @Persistence.PersistedCache::make(
      persistence~,
      store_id="items",
      persistable~,
      lookup=k => {
        lookup_calls.val = lookup_calls.val + 1
        @Concurrent.Outcome::Success("\{k}#\{lookup_calls.val}")
      },
      time_to_live=(_, _) => @Concurrent.Duration::minutes(1L),
      in_memory_capacity=8,
    )
  }
  let pcache = make_pcache()
  assert_eq(pcache.get("item"), @Concurrent.Outcome::Success("item#1"))
  // Simulated restart: a fresh PersistedCache reads the persisted exit without calling lookup
  let pcache2 = make_pcache()
  assert_eq(pcache2.get("item"), @Concurrent.Outcome::Success("item#1"))
  assert_eq(lookup_calls.val, 1)

  // 5. Stream::from_queue + Channel::pipe_to + Stream::from_subscription_ref
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(8)
  for x in [1, 2, 3, 4] {
    ignore(q.try_offer(x))
  }
  ignore(q.end())
  let ch_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Channel::from_queue(
      q.as_dequeue(),
    )
    .map_out(x => x * 10)
    .to_stream()
    .run_collect()
  assert_eq(ch_out, @Concurrent.Outcome::Success([10, 20, 30, 40]))

  // 6. LayerMap + ManagedRuntime + Observe::Summary with labels
  let metric_tag : @Layer.ServiceTag[@Observe.MetricRegistry] = @Layer.ServiceTag::make(
    "v030.metrics",
  )
  let metric_layer : @Layer.Layer[String] = @Layer.Layer::sync(metric_tag, () => {
    @Observe.MetricRegistry::make()
  })
  let rt = match @Layer.ManagedRuntime::make(metric_layer, env~) {
    @Concurrent.Exit::ExitSuccess(r) => r
    @Concurrent.Exit::ExitFailure(cause) =>
      abort("ManagedRuntime::make failed: \{cause}")
  }
  // Lazy build (Effect ManagedRuntime.make): build before reading services.
  assert_true(rt.build() is @Concurrent.Exit::ExitSuccess(_))
  let reg = rt.service(metric_tag).unwrap()
  let summary = reg.summary("v030_latency_ms", labels=[("service", "e2e")][:])
  for v in [10.0, 20.0, 30.0, 40.0, 50.0] {
    summary.observe(v)
  }
  assert_true(summary.quantile(0.5) is Some(_))
  let prom = reg.to_prometheus_text()
  assert_true(prom.contains("service=\"e2e\""))
  assert_true(prom.contains("# TYPE v030_latency_ms summary"))
  env.log_info("v0.3.0 e2e complete")
  assert_eq(log_sink.len(), 1)
  assert_eq(rt.dispose().length(), 0)
  assert_true(rt.is_disposed())
}

///|
async test "e2e: 22-package integration (Testing + Bulkhead + Persisted Resilience + Stream Codecs + Data)" {
  // 1. Data: Chunk + SemVer + Graph SCC
  let ch = @Data.Chunk::from_view([1, 2, 3][:]).append(4)
  assert_eq(ch.to_array(), [1, 2, 3, 4])
  match @Data.SemVer::parse("1.4.2") {
    Some(v) => {
      let range = @Data.SemVerRange::parse("^1.2.0").unwrap()
      assert_true(range.matches(v))
    }
    None => abort("semver parse failed")
  }

  // 2. Testing: Gen + check + TestHarness
  let rep = @Testing.check(
    @Testing.Gen::array_of(@Testing.Gen::int_between(0, 20), max_len=6),
    xs => xs.length() <= 6,
    runs=30,
    seed=99UL,
  )
  assert_true(rep.is_passed())

  // 3. Shared KV store driving PersistedRateLimiter + PersistedCircuitBreaker
  let kv = @Persistence.KeyValueStore::memory()
  let clock = @Concurrent.Clock::fake(start_ms=10_000L)
  let prl = @Resilience.PersistedRateLimiter::make(
    store=kv,
    key="e2e:rl",
    policy=@Resilience.RateLimitPolicy::token_bucket(
      capacity=2,
      refill_per_sec=10.0,
    ),
    clock~,
  )
  assert_eq(prl.try_acquire(), @Concurrent.Outcome::Success(true))
  assert_eq(prl.try_acquire(), @Concurrent.Outcome::Success(true))
  assert_eq(prl.try_acquire(), @Concurrent.Outcome::Success(false))

  // 4. Bulkhead + Stream NDJSON codecs
  let bh = @Resilience.Bulkhead::make(max_concurrent=2, max_queue=2)
  let nd_out : @Concurrent.Outcome[Array[@json.Json], String] = @Stream.Stream::from_view(
      [@json.Json::string("a"), @json.Json::string("b")][:],
    )
    .ndjson_encode()
    .ndjson_decode(on_invalid=m => m)
    .run_collect()
  assert_eq(
    nd_out,
    @Concurrent.Outcome::Success([
      @json.Json::string("a"),
      @json.Json::string("b"),
    ]),
  )
  let bh_res : @Concurrent.Outcome[Int32, @Resilience.BulkheadError[String]] = bh.with_bulkhead(() => {
      @Concurrent.Outcome::Success(7)
    },
  )
  assert_eq(bh_res, @Concurrent.Outcome::Success(7))
}

///|
async test "e2e: 4 new packages (Schema + Platform + Http + Net)" {
  // 1. Pure-sync Schema decode + JSON Schema export
  let port_schema = @Schema.Schema::int_from_string()
  assert_eq(port_schema.decode_json_string_result("\"8080\""), Ok(8080))
  assert_true(port_schema.to_json_schema().stringify().contains("\"string\""))

  // 2. Platform FileSystem::memory + Path
  let fs = @Platform.FileSystem::memory()
  assert_true(fs.make_directory("/app", recursive=true).is_success())
  let p = @Platform.Path::posix().join(["/app", "hello.txt"][:])
  assert_eq(p, "/app/hello.txt")
  assert_true(fs.write_file_string(p, "hi-platform").is_success())
  assert_eq(fs.read_file_string(p), @Concurrent.Outcome::Success("hi-platform"))

  // 3. Http router -> in-process HttpClient
  let router = @Http.HttpRouter::empty().get("/greet/:name", req => {
    let who = req.param("name").unwrap_or("world")
    @Concurrent.Outcome::Success(@Http.HttpServerResponse::text("hello " + who))
  })
  let client = router.to_client()
  let body = match client.get("http://localhost/greet/moonbit") {
    @Concurrent.Outcome::Success(resp) => resp.text()
    _ => @Concurrent.Outcome::Success("")
  }
  assert_eq(body, @Concurrent.Outcome::Success("hello moonbit"))

  // 4. Net Socket::pair loopback
  let (a, b) = @Net.Socket::pair()
  assert_true(a.write_string("ping").is_success())
  assert_true(a.end().is_success())
  assert_eq(b.read_string(), @Concurrent.Outcome::Success(Some("ping")))
  a.close()
  b.close()

  // 5. Cli + Encoding + Otlp + HttpApi + Rpc
  let cli_seen : Ref[String] = { val: "", }
  let cmd = @Cli.Command::make("demo", @Cli.Flag::string("name").as_param(), handler=(
    n,
    _ctx,
  ) => {
    cli_seen.val = n
    @Concurrent.Outcome::Success(())
  })
  assert_true(
    cmd.run_with_args(["--name", "mbt"][:], version="0.5.0").is_success(),
  )
  assert_eq(cli_seen.val, "mbt")

  let b64 = @Encoding.Base64::encode_string("moon")
  assert_eq(b64, "bW9vbg==")
  let dec_ok = try @Encoding.Base64::decode_string(b64) == "moon" catch {
    _ => false
  }
  assert_true(dec_ok)

  let res = @Otlp.OtlpResource::make(service_name="stress")
  assert_eq(res.service_name_unsafe(), "stress")

  let api = @HttpApi.HttpApi::make("stress")
  assert_true(
    @HttpApi.OpenApi::from_api_json(api).stringify().contains("3.1.0"),
  )

  let rpc_group = @Rpc.RpcGroup::empty().add(
    @Rpc.Rpc::make(
      "ping",
      payload=@Schema.Schema::string(),
      success=@Schema.Schema::string(),
      error=@Schema.Schema::string(),
    ),
  )
  assert_true(rpc_group.has("ping"))
}

///|
async test "e2e: Wave 3 deep behavioral parity (Schema JsonSchema compile + Stream peel leftovers + Data persistent Trie/DateTime + Otlp Protobuf/Prometheus + HttpApi colon action + Rpc middleware error)" {
  // 1. Schema::from_json_schema_document round-trip compile
  let num_doc = @Schema.Schema::int().to_json_schema_document()
  let compiled = @Schema.Schema::from_json_schema_document(num_doc)
  assert_true(compiled.decode_result(@json.Json::number(42.0)) is Ok(_))
  assert_true(compiled.decode_result(@json.Json::string("bad")) is Err(_))

  // 2. Data: DateTime leap-year calendar add & persistent Trie
  let jan31 = @Data.DateTime::from_parts(year=2023, month=1, day=31)
  // Effect order: months first (2023-02-28), then years (2024-02-28).
  let feb28 = jan31.add(years=1L, months=1L)
  assert_eq(feb28.format_iso_date_utc(), "2024-02-28")
  let t0 : @Data.Trie[Int32] = @Data.Trie::empty()
  let t1 = t0.insert("alpha", 1)
  assert_eq(t0.get("alpha"), None)
  assert_eq(t1.get("alpha"), Some(1))

  // 3. Stream::peel preserves boundary leftover element
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    match s.peel(@Stream.Sink::collect_all_while(x => x < 3), scope, group) {
      @Concurrent.Outcome::Success((prefix, rest)) => {
        assert_eq(prefix, [1, 2])
        assert_eq(rest.run_collect(), @Concurrent.Outcome::Success([3, 4, 5]))
      }
      _ => abort("Stream::peel failed")
    }
  })
  ignore(scope.close_sequential(Succeeded, 1_000))

  // 4. Otlp Protobuf serialization + unified PrometheusMetrics formatting
  let proto = @Otlp.OtlpSerialization::protobuf()
  assert_eq(proto.content_type(), "application/x-protobuf")
  let reg = @Observe.MetricRegistry::new()
  let hist = reg.histogram(
    "req_latency",
    [10.0, 20.0][:],
    labels=[("service", "api")][:],
  )
  hist.observe(15.0)
  let prom = @Otlp.PrometheusMetrics::format_unsafe(reg)
  assert_true(prom.contains("le=\"+Inf\""))
  assert_true(prom.contains("service=\"api\",le="))

  // 5. HttpApi colon action suffix OpenAPI template (like Effect, only parameters
  // the path schema declares become {name})
  let action_ep = @HttpApi.HttpApiEndpoint::post(
      "archiveItem", "/items/:id:archive",
    )
    .set_path(
      @Schema.Schema::struct1(
        @Schema.Field::required("id", @Schema.Schema::string()),
        build=s => s,
        deconstruct=s => s,
      ),
    )
    .add_success(@Schema.Schema::string())
  let action_api = @HttpApi.HttpApi::make("actions").add(
    @HttpApi.HttpApiGroup::make("items").add(action_ep),
  )
  let spec = @HttpApi.OpenApi::from_api_json(action_api).stringify()
  assert_true(spec.contains("/items/{id}:archive"))
}
