///|
/// Wave 15 regression tests for Async cancellation hygiene, fiber tracking,
/// cooperative loop yielding, TxSemaphore release propagation, Rc cleanup
/// propagation, and scoped log annotation restoration.

///|
async test "Wave15 Bug1: run_speculative_wave cancellation yields Interrupted, not Defect" {
  let out : Ref[Array[@Concurrent.Outcome[Int32, String]]?] = { val: None, }
  let tasks : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => {
      @async.sleep(1_000_000)
      @Concurrent.Outcome::Success(1)
    },
    () => {
      @async.sleep(1_000_000)
      @Concurrent.Outcome::Success(2)
    },
  ]
  @async.with_task_group(group => {
    let wave_task = group.spawn(allow_failure=true, () => {
      out.val = Some(@Async.run_speculative_wave(tasks[:]))
    })
    @async.pause()
    @async.pause()
    wave_task.cancel()
    ignore(
      @async.handle_cancellation(() => wave_task.wait()) catch {
        _ => None
      },
    )
  })
  match out.val {
    Some(arr) => {
      assert_eq(arr.length(), 2)
      for item in arr {
        assert_true(item is Interrupted(_))
      }
    }
    None => fail("expected wave results to be recorded")
  }
}

///|
async test "Wave15 Bug1: race_outcomes cancellation yields Interrupted, not false Defect winner" {
  let out : Ref[(String, @Concurrent.Outcome[Int32, String])?] = { val: None, }
  let pairs : Array[(String, async () -> @Concurrent.Outcome[Int32, String])] = [
    (
      "a",
      () => {
        @async.sleep(1_000_000)
        @Concurrent.Outcome::Success(1)
      },
    ),
    (
      "b",
      () => {
        @async.sleep(1_000_000)
        @Concurrent.Outcome::Success(2)
      },
    ),
  ]
  @async.with_task_group(group => {
    let race_task = group.spawn(allow_failure=true, () => {
      out.val = Some(@Async.race_outcomes(pairs[:]))
    })
    @async.pause()
    @async.pause()
    race_task.cancel()
    ignore(
      @async.handle_cancellation(() => race_task.wait()) catch {
        _ => None
      },
    )
  })
  match out.val {
    Some((winner, outcome)) => {
      assert_eq(winner, "")
      assert_true(outcome is Interrupted(_))
    }
    None => fail("expected race_outcomes result to be recorded")
  }
}

///|
async test "Wave15 Bug2: match_cause, match_cause_eager, ignore_cause preserve external cancellation" {
  let handler_called : Ref[Bool] = { val: false, }
  let res_match : Ref[@Concurrent.Exit[String, String]?] = { val: None, }
  let res_eager : Ref[@Concurrent.Exit[String, String]?] = { val: None, }
  let res_ignore : Ref[@Concurrent.Exit[Unit, String]?] = { val: None, }

  let sleeping : @Async.Task[Int32, String] = @Async.Task::make(() => {
    @async.sleep(1_000_000)
    @Concurrent.Exit::succeed(42)
  })

  @async.with_task_group(group => {
    let t1 = group.spawn(allow_failure=true, () => {
      res_match.val = Some(
        sleeping
        .match_cause(
          on_failure=_ => {
            handler_called.val = true
            "folded"
          },
          on_success=_ => "ok",
        )
        .run(),
      )
    })
    let t2 = group.spawn(allow_failure=true, () => {
      res_eager.val = Some(
        sleeping
        .match_cause_eager(
          on_failure=_ => {
            handler_called.val = true
            "folded"
          },
          on_success=_ => "ok",
        )
        .run(),
      )
    })
    let t3 = group.spawn(allow_failure=true, () => {
      res_ignore.val = Some(sleeping.ignore_cause().run())
    })
    @async.pause()
    @async.pause()
    t1.cancel()
    t2.cancel()
    t3.cancel()
    ignore(@async.handle_cancellation(() => t1.wait()) catch { _ => None })
    ignore(@async.handle_cancellation(() => t2.wait()) catch { _ => None })
    ignore(@async.handle_cancellation(() => t3.wait()) catch { _ => None })
  })

  assert_false(handler_called.val)
  match res_match.val {
    Some(ExitFailure(cause)) => assert_true(cause.is_interrupted_only())
    other =>
      fail(
        "expected match_cause ExitFailure interrupted, got \{@debug.to_string(other)}",
      )
  }
  match res_eager.val {
    Some(ExitFailure(cause)) => assert_true(cause.is_interrupted_only())
    other =>
      fail(
        "expected match_cause_eager ExitFailure interrupted, got \{@debug.to_string(other)}",
      )
  }
  match res_ignore.val {
    Some(ExitFailure(cause)) => assert_true(cause.is_interrupted_only())
    other =>
      fail(
        "expected ignore_cause ExitFailure interrupted, got \{@debug.to_string(other)}",
      )
  }

  // Self-produced interruption (without external cancellation) is still folded/ignored.
  let self_int : @Async.Task[Int32, String] = @Async.Task::interrupt(
    UserRequested("self"),
  )
  let folded : @Concurrent.Exit[String, String] = self_int
    .match_cause(on_failure=_ => "folded-self", on_success=_ => "ok")
    .run()
  assert_eq(folded, @Concurrent.Exit::succeed("folded-self"))
  let ignored : @Concurrent.Exit[Unit, String] = self_int.ignore_cause().run()
  assert_eq(ignored, @Concurrent.Exit::succeed(()))
}

