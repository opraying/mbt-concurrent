///|
/// Regression and edge-case tests for `Duration`, `Schedule`, `Clock`, `Pool`, `RcMap`,
/// `Scope` finalizer ordering, and `CancelToken` (deep core audit).
let i64_max : Int64 = 9223372036854775807L

///|
let i64_min : Int64 = -9223372036854775807L - 1L

///|
test "Duration::add handles negative operands and -Infinity without wrapping" {
  let neg_inf = @Concurrent.Duration::negative_infinity()
  let one_s = @Concurrent.Duration::seconds(1L)
  // Regression: a positive plus a negative duration used to saturate to Infinity.
  assert_eq(one_s.add(one_s.negate()), @Concurrent.Duration::zero())
  assert_eq(
    @Concurrent.Duration::seconds(5L).add(
      @Concurrent.Duration::seconds(2L).negate(),
    ),
    @Concurrent.Duration::seconds(3L),
  )
  // Regression: -Infinity + finite used to become a (huge) finite value.
  assert_eq(neg_inf.add(one_s), neg_inf)
  assert_eq(neg_inf.add(@Concurrent.Duration::Finite(-1L)), neg_inf)
  assert_eq(@Concurrent.Duration::Finite(-1L).add(neg_inf), neg_inf)
  // Effect: Infinity + -Infinity == zero.
  assert_eq(
    @Concurrent.Duration::infinity().add(neg_inf),
    @Concurrent.Duration::zero(),
  )
  assert_eq(
    neg_inf.add(@Concurrent.Duration::infinity()),
    @Concurrent.Duration::zero(),
  )
  // Negative overflow saturates to -Infinity instead of wrapping positive.
  assert_eq(
    @Concurrent.Duration::Finite(i64_min + 1L).add(
      @Concurrent.Duration::Finite(-1L),
    ),
    neg_inf,
  )
  // Positive overflow still saturates to Infinity.
  assert_eq(
    @Concurrent.Duration::Finite(i64_max).add(@Concurrent.Duration::nanos(1L)),
    @Concurrent.Duration::infinity(),
  )
}

///|
test "Duration::sub and abs_diff never overflow with negative operands" {
  let neg_inf = @Concurrent.Duration::negative_infinity()
  // Regression: 0 - (-Infinity) used to return -Infinity.
  assert_eq(
    @Concurrent.Duration::zero().sub(neg_inf),
    @Concurrent.Duration::infinity(),
  )
  // Regression: MAX - (-1) used to wrap to -Infinity.
  assert_eq(
    @Concurrent.Duration::Finite(i64_max).sub(@Concurrent.Duration::Finite(-1L)),
    @Concurrent.Duration::infinity(),
  )
  // Signed like Effect: -Infinity stays -Infinity and differences can be negative.
  assert_eq(neg_inf.sub(@Concurrent.Duration::seconds(1L)), neg_inf)
  assert_eq(
    @Concurrent.Duration::seconds(1L).sub(@Concurrent.Duration::seconds(3L)),
    @Concurrent.Duration::seconds(2L).negate(),
  )
  // A negative result past the Int64 range saturates to -Infinity.
  assert_eq(
    @Concurrent.Duration::Finite(-i64_max).sub(@Concurrent.Duration::Finite(5L)),
    neg_inf,
  )
  assert_eq(
    @Concurrent.Duration::seconds(1L).sub(
      @Concurrent.Duration::seconds(2L).negate(),
    ),
    @Concurrent.Duration::seconds(3L),
  )
  // abs_diff
  assert_eq(
    @Concurrent.Duration::zero().abs_diff(neg_inf),
    @Concurrent.Duration::infinity(),
  )
  assert_eq(neg_inf.abs_diff(neg_inf), @Concurrent.Duration::zero())
  assert_eq(
    @Concurrent.Duration::Finite(i64_max).abs_diff(
      @Concurrent.Duration::Finite(-5L),
    ),
    @Concurrent.Duration::infinity(),
  )
  assert_eq(
    @Concurrent.Duration::Finite(-3L).abs_diff(@Concurrent.Duration::Finite(4L)),
    @Concurrent.Duration::Finite(7L),
  )
}

