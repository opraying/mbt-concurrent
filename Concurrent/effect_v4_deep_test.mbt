///|
test "Effect v4 deep: Outcome::from_cause prioritizes Defect over Interrupt" {
  let int_first : @Concurrent.Cause[String] = @Concurrent.Cause::interrupt(
    UserRequested("cancel-first"),
  ).combine(
    @Concurrent.Cause::die({ message: "boom-defect", location: "deep", }),
  )
  let out1 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::from_cause(
    int_first,
  )
  assert_eq(
    out1,
    @Concurrent.Outcome::Defect({ message: "boom-defect", location: "deep", }),
  )

  // Typed failure still outranks Defect and Interrupt; cleanup attaches cleanly
  let with_fail = int_first
    .combine(@Concurrent.Cause::fail("domain-err"))
    .combine(
      @Concurrent.Cause::cleanup({
        resource: "db",
        message: "close failed",
        timed_out: false,
      }),
    )
  let out2 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::from_cause(
    with_fail,
  )
  assert_eq(out2.primary_error(), Some("domain-err"))
  assert_eq(out2.cleanup_failures().length(), 1)

  // Defect + Cleanup combines into Defect preserving cleanup summary
  let defect_cleanup = int_first.combine(
    @Concurrent.Cause::cleanup({
      resource: "sock",
      message: "hangup",
      timed_out: true,
    }),
  )
  let out3 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::from_cause(
    defect_cleanup,
  )
  match out3 {
    Defect(d) => {
      assert_true(d.message.contains("boom-defect"))
      assert_true(d.message.contains("sock"))
    }
    other => fail("expected Defect with cleanup summary, got \{other}")
  }
}

///|
test "Effect v4 deep: Exit::catch_all and catch_some preserve sibling Die, Interrupt, and Cleanup reasons" {
  let defect : @Concurrent.Defect = { message: "invariant", location: "exit", }
  let cleanup : @Concurrent.CleanupFailure = {
    resource: "file",
    message: "fsync failed",
    timed_out: false,
  }
  let mixed_cause : @Concurrent.Cause[String] = @Concurrent.Cause::fail("err")
    .append_reason(Die(defect))
    .append_reason(Interrupt(UserRequested("abort")))
    .append_reason(Cleanup(cleanup))
  let exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail_cause(
    mixed_cause,
  )

  // Recovering the typed Fail into ExitSuccess MUST NOT drop sibling Die/Interrupt/Cleanup
  let caught_ok : @Concurrent.Exit[Int32, Int32] = exit.catch_all(_ => {
    @Concurrent.Exit::succeed(42)
  })
  match caught_ok {
    ExitFailure(c) => {
      assert_eq(c.all_failures(), [])
      assert_eq(c.all_defects(), [defect])
      assert_eq(c.all_interrupts(), [UserRequested("abort")])
      assert_eq(c.all_cleanup_failures(), [cleanup])
    }
    ExitSuccess(_) =>
      fail("Exit::catch_all must preserve sibling Die/Interrupt/Cleanup")
  }

  // Recovering into a new typed failure combines sibling reasons + new failure
  let caught_fail : @Concurrent.Exit[Int32, Int32] = exit.catch_all(e => {
    @Concurrent.Exit::fail(e.length())
  })
  match caught_fail {
    ExitFailure(c) => {
      assert_eq(c.all_failures(), [3])
      assert_eq(c.all_defects(), [defect])
      assert_eq(c.all_interrupts(), [UserRequested("abort")])
      assert_eq(c.all_cleanup_failures(), [cleanup])
    }
    ExitSuccess(_) => fail("expected combined ExitFailure")
  }

  // catch_some also preserves sibling reasons when matched, and is untouched when unmatched
  let some_matched = exit.catch_some(e => {
    if e == "err" {
      Some(@Concurrent.Exit::succeed(99))
    } else {
      None
    }
  })
  match some_matched {
    ExitFailure(c) => {
      assert_eq(c.all_failures(), [])
      assert_eq(c.all_defects(), [defect])
      assert_eq(c.all_cleanup_failures(), [cleanup])
    }
    ExitSuccess(_) => fail("Exit::catch_some must preserve sibling reasons")
  }
  assert_eq(exit.catch_some(_ => None), exit)
}

