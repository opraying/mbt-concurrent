///|
async test "Effect v4 RequestResolver: cancelling Caller #1 during batch window prunes its key and hands off to follower" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let dispatched_keys : Array[Array[String]] = []
  let resolver : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::make_batched(
    entries => {
      let ks : Array[String] = []
      for e in entries {
        ks.push(e.key())
        ignore(e.succeed("ok:" + e.key()))
      }
      dispatched_keys.push(ks)
    },
    batch_window_ms=100,
    max_batch_size=10,
    clock=ac,
  )
  let follower_out : Ref[@Concurrent.Exit[String, String]?] = { val: None, }
  @async.with_task_group(group => {
    let caller1 = group.spawn(allow_failure=true, () => resolver.request("k1"))
    let caller2 = group.spawn(allow_failure=true, () => {
      let ex = resolver.request("k2")
      follower_out.val = Some(ex)
      ex
    })
    for _ in 0..<8 {
      if tc.pending_count() > 0 {
        break
      }
      @async.pause()
    }
    // Cancel Caller #1 during batch window -> k1 pruned, Caller #2 takes over!
    caller1.cancel()
    let c1 = caller1.wait() catch {
      _ => @Concurrent.Exit::interrupt(UserRequested("cancelled"))
    }
    assert_true(c1.has_interrupts())
    // Give Caller #2 a turn to take over driving the remaining window, then advance TestClock.
    @async.pause()
    @async.pause()
    ignore(tc.adjust(100L))
    ignore(caller2.wait() catch { _ => @Concurrent.Exit::succeed("") })
  })
  assert_eq(follower_out.val, Some(@Concurrent.Exit::succeed("ok:k2")))
  assert_eq(dispatched_keys, [["k2"]])
  assert_eq(resolver.in_flight_count(), 0)
}

///|
async test "Effect v4 RequestResolver: cancelling Caller #1 mid-execution does not cancel surviving follower" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let entered : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let resolver : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::make_batched(
    entries => {
      ignore(entered.succeed(()))
      ignore(gate.wait())
      for e in entries {
        ignore(e.succeed("res:" + e.key()))
      }
    },
    batch_window_ms=50,
    max_batch_size=10,
    clock=ac,
  )
  let follower_out : Ref[@Concurrent.Exit[String, String]?] = { val: None, }
  @async.with_task_group(group => {
    let caller1 = group.spawn(allow_failure=true, () => resolver.request("a"))
    let caller2 = group.spawn(allow_failure=true, () => {
      let ex = resolver.request("b")
      follower_out.val = Some(ex)
      ex
    })
    for _ in 0..<8 {
      if tc.pending_count() > 0 {
        break
      }
      @async.pause()
    }
    ignore(tc.adjust(50L))
    ignore(entered.wait())
    // Cancel Caller #1 while run_entries is mid-flight; Caller #2 must still succeed!
    caller1.cancel()
    @async.pause()
    ignore(gate.succeed(()))
    let c1 = caller1.wait() catch {
      _ => @Concurrent.Exit::interrupt(UserRequested("cancelled"))
    }
    assert_true(c1.has_interrupts())
    ignore(caller2.wait() catch { _ => @Concurrent.Exit::succeed("") })
  })
  assert_eq(follower_out.val, Some(@Concurrent.Exit::succeed("res:b")))
  assert_eq(resolver.in_flight_count(), 0)
}

