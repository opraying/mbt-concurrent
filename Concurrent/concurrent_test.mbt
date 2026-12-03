///|
suberror SampleErr {
  Boom(String)
}

///|
test "Cause and Outcome preserve primary failure alongside cleanup failures" {
  let c1 : @Concurrent.Cause[String] = @Concurrent.Cause::fail("primary")
  let c2 : @Concurrent.Cause[String] = @Concurrent.Cause::cleanup({
    resource: "db",
    message: "close failed",
    timed_out: false,
  })
  let merged = c1.combine(c2)
  assert_eq(merged.first_failure(), Some("primary"))
  assert_eq(merged.all_failures(), ["primary"])
  assert_eq(merged.all_cleanup_failures().length(), 1)
  assert_eq(merged.iter().count(), 2)

  let cleanups : Array[@Concurrent.CleanupFailure] = [
    { resource: "lock", message: "timeout", timed_out: true, },
  ]
  let out : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::Failure(
    "primary",
  ).attach_cleanup_failures(cleanups[:])
  assert_eq(out.primary_error(), Some("primary"))
  assert_eq(out.cleanup_failures().length(), 1)
  let exit = @Concurrent.Exit::from_outcome(out)
  assert_true(exit.is_failure())
  assert_eq(exit.to_outcome(), out)
}

///|
test "CancelToken propagates to children and restores shield on raise" {
  let parent = @Concurrent.CancelToken::new()
  let child = parent.child()
  let raised = try {
    let _ : Int32 = parent.protect_from_cancel(() => {
      parent.cancel(UserRequested("stop"))
      assert_true(parent.is_cancelled())
      assert_false(parent.is_effectively_cancelled())
      raise Boom("inner")
    })
    false
  } catch {
    Boom(_) => true
    _ => false
  }
  assert_true(raised)
  assert_true(parent.is_effectively_cancelled())
  assert_true(child.is_effectively_cancelled())
  assert_eq(
    child.reason(),
    Some(@Concurrent.CancelReason::UserRequested("stop")),
  )
}

///|
test "Scope LIFO finalizers, exit awareness, child fork, and closed-scope safety" {
  let log : Array[String] = []
  let token = @Concurrent.CancelToken::new()
  let clock = @Concurrent.Clock::fake(start_ms=100L)
  let early_closed_ok : Ref[Bool] = { val: false, }
  let (out, cause) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Concurrent.with_scope_sync(token, clock, 500L, (scope, _tok) => {
    scope.add_finalizer("outer-1", exit => {
      log.push("outer-1:\{exit}")
      Ok(())
    })
    let child = match scope.fork() {
      Ok(c) => c
      Err(msg) => return @Concurrent.Outcome::Failure(msg)
    }
    child.add_finalizer("child-early", _exit => {
      log.push("child-early")
      Ok(())
    })
    // Close child early: must run immediately and detach from parent.
    let child_errs = child.close_sequential(Succeeded, token, clock, 500L)
    early_closed_ok.val = child_errs.is_empty() && child.is_closed()
    // Fork a second child left open: must close automatically in unified registration-order LIFO.
    let child2 = match scope.fork() {
      Ok(c) => c
      Err(msg) => return @Concurrent.Outcome::Failure(msg)
    }
    child2.add_finalizer("child-auto", _exit => {
      log.push("child-auto")
      Ok(())
    })
    scope.add_finalizer("outer-2", _exit => {
      log.push("outer-2")
      Err("disk busy")
    })
    @Concurrent.Outcome::Failure("work-failed")
  })
  assert_true(early_closed_ok.val)
  assert_eq(out.primary_error(), Some("work-failed"))
  assert_eq(out.cleanup_failures().length(), 1)
  assert_eq(cause.first_failure(), Some("work-failed"))
  assert_eq(cause.all_cleanup_failures().length(), 1)
  assert_eq(log, [
    "child-early", "outer-2", "child-auto", "outer-1:Failed(\"domain failure\")",
  ])
}