///|
async test "Wave15 Bug3: concurrent interleaved fibers preserve Fiber::get_current()" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let seen_a : Array[UInt64?] = []
  let seen_b : Array[UInt64?] = []
  let seen_main : Array[UInt64?] = []

  assert_eq(@Async.Fiber::get_current(), None)
  @async.with_task_group(group => {
    let fa : @Async.Fiber[Unit, String] = @Async.Fiber::fork(group, () => {
      seen_a.push(@Async.Fiber::get_current())
      ignore(@Async.yield_now())
      seen_a.push(@Async.Fiber::get_current())
      ignore(clock.sleep_ms(10L))
      seen_a.push(@Async.Fiber::get_current())
      ignore(gate.wait())
      seen_a.push(@Async.Fiber::get_current())
      @Concurrent.Exit::succeed(())
    })
    let fb : @Async.Fiber[Unit, String] = @Async.Fiber::fork(group, () => {
      seen_b.push(@Async.Fiber::get_current())
      ignore(@Async.yield_now())
      seen_b.push(@Async.Fiber::get_current())
      ignore(clock.sleep_ms(20L))
      seen_b.push(@Async.Fiber::get_current())
      ignore(gate.wait())
      seen_b.push(@Async.Fiber::get_current())
      @Concurrent.Exit::succeed(())
    })
    // Wait until both fibers have yielded and parked on the test clock.
    while tc.pending_count() < 2 {
      ignore(@Async.yield_now())
      seen_main.push(@Async.Fiber::get_current())
    }
    ignore(tc.adjust(10L))
    ignore(@Async.yield_now())
    seen_main.push(@Async.Fiber::get_current())
    ignore(tc.adjust(10L))
    ignore(@Async.yield_now())
    seen_main.push(@Async.Fiber::get_current())
    ignore(gate.succeed(()))
    assert_eq(fa.join(), @Concurrent.Exit::succeed(()))
    assert_eq(fb.join(), @Concurrent.Exit::succeed(()))

    for id in seen_a {
      assert_eq(id, Some(fa.id()))
    }
    for id in seen_b {
      assert_eq(id, Some(fb.id()))
    }
    for id in seen_main {
      assert_eq(id, None)
    }
  })
  assert_eq(@Async.Fiber::get_current(), None)
}

///|
async test "Wave15 Bug4: iterate and while_loop yield cooperatively for cancellation" {
  let iter_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  let while_out : Ref[@Concurrent.Outcome[Unit, String]?] = { val: None, }
  @async.with_task_group(group => {
    let t_iter = group.spawn(allow_failure=true, () => {
      iter_out.val = Some(
        @Async.iterate(0, _ => true, s => @Concurrent.Outcome::Success(s + 1)),
      )
    })
    let t_while = group.spawn(allow_failure=true, () => {
      while_out.val = Some(
        @Async.while_loop(() => true, () => @Concurrent.Outcome::Success(1), _ => {
          ()
        }),
      )
    })
    @async.pause()
    @async.pause()
    t_iter.cancel()
    t_while.cancel()
    ignore(@async.handle_cancellation(() => t_iter.wait()) catch { _ => None })
    ignore(@async.handle_cancellation(() => t_while.wait()) catch { _ => None })
  })
  assert_true(iter_out.val is Some(Interrupted(_)))
  assert_true(while_out.val is Some(Interrupted(_)))
}

