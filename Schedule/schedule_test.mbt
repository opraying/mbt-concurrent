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
    {
      attempt: 1,
      elapsed_ms: 0L,
      previous_delay_ms: 0L,
      start_ms: 1000L,
      now_ms: 1000L,
      elapsed_since_previous_ms: 0L,
      delay_ms: 0L,
    },
    {
      attempt: 2,
      elapsed_ms: 25L,
      previous_delay_ms: 25L,
      start_ms: 1000L,
      now_ms: 1025L,
      elapsed_since_previous_ms: 25L,
      delay_ms: 0L,
    },
    {
      attempt: 3,
      elapsed_ms: 75L,
      previous_delay_ms: 50L,
      start_ms: 1000L,
      now_ms: 1075L,
      elapsed_since_previous_ms: 50L,
      delay_ms: 0L,
    },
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

  // FailureWithCleanup preserves cleanup failures across all attempts when retries exhaust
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
  assert_eq(fwc_out.cleanup_failures().length(), 2)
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
  // far below the 60s backoff: cancellation did not wait it out (hang guard only)
  assert_true(elapsed < 30000L)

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

///|
test "ToDuration constructors, Schedule alias, and Effect-v4 combinators: during, delays, max, min, concat_result" {
  // Schedule type alias & ToDuration with Duration::millis / Duration::seconds / Int32
  let s_spaced : @Schedule.Schedule[Int32, Unit] = @Schedule.StepSchedule::spaced(
    @Concurrent.Duration::seconds(1L),
  )
  assert_eq(s_spaced.delays_preview([(), ()][:]), [1000L, 1000L])

  let s_fixed : @Schedule.Schedule[Int32, Unit] = @Schedule.StepSchedule::fixed(
    @Concurrent.Duration::millis(100L),
  )
  let df = s_fixed.to_driver()
  assert_eq(df.step(0L, ()), @Schedule.StepDecision::Continue(0, 100L))
  assert_eq(df.step(125L, ()), @Schedule.StepDecision::Continue(1, 75L))

  let s_win = @Schedule.StepSchedule::windowed(
    @Concurrent.Duration::millis(50L),
  )
  assert_eq(
    s_win.to_driver().step(1000L, ()),
    @Schedule.StepDecision::Continue(0, 50L),
  )

  let s_lin = @Schedule.StepSchedule::linear(
    @Concurrent.Duration::millis(100L),
    max_ms=250L,
  )
  assert_eq(s_lin.delays_preview([(), (), ()][:]), [100L, 200L, 250L])

  let s_exp = @Schedule.StepSchedule::exponential(
    @Concurrent.Duration::millis(50L),
    max_ms=150L,
  )
  assert_eq(s_exp.delays_preview([(), (), ()][:]), [50L, 100L, 150L])

  let s_fib = @Schedule.StepSchedule::fibonacci(
    @Concurrent.Duration::millis(25L),
    max_ms=70L,
  )
  assert_eq(s_fib.delays_preview([(), (), (), ()][:]), [25L, 25L, 50L, 70L])

  // max_delay, up_to, reset_after with Duration
  let s_capped = @Schedule.StepSchedule::exponential(
      @Concurrent.Duration::millis(100L),
    )
    .max_delay(@Concurrent.Duration::millis(250L))
    .up_to(@Concurrent.Duration::millis(400L))
  assert_eq(s_capped.delays_preview([(), (), (), ()][:]), [100L, 200L, 250L])

  let s_reset = @Schedule.StepSchedule::exponential(
      @Concurrent.Duration::millis(100L),
    )
    .reset_after(@Concurrent.Duration::seconds(1L))
    .to_driver()
  assert_eq(s_reset.step(0L, ()), @Schedule.StepDecision::Continue(100L, 100L))
  assert_eq(
    s_reset.step(100L, ()),
    @Schedule.StepDecision::Continue(200L, 200L),
  )
  assert_eq(
    s_reset.step(1100L, ()),
    @Schedule.StepDecision::Continue(100L, 100L),
  )

  // Aliases: as_ and concat
  let aliased = @Schedule.StepSchedule::recurs(1).as_("x").to_driver()
  assert_eq(aliased.step(0L, ()), @Schedule.StepDecision::Continue("x", 0L))
  assert_eq(aliased.step(0L, ()), @Schedule.StepDecision::Done("x"))

  let concatenated = @Schedule.StepSchedule::from_delays([10L]).concat(
    @Schedule.StepSchedule::from_delays([90L]),
  )
  assert_eq(concatenated.delays_preview([(), (), ()][:]), [10L, 90L])

  // during: continues while elapsed <= duration (Effect v4: done only once
  // elapsed > duration), outputting elapsed Duration.
  let d_during = @Schedule.StepSchedule::during(
    @Concurrent.Duration::millis(100L),
  ).to_driver()
  assert_eq(
    d_during.step(1000L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(0L), 0L),
  )
  assert_eq(
    d_during.step(1040L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(40L), 0L),
  )
  assert_eq(
    d_during.step(1100L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(100L), 0L),
  )
  assert_eq(
    d_during.step(1101L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::millis(101L)),
  )
  let d_zero = @Schedule.StepSchedule::during(@Concurrent.Duration::zero()).to_driver()
  assert_eq(
    d_zero.step(0L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::zero(), 0L),
  )
  assert_eq(
    d_zero.step(1L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::millis(1L)),
  )
  assert_true(
    @Schedule.StepSchedule::during(@Concurrent.Duration::infinity())
    .to_driver()
    .step(999_999L, ())
    .is_continue(),
  )

  // delays: maps output to each step's Duration delay
  let d_delays = @Schedule.StepSchedule::from_delays([30L, 80L])
    .delays()
    .to_driver()
  assert_eq(
    d_delays.step(0L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(30L), 30L),
  )
  assert_eq(
    d_delays.step(30L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(80L), 80L),
  )
  assert_eq(
    d_delays.step(110L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::zero()),
  )

  // max: intersection across multiple schedules taking max delay; empty -> Done(0)
  let empty_scheds : Array[@Schedule.StepSchedule[Int64, Unit]] = []
  assert_eq(
    @Schedule.StepSchedule::max(empty_scheds[:]).to_driver().step(0L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::zero()),
  )
  let s_max = @Schedule.StepSchedule::max(
    [
      @Schedule.StepSchedule::from_delays([100L, 400L, 900L]),
      @Schedule.StepSchedule::from_delays([250L, 150L]),
      @Schedule.StepSchedule::from_delays([50L, 300L, 700L]),
    ][:],
  )
  let d_max = s_max.to_driver()
  assert_eq(
    d_max.step(0L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(250L), 250L),
  )
  assert_eq(
    d_max.step(250L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(400L), 400L),
  )
  assert_eq(
    d_max.step(650L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::zero()),
  )

  // min: union across multiple schedules taking min delay without re-stepping exhausted branches
  assert_eq(
    @Schedule.StepSchedule::min(empty_scheds[:]).to_driver().step(0L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::zero()),
  )
  let short_steps : Ref[Int32] = { val: 0, }
  let short_branch = @Schedule.StepSchedule::from_delays([100L]).tap_input(_ => {
    short_steps.val = short_steps.val + 1
  })
  let s_min = @Schedule.StepSchedule::min(
    [
      short_branch,
      @Schedule.StepSchedule::from_delays([40L, 300L]),
      @Schedule.StepSchedule::from_delays([80L, 120L, 500L]),
    ][:],
  )
  let d_min = s_min.to_driver()
  assert_eq(
    d_min.step(0L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(40L), 40L),
  )
  assert_eq(
    d_min.step(40L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(120L), 120L),
  )
  assert_eq(
    d_min.step(160L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(500L), 500L),
  )
  assert_eq(
    d_min.step(660L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::zero()),
  )
  assert_eq(short_steps.val, 2)

  // concat_result: Err(out1) for first schedule, then Ok(out2) for second
  let cr = @Schedule.StepSchedule::from_delays([10L, 20L])
    .concat_result(@Schedule.StepSchedule::recurs(2))
    .to_driver()
  assert_eq(cr.step(0L, ()), @Schedule.StepDecision::Continue(Err(10L), 10L))
  assert_eq(cr.step(10L, ()), @Schedule.StepDecision::Continue(Err(20L), 20L))
  assert_eq(cr.step(30L, ()), @Schedule.StepDecision::Continue(Ok(0), 0L))
  assert_eq(cr.step(30L, ()), @Schedule.StepDecision::Continue(Ok(1), 0L))
  assert_eq(cr.step(30L, ()), @Schedule.StepDecision::Done(Ok(2)))
}

