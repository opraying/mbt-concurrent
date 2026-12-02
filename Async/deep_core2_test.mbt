///|
/// Regression and edge-case tests for Async (second deep audit pass): fibers cancelled
/// before their first scheduling still run their body's `defer` blocks.
async test "Fiber::fork interrupted before start still runs the body's defer" {
  let cleaned : Ref[Int32] = { val: 0, }
  let ran_past_suspend : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let fiber : @Async.Fiber[Int32, String] = @Async.Fiber::fork(group, () => {
      defer {
        cleaned.val += 1
      }
      @async.pause()
      ran_past_suspend.val = true
      ExitSuccess(1)
    })
    fiber.interrupt_fork()
    // Regression: the body was skipped entirely, so its defer never ran.
    let exit = fiber.join()
    assert_true(exit is ExitFailure(cause) && cause.is_interrupted_only())
  })
  assert_eq(cleaned.val, 1)
  assert_false(ran_past_suspend.val)
}

///|
async test "Fiber::interrupt_as before start keeps the reason and runs the defer" {
  let cleaned : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let fiber : @Async.Fiber[Int32, String] = @Async.Fiber::fork(group, () => {
      defer {
        cleaned.val = true
      }
      @async.sleep(1_000_000)
      ExitSuccess(1)
    })
    let exit = fiber.interrupt_as(UserRequested("stop"))
    assert_eq(exit, @Concurrent.Exit::interrupt(UserRequested("stop")))
  })
  assert_true(cleaned.val)
}

///|
async test "Fiber::fork_daemon cancelled with its group before start runs the defer" {
  let cleaned : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for _ in 0..<3 {
      let _ : @Async.Fiber[Unit, String] = @Async.Fiber::fork_daemon(group, () => {
        defer {
          cleaned.val += 1
        }
        @async.sleep(1_000_000)
        @Concurrent.Exit::succeed(())
      })
      // The group finishes right away and cancels the never-scheduled daemons.
    }
  })
  assert_eq(cleaned.val, 3)
}

///|
async test "Task::fork_scoped interrupted before start never runs the lazy task" {
  // A `Task` is lazy (Effect semantics): interrupted before it starts, its body never
  // runs. Only raw fiber bodies (`Fiber::fork`) are always entered.
  let scope = @Async.AsyncScope::new()
  let started : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let task : @Async.Task[Int32, String] = @Async.Task::make(() => {
      started.val = true
      @async.sleep(1_000_000)
      @Concurrent.Exit::succeed(0)
    })
    let fiber = task.fork_scoped(group, scope).unwrap()
    fiber.interrupt_fork()
    assert_true(
      fiber.join() is ExitFailure(cause) && cause.is_interrupted_only(),
    )
  })
  assert_false(started.val)
  assert_eq(scope.close_sequential(Succeeded, 0).length(), 0)
}

///|
async test "bracket_protected_with_cause_clock bounds a hanging release on a TestClock" {
  let tc = @Concurrent.TestClock::new()
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let never : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      @Async.bracket_protected_with_cause_clock(
        "conn",
        100,
        () => @Concurrent.Outcome::Success(1),
        _ => {
          ignore(never.wait())
          Ok(())
        },
        r => @Concurrent.Outcome::Success(r + 1),
        clock~,
      )
    })
    for _ in 0..<5 {
      @async.pause()
    }
    assert_true(task.try_wait() is None)
    // Only virtual time elapses: the 100ms bound fires deterministically.
    let mut steps = 0
    while task.try_wait() is None && steps < 1000 {
      ignore(tc.adjust(10L))
      @async.pause()
      steps += 1
    }
    assert_true(steps < 1000)
    let (out, cause) : (
      @Concurrent.Outcome[Int32, String],
      @Concurrent.Cause[String],
    ) = task.wait()
    // A successful body with a failed release is reported as a defect.
    assert_true(out is Defect(_))
    let cfs = cause.reasons.filter_map(r => {
      if r is Cleanup(cf) {
        Some(cf)
      } else {
        None
      }
    })
    assert_eq(cfs.length(), 1)
    assert_true(cfs[0].timed_out)
    assert_eq(cfs[0].resource, "conn")
  })
}

///|
async test "bracket_protected_clock returns the body outcome when release succeeds" {
  let tc = @Concurrent.TestClock::new()
  let released : Ref[Int32] = { val: 0, }
  let out : @Concurrent.Outcome[Int32, String] = @Async.bracket_protected_clock(
    "res",
    50,
    () => @Concurrent.Outcome::Success(20),
    r => {
      released.val = r
      Ok(())
    },
    r => @Concurrent.Outcome::Success(r * 2),
    clock=@Async.AsyncClock::from_test_clock(tc),
  )
  assert_eq(out, @Concurrent.Outcome::Success(40))
  assert_eq(released.val, 20)
}

///|
async test "AsyncRcRef and AsyncRcMap get_option agree on a closed owner: Success(None)" {
  let owner = @Async.AsyncScope::new()
  let borrower = @Async.AsyncScope::new()
  let rc : @Async.AsyncRcRef[Int32, String] = @Async.AsyncRcRef::new(
    () => Success(1),
    _ => Ok(()),
    scope=owner,
  )
  let m : @Async.AsyncRcMap[String, Int32, String] = @Async.AsyncRcMap::new(
    k => Success(k.length()),
    (_, _) => Ok(()),
    scope=owner,
  )
  assert_eq(rc.get_scoped(borrower), Success(1))
  assert_eq(m.get_scoped(borrower, "ab"), Success(2))
  ignore(borrower.close_sequential(Succeeded, 0))
  ignore(owner.close_sequential(Succeeded, 0))
  let probe = @Async.AsyncScope::new()
  // Regression: AsyncRcRef returned Interrupted while AsyncRcMap returned Success(None).
  assert_eq(rc.get_option(probe), Success(None))
  assert_eq(m.get_option(probe, "ab"), Success(None))
  // `get_scoped` on a closed owner stays Interrupted for both.
  assert_true(rc.get_scoped(probe) is Interrupted(_))
  assert_true(m.get_scoped(probe, "ab") is Interrupted(_))
  assert_eq(probe.close_sequential(Succeeded, 0), [])
}

