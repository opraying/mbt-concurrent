///|
fn deep_utc_ms(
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
fn deep_berlin_tz() -> @Data.TimeZone {
  // Europe/Berlin 2024 DST transitions:
  // - Spring forward: 2024-03-31T01:00:00Z (+01:00 -> +02:00, skips 02:00..02:59)
  // - Fall back:      2024-10-27T01:00:00Z (+02:00 -> +01:00, repeats 02:00..02:59)
  @Data.TimeZone::from_transitions(
    "Europe/Berlin",
    initial_offset=3_600_000L,
    [
      (deep_utc_ms(2024, 3, 31, 1, 0, 0), 7_200_000L),
      (deep_utc_ms(2024, 10, 27, 1, 0, 0), 3_600_000L),
    ][:],
  )
}

///|
fn deep_casey_tz() -> @Data.TimeZone {
  // Antarctica/Casey 2023-03-08T16:00:00Z: +11:00 -> +08:00 (3-hour fold 00:00..02:59)
  @Data.TimeZone::from_transitions(
    "Antarctica/Casey",
    initial_offset=39_600_000L,
    [(deep_utc_ms(2023, 3, 8, 16, 0, 0), 28_800_000L)][:],
  )
}

///|
test "Schedule fixed: exact-boundary step matches Effect (strict running-behind) and overrun cadence" {
  // Effect v4 `Schedule.fixed`: runningBehind = now > lastRun + window (strict), else
  // delay = window - ((now - start) % window). A step at exactly lastRun + window is NOT
  // behind; (now - start) is a whole number of windows so it waits a full window.
  let driver = @Schedule.StepSchedule::fixed(1000L).to_driver()
  assert_eq(driver.step(0L, ()), @Schedule.StepDecision::Continue(0, 1000L))
  // lastRun = 1000; t=2000 == lastRun + window -> not behind -> waits 1000ms (lastRun = 3000)
  assert_eq(driver.step(2000L, ()), @Schedule.StepDecision::Continue(1, 1000L))
  // t=4000 == lastRun + window again -> not behind -> waits 1000ms (lastRun = 5000)
  assert_eq(driver.step(4000L, ()), @Schedule.StepDecision::Continue(2, 1000L))
  // t=6001 > 5000 + 1000 -> behind -> 0ms (lastRun = 6001)
  assert_eq(driver.step(6001L, ()), @Schedule.StepDecision::Continue(3, 0L))
  // t=6400 -> not behind -> waits until the 7000 boundary (600ms)
  assert_eq(driver.step(6400L, ()), @Schedule.StepDecision::Continue(4, 600L))
  // Action overrunning 1500ms continuously (Effect v4 Schedule.test.ts fixed overrun test)
  let overrun = @Schedule.StepSchedule::fixed(1000L).to_driver()
  assert_eq(overrun.step(0L, ()), @Schedule.StepDecision::Continue(0, 1000L))
  assert_eq(overrun.step(2500L, ()), @Schedule.StepDecision::Continue(1, 0L))
  assert_eq(overrun.step(4000L, ()), @Schedule.StepDecision::Continue(2, 0L))
  assert_eq(overrun.step(5500L, ()), @Schedule.StepDecision::Continue(3, 0L))
}

///|
test "Effect v4 Schedule: windowed aligns to nearest window boundary when action is slow" {
  let driver = @Schedule.StepSchedule::windowed(1000L).to_driver()
  // Start t=0 -> 1000ms
  assert_eq(driver.step(0L, ()), @Schedule.StepDecision::Continue(0, 1000L))
  // Action takes 1500ms -> finishes at t=2500 -> next window boundary at 3000 -> 500ms
  assert_eq(driver.step(2500L, ()), @Schedule.StepDecision::Continue(1, 500L))
  // Next action runs at t=3000, takes 1500ms -> finishes at t=4500 -> 500ms
  assert_eq(driver.step(4500L, ()), @Schedule.StepDecision::Continue(2, 500L))
  // Constant delays when clock doesn't advance
  let constant = @Schedule.StepSchedule::windowed(1000L).to_driver()
  for i in 0..<5 {
    assert_eq(
      constant.step(500L, ()),
      @Schedule.StepDecision::Continue(i, 1000L),
    )
  }
}

///|
test "Effect v4 Schedule: tap and modify_delay_with_metadata expose full StepMetadata" {
  let observed : Array[@Schedule.StepMetadata] = []
  let sched = @Schedule.StepSchedule::spaced(250L)
    .tap((_inp : String, _out, meta) => observed.push(meta))
    .modify_delay_with_metadata((_inp, _out, meta) => {
      meta.delay_ms + meta.elapsed_since_previous_ms
    })
  let step = sched.to_step()
  assert_eq(step(1000L, "a"), @Schedule.StepDecision::Continue(0, 250L))
  assert_eq(step(1250L, "b"), @Schedule.StepDecision::Continue(1, 500L))
  assert_eq(step(1850L, "c"), @Schedule.StepDecision::Continue(2, 850L))
  assert_eq(observed, [
    {
      attempt: 1,
      elapsed_ms: 0L,
      previous_delay_ms: 0L,
      start_ms: 1000L,
      now_ms: 1000L,
      elapsed_since_previous_ms: 0L,
      delay_ms: 250L,
    },
    {
      attempt: 2,
      elapsed_ms: 250L,
      previous_delay_ms: 250L,
      start_ms: 1000L,
      now_ms: 1250L,
      elapsed_since_previous_ms: 250L,
      delay_ms: 250L,
    },
    {
      attempt: 3,
      elapsed_ms: 850L,
      previous_delay_ms: 250L,
      start_ms: 1000L,
      now_ms: 1850L,
      elapsed_since_previous_ms: 600L,
      delay_ms: 250L,
    },
  ])
}

///|
test "Effect v4 Schedule: while_ receives enriched StepMetadata including delay_ms" {
  let seen_delays : Array[Int64] = []
  let sched = @Schedule.StepSchedule::exponential(100L).while_((
    _inp : Unit,
    _out,
    meta,
  ) => {
    seen_delays.push(meta.delay_ms)
    meta.delay_ms <= 200L && meta.elapsed_since_previous_ms <= 200L
  })
  let step = sched.to_step()
  assert_eq(step(0L, ()), @Schedule.StepDecision::Continue(100L, 100L))
  assert_eq(step(100L, ()), @Schedule.StepDecision::Continue(200L, 200L))
  assert_eq(step(300L, ()), @Schedule.StepDecision::Done(400L))
  assert_eq(seen_delays, [100L, 200L, 400L])
}

///|
async test "Effect v4 Schedule: retry and retry_or_else preserve CleanupFailures across attempts" {
  let cf1 : @Concurrent.CleanupFailure = {
    resource: "attempt-1",
    message: "close failed 1",
    timed_out: false,
  }
  let cf2 : @Concurrent.CleanupFailure = {
    resource: "attempt-2",
    message: "close failed 2",
    timed_out: false,
  }
  let cf3 : @Concurrent.CleanupFailure = {
    resource: "fallback",
    message: "fallback close failed",
    timed_out: false,
  }

  // retry accumulates cleanup failures across multiple failed attempts even when last attempt has none
  let mut n = 0
  let r1 : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::recurs(2),
    () => {
      n = n + 1
      match n {
        1 => @Concurrent.Outcome::FailureWithCleanup("e1", [cf1])
        2 => @Concurrent.Outcome::FailureWithCleanup("e2", [cf2])
        _ => @Concurrent.Outcome::Failure("e3")
      }
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(r1, @Concurrent.Outcome::FailureWithCleanup("e3", [cf1, cf2]))

  // retry_or_else preserves accumulated cleanup failures when fallback fails
  let mut m = 0
  let r2 : @Concurrent.Outcome[Int32, String] = @Schedule.retry_or_else(
    @Schedule.StepSchedule::recurs(1),
    () => {
      m = m + 1
      if m == 1 {
        @Concurrent.Outcome::FailureWithCleanup("e1", [cf1])
      } else {
        @Concurrent.Outcome::FailureWithCleanup("e2", [cf2])
      }
    },
    (last_err, _out) => {
      @Concurrent.Outcome::FailureWithCleanup("fb:" + last_err, [cf3])
    },
    now_ms=() => 0L,
    sleep_ms=_ => true,
  )
  assert_eq(
    r2,
    @Concurrent.Outcome::FailureWithCleanup("fb:e2", [cf1, cf2, cf3]),
  )

  // retry cancelled during backoff preserves prior attempt's cleanup failures
  let r3 : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::spaced(50L),
    () => @Concurrent.Outcome::FailureWithCleanup("boom", [cf1]),
    now_ms=() => 0L,
    sleep_ms=_ => false,
  )
  assert_true(r3.is_interrupted())
  assert_eq(r3.cleanup_failures(), [cf1])
}

///|
test "Effect v4 Cron: format compacts stepped sub-ranges and supports include_seconds" {
  assert_eq(
    @Schedule.Cron::parse_unsafe("23 0-20/2 * * 0", tz=deep_berlin_tz()).format(),
    "23 0-20/2 * * 0",
  )
  assert_eq(
    @Schedule.Cron::parse_unsafe("23 0-20/2 * * 0").format(include_seconds=true),
    "0 23 0-20/2 * * 0",
  )
  assert_eq(
    @Schedule.Cron::make(minutes=[0, 1, 2, 10, 20, 30][:]).format(),
    "0-2,10-30/10 * * * *",
  )
  assert_eq(
    @Schedule.Cron::make(minutes=[1, 5, 11][:]).format(),
    "1,5,11 * * * *",
  )
  assert_eq(
    @Schedule.Cron::make(seconds=[15, 30][:]).format(),
    "15,30 * * * * *",
  )
}

///|
test "Effect v4 Cron: equals distinguishes TimeZone presence and identity" {
  let plain = @Schedule.Cron::parse_unsafe("23 0-20/2 * * 0")
  let utc1 = @Schedule.Cron::parse_unsafe(
    "23 0-20/2 * * 0",
    tz=@Data.TimeZone::utc(),
  )
  let utc2 = @Schedule.Cron::parse_unsafe(
    "23 0-20/2 * * 0",
    tz=@Data.TimeZone::utc(),
  )
  let berlin = @Schedule.Cron::parse_unsafe(
    "23 0-20/2 * * 0",
    tz=deep_berlin_tz(),
  )
  assert_true(plain.time_zone() is None)
  assert_true(utc1.time_zone() == Some(@Data.TimeZone::utc()))
  assert_true(utc1.equals(utc2))
  assert_false(plain.equals(utc1))
  assert_false(utc1.equals(berlin))
}

///|
test "Effect v4 Cron: DST spring-forward skips non-existent gap hour" {
  let berlin = deep_berlin_tz()
  let cron = @Schedule.Cron::parse_unsafe("30 * * * *", tz=berlin)
  // 2024-03-31T00:00:00+01:00 == 2024-03-30T23:00:00Z
  let start = deep_utc_ms(2024, 3, 30, 23, 0, 0)
  let seq = cron.sequence(start, 4)
  assert_eq(seq, [
    deep_utc_ms(2024, 3, 30, 23, 30, 0), // 00:30+01:00
    deep_utc_ms(2024, 3, 31, 0, 30, 0), // 01:30+01:00
    deep_utc_ms(2024, 3, 31, 1, 30, 0), // 03:30+02:00 (02:30 skipped!)
    deep_utc_ms(2024, 3, 31, 2, 30, 0), // 04:30+02:00
  ])
  // Also verify 03:00 exact post-gap minute is NOT skipped when cron targets minute 0
  let hourly = @Schedule.Cron::parse_unsafe("0 * * * *", tz=berlin)
  assert_eq(
    hourly.next_ms(deep_utc_ms(2024, 3, 31, 0, 0, 0)), // 01:00+01:00
    Some(deep_utc_ms(2024, 3, 31, 1, 0, 0)), // 03:00+02:00
  )
}

///|
test "Effect v4 Cron: DST fall-back fires ambiguous fold hour once (first occurrence)" {
  let berlin = deep_berlin_tz()
  let cron = @Schedule.Cron::parse_unsafe("30 * * * *", tz=berlin)
  // 2024-10-27T00:00:00+02:00 == 2024-10-26T22:00:00Z
  let start = deep_utc_ms(2024, 10, 26, 22, 0, 0)
  let seq = cron.sequence(start, 5)
  assert_eq(seq, [
    deep_utc_ms(2024, 10, 26, 22, 30, 0), // 00:30+02:00
    deep_utc_ms(2024, 10, 26, 23, 30, 0), // 01:30+02:00
    deep_utc_ms(2024, 10, 27, 0, 30, 0), // 02:30+02:00 (1st occurrence)
    deep_utc_ms(2024, 10, 27, 2, 30, 0), // 03:30+01:00 (2nd 02:30 skipped!)
    deep_utc_ms(2024, 10, 27, 3, 30, 0), // 04:30+01:00
  ])
}

///|
test "Effect v4 Cron: next skips repeated hour when starting inside second DST fold hour" {
  let berlin = deep_berlin_tz()
  let cron = @Schedule.Cron::parse_unsafe("30 * * * *", tz=berlin)
  // 2024-10-27T02:15:00+01:00 == 2024-10-27T01:15:00Z
  let in_second_fold = deep_utc_ms(2024, 10, 27, 1, 15, 0)
  assert_eq(
    cron.next_ms(in_second_fold),
    Some(deep_utc_ms(2024, 10, 27, 2, 30, 0)), // 03:30+01:00
  )
}

///|
test "Effect v4 Cron: next skips three-hour DST fold in Antarctica/Casey" {
  let casey = deep_casey_tz()
  let cron = @Schedule.Cron::parse_unsafe("* * * * * *", tz=casey)
  // 2023-03-09T00:00:00+08:00 == 2023-03-08T16:00:00Z
  let start = deep_utc_ms(2023, 3, 8, 16, 0, 0)
  // Must jump directly to 2023-03-09T03:00:00+08:00 == 2023-03-08T19:00:00Z
  assert_eq(cron.next_ms(start), Some(deep_utc_ms(2023, 3, 8, 19, 0, 0)))
}

///|
test "Effect v4 Cron: prev chooses preferred first occurrence in DST fall-back and skips spring-forward gap" {
  let berlin = deep_berlin_tz()
  // Fall-back: 0 30 2 * * * before 03:30+01:00 (02:30Z) -> 02:30+02:00 (00:30Z)
  let cron_230 = @Schedule.Cron::parse_unsafe("0 30 2 * * *", tz=berlin)
  assert_eq(
    cron_230.prev_ms(deep_utc_ms(2024, 10, 27, 2, 30, 0)),
    Some(deep_utc_ms(2024, 10, 27, 0, 30, 0)),
  )
  // Starting inside second fold hour (02:15+01:00 == 01:15Z) still finds 02:30+02:00 (00:30Z)
  assert_eq(
    cron_230.prev_ms(deep_utc_ms(2024, 10, 27, 1, 15, 0)),
    Some(deep_utc_ms(2024, 10, 27, 0, 30, 0)),
  )
  // Spring-forward: 30 * * * * before 03:30+02:00 (01:30Z) -> skips missing 02:30 -> 01:30+01:00 (00:30Z)
  let every_half = @Schedule.Cron::parse_unsafe("30 * * * *", tz=berlin)
  assert_eq(
    every_half.prev_ms(deep_utc_ms(2024, 3, 31, 1, 30, 0)),
    Some(deep_utc_ms(2024, 3, 31, 0, 30, 0)),
  )
}

///|
test "Effect v4 Cron: fixed Offset TimeZone works identically in match, next, and prev" {
  let plus2 = @Data.TimeZone::make_offset(2L * 3_600_000L)
  let cron = @Schedule.Cron::parse_unsafe("0 0 10 * * *", tz=plus2)
  assert_eq(cron.tz_offset_minutes(), 120)
  // 2024-05-01T07:00:00Z is 09:00+02:00 -> prev 10:00+02:00 is 2024-04-30T08:00:00Z
  assert_eq(
    cron.prev_ms(deep_utc_ms(2024, 5, 1, 7, 0, 0)),
    Some(deep_utc_ms(2024, 4, 30, 8, 0, 0)),
  )
  assert_true(cron.matches_utc_ms(deep_utc_ms(2024, 4, 30, 8, 0, 0)))
  assert_eq(
    cron.next_ms(deep_utc_ms(2024, 5, 1, 7, 0, 0)),
    Some(deep_utc_ms(2024, 5, 1, 8, 0, 0)),
  )
}
