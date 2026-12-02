///|
fn parity_utc_ms(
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
test "Schedule parity: duration, unfold, identity, intersect/union variants, collect_while/until, reduce, tap, while_" {
  // duration recurs once after delay, then completes with Duration::zero()
  let dur_step = @Schedule.StepSchedule::duration(250L).to_step()
  assert_eq(
    dur_step(0L, ()),
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(250L), 250L),
  )
  assert_eq(
    dur_step(250L, ()),
    @Schedule.StepDecision::Done(@Concurrent.Duration::zero()),
  )

  // unfold maintains isolated state per driver
  let powers = @Schedule.StepSchedule::unfold(1, n => n * 2)
  let p1 = powers.to_step()
  let p2 = powers.to_step()
  assert_eq(p1(0L, ()), @Schedule.StepDecision::Continue(1, 0L))
  assert_eq(p1(0L, ()), @Schedule.StepDecision::Continue(2, 0L))
  assert_eq(p1(0L, ()), @Schedule.StepDecision::Continue(4, 0L))
  assert_eq(p2(0L, ()), @Schedule.StepDecision::Continue(1, 0L))

  // identity alias echoes inputs
  let id_step = @Schedule.StepSchedule::identity().to_step()
  assert_eq(id_step(0L, "alpha"), @Schedule.StepDecision::Continue("alpha", 0L))
  assert_eq(id_step(10L, "beta"), @Schedule.StepDecision::Continue("beta", 0L))

  // reduce alias of fold
  let sum_sched = @Schedule.StepSchedule::recurs(3).reduce(0, (acc, n) => {
    acc + n
  })
  let sum_step = sum_sched.to_step()
  assert_eq(sum_step(0L, ()), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(sum_step(0L, ()), @Schedule.StepDecision::Continue(1, 0L))
  assert_eq(sum_step(0L, ()), @Schedule.StepDecision::Continue(3, 0L))
  assert_eq(sum_step(0L, ()), @Schedule.StepDecision::Done(3))

  // collect_while and collect_until
  let cw = @Schedule.StepSchedule::unfold(1, n => n + 1)
    .collect_while(n => n <= 3)
    .to_step()
  assert_eq(cw(0L, ()), @Schedule.StepDecision::Continue([1], 0L))
  assert_eq(cw(0L, ()), @Schedule.StepDecision::Continue([1, 2], 0L))
  assert_eq(cw(0L, ()), @Schedule.StepDecision::Continue([1, 2, 3], 0L))
  assert_eq(cw(0L, ()), @Schedule.StepDecision::Done([1, 2, 3]))

  let cu = @Schedule.StepSchedule::unfold(10, n => n + 10)
    .collect_until(n => n == 30)
    .to_step()
  assert_eq(cu(0L, ()), @Schedule.StepDecision::Continue([10], 0L))
  assert_eq(cu(0L, ()), @Schedule.StepDecision::Continue([10, 20], 0L))
  assert_eq(cu(0L, ()), @Schedule.StepDecision::Done([10, 20]))

  // intersect / intersect_with / union / union_with
  let inter = @Schedule.StepSchedule::spaced(50L).intersect(
    @Schedule.StepSchedule::recurs(2),
  )
  let inter_s = inter.to_step()
  assert_eq(inter_s(0L, ()), @Schedule.StepDecision::Continue((0, 0), 50L))
  assert_eq(inter_s(50L, ()), @Schedule.StepDecision::Continue((1, 1), 50L))
  assert_eq(inter_s(100L, ()), @Schedule.StepDecision::Done((2, 2)))

  let inter_w = @Schedule.StepSchedule::spaced(40L)
    .intersect_with(@Schedule.StepSchedule::recurs(2), (a, b) => a + b)
    .to_step()
  assert_eq(inter_w(0L, ()), @Schedule.StepDecision::Continue(0, 40L))
  assert_eq(inter_w(40L, ()), @Schedule.StepDecision::Continue(2, 40L))
  assert_eq(inter_w(80L, ()), @Schedule.StepDecision::Done(4))

  let uni = @Schedule.StepSchedule::recurs(1)
    .modify_delay((_, _) => 100L)
    .union(@Schedule.StepSchedule::recurs(2).modify_delay((_, _) => 30L))
    .to_step()
  assert_eq(
    uni(0L, ()),
    @Schedule.StepDecision::Continue((Some(0), Some(0)), 30L),
  )
  assert_eq(
    uni(30L, ()),
    @Schedule.StepDecision::Continue((None, Some(1)), 30L),
  )
  assert_eq(uni(60L, ()), @Schedule.StepDecision::Done((None, Some(2))))

  let uni_w = @Schedule.StepSchedule::recurs(1)
    .union_with(@Schedule.StepSchedule::recurs(2), (l, r) => {
      (l is Some(_), r is Some(_))
    })
    .to_step()
  assert_eq(uni_w(0L, ()), @Schedule.StepDecision::Continue((true, true), 0L))
  assert_eq(uni_w(0L, ()), @Schedule.StepDecision::Continue((false, true), 0L))
  assert_eq(uni_w(0L, ()), @Schedule.StepDecision::Done((false, true)))

  // tap & while_ with StepMetadata
  let tapped : Array[(String, Int32, Int32, Int64, Int64)] = []
  let monitored = @Schedule.StepSchedule::spaced(25L)
    .while_((inp, out, meta) => {
      inp != "stop" && out < 3 && meta.elapsed_ms < 60L
    })
    .tap((inp, out, meta) => {
      tapped.push(
        (inp, out, meta.attempt, meta.elapsed_ms, meta.previous_delay_ms),
      )
    })
  let m_step = monitored.to_step()
  assert_eq(m_step(100L, "go"), @Schedule.StepDecision::Continue(0, 25L))
  assert_eq(m_step(125L, "go"), @Schedule.StepDecision::Continue(1, 25L))
  assert_eq(m_step(160L, "go"), @Schedule.StepDecision::Done(2))
  assert_eq(tapped, [
    ("go", 0, 1, 0L, 0L),
    ("go", 1, 2, 25L, 25L),
    ("go", 2, 3, 60L, 25L),
  ])

  // to_step_with_metadata with fake clock
  let fake_clock = @Concurrent.Clock::fake(start_ms=1000L)
  let step_meta = @Schedule.StepSchedule::spaced(40L)
    .intersect(@Schedule.StepSchedule::recurs(2))
    .delays()
    .to_step_with_metadata(clock=fake_clock)
  let (d1, m1) = step_meta("a")
  assert_eq(
    d1,
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(40L), 40L),
  )
  assert_eq(m1, {
    attempt: 1,
    elapsed_ms: 0L,
    previous_delay_ms: 0L,
    start_ms: 1000L,
    now_ms: 1000L,
    elapsed_since_previous_ms: 0L,
    delay_ms: 40L,
  })
  fake_clock.advance_ms(40L)
  let (d2, m2) = step_meta("b")
  assert_eq(
    d2,
    @Schedule.StepDecision::Continue(@Concurrent.Duration::millis(40L), 40L),
  )
  assert_eq(m2, {
    attempt: 2,
    elapsed_ms: 40L,
    previous_delay_ms: 40L,
    start_ms: 1000L,
    now_ms: 1040L,
    elapsed_since_previous_ms: 40L,
    delay_ms: 40L,
  })
  fake_clock.advance_ms(40L)
  let (d3, m3) = step_meta("c")
  assert_eq(d3, @Schedule.StepDecision::Done(@Concurrent.Duration::zero()))
  assert_eq(m3, {
    attempt: 3,
    elapsed_ms: 80L,
    previous_delay_ms: 40L,
    start_ms: 1000L,
    now_ms: 1080L,
    elapsed_since_previous_ms: 40L,
    delay_ms: 0L,
  })
}

