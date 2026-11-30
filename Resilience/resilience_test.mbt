///|
async test "CircuitBreaker trips, backs off exponentially, and serializes HalfOpen probes without stampede" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let transitions : Array[(@Resilience.BreakerState, @Resilience.BreakerState)] = []
  let cb = @Resilience.CircuitBreaker::new(
    max_failures=2,
    reset_timeout_ms=100L,
    backoff_factor=2.0,
    max_reset_timeout_ms=300L,
    half_open_max_calls=1,
    clock~,
  )
  cb.on_transition((from, to) => transitions.push((from, to)))

  // Two consecutive failures trip Closed -> Open(1100)
  let r1 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Failure("err-1")
    },
  )
  assert_eq(
    r1,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::Inner("err-1")),
  )
  assert_eq(cb.state(), @Resilience.BreakerState::Closed)

  let r2 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Failure("err-2")
    },
  )
  assert_eq(
    r2,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::Inner("err-2")),
  )
  assert_eq(cb.state(), @Resilience.BreakerState::Open(1100L))

  // While open, calls are rejected immediately without invoking body
  let body_ran : Ref[Bool] = { val: false, }
  let r3 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      body_ran.val = true
      @Concurrent.Outcome::Success(1)
    },
  )
  assert_false(body_ran.val)
  assert_eq(
    r3,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::CircuitOpen(100L)),
  )

  // Advance past reset timeout -> HalfOpen probe fails -> exponential backoff 200ms (1100 + 200 = 1300)
  clock.advance_ms(100L)
  let r4 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Failure("probe-fail")
    },
  )
  assert_eq(
    r4,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::Inner("probe-fail")),
  )
  assert_eq(cb.state(), @Resilience.BreakerState::Open(1300L))

  // Stampede test: advance to 1300ms and launch 10 concurrent fibers.
  // Only ONE probe may execute body; the other 9 must be rejected with HalfOpenRejected.
  clock.advance_ms(200L)
  let entered : Ref[Int32] = { val: 0, }
  let results : Array[
    @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]],
  ] = Array::make(10, @Concurrent.Outcome::Success(0))
  @async.with_task_group(group => {
    for i in 0..<10 {
      let idx = i
      group.spawn_bg(() => {
        results[idx] = cb.protect_async(() => {
          entered.val = entered.val + 1
          @async.sleep(20)
          @Concurrent.Outcome::Success(42)
        })
      })
    }
  })
  assert_eq(entered.val, 1)
  let mut ok_count = 0
  let mut half_open_rej = 0
  for r in results {
    match r {
      Success(42) => ok_count = ok_count + 1
      Failure(HalfOpenRejected) => half_open_rej = half_open_rej + 1
      _ => fail("unexpected stampede outcome: \{r}")
    }
  }
  assert_eq(ok_count, 1)
  assert_eq(half_open_rej, 9)
  assert_eq(cb.state(), @Resilience.BreakerState::Closed)
  let st = cb.stats()
  assert_eq(st.succeeded_calls, 1L)
  assert_eq(st.rejected_calls, 10L)
  assert_true(transitions.length() >= 4)

  // Manual trip & reset
  cb.trip()
  assert_true(cb.state() is Open(_))
  cb.reset()
  assert_eq(cb.state(), @Resilience.BreakerState::Closed)
}

///|
async test "CircuitBreaker releases HalfOpen probe slot on cancellation and honors half_open_max_calls" {
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let cb = @Resilience.CircuitBreaker::new(
    max_failures=1,
    reset_timeout_ms=50L,
    half_open_max_calls=2,
    clock~,
  )
  let _ : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Failure("boom")
    },
  )
  assert_eq(cb.state(), @Resilience.BreakerState::Open(50L))
  clock.advance_ms(50L)

  // Cancel the first HalfOpen probe mid-flight -> slot must be released via defer
  @async.with_task_group(group => {
    let probe = group.spawn(allow_failure=true, () => {
      cb.protect_async(() => {
        @async.sleep(200)
        @Concurrent.Outcome::Success(1)
      })
    })
    @async.sleep(10)
    probe.cancel()
    let _ : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = probe.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
    }
  })
  // Breaker must NOT be wedged; 2 sequential probes should now succeed and close it.
  let p1 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Success(10)
    },
  )
  assert_eq(p1, @Concurrent.Outcome::Success(10))
  assert_eq(cb.state(), @Resilience.BreakerState::HalfOpen(0))
  let p2 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      @Concurrent.Outcome::Success(20)
    },
  )
  assert_eq(p2, @Concurrent.Outcome::Success(20))
  assert_eq(cb.state(), @Resilience.BreakerState::Closed)
}