///|
test "Effect v4 deep: Outcome::catch_all and catch_some preserve CleanupFailures on FailureWithCleanup" {
  let cf : @Concurrent.CleanupFailure = {
    resource: "pool",
    message: "drain error",
    timed_out: false,
  }
  let fwc : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::FailureWithCleanup(
    "bad-req",
    [cf],
  )

  // Recovering into Success escalates preserved cleanup failure into Defect (never silently dropped)
  let rec_ok : @Concurrent.Outcome[Int32, Int32] = fwc.catch_all(_ => {
    @Concurrent.Outcome::succeed(7)
  })
  match rec_ok {
    Defect(d) => assert_true(d.message.contains("drain error"))
    other => fail("expected Defect preserving cleanup failure, got \{other}")
  }

  // Recovering into a new Failure preserves CleanupFailure in FailureWithCleanup
  let rec_fail : @Concurrent.Outcome[Int32, Int32] = fwc.catch_all(e => {
    @Concurrent.Outcome::fail(e.length())
  })
  assert_eq(rec_fail, @Concurrent.Outcome::FailureWithCleanup(7, [cf]))

  // catch_some also preserves CleanupFailure
  let some_fail = fwc.catch_some(_ => Some(@Concurrent.Outcome::fail("mapped")))
  assert_eq(some_fail, @Concurrent.Outcome::FailureWithCleanup("mapped", [cf]))
  assert_eq(fwc.catch_some(_ => None), fwc)
}

///|
test "Effect v4 deep: AnnotatedCause preserves annotations across map, flat_map, and combine" {
  let annotated = @Concurrent.Cause::fail("error").annotate(
    [("request_id", "request-1"), ("region", "us-east")][:],
  )
  let mapped = annotated.map(e => e.to_upper())
  assert_eq(mapped.cause().all_failures(), ["ERROR"])
  assert_eq(
    @Concurrent.Cause::annotations(mapped).get("request_id"),
    Some("request-1"),
  )
  assert_eq(mapped.annotations().get("region"), Some("us-east"))

  let flat_mapped = annotated.flat_map(e => {
    @Concurrent.Cause::fail(e.length()).append_reason(
      Die({ message: "expanded", location: "test", }),
    )
  })
  assert_eq(flat_mapped.cause().all_failures(), [5])
  assert_eq(flat_mapped.cause().all_defects().length(), 1)
  assert_eq(flat_mapped.annotations().get("request_id"), Some("request-1"))

  let other = @Concurrent.Cause::fail("second").annotate(
    [("request_id", "override-ignored"), ("trace", "t-99")][:],
  )
  let combined = annotated.combine(other)
  assert_eq(combined.cause().all_failures(), ["error", "second"])
  assert_eq(combined.annotations().get("request_id"), Some("request-1"))
  assert_eq(combined.annotations().get("trace"), Some("t-99"))

  let flat_ann = annotated.flat_map_annotated(e => {
    @Concurrent.Cause::fail(e + "!").annotate([("nested", "yes")][:])
  })
  assert_eq(flat_ann.cause().all_failures(), ["error!"])
  assert_eq(flat_ann.annotations().get("request_id"), Some("request-1"))
  assert_eq(flat_ann.annotations().get("nested"), Some("yes"))
}

///|
test "Effect v4 deep: Exit::map_error and map_both keep defects, interrupts, and cleanup" {
  let defect : @Concurrent.Defect = { message: "boom", location: "exit_map", }
  let self_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail_cause(
    @Concurrent.Cause::fail("error")
    .append_reason(Interrupt(UserRequested("id-1")))
    .append_reason(Die(defect)),
  )
  let expected : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail_cause(
    @Concurrent.Cause::fail("mapped")
    .append_reason(Interrupt(UserRequested("id-1")))
    .append_reason(Die(defect)),
  )
  assert_eq(self_exit.map_error(_ => "mapped"), expected)
  assert_eq(
    self_exit.map_both(on_failure=_ => "mapped", on_success=a => a),
    expected,
  )
}

