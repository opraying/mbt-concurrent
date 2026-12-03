///|
async fn ra_settle() -> Unit {
  for _ in 0..<20 {
    @async.pause()
  }
}

///|
async test "deep audit CircuitBreaker: full transition cycle with backoff and cancelled half-open probe" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = tc.as_clock()
  let cb = @Resilience.CircuitBreaker::make(
    max_failures=1,
    reset_timeout=100L,
    backoff_factor=2.0,
    max_reset_timeout=@Concurrent.Duration::millis(1_000L),
    half_open_max_calls=1,
    clock~,
  )
  let fail_call : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      Failure("e")
    },
  )
  assert_eq(fail_call, Failure(Inner("e")))
  assert_eq(cb.state(), Open(100L))
  assert_eq(cb.retry_after_ms(), 100L)
  ignore(tc.adjust(100L))
  // A cancelled half-open probe must free its slot and count as neither
  // success nor failure-to-close.
  @async.with_task_group(g => {
    let probe = g.spawn(allow_failure=true, () => {
      let o : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
          @async.sleep(60_000)
          Success(1)
        },
      )
      o
    })
    ra_settle()
    assert_true(cb.is_half_open())
    // Concurrent call while the single probe slot is taken is rejected.
    let rejected : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
        Success(2)
      },
    )
    assert_eq(rejected, Failure(HalfOpenRejected))
    probe.cancel()
  })
  // The slot is free again: a new probe runs and closes the breaker.
  let ok : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      Success(3)
    },
  )
  assert_eq(ok, Success(3))
  assert_true(cb.is_closed())
  // Re-tripping once the breaker has stayed closed for as long as it was last
  // open restarts backoff from the base timeout (Effect 4.2.0).
  ignore(tc.adjust(100L))
  let again : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      Failure("again")
    },
  )
  assert_eq(again, Failure(Inner("again")))
  assert_true(cb.is_open())
  assert_eq(cb.retry_after_ms(), 100L)
  ignore(tc.adjust(100L))
  // A failed probe re-opens with a doubled timeout.
  let probe_fail : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
      Failure("probe")
    },
  )
  assert_eq(probe_fail, Failure(Inner("probe")))
  assert_eq(cb.retry_after_ms(), 200L)
  let rejected_open : @Concurrent.Outcome[
    Int32,
    @Resilience.BreakerError[String],
  ] = cb.protect_async(() => Success(0))
  match rejected_open {
    Failure(CircuitOpen(ms)) => assert_eq(ms, 200L)
    other => fail("expected CircuitOpen, got \{other}")
  }
}

///|
async test "deep audit Bulkhead: queued waiter cancellation and handoff never leak slots" {
  let bh = @Resilience.Bulkhead::make(max_concurrent=1, max_queue=2)
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let order : Array[String] = []
  @async.with_task_group(g => {
    let holder = g.spawn(() => {
      let o : @Concurrent.Outcome[Unit, @Resilience.BulkheadError[Unit]] = bh.with_bulkhead(() => {
          ignore(gate.wait())
          order.push("holder")
          Success(())
        },
      )
      o
    })
    ra_settle()
    let a = g.spawn(allow_failure=true, () => {
      let o : @Concurrent.Outcome[Unit, @Resilience.BulkheadError[Unit]] = bh.with_bulkhead(() => {
          order.push("a")
          Success(())
        },
      )
      o
    })
    let b = g.spawn(() => {
      let o : @Concurrent.Outcome[Unit, @Resilience.BulkheadError[Unit]] = bh.with_bulkhead(() => {
          order.push("b")
          Success(())
        },
      )
      o
    })
    ra_settle()
    assert_eq(bh.queued(), 2)
    // Queue full: immediate rejection.
    let c : @Concurrent.Outcome[Unit, @Resilience.BulkheadError[Unit]] = bh.with_bulkhead(() => {
        Success(())
      },
    )
    assert_eq(c, Failure(BulkheadRejected(in_flight=1, queued=2)))
    // Release the holder and cancel `a` in the same tick: `a` was granted the
    // slot but never ran, so the slot must be handed on to `b`.
    ignore(gate.succeed(()))
    a.cancel()
    assert_eq(holder.wait(), Success(()))
    assert_eq(b.wait(), Success(()))
  })
  assert_eq(bh.in_flight(), 0)
  assert_eq(bh.queued(), 0)
  assert_true(!order.contains("a"))
  assert_eq(order.filter(s => s == "b").length(), 1)
  let s = bh.stats()
  assert_eq(s.rejected, 1L)
  // A fresh call proceeds immediately afterwards.
  let d : @Concurrent.Outcome[Int32, @Resilience.BulkheadError[Unit]] = bh.with_bulkhead(() => {
      Success(7)
    },
  )
  assert_eq(d, Success(7))
}