///|
async test "Effect v4 RequestResolver: cancelling sole pending waiter prunes key and skips batch dispatch" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let dispatched : Array[String] = []
  let resolver : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::make_batched(
    entries => {
      for e in entries {
        dispatched.push(e.key())
        ignore(e.succeed(e.key()))
      }
    },
    batch_window_ms=100,
    max_batch_size=10,
    clock=ac,
  )
  @async.with_task_group(group => {
    let f = group.spawn(allow_failure=true, () => resolver.request("only"))
    for _ in 0..<8 {
      if tc.pending_count() > 0 {
        break
      }
      @async.pause()
    }
    f.cancel()
    let ex = f.wait() catch {
      _ => @Concurrent.Exit::interrupt(UserRequested("cancelled"))
    }
    assert_true(ex.has_interrupts())
  })
  assert_eq(dispatched, [])
  assert_eq(resolver.batch_count(), 0)
  assert_eq(resolver.in_flight_count(), 0)

  // Next request for the same key succeeds cleanly in a fresh batch.
  @async.with_task_group(group => {
    let f2 = group.spawn(() => resolver.request("only"))
    for _ in 0..<8 {
      if tc.pending_count() > 0 {
        break
      }
      @async.pause()
    }
    ignore(tc.adjust(100L))
    assert_eq(f2.wait(), @Concurrent.Exit::succeed("only"))
  })
  assert_eq(dispatched, ["only"])
  assert_eq(resolver.batch_count(), 1)
}

///|
async test "Effect v4 RequestResolver: set_delay and with_clock share batch and in-flight state" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let batches : Array[Array[Int32]] = []
  let base : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::make_batched(
    entries => {
      let ks : Array[Int32] = []
      for e in entries {
        ks.push(e.key())
        ignore(e.succeed(e.key() * 10))
      }
      batches.push(ks)
    },
    batch_window_ms=50,
    max_batch_size=10,
  )
  let with_clk = base.with_clock(ac)
  let delayed = with_clk.set_delay(@Concurrent.Duration::millis(200L))

  // Requests sent through `delayed` and `with_clk` share the SAME active batch & dedupe map!
  @async.with_task_group(group => {
    let f1 = group.spawn(() => delayed.request(1))
    let f2 = group.spawn(() => with_clk.request(1)) // a separate entry with the same key
    let f3 = group.spawn(() => with_clk.request(2)) // joins the same active batch!
    for _ in 0..<8 {
      if tc.pending_count() > 0 {
        break
      }
      @async.pause()
    }
    assert_eq(delayed.in_flight_count(), 3)
    assert_eq(with_clk.in_flight_count(), 3)
    ignore(tc.adjust(200L))
    assert_eq(f1.wait(), @Concurrent.Exit::succeed(10))
    assert_eq(f2.wait(), @Concurrent.Exit::succeed(10))
    assert_eq(f3.wait(), @Concurrent.Exit::succeed(20))
  })
  assert_eq(batches.length(), 1)
  assert_eq(batches[0].length(), 3)
  assert_eq(base.batch_count(), 1)
  assert_eq(delayed.batch_count(), 1)
}

///|
async test "Effect v4 RequestResolver: with_cache caches typed failures and defects but not interrupts" {
  let calls = Ref(0)
  let base : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::from_effect(k => {
      calls.val = calls.val + 1
      if k == "fail" {
        @Concurrent.Outcome::Failure("missing-\{calls.val}")
      } else if k == "die" {
        @Concurrent.Outcome::Defect({
          message: "boom-\{calls.val}",
          location: "test",
        })
      } else if k == "int" {
        @Concurrent.Outcome::Interrupted(UserRequested("cancel"))
      } else {
        @Concurrent.Outcome::Success(calls.val)
      }
    },
  )
  let cache : @State.Cache[String, Int32, String] = @State.Cache::new(
    capacity=16,
    lookup=_k => @Concurrent.Outcome::Failure("unused"),
  )
  let cached = base.with_cache(cache)

  // Typed failure cached: 2nd call hits cache without invoking base again!
  assert_eq(cached.request("fail"), @Concurrent.Exit::fail("missing-1"))
  assert_eq(cached.request("fail"), @Concurrent.Exit::fail("missing-1"))
  assert_eq(calls.val, 1)

  // Defect cached: 2nd call hits cache!
  match cached.request("die") {
    ExitFailure(cause) => assert_eq(cause.all_defects().length(), 1)
    ExitSuccess(_) => fail("expected defect")
  }
  match cached.request("die") {
    ExitFailure(cause) => assert_eq(cause.all_defects().length(), 1)
    ExitSuccess(_) => fail("expected cached defect")
  }
  assert_eq(calls.val, 2)

  // Interrupt is NEVER cached: 2nd call invokes base again!
  assert_true(cached.request("int").has_interrupts())
  assert_true(cached.request("int").has_interrupts())
  assert_eq(calls.val, 4)
}