///|
test "Duration::times/scale/divided_by keep the sign of negative durations" {
  let neg_inf = @Concurrent.Duration::negative_infinity()
  let neg_1s = @Concurrent.Duration::seconds(1L).negate()
  // Regression: MIN * 2 wrapped to zero.
  assert_eq(neg_inf.times(2L), neg_inf)
  // Regression: a large negative product wrapped positive.
  assert_eq(
    @Concurrent.Duration::Finite(-6_000_000_000_000_000_000L).times(2L),
    neg_inf,
  )
  assert_eq(
    @Concurrent.Duration::Finite(-5L).times(3L),
    @Concurrent.Duration::Finite(-15L),
  )
  // Regression: negative values were reinterpreted as ~2^64 and saturated to Infinity.
  assert_eq(neg_1s.scale(1.0), neg_1s)
  assert_eq(
    @Concurrent.Duration::seconds(3L).negate().scale(0.5),
    @Concurrent.Duration::millis(1500L).negate(),
  )
  assert_eq(neg_inf.scale(0.5), neg_inf)
  assert_eq(neg_1s.scale(1.0 / 0.0), neg_inf)
  // Regression: -2s / 2 used to be ~+292 years.
  assert_eq(
    @Concurrent.Duration::seconds(2L).negate().divided_by(2.0),
    Some(neg_1s),
  )
  assert_eq(neg_inf.divided_by(4.0), Some(neg_inf))
  assert_eq(neg_inf.divided_by(1.0 / 0.0), None)
  assert_eq(neg_1s.divided_by(0.0), None)
  // A zero factor yields zero; a negative factor flips the sign like Effect.
  assert_eq(neg_1s.times(0L), @Concurrent.Duration::zero())
  assert_eq(neg_1s.scale(-2.0), @Concurrent.Duration::seconds(2L))
  assert_eq(neg_1s.times(-3L), @Concurrent.Duration::seconds(3L))
  assert_eq(neg_inf.times(-1L), @Concurrent.Duration::infinity())
}

///|
test "Duration conversions and formatting of -Infinity and negative values" {
  let neg_inf = @Concurrent.Duration::negative_infinity()
  let neg_inf_f = -1.0 / 0.0
  assert_eq(neg_inf.to_minutes(), neg_inf_f)
  assert_eq(neg_inf.to_hours(), neg_inf_f)
  assert_eq(neg_inf.to_days(), neg_inf_f)
  assert_eq(neg_inf.to_weeks(), neg_inf_f)
  assert_eq(neg_inf.to_hrtime(), None)
  assert_eq(neg_inf.parts(), None)
  assert_eq(neg_inf.format_parts(), "-Infinity")
  assert_eq(@Concurrent.Duration::infinity().format_parts(), "Infinity")
  assert_eq(neg_inf.format_iso(), None)
  assert_eq(
    @Concurrent.Duration::seconds(1L).negate().format_iso(),
    Some("-PT1S"),
  )
  assert_eq(
    @Concurrent.Duration::from_parts(days=1L, hours=2L, millis=500L)
    .negate()
    .format_iso(),
    Some("-P1DT2H0.5S"),
  )
  assert_eq(@Concurrent.Duration::minutes(-3L).to_hrtime(), Some((-180L, 0L)))
  assert_eq(@Concurrent.Duration::seconds(90L).negate().to_minutes(), -1.5)
}