///|
test "Cron timezone offset, format roundtrip, next_ms, prev_ms, and sequence" {
  // Timezone offset UTC+8 (+480 min): 09:00 local == 01:00 UTC
  let shanghai_9am = @Schedule.Cron::parse("0 9 * * *", tz_offset_minutes=480)
  assert_eq(shanghai_9am.tz_offset_minutes(), 480)
  let utc_1am = utc_ms(2024, 3, 15, 1, 0, 0)
  let utc_9am = utc_ms(2024, 3, 15, 9, 0, 0)
  assert_true(shanghai_9am.matches_utc_ms(utc_1am))
  assert_true(shanghai_9am.matches_utc_minutes(utc_1am / 60_000L))
  assert_false(shanghai_9am.matches_utc_ms(utc_9am))
  assert_eq(shanghai_9am.next_ms(utc_ms(2024, 3, 15, 0, 30, 0)), Some(utc_1am))
  assert_eq(shanghai_9am.prev_ms(utc_ms(2024, 3, 15, 2, 0, 0)), Some(utc_1am))

  // Negative timezone offset UTC-5 (-300 min): 00:00 local == 05:00 UTC
  let ny_midnight = @Schedule.Cron::parse("0 0 * * *", tz_offset_minutes=-300)
  assert_eq(ny_midnight.tz_offset_minutes(), -300)
  let utc_5am = utc_ms(2024, 6, 1, 5, 0, 0)
  assert_true(ny_midnight.matches_utc_ms(utc_5am))
  assert_eq(ny_midnight.next_ms(utc_ms(2024, 6, 1, 4, 59, 59)), Some(utc_5am))

  // format canonical normalization & lossless roundtrip
  let exprs : Array[String] = [
    "* * * * *", "*/15 * * * * *", "0 9 * * 1-5", "0 12 * * SUN", "5,20-40/10 8-10/2 1,15 jan,jul *",
    "0 0 1-31 * 1",
  ]
  for expr in exprs {
    let parsed = @Schedule.Cron::parse(expr)
    let formatted = parsed.format()
    let reparsed = @Schedule.Cron::parse(formatted)
    assert_eq(parsed, reparsed)
  }
  assert_eq(@Schedule.Cron::parse("* * * * *").format(), "* * * * *")
  assert_eq(
    @Schedule.Cron::parse("*/15 * * * * *").format(),
    "0-45/15 * * * * *",
  )
  assert_eq(@Schedule.Cron::parse("0 9 * * 1-5").format(), "0 9 * * 1-5")
  assert_eq(@Schedule.Cron::parse("0 12 * * SUN").format(), "0 12 * * 0")

  // prev_ms boundary handling (exact match excluded, sub-second included, leap years, impossible)
  let every_min = @Schedule.Cron::parse("* * * * *")
  assert_eq(every_min.prev_ms(60_500L), Some(60_000L))
  assert_eq(every_min.prev_ms(60_000L), Some(0L))
  assert_eq(every_min.prev_ms(0L), Some(-60_000L))

  let leap = @Schedule.Cron::parse("0 0 29 2 *")
  assert_eq(
    leap.prev_ms(utc_ms(2104, 2, 29, 0, 0, 0)),
    Some(utc_ms(2096, 2, 29, 0, 0, 0)),
  )
  assert_eq(
    leap.prev_ms(utc_ms(2024, 3, 1, 0, 0, 0)),
    Some(utc_ms(2024, 2, 29, 0, 0, 0)),
  )

  let impossible = @Schedule.Cron::parse("0 0 31 2 *")
  assert_eq(impossible.next_ms(utc_ms(2024, 1, 1, 0, 0, 0)), None)
  assert_eq(impossible.prev_ms(utc_ms(2024, 1, 1, 0, 0, 0)), None)
  assert_eq(impossible.sequence(utc_ms(2024, 1, 1, 0, 0, 0), 5), [])

  // sequence returns up to count strictly increasing matches
  let every_15s = @Schedule.Cron::parse("*/15 * * * * *")
  assert_eq(every_15s.sequence(0L, 0), [])
  assert_eq(every_15s.sequence(0L, -3), [])
  let seq = every_15s.sequence(0L, 4)
  assert_eq(seq, [15_000L, 30_000L, 45_000L, 60_000L])
  for ts in seq {
    assert_true(every_15s.matches_utc_ms(ts))
  }
}

