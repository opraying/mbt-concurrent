///|
async test "bracket_protected shields acquire and bounds cleanup timeout" {
  let released : Ref[Bool] = { val: false, }
  let (out, cause) : (
    @Concurrent.Outcome[Int32, String],
    @Concurrent.Cause[String],
  ) = @Async.bracket_protected_with_cause(
    "slow-conn",
    30,
    () => {
      @async.sleep(5)
      @Concurrent.Outcome::Success(7)
    },
    _r => {
      @async.sleep(60_000)
      released.val = true
      Ok(())
    },
    _r => @Concurrent.Outcome::Failure("query-failed"),
  )
  assert_eq(out.primary_error(), Some("query-failed"))
  assert_eq(out.cleanup_failures().length(), 1)
  assert_true(out.cleanup_failures()[0].timed_out)
  assert_eq(cause.first_failure(), Some("query-failed"))
  assert_false(released.val)
}

///|
async test "AsyncScope sequential LIFO, parallel teardown, and child fork" {
  let seq_log : Array[String] = []
  let (out_seq, _) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Async.with_async_scope(Sequential, 5000, scope => {
    ignore(
      scope.add_finalizer("outer-1", _e => {
        seq_log.push("outer-1")
        Ok(())
      }),
    )
    let child = match scope.fork() {
      Ok(c) => c
      Err(m) => return @Concurrent.Outcome::Failure(m)
    }
    ignore(
      child.add_finalizer("child-1", _e => {
        seq_log.push("child-1")
        Ok(())
      }),
    )
    ignore(
      scope.add_finalizer("outer-2", _e => {
        seq_log.push("outer-2")
        Ok(())
      }),
    )
    @Concurrent.Outcome::Success(())
  })
  assert_true(out_seq.is_success())
  assert_eq(seq_log, ["outer-2", "child-1", "outer-1"])

  // Parallel teardown collects all cleanup failures without cancelling siblings.
  let sibling_finished : Ref[Bool] = { val: false, }
  let (out_par, _) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Async.with_async_scope(Parallel, 5000, scope => {
    ignore(scope.add_finalizer("bad-fin", _e => Err("fin-err")))
    ignore(
      scope.add_finalizer("good-fin", _e => {
        @async.sleep(15)
        sibling_finished.val = true
        Ok(())
      }),
    )
    @Concurrent.Outcome::Failure("primary-par")
  })
  assert_true(sibling_finished.val)
  assert_eq(out_par.primary_error(), Some("primary-par"))
  assert_eq(out_par.cleanup_failures().length(), 1)
}

///|
async test "run_fail_fast_outcomes and race_outcomes cancel losing siblings" {
  let slow_cancelled : Ref[Bool] = { val: false, }
  let tasks : Array[(String, async () -> @Concurrent.Outcome[Int32, String])] = [
    (
      "fast-fail",
      () => {
        @async.sleep(10)
        @Concurrent.Outcome::Failure("boom")
      },
    ),
    (
      "slow-sib",
      () => {
        defer (if @async.is_being_cancelled() { slow_cancelled.val = true })
        @async.sleep(60_000)
        @Concurrent.Outcome::Success(99)
      },
    ),
  ]
  let ff = @Async.run_fail_fast_outcomes(tasks[:])
  assert_eq(ff.primary_error(), Some("boom"))
  assert_true(slow_cancelled.val)

  let loser_cancelled : Ref[Bool] = { val: false, }
  let racers : Array[(String, async () -> @Concurrent.Outcome[Int32, String])] = [
    (
      "fast",
      () => {
        @async.sleep(5)
        @Concurrent.Outcome::Success(1)
      },
    ),
    (
      "slow",
      () => {
        defer (if @async.is_being_cancelled() { loser_cancelled.val = true })
        @async.sleep(60_000)
        @Concurrent.Outcome::Success(2)
      },
    ),
  ]
  let (winner, wout) = @Async.race_outcomes(racers[:])
  assert_eq(winner, "fast")
  assert_eq(wout, @Concurrent.Outcome::Success(1))
  assert_true(loser_cancelled.val)
}

