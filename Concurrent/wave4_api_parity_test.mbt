///|
test "Wave4 Version: get_current_version, set_current_version, and version" {
  let initial = @Concurrent.get_current_version()
  assert_eq(initial, @Concurrent.version())
  @Concurrent.set_current_version("0.6.0-wave4")
  assert_eq(@Concurrent.get_current_version(), "0.6.0-wave4")
  assert_eq(@Concurrent.version(), "0.7.1")
  @Concurrent.set_current_version(initial)
  assert_eq(@Concurrent.get_current_version(), initial)
}

///|
test "Wave4 Duration: negative_infinity, is_negative, is_positive, abs, negate" {
  let five_s = @Concurrent.Duration::seconds(5L)
  let neg_five_s = five_s.negate()
  let zero = @Concurrent.Duration::zero()
  let pos_inf = @Concurrent.Duration::infinity()
  let neg_inf = @Concurrent.Duration::negative_infinity()

  assert_false(five_s.is_negative())
  assert_true(five_s.is_positive())
  assert_true(neg_five_s.is_negative())
  assert_false(neg_five_s.is_positive())
  assert_true(neg_five_s.is_finite())
  assert_eq(neg_five_s.to_nanos(), Some(-5_000_000_000L))
  assert_eq(neg_five_s.format(), "-5s")

  assert_eq(neg_five_s.abs(), five_s)
  assert_eq(five_s.abs(), five_s)
  assert_eq(neg_five_s.negate(), five_s)
  assert_eq(zero.negate(), zero)
  assert_false(zero.is_negative())
  assert_false(zero.is_positive())

  assert_true(neg_inf.is_negative())
  assert_false(neg_inf.is_positive())
  assert_false(neg_inf.is_finite())
  assert_eq(neg_inf.to_nanos(), None)
  assert_eq(neg_inf.to_millis(), None)
  assert_eq(neg_inf.format(), "-infinity")
  assert_eq(pos_inf.negate(), neg_inf)
  assert_eq(neg_inf.negate(), pos_inf)
  assert_eq(neg_inf.abs(), pos_inf)
  assert_eq(pos_inf.abs(), pos_inf)
}

///|
test "Wave4 Duration: comparisons and equals across signed and infinite bounds" {
  let neg_inf = @Concurrent.Duration::negative_infinity()
  let neg_one = @Concurrent.Duration::seconds(1L).negate()
  let zero = @Concurrent.Duration::zero()
  let one = @Concurrent.Duration::seconds(1L)
  let pos_inf = @Concurrent.Duration::infinity()

  assert_true(neg_inf.is_less_than(neg_one))
  assert_true(neg_one.is_less_than(zero))
  assert_true(zero.is_less_than(one))
  assert_true(one.is_less_than(pos_inf))
  assert_false(one.is_less_than(one))

  assert_true(one.is_less_than_or_equal_to(one))
  assert_true(neg_one.is_less_than_or_equal_to(zero))
  assert_false(one.is_less_than_or_equal_to(zero))

  assert_true(pos_inf.is_greater_than(one))
  assert_true(one.is_greater_than(neg_one))
  assert_false(one.is_greater_than(one))

  assert_true(one.is_greater_than_or_equal_to(one))
  assert_true(zero.is_greater_than_or_equal_to(neg_inf))
  assert_false(neg_inf.is_greater_than_or_equal_to(zero))

  assert_true(one.equals(@Concurrent.Duration::millis(1000L)))
  assert_true(neg_inf.equals(@Concurrent.Duration::infinity().negate()))
  assert_false(one.equals(neg_one))
}

///|
test "Wave4 Duration: match_, match_pair, and from_input_unsafe" {
  let s5 = @Concurrent.Duration::from_input_unsafe("5 seconds")
  assert_eq(s5, @Concurrent.Duration::seconds(5L))
  assert_eq(
    @Concurrent.Duration::from_input_unsafe("-250 millis"),
    @Concurrent.Duration::millis(250L).negate(),
  )
  assert_eq(
    @Concurrent.Duration::from_input_unsafe("-Infinity"),
    @Concurrent.Duration::negative_infinity(),
  )
  assert_eq(
    @Concurrent.Duration::from_input_unsafe("Infinity"),
    @Concurrent.Duration::infinity(),
  )

  let m1 = s5.match_(on_finite=ns => "ns:\{ns}", on_infinity=() => "inf")
  assert_eq(m1, "ns:5000000000")
  let m2 = @Concurrent.Duration::infinity().match_(on_finite=ns => "ns:\{ns}", on_infinity=() => {
    "+inf"
  })
  assert_eq(m2, "+inf")
  let m3 = @Concurrent.Duration::negative_infinity().match_(
    on_finite=ns => "ns:\{ns}",
    on_infinity=() => "+inf",
  )
  assert_eq(m3, "+inf")
  let m4 = @Concurrent.Duration::negative_infinity().match_(
    on_finite=ns => "ns:\{ns}",
    on_infinity=() => "+inf",
    on_negative_infinity=() => "-inf",
  )
  assert_eq(m4, "-inf")

  let p1 = @Concurrent.Duration::millis(3L).match_pair(
    @Concurrent.Duration::millis(4L),
    on_finite=(a, b) => a + b,
    on_infinity=(_, _) => -1L,
  )
  assert_eq(p1, 7_000_000L)
  let p2 = @Concurrent.Duration::millis(3L).match_pair(
    @Concurrent.Duration::negative_infinity(),
    on_finite=(a, b) => a + b,
    on_infinity=(_, _) => -1L,
  )
  assert_eq(p2, -1L)
}