///|
async test "AsyncSchedule hooks and retry_async / repeat_async on virtual AsyncClock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)

  let seen_in : Array[String] = []
  let seen_out : Array[Int64] = []
  let async_policy = @Schedule.StepSchedule::exponential(
      @Concurrent.Duration::millis(50L),
    )
    .tap_input_async(err => {
      @async.pause()
      seen_in.push(err)
    })
    .while_input_async(err => {
      @async.pause()
      err != "fatal"
    })
    .tap_output_async(d => {
      @async.pause()
      seen_out.push(d)
    })
    .modify_delay_async((_, d) => {
      @async.pause()
      d + 10L
    })

  // retry_async with TestClock: delays become 60ms, 110ms, then stops on "fatal"
  let attempts : Ref[Int32] = { val: 0, }
  let result : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      result.val = Some(
        @Schedule.retry_async(
          async_policy,
          () => {
            attempts.val = attempts.val + 1
            if attempts.val <= 2 {
              @Concurrent.Outcome::Failure("retry-\{attempts.val}")
            } else {
              @Concurrent.Outcome::Failure("fatal")
            }
          },
          clock~,
        ),
      )
    })
    // Step through pauses for async hooks
    for _ in 0..<8 {
      @async.pause()
    }
    assert_eq(attempts.val, 1)
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(60L))
    for _ in 0..<8 {
      @async.pause()
    }
    assert_eq(attempts.val, 2)
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(110L))
    for _ in 0..<8 {
      @async.pause()
    }
  })
  assert_eq(result.val, Some(@Concurrent.Outcome::Failure("fatal")))
  assert_eq(attempts.val, 3)
  assert_eq(seen_in, ["retry-1", "retry-2", "fatal"])
  assert_eq(seen_out, [50L, 100L])
  assert_eq(tc.now_ms(), 170L)
  assert_eq(tc.pending_count(), 0)

  // repeat_async with while_output_async
  let tc2 = @Concurrent.TestClock::new(start_ms=0L)
  let clock2 = @Async.AsyncClock::from_test_clock(tc2)
  let rep_runs : Ref[Int32] = { val: 0, }
  let rep_policy = @Schedule.StepSchedule::spaced(
    @Concurrent.Duration::millis(40L),
  ).while_output_async(n => {
    @async.pause()
    n < 2
  })
  let rep_res : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      rep_res.val = Some(
        @Schedule.repeat_async(
          rep_policy,
          () => {
            rep_runs.val = rep_runs.val + 1
            @Concurrent.Outcome::Success("ok")
          },
          clock=clock2,
        ),
      )
    })
    for _ in 0..<6 {
      @async.pause()
    }
    assert_eq(rep_runs.val, 1)
    ignore(tc2.adjust(40L))
    for _ in 0..<6 {
      @async.pause()
    }
    assert_eq(rep_runs.val, 2)
    ignore(tc2.adjust(40L))
    for _ in 0..<6 {
      @async.pause()
    }
  })
  assert_eq(rep_res.val, Some(@Concurrent.Outcome::Success(2)))
  assert_eq(rep_runs.val, 3)
  assert_eq(tc2.now_ms(), 80L)
  assert_eq(tc2.pending_count(), 0)
}