///|
async test "Schedule TestClock retries with deterministic jitter, to_step_with_sleep, and AsyncSchedule::to_step" {
  // Deterministic jittered exponential retry driven purely by TestClock (0 wall-clock sleep)
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let rng = @Concurrent.SimRng::new(42UL)
  let sched = @Schedule.StepSchedule::exponential(100L)
    .jittered(min_ratio=0.5, max_ratio=1.5, rng~)
    .intersect(@Schedule.StepSchedule::recurs(3))
  // Preview exact deterministic jitter delays with an identically seeded RNG
  let expected_delays = @Schedule.StepSchedule::exponential(100L)
    .jittered(min_ratio=0.5, max_ratio=1.5, rng=@Concurrent.SimRng::new(42UL))
    .intersect(@Schedule.StepSchedule::recurs(3))
    .delays_preview(["e", "e", "e", "e"][:])
  assert_eq(expected_delays.length(), 3)
  assert_true(expected_delays[0] >= 50L && expected_delays[0] <= 150L)
  assert_true(expected_delays[1] >= 100L && expected_delays[1] <= 300L)
  assert_true(expected_delays[2] >= 200L && expected_delays[2] <= 600L)

  let attempts : Ref[Int32] = { val: 0, }
  let retry_out : Ref[@Concurrent.Outcome[String, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      retry_out.val = Some(
        @Schedule.retry(
          sched,
          () => {
            attempts.val = attempts.val + 1
            if attempts.val < 4 {
              @Concurrent.Outcome::Failure("transient")
            } else {
              @Concurrent.Outcome::Success("ok")
            }
          },
          now_ms=() => tc.now_ms(),
          sleep_ms=ms => @Schedule.sleep_on_test_clock(tc, ms),
        ),
      )
    })
    @async.pause()
    assert_eq(attempts.val, 1)
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(expected_delays[0]))
    @async.pause()
    assert_eq(attempts.val, 2)
    ignore(tc.adjust(expected_delays[1]))
    @async.pause()
    assert_eq(attempts.val, 3)
    ignore(tc.adjust(expected_delays[2]))
    @async.pause()
  })
  assert_eq(retry_out.val, Some(@Concurrent.Outcome::Success("ok")))
  assert_eq(tc.pending_count(), 0)
  assert_eq(
    tc.now_ms(),
    expected_delays[0] + expected_delays[1] + expected_delays[2],
  )

  // to_step_with_sleep on TestClock
  let tc2 = @Concurrent.TestClock::new(start_ms=0L)
  let step_sleep = @Schedule.StepSchedule::fixed(100L)
    .intersect(@Schedule.StepSchedule::recurs(2))
    .to_step_with_sleep(now_ms=() => tc2.now_ms(), sleep_ms=ms => {
      @Schedule.sleep_on_test_clock(tc2, ms)
    })
  let seen : Array[@Schedule.StepDecision[(Int32, Int32)]] = []
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      seen.push(step_sleep(()))
      seen.push(step_sleep(()))
      seen.push(step_sleep(()))
    })
    @async.pause()
    assert_eq(tc2.pending_count(), 1)
    ignore(tc2.adjust(100L))
    @async.pause()
    assert_eq(tc2.pending_count(), 1)
    ignore(tc2.adjust(100L))
    @async.pause()
  })
  assert_eq(seen, [
    @Schedule.StepDecision::Continue((0, 0), 100L),
    @Schedule.StepDecision::Continue((1, 1), 100L),
    @Schedule.StepDecision::Done((2, 2)),
  ])
  assert_eq(tc2.now_ms(), 200L)

  // AsyncSchedule::to_step manual async stepping
  let tapped_async : Array[Int32] = []
  let async_step = @Schedule.StepSchedule::recurs(2)
    .tap_output_async(n => tapped_async.push(n))
    .to_step()
  assert_eq(async_step(0L, ()), @Schedule.StepDecision::Continue(0, 0L))
  assert_eq(async_step(0L, ()), @Schedule.StepDecision::Continue(1, 0L))
  assert_eq(async_step(0L, ()), @Schedule.StepDecision::Done(2))
  assert_eq(tapped_async, [0, 1])
}

