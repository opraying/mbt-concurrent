///|
async test "RateLimiter fixed-window, token-bucket consume, TestClock sleep, cancellation, and Layer" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let clk = tc.as_clock()
  let aclk = @Async.AsyncClock::from_test_clock(tc)

  // Fixed-window single-key RateLimiter
  let fw = @Resilience.RateLimiter::fixed_window(
    limit=2,
    window=@Concurrent.Duration::millis(500L),
    clock=clk,
  )
  match fw.consume() {
    Ok(r) => {
      assert_true(r.delay.is_zero())
      assert_eq(r.limit, 2)
      assert_eq(r.remaining, 1)
    }
    Err(e) => fail("expected ok 1, got \{e}")
  }
  match fw.consume() {
    Ok(r) => assert_eq(r.remaining, 0)
    Err(e) => fail("expected ok 2, got \{e}")
  }
  // 3rd call fails in Fail mode with retry_after == 500ms
  match fw.consume(on_exceeded=@Resilience.RateLimitOnExceeded::Fail) {
    Err(e) => assert_eq(e.retry_after, @Concurrent.Duration::millis(500L))
    Ok(r) => fail("expected Fail error, got \{r}")
  }
  // In Delay mode reserves upfront (remaining = -1) and returns delay == 500ms without failing
  match fw.consume(on_exceeded=@Resilience.RateLimitOnExceeded::Delay) {
    Ok(r) => {
      assert_eq(r.delay, @Concurrent.Duration::millis(500L))
      assert_eq(r.remaining, -1)
    }
    Err(e) => fail("expected Delay ok, got \{e}")
  }

  // Deterministic sleep using AsyncClock::from_test_clock (reserves 2nd slot of next window)
  @async.with_task_group(group => {
    let waiter = group.spawn(() => fw.sleep(async_clock=aclk))
    @async.pause()
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(500L))
    match waiter.wait() {
      Success(r) => {
        assert_true(r.delay.is_zero())
        assert_eq(r.remaining, -2)
      }
      other => fail("expected sleep success after clock advance, got \{other}")
    }
  })

  // Next window is now full (2 reserved), so sleeping waiter parks and cancels cleanly
  @async.with_task_group(group => {
    let waiter = group.spawn(() => fw.sleep(async_clock=aclk))
    @async.pause()
    assert_eq(tc.pending_count(), 1)
    waiter.cancel()
    assert_true(waiter.wait().is_interrupted())
  })
  assert_eq(tc.pending_count(), 0)

  // RateLimiterMemoryStore with both FixedWindow and TokenBucket algorithms
  let store = @Resilience.RateLimiter::make_memory_store(clock=clk)
  match
    store.consume(
      key="api:u1",
      limit=2,
      window=@Concurrent.Duration::millis(1_000L),
      algorithm=@Resilience.RateLimitAlgorithm::FixedWindow,
      on_exceeded=@Resilience.RateLimitOnExceeded::Fail,
    ) {
    Ok(r) => assert_eq(r.remaining, 1)
    Err(e) => fail("store fixed 1 failed: \{e}")
  }
  match
    store.consume(
      key="api:u1",
      limit=2,
      window=@Concurrent.Duration::millis(1_000L),
      algorithm=@Resilience.RateLimitAlgorithm::FixedWindow,
      on_exceeded=@Resilience.RateLimitOnExceeded::Fail,
    ) {
    Ok(r) => assert_eq(r.remaining, 0)
    Err(e) => fail("store fixed 2 failed: \{e}")
  }
  match
    store.consume(
      key="api:u1",
      limit=2,
      window=@Concurrent.Duration::millis(1_000L),
      algorithm=@Resilience.RateLimitAlgorithm::FixedWindow,
      on_exceeded=@Resilience.RateLimitOnExceeded::Fail,
    ) {
    Err(e) => {
      assert_eq(e.key, "api:u1")
      assert_eq(e.retry_after, @Concurrent.Duration::millis(1_000L))
    }
    Ok(r) => fail("expected fixed limit error, got \{r}")
  }

  // TokenBucket refill via TestClock
  match
    store.consume(
      key="tb:u1",
      limit=2,
      window=@Concurrent.Duration::millis(1_000L),
      tokens=2,
      algorithm=@Resilience.RateLimitAlgorithm::TokenBucket,
      on_exceeded=@Resilience.RateLimitOnExceeded::Fail,
    ) {
    Ok(r) => assert_eq(r.remaining, 0)
    Err(e) => fail("tb 1 failed: \{e}")
  }
  match
    store.consume(
      key="tb:u1",
      limit=2,
      window=@Concurrent.Duration::millis(1_000L),
      tokens=1,
      algorithm=@Resilience.RateLimitAlgorithm::TokenBucket,
      on_exceeded=@Resilience.RateLimitOnExceeded::Delay,
    ) {
    Ok(r) => {
      assert_eq(r.delay, @Concurrent.Duration::millis(500L))
      assert_eq(r.remaining, -1)
    }
    Err(e) => fail("tb delay failed: \{e}")
  }
  // Sleep on store reserves next token (1000ms behind) and resolves when TestClock advances 1000ms
  @async.with_task_group(group => {
    let waiter = group.spawn(() => {
      store.sleep(
        key="tb:u1",
        limit=2,
        window=@Concurrent.Duration::millis(1_000L),
        tokens=1,
        algorithm=@Resilience.RateLimitAlgorithm::TokenBucket,
        async_clock=aclk,
      )
    })
    @async.pause()
    ignore(tc.adjust(1_000L))
    assert_true(waiter.wait().is_success())
  })
  assert_eq(store.key_count(), 2)

  // make_with_rate_limiter decorator in Fail mode
  let deco_rl = @Resilience.RateLimiter::fixed_window(
    limit=1,
    window=@Concurrent.Duration::millis(1_000L),
    clock=clk,
  )
  let wrap = deco_rl.make_with_rate_limiter(
    on_exceeded=@Resilience.RateLimitOnExceeded::Fail,
    on_rejected=_e => "limited",
    async_clock=aclk,
  )
  let guarded = wrap(() => @Concurrent.Outcome::Success(42))
  assert_eq(guarded(), @Concurrent.Outcome::Success(42))
  assert_eq(guarded(), @Concurrent.Outcome::Failure("limited"))

  // Layer::layer_store_memory + RateLimiter::layer
  let rl_layer : @Layer.Layer[String] = @Resilience.RateLimiter::layer_store_memory(
    clock=clk,
  )
  let (layer_res, _) = @Layer.with_layer(rl_layer, ctx => {
    match ctx.get(@Resilience.RateLimiterMemoryStore::tag()) {
      Some(st) => {
        ignore(
          st.consume(
            key="k",
            limit=5,
            window=@Concurrent.Duration::millis(1_000L),
          ),
        )
        @Concurrent.Outcome::Success(st.key_count())
      }
      None => @Concurrent.Outcome::Failure("missing store")
    }
  })
  assert_eq(layer_res, @Concurrent.Outcome::Success(1))
}

