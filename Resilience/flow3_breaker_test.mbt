///|
async test "PersistedCircuitBreaker: a slow success admitted before the trip does not close it" {
  let store = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let clock = tc.as_clock()
  let cb = @Resilience.PersistedCircuitBreaker::make(
    store~,
    key="cb:slow",
    max_failures=2,
    reset_timeout=@Concurrent.Duration::millis(100L),
    clock~,
  )
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let slow_out : Ref[
    @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]]?,
  ] = Ref(None)
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      slow_out.val = Some(
        cb.protect_async(
          () => {
            ignore(started.succeed(()))
            ignore(gate.wait())
            @Concurrent.Outcome::Success(1)
          },
          on_store_error=se => se.to_string(),
        ),
      )
    })
    ignore(started.wait())
    for _ in 0..<2 {
      let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(
        () => @Concurrent.Outcome::Failure("down"),
        on_store_error=se => se.to_string(),
      )
      assert_true(r is Failure(Inner(_)))
    }
    assert_eq(cb.state(), @Concurrent.Outcome::Success(Open(1100L)))
    ignore(gate.succeed(()))
  })
  assert_eq(slow_out.val, Some(@Concurrent.Outcome::Success(1)))
  // The stale success must not close the freshly opened breaker.
  assert_eq(cb.state(), @Concurrent.Outcome::Success(Open(1100L)))
}

///|
async test "PersistedCircuitBreaker: a slow failure after the trip does not extend the open window" {
  let store = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let cb = @Resilience.PersistedCircuitBreaker::make(
    store~,
    key="cb:slow-fail",
    max_failures=2,
    reset_timeout=@Concurrent.Duration::millis(100L),
    backoff_factor=2.0,
    clock=tc.as_clock(),
  )
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      ignore(
        (
          cb.protect_async(
            () => {
              ignore(started.succeed(()))
              ignore(gate.wait())
              @Concurrent.Outcome::Failure("late")
            },
            on_store_error=se => se.to_string(),
          ) : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]]),
      )
    })
    ignore(started.wait())
    for _ in 0..<2 {
      ignore(
        (
          cb.protect_async(() => @Concurrent.Outcome::Failure("down"), on_store_error=se => {
            se.to_string()
          }) : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]]),
      )
    }
    assert_eq(cb.state(), @Concurrent.Outcome::Success(Open(1100L)))
    ignore(tc.adjust(10L))
    ignore(gate.succeed(()))
  })
  assert_eq(cb.state(), @Concurrent.Outcome::Success(Open(1100L)))
}

///|
async test "CircuitBreaker: a slow success admitted before the trip does not close it" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let cb = @Resilience.CircuitBreaker::make(
    max_failures=2,
    reset_timeout=100L,
    clock=tc.as_clock(),
  )
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
          ignore(started.succeed(()))
          ignore(gate.wait())
          @Concurrent.Outcome::Success(1)
        },
      )
      assert_eq(r, @Concurrent.Outcome::Success(1))
    })
    ignore(started.wait())
    for _ in 0..<2 {
      let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(() => {
          @Concurrent.Outcome::Failure("down")
        },
      )
      assert_true(r is Failure(Inner(_)))
    }
    assert_true(cb.is_open())
    ignore(gate.succeed(()))
  })
  assert_true(cb.is_open())
}
