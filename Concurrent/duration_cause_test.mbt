///|
fn[D : @Concurrent.ToDuration] convert_to_duration(
  d : D,
) -> @Concurrent.Duration {
  d.to_duration()
}

///|
test "Duration constructors, conversions, clamping, and overflow saturation" {
  assert_true(@Concurrent.Duration::zero().is_zero())
  assert_true(@Concurrent.Duration::zero().is_finite())
  assert_false(@Concurrent.Duration::infinity().is_zero())
  assert_false(@Concurrent.Duration::infinity().is_finite())

  assert_eq(@Concurrent.Duration::nanos(-5L), @Concurrent.Duration::zero())
  assert_eq(@Concurrent.Duration::millis(-10L), @Concurrent.Duration::zero())
  assert_eq(@Concurrent.Duration::nanos(42L).to_nanos(), Some(42L))
  assert_eq(@Concurrent.Duration::micros(7L).to_nanos(), Some(7_000L))
  assert_eq(@Concurrent.Duration::micros(7L).to_micros(), Some(7L))
  assert_eq(@Concurrent.Duration::millis(250L).to_millis(), Some(250L))
  assert_eq(@Concurrent.Duration::millis(250L).to_micros(), Some(250_000L))
  assert_eq(@Concurrent.Duration::seconds(3L).to_millis(), Some(3_000L))
  assert_eq(@Concurrent.Duration::minutes(2L).to_millis(), Some(120_000L))
  assert_eq(@Concurrent.Duration::hours(1L).to_millis(), Some(3_600_000L))
  assert_eq(@Concurrent.Duration::days(1L).to_millis(), Some(86_400_000L))

  let parts = @Concurrent.Duration::from_parts(
    days=1L,
    hours=2L,
    minutes=3L,
    seconds=4L,
    millis=5L,
    micros=6L,
    nanos=7L,
  )
  let expected_ns = 86_400_000_000_000L +
    7_200_000_000_000L +
    180_000_000_000L +
    4_000_000_000L +
    5_000_000L +
    6_000L +
    7L
  assert_eq(parts.to_nanos(), Some(expected_ns))
  assert_eq(@Concurrent.Duration::millis(1500L).to_seconds_f64(), 1.5)

  // Infinity conversions & saturation on overflow
  let inf = @Concurrent.Duration::infinity()
  assert_eq(inf.to_nanos(), None)
  assert_eq(inf.to_micros(), None)
  assert_eq(inf.to_millis(), None)
  assert_true(inf.to_seconds_f64() > 1.0e300)
  assert_eq(@Concurrent.Duration::days(200_000L), inf)
  assert_eq(
    @Concurrent.Duration::nanos(9223372036854775800L).add(
      @Concurrent.Duration::nanos(100L),
    ),
    inf,
  )
}

