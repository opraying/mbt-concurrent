///|
/// Regression and edge-case tests for Schedule (deep core audit): exponential growth at very
/// high attempt counts, `delays_preview` with negative start times, jitter bounds across
/// seeds, and zero-delay repeat/retry loops that must yield to timers.
test "exponential stays O(1) per step and constant for factor 1.0 over many attempts" {
  // Regression: each step recomputed factor^attempt with an O(attempt) loop, so a long
  // running schedule became quadratic.
  let flat = @Schedule.StepSchedule::exponential(10L, factor=1.0).to_driver()
  for _ in 0..<20_000 {
    guard flat.step(0L, ()) is Continue(_, d) else { fail("expected Continue") }
    assert_eq(d, 10L)
  }
  let capped = @Schedule.StepSchedule::exponential(
    10L,
    factor=2.0,
    max_ms=1000L,
  ).to_driver()
  let last : Ref[Int64] = { val: 0L, }
  for _ in 0..<20_000 {
    guard capped.step(0L, ()) is Continue(_, d) else {
      fail("expected Continue")
    }
    assert_true(d >= last.val && d <= 1000L)
    last.val = d
  }
  assert_eq(last.val, 1000L)
  // Uncapped growth saturates instead of wrapping negative.
  let uncapped = @Schedule.StepSchedule::exponential(1L, factor=3.0).to_driver()
  for _ in 0..<500 {
    guard uncapped.step(0L, ()) is Continue(_, d) else {
      fail("expected Continue")
    }
    assert_true(d >= 0L)
  }
  // A zero base stays zero at every attempt (0 * inf must not become NaN/cap).
  let zero = @Schedule.StepSchedule::exponential(0L, factor=2.0, max_ms=50L).to_driver()
  for _ in 0..<100 {
    guard zero.step(0L, ()) is Continue(_, d) else { fail("expected Continue") }
    assert_eq(d, 0L)
  }
}

///|
test "delays_preview works for negative and extreme start times" {
  let sched : @Schedule.StepSchedule[Int64, Unit] = @Schedule.StepSchedule::exponential(
    100L,
  )
  let inputs = [(), (), ()]
  let expected = [100L, 200L, 400L]
  assert_eq(sched.delays_preview(inputs[:]), expected)
  // Regression: `max - now` overflowed for negative `now`, so every delay was treated as
  // an overflow.
  assert_eq(sched.delays_preview(inputs[:], start_ms=-5L), expected)
  assert_eq(
    sched.delays_preview(inputs[:], start_ms=-9_000_000_000_000_000_000L),
    expected,
  )
  assert_eq(
    sched.delays_preview(inputs[:], start_ms=1_700_000_000_000L),
    expected,
  )
  assert_eq(sched.delays_preview(inputs[:], max_steps=0), [])
}

///|
test "jittered delays stay inside the configured ratio for many seeds" {
  for seed in 0UL..<200UL {
    let s : @Schedule.StepSchedule[Int32, Unit] = @Schedule.StepSchedule::spaced(
      1000L,
    ).jittered(min_ratio=0.8, max_ratio=1.2, rng=@Concurrent.SimRng::new(seed))
    for d in s.delays_preview([(), (), (), ()][:]) {
      assert_true(d >= 800L && d <= 1200L)
    }
  }
  // recurs(n) continues exactly n times.
  let r = @Schedule.StepSchedule::recurs(3).to_driver()
  assert_true(r.step(0L, ()) is Continue(_, 0L))
  assert_true(r.step(0L, ()) is Continue(_, 0L))
  assert_true(r.step(0L, ()) is Continue(_, 0L))
  assert_true(r.step(0L, ()) is Done(_))
}

///|
async test "zero-delay repeat and retry yield so an outer timeout can stop them" {
  let runs : Ref[Int32] = { val: 0, }
  // Regression: a 0ms schedule over a synchronous action never suspended, so the
  // timeout timer could not fire and the loop spun forever.
  let repeated : @Concurrent.Outcome[Int32, String] = @Async.timeout(20, () => {
    @Schedule.repeat(@Schedule.StepSchedule::forever(), () => {
      runs.val = runs.val + 1
      @Concurrent.Outcome::Success(runs.val)
    })
  })
  assert_eq(repeated, Interrupted(TimedOut(20L)))
  assert_true(runs.val > 0)
  let attempts : Ref[Int32] = { val: 0, }
  let retried : @Concurrent.Outcome[Int32, String] = @Async.timeout(20, () => {
    @Schedule.retry(@Schedule.StepSchedule::forever(), () => {
      attempts.val = attempts.val + 1
      @Concurrent.Outcome::Failure("again")
    })
  })
  assert_eq(retried, Interrupted(TimedOut(20L)))
  assert_true(attempts.val > 0)
  // Finite zero-delay schedules still complete normally.
  let n : Ref[Int32] = { val: 0, }
  let finite : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::recurs(3),
    () => {
      n.val = n.val + 1
      if n.val < 4 {
        @Concurrent.Outcome::Failure("not yet")
      } else {
        Success(n.val)
      }
    },
  )
  assert_eq(finite, Success(4))
}
