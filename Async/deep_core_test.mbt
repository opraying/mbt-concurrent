///|
/// Regression and edge-case tests for Async primitives (deep core audit): semaphore fairness
/// and overflow, FiberHandle/FiberMap replacement races, scoped Env restore, RcRef eviction
/// after its group ended, forever/schedule yielding, fiber self-interrupt, negative
/// durations, and race/timeout/all loser cleanup.
async test "MultiSemaphore: a request larger than capacity does not block smaller ones" {
  let sem = @Async.MultiSemaphore::new(2)
  @async.with_task_group(group => {
    let big = group.spawn(allow_failure=true, () => sem.acquire(3))
    @async.pause()
    // Regression: the parked 3-permit waiter blocked every later request forever.
    assert_true(sem.try_acquire(1))
    assert_true(sem.acquire(1))
    assert_eq(sem.available_permits(), 0)
    sem.release(2)
    assert_eq(sem.available_permits(), 2)
    assert_false(big.try_wait() is Some(_))
    // Growing the capacity makes the big waiter satisfiable again.
    sem.resize(3)
    assert_true(big.wait())
    assert_eq(sem.available_permits(), 0)
    sem.release(3)
  })
  assert_eq(sem.available_permits(), 3)
}

///|
async test "MultiSemaphore: release saturates and cancelled waiters leak no permits" {
  let sem = @Async.MultiSemaphore::new(2)
  // Regression: available + n wrapped negative for huge n.
  sem.release(2147483647)
  assert_eq(sem.available_permits(), 2)
  assert_true(sem.try_acquire(2))
  @async.with_task_group(group => {
    let waiter = group.spawn(allow_failure=true, () => sem.acquire(1))
    @async.pause()
    waiter.cancel()
    @async.pause()
    sem.release(2)
    assert_eq(sem.available_permits(), 2)
    // A body cancelled while holding permits returns them.
    let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    let holder = group.spawn(allow_failure=true, () => {
      let out : @Concurrent.Outcome[Unit, String] = sem.with_permits(2, () => {
        ignore(gate.wait())
        Success(())
      })
      out
    })
    @async.pause()
    assert_eq(sem.available_permits(), 0)
    holder.cancel()
    ignore(holder.try_wait())
    @async.pause()
    @async.pause()
    assert_eq(sem.available_permits(), 2)
  })
  // Strict FIFO among satisfiable waiters: a 2-permit waiter is not overtaken by 1s.
  let fifo = @Async.MultiSemaphore::new(2)
  let order : Array[String] = []
  @async.with_task_group(group => {
    assert_true(fifo.try_acquire(2))
    group.spawn_bg(() => {
      ignore(fifo.acquire(2))
      order.push("two")
      fifo.release(2)
    })
    @async.pause()
    group.spawn_bg(() => {
      ignore(fifo.acquire(1))
      order.push("one")
      fifo.release(1)
    })
    @async.pause()
    assert_false(fifo.try_acquire(1))
    fifo.release(1)
    @async.pause()
    assert_eq(order, [])
    fifo.release(1)
  })
  assert_eq(order, ["two", "one"])
}

///|
test "MultiSemaphore resize below in-use count never goes negative" {
  // Regression: resize only clamped the upper bound, so shrinking below the
  // in-use count drove `available` negative (e.g. avail 2, delta -5 -> -3),
  // breaking 0 <= available <= max and losing permits on later releases.
  let sem = @Async.MultiSemaphore::new(10)
  assert_true(sem.try_acquire(8))
  assert_eq(sem.available_permits(), 2)
  sem.resize(5)
  assert_eq(sem.available_permits(), 0)
  assert_false(sem.try_acquire(1))
  sem.release(3)
  assert_eq(sem.available_permits(), 3)
  sem.release(2147483647)
  assert_eq(sem.available_permits(), 5)
  sem.resize(0)
  assert_eq(sem.available_permits(), 0)
  sem.resize(4)
  assert_eq(sem.available_permits(), 4)
}

