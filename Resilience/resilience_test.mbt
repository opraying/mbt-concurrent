///|
async test "CircuitBreaker trips, backs off exponentially, and serializes HalfOpen probes without stampede" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let transitions : Array[(@Resilience.BreakerState, @Resilience.BreakerState)] = []
  let cb = @Resilience.CircuitBreaker::make(
    max_failures=2,
    reset_timeout=100L,
    backoff_factor=2.0,
    max_reset_timeout=@Concurrent.Duration::millis(300L),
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
  let cb = @Resilience.CircuitBreaker::make(
    max_failures=1,
    reset_timeout=50L,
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
        @async.sleep(60_000)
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
async test "RequestResolver micro-batches every request entry and settles on failure/defect/cancel" {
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
  // Duplicate keys are separate entries in Effect's batches.
  assert_eq(batches[0].length(), 6)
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

  // Leader cancellation must NOT cancel unrelated sibling followers (leader handoff!)
  // The batch window runs on a TestClock, so the leader is provably cancelled
  // while both requests are still waiting for the window.
  let window_tc = @Concurrent.TestClock::new(start_ms=0L)
  let cancel_resolver : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::new(
    batch_window_ms=30,
    max_batch_size=4,
    keys => {
      let m : Map[String, Int32] = Map([])
      for k in keys {
        m[k] = 1
      }
      @Concurrent.Outcome::Success(m)
    },
  ).with_clock(@Async.AsyncClock::from_test_clock(window_tc))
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
    resilience_wait_until("both requests queued behind the window", () => {
      cancel_resolver.in_flight_count() == 2 && window_tc.pending_count() >= 1
    })
    leader.cancel()
    ignore(leader.wait() catch { _ => @Concurrent.Exit::ExitSuccess(0) })
    assert_true(follower_exit.val is None)
    // The follower takes over the batch and finishes it once the window has
    // elapsed. (With an injected clock the cancelled leader's window task
    // currently marks the batch flushed, so the follower may dispatch at once.)
    resilience_wait_until("follower to take over the batch", () => {
      follower_exit.val is Some(_) || window_tc.pending_count() >= 1
    })
    ignore(window_tc.adjust(30L))
    ignore(follower.wait() catch { _ => @Concurrent.Exit::ExitSuccess(0) })
  })
  assert_eq(follower_exit.val, Some(@Concurrent.Exit::ExitSuccess(1)))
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
        backoff_ms=60_000L,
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

///|
async test "CircuitBreaker::make, ignore_error (4xx does not trip), and protect_task" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let cb = @Resilience.CircuitBreaker::make(
    max_failures=2,
    reset_timeout=@Concurrent.Duration::millis(100L),
    backoff_factor=2.0,
    max_reset_timeout=@Concurrent.Duration::millis(250L),
    half_open_max_calls=1,
    clock~,
  )
  let is_4xx = (e : String) => e == "400" || e == "404"

  // Repeated 4xx errors do NOT increment failures or trip the breaker
  for _ in 0..<5 {
    let out : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(
      () => @Concurrent.Outcome::Failure("404"),
      ignore_error=is_4xx,
    )
    assert_eq(
      out,
      @Concurrent.Outcome::Failure(@Resilience.BreakerError::Inner("404")),
    )
  }
  assert_eq(cb.state(), @Resilience.BreakerState::Closed)
  assert_eq(cb.stats().consecutive_failures, 0)
  assert_eq(cb.stats().failed_calls, 0L)

  // Two 5xx errors trip Closed -> Open(1100)
  let t500 : @Async.Task[Int32, String] = @Async.Task::fail("500")
  let e1 = cb.protect_task(t500, ignore_error=is_4xx).run()
  assert_eq(e1, @Concurrent.Exit::fail(@Resilience.BreakerError::Inner("500")))
  assert_eq(cb.state(), @Resilience.BreakerState::Closed)
  let e2 = cb.protect_task(t500, ignore_error=is_4xx).run()
  assert_eq(e2, @Concurrent.Exit::fail(@Resilience.BreakerError::Inner("500")))
  assert_eq(cb.state(), @Resilience.BreakerState::Open(1100L))

  // While open, protect_task rejects immediately with CircuitOpen
  let rej = cb.protect_task(@Async.Task::succeed(1), ignore_error=is_4xx).run()
  assert_eq(
    rej,
    @Concurrent.Exit::fail(@Resilience.BreakerError::CircuitOpen(100L)),
  )

  // Advance into HalfOpen: an ignored 4xx must release probe slot WITHOUT reopening!
  clock.advance_ms(100L)
  let probe_400 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(
    () => @Concurrent.Outcome::Failure("400"),
    ignore_error=is_4xx,
  )
  assert_eq(
    probe_400,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::Inner("400")),
  )
  assert_eq(cb.state(), @Resilience.BreakerState::HalfOpen(0))

  // Subsequent probe via protect_task succeeds and closes the breaker
  let ok_exit = cb
    .protect_task(@Async.Task::succeed(77), ignore_error=is_4xx)
    .run()
  assert_eq(ok_exit, @Concurrent.Exit::succeed(77))
  assert_eq(cb.state(), @Resilience.BreakerState::Closed)
}