///|
test "Effect v4 deep: Scope unified registration-order LIFO across interleaved fork and add_finalizer" {
  let log : Array[String] = []
  let token = @Concurrent.CancelToken::new()
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let scope = @Concurrent.Scope::new()

  scope.add_finalizer("f1", _ => {
    log.push("f1")
    Ok(())
  })
  let child1 = match scope.fork() {
    Ok(c) => c
    Err(m) => fail(m)
  }
  child1.add_finalizer("c1-a", _ => {
    log.push("c1-a")
    Ok(())
  })
  child1.add_finalizer("c1-b", _ => {
    log.push("c1-b")
    Ok(())
  })
  scope.add_finalizer("f2", _ => {
    log.push("f2")
    Ok(())
  })
  let child2 = match scope.fork() {
    Ok(c) => c
    Err(m) => fail(m)
  }
  child2.add_finalizer("c2", _ => {
    log.push("c2")
    Ok(())
  })
  scope.add_finalizer("f3", _ => {
    log.push("f3")
    Ok(())
  })

  let cfs = scope.close_sequential(Succeeded, token, clock, 1000L)
  assert_eq(cfs, [])
  assert_eq(log, ["f3", "c2", "f2", "c1-b", "c1-a", "f1"])
}

///|
test "Effect v4 deep: Scope early child close detaches cleanly even when child finalizer fails" {
  let log : Array[String] = []
  let token = @Concurrent.CancelToken::new()
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let parent = @Concurrent.Scope::new()
  let child = match parent.fork() {
    Ok(c) => c
    Err(m) => fail(m)
  }
  child.add_finalizer("child-boom", _ => {
    log.push("child-boom")
    Err("boom")
  })
  parent.add_finalizer("parent-ok", _ => {
    log.push("parent-ok")
    Ok(())
  })

  let child_cfs = child.close_sequential(Succeeded, token, clock, 100L)
  assert_eq(child_cfs.length(), 1)
  assert_true(child.is_closed())
  assert_false(parent.is_closed())

  let parent_cfs = parent.close_sequential(Succeeded, token, clock, 100L)
  assert_eq(parent_cfs, [])
  assert_eq(log, ["child-boom", "parent-ok"])
}

///|
test "Effect v4 deep: Scope FinalizerStrategy::Parallel runs every finalizer with per-entry budgets" {
  let token = @Concurrent.CancelToken::new()
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let ran : Array[String] = []

  // Sequential with 50ms budget: f2 takes 40ms, f1 takes 40ms -> total 80ms > 50ms (overrun)
  let seq_scope = @Concurrent.Scope::new(strategy=Sequential)
  seq_scope.add_finalizer("seq-1", _ => {
    clock.advance_ms(40L)
    ran.push("seq-1")
    Ok(())
  })
  seq_scope.add_finalizer("seq-2", _ => {
    clock.advance_ms(40L)
    ran.push("seq-2")
    Ok(())
  })
  let seq_cfs = seq_scope.close_sequential(Succeeded, token, clock, 50L)
  assert_eq(seq_cfs.length(), 1)
  assert_true(seq_cfs[0].timed_out)

  // Parallel with 50ms per-entry budget: each takes 40ms <= 50ms -> 0 timeouts, both run!
  let par_ran : Array[String] = []
  let par_scope = @Concurrent.Scope::new(strategy=Parallel)
  assert_eq(par_scope.strategy(), @Concurrent.FinalizerStrategy::Parallel)
  par_scope.add_finalizer("par-1", _ => {
    clock.advance_ms(40L)
    par_ran.push("par-1")
    Ok(())
  })
  par_scope.add_finalizer("par-2", _ => {
    clock.advance_ms(40L)
    par_ran.push("par-2")
    Ok(())
  })
  let par_cfs = par_scope.close_sequential(Succeeded, token, clock, 50L)
  assert_eq(par_cfs, [])
  assert_eq(par_ran, ["par-2", "par-1"])

  // Parallel does not skip sibling when an earlier entry overruns its own budget
  let par2_ran : Array[String] = []
  let par2 = @Concurrent.Scope::new(strategy=Parallel)
  par2.add_finalizer("fast", _ => {
    clock.advance_ms(10L)
    par2_ran.push("fast")
    Ok(())
  })
  par2.add_finalizer("slow", _ => {
    clock.advance_ms(80L)
    par2_ran.push("slow")
    Ok(())
  })
  let par2_cfs = par2.close_sequential(Succeeded, token, clock, 50L)
  assert_eq(par2_cfs.length(), 1)
  assert_eq(par2_cfs[0].resource, "slow")
  assert_eq(par2_ran, ["slow", "fast"])
}

