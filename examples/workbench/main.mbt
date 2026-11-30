///|
async fn main {
  // 1. Concurrent: Duration + deterministic TestClock + Schedule algebra
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let base_dur = @Concurrent.Duration::millis(10L)
  let sched = @Concurrent.Schedule::exponential(
    base_dur.to_millis().unwrap_or(10L),
    2.0,
    50L,
  ).intersect(@Concurrent.Schedule::recurs(3))
  let d0 = sched.delay_for(0).unwrap_or(-1L)
  let d2 = sched.delay_for(2).unwrap_or(-1L)
  let _ = tc.schedule_after(d0, () => ())
  let fired = tc.adjust(20L)
  println("schedule: d0=\{d0} d2=\{d2} fired=\{fired}")

  // 2. Async: AsyncScope with child fork (LIFO) + bounded for_each_concurrent
  let log : Array[String] = []
  let (scope_out, _) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Async.with_async_scope(Sequential, 200, scope => {
    ignore(
      scope.add_finalizer("outer", _e => {
        log.push("outer")
        Ok(())
      }),
    )
    if scope.fork() is Ok(child) {
      ignore(
        child.add_finalizer("child", _e => {
          log.push("child")
          Ok(())
        }),
      )
    }
    @Concurrent.Outcome::Success(())
  })
  let joined = log.iter().join(",")
  println("scope: ok=\{scope_out.is_success()} order=[\{joined}]")

  // 3. Stm + Async: Suspending TxQueue + TxHashMap + PubSub + FiberMap
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(2)
  let ledger : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::new()
  let bus : @Async.PubSub[Int32] = @Async.PubSub::new()
  let sub = bus.subscribe()
  let fmap : @Async.FiberMap[String, Unit, String] = @Async.FiberMap::new()
  let sum : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    let _ = fmap.run(group, "consumer", () => {
      for _ in 0..<3 {
        if @Async.atomically(tx => {
            let v = q.take(tx).unwrap_or(0)
            let prev = ledger.get(tx, "sum").unwrap_or(0)
            ledger.set(tx, "sum", prev + v)
            v
          })
          is Success(v) {
          sum.val = sum.val + v
          ignore(bus.publish(v))
        }
      }
      @Concurrent.Outcome::Success(())
    })
    group.spawn_bg(() => {
      for x in [10, 20, 12] {
        @async.sleep(5)
        ignore(@Async.atomically(tx => q.offer(tx, x)))
      }
    })
    let mut echoed = 0
    for _ in 0..<3 {
      if sub.recv() is Some(v) {
        echoed = echoed + v
      }
    }
    assert_eq(echoed, 42)
    ignore(fmap.await_empty())
  })
  sub.unsubscribe()
  bus.close()

  // 4. Layer + Observe + State + Resilience + Schedule + Stream
  let reg_tag : @Layer.ServiceTag[@Observe.MetricRegistry] = @Layer.ServiceTag::new(
    "WorkbenchMetrics",
  )
  let reg_layer : @Layer.Layer[String] = @Layer.Layer::sync(reg_tag, () => {
    @Observe.MetricRegistry::new()
  })
  let (pipe_out, _) = @Layer.with_layer(reg_layer, ctx => {
    let reg = ctx.get(reg_tag).unwrap()
    let items_counter = reg.counter("workbench_items_total")
    let tracer = @Observe.Tracer::new(clock=tc.as_clock())
    tracer.with_span_async("workbench.pipeline", _span => {
      let cache : @State.Cache[Int32, Int32, String] = @State.Cache::new(
        capacity=16,
        lookup=k => @Concurrent.Outcome::Success(k * 10),
      )
      let breaker = @Resilience.CircuitBreaker::new(
        max_failures=3,
        reset_timeout_ms=100L,
        clock=tc.as_clock(),
      )
      let attempts : Ref[Int32] = { val: 0, }
      let _ = @Schedule.retry(
        @Schedule.StepSchedule::recurs(2),
        () => {
          attempts.val = attempts.val + 1
          if attempts.val < 2 {
            @Concurrent.Outcome::Failure("warmup")
          } else {
            @Concurrent.Outcome::Success(())
          }
        },
        now_ms=() => tc.now_ms(),
        sleep_ms=ms => {
          ignore(tc.adjust(ms))
          true
        },
      )
      let batches_out : @Concurrent.Outcome[Array[Array[Int32]], String] = @Stream.Stream::range(
          1, 5,
        )
        .map_async(
          x => {
            match breaker.protect_async(() => cache.get(x)) {
              @Concurrent.Outcome::Success(v) => {
                items_counter.inc()
                @Concurrent.Outcome::Success(v)
              }
              _ => @Concurrent.Outcome::Failure("breaker")
            }
          },
          max_concurrency=2,
        )
        .grouped(2)
        .run_collect()
      match batches_out {
        @Concurrent.Outcome::Success(bs) => {
          let prom = reg.to_prometheus_text()
          assert_true(prom.contains("workbench_items_total 4"))
          @Concurrent.Outcome::Success(bs.length())
        }
        other => @Concurrent.Outcome::Failure("stream failed: \{other}")
      }
    })
  })
  let batch_count = match pipe_out {
    @Concurrent.Outcome::Success(n) => n
    _ => -1
  }

  // 5. v0.3.0 Showcase: Data::HashRing + Config::Redacted + Persistence::KeyValueStore + Task |> Schedule
  let ring : @Data.HashRing[String] = @Data.HashRing::make(replicas=16)
  ring.add("shard-1", label="shard-1")
  ring.add("shard-2", label="shard-2")
  assert_true(ring.get("user:42") is Some(_))

  let provider = @Config.ConfigProvider::from_entries(
    [("API_KEY", "sk-secret"), ("MAX_BYTES", "2MiB")][:],
  )
  let cfg = @Config.Config::redacted("API_KEY").zip(
    @Config.Config::byte_size("MAX_BYTES"),
  )
  match cfg.load(provider) {
    Ok((secret, sz)) => {
      assert_eq(secret.to_string(), "<redacted>")
      assert_eq(sz.to_bytes(), 2L * 1024L * 1024L)
    }
    Err(e) => abort("config failed: \{e}")
  }

  let kv = @Persistence.KeyValueStore::memory()
  assert_eq(kv.set("wb:status", "ready"), @Concurrent.Outcome::Success(()))
  let task_out = @Async.Task::make(() => {
      @Concurrent.Exit::from_outcome(kv.get("wb:status"))
    })
    |> @Schedule.retry_task(@Schedule.StepSchedule::recurs(1))
  assert_eq(task_out.run(), @Concurrent.Exit::ExitSuccess(Some("ready")))

  // 6. v0.4.0 Showcase: Testing + Bulkhead + EventLog + Workflow
  assert_true(
    @Testing.check(@Testing.Gen::int_between(0, 100), x => x == x, runs=20).is_passed(),
  )
  let bh = @Resilience.Bulkhead::make(max_concurrent=2, max_queue=2)
  let bh_out : @Concurrent.Outcome[Int32, @Resilience.BulkheadError[String]] = bh.with_bulkhead(() => {
      @Concurrent.Outcome::Success(1)
    },
  )
  assert_eq(bh_out, @Concurrent.Outcome::Success(1))

  let journal = @EventLog.EventJournal::backed_by_kv(kv, prefix="wb_ev:")
  let ev_log : @EventLog.EventLog[String] = @EventLog.EventLog::make(
    journal,
    on_store_error=se => se.to_string(),
    on_decode_error=m => m,
  )
  let ping_def : @EventLog.EventDef[String] = @EventLog.EventDef::make(
    name="WorkbenchPing",
    encode=s => @json.Json::string(s),
    decode=j => {
      match j {
        @json.Json::String(s) => Ok(s)
        _ => Err("bad")
      }
    },
    primary_key=s => s,
  )
  assert_true(ev_log.emit(ping_def, "wb").is_success())

  let wf_engine = @Workflow.WorkflowEngine::make(kv, prefix="wb_wf:")
  let wf : @Workflow.Workflow[String, String, String] = @Workflow.Workflow::make(
    name="wb-wf",
    encode_in=s => @json.Json::string(s),
    decode_in=j => {
      match j {
        @json.Json::String(s) => Ok(s)
        _ => Err("bad")
      }
    },
    encode_out=s => @json.Json::string(s),
    decode_out=j => {
      match j {
        @json.Json::String(s) => Ok(s)
        _ => Err("bad")
      }
    },
    encode_err=s => @json.Json::string(s),
    decode_err=j => {
      match j {
        @json.Json::String(s) => Ok(s)
        _ => Err("bad")
      }
    },
    execute=(ctx, msg) => {
      let act : @Workflow.Activity[String, String] = @Workflow.Activity::make(
        name="echo",
        encode=s => @json.Json::string(s),
        decode=j => {
          match j {
            @json.Json::String(s) => Ok(s)
            _ => Err("bad")
          }
        },
        encode_err=s => @json.Json::string(s),
        decode_err=j => {
          match j {
            @json.Json::String(s) => Ok(s)
            _ => Err("bad")
          }
        },
        run=_ => @Concurrent.Outcome::Success("wf:" + msg),
      )
      ctx.run_activity("echo", act)
    },
  )
  assert_eq(
    wf_engine.start(wf, run_id="wb-1", input="ok"),
    @Concurrent.Outcome::Success(@Workflow.WorkflowStatus::Completed("wf:ok")),
  )

  println("workbench: stm_sum=\{sum.val} batches=\{batch_count} ok")
}
