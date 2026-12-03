///|
test "Duration: weeks, unit conversions, is_positive and Effect-style aliases" {
  let week = @Concurrent.Duration::weeks(1L)
  assert_eq(week, @Concurrent.Duration::days(7L))
  assert_eq(@Concurrent.Duration::weeks(-3L), @Concurrent.Duration::days(-21L))
  assert_eq(week.to_weeks(), 1.0)
  assert_eq(week.to_days(), 7.0)
  assert_eq(@Concurrent.Duration::minutes(90L).to_hours(), 1.5)
  assert_eq(@Concurrent.Duration::seconds(90L).to_minutes(), 1.5)
  assert_eq(@Concurrent.Duration::millis(1500L).to_seconds(), 1.5)
  assert_true(@Concurrent.Duration::infinity().to_weeks() > 1.0e300)
  assert_true(week.is_positive())
  assert_true(@Concurrent.Duration::infinity().is_positive())
  assert_false(@Concurrent.Duration::zero().is_positive())
  assert_eq(
    @Concurrent.Duration::seconds(3L).sum(@Concurrent.Duration::seconds(2L)),
    @Concurrent.Duration::seconds(5L),
  )
  assert_eq(
    @Concurrent.Duration::seconds(3L).subtract(
      @Concurrent.Duration::seconds(5L),
    ),
    @Concurrent.Duration::seconds(2L).negate(),
  )
  assert_eq(
    @Concurrent.Duration::seconds(10L).divide(2.0),
    Some(@Concurrent.Duration::seconds(5L)),
  )
  assert_eq(@Concurrent.Duration::seconds(10L).divide(0.0), None)
  assert_eq(
    @Concurrent.Duration::millis(2500L).to_hr_time(),
    Some((2L, 500_000_000L)),
  )
}

///|
test "Duration::divide_unsafe follows the fallback rules" {
  let ten = @Concurrent.Duration::seconds(10L)
  assert_eq(ten.divide_unsafe(2.0), @Concurrent.Duration::seconds(5L))
  assert_eq(ten.divide_unsafe(0.0), @Concurrent.Duration::infinity())
  assert_eq(
    @Concurrent.Duration::zero().divide_unsafe(0.0),
    @Concurrent.Duration::zero(),
  )
  assert_eq(
    @Concurrent.Duration::infinity().divide_unsafe(0.0),
    @Concurrent.Duration::zero(),
  )
  assert_eq(ten.divide_unsafe(-1.0), ten.negate())
  assert_eq(ten.divide_unsafe(0.0 / 0.0), @Concurrent.Duration::zero())
  assert_eq(ten.divide_unsafe(1.0 / 0.0), @Concurrent.Duration::zero())
  assert_eq(
    @Concurrent.Duration::infinity().divide_unsafe(3.0),
    @Concurrent.Duration::infinity(),
  )
}

///|
test "Duration::parts decomposes and returns None for Infinity" {
  let d = @Concurrent.Duration::from_parts(
    days=2L,
    hours=3L,
    minutes=4L,
    seconds=5L,
    millis=6L,
    micros=7L,
    nanos=8L,
  )
  assert_eq(
    d.parts(),
    Some({
      days: 2L,
      hours: 3L,
      minutes: 4L,
      seconds: 5L,
      millis: 6L,
      nanos: 7_008L,
    }),
  )
  assert_eq(
    @Concurrent.Duration::zero().parts(),
    Some({
      days: 0L,
      hours: 0L,
      minutes: 0L,
      seconds: 0L,
      millis: 0L,
      nanos: 0L,
    }),
  )
  assert_eq(@Concurrent.Duration::infinity().parts(), None)
}