///|
async test "Task pipeline retry_task, retry_task_async, repeat_task, repeat_task_async on TestClock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)

  // retry_task |> pipeline
  let attempts : Ref[Int32] = { val: 0, }
  let flaky : @Async.Task[String, String] = @Async.Task::make(() => {
    attempts.val = attempts.val + 1
    if attempts.val < 3 {
      @Concurrent.Exit::fail("temp")
    } else {
      @Concurrent.Exit::succeed("recovered")
    }
  })
  let retried = flaky
    |> @Schedule.retry_task(
      @Schedule.StepSchedule::spaced(@Concurrent.Duration::millis(100L)).both(
        @Schedule.StepSchedule::recurs(3),
      ),
      clock~,
    )
  let out_ref : Ref[@Concurrent.Exit[String, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => out_ref.val = Some(retried.run()))
    for _ in 0..<4 {
      @async.pause()
    }
    assert_eq(attempts.val, 1)
    ignore(tc.adjust(100L))
    for _ in 0..<4 {
      @async.pause()
    }
    assert_eq(attempts.val, 2)
    ignore(tc.adjust(100L))
    for _ in 0..<4 {
      @async.pause()
    }
  })
  assert_eq(out_ref.val, Some(@Concurrent.Exit::succeed("recovered")))
  assert_eq(tc.now_ms(), 200L)
  assert_eq(tc.pending_count(), 0)

  // Defects are NOT retried by retry_task
  let defect_runs : Ref[Int32] = { val: 0, }
  let defect_task : @Async.Task[Int32, String] = @Async.Task::make(() => {
    defect_runs.val = defect_runs.val + 1
    @Concurrent.Exit::die({ message: "boom", location: "test", })
  })
  let defect_res = (defect_task
  |> @Schedule.retry_task(@Schedule.StepSchedule::recurs(5), clock~)).run()
  assert_eq(defect_runs.val, 1)
  assert_true(defect_res.is_failure())

  // repeat_task |> pipeline
  let tc2 = @Concurrent.TestClock::new(start_ms=0L)
  let clock2 = @Async.AsyncClock::from_test_clock(tc2)
  let ticks : Ref[Int32] = { val: 0, }
  let polled : @Async.Task[Int32, String] = @Async.Task::sync(() => {
    ticks.val = ticks.val + 1
    ticks.val
  })
  let repeated = polled
    |> @Schedule.repeat_task(
      @Schedule.StepSchedule::spaced(@Concurrent.Duration::millis(50L)).both(
        @Schedule.StepSchedule::recurs(2),
      ),
      clock=clock2,
    )
  let rep_out : Ref[@Concurrent.Exit[(Int32, Int32), String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => rep_out.val = Some(repeated.run()))
    for _ in 0..<4 {
      @async.pause()
    }
    assert_eq(ticks.val, 1)
    ignore(tc2.adjust(50L))
    for _ in 0..<4 {
      @async.pause()
    }
    assert_eq(ticks.val, 2)
    ignore(tc2.adjust(50L))
    for _ in 0..<4 {
      @async.pause()
    }
  })
  assert_eq(rep_out.val, Some(@Concurrent.Exit::succeed((2, 2))))
  assert_eq(ticks.val, 3)
  assert_eq(tc2.now_ms(), 100L)
  assert_eq(tc2.pending_count(), 0)

  // retry_task_async & repeat_task_async |> pipeline
  let logged : Array[String] = []
  let a_attempts : Ref[Int32] = { val: 0, }
  let a_task : @Async.Task[Int32, String] = @Async.Task::make(() => {
    a_attempts.val = a_attempts.val + 1
    if a_attempts.val == 1 {
      @Concurrent.Exit::fail("e1")
    } else {
      @Concurrent.Exit::succeed(7)
    }
  })
  let a_out = (a_task
  |> @Schedule.retry_task_async(
    @Schedule.StepSchedule::recurs(2).tap_input_async(e => {
      @async.pause()
      logged.push(e)
    }),
    clock=clock2,
  )).run()
  assert_eq(a_out, @Concurrent.Exit::succeed(7))
  assert_eq(logged, ["e1"])

  let rep_logged : Array[Int32] = []
  let b_runs : Ref[Int32] = { val: 0, }
  let b_out : @Concurrent.Exit[Int32, String] = (@Async.Task::sync(() => {
    b_runs.val = b_runs.val + 1
    b_runs.val
  })
  |> @Schedule.repeat_task_async(
    @Schedule.StepSchedule::recurs(1).tap_input_async(v => {
      @async.pause()
      rep_logged.push(v)
    }),
    clock=clock2,
  )).run()
  assert_eq(b_out, @Concurrent.Exit::succeed(1))
  assert_eq(rep_logged, [1, 2])
}