///|
async test "FiberHandle::run(wait_previous) replaces a task installed during its wait" {
  let handle : @Async.FiberHandle[Int32, String] = @Async.FiberHandle::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    // P only finishes its teardown once `gate` opens.
    ignore(
      handle.run(group, () => {
        @async.protect_from_cancel(() => ignore(gate.wait()))
        Success(0)
      }),
    )
    let c1_task : Ref[@async.Task[@Concurrent.Outcome[Int32, String]]?] = {
      val: None,
    }
    group.spawn_bg(() => {
      c1_task.val = Some(
        handle.run(
          group,
          () => {
            @async.sleep(1_000_000)
            Success(1)
          },
          wait_previous=true,
        ),
      )
    })
    @async.pause()
    // C2 installs T2 while C1 is still waiting for P's teardown.
    let t2 = handle.run(group, () => {
      @async.sleep(1_000_000)
      Success(2)
    })
    ignore(gate.succeed(()))
    let t2_out = t2.wait()
    // Regression: T2 used to be orphaned (never cancelled, still counted in flight).
    assert_true(t2_out is Interrupted(_))
    while c1_task.val is None {
      @async.pause()
    }
    assert_eq(handle.in_flight_count(), 1)
    assert_true(
      handle.get() is Some(t) && physical_equal(t, c1_task.val.unwrap()),
    )
    assert_true(handle.cancel_and_wait())
    assert_eq(handle.in_flight_count(), 0)
  })
}

///|
async test "FiberMap::run(wait_previous) replaces a task installed under the same key" {
  let fmap : @Async.FiberMap[String, Int32, String] = @Async.FiberMap::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    ignore(
      fmap.run(group, "k", () => {
        @async.protect_from_cancel(() => ignore(gate.wait()))
        Success(0)
      }),
    )
    let done : Ref[Bool] = { val: false, }
    group.spawn_bg(() => {
      ignore(
        fmap.run(
          group,
          "k",
          () => {
            @async.sleep(1_000_000)
            Success(1)
          },
          wait_previous=true,
        ),
      )
      done.val = true
    })
    @async.pause()
    let t2 = fmap.run(group, "k", () => {
      @async.sleep(1_000_000)
      Success(2)
    })
    ignore(gate.succeed(()))
    assert_true(t2.wait() is Interrupted(_))
    while !done.val {
      @async.pause()
    }
    assert_eq(fmap.in_flight_count(), 1)
    assert_eq(fmap.size(), 1)
    assert_eq(fmap.clear(), 1)
    assert_true(fmap.await_empty())
    assert_eq(fmap.in_flight_count(), 0)
  })
}

///|
async test "update_service_scoped restores a concurrency configured through Env::make" {
  let env_ref : Ref[@Async.Env] = {
    val: @Async.Env::make(concurrency=Bounded(4)),
  }
  assert_eq(
    env_ref.val.service_option(@Async.current_concurrency),
    Some(Bounded(4)),
  )
  let scope = @Async.AsyncScope::new()
  let updated : @Concurrent.Outcome[@Async.Env, String] = scope.update_service_scoped(
    env_ref,
    @Async.current_concurrency,
    _ => Bounded(1),
  )
  assert_true(updated is Success(_))
  assert_eq(env_ref.val.concurrency(), Bounded(1))
  ignore(scope.close_sequential(Succeeded, 0))
  // Regression: closing the scope reset the policy to Unbounded.
  assert_eq(env_ref.val.concurrency(), Bounded(4))
  // The default policy is still "not overridden".
  let plain = @Async.Env::make()
  assert_eq(plain.service_option(@Async.current_concurrency), None)
  assert_eq(plain.concurrency(), Unbounded)
}

///|
async test "AsyncRcRef idle eviction after its task group ended does not abort" {
  let tc = @Concurrent.TestClock::new()
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let released : Ref[Int32] = { val: 0, }
  let borrower = @Async.AsyncScope::new(clock~)
  let holder : Ref[@Async.AsyncRcRef[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let rc : @Async.AsyncRcRef[Int32, String] = @Async.AsyncRcRef::new(
      () => Success(42),
      _ => {
        released.val = released.val + 1
        Ok(())
      },
      idle_ttl_ms=1000L,
      clock~,
      group~,
    )
    assert_eq(rc.get_scoped(borrower), Success(42))
    holder.val = Some(rc)
  })
  let rc = holder.val.unwrap()
  // Regression: releasing the borrow spawned the idle timer into the dead group (abort).
  ignore(borrower.close_sequential(Succeeded, 0))
  assert_true(rc.is_acquired())
  assert_eq(rc.ref_count(), 0)
  ignore(tc.adjust(1000L))
  // No proactive eviction any more; lazy eviction still releases it.
  assert_true(rc.evict_expired())
  assert_eq(released.val, 1)
  assert_false(rc.is_acquired())
}