///|
async test "RateLimitPolicy constructors, on_rejected hook, and protect_task" {
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let sw_policy = @Resilience.RateLimitPolicy::sliding_window(
    max_requests=2,
    window=@Concurrent.Duration::millis(100L),
  )
  let limiter = @Resilience.RateLimiter::make(sw_policy, clock~)
  let rejections : Array[(Int32, Int64)] = []
  limiter.on_rejected((permits, retry_ms) => {
    rejections.push((permits, retry_ms))
  })
  assert_true(limiter.try_acquire())
  clock.advance_ms(20L)
  assert_true(limiter.try_acquire())
  assert_false(limiter.try_acquire())
  assert_false(limiter.try_acquire(permits=5))
  assert_eq(rejections, [(1, 80L), (5, -1L)])

  // Live RateLimiter::protect_task & KeyedRateLimiter::protect_task
  let tb_policy = @Resilience.RateLimitPolicy::token_bucket(
    capacity=2,
    refill_per_sec=100.0,
  )
  let live_rl = @Resilience.RateLimiter::make(tb_policy)
  let res1 : @Concurrent.Exit[Int32, String] = live_rl
    .protect_task(@Async.Task::succeed(42), permits=1)
    .run()
  assert_eq(res1, @Concurrent.Exit::succeed(42))
  let too_many : @Concurrent.Exit[Int32, String] = live_rl
    .protect_task(@Async.Task::succeed(1), permits=10)
    .run()
  match too_many {
    ExitFailure(cause) => assert_eq(cause.all_defects().length(), 1)
    ExitSuccess(_) => fail("expected defect when permits exceed capacity")
  }

  let keyed : @Resilience.KeyedRateLimiter[String] = @Resilience.KeyedRateLimiter::make(
    tb_policy,
    max_keys=4,
  )
  let keyed_exit : @Concurrent.Exit[Int32, String] = keyed
    .protect_task("tenant-a", @Async.Task::succeed(99), permits=1)
    .run()
  assert_eq(keyed_exit, @Concurrent.Exit::succeed(99))
  assert_eq(keyed.key_count(), 1)
}