///|
async test "Effect v4 ExecutionPlan: with_execution_plan tracks global attempt and step_attempt across failover" {
  let plan : @Resilience.ExecutionPlan[Unit, String] = @Resilience.ExecutionPlan::make(
    [
      @Resilience.PlanStep::provider(name="step-a", max_attempts=2),
      @Resilience.PlanStep::provider(name="step-b", max_attempts=2),
    ][:],
  )
  let seen_meta : Array[@Resilience.PlanMetadata] = []
  let seen_events : Array[(String, Int32, Int32, Int32)] = []
  let runs = Ref(0)
  let exit = @Resilience.with_execution_plan(
    plan,
    (_ctx, meta) => {
      seen_meta.push(meta)
      runs.val = runs.val + 1
      if runs.val < 3 {
        @Concurrent.Outcome::Failure("fail-\{runs.val}")
      } else {
        @Concurrent.Outcome::Success(runs.val)
      }
    },
    on_event=ev => {
      match ev {
        Start(meta~) =>
          seen_events.push(
            ("start", meta.attempt, meta.step_attempt, meta.step_index),
          )
        Success(meta~, ..) =>
          seen_events.push(
            ("success", meta.attempt, meta.step_attempt, meta.step_index),
          )
        Failure(meta~, ..) =>
          seen_events.push(
            ("failure", meta.attempt, meta.step_attempt, meta.step_index),
          )
      }
    },
  )
  assert_eq(exit, @Concurrent.Exit::succeed(3))
  assert_eq(seen_meta, [
    { step_name: "step-a", step_index: 0, attempt: 1, step_attempt: 1, },
    { step_name: "step-a", step_index: 0, attempt: 2, step_attempt: 2, },
    { step_name: "step-b", step_index: 1, attempt: 3, step_attempt: 1, },
  ])
  assert_eq(seen_events, [
    ("start", 1, 1, 0),
    ("failure", 1, 1, 0),
    ("start", 2, 2, 0),
    ("failure", 2, 2, 0),
    ("start", 3, 1, 1),
    ("success", 3, 1, 1),
  ])
}

///|
async test "Effect v4 ExecutionPlan: with_execution_plan isolates observer defects" {
  let plan : @Resilience.ExecutionPlan[Unit, String] = @Resilience.ExecutionPlan::make(
    [@Resilience.PlanStep::provider(name="only")][:],
  )
  let tags : Array[String] = []
  let exit = @Resilience.with_execution_plan_task(
    @Async.Task::succeed("source-success"),
    plan,
    on_event=ev => {
      match ev {
        Start(..) => tags.push("Start")
        Success(..) => tags.push("Success")
        Failure(..) => tags.push("Failure")
      }
      fail("observer-defect")
    },
  ).run()
  assert_eq(exit, @Concurrent.Exit::succeed("source-success"))
  assert_eq(tags, ["Start", "Success"])
}