///|
test "Duration arithmetic, scaling, division, ordering, clamp, between, and ToDuration" {
  let d1 = @Concurrent.Duration::millis(100L)
  let d2 = @Concurrent.Duration::millis(250L)
  let inf = @Concurrent.Duration::infinity()

  assert_eq(d1.add(d2), @Concurrent.Duration::millis(350L))
  assert_eq(d2.sub(d1), @Concurrent.Duration::millis(150L))
  assert_eq(d1.sub(d2), @Concurrent.Duration::millis(150L).negate())
  assert_eq(inf.sub(d1), inf)
  assert_eq(inf.sub(inf), @Concurrent.Duration::zero())
  assert_eq(d1.sub(inf), @Concurrent.Duration::negative_infinity())

  assert_eq(d1.scale(2.5), @Concurrent.Duration::millis(250L))
  assert_eq(d1.scale(0.0), @Concurrent.Duration::zero())
  assert_eq(d1.scale(-3.0), @Concurrent.Duration::millis(300L).negate())
  assert_eq(d1.scale(0.0 / 0.0), @Concurrent.Duration::zero())
  assert_eq(inf.scale(0.0), @Concurrent.Duration::zero())
  assert_eq(inf.scale(2.0), inf)

  assert_eq(d2.divided_by(2.0), Some(@Concurrent.Duration::millis(125L)))
  assert_eq(d2.divided_by(0.0), None)
  assert_eq(d2.divided_by(-1.0), Some(d2.negate()))
  assert_eq(d2.divided_by(0.0 / 0.0), None)
  assert_eq(inf.divided_by(2.0), Some(inf))
  assert_eq(inf.divided_by(1.0 / 0.0), None)
  assert_eq(d2.divided_by(1.0 / 0.0), None)

  assert_true(d1 < d2)
  assert_true(d2 < inf)
  assert_eq(d1.min(d2), d1)
  assert_eq(d1.max(d2), d2)
  assert_eq(d2.max(inf), inf)
  assert_eq(@Concurrent.Duration::millis(50L).clamp(minimum=d1, maximum=d2), d1)
  assert_eq(
    @Concurrent.Duration::millis(500L).clamp(minimum=d1, maximum=d2),
    d2,
  )
  assert_eq(
    @Concurrent.Duration::millis(150L).clamp(minimum=d1, maximum=d2),
    @Concurrent.Duration::millis(150L),
  )
  assert_true(
    @Concurrent.Duration::millis(150L).between(minimum=d1, maximum=d2),
  )
  assert_false(
    @Concurrent.Duration::millis(50L).between(minimum=d1, maximum=d2),
  )
  assert_true("\{d1}".contains("Finite"))
  assert_true("\{inf}".contains("Infinity"))

  // ToDuration impls
  assert_eq(convert_to_duration(d1), d1)
  assert_eq(convert_to_duration(45), @Concurrent.Duration::millis(45L))
  assert_eq(convert_to_duration(90L), @Concurrent.Duration::millis(90L))
  assert_eq(convert_to_duration(1.5), @Concurrent.Duration::micros(1500L))
  assert_eq(convert_to_duration(-5.0), @Concurrent.Duration::zero())
  assert_eq(convert_to_duration(0.0 / 0.0), @Concurrent.Duration::zero())
  assert_eq(convert_to_duration(1.0 / 0.0), inf)
}

///|
test "Cause Effect v4 combinators preserve lossless multi-reason semantics" {
  let empty : @Concurrent.Cause[String] = @Concurrent.Cause::empty()
  assert_eq(empty.size(), 0)
  assert_false(empty.is_fail_only())
  assert_false(empty.is_interrupted_only())
  assert_false(empty.is_die_only())
  assert_eq(empty.pretty(), "")
  assert_eq(empty.squash_with(e => e), "Empty cause")

  let fail_only : @Concurrent.Cause[String] = @Concurrent.Cause::fail("e1").combine(
    @Concurrent.Cause::fail("e2"),
  )
  assert_eq(fail_only.size(), 2)
  assert_true(fail_only.is_fail_only())
  assert_false(fail_only.is_die_only())
  assert_eq(fail_only.find_fail(), Some("e1"))
  assert_eq(fail_only.find_die(), None)
  assert_eq(fail_only.find_interrupt(), None)

  let die_only : @Concurrent.Cause[String] = @Concurrent.Cause::die({
    message: "invariant broken",
    location: "test",
  })
  assert_true(die_only.is_die_only())
  assert_eq(die_only.squash_with(e => e), "invariant broken")

  let int_only : @Concurrent.Cause[String] = @Concurrent.Cause::interrupt(
    TimedOut(50L),
  )
  assert_true(int_only.is_interrupted_only())
  assert_eq(
    int_only.find_interrupt(),
    Some(@Concurrent.CancelReason::TimedOut(50L)),
  )

  let mixed = fail_only
    .combine(die_only)
    .combine(int_only)
    .combine(
      @Concurrent.Cause::cleanup({
        resource: "sock",
        message: "close failed",
        timed_out: true,
      }),
    )
  assert_eq(mixed.size(), 5)
  assert_false(mixed.is_fail_only())
  assert_eq(mixed.squash_with(e => "err:" + e), "err:e1")
  assert_eq(mixed.strip_interrupts().size(), 4)
  assert_false(mixed.strip_interrupts().has_interrupt())
  assert_eq(mixed.strip_failures().size(), 3)
  assert_eq(mixed.strip_failures().find_fail(), None)
  assert_true(mixed.keep_defects().is_die_only())
  assert_eq(mixed.keep_defects().size(), 1)

  let mapped = mixed.map(e => e + "!")
  assert_eq(mapped.all_failures(), ["e1!", "e2!"])
  assert_eq(mapped.all_defects().length(), 1)
  assert_eq(mapped.all_interrupts().length(), 1)

  let flat_mapped = mixed.flat_map(e => {
    @Concurrent.Cause::fail(e.length()).append_reason(
      Die({ message: "expanded:" + e, location: "fm", }),
    )
  })
  assert_eq(flat_mapped.all_failures(), [2, 2])
  assert_eq(flat_mapped.all_defects().length(), 3)
  assert_eq(flat_mapped.all_interrupts().length(), 1)

  let filtered = mixed.filter_reasons(r => r is Cleanup(_))
  assert_eq(filtered.size(), 1)
  assert_eq(filtered.all_cleanup_failures().length(), 1)

  let pretty = mixed.pretty()
  assert_true(pretty.contains("Error: e1"))
  assert_true(pretty.contains("Error: invariant broken\n    at test"))
  // interrupts are only rendered when nothing else failed (Effect Cause.pretty)
  assert_false(pretty.contains("Interrupt"))
  assert_true(pretty.contains("CleanupError: sock: close failed (timed out)"))
}