///|
test "Schedule::exponential / jittered treat NaN as neutral and never spin" {
  // Regression: a NaN factor produced 0ms delays (a retry storm).
  let nan = 0.0 / 0.0
  assert_eq(
    @Concurrent.Schedule::exponential(100L, nan, 1000L).delay_for(3),
    Some(100L),
  )
  // Regression: a non-growing exponential iterated `attempt` times (up to Int32::MAX).
  assert_eq(
    @Concurrent.Schedule::exponential(0L, 1.0, 1000L).delay_for(2147483647),
    Some(0L),
  )
  assert_eq(
    @Concurrent.Schedule::exponential(5L, 1.0, 1000L).delay_for(2147483647),
    Some(5L),
  )
  assert_eq(
    @Concurrent.Schedule::exponential(10L, 2.0, 1000L).delay_for(2147483647),
    Some(1000L),
  )
  assert_eq(
    @Concurrent.Schedule::exponential(10L, 2.0, 1000L).delay_for(3),
    Some(80L),
  )
  // NaN jitter ratio clamps to 0 (no jitter); NaN rng_unit clamps to 0.
  assert_eq(
    @Concurrent.Schedule::spaced(100L).jittered(nan).delay_for(0),
    Some(100L),
  )
  assert_eq(
    @Concurrent.Schedule::spaced(100L).jittered(0.5).delay_for(0, rng_unit=nan),
    Some(50L),
  )
  // Jitter stays inside [1 - ratio, 1 + ratio].
  for u in [0.0, 0.25, 0.5, 0.75, 1.0] {
    let d = @Concurrent.Schedule::spaced(1000L)
      .jittered(0.2)
      .delay_for(0, rng_unit=u)
    guard d is Some(ms) else { fail("jittered schedule ended") }
    assert_true(ms >= 800L && ms <= 1200L)
  }
  // and_then of finite schedules: lengths add up without overflow.
  let s = @Concurrent.Schedule::recurs(2).and_then(
    @Concurrent.Schedule::spaced(7L),
  )
  assert_eq(s.delay_for(1), Some(0L))
  assert_eq(s.delay_for(2), Some(7L))
  let huge = @Concurrent.Schedule::recurs(2147483647)
    .and_then(@Concurrent.Schedule::recurs(2147483647))
    .and_then(@Concurrent.Schedule::spaced(9L))
  assert_eq(huge.delay_for(0), Some(0L))
}

///|
test "Clock::current_time_nanos and Clock::fake saturate instead of wrapping" {
  let near_max = @Concurrent.Clock::fake(start_ms=i64_max - 5L)
  assert_eq(near_max.current_time_nanos(), i64_max)
  near_max.advance_ms(100L)
  assert_eq(near_max.now_ms(), i64_max)
  let negative = @Concurrent.Clock::fake(start_ms=-10_000_000_000_000L)
  assert_eq(negative.current_time_nanos(), -i64_max)
  let normal = @Concurrent.Clock::fake(start_ms=1_500L)
  assert_eq(normal.current_time_nanos(), 1_500_000_000L)
  normal.advance_ms(-10L)
  assert_eq(normal.now_ms(), 1_500L)
}

///|
priv struct Res {
  id : Int32
}

///|
test "Pool::release twice does not hand out the same resource twice" {
  let next : Ref[Int32] = { val: 0, }
  let destroyed : Array[Int32] = []
  let pool : @Concurrent.Pool[Res] = @Concurrent.Pool::new(
    2,
    () => {
      next.val = next.val + 1
      Ok({ id: next.val, })
    },
    r => destroyed.push(r.id),
  )
  let a = pool.acquire()
  pool.release(a)
  // Regression: the duplicate release pushed `a` to the idle list a second time.
  pool.release(a)
  assert_eq(pool.stats(), (0, 1, 1))
  let x = pool.acquire()
  let y = pool.acquire()
  assert_true(!physical_equal(x, y))
  assert_eq(destroyed, [])
  // Pool is exhausted at capacity 2.
  let exhausted : Result[Res, Error] = Ok(pool.acquire()) catch { e => Err(e) }
  assert_true(exhausted is Err(@Concurrent.PoolError::Exhausted(2)))
  pool.release(x, healthy=false)
  assert_eq(destroyed, [x.id])
  assert_eq(pool.close(), 0)
  pool.release(y)
  assert_eq(destroyed, [x.id, y.id])
  let closed : Result[Res, Error] = Ok(pool.acquire()) catch { e => Err(e) }
  assert_true(closed is Err(@Concurrent.PoolError::Closed))
}