///|
async test "Effect v4 ExecutionPlan: with_execution_plan stops immediately on Defect and emits layer build failures" {
  // 1. Defect does not retry or fall back to step 2.
  let plan_defect : @Resilience.ExecutionPlan[Unit, String] = @Resilience.ExecutionPlan::make(
    [
      @Resilience.PlanStep::provider(name="s1", max_attempts=2),
      @Resilience.PlanStep::provider(name="s2", max_attempts=2),
    ][:],
  )
  let defect_events : Array[String] = []
  let defect_exit : @Concurrent.Exit[Int32, String] = @Resilience.with_execution_plan(
    plan_defect,
    (_ctx, _meta) => {
      @Concurrent.Outcome::Defect({ message: "boom", location: "test", })
    },
    on_event=ev => {
      match ev {
        Start(meta~) => defect_events.push("start:\{meta.attempt}")
        Failure(meta~, ..) => defect_events.push("fail:\{meta.attempt}")
        Success(..) => defect_events.push("ok")
      }
    },
  )
  assert_true(defect_exit.has_dies())
  assert_eq(defect_events, ["start:1", "fail:1"])

  // 2. Failing step layer emits Start+Failure and falls back cleanly to step 2 layer.
  let tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("ep-svc")
  let bad_layer : @Layer.Layer[String] = @Layer.Layer::effect(tag, _ctx => {
    @Concurrent.Outcome::Failure("nope")
  })
  let good_layer : @Layer.Layer[String] = @Layer.Layer::succeed(tag, "healthy")
  let plan_layers : @Resilience.ExecutionPlan[Unit, String] = @Resilience.ExecutionPlan::make(
    [
      @Resilience.PlanStep::provider(name="bad", layer=bad_layer),
      @Resilience.PlanStep::provider(name="good", layer=good_layer),
    ][:],
  )
  let layer_events : Array[(String, Int32, Int32)] = []
  let ok_exit = plan_layers
    .with_task((ctx, _meta) => @Async.Task::succeed(ctx.get(tag).unwrap()), on_event=ev => {
      match ev {
        Start(meta~) =>
          layer_events.push(("start", meta.attempt, meta.step_index))
        Failure(meta~, ..) =>
          layer_events.push(("fail", meta.attempt, meta.step_index))
        Success(meta~, ..) =>
          layer_events.push(("ok", meta.attempt, meta.step_index))
      }
    })
    .run()
  assert_eq(ok_exit, @Concurrent.Exit::succeed("healthy"))
  assert_eq(layer_events, [
    ("start", 1, 0),
    ("fail", 1, 0),
    ("start", 2, 1),
    ("ok", 2, 1),
  ])
}

///|
async test "Effect v4 ExecutionPlan: with_execution_plan_stream partial fallback, prevent_fallback_on_partial_stream, and observer isolation" {
  let svc_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make(
    "stream-svc",
  )
  let plan_partial : @Resilience.ExecutionPlan[Unit, String] = @Resilience.ExecutionPlan::make(
    [
      @Resilience.PlanStep::provider(
        name="partial",
        layer=@Layer.Layer::succeed(svc_tag, "partial"),
      ),
      @Resilience.PlanStep::provider(
        name="complete",
        layer=@Layer.Layer::succeed(svc_tag, "complete"),
      ),
    ][:],
  )
  let run_stream = async fn(
    ctx : @Layer.Context,
    _meta : @Resilience.PlanMetadata,
    emit : (Int32) -> Unit,
  ) -> @Concurrent.Outcome[Unit, String] {
    @async.pause()
    let mode = ctx.get(svc_tag).unwrap()
    emit(1)
    emit(2)
    emit(3)
    if mode == "partial" {
      @Concurrent.Outcome::Failure("Partial")
    } else {
      @Concurrent.Outcome::Success(())
    }
  }

  // 1. Default: falls back after partial emission and isolates observer defects!
  let items1 : Array[Int32] = []
  let events1 : Array[(String, Int32, Int32, Int32)] = []
  let ex1 = @Resilience.with_execution_plan_stream(
    plan_partial,
    run_stream,
    x => items1.push(x),
    on_event=ev => {
      match ev {
        Start(meta~) =>
          events1.push(
            ("start", meta.attempt, meta.step_attempt, meta.step_index),
          )
        Failure(meta~, ..) =>
          events1.push(
            ("fail", meta.attempt, meta.step_attempt, meta.step_index),
          )
        Success(meta~, ..) =>
          events1.push(("ok", meta.attempt, meta.step_attempt, meta.step_index))
      }
      fail("stream-observer-defect")
    },
  )
  assert_eq(ex1, @Concurrent.Exit::succeed(()))
  assert_eq(items1, [1, 2, 3, 1, 2, 3])
  assert_eq(events1, [
    ("start", 1, 1, 0),
    ("fail", 1, 1, 0),
    ("start", 2, 1, 1),
    ("ok", 2, 1, 1),
  ])

  // 2. prevent_fallback_on_partial_stream=true: stops immediately after partial failure!
  let items2 : Array[Int32] = []
  let ex2 = @Resilience.with_execution_plan_stream(
    plan_partial,
    run_stream,
    x => items2.push(x),
    prevent_fallback_on_partial_stream=true,
  )
  assert_eq(ex2, @Concurrent.Exit::fail("Partial"))
  assert_eq(items2, [1, 2, 3])
}