///|
async test "atomically_scheduled: schedule exhaustion, early TxRef wakeup, and clean cancellation" {
  // 1. Schedule exhaustion on TxRef retry with virtual TestClock
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let cell : @Stm.TxRef[Int32] = @Stm.TxRef::new(0)
  let tries : Ref[Int32] = { val: 0, }
  let res1 : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      res1.val = Some(
        @Schedule.atomically_scheduled(
          @Schedule.StepSchedule::spaced(@Concurrent.Duration::millis(50L)).both(
            @Schedule.StepSchedule::recurs(2),
          ),
          tx => {
            tries.val = tries.val + 1
            let v = cell.get(tx)
            if v < 10 {
              tx.retry_tx()
              0
            } else {
              v
            }
          },
          clock~,
        ),
      )
    })
    for _ in 0..<6 {
      @async.pause()
    }
    assert_eq(tries.val, 1)
    assert_eq(tc.pending_count(), 1)
    assert_eq(cell.waiter_count(), 1)
    ignore(tc.adjust(50L))
    for _ in 0..<6 {
      @async.pause()
    }
    assert_eq(tries.val, 2)
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(50L))
    for _ in 0..<6 {
      @async.pause()
    }
  })
  assert_eq(tries.val, 3)
  assert_true(res1.val is Some(@Concurrent.Outcome::Failure(_)))
  assert_eq(tc.pending_count(), 0)
  assert_eq(cell.waiter_count(), 0)

  // 2. Early wakeup when another fiber commits to watched TxRef mid-backoff
  let tc2 = @Concurrent.TestClock::new(start_ms=0L)
  let clock2 = @Async.AsyncClock::from_test_clock(tc2)
  let ready : @Stm.TxRef[Int32] = @Stm.TxRef::new(0)
  let res2 : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      res2.val = Some(
        @Schedule.atomically_scheduled(
          @Schedule.StepSchedule::spaced(@Concurrent.Duration::seconds(60L)).both(
            @Schedule.StepSchedule::recurs(3),
          ),
          tx => {
            let v = ready.get(tx)
            if v == 0 {
              tx.retry_tx()
              0
            } else {
              v
            }
          },
          clock=clock2,
        ),
      )
    })
    for _ in 0..<6 {
      @async.pause()
    }
    assert_eq(tc2.pending_count(), 1)
    assert_eq(ready.waiter_count(), 1)
    // Commit new value without advancing TestClock at all!
    ignore(@Stm.run_tx(tx => ready.set(tx, 99)))
    for _ in 0..<6 {
      @async.pause()
    }
  })
  assert_eq(res2.val, Some(@Concurrent.Outcome::Success(99)))
  assert_eq(tc2.now_ms(), 0L)
  assert_eq(tc2.pending_count(), 0)
  assert_eq(ready.waiter_count(), 0)

  // 3. Cancellation mid-backoff cleans up BOTH TestClock and TxRef waiters
  let tc3 = @Concurrent.TestClock::new(start_ms=0L)
  let clock3 = @Async.AsyncClock::from_test_clock(tc3)
  let stuck : @Stm.TxRef[Int32] = @Stm.TxRef::new(0)
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      @Schedule.atomically_scheduled(
        @Schedule.StepSchedule::spaced(@Concurrent.Duration::seconds(30L)),
        tx => {
          let _ = stuck.get(tx)
          tx.retry_tx()
          0
        },
        clock=clock3,
      )
    })
    for _ in 0..<6 {
      @async.pause()
    }
    assert_eq(tc3.pending_count(), 1)
    assert_eq(stuck.waiter_count(), 1)
    task.cancel()
    let waited = task.wait() catch {
      _ =>
        @Concurrent.Outcome::Interrupted(
          @Concurrent.CancelReason::UserRequested("cancelled"),
        )
    }
    assert_true(waited.is_interrupted())
  })
  assert_eq(tc3.pending_count(), 0)
  assert_eq(stuck.waiter_count(), 0)

  // 4. Aborted transaction fails immediately without retrying
  let abort_runs : Ref[Int32] = { val: 0, }
  let abort_out = @Schedule.atomically_scheduled(
    @Schedule.StepSchedule::recurs(5),
    tx => {
      abort_runs.val = abort_runs.val + 1
      tx.abort_tx()
      0
    },
    clock=clock3,
  )
  assert_eq(abort_runs.val, 1)
  assert_eq(abort_out, @Concurrent.Outcome::Failure("stm transaction aborted"))
}