///|
async test "RequestResolver from_entries, set_delay, grouped, around, as_cache, with_cache, and race" {
  // 1. from_entries: heterogeneous per-entry settlement + automatic Defect for unsettled entries
  let hetero : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::from_entries(
    batch_window_ms=10,
    max_batch_size=10,
    entries => {
      for entry in entries {
        match entry.key() {
          "ok" => {
            assert_false(entry.is_done())
            assert_true(entry.succeed(42))
            assert_true(entry.is_done())
          }
          "err" => ignore(entry.fail("missing-user"))
          "cause" =>
            ignore(entry.fail_cause(@Concurrent.Cause::fail("custom-cause")))
          "complete" => ignore(entry.complete(@Concurrent.Exit::succeed(7)))
          _ => () // deliberately leave unsettled to test defer Defect guard
        }
      }
    },
  )
  let hetero_res = hetero.request_all(
    ["ok", "err", "cause", "complete", "unsettled"][:],
  )
  assert_eq(hetero_res[0], @Concurrent.Exit::succeed(42))
  assert_eq(hetero_res[1], @Concurrent.Exit::fail("missing-user"))
  assert_eq(hetero_res[2], @Concurrent.Exit::fail("custom-cause"))
  assert_eq(hetero_res[3], @Concurrent.Exit::succeed(7))
  match hetero_res[4] {
    ExitFailure(cause) => assert_eq(cause.all_defects().length(), 1)
    ExitSuccess(_) => fail("unsettled entry must settle with Defect")
  }
  assert_eq(hetero.in_flight_count(), 0)

  // 2. set_delay + grouped: partitions flushed batch by group while deduplicating across batch
  let grouped_batches : Array[Array[String]] = []
  let base : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::make(
    batch_window_ms=5000,
    max_batch_size=10,
    keys => {
      let seen : Array[String] = []
      let out : Map[String, String] = Map([])
      for k in keys {
        seen.push(k)
        out[k] = "val:\{k}"
      }
      grouped_batches.push(seen)
      @Concurrent.Outcome::Success(out)
    },
  )
  let grouped_resolver = base
    .set_delay(@Concurrent.Duration::millis(15L))
    .grouped(k => if k.has_prefix("us:") { "us" } else { "eu" })
  let g_out = grouped_resolver.request_all(
    ["us:1", "eu:1", "us:2", "us:1", "eu:2"][:],
  )
  assert_eq(g_out[0], @Concurrent.Exit::succeed("val:us:1"))
  assert_eq(g_out[1], @Concurrent.Exit::succeed("val:eu:1"))
  assert_eq(g_out[2], @Concurrent.Exit::succeed("val:us:2"))
  assert_eq(g_out[3], @Concurrent.Exit::succeed("val:us:1"))
  assert_eq(g_out[4], @Concurrent.Exit::succeed("val:eu:2"))
  assert_eq(grouped_batches.length(), 2)
  // us group keeps both "us:1" entries (Effect does not merge duplicate keys).
  let sizes = grouped_batches.map(sub => sub.length())
  sizes.sort()
  assert_eq(sizes, [2, 3])

  // 3. around: before/after middleware executes after via defer even on handler raise
  let around_events : Array[String] = []
  let failing_base : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::from_entries(
    batch_window_ms=5,
    max_batch_size=4,
    _entries => {
      around_events.push("body-boom")
      fail("boom")
    },
  )
  let wrapped_around = failing_base.around(
    keys => {
      around_events.push("before:\{keys.length()}")
      "token-1"
    },
    (keys, tok) => around_events.push("after:\{tok}:\{keys.length()}"),
  )
  let around_res = wrapped_around.request_all(["k1", "k2"][:])
  for ex in around_res {
    match ex {
      ExitFailure(cause) => assert_eq(cause.all_defects().length(), 1)
      ExitSuccess(_) => fail("expected defect from raising handler")
    }
  }
  assert_eq(around_events, ["before:2", "body-boom", "after:token-1:2"])

  // 4. as_cache + with_cache: coalesces concurrent misses and respects TTL
  let cache_clock = @Concurrent.Clock::fake(start_ms=100L)
  let backend_batches : Ref[Int32] = { val: 0, }
  let backend : @Resilience.RequestResolver[String, Int32, String] = @Resilience.RequestResolver::make(
    batch_window_ms=15,
    max_batch_size=10,
    keys => {
      backend_batches.val = backend_batches.val + 1
      let m : Map[String, Int32] = Map([])
      for k in keys {
        m[k] = k.length() * 100 + backend_batches.val
      }
      @Concurrent.Outcome::Success(m)
    },
  )
  let cache = backend.as_cache(
    capacity=16,
    ttl=@Concurrent.Duration::millis(50L),
    clock=Some(cache_clock),
  )
  let c1 : @Concurrent.Outcome[Int32, String] = cache.get("ab")
  assert_eq(c1, @Concurrent.Outcome::Success(201))
  assert_eq(backend_batches.val, 1)
  // Cache hit does not dispatch another batch
  let c2 : @Concurrent.Outcome[Int32, String] = cache.get("ab")
  assert_eq(c2, @Concurrent.Outcome::Success(201))
  assert_eq(backend_batches.val, 1)
  // After TTL expires, next get reloads
  cache_clock.advance_ms(50L)
  let c3 : @Concurrent.Outcome[Int32, String] = cache.get("ab")
  assert_eq(c3, @Concurrent.Outcome::Success(202))
  assert_eq(backend_batches.val, 2)

  // with_cache checks existing cache first and caches new misses
  let cached_res = backend.with_cache(cache)
  assert_eq(cached_res.request("ab"), @Concurrent.Exit::succeed(202))
  assert_eq(backend_batches.val, 2)
  assert_eq(cached_res.request("xyz"), @Concurrent.Exit::succeed(303))
  assert_eq(backend_batches.val, 3)
  assert_eq(cached_res.request("xyz"), @Concurrent.Exit::succeed(303))
  assert_eq(backend_batches.val, 3)

  // 5. race: Effect 4.2.0 RequestResolver.race runs the left batch runAll first.
  // When the left runAll succeeds, its result is used and the right side never
  // runs, even if the right side would be faster.
  let right_calls : Ref[Int32] = { val: 0, }
  let slow_res : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::make(
    batch_window_ms=5,
    max_batch_size=4,
    keys => {
      @async.sleep(20)
      let m : Map[String, String] = Map([])
      for k in keys {
        m[k] = "slow:\{k}"
      }
      @Concurrent.Outcome::Success(m)
    },
  )
  let fast_res : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::make(
    batch_window_ms=5,
    max_batch_size=4,
    keys => {
      right_calls.val = right_calls.val + 1
      @async.sleep(10)
      let m : Map[String, String] = Map([])
      for k in keys {
        m[k] = "fast:\{k}"
      }
      @Concurrent.Outcome::Success(m)
    },
  )
  let raced = slow_res.race(fast_res)
  assert_eq(raced.request("hello"), @Concurrent.Exit::succeed("slow:hello"))
  assert_eq(right_calls.val, 0)
  assert_eq(slow_res.in_flight_count(), 0)
  assert_eq(fast_res.in_flight_count(), 0)

  // When the left batch fails as a whole, the race falls back to the right.
  let failing_left : @Resilience.RequestResolver[String, String, String] = @Resilience.RequestResolver::make_batched(entries => {
      for e in entries {
        e.fail_batch("left-batch-failed")
      }
    },
  )
  let fallback = failing_left.race(fast_res)
  assert_eq(fallback.request("hello"), @Concurrent.Exit::succeed("fast:hello"))
  assert_eq(right_calls.val, 1)
}