///|
async test "Schedule cancellation during TestClock sleep unwinds immediately with 0 leaked waiters" {
  // 1. retry cancelled during TestClock sleep
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let retry_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      retry_out.val = Some(
        @Schedule.retry(
          @Schedule.StepSchedule::spaced(30_000L),
          () => @Concurrent.Outcome::Failure("down"),
          now_ms=() => tc.now_ms(),
          sleep_ms=ms => @Schedule.sleep_on_test_clock(tc, ms),
        ),
      )
    })
    @async.pause()
    assert_eq(tc.pending_count(), 1)
    task.cancel()
    let _ : Unit = task.wait() catch { _ => () }
  })
  assert_eq(tc.pending_count(), 0)
  assert_true(retry_out.val is Some(@Concurrent.Outcome::Interrupted(_)))

  // 2. to_step_with_sleep cancelled during TestClock sleep returns Done cleanly
  let tc2 = @Concurrent.TestClock::new(start_ms=0L)
  let step_fn = @Schedule.StepSchedule::spaced(15_000L).to_step_with_sleep(
    now_ms=() => tc2.now_ms(),
    sleep_ms=ms => @Schedule.sleep_on_test_clock(tc2, ms),
  )
  let step_res : Ref[@Schedule.StepDecision[Int32]?] = { val: None, }
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      step_res.val = Some(step_fn(()))
    })
    @async.pause()
    assert_eq(tc2.pending_count(), 1)
    task.cancel()
    let _ : Unit = task.wait() catch { _ => () }
  })
  assert_eq(tc2.pending_count(), 0)
  assert_eq(step_res.val, Some(@Schedule.StepDecision::Done(0)))
}