///|
test "Duration::format_iso / from_iso round-trip and reject malformed input" {
  let d = @Concurrent.Duration::from_parts(
    days=1L,
    hours=2L,
    minutes=3L,
    seconds=4L,
    millis=500L,
  )
  assert_eq(d.format_iso(), Some("P1DT2H3M4.5S"))
  assert_eq(@Concurrent.Duration::from_iso("P1DT2H3M4.5S"), Some(d))
  assert_eq(@Concurrent.Duration::zero().format_iso(), Some("PT0S"))
  assert_eq(@Concurrent.Duration::infinity().format_iso(), None)
  assert_eq(
    @Concurrent.Duration::nanos(1L).format_iso(),
    Some("PT0.000000001S"),
  )
  assert_eq(@Concurrent.Duration::days(3L).format_iso(), Some("P3D"))
  assert_eq(@Concurrent.Duration::minutes(61L).format_iso(), Some("PT1H1M"))
  assert_eq(
    @Concurrent.Duration::from_iso("P2W"),
    Some(@Concurrent.Duration::weeks(2L)),
  )
  assert_eq(
    @Concurrent.Duration::from_iso("+PT1,5H"),
    Some(@Concurrent.Duration::minutes(90L)),
  )
  assert_eq(
    @Concurrent.Duration::from_iso("PT0.25M"),
    Some(@Concurrent.Duration::seconds(15L)),
  )
  assert_eq(
    @Concurrent.Duration::from_iso("-PT0S"),
    Some(@Concurrent.Duration::zero()),
  )
  // a leading sign negates the duration (Effect fromIso parity)
  assert_eq(
    @Concurrent.Duration::from_iso("-PT1S"),
    Some(@Concurrent.Duration::seconds(1L).negate()),
  )
  assert_eq(@Concurrent.Duration::from_iso("P1.5D"), None)
  for
    bad in [
      "", "P", "PT", "1D", "P1H", "PT1D", "PT1.5H30M", "PT1M1H", "P1DT", "PT1.S",
      "PT1.0000000001S", "P1Y", "PT1S ",
    ] {
    assert_eq(@Concurrent.Duration::from_iso(bad), None)
  }
}