///|
async test "Deferred, Latch, MultiSemaphore, SynchronizedRef, and PubSub" {
  // Deferred
  let d : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  // Latch
  let latch = @Async.Latch::new()
  let passed : Ref[Int32] = { val: 0, }
  // MultiSemaphore
  let sem = @Async.MultiSemaphore::new(3)
  // SynchronizedRef
  let sref = @Async.SynchronizedRef::new(0)
  // PubSub
  let bus : @Async.PubSub[Int32] = @Async.PubSub::new()
  let sub1 = bus.subscribe()
  let sub2 = bus.subscribe()
  let got1 : Array[Int32] = []
  let got2 : Array[Int32] = []

  @async.with_task_group(group => {
    group.spawn_bg(() => {
      @async.sleep(10)
      ignore(d.succeed(42))
      latch.release()
    })
    group.spawn_bg(() => if latch.when_open() { passed.val = passed.val + 1 })
    let res = d.wait()
    assert_eq(res, @Concurrent.Exit::ExitSuccess(42))

    // MultiSemaphore acquire(2) + resize + zero leak on cancelled waiter
    assert_true(sem.try_acquire(2))
    assert_eq(sem.available_permits(), 1)
    let cancelled_waiter = group.spawn(allow_failure=true, () => sem.acquire(3))
    @async.sleep(5)
    cancelled_waiter.cancel()
    let wait_res = cancelled_waiter.wait() catch { _ => false }
    assert_false(wait_res)
    sem.release(2)
    assert_eq(sem.available_permits(), 3)

    // SynchronizedRef serializes 4 concurrent read-sleep-write updates -> exact 4
    for _ in 0..<4 {
      group.spawn_bg(() => {
        let _ : @Concurrent.Outcome[Int32, String] = sref.update_async(cur => {
          @async.sleep(5)
          @Concurrent.Outcome::Success(cur + 1)
        })
      })
    }

    // PubSub fan-out
    group.spawn_bg(() => if sub1.recv() is Some(v) { got1.push(v) })
    group.spawn_bg(() => if sub2.recv() is Some(v) { got2.push(v) })
    @async.sleep(5)
    assert_eq(bus.publish(77), 2)
  })
  assert_eq(passed.val, 1)
  assert_false(latch.is_open())
  assert_eq(sref.get(), 4)
  assert_eq(got1, [77])
  assert_eq(got2, [77])
  sub1.unsubscribe()
  sub2.unsubscribe()
  bus.close()
}

///|
async test "atomically suspends on TxRetry and wakes when TxQueue commits" {
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(2)
  let received : Array[Int32] = []
  @async.with_task_group(group => {
    // Consumer suspends cleanly on empty TxQueue until producer commits!
    group.spawn_bg(() => {
      for _ in 0..<3 {
        let out = @Async.atomically(tx => {
          match q.take(tx) {
            Some(v) => v
            None => -1
          }
        })
        if out is Success(v) {
          received.push(v)
        }
      }
    })
    group.spawn_bg(() => {
      for i in 1..<=3 {
        @async.sleep(10)
        let _ = @Async.atomically(tx => q.offer(tx, i * 10))
      }
    })
  })
  assert_eq(received, [10, 20, 30])
}

///|
async test "FiberHandle, generic FiberMap, and FiberSet back-pressured teardown" {
  let teardown_order : Array[String] = []
  let handle : @Async.FiberHandle[Unit, String] = @Async.FiberHandle::new()
  let fmap : @Async.FiberMap[Int32, Unit, String] = @Async.FiberMap::new()
  let fset : @Async.FiberSet[Unit, String] = @Async.FiberSet::new()
  @async.with_task_group(group => {
    let h1_started : Ref[Bool] = { val: false, }
    let _ = handle.run(group, () => {
      defer @async.protect_from_cancel(() => {
        @async.sleep(15)
        teardown_order.push("h1-teardown")
      })
      h1_started.val = true
      @async.sleep(60_000)
      @Concurrent.Outcome::Success(())
    })
    async_wait_until("h1 to start", () => h1_started.val)
    // Back-pressured replacement waits for h1-teardown before h2 starts!
    let _ = handle.run(
      group,
      () => {
        teardown_order.push("h2-start")
        @Concurrent.Outcome::Success(())
      },
      wait_previous=true,
    )
    assert_true(handle.await_idle())

    // FiberMap[Int, _, _] await_empty waits for cancelled task's async defer!
    let fm_cleaned : Ref[Bool] = { val: false, }
    let fm_started : Ref[Bool] = { val: false, }
    let _ = fmap.run(group, 101, () => {
      defer @async.protect_from_cancel(() => {
        @async.sleep(15)
        fm_cleaned.val = true
      })
      fm_started.val = true
      @async.sleep(60_000)
      @Concurrent.Outcome::Success(())
    })
    async_wait_until("fiber 101 to start", () => fm_started.val)
    assert_true(fmap.remove(101))
    assert_eq(fmap.size(), 0)
    assert_true(fmap.await_empty())
    assert_true(fm_cleaned.val)

    // FiberSet dynamic supervision
    let fs_done : Ref[Int32] = { val: 0, }
    let _ = fset.run(group, () => {
      @async.sleep(10)
      fs_done.val = fs_done.val + 1
      @Concurrent.Outcome::Success(())
    })
    let _ = fset.run(group, () => {
      @async.sleep(15)
      fs_done.val = fs_done.val + 1
      @Concurrent.Outcome::Success(())
    })
    assert_true(fset.await_empty())
    assert_eq(fs_done.val, 2)
  })
  assert_eq(teardown_order, ["h1-teardown", "h2-start"])
}

///|
/// Poll `cond` until it holds instead of sleeping a fixed time and hoping it
/// does; `deadline_ms` (wall clock) is only a hang guard.
async fn async_wait_until(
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