///|
async test "CircuitBreaker rate policy, execute classifier, retry_after hint, transitions, and HalfOpen cancel" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clk = tc.as_clock()

  // Failure-rate trip policy: threshold=0.5, size=4, minimum_calls=4
  let cb = @Resilience.CircuitBreaker::make_with_policy(
    trip_policy=@Resilience.CircuitBreaker::rate(
      threshold=0.5,
      size=4,
      minimum_calls=4,
    ),
    reset_timeout=@Concurrent.Duration::millis(500L),
    max_reset_timeout=@Concurrent.Duration::millis(5_000L),
    clock=clk,
  )
  assert_true(cb.is_closed())
  assert_eq(cb.retry_after_ms(), 0L)

  // 2 successes + 1 failure = 3 calls (< minimum_calls=4) -> still Closed
  let s1 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Success(1)
    },
  )
  assert_eq(s1, @Concurrent.Outcome::Success(1))
  let s2 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Success(2)
    },
  )
  assert_eq(s2, @Concurrent.Outcome::Success(2))
  let f1 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Failure("err1")
    },
  )
  assert_eq(
    f1,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::Inner("err1")),
  )
  assert_true(cb.is_closed())

  // 4th call fails with retry_after hint of 1_500ms via execute(classify~) -> 2/4 = 0.5 >= threshold -> Open for 1_500ms!
  let _ : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.execute(
    () => @Concurrent.Outcome::Failure("rate_429"),
    classify=(_out, _probe) => {
      @Resilience.CircuitBreaker::failure(
        retry_after=@Concurrent.Duration::millis(1_500L),
      )
    },
  )
  assert_true(cb.is_open())
  assert_eq(cb.retry_after_ms(), 1_500L)

  // Advance 500ms -> still open (1_000ms remaining because retry_after lengthened it)
  ignore(tc.adjust(500L))
  assert_eq(cb.retry_after_ms(), 1_000L)
  let open_res : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Success(0)
    },
  )
  match open_res {
    Failure(@Resilience.BreakerError::CircuitOpen(rem)) =>
      assert_eq(rem, 1_000L)
    other => fail("expected CircuitOpen(1000), got \{other}")
  }

  // Advance remaining 1_000ms -> HalfOpen probe admitted, concurrent caller gets HalfOpenRejected,
  // probe cancelled -> slot released cleanly -> next probe succeeds and closes circuit!
  ignore(tc.adjust(1_000L))
  assert_eq(cb.retry_after_ms(), 0L)
  let probe_started : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let probe_gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let p1 = group.spawn(() => {
      cb.protect_async(() => {
        ignore(probe_started.succeed(()))
        probe_gate.wait().to_outcome()
      })
    })
    ignore(probe_started.wait())
    assert_true(cb.is_half_open())
    assert_eq(cb.state(), @Resilience.BreakerState::HalfOpen(1))
    // Concurrent caller rejected while probe in-flight
    let rejected : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
        @Concurrent.Outcome::Success(99)
      },
    )
    assert_eq(
      rejected,
      @Concurrent.Outcome::Failure(@Resilience.BreakerError::HalfOpenRejected),
    )
    // Cancel probe -> must release HalfOpen slot without reopening
    p1.cancel()
    assert_true(p1.wait().is_interrupted())
  })
  assert_eq(cb.state(), @Resilience.BreakerState::HalfOpen(0))

  // Ignored outcome in execute releases probe slot without closing or tripping
  let _ : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.execute(
    () => @Concurrent.Outcome::Failure("client_400"),
    classify=(_out, _probe) => @Resilience.CircuitBreaker::ignored(),
  )
  assert_eq(cb.state(), @Resilience.BreakerState::HalfOpen(0))

  // Healthy probe closes circuit
  let ok_probe : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.execute(
    () => @Concurrent.Outcome::Success(7),
    classify=(_out, _probe) => @Resilience.CircuitBreaker::success(),
  )
  assert_eq(ok_probe, @Concurrent.Outcome::Success(7))
  assert_true(cb.is_closed())

  // Transition log recorded Closed -> Open -> HalfOpen -> Closed
  let log = cb.transitions()
  assert_eq(log.length(), 3)
  assert_eq(log[0].from, @Resilience.BreakerState::Closed)
  assert_true(log[0].to is @Resilience.BreakerState::Open(_))
  assert_true(log[1].from is @Resilience.BreakerState::Open(_))
  assert_eq(log[1].to, @Resilience.BreakerState::HalfOpen(1))
  assert_true(log[2].from is @Resilience.BreakerState::HalfOpen(_))
  assert_eq(log[2].to, @Resilience.BreakerState::Closed)

  // CircuitBreaker::layer via @Layer.with_layer
  let cb_layer : @Layer.Layer[String] = @Resilience.CircuitBreaker::layer(
    max_failures=2,
    reset_timeout=@Concurrent.Duration::millis(200L),
    clock=clk,
  )
  let (l_res, _) = @Layer.with_layer(cb_layer, ctx => {
    match ctx.get(@Resilience.CircuitBreaker::tag()) {
      Some(b) => @Concurrent.Outcome::Success(b.is_closed())
      None => @Concurrent.Outcome::Failure("missing breaker")
    }
  })
  assert_eq(l_res, @Concurrent.Outcome::Success(true))
}