///|
async test "Effect v4 RateLimiter: oversized delay-mode reservations produce exact negative remaining, delay, and reset_after" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let store = @Resilience.RateLimiter::make_memory_store(clock=tc.as_clock())
  let batch = [4, 4, 5, 5, 4]

  // FixedWindow: delays=[0, 60s, 180s, 240s, 300s], remaining=[0, -4, -9, -14, -18], reset=[60s, 120s, 195s, 270s, 330s]
  let fw_delays : Array[Int64] = []
  let fw_rem : Array[Int32] = []
  let fw_reset : Array[Int64] = []
  for tok in batch {
    let r = store
      .consume(
        key="ov-fw",
        limit=4,
        window=@Concurrent.Duration::minutes(1L),
        tokens=tok,
        algorithm=@Resilience.RateLimitAlgorithm::FixedWindow,
        on_exceeded=@Resilience.RateLimitOnExceeded::Delay,
      )
      .unwrap()
    fw_delays.push(r.delay.to_millis().unwrap())
    fw_rem.push(r.remaining)
    fw_reset.push(r.reset_after.to_millis().unwrap())
  }
  assert_eq(fw_delays, [0L, 60_000L, 180_000L, 240_000L, 300_000L])
  assert_eq(fw_rem, [0, -4, -9, -14, -18])
  assert_eq(fw_reset, [60_000L, 120_000L, 195_000L, 270_000L, 330_000L])

  // TokenBucket: delays=[0, 60s, 135s, 210s, 270s], remaining=[0, -4, -9, -14, -18], reset=[60s, 120s, 195s, 270s, 330s]
  let tb_delays : Array[Int64] = []
  let tb_rem : Array[Int32] = []
  let tb_reset : Array[Int64] = []
  for tok in batch {
    let r = store
      .consume(
        key="ov-tb",
        limit=4,
        window=@Concurrent.Duration::minutes(1L),
        tokens=tok,
        algorithm=@Resilience.RateLimitAlgorithm::TokenBucket,
        on_exceeded=@Resilience.RateLimitOnExceeded::Delay,
      )
      .unwrap()
    tb_delays.push(r.delay.to_millis().unwrap())
    tb_rem.push(r.remaining)
    tb_reset.push(r.reset_after.to_millis().unwrap())
  }
  assert_eq(tb_delays, [0L, 60_000L, 135_000L, 210_000L, 270_000L])
  assert_eq(tb_rem, [0, -4, -9, -14, -18])
  assert_eq(tb_reset, [60_000L, 120_000L, 195_000L, 270_000L, 330_000L])
}

///|
async test "Effect v4 RateLimiter: oversized fail-mode requests reject without charging quota" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let store = @Resilience.RateLimiter::make_memory_store(clock=tc.as_clock())
  for
    alg in [
      @Resilience.RateLimitAlgorithm::FixedWindow,
      @Resilience.RateLimitAlgorithm::TokenBucket,
    ] {
    let key = match alg {
      FixedWindow => "fail-fw"
      TokenBucket => "fail-tb"
    }
    match
      store.consume(
        key~,
        limit=4,
        window=@Concurrent.Duration::minutes(1L),
        tokens=5,
        algorithm=alg,
        on_exceeded=@Resilience.RateLimitOnExceeded::Fail,
      ) {
      Err(e) => {
        assert_eq(e.key, key)
        assert_eq(e.limit, 4)
        assert_eq(e.remaining, 0)
        assert_eq(e.retry_after, @Concurrent.Duration::minutes(1L))
      }
      Ok(_) => fail("expected oversized Fail rejection")
    }
    // Quota must remain uncharged so a subsequent 4-token request succeeds immediately!
    let ok = store
      .consume(
        key~,
        limit=4,
        window=@Concurrent.Duration::minutes(1L),
        tokens=4,
        algorithm=alg,
        on_exceeded=@Resilience.RateLimitOnExceeded::Fail,
      )
      .unwrap()
    assert_eq(ok.remaining, 0)
    assert_true(ok.delay.is_zero())
  }
}