///|
test "Pool::with_resource releases on raise and can invalidate the resource" {
  let destroyed : Array[Int32] = []
  let pool : @Concurrent.Pool[Res] = @Concurrent.Pool::new(
    1,
    () => Ok({ id: 7, }),
    r => destroyed.push(r.id),
  )
  let r : Result[Unit, Error] = Ok(pool.with_resource(_ => fail("boom"))) catch {
    e => Err(e)
  }
  assert_true(r is Err(_))
  assert_eq(pool.stats(), (0, 1, 1))
  let r2 : Result[Unit, Error] = Ok(
    pool.with_resource(_ => fail("boom"), invalidate_on_error=true),
  ) catch {
    e => Err(e)
  }
  assert_true(r2 is Err(_))
  assert_eq(pool.stats(), (0, 0, 1))
  assert_eq(destroyed, [7])
  let failing : @Concurrent.Pool[Res] = @Concurrent.Pool::new(
    1,
    () => Err("nope"),
    _ => (),
  )
  let r3 : Result[Res, Error] = Ok(failing.acquire()) catch { e => Err(e) }
  assert_true(r3 is Err(@Concurrent.PoolError::CreationFailed("nope")))
  assert_eq(failing.stats(), (0, 0, 0))
}

///|
test "RcMap::invalidate defers destroy until outstanding references are released" {
  let clock = @Concurrent.Clock::fake()
  let created : Ref[Int32] = { val: 0, }
  let destroyed : Array[(String, Int32)] = []
  let map : @Concurrent.RcMap[String, Int32] = @Concurrent.RcMap::new(
    clock,
    0L,
    _ => {
      created.val = created.val + 1
      Ok(created.val)
    },
    (k, v) => destroyed.push((k, v)),
  )
  assert_eq(map.acquire("k"), Ok(1))
  assert_true(map.invalidate("k"))
  // Regression: v1 used to be destroyed while its holder still used it.
  assert_eq(destroyed, [])
  assert_false(map.has("k"))
  assert_eq(map.acquire("k"), Ok(2))
  assert_eq(map.ref_count("k"), 1)
  // The stale holder releases: v1 is destroyed, the fresh v2 is untouched.
  map.release("k")
  assert_eq(destroyed, [("k", 1)])
  assert_eq(map.ref_count("k"), 1)
  map.release("k")
  assert_eq(destroyed, [("k", 1), ("k", 2)])
  assert_eq(map.size(), 0)
  // Unreferenced entries are destroyed immediately.
  let ttl_map : @Concurrent.RcMap[String, Int32] = @Concurrent.RcMap::new(
    clock,
    1000L,
    _ => Ok(9),
    (k, v) => destroyed.push((k, v)),
  )
  assert_eq(ttl_map.acquire("idle"), Ok(9))
  ttl_map.release("idle")
  assert_true(ttl_map.has("idle"))
  assert_true(ttl_map.invalidate("idle"))
  assert_eq(destroyed[destroyed.length() - 1], ("idle", 9))
  assert_false(ttl_map.invalidate("idle"))
  // TTL expiry
  assert_eq(ttl_map.acquire("t"), Ok(9))
  ttl_map.release("t")
  clock.advance_ms(999L)
  assert_eq(ttl_map.evict_expired(), 0)
  ttl_map.touch("t")
  clock.advance_ms(999L)
  assert_eq(ttl_map.evict_expired(), 0)
  clock.advance_ms(1L)
  assert_eq(ttl_map.evict_expired(), 1)
  assert_eq(ttl_map.get_option("t"), None)
}