///|
test "Duration::parse accepts Effect unit words and from_input alias" {
  assert_eq(
    @Concurrent.Duration::parse("10 seconds"),
    Some(@Concurrent.Duration::seconds(10L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("1 second"),
    Some(@Concurrent.Duration::seconds(1L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("1.5 minutes"),
    Some(@Concurrent.Duration::seconds(90L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("3 millis"),
    Some(@Concurrent.Duration::millis(3L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("2 micros"),
    Some(@Concurrent.Duration::micros(2L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("7 nanos"),
    Some(@Concurrent.Duration::nanos(7L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("2 weeks"),
    Some(@Concurrent.Duration::weeks(2L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("1 hour"),
    Some(@Concurrent.Duration::hours(1L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("2 days"),
    Some(@Concurrent.Duration::days(2L)),
  )
  assert_eq(
    @Concurrent.Duration::from_input("Infinity"),
    Some(@Concurrent.Duration::infinity()),
  )
  assert_eq(@Concurrent.Duration::from_input("10 parsecs"), None)
  assert_eq(@Concurrent.Duration::from_input("10 "), None)
  assert_eq(
    @Concurrent.Duration::from_input("-1 second"),
    Some(@Concurrent.Duration::seconds(1L).negate()),
  )
  assert_eq(@Concurrent.Duration::parse("-1 second"), None)
  assert_eq(@Concurrent.Duration::from_input("--1 second"), None)
  assert_eq(@Concurrent.Duration::from_input("- 1 second"), None)
  assert_eq(
    @Concurrent.Duration::from_input("1.5 nanos"),
    Some(@Concurrent.Duration::nanos(2L)),
  )
}

///|
test "Cause: from_reasons, has_*, find_error/find_defect, squash, pretty_errors" {
  let defect : @Concurrent.Defect = { message: "boom", location: "here", }
  let cause : @Concurrent.Cause[String] = @Concurrent.Cause::from_reasons([
    Interrupt(UserRequested("stop")),
    Die(defect),
    Fail("bad"),
  ])
  assert_eq(cause.size(), 3)
  assert_true(cause.has_fails())
  assert_true(cause.has_dies())
  assert_true(cause.has_interrupts())
  assert_false(cause.has_interrupts_only())
  assert_eq(cause.find_error_option(), Some("bad"))
  let found : Result[String, @Concurrent.Cause[Int32]] = cause.find_error()
  assert_eq(found, Ok("bad"))
  assert_eq(cause.find_defect(), Ok(defect))
  assert_eq(cause.squash(), "bad")
  // Effect format: interrupts are left out when something else failed
  assert_eq(cause.pretty_errors(), ["Error: boom", "Error: bad"])
  assert_eq(cause.pretty(), "Error: boom\n    at here\nError: bad")

  let only_interrupt : @Concurrent.Cause[String] = @Concurrent.Cause::interrupt(
    Shutdown("bye"),
  )
  assert_false(only_interrupt.has_fails())
  assert_false(only_interrupt.has_dies())
  assert_true(only_interrupt.has_interrupts_only())
  let not_found : Result[String, @Concurrent.Cause[Int32]] = only_interrupt.find_error()
  assert_eq(not_found, Err(@Concurrent.Cause::interrupt(Shutdown("bye"))))
  assert_eq(only_interrupt.find_defect(), Err(only_interrupt))
  let empty : @Concurrent.Cause[String] = @Concurrent.Cause::empty()
  assert_eq(empty.pretty_errors(), [])
  assert_eq(empty.squash(), "Empty cause")
  assert_false(empty.has_interrupts_only())
  assert_eq(
    @Concurrent.UnknownError::make().message,
    "An unknown error occurred",
  )
  assert_eq(
    @Concurrent.UnknownError::make(message="x").to_string().contains("x"),
    true,
  )
}

///|
test "Exit: has_*, find_*, map_both, as_void, as_void_all, get_success/get_cause" {
  let ok : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(1)
  let failed : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail("e")
  let died : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::die({
    message: "d",
    location: "l",
  })
  let interrupted : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::interrupt(
    UserRequested("u"),
  )
  assert_false(ok.has_fails() || ok.has_dies() || ok.has_interrupts())
  assert_true(failed.has_fails())
  assert_false(failed.has_dies())
  assert_true(died.has_dies())
  assert_true(interrupted.has_interrupts())
  assert_eq(ok.get_success(), Some(1))
  assert_eq(failed.get_success(), None)
  assert_eq(failed.get_cause(), Some(@Concurrent.Cause::fail("e")))
  assert_eq(ok.get_cause(), None)
  assert_eq(failed.find_error_option(), Some("e"))
  assert_eq(ok.find_error_option(), None)
  assert_eq(died.find_error_option(), None)
  let e1 : Result[String, @Concurrent.Exit[Int32, Unit]] = failed.find_error()
  assert_eq(e1, Ok("e"))
  let e2 : Result[String, @Concurrent.Exit[Int32, Unit]] = ok.find_error()
  assert_eq(e2, Err(@Concurrent.Exit::succeed(1)))
  let e3 : Result[String, @Concurrent.Exit[Int32, Unit]] = interrupted.find_error()
  assert_eq(e3, Err(@Concurrent.Exit::interrupt(UserRequested("u"))))
  assert_eq(died.find_defect(), Ok({ message: "d", location: "l", }))
  assert_eq(failed.find_defect(), Err(failed))
  assert_eq(ok.find_defect(), Err(ok))
  let mapped : @Concurrent.Exit[String, Int32] = ok.map_both(
    on_failure=e => e.length(),
    on_success=a => "v\{a}",
  )
  assert_eq(mapped, @Concurrent.Exit::succeed("v1"))
  let mapped_err : @Concurrent.Exit[String, Int32] = failed.map_both(
    on_failure=e => e.length(),
    on_success=a => "v\{a}",
  )
  assert_eq(mapped_err, @Concurrent.Exit::fail(1))
  let mapped_die : @Concurrent.Exit[String, Int32] = died.map_both(
    on_failure=e => e.length(),
    on_success=a => "v\{a}",
  )
  assert_true(mapped_die.has_dies())
  assert_eq(ok.as_void(), @Concurrent.Exit::succeed(()))
  assert_eq(failed.as_void(), @Concurrent.Exit::fail("e"))
  assert_eq(
    @Concurrent.Exit::as_void_all([ok, ok]),
    @Concurrent.Exit::succeed(()),
  )
  let none : Array[@Concurrent.Exit[Int32, String]] = []
  assert_eq(@Concurrent.Exit::as_void_all(none), @Concurrent.Exit::succeed(()))
  let combined = @Concurrent.Exit::as_void_all([ok, failed, interrupted])
  assert_eq(
    combined,
    @Concurrent.Exit::fail_cause(
      @Concurrent.Cause::from_reasons([Fail("e"), Interrupt(UserRequested("u"))]),
    ),
  )
}

///|
test "Random: next/next_boolean aliases, next_between and next_int_between bounds" {
  let a = @Concurrent.Random::seeded(42UL)
  let b = @Concurrent.Random::seeded(42UL)
  assert_eq(a.next(), b.next_double())
  assert_eq(a.next_boolean(), b.next_bool())
  let mut saw_min = false
  let mut saw_max = false
  for _ in 0..<500 {
    let x = a.next_between(2.0, 3.0)
    assert_true(x >= 2.0 && x < 3.0)
    let i = a.next_int_between(-1, 1)
    assert_true(i >= -1 && i <= 1)
    saw_min = saw_min || i == -1
    saw_max = saw_max || i == 1
    let h = a.next_int_between(5, 7, half_open=true)
    assert_true(h >= 5 && h < 7)
  }
  assert_true(saw_min && saw_max)
  assert_eq(a.next_between(4.0, 4.0), 4.0)
  assert_eq(a.next_between(4.0, 1.0), 4.0)
  assert_eq(a.next_int_between(9, 9), 9)
  assert_eq(a.next_int_between(9, 9, half_open=true), 9)
  assert_eq(a.next_int_between(9, 3), 9)
  let wide = a.next_int_between(-2147483648, 2147483647)
  assert_true(wide >= -2147483648)
}

///|
test "Console: assert_, count/count_reset, dir, groups and timers" {
  let tc = @Concurrent.TestConsole::make()
  let console = tc.as_console()
  console.assert_(true, "fine")
  console.assert_(false, "x > 0")
  assert_eq(tc.error_lines(), ["Assertion failed: x > 0"])
  console.count()
  console.count()
  console.count(label="req")
  console.count_reset()
  console.count()
  assert_eq(tc.info_lines(), [
    "default: 1", "default: 2", "req: 1", "default: 1",
  ])
  tc.clear()
  console.dir(Some(3))
  assert_eq(tc.info_lines(), ["Some(3)"])
  tc.clear()
  console.group(label="outer")
  console.warn("a")
  let r = console.with_group(
    () => {
      console.debug("b")
      7
    },
    label="inner",
  )
  assert_eq(r, 7)
  console.trace("c")
  console.group_end()
  console.group_end() // unbalanced end is a no-op
  console.info("d")
  assert_eq(tc.log_lines(), ["outer", "  a", "  inner", "    b", "  c", "d"])
  assert_eq(tc.warn_lines(), ["  a"])
  assert_eq(tc.debug_lines(), ["    b"])
  assert_eq(tc.trace_lines(), ["  c"])
  tc.clear()
  // the group is closed even when the body raises
  let raised = try {
    console.with_group(() => raise Failure("nope"))
    false
  } catch {
    _ => true
  }
  assert_true(raised)
  console.info("after")
  assert_eq(tc.lines(), ["after"])
  tc.clear()
  let clock = @Concurrent.TestClock::new()
  console.time(clock.as_clock(), label="job")
  ignore(clock.adjust(25L))
  console.time_log(clock.as_clock(), label="job")
  ignore(clock.adjust(5L))
  console.time_end(clock.as_clock(), label="job")
  console.time_log(clock.as_clock(), label="job")
  let out = console.with_time(clock.as_clock(), () => {
    ignore(clock.adjust(40L))
    "done"
  })
  assert_eq(out, "done")
  assert_eq(tc.info_lines(), ["job: 25ms", "job: 30ms", "default: 40ms"])
  assert_eq(tc.warn_lines(), ["Timer 'job' does not exist"])
}

///|
priv struct QuietError(String)

///|
impl Show for QuietError with fn output(self, logger) {
  logger.write_string(self.0)
}

///|
impl @Concurrent.Reportable for QuietError with fn is_ignored(self) {
  self.0 == "ignored"
}

///|
impl @Concurrent.Reportable for QuietError with fn get_severity(self) {
  if self.0 == "fatal" {
    Error
  } else {
    Warn
  }
}

///|
impl @Concurrent.Reportable for QuietError with fn get_attributes(self) {
  if self.0 == "fatal" {
    { "code": "E1" }
  } else {
    {}
  }
}

///|
priv struct PlainError(Int32)

///|
impl Show for PlainError with fn output(self, logger) {
  logger.write_string("plain \{self.0}")
}

///|
impl @Concurrent.Reportable for PlainError

///|
test "ErrorReporter::report_reportable honours ignore, severity and attributes" {
  let (reporter, snapshot) = @Concurrent.ErrorReporter::in_memory()
  let cause : @Concurrent.Cause[QuietError] = @Concurrent.Cause::from_reasons([
    Fail(QuietError("ignored")),
    Fail(QuietError("fatal")),
    Interrupt(UserRequested("x")),
    Fail(QuietError("minor")),
    Die({ message: "bug", location: "loc", }),
  ])
  reporter.report_reportable(cause)
  assert_eq(snapshot(), [
    ("ERROR", "Error: fatal {code=E1}"),
    ("WARN", "Error: minor"),
    ("ERROR", "Error: bug"),
  ])
  assert_eq(reporter.count(), 3L)
  // defaults: not ignored, Info severity, no attributes
  let (plain, plain_snapshot) = @Concurrent.ErrorReporter::in_memory()
  plain.report_reportable(@Concurrent.Cause::fail(PlainError(4)))
  assert_eq(plain_snapshot(), [("INFO", "Error: plain 4")])
  // `report` is the Effect name of `report_cause`
  plain.report(@Concurrent.Cause::fail(PlainError(5)))
  assert_eq(plain_snapshot()[1], ("cause", "Error: plain 5"))
}

///|
test "Clock nanos, Scope aliases and RcMap has/get_option/keys/touch" {
  let tc = @Concurrent.TestClock::new(start_ms=5L)
  let clock = tc.as_clock()
  assert_eq(clock.current_time_millis(), 5L)
  assert_eq(clock.current_time_nanos(), 5_000_000L)
  assert_eq(clock.monotonic_time_nanos(), 5_000_000L)
  let scope = @Concurrent.Scope::new()
  let seen : Array[String] = []
  scope.add_finalizer_exit("r", status => {
    seen.push(status.to_string())
    Ok(())
  })
  let failures = scope.close(
    Succeeded,
    @Concurrent.CancelToken::new(),
    clock,
    100L,
  )
  assert_eq(failures.length(), 0)
  assert_eq(seen, ["Succeeded"])
  assert_true(scope.is_closed())

  let created : Array[String] = []
  let destroyed : Array[String] = []
  let map : @Concurrent.RcMap[String, Int32] = @Concurrent.RcMap::new(
    clock,
    10L,
    k => {
      created.push(k)
      Ok(k.length())
    },
    (k, _) => destroyed.push(k),
  )
  assert_false(map.has("ab"))
  assert_eq(map.get_option("ab"), None)
  assert_eq(created, [])
  assert_eq(map.get("ab"), Ok(2))
  assert_true(map.has("ab"))
  assert_eq(map.get_option("ab"), Some(2))
  assert_eq(map.ref_count("ab"), 2)
  assert_eq(map.keys(), ["ab"])
  map.release("ab")
  map.release("ab")
  // idle: touch postpones TTL eviction
  ignore(tc.adjust(8L))
  map.touch("ab")
  ignore(tc.adjust(8L))
  assert_eq(map.evict_expired(), 0)
  assert_true(map.has("ab"))
  ignore(tc.adjust(2L))
  assert_eq(map.evict_expired(), 1)
  assert_eq(destroyed, ["ab"])
  assert_eq(map.get_option("ab"), None)
  assert_eq(map.keys(), [])
}