///|
async test "AsyncRcMap idle eviction after its task group ended does not abort" {
  let tc = @Concurrent.TestClock::new()
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let released : Array[String] = []
  let borrower = @Async.AsyncScope::new(clock~)
  let holder : Ref[@Async.AsyncRcMap[String, Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let m : @Async.AsyncRcMap[String, Int32, String] = @Async.AsyncRcMap::new(
      k => Success(k.length()),
      (k, _) => {
        released.push(k)
        Ok(())
      },
      idle_ttl_ms=500L,
      clock~,
      group~,
    )
    assert_eq(m.get_scoped(borrower, "abc"), Success(3))
    holder.val = Some(m)
  })
  let m = holder.val.unwrap()
  ignore(borrower.close_sequential(Succeeded, 0))
  assert_true(m.contains("abc"))
  assert_false(m.touch("missing"))
  ignore(tc.adjust(500L))
  assert_eq(m.evict_expired(), 1)
  assert_eq(released, ["abc"])
}

///|
async test "forever and Task::forever yield, so a timeout can stop a synchronous body" {
  let n : Ref[Int32] = { val: 0, }
  // Regression: a body that never suspends spun forever and starved the timer.
  let out : @Concurrent.Outcome[Unit, String] = @Async.timeout(20, () => {
    @Async.forever(() => {
      n.val = n.val + 1
      @Concurrent.Outcome::Success(())
    })
  })
  assert_eq(out, Interrupted(TimedOut(20L)))
  assert_true(n.val > 0)
  let m : Ref[Int32] = { val: 0, }
  let task : @Async.Task[Unit, String] = @Async.Task::sync(() => {
      m.val = m.val + 1
    })
    .forever()
    .timeout(20)
  assert_true(task.run() is ExitFailure(_))
  assert_true(m.val > 0)
  // schedule_from with zero delays yields as well.
  let k : Ref[Int32] = { val: 0, }
  let scheduled : @Async.Task[Int32, String] = @Async.Task::sync(() => {
      k.val = k.val + 1
      k.val
    })
    .schedule_from(0, _ => Continue(@Concurrent.Duration::zero(), 0))
    .timeout(20)
  assert_true(scheduled.run() is ExitFailure(_))
  assert_true(k.val > 0)
}

///|
async test "Fiber::interrupt on itself returns instead of aborting" {
  @async.with_task_group(group => {
    let me : Ref[@Async.Fiber[Int32, String]?] = { val: None, }
    let self_exit : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
    let reached_end : Ref[Bool] = { val: false, }
    let fiber : @Async.Fiber[Int32, String] = @Async.Fiber::fork(group, () => {
      while me.val is None {
        @async.pause()
      }
      // Regression: waiting for its own termination aborted the process.
      self_exit.val = Some(me.val.unwrap().interrupt())
      @async.pause()
      reached_end.val = true
      ExitSuccess(1)
    })
    me.val = Some(fiber)
    let exit = fiber.join()
    assert_true(exit is ExitFailure(c) && c.has_interrupt())
    assert_true(self_exit.val is Some(ExitFailure(_)))
    assert_false(reached_end.val)
    assert_true(fiber.is_done())
  })
}