///|
async test "deep audit RateLimiter: token bucket refill and cancelled acquire on a TestClock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let rl = @Resilience.RateLimiter::new(
    TokenBucket(capacity=2, refill_per_sec=1.0),
    async_clock=ac,
  )
  assert_true(rl.try_acquire())
  assert_true(rl.try_acquire())
  assert_true(!rl.try_acquire())
  assert_eq(rl.retry_after_ms(), 1_000L)
  assert_eq(rl.retry_after_ms(permits=3), -1L)
  // A cancelled waiter consumes nothing.
  @async.with_task_group(g => {
    let w = g.spawn(allow_failure=true, () => rl.acquire_async())
    ra_settle()
    w.cancel()
  })
  ignore(tc.adjust(1_000L))
  assert_true(rl.try_acquire())
  assert_true(!rl.try_acquire())
  // A parked waiter is released exactly when the token is refilled.
  @async.with_task_group(g => {
    let w = g.spawn(() => rl.acquire_async())
    ra_settle()
    ignore(tc.adjust(999L))
    ra_settle()
    assert_true(!rl.try_acquire())
    ignore(tc.adjust(1L))
    assert_eq(w.wait(), true)
  })
  // Sliding window: permits free up exactly one window after use.
  let sw = @Resilience.RateLimiter::new(
    SlidingWindow(max_requests=2, window_ms=100L),
    clock=tc.as_clock(),
  )
  assert_true(sw.try_acquire(permits=2))
  assert_true(!sw.try_acquire())
  ignore(tc.adjust(99L))
  assert_true(!sw.try_acquire())
  ignore(tc.adjust(1L))
  assert_true(sw.try_acquire(permits=2))
}

///|
async test "deep audit RequestResolver: max_batch_size splits batches and a cancelled caller does not fail its batch" {
  let batches : Array[Array[Int32]] = []
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let rr : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::make_batched(
    entries => {
      batches.push(entries.iter().map(e => e.key()).to_array())
      ignore(gate.wait())
      for e in entries {
        ignore(e.succeed(e.key() * 10))
      }
    },
    max_batch_size=2,
  )
  let results : Array[@Concurrent.Exit[Int32, String]?] = Array::make(3, None)
  @async.with_task_group(g => {
    let t0 = g.spawn_bg(() => results[0] = Some(rr.request(1)))
    ignore(t0)
    let cancelled = g.spawn(allow_failure=true, () => rr.request(2))
    g.spawn_bg(() => results[2] = Some(rr.request(3)))
    ra_settle()
    cancelled.cancel()
    ra_settle()
    ignore(gate.succeed(()))
  })
  assert_eq(results[0], Some(@Concurrent.Exit::succeed(10)))
  assert_eq(results[2], Some(@Concurrent.Exit::succeed(30)))
  assert_eq(rr.in_flight_count(), 0)
  // A follow-up request for the cancelled key starts cleanly.
  assert_eq(rr.request(2), @Concurrent.Exit::succeed(20))
}