///|
test "Effect v4 deep: CancelToken detaches children on detach, child cancel, and parent cancel" {
  let parent = @Concurrent.CancelToken::new()
  let c1 = parent.child()
  let c2 = parent.child()
  let c3 = parent.child()
  assert_eq(parent.child_count(), 3)

  // Explicit detach releases parent reference without cancelling either token
  c1.detach()
  assert_eq(parent.child_count(), 2)
  assert_false(c1.is_cancelled())
  assert_false(parent.is_cancelled())

  // Cancelling a child detaches it from parent without cancelling parent
  c2.cancel(UserRequested("child-only"))
  assert_eq(parent.child_count(), 1)
  assert_true(c2.is_cancelled())
  assert_false(parent.is_cancelled())

  // Cancelling parent propagates to remaining attached child (c3) and clears children
  parent.cancel(UserRequested("parent-stop"))
  assert_eq(parent.child_count(), 0)
  assert_false(c1.is_cancelled())
  assert_true(c3.is_cancelled())

  // Creating a child from an already-cancelled parent does not retain a child reference
  let c4 = parent.child()
  assert_true(c4.is_cancelled())
  assert_eq(parent.child_count(), 0)
}

///|
test "Effect v4 deep: Duration::scale Int64-safe precision and half-up rounding beyond 2^53" {
  assert_eq(
    @Concurrent.Duration::nanos(3L).scale(1.5),
    @Concurrent.Duration::nanos(5L),
  )
  assert_eq(
    @Concurrent.Duration::nanos(9_007_199_254_740_993L).scale(0.5),
    @Concurrent.Duration::nanos(4_503_599_627_370_497L),
  )
  assert_eq(
    @Concurrent.Duration::nanos(9_007_199_254_740_991L).scale(1.5),
    @Concurrent.Duration::nanos(13_510_798_882_111_487L),
  )
  assert_eq(
    @Concurrent.Duration::nanos(3_002_399_751_580_334L).scale(1.5),
    @Concurrent.Duration::nanos(4_503_599_627_370_501L),
  )
  assert_eq(
    @Concurrent.Duration::nanos(9_007_199_254_740_993L).scale(1.0),
    @Concurrent.Duration::nanos(9_007_199_254_740_993L),
  )
  assert_eq(
    @Concurrent.Duration::nanos(9_223_372_036_854_775_800L).scale(2.0),
    @Concurrent.Duration::infinity(),
  )
}

///|
test "Effect v4 deep: Duration::divided_by Int64-safe precision and half-up rounding" {
  assert_eq(
    @Concurrent.Duration::seconds(1L).divided_by(3.0),
    Some(@Concurrent.Duration::nanos(333_333_333L)),
  )
  assert_eq(
    @Concurrent.Duration::minutes(1L).divided_by(1.5),
    Some(@Concurrent.Duration::seconds(40L)),
  )
  assert_eq(
    @Concurrent.Duration::minutes(1L).divided_by(0.5),
    Some(@Concurrent.Duration::minutes(2L)),
  )
  assert_eq(
    @Concurrent.Duration::nanos(3L).divided_by(2.0),
    Some(@Concurrent.Duration::nanos(2L)),
  )
  assert_eq(
    @Concurrent.Duration::nanos(9_007_199_254_740_993L).divided_by(2.0),
    Some(@Concurrent.Duration::nanos(4_503_599_627_370_497L)),
  )
  assert_eq(
    @Concurrent.Duration::nanos(9_007_199_254_740_993L).divided_by(1.0),
    Some(@Concurrent.Duration::nanos(9_007_199_254_740_993L)),
  )
  assert_eq(
    @Concurrent.Duration::nanos(9_007_199_254_740_993L).divided_by(1.5),
    Some(@Concurrent.Duration::nanos(6_004_799_503_160_662L)),
  )
  assert_eq(
    @Concurrent.Duration::nanos(9_223_372_036_854_775_800L).divided_by(0.5),
    Some(@Concurrent.Duration::infinity()),
  )
}