///|
test "StepSchedule::add_duration, from_durations, collect_all, recur_while, recur_until" {
  // add_duration with Duration and Int32
  let add_dur = @Schedule.StepSchedule::recurs(2)
    .add_duration(n => @Concurrent.Duration::millis((n + 1).to_int64() * 50L))
    .to_driver()
  assert_eq(add_dur.step(0L, ()), @Schedule.StepDecision::Continue(0, 50L))
  assert_eq(add_dur.step(50L, ()), @Schedule.StepDecision::Continue(1, 100L))
  assert_eq(add_dur.step(150L, ()), @Schedule.StepDecision::Done(2))

  // from_durations with ToDuration values
  let fd = @Schedule.StepSchedule::from_durations(
    [@Concurrent.Duration::millis(10L), @Concurrent.Duration::millis(25L)][:],
  ).to_driver()
  assert_eq(
    fd.step(0L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(10L), 10L),
  )
  assert_eq(
    fd.step(10L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(25L), 25L),
  )
  assert_eq(
    fd.step(35L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::zero()),
  )

  // collect_all returns isolated immutable snapshots per driver
  let col_sched = @Schedule.StepSchedule::from_delays([10L, 20L, 30L][:]).collect_all()
  let d1 = col_sched.to_driver()
  let d2 = col_sched.to_driver()
  let s1 = d1.step(0L, ())
  let s2 = d1.step(10L, ())
  assert_eq(s1, @Schedule.StepDecision::Continue([10L], 10L))
  assert_eq(s2, @Schedule.StepDecision::Continue([10L, 20L], 20L))
  assert_eq(d2.step(0L, ()), @Schedule.StepDecision::Continue([10L], 10L))
  assert_eq(
    d1.step(30L, ()),
    @Schedule.StepDecision::Continue([10L, 20L, 30L], 30L),
  )
  assert_eq(d1.step(60L, ()), @Schedule.StepDecision::Done([10L, 20L, 30L]))

  // recur_while & recur_until
  let rw = @Schedule.StepSchedule::recur_while(n => n < 3).to_driver()
  assert_eq(rw.step(0L, 1), @Schedule.StepDecision::Continue(1, 0L))
  assert_eq(rw.step(0L, 2), @Schedule.StepDecision::Continue(2, 0L))
  assert_eq(rw.step(0L, 3), @Schedule.StepDecision::Done(3))

  let ru = @Schedule.StepSchedule::recur_until(s => s == "stop").to_driver()
  assert_eq(ru.step(0L, "go"), @Schedule.StepDecision::Continue("go", 0L))
  assert_eq(ru.step(0L, "stop"), @Schedule.StepDecision::Done("stop"))
}