///|
async test "Wave15 Bug5: with_permit_scoped releases permit cleanly on success" {
  let sem = @Stm.TxSemaphore::new(1)
  let out : @Concurrent.Outcome[Int32, String] = @Async.with_permit_scoped(
    sem,
    () => @Concurrent.Outcome::Success(7),
  )
  assert_eq(out, @Concurrent.Outcome::Success(7))
  assert_eq(@Stm.run_tx(tx => sem.available(tx)), @Stm.TxStatus::Committed(1))
}

///|
async test "Wave15 Bug7: AsyncRcRef and AsyncRcMap propagate release cleanup failures" {
  // AsyncRcRef release failure propagated to borrower scope close
  let rc : @Async.AsyncRcRef[Int32, String] = @Async.AsyncRcRef::new(
    () => @Concurrent.Outcome::Success(10),
    _ => Err("rc-ref-release-failed"),
  )
  let borrower = @Async.AsyncScope::new()
  assert_eq(rc.get_scoped(borrower), @Concurrent.Outcome::Success(10))
  let cfs = borrower.close_sequential(Succeeded, 1000)
  assert_eq(cfs.length(), 1)
  assert_true(cfs[0].message.contains("rc-ref-release-failed"))

  // AsyncRcMap release failure propagated to borrower scope close
  let rcm : @Async.AsyncRcMap[String, Int32, String] = @Async.AsyncRcMap::new(
    _k => @Concurrent.Outcome::Success(20),
    (_k, _v) => Err("rc-map-release-failed"),
  )
  let borrower2 = @Async.AsyncScope::new()
  assert_eq(rcm.get_scoped(borrower2, "k"), @Concurrent.Outcome::Success(20))
  let cfs2 = borrower2.close_sequential(Succeeded, 1000)
  assert_eq(cfs2.length(), 1)
  assert_true(cfs2[0].message.contains("rc-map-release-failed"))

  // AsyncRcRef failed acquire attaches owner_scope cleanup failures to Outcome
  let rc_fail : @Async.AsyncRcRef[Int32, String] = @Async.AsyncRcRef::from_scoped(owner_scope => {
      ignore(
        owner_scope.add_finalizer("partial", _ => Err("partial-cleanup-boom")),
      )
      @Concurrent.Outcome::Failure("acquire-failed")
    },
  )
  let b3 = @Async.AsyncScope::new()
  let fail_out = rc_fail.get_scoped(b3)
  match fail_out {
    FailureWithCleanup(msg, f_cfs) => {
      assert_eq(msg, "acquire-failed")
      assert_eq(f_cfs.length(), 1)
      assert_true(f_cfs[0].message.contains("partial-cleanup-boom"))
    }
    other => fail("expected FailureWithCleanup, got \{@debug.to_string(other)}")
  }
  ignore(b3.close_sequential(Succeeded, 1000))
}

///|
async test "Wave15 Bug8: annotate_logs_scoped restores only its keys and preserves other Env changes" {
  let (logger, sink) = @Observe.Logger::in_memory()
  let env_ref : Ref[@Async.Env] = {
    val: @Async.Env::live()
    .with_logger(logger)
    .annotate_logs([("base", "v0")][:]),
  }
  let scope = @Async.AsyncScope::new()
  assert_eq(
    @Async.Task::annotate_logs_scoped(
      scope,
      env_ref,
      [("req", "r1"), ("base", "v1")][:],
    ).run(),
    @Concurrent.Exit::succeed(()),
  )
  // Mutate unrelated Env fields and add another log annotation while scope is open.
  env_ref.val = env_ref.val
    .with_tracer_enabled(false)
    .annotate_logs([("extra", "e1")][:])

  ignore(scope.close_sequential(Succeeded, 1000))

  // Tracer setting and unrelated "extra" annotation must survive; "base" restored to "v0"; "req" removed.
  let _ : @Concurrent.Outcome[Unit, String] = env_ref.val.in_span("probe", (
    _e,
    _s,
  ) => @Concurrent.Outcome::Success(()))
  assert_eq(env_ref.val.tracer().completed_spans().length(), 0)
  env_ref.val.log_info("after-close")
  let entries = sink.entries()
  assert_eq(entries.length(), 1)
  let anns = entries[0].annotations
  let mut has_base_v0 = false
  let mut has_extra_e1 = false
  let mut has_req = false
  for f in anns {
    if f.0 == "base" && f.1 == "v0" {
      has_base_v0 = true
    }
    if f.0 == "extra" && f.1 == "e1" {
      has_extra_e1 = true
    }
    if f.0 == "req" {
      has_req = true
    }
  }
  assert_true(has_base_v0)
  assert_true(has_extra_e1)
  assert_false(has_req)
}
