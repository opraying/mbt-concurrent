///|
test "Schedule 4.2.0: StepSchedule::min keeps completed child inactive for the current run (17e44337)" {
  let fast_delay = @Concurrent.Duration::millis(10L)
  let slow_delay = @Concurrent.Duration::millis(100L)
  let fast : @Schedule.StepSchedule[Int32, String] = @Schedule.StepSchedule::spaced(
    fast_delay,
  ).while_input(input => input != "stop fast")
  let slow : @Schedule.StepSchedule[Int32, String] = @Schedule.StepSchedule::spaced(
      slow_delay,
    )
    .both(@Schedule.StepSchedule::recurs(3))
    .map(pair => pair.0)
  for order in [[fast, slow], [slow, fast]] {
    let sched = @Schedule.StepSchedule::min(order[:])
    let driver = sched.to_driver()
    assert_eq(driver.step(0L, "run"), Continue(fast_delay, 10L))
    assert_eq(driver.step(10L, "stop fast"), Continue(slow_delay, 100L))
    // Must stay on slow_delay; fast must NOT restart on "run"
    assert_eq(driver.step(110L, "run"), Continue(slow_delay, 100L))
    assert_eq(driver.step(210L, "run"), Done(@Concurrent.Duration::zero()))
    // Fresh driver starts fresh with fast_delay
    let fresh = sched.to_driver()
    assert_eq(fresh.step(0L, "run"), Continue(fast_delay, 10L))
  }
}