///|
async test "Effect v4 RateLimiter: accumulated fixed-window delays across TestClock and acquire_async on AsyncClock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let store = @Resilience.RateLimiter::make_memory_store(async_clock=ac)
  let consume_one = () => {
    store
    .consume(
      key="acc",
      limit=5,
      window=@Concurrent.Duration::minutes(1L),
      tokens=1,
      algorithm=@Resilience.RateLimitAlgorithm::FixedWindow,
      on_exceeded=@Resilience.RateLimitOnExceeded::Delay,
    )
    .unwrap()
  }
  for _ in 0..<4 {
    ignore(consume_one())
  }
  let r5 = consume_one()
  assert_eq(r5.delay, @Concurrent.Duration::zero())
  let r6 = consume_one()
  assert_eq(r6.delay, @Concurrent.Duration::minutes(1L))
  assert_eq(r6.remaining, -1)
  assert_eq(r6.reset_after, @Concurrent.Duration::millis(72_000L))

  for _ in 0..<3 {
    ignore(consume_one()) // 7, 8, 9
  }
  let r10 = consume_one()
  assert_eq(r10.delay, @Concurrent.Duration::minutes(1L))
  let r11 = consume_one()
  assert_eq(r11.delay, @Concurrent.Duration::minutes(2L))

  ignore(tc.adjust(30_000L))
  let r12 = consume_one()
  assert_eq(r12.delay, @Concurrent.Duration::seconds(90L))

  ignore(tc.adjust(45_000L))
  let r13 = consume_one()
  assert_eq(r13.delay, @Concurrent.Duration::seconds(45L))

  // Single-key RateLimiter::acquire_async wired with AsyncClock completes deterministically via TestClock!
  let rl = @Resilience.RateLimiter::new(
    @Resilience.RateLimitPolicy::TokenBucket(capacity=1, refill_per_sec=1.0),
    async_clock=ac,
  )
  assert_true(rl.try_acquire())
  @async.with_task_group(group => {
    let waiter = group.spawn(() => rl.acquire_async())
    @async.pause()
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(1_000L))
    assert_true(waiter.wait())
  })
}

///|
async test "Effect v4 PersistedCircuitBreaker: CircuitOpen returns remaining duration (until_ms - now)" {
  let kv = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=5_000L)
  let cb = @Resilience.PersistedCircuitBreaker::make(
    store=kv,
    key="cb:rem",
    max_failures=1,
    reset_timeout=@Concurrent.Duration::millis(1_000L),
    clock=tc.as_clock(),
  )
  let fail_action : async () -> @Concurrent.Outcome[Int32, String] = () => {
    @Concurrent.Outcome::Failure("down")
  }
  ignore(cb.protect_async(fail_action, on_store_error=e => e.to_string()))

  // Immediately after trip at t=5000 -> remaining is 1000ms (NOT 6000ms!)
  let blocked1 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(
    () => @Concurrent.Outcome::Success(1),
    on_store_error=e => e.to_string(),
  )
  assert_eq(
    blocked1,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::CircuitOpen(1_000L)),
  )

  // Advance 400ms -> remaining is 600ms!
  ignore(tc.adjust(400L))
  let blocked2 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(
    () => @Concurrent.Outcome::Success(1),
    on_store_error=e => e.to_string(),
  )
  assert_eq(
    blocked2,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::CircuitOpen(600L)),
  )
}
