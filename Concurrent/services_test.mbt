///|
test "Duration from_nanos, parse, format, and round-trip" {
  assert_eq(
    @Concurrent.Duration::from_nanos(1234L),
    @Concurrent.Duration::nanos(1234L),
  )
  assert_eq(
    @Concurrent.Duration::from_nanos(-10L),
    @Concurrent.Duration::zero(),
  )

  // Valid parses across all supported units and whitespace
  assert_eq(
    @Concurrent.Duration::parse("0ns"),
    Some(@Concurrent.Duration::zero()),
  )
  assert_eq(
    @Concurrent.Duration::parse("  42ns\t"),
    Some(@Concurrent.Duration::nanos(42L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("150us"),
    Some(@Concurrent.Duration::micros(150L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("500ms"),
    Some(@Concurrent.Duration::millis(500L)),
  )
  assert_eq(
    @Concurrent.Duration::parse(" 2s "),
    Some(@Concurrent.Duration::seconds(2L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("5m"),
    Some(@Concurrent.Duration::minutes(5L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("3h"),
    Some(@Concurrent.Duration::hours(3L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("2d"),
    Some(@Concurrent.Duration::days(2L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("infinity"),
    Some(@Concurrent.Duration::infinity()),
  )
  assert_eq(
    @Concurrent.Duration::parse("  Infinity "),
    Some(@Concurrent.Duration::infinity()),
  )
  assert_eq(
    @Concurrent.Duration::parse("inf"),
    Some(@Concurrent.Duration::infinity()),
  )
  assert_eq(
    @Concurrent.Duration::parse("INF"),
    Some(@Concurrent.Duration::infinity()),
  )

  // Decimal inputs
  assert_eq(
    @Concurrent.Duration::parse("1.5s"),
    Some(@Concurrent.Duration::millis(1500L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("0.5ms"),
    Some(@Concurrent.Duration::micros(500L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("0.25us"),
    Some(@Concurrent.Duration::nanos(250L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("1.5m"),
    Some(@Concurrent.Duration::seconds(90L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("2.5h"),
    Some(@Concurrent.Duration::minutes(150L)),
  )
  assert_eq(
    @Concurrent.Duration::parse("0.5d"),
    Some(@Concurrent.Duration::hours(12L)),
  )

  // Overflow saturation
  assert_eq(
    @Concurrent.Duration::parse("99999999999999999999999d"),
    Some(@Concurrent.Duration::infinity()),
  )

  // Invalid / negative / empty / garbage inputs
  assert_eq(@Concurrent.Duration::parse(""), None)
  assert_eq(@Concurrent.Duration::parse("   "), None)
  assert_eq(@Concurrent.Duration::parse("-5ms"), None)
  assert_eq(@Concurrent.Duration::parse("-0s"), None)
  assert_eq(@Concurrent.Duration::parse("+5s"), None)
  assert_eq(@Concurrent.Duration::parse("10"), None)
  assert_eq(@Concurrent.Duration::parse("ms"), None)
  assert_eq(@Concurrent.Duration::parse("10foo"), None)
  assert_eq(@Concurrent.Duration::parse("1.s"), None)
  assert_eq(@Concurrent.Duration::parse(".5s"), None)
  assert_eq(@Concurrent.Duration::parse("1.2.3s"), None)
  assert_eq(@Concurrent.Duration::parse("infx"), None)
  assert_eq(@Concurrent.Duration::parse("abc"), None)

  // Format and lossless parse round-trip
  assert_eq(@Concurrent.Duration::zero().format(), "0ns")
  assert_eq(@Concurrent.Duration::nanos(42L).format(), "42ns")
  assert_eq(@Concurrent.Duration::micros(250L).format(), "250us")
  assert_eq(@Concurrent.Duration::millis(500L).format(), "500ms")
  assert_eq(@Concurrent.Duration::seconds(2L).format(), "2s")
  assert_eq(@Concurrent.Duration::minutes(5L).format(), "5m")
  assert_eq(@Concurrent.Duration::hours(3L).format(), "3h")
  assert_eq(@Concurrent.Duration::days(1L).format(), "1d")
  assert_eq(@Concurrent.Duration::infinity().format(), "infinity")

  let samples = [
    @Concurrent.Duration::zero(),
    @Concurrent.Duration::nanos(7L),
    @Concurrent.Duration::micros(13L),
    @Concurrent.Duration::millis(1500L),
    @Concurrent.Duration::seconds(45L),
    @Concurrent.Duration::minutes(12L),
    @Concurrent.Duration::hours(4L),
    @Concurrent.Duration::days(3L),
    @Concurrent.Duration::infinity(),
  ]
  for d in samples {
    assert_eq(@Concurrent.Duration::parse(d.format()), Some(d))
  }
}

///|
test "Structured error types support default/custom constructors, Eq, and Show" {
  let t1 = @Concurrent.TimeoutError::make(duration_ms=250L)
  let t2 = @Concurrent.TimeoutError::make(
    duration_ms=250L,
    message="rpc timed out",
  )
  assert_eq(t1.duration_ms, 250L)
  assert_true(t1.message.contains("250"))
  assert_eq(t2.message, "rpc timed out")
  assert_not_eq(t1, t2)
  assert_true("\{t2}".contains("rpc timed out"))

  let c1 = @Concurrent.ExceededCapacityError::make(capacity=16)
  let c2 = @Concurrent.ExceededCapacityError::make(
    capacity=16,
    message="queue full",
  )
  assert_eq(c1.capacity, 16)
  assert_true(c1.message.contains("16"))
  assert_eq(c2.message, "queue full")
  assert_true("\{c2}".contains("queue full"))

  let arg = @Concurrent.IllegalArgumentError::make("negative limit")
  assert_eq(arg.message, "negative limit")
  assert_true("\{arg}".contains("negative limit"))

  let n1 = @Concurrent.NoSuchElementError::make()
  let n2 = @Concurrent.NoSuchElementError::make(message="missing key")
  assert_eq(n1.message, "no such element")
  assert_eq(n2.message, "missing key")
  assert_not_eq(n1, n2)
  assert_true("\{n2}".contains("missing key"))
}

///|
test "Outcome and Exit parity combinators (recovery, tap, zip, match)" {
  let ok1 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::succeed(
    10,
  )
  let ok2 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::succeed(
    20,
  )
  let f1 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::fail(
    "err-1",
  )
  let f2 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::fail(
    "err-2",
  )
  let fc : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::fail_cause(
    @Concurrent.Cause::fail("from-cause"),
  )
  let d1 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::die({
    message: "bug",
    location: "test",
  })
  let i1 : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::interrupt(
    UserRequested("cancel"),
  )

  assert_eq(fc, @Concurrent.Outcome::Failure("from-cause"))
  assert_eq(ok1.value_option(), Some(10))
  assert_eq(f1.value_option(), None)
  assert_eq(ok1.zip(ok2), @Concurrent.Outcome::succeed((10, 20)))
  assert_eq(
    ok1.zip_with(ok2, (a, b) => a + b),
    @Concurrent.Outcome::succeed(30),
  )
  assert_eq(f1.zip(f2), @Concurrent.Outcome::fail("err-1"))
  assert_eq(ok1.zip(f2), @Concurrent.Outcome::fail("err-2"))

  assert_eq(
    ok1.flat_map(x => @Concurrent.Outcome::succeed(x * 2)),
    @Concurrent.Outcome::succeed(20),
  )
  assert_eq(
    f1.flat_map(x => @Concurrent.Outcome::succeed(x * 2)),
    @Concurrent.Outcome::fail("err-1"),
  )
  let nested : @Concurrent.Outcome[@Concurrent.Outcome[Int32, String], String] = @Concurrent.Outcome::succeed(
    ok2,
  )
  assert_eq(nested.flatten(), ok2)

  assert_eq(ok1.get_or_else(_ => 99), 10)
  assert_eq(f1.get_or_else(c => c.size() * 50), 50)
  assert_true(ok1.exists(x => x == 10))
  assert_false(f1.exists(_ => true))

  let visited : Array[Int32] = []
  ok1.for_each(x => visited.push(x))
  f1.for_each(x => visited.push(x))
  assert_eq(visited, [10])

  let matched = ok1.match_outcome(on_success=v => "ok:\{v}", on_failure=c => {
    "fail:\{c.size()}"
  })
  assert_eq(matched, "ok:10")
  let matched_f = f1.match_outcome(on_success=v => "ok:\{v}", on_failure=c => {
    "fail:\{c.size()}"
  })
  assert_eq(matched_f, "fail:1")

  // Recovery combinators recover typed failures without catching defects or interrupts
  let rec_or : @Concurrent.Outcome[Int32, String] = f1.or_else(() => {
    @Concurrent.Outcome::succeed(77)
  })
  assert_eq(rec_or, @Concurrent.Outcome::succeed(77))
  assert_eq(d1.or_else(() => @Concurrent.Outcome::succeed(77)), d1)
  assert_eq(i1.or_else(() => @Concurrent.Outcome::succeed(77)), i1)

  let rec_catch : @Concurrent.Outcome[Int32, Int32] = f1.catch_all(e => {
    @Concurrent.Outcome::succeed(e.length())
  })
  assert_eq(rec_catch, @Concurrent.Outcome::succeed(5))
  assert_eq(d1.catch_all(_ => @Concurrent.Outcome::succeed(0)), d1)

  assert_eq(
    f1.catch_some(e => {
      if e == "err-1" {
        Some(@Concurrent.Outcome::succeed(123))
      } else {
        None
      }
    }),
    @Concurrent.Outcome::succeed(123),
  )
  assert_eq(f2.catch_some(_ => None), f2)
  assert_eq(d1.catch_some(_ => Some(@Concurrent.Outcome::succeed(1))), d1)

  let tapped_ok : Array[Int32] = []
  let tapped_err : Array[String] = []
  assert_eq(
    ok1.tap(x => tapped_ok.push(x)).tap_error(e => tapped_err.push(e)),
    ok1,
  )
  assert_eq(
    f1.tap(x => tapped_ok.push(x)).tap_error(e => tapped_err.push(e)),
    f1,
  )
  assert_eq(d1.tap_error(e => tapped_err.push(e)), d1)
  assert_eq(tapped_ok, [10])
  assert_eq(tapped_err, ["err-1"])

  // Exit recovery & tap combinators
  let ex_ok : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(42)
  let ex_fail : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail("boom")
  let ex_die : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::die({
    message: "panic",
    location: "exit",
  })
  let ex_int : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::interrupt(
    TimedOut(10L),
  )

  let ex_or : @Concurrent.Exit[Int32, String] = ex_fail.or_else(() => {
    @Concurrent.Exit::succeed(99)
  })
  assert_eq(ex_or, @Concurrent.Exit::succeed(99))
  assert_eq(ex_die.or_else(() => @Concurrent.Exit::succeed(99)), ex_die)
  assert_eq(ex_int.or_else(() => @Concurrent.Exit::succeed(99)), ex_int)
  let ex_catch : @Concurrent.Exit[Int32, Int32] = ex_fail.catch_all(e => {
    @Concurrent.Exit::succeed(e.length())
  })
  assert_eq(ex_catch, @Concurrent.Exit::succeed(4))
  assert_eq(
    ex_fail.catch_some(e => {
      if e == "boom" {
        Some(@Concurrent.Exit::succeed(7))
      } else {
        None
      }
    }),
    @Concurrent.Exit::succeed(7),
  )
  assert_eq(ex_fail.catch_some(_ => None), ex_fail)
  assert_eq(ex_die.catch_some(_ => Some(@Concurrent.Exit::succeed(7))), ex_die)

  let ex_seen_ok : Array[Int32] = []
  let ex_seen_err : Array[String] = []
  assert_eq(
    ex_ok.tap(x => ex_seen_ok.push(x)).tap_error(e => ex_seen_err.push(e)),
    ex_ok,
  )
  assert_eq(
    ex_fail.tap(x => ex_seen_ok.push(x)).tap_error(e => ex_seen_err.push(e)),
    ex_fail,
  )
  assert_eq(ex_die.tap_error(e => ex_seen_err.push(e)), ex_die)
  assert_eq(ex_seen_ok, [42])
  assert_eq(ex_seen_err, ["boom"])
}

///|
test "Effect-style ::make aliases work across core types" {
  let tok = @Concurrent.CancelToken::make()
  assert_false(tok.is_cancelled())

  let scope = @Concurrent.Scope::make()
  assert_false(scope.is_closed())

  let tc = @Concurrent.TestClock::make(start_ms=50L)
  assert_eq(tc.now_ms(), 50L)

  let rng = @Concurrent.SimRng::make(12345UL)
  assert_eq(rng.next_u64(), @Concurrent.SimRng::new(12345UL).next_u64())

  let pool : @Concurrent.Pool[Int32] = @Concurrent.Pool::make(2, () => Ok(1), _ => {
    ()
  })
  assert_eq(pool.try_acquire(), Some(1))

  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let rc : @Concurrent.RcMap[String, Int32] = @Concurrent.RcMap::make(
    clock,
    10L,
    k => Ok(k.length()),
    (_, _) => (),
  )
  assert_eq(rc.acquire("abc"), Ok(3))
}

///|
test "Random service determinism, ranges, shuffle, choice, and RFC 4122 uuid_v4" {
  let r1 = @Concurrent.Random::seeded(999UL)
  let r2 = @Concurrent.Random::from_sim_rng(@Concurrent.SimRng::make(999UL))
  assert_eq(r1.next_u64(), r2.next_u64())
  assert_eq(r1.next_int(100), r2.next_int(100))

  let m1 = @Concurrent.Random::make()
  let m2 = @Concurrent.Random::make()
  assert_not_eq(m1.next_u64(), m2.next_u64())

  let r = @Concurrent.Random::seeded(42UL)
  assert_eq(r.int_between(10, 10), 10)
  assert_eq(r.int_between(10, 5), 10)
  for _ in 0..<50 {
    let v = r.int_between(-5, 5)
    assert_true(v >= -5 && v < 5)
    let d = r.next_double()
    assert_true(d >= 0.0 && d < 1.0)
  }
  assert_false(r.chance(0.0))
  assert_false(r.chance(-0.5))
  assert_false(r.chance(0.0 / 0.0))
  assert_true(r.chance(1.0))
  assert_true(r.chance(2.0))

  // next_bool produces both true and false over a run
  let mut saw_true = false
  let mut saw_false = false
  for _ in 0..<40 {
    if r.next_bool() {
      saw_true = true
    } else {
      saw_false = true
    }
  }
  assert_true(saw_true && saw_false)

  // shuffle preserves exact multiset and does not mutate source
  let src = [1, 2, 3, 4, 5, 6]
  let shuffled = r.shuffle(src[:])
  assert_eq(src, [1, 2, 3, 4, 5, 6])
  assert_eq(shuffled.length(), src.length())
  let sorted = shuffled.copy()
  sorted.sort()
  assert_eq(sorted, src)

  // choice
  let empty : Array[Int32] = []
  assert_eq(r.choice(empty[:]), None)
  match r.choice(src[:]) {
    Some(v) => assert_true(v >= 1 && v <= 6)
    None => fail("expected Some")
  }

  // RFC 4122 UUID v4 format: xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx
  let u1 = r.uuid_v4()
  let u2 = r.uuid_v4()
  assert_not_eq(u1, u2)
  let chars : Array[Char] = []
  for ch in u1 {
    chars.push(ch)
  }
  assert_eq(chars.length(), 36)
  assert_eq(chars[8], '-')
  assert_eq(chars[13], '-')
  assert_eq(chars[18], '-')
  assert_eq(chars[23], '-')
  assert_eq(chars[14], '4')
  let variant = chars[19]
  assert_true(
    variant == '8' || variant == '9' || variant == 'a' || variant == 'b',
  )
}

///|
test "Console and TestConsole capture, level filtering, and bounded max_lines" {
  let tc = @Concurrent.TestConsole::make()
  let c = tc.as_console()
  c.trace("t")
  c.debug("d")
  c.info("i")
  c.warn("w")
  c.error("e1")
  c.log(Error, "e2")

  assert_eq(tc.len(), 6)
  assert_eq(tc.lines(), ["t", "d", "i", "w", "e1", "e2"])
  assert_eq(tc.error_lines(), ["e1", "e2"])
  assert_eq(tc.entries().length(), 6)
  assert_eq(tc.entries()[0], (@Concurrent.ConsoleLevel::Trace, "t"))
  assert_true("\{@Concurrent.ConsoleLevel::Warn}".contains("Warn"))

  tc.clear()
  assert_eq(tc.len(), 0)
  assert_eq(tc.lines(), [])

  // Bounded TestConsole retains most recent max_lines entries
  let bounded = @Concurrent.TestConsole::make(max_lines=2)
  let bc = @Concurrent.Console::from_test(bounded)
  bc.info("one")
  bc.warn("two")
  bc.error("three")
  assert_eq(bounded.len(), 2)
  assert_eq(bounded.lines(), ["two", "three"])
  assert_eq(bounded.error_lines(), ["three"])

  // Custom & silent consoles
  let custom_seen : Array[String] = []
  let custom = @Concurrent.Console::make((lvl, msg) => {
    custom_seen.push("\{lvl}:\{msg}")
  })
  custom.info("hello")
  assert_eq(custom_seen, ["Info:hello"])

  let silent = @Concurrent.Console::silent()
  silent.error("ignored")
  let _live = @Concurrent.Console::live()
}

///|
test "ErrorReporter in_memory, combine, defects, causes, and counts" {
  let (rep1, get1) = @Concurrent.ErrorReporter::in_memory()
  let (rep2, get2) = @Concurrent.ErrorReporter::in_memory(max_entries=2)
  let combined = rep1.combine(rep2)

  combined.report_message("io", "socket closed")
  combined.report_defect({ message: "nil deref", location: "worker.mbt:10", })
  combined.report_cause(@Concurrent.Cause::fail("bad request"))
  combined.report_cause_with(@Concurrent.Cause::fail(404), code => {
    "http-\{code}"
  })
  // Empty cause should be ignored
  let empty_cause : @Concurrent.Cause[String] = @Concurrent.Cause::empty()
  combined.report_cause(empty_cause)

  assert_eq(combined.count(), 4L)
  assert_eq(rep1.count(), 4L)
  assert_eq(rep2.count(), 4L)

  let entries1 = get1()
  assert_eq(entries1.length(), 4)
  assert_eq(entries1[0], ("io", "socket closed"))
  assert_eq(entries1[1], ("defect", "worker.mbt:10: nil deref"))
  assert_eq(entries1[2].0, "cause")
  assert_true(entries1[2].1.contains("bad request"))
  assert_eq(entries1[3].0, "cause")
  assert_true(entries1[3].1.contains("http-404"))

  // Bounded reporter keeps only the 2 most recent entries while tracking full count
  let entries2 = get2()
  assert_eq(entries2.length(), 2)
  assert_true(entries2[0].1.contains("bad request"))
  assert_true(entries2[1].1.contains("http-404"))

  let noop = @Concurrent.ErrorReporter::noop()
  noop.report_message("noop", "discarded")
  assert_eq(noop.count(), 1L)
}