///|
test "Effect v4 deep: Duration::between normalizes inverted bounds matching clamp" {
  let lo = @Concurrent.Duration::millis(100L)
  let mid = @Concurrent.Duration::millis(150L)
  let hi = @Concurrent.Duration::millis(250L)
  assert_true(mid.between(minimum=lo, maximum=hi))
  assert_true(mid.between(minimum=hi, maximum=lo))
  assert_true(lo.between(minimum=hi, maximum=lo))
  assert_true(hi.between(minimum=hi, maximum=lo))
  assert_false(
    @Concurrent.Duration::millis(50L).between(minimum=hi, maximum=lo),
  )
  assert_false(
    @Concurrent.Duration::millis(300L).between(minimum=hi, maximum=lo),
  )
  assert_eq(mid.clamp(minimum=hi, maximum=lo), mid)
}

///|
test "Effect v4 deep: Duration::format_parts matches Effect multi-unit format while format stays round-trip safe" {
  assert_eq(@Concurrent.Duration::infinity().format_parts(), "Infinity")
  assert_eq(@Concurrent.Duration::zero().format_parts(), "0")
  assert_eq(@Concurrent.Duration::minutes(5L).format_parts(), "5m")
  assert_eq(
    @Concurrent.Duration::from_parts(minutes=5L, seconds=19L, millis=500L).format_parts(),
    "5m 19s 500ms",
  )
  assert_eq(
    @Concurrent.Duration::from_parts(
      hours=3L,
      minutes=6L,
      seconds=40L,
      millis=500L,
    ).format_parts(),
    "3h 6m 40s 500ms",
  )
  assert_eq(
    @Concurrent.Duration::from_parts(days=2L, hours=6L).format_parts(),
    "2d 6h",
  )
  assert_eq(@Concurrent.Duration::weeks(1L).format_parts(), "7d")
  assert_eq(@Concurrent.Duration::nanos(42L).format_parts(), "42ns")
  // Existing format remains round-trip compatible with Duration::parse
  assert_eq(@Concurrent.Duration::zero().format(), "0ns")
  assert_eq(@Concurrent.Duration::infinity().format(), "infinity")
}

///|
test "Effect v4 deep: TestClock separates wall vs monotonic time on backward set_time and guards adjust overflow" {
  let tc = @Concurrent.TestClock::new()
  assert_eq(tc.now_ms(), 0L)
  assert_eq(tc.monotonic_ms(), 0L)

  ignore(tc.set_time(2_000L))
  assert_eq(tc.now_ms(), 2_000L)
  assert_eq(tc.monotonic_ms(), 2_000L)
  assert_eq(tc.monotonic_nanos(), 2_000_000_000L)

  // Moving wall clock backward updates now_ms without rewinding monotonic time
  assert_eq(tc.set_time(500L), 0)
  assert_eq(tc.now_ms(), 500L)
  assert_eq(tc.monotonic_ms(), 2_000L)
  assert_eq(tc.monotonic_nanos(), 2_000_000_000L)

  // Moving forward from 500ms -> 1000ms advances monotonic by +500ms (to 2500ms)
  assert_eq(tc.set_time(1_000L), 0)
  assert_eq(tc.now_ms(), 1_000L)
  assert_eq(tc.monotonic_ms(), 2_500L)
  assert_eq(tc.monotonic_nanos(), 2_500_000_000L)

  // Intermediate waiter observes monotonic time at its exact wake deadline
  let observed_mono : Ref[Int64] = { val: 0L, }
  let _ = tc.schedule_after(300L, () => observed_mono.val = tc.monotonic_ms())
  assert_eq(tc.adjust(500L), 1)
  assert_eq(observed_mono.val, 2_800L)
  assert_eq(tc.monotonic_ms(), 3_000L)

  // Adjusting by Int64::MAX saturates safely without negative wrap-around
  let tc_max = @Concurrent.TestClock::new(start_ms=10_000L)
  ignore(tc_max.adjust(9223372036854775807L))
  assert_eq(tc_max.now_ms(), 9223372036854775807L)
  assert_true(tc_max.monotonic_ms() > 0L)
}