///|
test "Exit Effect v4 combinators zip, flat_map, flatten, match, and options" {
  let ok1 : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(10)
  let ok2 : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(20)
  let f1 : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail("bad-1")
  let f2 : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail("bad-2")
  let d1 : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::die({
    message: "crash",
    location: "loc",
  })
  let i1 : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::interrupt(
    UserRequested("stop"),
  )

  assert_eq(ok1.value_option(), Some(10))
  assert_eq(ok1.cause_option(), None)
  assert_eq(f1.value_option(), None)
  assert_eq(f1.cause_option(), Some(@Concurrent.Cause::fail("bad-1")))
  assert_true(d1.is_failure())
  assert_true(i1.is_failure())

  assert_eq(ok1.zip(ok2), @Concurrent.Exit::succeed((10, 20)))
  assert_eq(ok1.zip_with(ok2, (a, b) => a + b), @Concurrent.Exit::succeed(30))

  // Dual failure zip preserves BOTH failure causes losslessly.
  let dual = f1.zip(f2)
  match dual.cause_option() {
    Some(c) => assert_eq(c.all_failures(), ["bad-1", "bad-2"])
    None => fail("expected dual failure cause")
  }

  assert_eq(
    ok1.flat_map(x => @Concurrent.Exit::succeed(x * 3)),
    @Concurrent.Exit::succeed(30),
  )
  assert_eq(
    f1.flat_map(x => @Concurrent.Exit::succeed(x * 3)),
    @Concurrent.Exit::fail("bad-1"),
  )

  let nested : @Concurrent.Exit[@Concurrent.Exit[Int32, String], String] = @Concurrent.Exit::succeed(
    ok2,
  )
  assert_eq(nested.flatten(), ok2)
  let nested_fail : @Concurrent.Exit[@Concurrent.Exit[Int32, String], String] = @Concurrent.Exit::fail_cause(
    @Concurrent.Cause::fail("outer"),
  )
  assert_eq(nested_fail.flatten(), @Concurrent.Exit::fail("outer"))

  assert_eq(ok1.get_or_else(_ => 99), 10)
  assert_eq(f1.get_or_else(c => c.size() * 100), 100)
  assert_true(ok1.exists(x => x == 10))
  assert_false(ok1.exists(x => x == 11))
  assert_false(f1.exists(_ => true))

  let seen : Array[Int32] = []
  ok1.for_each(x => seen.push(x))
  f1.for_each(x => seen.push(x))
  assert_eq(seen, [10])

  let matched_ok = ok1.match_exit(on_success=v => "ok:\{v}", on_failure=c => {
    "fail:\{c.size()}"
  })
  let matched_fail = f1.match_exit(on_success=v => "ok:\{v}", on_failure=c => {
    "fail:\{c.size()}"
  })
  assert_eq(matched_ok, "ok:10")
  assert_eq(matched_fail, "fail:1")
}