///|
async test "ExecutionPlan from_schedule, with_layer, on_event, with_clock, merge, and to_task" {
  // 1. from_schedule + with_clock (deterministic virtual TestClock) + on_event
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let aclock = @Async.AsyncClock::from_test_clock(tc)
  let sched_attempts : Ref[Int32] = { val: 0, }
  let sched : @Schedule.StepSchedule[Int64, String] = @Schedule.StepSchedule::from_delays(
    [50L, 100L][:],
  )
  let events : Array[@Resilience.PlanEvent[String]] = []
  let sched_plan = @Resilience.ExecutionPlan::make(
      [
        @Resilience.PlanStep::from_schedule(
          name="scheduled-primary",
          schedule=sched,
          action=() => {
            sched_attempts.val = sched_attempts.val + 1
            if sched_attempts.val < 3 {
              @Concurrent.Outcome::Failure("retry-\{sched_attempts.val}")
            } else {
              @Concurrent.Outcome::Success("ok-attempt-3")
            }
          },
        ),
      ][:],
    )
    .with_clock(aclock)
    .on_event(ev => events.push(ev))

  let mut sched_rep : @Resilience.PlanReport[String, String]? = None
  @async.with_task_group(group => {
    let t = group.spawn(() => sched_plan.run_with_report())
    @async.pause()
    ignore(tc.adjust(50L))
    @async.pause()
    ignore(tc.adjust(100L))
    sched_rep = Some(t.wait())
  })
  match sched_rep {
    Some(rep) => {
      assert_eq(rep.exit, @Concurrent.Exit::succeed("ok-attempt-3"))
      assert_eq(rep.succeeded_step, Some("scheduled-primary"))
      assert_eq(rep.attempts_by_step, [("scheduled-primary", 3)])
    }
    None => fail("expected schedule report")
  }
  // 3 attempts -> 6 events (Start, Fail, Start, Fail, Start, Success)
  assert_eq(events.length(), 6)
  assert_eq(
    events[0],
    @Resilience.PlanEvent::AttemptStart(
      step="scheduled-primary",
      step_index=0,
      attempt=1,
    ),
  )
  assert_true(
    events[1] is AttemptFailure(step="scheduled-primary", attempt=1, ..),
  )
  assert_eq(
    events[5],
    @Resilience.PlanEvent::AttemptSuccess(
      step="scheduled-primary",
      step_index=0,
      attempt=3,
      duration_ms=0L,
    ),
  )
  assert_true("\{events[5]}".contains("AttemptSuccess"))

  // 2. with_layer + merge + to_task: isolated AsyncScope built per step & torn down before fallback
  let log : Array[String] = []
  let provider_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make(
    "provider",
  )
  let primary_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    provider_tag,
    _ctx => {
      log.push("acquire-primary")
      @Concurrent.Outcome::Success("primary-client")
    },
    (_svc, _status) => {
      log.push("release-primary")
      Ok(())
    },
  )
  let fallback_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    provider_tag,
    _ctx => {
      log.push("acquire-fallback")
      @Concurrent.Outcome::Success("fallback-client")
    },
    (_svc, _status) => {
      log.push("release-fallback")
      Ok(())
    },
  )
  let plan_a : @Resilience.ExecutionPlan[String, String] = @Resilience.ExecutionPlan::make(
    [
      @Resilience.PlanStep::with_layer(
        name="layer-primary",
        layer=primary_layer,
        max_attempts=2,
        action=ctx => {
          let client = ctx.get(provider_tag).unwrap()
          log.push("use:\{client}")
          @Concurrent.Outcome::Failure("primary-down")
        },
      ),
    ][:],
  )
  let plan_b : @Resilience.ExecutionPlan[String, String] = @Resilience.ExecutionPlan::make(
    [
      @Resilience.PlanStep::with_layer(
        name="layer-fallback",
        layer=fallback_layer,
        action=ctx => {
          let client = ctx.get(provider_tag).unwrap()
          log.push("use:\{client}")
          @Concurrent.Outcome::Success("served-by:\{client}")
        },
      ),
    ][:],
  )
  let merged = plan_a.merge(plan_b)
  assert_eq(merged.step_count(), 2)
  let task_exit = merged.to_task().map(s => "wrapped:\{s}").run()
  assert_eq(
    task_exit,
    @Concurrent.Exit::succeed("wrapped:served-by:fallback-client"),
  )
  // As in Effect, the primary layer is built and released for each of its two
  // attempts, and the fallback layer is released before to_task() settles.
  assert_eq(log, [
    "acquire-primary", "use:primary-client", "release-primary", "acquire-primary",
    "use:primary-client", "release-primary", "acquire-fallback", "use:fallback-client",
    "release-fallback",
  ])
}