///|
test "Scope sequential close runs finalizers and children in registration-order LIFO" {
  let order : Array[String] = []
  let scope = @Concurrent.Scope::new()
  scope.add_finalizer("a", _ => {
    order.push("a")
    Ok(())
  })
  let child = scope.fork().unwrap()
  child.add_finalizer("c1", _ => {
    order.push("c1")
    Ok(())
  })
  scope.add_finalizer("b", _ => {
    order.push("b")
    Ok(())
  })
  child.add_finalizer("c2", exit => {
    order.push("c2:\{exit is Failed(_)}")
    Ok(())
  })
  let fails = scope.close_sequential(
    Failed("boom"),
    @Concurrent.CancelToken::new(),
    @Concurrent.Clock::fake(),
    0L,
  )
  assert_eq(fails, [])
  assert_eq(order, ["b", "c2:true", "c1", "a"])
  assert_true(child.is_closed())
  // Idempotent: closing again runs nothing.
  ignore(
    scope.close_sequential(
      Succeeded,
      @Concurrent.CancelToken::new(),
      @Concurrent.Clock::fake(),
      0L,
    ),
  )
  assert_eq(order.length(), 4)
  assert_true(scope.fork() is Err(_))
}

///|
test "Scope finalizer errors are all collected and a closed child detaches" {
  let order : Array[String] = []
  let scope = @Concurrent.Scope::new()
  scope.add_finalizer("first", _ => {
    order.push("first")
    Err("first failed")
  })
  let child = scope.fork().unwrap()
  child.add_finalizer("child", _ => {
    order.push("child")
    Ok(())
  })
  scope.add_finalizer("second", _ => {
    order.push("second")
    Err("second failed")
  })
  // Closing the child early detaches it; the parent never re-runs it.
  ignore(
    child.close_sequential(
      Succeeded,
      @Concurrent.CancelToken::new(),
      @Concurrent.Clock::fake(),
      0L,
    ),
  )
  let fails = scope.close_sequential(
    Succeeded,
    @Concurrent.CancelToken::new(),
    @Concurrent.Clock::fake(),
    0L,
  )
  assert_eq(order, ["child", "second", "first"])
  assert_eq(fails.map(f => f.resource), ["second", "first"])
  assert_eq(fails.map(f => f.message), ["second failed", "first failed"])
  assert_true(fails.all(f => !f.timed_out))
}

///|
test "Scope late finalizers run immediately with the close exit and record failures" {
  let scope = @Concurrent.Scope::new()
  ignore(
    scope.close_sequential(
      Interrupted(Shutdown("bye")),
      @Concurrent.CancelToken::new(),
      @Concurrent.Clock::fake(),
      0L,
    ),
  )
  let seen : Array[@Concurrent.ExitStatus] = []
  scope.add_finalizer("late-ok", exit => {
    seen.push(exit)
    Ok(())
  })
  assert_eq(seen, [Interrupted(Shutdown("bye"))])
  let checked = scope.add_finalizer_checked("late-bad", _ => Err("late boom"))
  assert_true(checked is Err({ resource: "late-bad", .. }))
  assert_eq(scope.late_cleanup_failures().length(), 1)
  // A second close reports the late failures without re-running anything.
  let again = scope.close_sequential(
    Succeeded,
    @Concurrent.CancelToken::new(),
    @Concurrent.Clock::fake(),
    0L,
  )
  assert_eq(again.map(f => f.message), ["late boom"])
  // acquire_release on a closed scope releases the freshly acquired value at once.
  let released : Array[Int32] = []
  let r : Result[Int32, String] = scope.acquire_release("res", () => Ok(5), (
    v,
    _,
  ) => {
    released.push(v)
    Ok(())
  })
  assert_eq(r, Ok(5))
  assert_eq(released, [5])
  let refused : @Concurrent.Outcome[Int32, String] = scope.try_acquire_release(
    "res",
    () => Ok(6),
    (_, _) => Ok(()),
  )
  assert_true(refused is Defect(_))
}

