///|
/// Regression and edge-case tests for State (second deep audit pass): Resource
/// auto-refresh teardown is bounded by the cleanup timeout.
async test "Resource::auto_refresh close is bounded while a refresh is stuck in acquire" {
  let tc = @Concurrent.TestClock::new()
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let scope = @Async.AsyncScope::new(clock~)
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let calls : Array[Int32] = [0]
  @async.with_task_group(group => {
    let res : @State.Resource[Int32, String] = match
      @State.Resource::auto_refresh(
        group,
        scope,
        _gen => {
          calls[0] += 1
          if calls[0] > 1 {
            // The refresh blocks (acquire runs protected from cancellation).
            ignore(gate.wait())
          }
          @Concurrent.Outcome::Success(calls[0])
        },
        @Schedule.StepSchedule::spaced(10L),
        clock~,
        cleanup_timeout_ms=50,
      ) {
      Success(r) => r
      _ => fail("expected auto_refresh to succeed")
    }
    let mut guard_steps = 0
    while calls[0] < 2 && guard_steps < 1000 {
      ignore(tc.adjust(10L))
      @async.pause()
      guard_steps += 1
    }
    assert_eq(calls[0], 2)
    let closing = group.spawn(() => res.close())
    guard_steps = 0
    while closing.try_wait() is None && guard_steps < 1000 {
      ignore(tc.adjust(10L))
      @async.pause()
      guard_steps += 1
    }
    // Regression: the refresher was awaited under protect_from_cancel, so close hung
    // until the stuck acquire finished instead of timing out after 50ms.
    let failures = closing.wait()
    assert_true(failures.iter().any(cf => cf.timed_out))
    assert_eq(res.get(), 1)
    ignore(gate.succeed(()))
  })
  assert_eq(scope.close_sequential(Succeeded, 0), [])
}

///|
async test "PartitionedSemaphore: an oversized waiter does not block try_acquire, release saturates" {
  let sem : @State.PartitionedSemaphore[String] = @State.PartitionedSemaphore::new(
    2,
  )
  @async.with_task_group(group => {
    let big = group.spawn(allow_failure=true, () => sem.acquire("k", 3))
    @async.pause()
    // Regression: the never-satisfiable 3-permit waiter made try_acquire fail forever.
    assert_true(sem.try_acquire("k", 1))
    let out : @Concurrent.Outcome[Int32?, String] = sem.with_permits_if_available(
      "k",
      1,
      () => Success(7),
    )
    assert_eq(out, Success(Some(7)))
    assert_eq(sem.available_permits("k"), 1)
    // Regression: `available + permits` wrapped negative for huge releases.
    sem.release("k", 2147483647)
    assert_eq(sem.available_permits("k"), 2)
    assert_true(big.try_wait() is None)
    big.cancel()
  })
  // The cancelled oversized waiter is removed and the idle key evicted.
  assert_eq(sem.active_keys(), 0)
}

///|
async test "AsyncPool::with_item invalidate_on_error destroys the item, success keeps it" {
  let created : Array[Int32] = [0]
  let destroyed : Array[Int32] = []
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
    max_size=1,
    acquire=() => {
      created[0] += 1
      Success(created[0])
    },
    destroy=item => destroyed.push(item),
  )
  let ok : @Concurrent.Outcome[Int32, String] = pool.with_item(
    item => Success(item * 10),
    invalidate_on_error=true,
  )
  assert_eq(ok, Success(10))
  assert_eq(pool.stats().idle, 1)
  // A failing body with invalidate_on_error destroys the item instead of reusing it.
  let bad : @Concurrent.Outcome[Int32, String] = pool.with_item(
    _ => Failure("broken"),
    invalidate_on_error=true,
  )
  assert_eq(bad, Failure("broken"))
  assert_eq(destroyed, [1])
  assert_eq(pool.stats().idle, 0)
  // Without the flag a failure returns the (fresh) item to the pool.
  let bad2 : @Concurrent.Outcome[Int32, String] = pool.with_item(_ => {
    Failure("x")
  })
  assert_eq(bad2, Failure("x"))
  assert_eq(created[0], 2)
  assert_eq(pool.stats().idle, 1)
  assert_eq(pool.stats().in_use, 0)
  assert_eq(pool.shutdown(), 1)
  assert_eq(destroyed, [1, 2])
}

///|
async test "AsyncPool: cancelling with_item returns the item; shutdown destroys leased items on release" {
  let destroyed : Array[Int32] = []
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
    max_size=1,
    acquire=() => Success(1),
    destroy=item => destroyed.push(item),
  )
  @async.with_task_group(group => {
    let user = group.spawn(() => {
      let out : @Concurrent.Outcome[Int32, String] = pool.with_item(_ => {
        @async.sleep(1_000_000)
        Success(0)
      })
      out
    })
    @async.pause()
    assert_eq(pool.stats().in_use, 1)
    // A second borrower parks behind the single item.
    let waiter = group.spawn(() => {
      let out : @Concurrent.Outcome[Int32, String] = pool.with_item(item => {
        Success(item + 100)
      })
      out
    })
    @async.pause()
    assert_eq(pool.stats().pending_waiters, 1)
    user.cancel()
    assert_true(waiter.wait() is Success(101))
  })
  assert_eq(pool.stats().in_use, 0)
  assert_eq(pool.stats().pending_waiters, 0)
  assert_eq(destroyed, [])
  // Shutdown while an item is leased: destroyed when the lease is released.
  let scope = @Async.AsyncScope::new()
  assert_eq(pool.get_scoped(scope), Success(1))
  assert_eq(pool.shutdown(), 0)
  assert_true(pool.is_shutdown())
  assert_eq(scope.close_sequential(Succeeded, 0), [])
  assert_eq(destroyed, [1])
  let after : @Concurrent.Outcome[Int32, String] = pool.with_item(_ => {
    Success(0)
  })
  assert_true(after is Interrupted(Shutdown(_)))
}