///|
async test "Cron parity: make, parse_unsafe, next/prev aliases, match_date/match_epoch_ms, equals, and from_cron with TestClock" {
  // Cron::make matches Cron::parse and Cron::equals
  let made = @Schedule.Cron::make(
    minutes=[0, 30][:],
    hours=[9][:],
    weekdays=[1, 2, 3, 4, 5][:],
  )
  let parsed = @Schedule.Cron::parse_unsafe("0,30 9 * * 1-5")
  assert_true(made.equals(parsed))
  assert_false(made.has_seconds())

  // Sunday normalization (7 -> 0) and equality
  let sun7 = @Schedule.Cron::make(minutes=[0][:], hours=[0][:], weekdays=[7][:])
  let sun0 = @Schedule.Cron::parse_unsafe("0 0 * * 0")
  assert_true(sun7.equals(sun0))

  // 6-field explicit seconds via Cron::make
  let sec_cron = @Schedule.Cron::make(
    seconds=[15, 45][:],
    minutes=[0][:],
    hours=[12][:],
  )
  assert_true(sec_cron.has_seconds())
  assert_true(sec_cron.equals(@Schedule.Cron::parse_unsafe("15,45 0 12 * * *")))

  // Out-of-range validation in Cron::make
  let mut caught_oob = false
  let _ : @Schedule.Cron? = Some(@Schedule.Cron::make(hours=[24][:])) catch {
    @Schedule.CronParseError::OutOfRange("hour", 24, 0, 23) => {
      caught_oob = true
      None
    }
    _ => None
  }
  assert_true(caught_oob)

  // day_and_weekday AND vs OR semantics when both days and weekdays are restricted
  let or_cron = @Schedule.Cron::make(
    minutes=[0][:],
    hours=[0][:],
    days=[15][:],
    weekdays=[1][:],
    day_and_weekday=false,
  )
  let and_cron = @Schedule.Cron::make(
    minutes=[0][:],
    hours=[0][:],
    days=[15][:],
    weekdays=[1][:],
    day_and_weekday=true,
  )
  // 2024-01-15 is a Monday (matches both); 2024-01-08 is a Monday (day=8, matches OR only)
  assert_true(or_cron.match_date(year=2024, month=1, day=15))
  assert_true(and_cron.match_date(year=2024, month=1, day=15))
  assert_true(or_cron.match_date(year=2024, month=1, day=8))
  assert_false(and_cron.match_date(year=2024, month=1, day=8))
  // Invalid calendar date returns false
  assert_false(or_cron.match_date(year=2024, month=2, day=30))
  // Leap year Feb 29
  let leap = @Schedule.Cron::make(
    minutes=[0][:],
    hours=[0][:],
    days=[29][:],
    months=[2][:],
  )
  assert_true(leap.match_date(year=2024, month=2, day=29))
  assert_false(leap.match_date(year=2023, month=2, day=29))

  // match_, match_epoch_ms, next, prev, sequence
  let base_ms = parity_utc_ms(2024, 1, 15, 9, 0, 0)
  assert_true(made.match_(base_ms))
  assert_true(made.match_epoch_ms(base_ms))
  assert_eq(made.next(base_ms), Some(parity_utc_ms(2024, 1, 15, 9, 30, 0)))
  assert_eq(made.prev(base_ms), Some(parity_utc_ms(2024, 1, 12, 9, 30, 0)))
  let seq = made.sequence(base_ms, 2)
  assert_eq(seq, [
    parity_utc_ms(2024, 1, 15, 9, 30, 0),
    parity_utc_ms(2024, 1, 16, 9, 0, 0),
  ])

  // Timezone offset equality & match_date shift (+120 minutes = UTC+2)
  let tz_cron = @Schedule.Cron::make(
    minutes=[0][:],
    hours=[9][:],
    tz_offset_minutes=120,
  )
  assert_false(
    tz_cron.equals(@Schedule.Cron::make(minutes=[0][:], hours=[9][:])),
  )
  // 07:00 UTC == 09:00 UTC+2
  assert_true(tz_cron.match_date(year=2024, month=6, day=1, hour=7, minute=0))
  assert_false(tz_cron.match_date(year=2024, month=6, day=1, hour=9, minute=0))

  // StepSchedule::from_cron driven on TestClock
  let every_min = @Schedule.Cron::parse_unsafe("* * * * *")
  let tc = @Concurrent.TestClock::new(
    start_ms=parity_utc_ms(2024, 1, 1, 0, 0, 0),
  )
  let runs : Ref[Int32] = { val: 0, }
  let rep_out : Ref[@Concurrent.Outcome[(Int64, Int32), String]?] = {
    val: None,
  }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      rep_out.val = Some(
        @Schedule.repeat(
          @Schedule.StepSchedule::from_cron(every_min).intersect(
            @Schedule.StepSchedule::recurs(2),
          ),
          () => {
            runs.val = runs.val + 1
            @Concurrent.Outcome::Success(runs.val)
          },
          now_ms=() => tc.now_ms(),
          sleep_ms=ms => @Schedule.sleep_on_test_clock(tc, ms),
        ),
      )
    })
    @async.pause()
    assert_eq(runs.val, 1)
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(60_000L))
    @async.pause()
    assert_eq(runs.val, 2)
    ignore(tc.adjust(60_000L))
    @async.pause()
  })
  assert_eq(runs.val, 3)
  assert_eq(tc.pending_count(), 0)
  assert_true(rep_out.val is Some(@Concurrent.Outcome::Success(_)))
}