///|
test "Scope cumulative budget skips remaining sequential finalizers; parallel runs all" {
  let clock = @Concurrent.Clock::fake()
  let ran : Array[String] = []
  let seq = @Concurrent.Scope::new()
  seq.add_finalizer("cheap", _ => {
    ran.push("cheap")
    Ok(())
  })
  seq.add_finalizer("slow", _ => {
    ran.push("slow")
    clock.advance_ms(150L)
    Ok(())
  })
  let fails = seq.close_sequential(
    Succeeded,
    @Concurrent.CancelToken::new(),
    clock,
    100L,
  )
  assert_eq(ran, ["slow"])
  assert_eq(fails.length(), 2)
  assert_true(fails.all(f => f.timed_out))
  assert_eq(fails.map(f => f.resource), ["slow", "cheap"])
  // Parallel strategy: every entry runs and each is judged against its own budget.
  let ran2 : Array[String] = []
  let par = @Concurrent.Scope::new(strategy=Parallel)
  assert_eq(par.strategy(), Parallel)
  par.add_finalizer("cheap", _ => {
    ran2.push("cheap")
    Err("cheap failed")
  })
  par.add_finalizer("slow", _ => {
    ran2.push("slow")
    clock.advance_ms(150L)
    Ok(())
  })
  let child = par.fork().unwrap()
  assert_eq(child.strategy(), Parallel)
  child.add_finalizer("child", _ => {
    ran2.push("child")
    Ok(())
  })
  let fails2 = par.close_sequential(
    Succeeded,
    @Concurrent.CancelToken::new(),
    clock,
    100L,
  )
  assert_eq(ran2, ["child", "slow", "cheap"])
  assert_eq(fails2.map(f => (f.resource, f.timed_out)), [
    ("slow", true),
    ("cheap", false),
  ])
}

///|
test "close is shielded from a cancelled token and with_scope_sync merges causes" {
  let token = @Concurrent.CancelToken::new()
  let order : Array[String] = []
  let (out, cause) : (
    @Concurrent.Outcome[Int32, String],
    @Concurrent.Cause[String],
  ) = @Concurrent.with_scope_sync(token, @Concurrent.Clock::fake(), 0L, (
    scope,
    tok,
  ) => {
    scope.add_finalizer("r1", _ => {
      order.push("r1:\{tok.is_effectively_cancelled()}")
      Err("r1 failed")
    })
    tok.cancel(UserRequested("stop"))
    Failure("body failed")
  })
  // Finalizers still run (shielded) even though the token was cancelled.
  assert_eq(order, ["r1:false"])
  assert_true(
    out is FailureWithCleanup("body failed", [{ resource: "r1", .. }]),
  )
  assert_eq(cause.size(), 2)
  assert_eq(cause.first_failure(), Some("body failed"))
  assert_eq(cause.all_cleanup_failures().length(), 1)
  // A pre-cancelled token never runs the body.
  let (out2, _) : (
    @Concurrent.Outcome[Int32, String],
    @Concurrent.Cause[String],
  ) = @Concurrent.with_scope_sync(token, @Concurrent.Clock::fake(), 0L, (_, _) => {
    fail("body must not run") catch {
      _ => Success(0)
    }
  })
  assert_eq(out2, Interrupted(UserRequested("stop")))
}