///|
test "Supervisor::combine forwards events to all members and flattens like Effect" {
  let log : Array[String] = []
  let a = @Async.Supervisor::new(on_start=n => log.push("a+\{n}"), on_end=(n, _) => {
    log.push("a-\{n}")
  })
  let b = @Async.Supervisor::new(on_start=n => log.push("b+\{n}"), on_end=(n, _) => {
    log.push("b-\{n}")
  })
  let ab = a.combine(b)
  ab.on_start("t")
  ab.on_end("t", Succeeded)
  assert_eq(log, ["a+t", "b+t", "a-t", "b-t"])
  assert_eq(a.completed_count(), 1)
  assert_eq(b.completed_count(), 1)
  assert_eq(ab.completed_count(), 1)
  assert_eq(ab.active_count(), 0)
  // Identity de-duplication: adding a member that is already present is a no-op.
  assert_true(physical_equal(ab.combine(a), ab))
  assert_true(physical_equal(ab.combine(b), ab))
  assert_true(physical_equal(a.combine(a), a))
  // Flattening: (a + b) + (b + c) reports to a, b, c exactly once each.
  let c = @Async.Supervisor::new()
  let abc = ab.combine(b.combine(c))
  log.clear()
  abc.on_start("u")
  assert_eq(log, ["a+u", "b+u"])
  assert_eq(c.active_count(), 1)
  abc.on_end("u", Failed("x"))
  assert_eq(c.active_count(), 0)
  assert_eq(b.completed_count(), 2)
}

///|
async test "Task::with_supervisor reports start/end with the task's exit status" {
  let ends : Array[(String, @Concurrent.ExitStatus)] = []
  let sup = @Async.Supervisor::new(on_end=(n, s) => ends.push((n, s)))
  let ok : @Async.Task[Int32, String] = @Async.Task::succeed(1)
  assert_eq(ok.with_supervisor(sup, name="ok").run(), ExitSuccess(1))
  let bad : @Async.Task[Int32, String] = @Async.Task::fail("boom")
  assert_true(bad.with_supervisor(sup).run() is ExitFailure(_))
  assert_eq(ends.length(), 2)
  assert_eq(ends[0], ("ok", Succeeded))
  assert_eq(ends[1].0, "Task::with_supervisor")
  assert_true(ends[1].1 is Failed(_))
  // Cancellation still reports on_end (Interrupted) and leaves nothing active.
  @async.with_task_group(group => {
    let slow : @Async.Task[Int32, String] = @Async.Task::make(() => {
      @async.sleep(1_000_000)
      ExitSuccess(0)
    })
    let fiber = slow.with_supervisor(sup, name="slow").fork_child(group)
    @async.pause()
    assert_eq(sup.active_count(), 1)
    ignore(fiber.interrupt())
  })
  assert_eq(sup.active_count(), 0)
  assert_eq(ends.length(), 3)
  assert_true(ends[2].1 is Interrupted(_))
}

///|
async test "MultiSemaphore::with_permits_traced spans only the wait" {
  let tracer = @Observe.Tracer::new()
  let env = @Async.Env::make(tracer~)
  let sem = @Async.MultiSemaphore::new(1)
  // Permits immediately available: no span at all.
  let fast : @Concurrent.Outcome[Int32, String] = sem.with_permits_traced(
    1,
    "wait",
    env,
    () => Success(1),
  )
  assert_eq(fast, Success(1))
  assert_eq(tracer.completed_spans().length(), 0)
  @async.with_task_group(group => {
    assert_true(sem.acquire(1))
    let waiter = group.spawn(() => {
      let out : @Concurrent.Outcome[Int32, String] = sem.with_permits_traced(
        1,
        "wait",
        env,
        () => {
          // The wait span already ended before the body runs.
          Success(
            tracer.completed_spans().length() * 10 + tracer.active_span_count(),
          )
        },
        attributes=[("k", "v")],
      )
      out
    })
    @async.pause()
    assert_eq(tracer.active_span_count(), 1)
    sem.release(1)
    assert_eq(waiter.wait(), Success(10))
  })
  let spans = tracer.completed_spans()
  assert_eq(spans.length(), 1)
  assert_eq(spans[0].name, "wait")
  assert_eq(sem.available_permits(), 1)
  // A cancelled wait ends the span as interrupted and leaks no permit.
  @async.with_task_group(group => {
    assert_true(sem.acquire(1))
    let waiter = group.spawn(() => {
      let out : @Concurrent.Outcome[Int32, String] = sem.with_permits_traced(
        1,
        "wait2",
        env,
        () => Success(0),
      )
      out
    })
    @async.pause()
    waiter.cancel()
    @async.pause()
    sem.release(1)
  })
  assert_eq(tracer.completed_spans().length(), 2)
  assert_eq(tracer.active_span_count(), 0)
  assert_eq(sem.available_permits(), 1)
}