///|
async test "RequestResolver batched request(...) with TestClock, waiter cancellation, batch_n, make_grouped, and persisted" {
  let tc = @Concurrent.TestClock::new(start_ms=2_000L)
  let clk = tc.as_clock()
  let aclk = @Async.AsyncClock::from_test_clock(tc)

  // 1. Direct-style @Resilience.request(req, resolver) batching with TestClock (no real sleep!)
  let batch_sizes : Array[Int32] = []
  let resolver : @Resilience.RequestResolver[Int32, String, String] = @Resilience.RequestResolver::make_batched(
    entries => {
      batch_sizes.push(entries.length())
      for entry in entries {
        ignore(entry.succeed("u:\{entry.key()}"))
      }
    },
    batch_window_ms=100,
    max_batch_size=10,
    clock=aclk,
  )
  @async.with_task_group(group => {
    let f1 = group.spawn(() => @Resilience.request(1, resolver))
    let f2 = group.spawn(() => @Resilience.request(2, resolver))
    let f3 = group.spawn(() => @Resilience.request(3, resolver))
    for _ in 0..<8 {
      if tc.pending_count() > 0 {
        break
      }
      @async.pause()
    }
    assert_eq(resolver.in_flight_count(), 3)
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(100L))
    assert_eq(f1.wait(), @Concurrent.Outcome::Success("u:1"))
    assert_eq(f2.wait(), @Concurrent.Outcome::Success("u:2"))
    assert_eq(f3.wait(), @Concurrent.Outcome::Success("u:3"))
  })
  assert_eq(batch_sizes, [3])
  assert_eq(resolver.batch_count(), 1)
  assert_eq(resolver.in_flight_count(), 0)

  // 2. Follower waiter cancellation does NOT break or hang sibling requests in the same batch
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let handler_entered : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let slow_resolver : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::make_batched(
    entries => {
      ignore(handler_entered.succeed(()))
      ignore(gate.wait())
      for entry in entries {
        ignore(entry.succeed(entry.key() * 10))
      }
    },
    batch_window_ms=50,
    max_batch_size=10,
    clock=aclk,
  )
  @async.with_task_group(group => {
    let leader = group.spawn(() => @Resilience.request(10, slow_resolver))
    let follower_cancel = group.spawn(() => {
      @Resilience.request(20, slow_resolver)
    })
    let follower_keep = group.spawn(() => @Resilience.request(30, slow_resolver))
    for _ in 0..<8 {
      if tc.pending_count() > 0 {
        break
      }
      @async.pause()
    }
    ignore(tc.adjust(50L))
    ignore(handler_entered.wait())
    // Cancel one follower mid-flight
    follower_cancel.cancel()
    assert_true(follower_cancel.wait().is_interrupted())
    // Release handler -> remaining leader & follower succeed cleanly
    ignore(gate.succeed(()))
    assert_eq(leader.wait(), @Concurrent.Outcome::Success(100))
    assert_eq(follower_keep.wait(), @Concurrent.Outcome::Success(300))
  })
  assert_eq(slow_resolver.in_flight_count(), 0)

  // 3. from_function, from_function_batched, from_effect, never (cancelled)
  let fn_res : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::from_function(x => {
      x + 1
    },
  )
  assert_eq(@Resilience.request(5, fn_res), @Concurrent.Outcome::Success(6))

  let batched_fn_calls : Ref[Int32] = { val: 0, }
  let batched_fn : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::from_function_batched(xs => {
      batched_fn_calls.val = batched_fn_calls.val + 1
      let out : Array[Int32] = []
      for x in xs {
        out.push(x * 2)
      }
      out
    },
  )
  let all_out = batched_fn.request_all([1, 2, 3][:])
  assert_eq(all_out, [
    @Concurrent.Exit::ExitSuccess(2),
    @Concurrent.Exit::ExitSuccess(4),
    @Concurrent.Exit::ExitSuccess(6),
  ])
  assert_eq(batched_fn_calls.val, 1)

  let eff_res : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::from_effect(k => {
      if k == "bad" {
        @Concurrent.Outcome::Failure("boom")
      } else {
        @Concurrent.Outcome::Success("ok:" + k)
      }
    },
  )
  assert_eq(
    @Resilience.request("good", eff_res),
    @Concurrent.Outcome::Success("ok:good"),
  )
  assert_eq(
    @Resilience.request("bad", eff_res),
    @Concurrent.Outcome::Failure("boom"),
  )

  let never_res : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::never()
  @async.with_task_group(group => {
    let t = group.spawn(() => @Resilience.request(1, never_res))
    @async.pause()
    t.cancel()
    assert_true(t.wait().is_interrupted())
  })

  // 4. batch_n splits dispatches into chunks <= 2
  let chunk_sizes : Array[Int32] = []
  let chunked : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::make_batched(entries => {
      chunk_sizes.push(entries.length())
      for entry in entries {
        ignore(entry.succeed(entry.key()))
      }
    },
  ).batch_n(2)
  let chunk_res = chunked.request_all([1, 2, 3, 4, 5][:])
  assert_eq(chunk_res.length(), 5)
  for sz in chunk_sizes {
    assert_true(sz <= 2)
  }

  // 5. make_grouped partitions batches by group key
  let seen_groups : Array[(String, Int32)] = []
  let grouped_res : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::make_grouped(
    key=k => if k.has_prefix("a:") { "A" } else { "B" },
    resolver=(entries, g) => {
      seen_groups.push((g, entries.length()))
      for entry in entries {
        ignore(entry.succeed("\{g}|\{entry.key()}"))
      }
    },
  )
  let g_out = grouped_res.request_all(["a:1", "b:1", "a:2", "b:2"][:])
  assert_eq(g_out, [
    @Concurrent.Exit::ExitSuccess("A|a:1"),
    @Concurrent.Exit::ExitSuccess("B|b:1"),
    @Concurrent.Exit::ExitSuccess("A|a:2"),
    @Concurrent.Exit::ExitSuccess("B|b:2"),
  ])
  assert_eq(seen_groups.length(), 2)

  // 6. RequestEntry::make_entry + complete_effect alias
  let d : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  let entry = @Resilience.RequestEntry::make_entry("k", d)
  assert_eq(entry.key(), "k")
  assert_true(entry.complete_effect(@Concurrent.Exit::ExitSuccess(77)))
  assert_true(entry.is_done())
  assert_eq(d.poll(), Some(@Concurrent.Exit::ExitSuccess(77)))

  // 7. RequestResolver::persisted with @Persistence.ResultPersistenceStore + TestClock TTL
  let desc : @Persistence.Persistable[String, String, String] = @Persistence.Persistable::make(
    primary_key=k => k,
    encode_success=v => v,
    decode_success=s => Ok(s),
    encode_error=e => e,
    decode_error=s => Ok(s),
  )
  let rp = @Persistence.ResultPersistence::memory(clock=Some(clk))
  let pstore = rp.make_store(store_id="req_cache", persistable=desc, time_to_live=(
    _ex,
    _k,
  ) => @Concurrent.Duration::millis(300L))
  let mut underlying_hits = 0
  let base_res : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::from_effect(k => {
      underlying_hits = underlying_hits + 1
      @Concurrent.Outcome::Success("\{k}#\{underlying_hits}")
    },
  )
  let persisted_res = base_res.persisted(pstore, on_store_error=e => {
    e.to_string()
  })
  assert_eq(
    @Resilience.request("item", persisted_res),
    @Concurrent.Outcome::Success("item#1"),
  )
  assert_eq(underlying_hits, 1)
  // Within TTL -> served from ResultPersistenceStore
  ignore(tc.adjust(100L))
  assert_eq(
    @Resilience.request("item", persisted_res),
    @Concurrent.Outcome::Success("item#1"),
  )
  assert_eq(underlying_hits, 1)
  // Past TTL -> recomputed via underlying resolver
  ignore(tc.adjust(300L))
  assert_eq(
    @Resilience.request("item", persisted_res),
    @Concurrent.Outcome::Success("item#2"),
  )
  assert_eq(underlying_hits, 2)
}