///|
test "bracket_protected_sync releases after use failure and skips release on acquire failure" {
  let released : Array[Int32] = []
  let out : @Concurrent.Outcome[Int32, String] = @Concurrent.bracket_protected_sync(
    "res",
    @Concurrent.CancelToken::new(),
    @Concurrent.Clock::fake(),
    0L,
    () => Success(3),
    r => {
      released.push(r)
      Ok(())
    },
    (_, _) => Failure("use failed"),
  )
  assert_eq(out, Failure("use failed"))
  assert_eq(released, [3])
  let out2 : @Concurrent.Outcome[Int32, String] = @Concurrent.bracket_protected_sync(
    "res",
    @Concurrent.CancelToken::new(),
    @Concurrent.Clock::fake(),
    0L,
    () => Failure("acquire failed"),
    r => {
      released.push(r)
      Ok(())
    },
    (r, _) => Success(r),
  )
  assert_eq(out2, Failure("acquire failed"))
  assert_eq(released, [3])
  // Release failure after success becomes a defect, never a silent success.
  let (out3, cause3) : (
    @Concurrent.Outcome[Int32, String],
    @Concurrent.Cause[String],
  ) = @Concurrent.bracket_protected_sync_with_cause(
    "res",
    @Concurrent.CancelToken::new(),
    @Concurrent.Clock::fake(),
    0L,
    () => Success(1),
    _ => Err("release failed"),
    (r, _) => Success(r),
  )
  assert_true(out3 is Defect(_))
  assert_eq(cause3.all_cleanup_failures().length(), 1)
  // A cancelled token never acquires.
  let token = @Concurrent.CancelToken::new()
  token.cancel(Shutdown("down"))
  let acquired : Ref[Bool] = { val: false, }
  let out4 : @Concurrent.Outcome[Int32, String] = @Concurrent.bracket_protected_sync(
    "res",
    token,
    @Concurrent.Clock::fake(),
    0L,
    () => {
      acquired.val = true
      Success(1)
    },
    _ => Ok(()),
    (r, _) => Success(r),
  )
  assert_eq(out4, Interrupted(Shutdown("down")))
  assert_false(acquired.val)
}

///|
test "run_fail_fast_sync stops at the first failure and cancels the token" {
  let ran : Array[String] = []
  let token = @Concurrent.CancelToken::new()
  let child = token.child()
  let tasks : Array[
    (String, (@Concurrent.CancelToken) -> @Concurrent.Outcome[Int32, String]),
  ] = [
    (
      "a",
      _ => {
        ran.push("a")
        Success(1)
      },
    ),
    (
      "b",
      _ => {
        ran.push("b")
        Failure("b failed")
      },
    ),
    (
      "c",
      _ => {
        ran.push("c")
        Success(3)
      },
    ),
  ]
  let out = @Concurrent.run_fail_fast_sync(tasks[:], token)
  assert_eq(out, Failure("b failed"))
  assert_eq(ran, ["a", "b"])
  assert_eq(token.reason(), Some(SiblingFailed("b")))
  // Cancellation propagated to (and detached) the child.
  assert_true(child.is_cancelled())
  assert_eq(token.child_count(), 0)
  let ok : @Concurrent.Outcome[Array[Int32], String] = @Concurrent.run_fail_fast_sync(
    [("x", fn(_t) { @Concurrent.Outcome::Success(1) })][:],
    @Concurrent.CancelToken::new(),
  )
  assert_eq(ok, Success([1]))
}

///|
test "CancelToken children, detach and nested protect_from_cancel" {
  let root = @Concurrent.CancelToken::new()
  let a = root.child()
  let b = a.child()
  assert_eq(root.child_count(), 1)
  b.detach()
  assert_eq(a.child_count(), 0)
  root.cancel(UserRequested("r"))
  assert_true(a.is_cancelled())
  assert_false(b.is_cancelled())
  // A child of a cancelled parent starts cancelled and is not retained.
  let late = root.child()
  assert_eq(late.reason(), Some(UserRequested("r")))
  assert_eq(root.child_count(), 0)
  // The first reason wins.
  a.cancel(Shutdown("later"))
  assert_eq(a.reason(), Some(UserRequested("r")))
  // Shield depth is restored even when the shielded body raises.
  let r : Result[Unit, Error] = Ok(
    a.protect_from_cancel(() => {
      assert_false(a.is_effectively_cancelled())
      a.protect_from_cancel(() => assert_false(a.is_effectively_cancelled()))
      fail("raised inside shield")
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(r is Err(_))
  assert_true(a.is_effectively_cancelled())
}