///|
test "TestClock deterministic ordering and Schedule algebra" {
  let tc = @Concurrent.TestClock::new(start_ms=10L)
  let order : Array[String] = []
  let w1 = tc.schedule_after(50L, () => order.push("t60-a:\{tc.now_ms()}"))
  let _ = tc.schedule_after(20L, () => order.push("t30:\{tc.now_ms()}"))
  let _ = tc.schedule_after(50L, () => order.push("t60-b:\{tc.now_ms()}"))
  let w_cancel = tc.schedule_after(30L, () => order.push("never"))
  assert_true(tc.cancel_waiter(w_cancel))
  assert_eq(tc.pending_count(), 3)
  let fired = tc.adjust(100L)
  assert_eq(fired, 3)
  assert_eq(tc.now_ms(), 110L)
  assert_eq(order, ["t30:30", "t60-a:60", "t60-b:60"])
  ignore(w1)

  let policy = @Concurrent.Schedule::exponential(10L, 2.0, 50L)
    .intersect(@Concurrent.Schedule::recurs(4))
    .and_then(
      @Concurrent.Schedule::spaced(5L).intersect(
        @Concurrent.Schedule::recurs(2),
      ),
    )
  assert_eq(policy.delay_for(0), Some(10L))
  assert_eq(policy.delay_for(1), Some(20L))
  assert_eq(policy.delay_for(2), Some(40L))
  assert_eq(policy.delay_for(3), Some(50L))
  assert_eq(policy.delay_for(4), Some(5L))
  assert_eq(policy.delay_for(5), Some(5L))
  assert_eq(policy.delay_for(6), None)
}

///|
test "Pool with_resource and RcMap idle TTL eviction" {
  let created : Ref[Int32] = { val: 0, }
  let destroyed : Array[Int32] = []
  let pool : @Concurrent.Pool[Int32] = @Concurrent.Pool::new(
    2,
    () => {
      created.val = created.val + 1
      Ok(created.val)
    },
    id => destroyed.push(id),
  )
  let v = pool.with_resource(id => id * 10)
  assert_eq(v, 10)
  assert_eq(pool.stats(), (0, 1, 1))
  let failed = try {
    let _ : Int32 = pool.with_resource(
      _id => raise Boom("bad conn"),
      invalidate_on_error=true,
    )
    false
  } catch {
    Boom(_) => true
    _ => false
  }
  assert_true(failed)
  assert_eq(destroyed, [1])
  assert_eq(pool.stats(), (0, 0, 1))

  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let rc_destroyed : Array[String] = []
  let rc : @Concurrent.RcMap[String, Int32] = @Concurrent.RcMap::new(
    clock,
    100L,
    k => Ok(k.length()),
    (k, _v) => rc_destroyed.push(k),
  )
  assert_eq(rc.acquire("alpha"), Ok(5))
  assert_eq(rc.acquire("alpha"), Ok(5))
  assert_eq(rc.ref_count("alpha"), 2)
  rc.release("alpha")
  assert_eq(rc.ref_count("alpha"), 1)
  rc.release("alpha")
  assert_eq(rc.ref_count("alpha"), 0)
  clock.advance_ms(99L)
  assert_eq(rc.evict_expired(), 0)
  clock.advance_ms(1L)
  assert_eq(rc.evict_expired(), 1)
  assert_eq(rc_destroyed, ["alpha"])
  assert_eq(rc.size(), 0)
}

///|
test "Concurrent SDK version is 0.6.0 and Duration/Cause helpers work" {
  assert_eq(@Concurrent.version(), "0.6.0")
  let d1 = @Concurrent.Duration::millis(2500L)
  let d2 = @Concurrent.Duration::seconds(1L)
  assert_eq(d1.abs_diff(d2), @Concurrent.Duration::millis(1500L))
  assert_eq(d2.abs_diff(d1), @Concurrent.Duration::millis(1500L))
  assert_eq(
    @Concurrent.Duration::infinity().abs_diff(@Concurrent.Duration::infinity()),
    @Concurrent.Duration::zero(),
  )
  assert_eq(d2.times(3L), @Concurrent.Duration::seconds(3L))
  assert_eq(d1.to_hrtime(), Some((2L, 500_000_000L)))
  assert_eq(@Concurrent.Duration::infinity().to_hrtime(), None)
  assert_true(d1.to_string().length() > 0)

  let c_die : @Concurrent.Cause[String] = @Concurrent.Cause::die_message(
    "oops",
    location="unit",
  )
  assert_true(c_die.is_die_only())
  let c_both = @Concurrent.Cause::fail("e1").combine(c_die)
  assert_eq(c_both.squash_option(), Some("e1"))
  assert_true(c_both.contains(c_die))
  assert_false(c_die.contains(c_both))
  let opt_none : @Concurrent.Cause[String?] = @Concurrent.Cause::fail(None)
  assert_eq(opt_none.flip_option(), None)
  let opt_some : @Concurrent.Cause[String?] = @Concurrent.Cause::fail(
    Some("hit"),
  )
  assert_eq(opt_some.flip_option(), Some(@Concurrent.Cause::fail("hit")))
}