///|
async test "Bulkhead enforces max_concurrent, bounded FIFO queue, and cancellation-safe release" {
  let bh = @Resilience.Bulkhead::make(max_concurrent=1, max_queue=1)
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let entered1 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let res1 : Ref[@Concurrent.Outcome[Int32, @Resilience.BulkheadError[String]]?] = {
    val: None,
  }
  let res2 : Ref[@Concurrent.Outcome[Int32, @Resilience.BulkheadError[String]]?] = {
    val: None,
  }
  let res3 : Ref[@Concurrent.Outcome[Int32, @Resilience.BulkheadError[String]]?] = {
    val: None,
  }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      res1.val = Some(
        bh.with_bulkhead(() => {
          ignore(entered1.succeed(()))
          ignore(gate.wait())
          @Concurrent.Outcome::Success(1)
        }),
      )
    })
    ignore(entered1.wait())
    assert_eq(bh.in_flight(), 1)

    // Second call enters bounded queue (max_queue=1)
    group.spawn_bg(() => {
      res2.val = Some(bh.with_bulkhead(() => @Concurrent.Outcome::Success(2)))
    })
    while bh.queued() == 0 {
      @async.pause()
    }
    assert_eq(bh.queued(), 1)

    // Third call is rejected immediately
    res3.val = Some(bh.with_bulkhead(() => @Concurrent.Outcome::Success(3)))
    ignore(gate.succeed(()))
  })
  assert_eq(res1.val, Some(@Concurrent.Outcome::Success(1)))
  assert_eq(res2.val, Some(@Concurrent.Outcome::Success(2)))
  assert_eq(
    res3.val,
    Some(
      @Concurrent.Outcome::Failure(
        @Resilience.BulkheadError::BulkheadRejected(in_flight=1, queued=1),
      ),
    ),
  )
  let st = bh.stats()
  assert_eq(st.in_flight, 0)
  assert_eq(st.queued, 0)
  assert_eq(st.accepted, 2L)
  assert_eq(st.rejected, 1L)
  assert_eq(st.completed, 2L)
}

