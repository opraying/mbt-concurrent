///|
priv suberror TailSyncErr {
  TailSyncErr(String)
}

///|
async test "Task: try_sync, head, schedule_from, and track* metrics + Fiber/Latch wait" {
  // try_sync
  let may_fail = fn(flag : Bool) -> Int32 raise TailSyncErr {
    if flag {
      raise TailSyncErr("nope")
    }
    42
  }
  let ok_t = @Async.Task::try_sync(() => may_fail(false), fn(e) {
    match e {
      TailSyncErr(m) => m
    }
  })
  assert_eq(ok_t.run(), @Concurrent.Exit::succeed(42))
  let err_t = @Async.Task::try_sync(() => may_fail(true), fn(e) {
    match e {
      TailSyncErr(m) => m
    }
  })
  assert_eq(err_t.run(), @Concurrent.Exit::fail("nope"))

  // head
  let h1 : @Async.Task[Int32, String] = @Async.Task::succeed([7, 8, 9]).head(() => {
    "empty"
  })
  assert_eq(h1.run(), @Concurrent.Exit::succeed(7))
  let h2 : @Async.Task[Int32, String] = @Async.Task::succeed([]).head(() => {
    "empty"
  })
  assert_eq(h2.run(), @Concurrent.Exit::fail("empty"))

  // schedule_from with TestClock
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let runs : Ref[Int32] = { val: 0, }
  let body : @Async.Task[Int32, String] = @Async.Task::sync(fn() {
    runs.val += 1
    runs.val
  })
  let scheduled = body.schedule_from(
    0,
    fn(n) {
      if n < 3 {
        @Async.ScheduleStep::Continue(@Concurrent.Duration::zero(), n)
      } else {
        @Async.ScheduleStep::Done(n * 10)
      }
    },
    clock~,
  )
  assert_eq(scheduled.run(), @Concurrent.Exit::succeed(30))
  assert_eq(runs.val, 3)

  // track, track_successes, track_errors, track_defects, track_duration
  let reg = @Observe.MetricRegistry::new()
  let all_exits = reg.counter("exits")
  let succ_sum = reg.counter("succ_sum")
  let err_cnt = reg.counter("errs")
  let def_cnt = reg.counter("defs")
  let dur_hist = reg.histogram(
    "dur_ms",
    @Observe.MetricBoundaries::linear(start=0.0, width=10.0, count=5).values()[:],
  )

  let t_ok : @Async.Task[Int32, String] = @Async.Task::sync(fn() {
      ignore(tc.adjust(15L))
      5
    })
    .track(all_exits.map_input(_ => 1.0), e => e)
    .track_successes(succ_sum.map_input(v => v), v => v.to_double())
    .track_errors(err_cnt.map_input(_ => 1.0), _ => ())
    .track_defects(def_cnt.map_input(_ => 1.0), _ => ())
    .track_duration(
      dur_hist.map_input(d => d.to_millis().unwrap_or(0L).to_double()),
      clock~,
    )
  assert_eq(t_ok.run(), @Concurrent.Exit::succeed(5))
  assert_eq(all_exits.value(), 1.0)
  assert_eq(succ_sum.value(), 5.0)
  assert_eq(err_cnt.value(), 0.0)
  assert_eq(def_cnt.value(), 0.0)
  assert_eq(dur_hist.count(), 1L)
  assert_eq(dur_hist.sum(), 15.0)

  let t_err : @Async.Task[Int32, String] = @Async.Task::fail("bad")
    .track(all_exits.map_input(_ => 1.0), e => e)
    .track_errors(err_cnt.map_input(_ => 1.0), _ => ())
  assert_true(t_err.run().is_failure())
  assert_eq(all_exits.value(), 2.0)
  assert_eq(err_cnt.value(), 1.0)

  let t_die : @Async.Task[Int32, String] = @Async.Task::die({
    message: "crash",
    location: "test",
  }).track_defects(def_cnt.map_input(_ => 1.0), _ => ())
  assert_true(t_die.run().has_dies())
  assert_eq(def_cnt.value(), 1.0)

  // Fiber::wait and Latch::wait
  let latch = @Async.Latch::new()
  @async.with_task_group(async fn(group) {
    let fib : @Async.Fiber[Int32, String] = @Async.Fiber::fork(group, async fn() {
      assert_true(latch.wait())
      @Concurrent.Exit::succeed(99)
    })
    ignore(latch.open())
    assert_eq(fib.wait(), @Concurrent.Exit::succeed(99))
  })
}