///|
test "Wave4 Exit: filter_success, filter_value, filter_failure, filter_cause" {
  let ok : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(42)
  let err : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail("boom")

  assert_eq(ok.filter_success(), Ok(ok))
  assert_eq(err.filter_success(), Err(err))

  assert_eq(ok.filter_value(), Ok(42))
  assert_eq(err.filter_value(), Err(err))

  assert_eq(err.filter_failure(), Ok(err))
  assert_eq(ok.filter_failure(), Err(ok))

  assert_eq(err.filter_cause(), Ok(@Concurrent.Cause::fail("boom")))
  assert_eq(ok.filter_cause(), Err(ok))
}

///|
test "Wave4 Cause: make_*_reason and is_*_reason constructors and predicates" {
  let r_fail : @Concurrent.Reason[String] = @Concurrent.Cause::make_fail_reason(
    "bad",
  )
  let r_die : @Concurrent.Reason[String] = @Concurrent.Cause::make_die_reason({
    message: "crash",
    location: "test",
  })
  let r_int : @Concurrent.Reason[String] = @Concurrent.Cause::make_interrupt_reason(
    UserRequested("cancel"),
  )

  assert_true(@Concurrent.Cause::is_fail_reason(r_fail))
  assert_false(@Concurrent.Cause::is_die_reason(r_fail))
  assert_false(@Concurrent.Cause::is_interrupt_reason(r_fail))

  assert_true(@Concurrent.Cause::is_die_reason(r_die))
  assert_false(@Concurrent.Cause::is_fail_reason(r_die))
  assert_false(@Concurrent.Cause::is_interrupt_reason(r_die))

  assert_true(@Concurrent.Cause::is_interrupt_reason(r_int))
  assert_false(@Concurrent.Cause::is_fail_reason(r_int))
  assert_false(@Concurrent.Cause::is_die_reason(r_int))
}

///|
test "Wave4 Cause: filter_interruptors, done, and is_done" {
  let c_fail : @Concurrent.Cause[String] = @Concurrent.Cause::fail("oops")
  assert_eq(c_fail.filter_interruptors(), Err(c_fail))

  let c_int : @Concurrent.Cause[String] = @Concurrent.Cause::fail("oops").combine(
    @Concurrent.Cause::interrupt(UserRequested("stop")),
  )
  assert_eq(
    c_int.filter_interruptors(),
    Ok([@Concurrent.CancelReason::UserRequested("stop")]),
  )

  let c_done : @Concurrent.Cause[@Concurrent.Done[Int32]] = @Concurrent.Cause::done(
    99,
  )
  assert_true(c_done.is_done())
  assert_eq(c_done.first_failure(), Some({ value: 99, }))

  let c_empty : @Concurrent.Cause[@Concurrent.Done[Int32]] = @Concurrent.Cause::empty()
  assert_false(c_empty.is_done())

  let c_die : @Concurrent.Cause[@Concurrent.Done[Int32]] = @Concurrent.Cause::die_message(
    "bug",
  )
  assert_false(c_die.is_done())
}

///|
test "Wave4 Console: console_with, clear, and table" {
  let tc = @Concurrent.TestConsole::make()
  let con = tc.as_console()

  let res = con.console_with(c => {
    c.info("before clear")
    c.count(label="hits")
    123
  })
  assert_eq(res, 123)
  assert_eq(tc.len(), 2)

  // Effect TestConsole parity: Console::clear resets counters/timers without erasing captured lines
  con.clear()
  assert_eq(tc.len(), 2)
  tc.clear()
  assert_eq(tc.len(), 0)
  con.count(label="hits")
  assert_eq(tc.lines(), ["hits: 1"])

  tc.clear()
  con.table(
    [
      [("name", "alice"), ("role", "admin")],
      [("name", "bob"), ("role", "user")],
    ][:],
  )
  assert_eq(tc.lines(), ["name | role\nalice | admin\nbob | user"])

  tc.clear()
  con.table(
    [[("name", "alice"), ("role", "admin"), ("age", "30")]][:],
    columns=["name", "age"][:],
  )
  assert_eq(tc.lines(), ["name | age\nalice | 30"])

  tc.clear()
  con.table([][:])
  assert_eq(tc.lines(), ["(empty table)"])
}

///|
test "Wave4 ErrorReporter: ignore, severity, and attributes annotation keys" {
  assert_eq(@Concurrent.ErrorReporter::ignore(), "~effect/ErrorReporter/ignore")
  assert_eq(
    @Concurrent.ErrorReporter::severity(),
    "~effect/ErrorReporter/severity",
  )
  assert_eq(
    @Concurrent.ErrorReporter::attributes(),
    "~effect/ErrorReporter/attributes",
  )
}