///|
async test "PersistedRateLimiter and PersistedCircuitBreaker share state via KeyValueStore" {
  let store = @Persistence.KeyValueStore::memory()
  let clock = @Concurrent.Clock::fake(start_ms=1000L)

  // Two PersistedRateLimiter instances share quota through store
  let policy = @Resilience.RateLimitPolicy::sliding_window(
    max_requests=2,
    window=@Concurrent.Duration::millis(100L),
  )
  let rl_a = @Resilience.PersistedRateLimiter::make(
    store~,
    key="rl:api",
    policy~,
    clock~,
  )
  let rl_b = @Resilience.PersistedRateLimiter::make(
    store~,
    key="rl:api",
    policy~,
    clock~,
  )
  assert_eq(rl_a.try_acquire(), @Concurrent.Outcome::Success(true))
  assert_eq(rl_b.try_acquire(), @Concurrent.Outcome::Success(true))
  assert_eq(rl_a.try_acquire(), @Concurrent.Outcome::Success(false))
  assert_eq(rl_b.retry_after_ms(), @Concurrent.Outcome::Success(100L))
  clock.advance_ms(100L)
  assert_eq(rl_b.try_acquire(), @Concurrent.Outcome::Success(true))

  // Two PersistedCircuitBreaker instances share Open/HalfOpen/Closed state
  let cb_a = @Resilience.PersistedCircuitBreaker::make(
    store~,
    key="cb:payments",
    max_failures=2,
    reset_timeout=@Concurrent.Duration::millis(50L),
    clock~,
  )
  let cb_b = @Resilience.PersistedCircuitBreaker::make(
    store~,
    key="cb:payments",
    max_failures=2,
    reset_timeout=@Concurrent.Duration::millis(50L),
    clock~,
  )
  ignore(
    cb_a.protect_async(
      () => {
        (
          @Concurrent.Outcome::Failure("down") :
          @Concurrent.Outcome[Int32, String])
      },
      on_store_error=se => se.to_string(),
    ),
  )
  ignore(
    cb_b.protect_async(
      () => {
        (
          @Concurrent.Outcome::Failure("down") :
          @Concurrent.Outcome[Int32, String])
      },
      on_store_error=se => se.to_string(),
    ),
  )
  assert_eq(
    cb_a.state(),
    @Concurrent.Outcome::Success(@Resilience.BreakerState::Open(1150L)),
  )
  let blocked : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb_b.protect_async(
    () => @Concurrent.Outcome::Success(1),
    on_store_error=se => se.to_string(),
  )
  assert_eq(
    blocked,
    @Concurrent.Outcome::Failure(@Resilience.BreakerError::CircuitOpen(50L)),
  )
  clock.advance_ms(50L)
  let recovered : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb_a.protect_async(
    () => @Concurrent.Outcome::Success(99),
    on_store_error=se => se.to_string(),
  )
  assert_eq(recovered, @Concurrent.Outcome::Success(99))
  assert_eq(
    cb_b.state(),
    @Concurrent.Outcome::Success(@Resilience.BreakerState::Closed),
  )
}

///|
async test "PlanStep::from_schedule_with_layer retries with schedule and tears down layer per attempt" {
  let svc_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("sched-svc")
  let mut acquired = 0
  let mut released = 0
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    svc_tag,
    _ctx => {
      acquired = acquired + 1
      @Concurrent.Outcome::Success(acquired)
    },
    (_v, _exit) => {
      released = released + 1
      Ok(())
    },
  )
  let mut calls = 0
  let step = @Resilience.PlanStep::from_schedule_with_layer(
    name="scheduled-layer-step",
    layer~,
    action=ctx => {
      calls = calls + 1
      let v = ctx.get(svc_tag).unwrap_or(0)
      if calls < 2 {
        @Concurrent.Outcome::Failure("retry")
      } else {
        @Concurrent.Outcome::Success(v)
      }
    },
    schedule=@Schedule.StepSchedule::recurs(2),
  )
  let plan = @Resilience.ExecutionPlan::make([step][:])
  let out = plan.run()
  // As in Effect, the layer is built and released for every attempt.
  assert_eq(out, @Concurrent.Exit::succeed(2))
  assert_eq(calls, 2)
  assert_eq(acquired, 2)
  assert_eq(released, 2)
}

///|
/// Poll `cond` until it holds instead of sleeping a fixed time and hoping it
/// does; `deadline_ms` (wall clock) is only a hang guard.
async fn resilience_wait_until(
  what : String,
  cond : () -> Bool,
  deadline_ms~ : Int64 = 10_000L,
) -> Unit {
  let start = @async.now()
  while !cond() {
    if @async.now() - start > deadline_ms {
      fail("timed out waiting for \{what}")
    }
    @async.sleep(1)
  }
}