///|
async test "RateLimiter TokenBucket, SlidingWindow, async wait, cancellation, and bounded KeyedRateLimiter" {
  // TokenBucket deterministic refill
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let tb = @Resilience.RateLimiter::new(
    TokenBucket(capacity=2, refill_per_sec=10.0),
    clock~,
  )
  assert_true(tb.try_acquire())
  assert_true(tb.try_acquire())
  assert_false(tb.try_acquire())
  assert_eq(tb.retry_after_ms(), 100L)
  clock.advance_ms(100L)
  assert_true(tb.try_acquire())
  assert_false(tb.try_acquire())

  // SlidingWindow deterministic window expiry
  let sw = @Resilience.RateLimiter::new(
    SlidingWindow(max_requests=2, window_ms=100L),
    clock~,
  )
  assert_true(sw.try_acquire())
  clock.advance_ms(30L)
  assert_true(sw.try_acquire())
  assert_false(sw.try_acquire())
  assert_eq(sw.retry_after_ms(), 70L)
  clock.advance_ms(70L)
  assert_true(sw.try_acquire())

  // Live async acquire_async & cancellation safety
  let live = @Resilience.RateLimiter::new(
    TokenBucket(capacity=1, refill_per_sec=50.0),
  )
  assert_true(live.try_acquire())
  let waited : @Concurrent.Outcome[Int32, String] = live.with_limit(() => {
    @Concurrent.Outcome::Success(99)
  })
  assert_eq(waited, @Concurrent.Outcome::Success(99))

  // Impossible permit request fails immediately without hanging
  assert_false(live.acquire_async(permits=5))

  // Slow limiter cancelled mid-acquire returns false cleanly
  let slow = @Resilience.RateLimiter::new(
    TokenBucket(capacity=1, refill_per_sec=0.1),
  )
  assert_true(slow.try_acquire())
  let mut cancelled_res = true
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => slow.acquire_async())
    @async.sleep(10)
    t.cancel()
    cancelled_res = t.wait() catch { _ => false }
  })
  assert_false(cancelled_res)

  // KeyedRateLimiter high-cardinality bounded memory + idle eviction
  let kclock = @Concurrent.Clock::fake(start_ms=0L)
  let keyed : @Resilience.KeyedRateLimiter[String] = @Resilience.KeyedRateLimiter::new(
    TokenBucket(capacity=1, refill_per_sec=1.0),
    max_keys=8,
    idle_ttl_ms=500L,
    clock=kclock,
  )
  for i in 0..<200 {
    ignore(keyed.try_acquire("user-\{i}"))
    assert_true(keyed.key_count() <= 8)
  }
  assert_eq(keyed.key_count(), 8)
  kclock.advance_ms(500L)
  let evicted = keyed.evict_idle()
  assert_eq(evicted, 8)
  assert_eq(keyed.key_count(), 0)
}

///|
async test "RequestResolver micro-batches, deduplicates in-flight keys, and settles on failure/defect/cancel" {
  let batches : Array[Array[String]] = []
  let resolver : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::new(
    batch_window_ms=15,
    max_batch_size=10,
    keys => {
      let seen : Array[String] = []
      for k in keys {
        seen.push(k)
      }
      batches.push(seen)
      @async.sleep(5)
      let out : Map[String, Int32] = Map([])
      for k in keys {
        out[k] = k.length() * 10
      }
      @Concurrent.Outcome::Success(out)
    },
  )

  let req_keys = ["a", "bb", "a", "ccc", "bb", "a"]
  let exits = resolver.request_all(req_keys[:])
  assert_eq(resolver.batch_count(), 1)
  assert_eq(batches.length(), 1)
  assert_eq(batches[0].length(), 3)
  assert_eq(exits[0], @Concurrent.Exit::ExitSuccess(10))
  assert_eq(exits[1], @Concurrent.Exit::ExitSuccess(20))
  assert_eq(exits[2], @Concurrent.Exit::ExitSuccess(10))
  assert_eq(exits[3], @Concurrent.Exit::ExitSuccess(30))
  assert_eq(exits[4], @Concurrent.Exit::ExitSuccess(20))
  assert_eq(exits[5], @Concurrent.Exit::ExitSuccess(10))
  assert_eq(resolver.in_flight_count(), 0)

  // Early flush on max_batch_size (window is 5000ms, must not wait!)
  let fast_resolver : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::new(
    batch_window_ms=5000,
    max_batch_size=2,
    keys => {
      let m : Map[Int32, Int32] = Map([])
      for k in keys {
        m[k] = k + 100
      }
      @Concurrent.Outcome::Success(m)
    },
  )
  let fast_out = fast_resolver.request_all([1, 2][:])
  assert_eq(fast_out[0], @Concurrent.Exit::ExitSuccess(101))
  assert_eq(fast_out[1], @Concurrent.Exit::ExitSuccess(102))
  assert_eq(fast_resolver.in_flight_count(), 0)

  // Failure settlement: every waiter receives Failure, zero hangs
  let fail_resolver : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::new(
    batch_window_ms=10,
    max_batch_size=4,
    _keys => @Concurrent.Outcome::Failure("batch-db-down"),
  )
  let fail_out = fail_resolver.request_all(["x", "y", "x"][:])
  for e in fail_out {
    match e {
      ExitFailure(cause) =>
        assert_eq(cause.first_failure(), Some("batch-db-down"))
      ExitSuccess(_) => fail("expected failure")
    }
  }
  assert_eq(fail_resolver.in_flight_count(), 0)

  // Raised error / defect + missing key settlement
  let defect_resolver : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::new(
    batch_window_ms=10,
    max_batch_size=4,
    _keys => fail("unexpected crash"),
  )
  let defect_out = defect_resolver.request_all(["p", "q"][:])
  for e in defect_out {
    match e {
      ExitFailure(cause) => assert_eq(cause.all_defects().length(), 1)
      ExitSuccess(_) => fail("expected defect")
    }
  }
  assert_eq(defect_resolver.in_flight_count(), 0)

  let partial_resolver : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::new(
    batch_window_ms=10,
    max_batch_size=4,
    _keys => @Concurrent.Outcome::Success(Map([("present", 7)])),
  )
  let partial_out = partial_resolver.request_all(["present", "missing"][:])
  assert_eq(partial_out[0], @Concurrent.Exit::ExitSuccess(7))
  match partial_out[1] {
    ExitFailure(cause) => assert_eq(cause.all_defects().length(), 1)
    ExitSuccess(_) => fail("missing key must fail with defect")
  }

  // Leader cancellation must settle follower waiters immediately (0 hung callers)
  let cancel_resolver : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::new(
    batch_window_ms=500,
    max_batch_size=4,
    keys => {
      let m : Map[String, Int32] = Map([])
      for k in keys {
        m[k] = 1
      }
      @Concurrent.Outcome::Success(m)
    },
  )
  let follower_exit : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let leader = group.spawn(allow_failure=true, () => {
      cancel_resolver.request("leader-key")
    })
    let follower = group.spawn(allow_failure=true, () => {
      let ex = cancel_resolver.request("follower-key")
      follower_exit.val = Some(ex)
      ex
    })
    @async.sleep(10)
    leader.cancel()
    ignore(leader.wait() catch { _ => @Concurrent.Exit::ExitSuccess(0) })
    ignore(follower.wait() catch { _ => @Concurrent.Exit::ExitSuccess(0) })
  })
  match follower_exit.val {
    Some(ExitFailure(cause)) => assert_true(cause.has_interrupt())
    _ =>
      fail("follower should have settled with interrupt when leader cancelled")
  }
  assert_eq(cancel_resolver.in_flight_count(), 0)
}

