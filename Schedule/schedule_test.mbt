///|
priv suberror BoomError {
  BoomError(String)
}

///|
fn utc_ms(
  year : Int32,
  month : Int32,
  day : Int32,
  hour : Int32,
  minute : Int32,
  second : Int32,
) -> Int64 {
  let y = if month <= 2 { year - 1 } else { year }
  let era = if y >= 0 { y / 400 } else { (y - 399) / 400 }
  let yoe = y - era * 400
  let doy = (153 * (if month > 2 { month - 3 } else { month + 9 }) + 2) / 5 +
    day -
    1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  let days = era.to_int64() * 146097L + doe.to_int64() - 719468L
  (days * 86400L + (hour * 3600 + minute * 60 + second).to_int64()) * 1000L
}

///|
test "core constructors: forever, once, stop, succeed, recurs, spaced, count, elapsed, passthrough" {
  // forever & count
  let d_forever = @Schedule.StepSchedule::forever().to_driver()
  assert_eq(d_forever.step(0L, ()), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(d_forever.step(10L, ()), @Schedule.StepDecision::Continue(1, 0L))
  assert_eq(d_forever.step(20L, ()), @Schedule.StepDecision::Continue(2, 0L))

  let d_count = @Schedule.StepSchedule::count().to_driver()
  assert_eq(d_count.step(0L, "a"), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(d_count.step(0L, "b"), @Schedule.StepDecision::Continue(1, 0L))

  // once
  let d_once = @Schedule.StepSchedule::once().to_driver()
  assert_eq(d_once.step(0L, ()), @Schedule.StepDecision::Continue((), 0L))
  assert_eq(d_once.step(1L, ()), @Schedule.StepDecision::Done(()))

  // stop
  let d_stop = @Schedule.StepSchedule::stop().to_driver()
  let dec_stop = d_stop.step(0L, ())
  assert_eq(dec_stop, @Schedule.StepDecision::Done(()))
  assert_true(dec_stop.is_done())
  assert_false(dec_stop.is_continue())
  assert_eq(dec_stop.delay_ms(), None)
  assert_eq(dec_stop.value(), ())

  // succeed
  let d_succ = @Schedule.StepSchedule::succeed("ok").to_driver()
  let dec_succ = d_succ.step(0L, 1)
  assert_eq(dec_succ, @Schedule.StepDecision::Continue("ok", 0L))
  assert_true(dec_succ.is_continue())
  assert_eq(dec_succ.delay_ms(), Some(0L))
  assert_eq(dec_succ.value(), "ok")

  // recurs (0, negative, positive)
  assert_eq(
    @Schedule.StepSchedule::recurs(0).to_driver().step(0L, ()),
    @Schedule.StepDecision::Done(0),
  )
  assert_eq(
    @Schedule.StepSchedule::recurs(-5).to_driver().step(0L, ()),
    @Schedule.StepDecision::Done(0),
  )
  let d_rec = @Schedule.StepSchedule::recurs(2).to_driver()
  assert_eq(d_rec.step(0L, ()), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(d_rec.step(0L, ()), @Schedule.StepDecision::Continue(1, 0L))
  assert_eq(d_rec.step(0L, ()), @Schedule.StepDecision::Done(2))

  // spaced (including negative clamping)
  let d_spaced = @Schedule.StepSchedule::spaced(250L).to_driver()
  assert_eq(d_spaced.step(0L, ()), @Schedule.StepDecision::Continue(0, 250L))
  assert_eq(d_spaced.step(300L, ()), @Schedule.StepDecision::Continue(1, 250L))
  assert_eq(
    @Schedule.StepSchedule::spaced(-10L).to_driver().step(0L, ()),
    @Schedule.StepDecision::Continue(0, 0L),
  )

  // elapsed
  let d_elapsed = @Schedule.StepSchedule::elapsed().to_driver()
  assert_eq(d_elapsed.step(1000L, ()), @Schedule.StepDecision::Continue(0L, 0L))
  assert_eq(
    d_elapsed.step(1250L, ()),
    @Schedule.StepDecision::Continue(250L, 0L),
  )
  assert_eq(
    d_elapsed.step(1900L, ()),
    @Schedule.StepDecision::Continue(900L, 0L),
  )

  // passthrough & passthrough_of
  let d_pass = @Schedule.StepSchedule::passthrough().to_driver()
  assert_eq(
    d_pass.step(0L, "hello"),
    @Schedule.StepDecision::Continue("hello", 0L),
  )
  let d_pass_of = @Schedule.StepSchedule::spaced(50L)
    .both(@Schedule.StepSchedule::recurs(1))
    .passthrough_of()
    .to_driver()
  assert_eq(
    d_pass_of.step(0L, "first"),
    @Schedule.StepDecision::Continue("first", 50L),
  )
  assert_eq(
    d_pass_of.step(50L, "second"),
    @Schedule.StepDecision::Done("second"),
  )
}

///|
test "fixed cadence compensates action runtime and handles overrun; windowed aligns to boundaries" {
  // fixed(100ms):
  // t=0 -> delay 100 (target 100)
  // action starts at 100, takes 30ms -> step at t=130 -> delay 70 (target 200)
  // action starts at 200, takes 150ms -> step at t=350 (> 200 + 100) -> overrun -> delay 0 (immediate)
  // action starts at 350, takes 10ms -> step at t=360 -> aligns to 400 -> delay 40
  let d_fixed = @Schedule.StepSchedule::fixed(100L).to_driver()
  assert_eq(d_fixed.step(0L, ()), @Schedule.StepDecision::Continue(0, 100L))
  assert_eq(d_fixed.step(130L, ()), @Schedule.StepDecision::Continue(1, 70L))
  assert_eq(d_fixed.step(350L, ()), @Schedule.StepDecision::Continue(2, 0L))
  assert_eq(d_fixed.step(360L, ()), @Schedule.StepDecision::Continue(3, 40L))
  assert_eq(d_fixed.step(400L, ()), @Schedule.StepDecision::Continue(4, 100L))

  // fixed(0) always returns 0ms delay
  assert_eq(
    @Schedule.StepSchedule::fixed(0L).to_driver().step(500L, ()),
    @Schedule.StepDecision::Continue(0, 0L),
  )

  // windowed(100ms): always waits to next window boundary from start_ms
  let d_win = @Schedule.StepSchedule::windowed(100L).to_driver()
  assert_eq(d_win.step(1000L, ()), @Schedule.StepDecision::Continue(0, 100L))
  assert_eq(d_win.step(1130L, ()), @Schedule.StepDecision::Continue(1, 70L))
  assert_eq(d_win.step(1350L, ()), @Schedule.StepDecision::Continue(2, 50L))
  assert_eq(d_win.step(1400L, ()), @Schedule.StepDecision::Continue(3, 100L))
}

///|
test "backoff schedules: exponential, fibonacci, linear, from_delays, and delays_preview" {
  let inputs : Array[Unit] = [(), (), (), (), (), ()]

  // exponential default factor=2.0 with cap
  let exp_sched : @Schedule.StepSchedule[Int64, Unit] = @Schedule.StepSchedule::exponential(
    100L,
    max_ms=500L,
  )
  assert_eq(exp_sched.delays_preview(inputs[:], max_steps=5), [
    100L, 200L, 400L, 500L, 500L,
  ])

  // exponential custom factor=1.5
  let exp_15 : @Schedule.StepSchedule[Int64, Unit] = @Schedule.StepSchedule::exponential(
    100L,
    factor=1.5,
  )
  assert_eq(exp_15.delays_preview(inputs[:], max_steps=4), [
    100L, 150L, 225L, 337L,
  ])

  // fibonacci with cap
  let fib_sched : @Schedule.StepSchedule[Int64, Unit] = @Schedule.StepSchedule::fibonacci(
    100L,
    max_ms=600L,
  )
  assert_eq(fib_sched.delays_preview(inputs[:], max_steps=6), [
    100L, 100L, 200L, 300L, 500L, 600L,
  ])

  // linear with cap
  let lin_sched : @Schedule.StepSchedule[Int64, Unit] = @Schedule.StepSchedule::linear(
    150L,
    max_ms=500L,
  )
  assert_eq(lin_sched.delays_preview(inputs[:], max_steps=5), [
    150L, 300L, 450L, 500L, 500L,
  ])

  // from_delays copies input view defensively
  let src : Array[Int64] = [10L, -5L, 40L]
  let from_d : @Schedule.StepSchedule[Int64, Unit] = @Schedule.StepSchedule::from_delays(
    src[:],
  )
  src[0] = 9999L
  assert_eq(from_d.delays_preview(inputs[:]), [10L, 0L, 40L])

  // Overflow saturation safety at high step counts (no negative wraparound)
  let exp_big = @Schedule.StepSchedule::exponential(1_000_000L).to_driver()
  let fib_big = @Schedule.StepSchedule::fibonacci(1_000_000_000L).to_driver()
  for _ in 0..<100 {
    match exp_big.step(0L, ()) {
      Continue(_, d) => assert_true(d >= 0L)
      Done(_) => fail("expected Continue")
    }
    match fib_big.step(0L, ()) {
      Continue(_, d) => assert_true(d >= 0L)
      Done(_) => fail("expected Continue")
    }
  }
}

///|
test "combinators: map, as_value, fold, filters, delay modifiers, jittered, taps" {
  // map & as_value
  let mapped = @Schedule.StepSchedule::recurs(2).map(n => n * 10).to_driver()
  assert_eq(mapped.step(0L, ()), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(mapped.step(0L, ()), @Schedule.StepDecision::Continue(10, 0L))
  assert_eq(mapped.step(0L, ()), @Schedule.StepDecision::Done(20))

  let const_d = @Schedule.StepSchedule::recurs(1).as_value("tag").to_driver()
  assert_eq(const_d.step(0L, ()), @Schedule.StepDecision::Continue("tag", 0L))
  assert_eq(const_d.step(0L, ()), @Schedule.StepDecision::Done("tag"))

  // fold accumulates continuing outputs independently per driver
  let folded = @Schedule.StepSchedule::from_delays([10L, 20L, 30L]).fold(0L, (
    acc,
    d,
  ) => acc + d)
  let df1 = folded.to_driver()
  let df2 = folded.to_driver()
  assert_eq(df1.step(0L, ()), @Schedule.StepDecision::Continue(10L, 10L))
  assert_eq(df1.step(10L, ()), @Schedule.StepDecision::Continue(30L, 20L))
  assert_eq(df2.step(0L, ()), @Schedule.StepDecision::Continue(10L, 10L))
  assert_eq(df1.step(30L, ()), @Schedule.StepDecision::Continue(60L, 30L))
  assert_eq(df1.step(60L, ()), @Schedule.StepDecision::Done(60L))

  // while_input, until_input, while_output, until_output
  let wi = @Schedule.StepSchedule::forever()
    .while_input(s => s == "retry")
    .to_driver()
  assert_eq(wi.step(0L, "retry"), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(wi.step(0L, "fatal"), @Schedule.StepDecision::Done(1))

  let ui = @Schedule.StepSchedule::forever()
    .until_input(n => n >= 10)
    .to_driver()
  assert_eq(ui.step(0L, 3), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(ui.step(0L, 10), @Schedule.StepDecision::Done(1))

  let wo = @Schedule.StepSchedule::forever()
    .while_output(n => n < 2)
    .to_driver()
  assert_eq(wo.step(0L, ()), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(wo.step(0L, ()), @Schedule.StepDecision::Continue(1, 0L))
  assert_eq(wo.step(0L, ()), @Schedule.StepDecision::Done(2))

  let uo = @Schedule.StepSchedule::forever()
    .until_output(n => n == 1)
    .to_driver()
  assert_eq(uo.step(0L, ()), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(uo.step(0L, ()), @Schedule.StepDecision::Done(1))

  // add_delay, modify_delay, max_delay
  let d_mod = @Schedule.StepSchedule::from_delays([100L, 200L, 500L])
    .add_delay(d => d / 2L)
    .modify_delay((_, d) => d + 10L)
    .max_delay(250L)
  assert_eq(d_mod.delays_preview([(), (), (), ()][:]), [160L, 250L, 250L])

  // jittered deterministic with SimRng
  let rng_a = @Concurrent.SimRng::new(12345UL)
  let rng_b = @Concurrent.SimRng::new(12345UL)
  let jit_a : @Schedule.StepSchedule[Int32, Unit] = @Schedule.StepSchedule::spaced(
    1000L,
  ).jittered(min_ratio=0.5, max_ratio=1.5, rng=rng_a)
  let jit_b : @Schedule.StepSchedule[Int32, Unit] = @Schedule.StepSchedule::spaced(
    1000L,
  ).jittered(min_ratio=0.5, max_ratio=1.5, rng=rng_b)
  let samples_a = jit_a.delays_preview([(), (), (), (), ()][:])
  let samples_b = jit_b.delays_preview([(), (), (), (), ()][:])
  assert_eq(samples_a, samples_b)
  for d in samples_a {
    assert_true(d >= 500L && d <= 1500L)
  }

  // jittered with default RNG bounds [0.8, 1.2]
  let jit_default : @Schedule.StepSchedule[Int32, Unit] = @Schedule.StepSchedule::spaced(
    1000L,
  ).jittered()
  let default_samples = jit_default.delays_preview([(), (), (), ()][:])
  for d in default_samples {
    assert_true(d >= 800L && d <= 1200L)
  }

  // tap_input and tap_output
  let seen_in : Array[String] = []
  let seen_out : Array[Int32] = []
  let tapped = @Schedule.StepSchedule::recurs(2)
    .tap_input(i => seen_in.push(i))
    .tap_output(o => seen_out.push(o))
  let _ = tapped.delays_preview(["e1", "e2", "e3"][:])
  assert_eq(seen_in, ["e1", "e2", "e3"])
  assert_eq(seen_out, [0, 1])
}

///|
test "combinators: both, either, and_then, up_to, reset_after, and StepMetadata" {
  // both: intersect -> (Out1, Out2), max delay, stops when shorter finishes
  let b = @Schedule.StepSchedule::from_delays([100L, 400L, 800L]).both(
    @Schedule.StepSchedule::spaced(250L).both(@Schedule.StepSchedule::recurs(2)),
  )
  let db = b.to_driver()
  assert_eq(
    db.step(0L, ()),
    @Schedule.StepDecision::Continue((100L, (0, 0)), 250L),
  )
  assert_eq(
    db.step(250L, ()),
    @Schedule.StepDecision::Continue((400L, (1, 1)), 400L),
  )
  assert_true(db.step(650L, ()).is_done())

  // either: union -> min delay, continues while either active, never re-steps exhausted side
  let left_steps : Ref[Int32] = { val: 0, }
  let left = @Schedule.StepSchedule::from_delays([100L]).tap_input(_ => {
    left_steps.val = left_steps.val + 1
  })
  let right = @Schedule.StepSchedule::from_delays([50L, 300L, 400L])
  let eu = left.either(right).to_driver()
  assert_eq(
    eu.step(0L, ()),
    @Schedule.StepDecision::Continue((Some(100L), Some(50L)), 50L),
  )
  assert_eq(
    eu.step(50L, ()),
    @Schedule.StepDecision::Continue((None, Some(300L)), 300L),
  )
  assert_eq(
    eu.step(350L, ()),
    @Schedule.StepDecision::Continue((None, Some(400L)), 400L),
  )
  assert_eq(eu.step(750L, ()), @Schedule.StepDecision::Done((None, Some(0L))))
  // left was stepped on step 1 (Continue) and step 2 (Done), never on steps 3 or 4!
  assert_eq(left_steps.val, 2)

  // and_then: sequential failover with fresh start time on second schedule
  let seq = @Schedule.StepSchedule::from_delays([10L, 20L]).and_then(
    @Schedule.StepSchedule::from_delays([100L, 200L]),
  )
  assert_eq(seq.delays_preview([(), (), (), (), ()][:]), [10L, 20L, 100L, 200L])

  // up_to: elapsed time limit
  let limited : @Schedule.StepSchedule[Int32, Unit] = @Schedule.StepSchedule::spaced(
    60L,
  ).up_to(120L)
  // t=0 (elapsed 0 <= 120) -> 60; t=60 (elapsed 60 <= 120) -> 60; t=120 (elapsed 120 <= 120) -> 60; t=180 (elapsed 180 > 120) -> Done
  assert_eq(limited.delays_preview([(), (), (), (), ()][:]), [60L, 60L, 60L])

  // reset_after: resets exponential backoff after quiet period >= 1000ms
  let resettable = @Schedule.StepSchedule::exponential(100L).reset_after(1000L)
  let dr = resettable.to_driver()
  assert_eq(dr.step(0L, ()), @Schedule.StepDecision::Continue(100L, 100L))
  assert_eq(dr.step(100L, ()), @Schedule.StepDecision::Continue(200L, 200L))
  assert_eq(dr.step(300L, ()), @Schedule.StepDecision::Continue(400L, 400L))
  // quiet gap = 1300 - 300 = 1000 >= 1000 -> resets back to 100ms!
  assert_eq(dr.step(1300L, ()), @Schedule.StepDecision::Continue(100L, 100L))
  assert_eq(dr.step(1400L, ()), @Schedule.StepDecision::Continue(200L, 200L))

  // StepMetadata tracking via from_step_with_metadata
  let seen_meta : Array[@Schedule.StepMetadata] = []
  let meta_sched = @Schedule.StepSchedule::from_step_with_metadata(() => {
    (_input : Unit, meta : @Schedule.StepMetadata) => {
      seen_meta.push(meta)
      @Schedule.StepDecision::Continue(
        meta.attempt,
        meta.attempt.to_int64() * 25L,
      )
    }
  })
  let dm = meta_sched.to_driver()
  ignore(dm.step(1000L, ()))
  ignore(dm.step(1025L, ()))
  ignore(dm.step(1075L, ()))
  assert_eq(seen_meta, [
    { attempt: 1, elapsed_ms: 0L, previous_delay_ms: 0L, },
    { attempt: 2, elapsed_ms: 25L, previous_delay_ms: 25L, },
    { attempt: 3, elapsed_ms: 75L, previous_delay_ms: 50L, },
  ])
  assert_true(Show::to_string(seen_meta[0]).contains("attempt"))
}

///|
test "Cron parser, matcher, next_delay_ms, leap years, 6-field seconds, and StepSchedule::cron" {
  // Every minute (* * * * *)
  let every_min = @Schedule.Cron::parse("* * * * *")
  assert_false(every_min.has_seconds())
  assert_true(every_min.matches_utc_minutes(0L))
  assert_true(every_min.matches_utc_ms(0L))
  assert_false(every_min.matches_utc_ms(1000L))
  assert_eq(every_min.next_delay_ms(0L), Some(60_000L))
  assert_eq(every_min.next_delay_ms(12_345L), Some(47_655L))

  // 6-field with seconds (*/15 * * * * *)
  let every_15s = @Schedule.Cron::parse("*/15 * * * * *")
  assert_true(every_15s.has_seconds())
  assert_true(every_15s.matches_utc_ms(15_000L))
  assert_false(every_15s.matches_utc_ms(16_000L))
  assert_eq(every_15s.next_delay_ms(0L), Some(15_000L))
  assert_eq(every_15s.next_delay_ms(15_000L), Some(15_000L))
  assert_eq(every_15s.next_delay_ms(15_250L), Some(14_750L))

  // Weekday range + hour: 0 9 * * 1-5 (Mon-Fri 09:00 UTC)
  let work_9am = @Schedule.Cron::parse("0 9 * * 1-5")
  // 2024-01-05 is Friday 09:00:00 UTC
  let fri_9am = utc_ms(2024, 1, 5, 9, 0, 0)
  let mon_9am = utc_ms(2024, 1, 8, 9, 0, 0)
  assert_true(work_9am.matches_utc_minutes(fri_9am / 60_000L))
  assert_false(
    work_9am.matches_utc_minutes(utc_ms(2024, 1, 6, 9, 0, 0) / 60_000L),
  )
  assert_eq(work_9am.next_delay_ms(fri_9am), Some(mon_9am - fri_9am))

  // Sunday normalization: 0 and 7 and sun are identical
  let sun_0 = @Schedule.Cron::parse("0 12 * * 0")
  let sun_7 = @Schedule.Cron::parse("0 12 * * 7")
  let sun_alias = @Schedule.Cron::parse("0 12 * * SUN")
  assert_eq(sun_0, sun_7)
  assert_eq(sun_0, sun_alias)

  // Month aliases, comma lists, range+step
  let complex = @Schedule.Cron::parse("5,20-40/10 8-10/2 1,15 jan,jul *")
  assert_true(
    complex.matches_utc_minutes(utc_ms(2024, 1, 1, 8, 5, 0) / 60_000L),
  )
  assert_true(
    complex.matches_utc_minutes(utc_ms(2024, 7, 15, 10, 30, 0) / 60_000L),
  )
  assert_false(
    complex.matches_utc_minutes(utc_ms(2024, 7, 15, 9, 30, 0) / 60_000L),
  )
  assert_false(
    complex.matches_utc_minutes(utc_ms(2024, 2, 1, 8, 5, 0) / 60_000L),
  )

  // Both DOM and DOW restricted -> OR semantics (15th OR Monday)
  let dom_or_dow = @Schedule.Cron::parse("0 0 15 * 1")
  // 2024-01-01 is Monday (not 15th) -> matches!
  assert_true(
    dom_or_dow.matches_utc_minutes(utc_ms(2024, 1, 1, 0, 0, 0) / 60_000L),
  )
  // 2024-02-15 is Thursday (15th) -> matches!
  assert_true(
    dom_or_dow.matches_utc_minutes(utc_ms(2024, 2, 15, 0, 0, 0) / 60_000L),
  )
  // 2024-01-02 is Tuesday (not 15th) -> false!
  assert_false(
    dom_or_dow.matches_utc_minutes(utc_ms(2024, 1, 2, 0, 0, 0) / 60_000L),
  )

  // Leap year Feb 29 crossing standard year and non-leap century year 2100
  let leap = @Schedule.Cron::parse("0 0 29 2 *")
  let jan_2023 = utc_ms(2023, 1, 1, 0, 0, 0)
  let feb29_2024 = utc_ms(2024, 2, 29, 0, 0, 0)
  assert_eq(leap.next_delay_ms(jan_2023), Some(feb29_2024 - jan_2023))
  let mar_2096 = utc_ms(2096, 3, 1, 0, 0, 0)
  let feb29_2104 = utc_ms(2104, 2, 29, 0, 0, 0)
  assert_eq(leap.next_delay_ms(mar_2096), Some(feb29_2104 - mar_2096))

  // Unsatisfiable cron (Feb 31)
  let impossible = @Schedule.Cron::parse("0 0 31 2 *")
  assert_eq(impossible.next_delay_ms(jan_2023), None)
  let impossible_sched : @Schedule.StepSchedule[Int64, Unit] = @Schedule.StepSchedule::cron(
    impossible,
  )
  assert_eq(
    impossible_sched.to_driver().step(jan_2023, ()),
    @Schedule.StepDecision::Done(0L),
  )

  // StepSchedule::cron_expr with delays_preview
  let cron_sched : @Schedule.StepSchedule[Int64, Unit] = @Schedule.StepSchedule::cron_expr(
    "*/10 * * * * *",
  )
  assert_eq(cron_sched.delays_preview([(), (), ()][:], start_ms=0L), [
    10_000L, 10_000L, 10_000L,
  ])

  // Year-end rollover: 2024-12-31T23:59:59Z -> 2025-01-01T00:00:00Z
  let nye_2024 = utc_ms(2024, 12, 31, 23, 59, 59)
  let nyd_2025 = utc_ms(2025, 1, 1, 0, 0, 0)
  assert_eq(every_min.next_delay_ms(nye_2024), Some(nyd_2025 - nye_2024))
  assert_eq(nyd_2025 - nye_2024, 1000L)
}

///|
test "Cron strict validation rejects malformed expressions" {
  let bad_exprs : Array[String] = [
    "", "* * * *", "* * * * * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "* * 32 * *",
    "* * * 0 *", "* * * 13 *", "* * * * 8", "60 * * * * *", "10-5 * * * *", "*/0 * * * *",
    "*/60 * * * *", "*/abc * * * *", "*/1/2 * * * *", ",5 * * * *", "5, * * * *",
    "1,,2 * * * *", "abc * * * *",
  ]
  for expr in bad_exprs {
    let failed = try {
      ignore(@Schedule.Cron::parse(expr))
      false
    } catch {
      err => !Show::to_string(err).is_empty()
    }
    assert_true(failed)
  }
}

///|
async test "concurrent fiber reuse safety: shared StepSchedule isolates per-fiber driver state" {
  let shared : @Schedule.StepSchedule[(Int64, Int32), Unit] = @Schedule.StepSchedule::exponential(
    10L,
    max_ms=80L,
  ).both(@Schedule.StepSchedule::recurs(4))
  let results : Array[Array[Int64]] = Array::make(8, [])
  @async.with_task_group(group => {
    for i in 0..<8 {
      let idx = i
      group.spawn_bg(() => {
        let driver = shared.to_driver()
        let delays : Array[Int64] = []
        let mut now = idx.to_int64() * 1000L
        for _ in 0..<6 {
          @async.pause()
          match driver.step(now, ()) {
            Continue(_, d) => {
              delays.push(d)
              now = now + d
            }
            Done(_) => break
          }
        }
        results[idx] = delays
      })
    }
  })
  for i in 0..<8 {
    assert_eq(results[i], [10L, 20L, 40L, 80L])
  }
}

///|
async test "virtual-time 0ms retry, retry_while, retry_or_else, and retry_times" {
  // retry with virtual clock + sleep advancing time in 0ms wall time
  let vnow : Ref[Int64] = { val: 0L, }
  let slept : Array[Int64] = []
  let attempts : Ref[Int32] = { val: 0, }
  let policy : @Schedule.StepSchedule[(Int64, Int32), String] = @Schedule.StepSchedule::exponential(
    100L,
  ).both(@Schedule.StepSchedule::recurs(3))
  let out = @Schedule.retry(
    policy,
    () => {
      attempts.val = attempts.val + 1
      if attempts.val < 4 {
        @Concurrent.Outcome::Failure("transient")
      } else {
        @Concurrent.Outcome::Success(42)
      }
    },
    now_ms=() => vnow.val,
    sleep_ms=ms => {
      slept.push(ms)
      vnow.val = vnow.val + ms
      true
    },
  )
  assert_eq(out, @Concurrent.Outcome::Success(42))
  assert_eq(attempts.val, 4)
  assert_eq(slept, [100L, 200L, 400L])
  assert_eq(vnow.val, 700L)

  // retry_while stops immediately on non-retryable error
  let rw_attempts : Ref[Int32] = { val: 0, }
  let rw_out : @Concurrent.Outcome[Int32, String] = @Schedule.retry_while(
    @Schedule.StepSchedule::recurs(5),
    err => err == "transient",
    () => {
      rw_attempts.val = rw_attempts.val + 1
      if rw_attempts.val == 1 {
        @Concurrent.Outcome::Failure("transient")
      } else {
        @Concurrent.Outcome::Failure("fatal")
      }
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(rw_out, @Concurrent.Outcome::Failure("fatal"))
  assert_eq(rw_attempts.val, 2)

  // retry_or_else falls back with (last_error, last_schedule_output)
  let fallback_out : @Concurrent.Outcome[String, String] = @Schedule.retry_or_else(
    @Schedule.StepSchedule::recurs(2),
    () => @Concurrent.Outcome::Failure("down"),
    (err, last_count) => {
      @Concurrent.Outcome::Success("fallback:\{err}:\{last_count}")
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(fallback_out, @Concurrent.Outcome::Success("fallback:down:2"))

  // retry_times with while_ filter
  let rt_attempts : Ref[Int32] = { val: 0, }
  let rt_out = @Schedule.retry_times(
    3,
    () => {
      rt_attempts.val = rt_attempts.val + 1
      if rt_attempts.val <= 2 {
        @Concurrent.Outcome::Failure("retryable")
      } else {
        @Concurrent.Outcome::Success("ok")
      }
    },
    while_=e => e == "retryable",
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(rt_out, @Concurrent.Outcome::Success("ok"))
  assert_eq(rt_attempts.val, 3)

  // Defects and raised MoonBit errors NEVER retry
  let defect_attempts : Ref[Int32] = { val: 0, }
  let defect_out : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::recurs(5),
    () => {
      defect_attempts.val = defect_attempts.val + 1
      raise BoomError("unexpected")
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(defect_attempts.val, 1)
  assert_true(defect_out.is_defect())

  // Interrupted NEVER retries
  let int_attempts : Ref[Int32] = { val: 0, }
  let int_out : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::recurs(5),
    () => {
      int_attempts.val = int_attempts.val + 1
      @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested("stop"),
      )
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(int_attempts.val, 1)
  assert_true(int_out.is_interrupted())

  // FailureWithCleanup preserves cleanup failures when retries exhaust
  let fwc_out : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::recurs(1),
    () => {
      @Concurrent.Outcome::FailureWithCleanup("db-down", [
        { resource: "conn", message: "close failed", timed_out: false, },
      ])
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(fwc_out.primary_error(), Some("db-down"))
  assert_eq(fwc_out.cleanup_failures().length(), 1)
}

///|
async test "virtual-time 0ms repeat, repeat_while, repeat_or_else, and TestClock bridge" {
  // repeat with fixed(100ms) compensating 30ms action runtime
  let vnow : Ref[Int64] = { val: 0L, }
  let slept : Array[Int64] = []
  let runs : Ref[Int32] = { val: 0, }
  let sched : @Schedule.StepSchedule[(Int32, Int32), Int32] = @Schedule.StepSchedule::fixed(
    100L,
  ).both(@Schedule.StepSchedule::recurs(3))
  let rep_out : @Concurrent.Outcome[(Int32, Int32), String] = @Schedule.repeat(
    sched,
    () => {
      runs.val = runs.val + 1
      if runs.val > 1 {
        vnow.val = vnow.val + 30L
      }
      @Concurrent.Outcome::Success(runs.val)
    },
    now_ms=() => vnow.val,
    sleep_ms=ms => {
      slept.push(ms)
      vnow.val = vnow.val + ms
      true
    },
  )
  assert_eq(rep_out, @Concurrent.Outcome::Success((3, 3)))
  assert_eq(runs.val, 4)
  assert_eq(slept, [100L, 70L, 70L])

  // repeat_while stops when value reaches 3
  let rw_runs : Ref[Int32] = { val: 0, }
  let rw_out : @Concurrent.Outcome[Int32, String] = @Schedule.repeat_while(
    @Schedule.StepSchedule::forever(),
    v => v < 3,
    () => {
      rw_runs.val = rw_runs.val + 1
      @Concurrent.Outcome::Success(rw_runs.val)
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(rw_out, @Concurrent.Outcome::Success(2))
  assert_eq(rw_runs.val, 3)

  // repeat_or_else invokes fallback with last schedule output
  let ro_runs : Ref[Int32] = { val: 0, }
  let ro_out : @Concurrent.Outcome[Int32, String] = @Schedule.repeat_or_else(
    @Schedule.StepSchedule::forever(),
    () => {
      ro_runs.val = ro_runs.val + 1
      if ro_runs.val <= 2 {
        @Concurrent.Outcome::Success("ok")
      } else {
        @Concurrent.Outcome::Failure("broke")
      }
    },
    (err, last_out) => {
      assert_eq(err, "broke")
      assert_eq(last_out, Some(1))
      @Concurrent.Outcome::Success(999)
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(ro_out, @Concurrent.Outcome::Success(999))

  // TestClock + sleep_on_test_clock deterministic virtual backoff
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let tc_attempts : Ref[Int32] = { val: 0, }
  let tc_result : Ref[@Concurrent.Outcome[String, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      tc_result.val = Some(
        @Schedule.retry(
          @Schedule.StepSchedule::exponential(100L).both(
            @Schedule.StepSchedule::recurs(2),
          ),
          () => {
            tc_attempts.val = tc_attempts.val + 1
            if tc_attempts.val < 3 {
              @Concurrent.Outcome::Failure("wait")
            } else {
              @Concurrent.Outcome::Success("recovered")
            }
          },
          now_ms=() => tc.now_ms(),
          sleep_ms=ms => @Schedule.sleep_on_test_clock(tc, ms),
        ),
      )
    })
    @async.pause()
    assert_eq(tc_attempts.val, 1)
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(100L))
    @async.pause()
    assert_eq(tc_attempts.val, 2)
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(200L))
    @async.pause()
  })
  assert_eq(tc_result.val, Some(@Concurrent.Outcome::Success("recovered")))
  assert_eq(tc.pending_count(), 0)
  assert_eq(tc.now_ms(), 300L)
}

///|
async test "mid-backoff cancellation unwinds immediately with 0 hung timers or leaked waiters" {
  // 1. Default @async.sleep cancellation mid-60s backoff
  let real_attempts : Ref[Int32] = { val: 0, }
  let real_outcome : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  let started = @async.now()
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      let out = @Schedule.retry(@Schedule.StepSchedule::spaced(60_000L), () => {
        real_attempts.val = real_attempts.val + 1
        @Concurrent.Outcome::Failure("retry-me")
      })
      real_outcome.val = Some(out)
      out
    })
    @async.sleep(15)
    task.cancel()
    let waited = task.wait() catch {
      _ =>
        @Concurrent.Outcome::Interrupted(
          @Concurrent.CancelReason::UserRequested("task cancelled"),
        )
    }
    assert_true(waited.is_interrupted())
  })
  let elapsed = @async.now() - started
  assert_eq(real_attempts.val, 1)
  assert_true(elapsed < 2000L)

  // 2. TestClock cancellation mid-backoff leaves 0 leaked waiters
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let tc_attempts : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      let out : @Concurrent.Outcome[Int32, String] = @Schedule.repeat(
        @Schedule.StepSchedule::spaced(5000L),
        () => {
          tc_attempts.val = tc_attempts.val + 1
          @Concurrent.Outcome::Success(tc_attempts.val)
        },
        now_ms=() => tc.now_ms(),
        sleep_ms=ms => @Schedule.sleep_on_test_clock(tc, ms),
      )
      out
    })
    @async.pause()
    assert_eq(tc_attempts.val, 1)
    assert_eq(tc.pending_count(), 1)
    task.cancel()
    let waited = task.wait() catch {
      _ =>
        @Concurrent.Outcome::Interrupted(
          @Concurrent.CancelReason::UserRequested("repeat cancelled"),
        )
    }
    assert_true(waited.is_interrupted())
  })
  assert_eq(tc.pending_count(), 0)
}