///|
async test "negative durations elapse immediately for sleep and timeouts" {
  let neg_inf = @Concurrent.Duration::negative_infinity()
  // Regression: -Infinity used to park forever.
  assert_true(@Async.sleep(neg_inf))
  assert_true(@Async.sleep(@Concurrent.Duration::seconds(1L).negate()))
  let ran : Ref[Bool] = { val: false, }
  let out : @Concurrent.Outcome[Int32, String] = @Async.timeout(neg_inf, () => {
    ran.val = true
    Success(1)
  })
  // Regression: -Infinity disabled the timeout entirely.
  assert_eq(out, Interrupted(TimedOut(0L)))
  assert_false(ran.val)
  let out2 : @Concurrent.Outcome[Int32, String] = @Async.timeout(
    @Concurrent.Duration::millis(5L).negate(),
    () => Success(1),
  )
  assert_eq(out2, Interrupted(TimedOut(0L)))
  let ex : @Concurrent.Exit[Int32, String] = @Async.timeout_exit(neg_inf, () => {
    ExitSuccess(1)
  })
  assert_true(ex is ExitFailure(_))
  let tc = @Concurrent.TestClock::new()
  assert_true(@Async.AsyncClock::from_test_clock(tc).sleep(neg_inf))
  assert_eq(tc.pending_count(), 0)
}

///|
async test "race, timeout and all_concurrent tear losers down before returning" {
  let loser_cleaned : Ref[Bool] = { val: false, }
  let raced : @Concurrent.Outcome[String, String] = @Async.race(
    () => {
      defer {
        loser_cleaned.val = true
      }
      @async.sleep(1_000_000)
      Success("slow")
    },
    () => Success("fast"),
  )
  assert_eq(raced, Success("fast"))
  assert_true(loser_cleaned.val)
  let body_cleaned : Ref[Bool] = { val: false, }
  let timed : @Concurrent.Outcome[Int32, String] = @Async.timeout(10, () => {
    defer {
      body_cleaned.val = true
    }
    @async.sleep(1_000_000)
    Success(1)
  })
  assert_eq(timed, Interrupted(TimedOut(10L)))
  assert_true(body_cleaned.val)
  let siblings_cleaned : Ref[Int32] = { val: 0, }
  let siblings_started : Ref[Int32] = { val: 0, }
  let tasks : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => {
      siblings_started.val = siblings_started.val + 1
      defer {
        siblings_cleaned.val = siblings_cleaned.val + 1
      }
      @async.sleep(1_000_000)
      Success(1)
    },
    () => Failure("boom"),
    () => {
      siblings_started.val = siblings_started.val + 1
      defer {
        siblings_cleaned.val = siblings_cleaned.val + 1
      }
      @async.sleep(1_000_000)
      Success(3)
    },
  ]
  let all = @Async.all_concurrent(tasks[:])
  assert_eq(all, Failure("boom"))
  // Every sibling that started was cancelled and fully torn down before returning
  // (a sibling may legitimately never start once the failure cancelled the group).
  assert_true(siblings_started.val >= 1)
  assert_eq(siblings_cleaned.val, siblings_started.val)
  // A bounded concurrency of 1 never starts items after the failure.
  let started : Array[Int32] = []
  let seq = @Async.for_each_concurrent([1, 2, 3][:], concurrency=Bounded(1), (
    x,
    _,
  ) => {
    started.push(x)
    if x == 2 {
      @Concurrent.Outcome::Failure("stop at 2")
    } else {
      Success(x)
    }
  })
  assert_eq(seq, Failure("stop at 2"))
  assert_eq(started, [1, 2])
}

///|
async test "Deferred completes once and Latch gates waiters" {
  let d : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d.succeed(1))
  assert_false(d.fail("late"))
  assert_eq(d.wait(), ExitSuccess(1))
  assert_eq(d.poll(), Some(ExitSuccess(1)))
  let latch = @Async.Latch::new()
  let passed : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for _ in 0..<3 {
      group.spawn_bg(() => if latch.wait() { passed.val = passed.val + 1 })
    }
    @async.pause()
    assert_eq(passed.val, 0)
    assert_true(latch.open())
    assert_false(latch.open())
  })
  assert_eq(passed.val, 3)
  assert_true(latch.close())
  assert_false(latch.is_open())
  // A cancelled waiter on a Deferred gets an interrupt exit.
  let never : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let w = group.spawn(allow_failure=true, () => never.wait())
    @async.pause()
    w.cancel()
  })
  assert_false(never.is_done())
}