///|
async test "ExecutionPlan retries with while_error, falls back across providers, and combines Cause on exhaustion" {
  let primary_calls : Ref[Int32] = { val: 0, }
  let secondary_calls : Ref[Int32] = { val: 0, }

  let plan = @Resilience.ExecutionPlan::new(
    [
      @Resilience.PlanStep::new(
        name="primary",
        max_attempts=3,
        backoff_ms=5L,
        while_error=e => e != "fatal-auth",
        action=() => {
          primary_calls.val = primary_calls.val + 1
          if primary_calls.val == 1 {
            @Concurrent.Outcome::Failure("transient-1")
          } else {
            @Concurrent.Outcome::Failure("fatal-auth")
          }
        },
      ),
      @Resilience.PlanStep::new(name="secondary", max_attempts=2, action=() => {
        secondary_calls.val = secondary_calls.val + 1
        @Concurrent.Outcome::Success("ok-from-secondary")
      }),
    ][:],
  )
  let rep = plan.run_with_report()
  assert_eq(rep.exit, @Concurrent.Exit::ExitSuccess("ok-from-secondary"))
  assert_eq(rep.succeeded_step, Some("secondary"))
  assert_eq(primary_calls.val, 2)
  assert_eq(secondary_calls.val, 1)
  assert_eq(rep.attempts_by_step, [("primary", 2), ("secondary", 1)])

  // Exhausted plan preserves ALL failures across every step in chronological Cause[E]
  let exhausted : @Resilience.ExecutionPlan[Int32, String] = @Resilience.ExecutionPlan::new(
    [
      @Resilience.PlanStep::new(name="p1", max_attempts=2, action=() => {
        @Concurrent.Outcome::Failure("p1-err")
      }),
      @Resilience.PlanStep::new(name="p2", max_attempts=1, action=() => {
        @Concurrent.Outcome::Failure("p2-err")
      }),
    ][:],
  )
  match exhausted.run() {
    ExitFailure(cause) =>
      assert_eq(cause.all_failures(), ["p1-err", "p1-err", "p2-err"])
    ExitSuccess(_) => fail("expected exhausted failure")
  }

  // Cancellation during step backoff aborts immediately without invoking fallback
  let fallback_called : Ref[Bool] = { val: false, }
  let cancel_plan : @Resilience.ExecutionPlan[Int32, String] = @Resilience.ExecutionPlan::new(
    [
      @Resilience.PlanStep::new(
        name="slow-backoff",
        max_attempts=3,
        backoff_ms=500L,
        action=() => @Concurrent.Outcome::Failure("retryable"),
      ),
      @Resilience.PlanStep::new(name="should-not-run", action=() => {
        fallback_called.val = true
        @Concurrent.Outcome::Success(1)
      }),
    ][:],
  )
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => cancel_plan.run())
    @async.sleep(15)
    t.cancel()
    let _ = t.wait() catch { _ => @Concurrent.Exit::ExitSuccess(0) }
  })
  assert_false(fallback_called.val)
}