///|
async test "Schedule drivers accept clock? and retry_task_while/or_else + repeat_task_while/or_else" {
  // 1. retry / retry_while / retry_or_else / retry_times with virtual AsyncClock
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)
  let mut tries = 0
  let retry_res : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      retry_res.val = Some(
        @Schedule.retry(
          @Schedule.StepSchedule::spaced(100).both(
            @Schedule.StepSchedule::recurs(2),
          ),
          () => {
            tries = tries + 1
            if tries < 3 {
              @Concurrent.Outcome::Failure("transient")
            } else {
              @Concurrent.Outcome::Success(tries)
            }
          },
          clock=vclock,
        ),
      )
    })
    for _ in 0..<2 {
      while tc.pending_count() < 1 {
        @async.pause()
      }
      ignore(tc.adjust(100L))
    }
  })
  assert_eq(retry_res.val, Some(@Concurrent.Outcome::Success(3)))
  assert_eq(tc.now_ms(), 200L)

  // repeat with clock? + collect_all
  let mut seq = 0
  let rep_res : Ref[@Concurrent.Outcome[Array[Int32], String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      rep_res.val = Some(
        @Schedule.repeat(
          @Schedule.StepSchedule::spaced(50)
          .both(@Schedule.StepSchedule::recurs(2))
          .passthrough_of()
          .collect_all(),
          () => {
            seq = seq + 1
            @Concurrent.Outcome::Success(seq * 10)
          },
          clock=vclock,
        ),
      )
    })
    for _ in 0..<2 {
      while tc.pending_count() < 1 {
        @async.pause()
      }
      ignore(tc.adjust(50L))
    }
  })
  assert_eq(rep_res.val, Some(@Concurrent.Outcome::Success([10, 20])))
  assert_eq(tc.now_ms(), 300L)

  // retry_while, retry_or_else, retry_times, repeat_while, repeat_or_else with clock?
  let mut rw_n = 0
  let rw_out : @Concurrent.Outcome[Int32, String] = @Schedule.retry_while(
    @Schedule.StepSchedule::recurs(5),
    e => e == "retryable",
    () => {
      rw_n = rw_n + 1
      if rw_n == 1 {
        @Concurrent.Outcome::Failure("retryable")
      } else {
        @Concurrent.Outcome::Failure("fatal")
      }
    },
    clock=vclock,
  )
  assert_eq(rw_out, @Concurrent.Outcome::Failure("fatal"))
  assert_eq(rw_n, 2)

  let roe_out : @Concurrent.Outcome[String, Int32] = @Schedule.retry_or_else(
    @Schedule.StepSchedule::recurs(1),
    () => @Concurrent.Outcome::Failure("nope"),
    (err, last_out) => @Concurrent.Outcome::Success("\{err}:\{last_out}"),
    clock=vclock,
  )
  assert_eq(roe_out, @Concurrent.Outcome::Success("nope:1"))

  let mut rt_n = 0
  let rt_out : @Concurrent.Outcome[Int32, String] = @Schedule.retry_times(
    2,
    () => {
      rt_n = rt_n + 1
      if rt_n < 3 {
        @Concurrent.Outcome::Failure("err")
      } else {
        @Concurrent.Outcome::Success(9)
      }
    },
    clock=vclock,
  )
  assert_eq(rt_out, @Concurrent.Outcome::Success(9))

  let mut rep_w = 0
  let rep_w_out : @Concurrent.Outcome[Int32, String] = @Schedule.repeat_while(
    @Schedule.StepSchedule::forever(),
    v => v < 3,
    () => {
      rep_w = rep_w + 1
      @Concurrent.Outcome::Success(rep_w)
    },
    clock=vclock,
  )
  assert_eq(rep_w_out, @Concurrent.Outcome::Success(2))

  let mut rep_oe = 0
  let rep_oe_out : @Concurrent.Outcome[Int32, String] = @Schedule.repeat_or_else(
    @Schedule.StepSchedule::recurs(5),
    () => {
      rep_oe = rep_oe + 1
      if rep_oe == 2 {
        @Concurrent.Outcome::Failure("mid-fail")
      } else {
        @Concurrent.Outcome::Success(rep_oe)
      }
    },
    (_err, last_out) => {
      match last_out {
        Some(n) => @Concurrent.Outcome::Success(n + 100)
        None => @Concurrent.Outcome::Failure("no-prev")
      }
    },
    clock=vclock,
  )
  assert_eq(rep_oe_out, @Concurrent.Outcome::Success(100))

  // 2. Task helpers: retry_task_while, retry_task_or_else, repeat_task_while, repeat_task_or_else
  let mut tw_tries = 0
  let tw_task : @Async.Task[Int32, String] = @Async.Task::make(() => {
    tw_tries = tw_tries + 1
    if tw_tries == 1 {
      @Concurrent.Exit::fail("temp")
    } else {
      @Concurrent.Exit::fail("perm")
    }
  })
  let tw_ex = (tw_task
  |> @Schedule.retry_task_while(
    @Schedule.StepSchedule::recurs(5),
    e => e == "temp",
    clock=vclock,
  )).run()
  assert_eq(tw_ex, @Concurrent.Exit::fail("perm"))
  assert_eq(tw_tries, 2)

  let rtoe_ex : @Concurrent.Exit[String, Int32] = (@Async.Task::fail(
    "exhausted",
  )
  |> @Schedule.retry_task_or_else(
    @Schedule.StepSchedule::recurs(1),
    (err, last_out) => @Async.Task::succeed("\{err}#\{last_out}"),
    clock=vclock,
  )).run()
  assert_eq(rtoe_ex, @Concurrent.Exit::succeed("exhausted#1"))

  // retry_task_or_else propagates Defect without invoking fallback
  let defect : @Concurrent.Defect = { message: "crash", location: "test", }
  let fb_called : Ref[Bool] = { val: false, }
  let die_src : @Async.Task[String, String] = @Async.Task::die(defect)
  let die_rtoe : @Concurrent.Exit[String, Int32] = (die_src
  |> @Schedule.retry_task_or_else(
    @Schedule.StepSchedule::recurs(2),
    (_, _) => {
      fb_called.val = true
      @Async.Task::succeed("fallback")
    },
    clock=vclock,
  )).run()
  assert_eq(die_rtoe, @Concurrent.Exit::die(defect))
  assert_true(!fb_called.val)

  // repeat_task_while
  let mut rtw_n = 0
  let rtw_ex : @Concurrent.Exit[Int32, String] = (@Async.Task::make(() => {
    rtw_n = rtw_n + 1
    @Concurrent.Exit::succeed(rtw_n)
  })
  |> @Schedule.repeat_task_while(
    @Schedule.StepSchedule::forever(),
    v => v < 3,
    clock=vclock,
  )).run()
  assert_eq(rtw_ex, @Concurrent.Exit::succeed(2))

  // repeat_task_or_else passes Some(last_out) after prior success, None on first failure, and skips fallback on Defect
  let mut rpoe_n = 0
  let rpoe_ex : @Concurrent.Exit[Int32, Int32] = (@Async.Task::make(() => {
    rpoe_n = rpoe_n + 1
    if rpoe_n == 2 {
      @Concurrent.Exit::fail("err-2")
    } else {
      @Concurrent.Exit::succeed(rpoe_n)
    }
  })
  |> @Schedule.repeat_task_or_else(
    @Schedule.StepSchedule::recurs(5),
    (_err, last_out) => {
      match last_out {
        Some(n) => @Async.Task::succeed(n + 50)
        None => @Async.Task::fail(0)
      }
    },
    clock=vclock,
  )).run()
  assert_eq(rpoe_ex, @Concurrent.Exit::succeed(50))

  let first_fail : @Async.Task[Int32, String] = @Async.Task::fail("err-1")
  let rpoe_first : @Concurrent.Exit[Int32, Int32] = (first_fail
  |> @Schedule.repeat_task_or_else(
    @Schedule.StepSchedule::recurs(5),
    (_err, last_out) => {
      match last_out {
        None => @Async.Task::succeed(-1)
        Some(n) => @Async.Task::succeed(n)
      }
    },
    clock=vclock,
  )).run()
  assert_eq(rpoe_first, @Concurrent.Exit::succeed(-1))
}
