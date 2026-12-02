// Second audit pass over Stream: grouped_within_with_clock on a TestClock,
// and previously untested Channel / Sink surface.

///|
async fn audit2_settle() -> Unit noraise {
  for _ in 0..<12 {
    @async.pause()
  }
}

///|
async test "grouped_within_with_clock: partial batch waits for the TestClock window, full batch is immediate" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  let seen : Array[Array[Int32]] = []
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      @Stream.Stream::from_queue(q.as_dequeue())
      .grouped_within_with_clock(3, @Concurrent.Duration::seconds(1L), clock~)
      .run_for_each(batch => {
        seen.push(batch)
        @Concurrent.Outcome::Success(())
      })
    })
    audit2_settle()
    ignore(q.try_offer(1))
    audit2_settle()
    ignore(q.try_offer(2))
    audit2_settle()
    // No wall-clock time is involved: nothing is emitted until the window elapses.
    ignore(tc.adjust(999L))
    audit2_settle()
    assert_eq(seen, [])
    ignore(tc.adjust(1L))
    audit2_settle()
    assert_eq(seen, [[1, 2]])
    // A full batch is emitted without advancing the clock.
    ignore(q.try_offer(3))
    ignore(q.try_offer(4))
    ignore(q.try_offer(5))
    audit2_settle()
    assert_eq(seen, [[1, 2], [3, 4, 5]])
    // The window starts at the first element of a batch, not at the previous flush.
    ignore(tc.adjust(5000L))
    audit2_settle()
    ignore(q.try_offer(6))
    audit2_settle()
    ignore(tc.adjust(500L))
    audit2_settle()
    assert_eq(seen.length(), 2)
    // Upstream end flushes the partial batch at once.
    ignore(q.end())
    audit2_settle()
    assert_eq(task.wait(), Success(()))
  })
  assert_eq(seen, [[1, 2], [3, 4, 5], [6]])
  assert_eq(tc.pending_count(), 0)
}

///|
async test "grouped_within_with_clock: finite input, upstream failure and take" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let finite : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3, 4, 5, 6], [7]][:],
  )
  assert_eq(
    finite.grouped_within_with_clock(3, 1000, clock~).run_collect(),
    Success([[1, 2, 3], [4, 5, 6], [7]]),
  )
  // The batch collected before an upstream failure is emitted, then the failure.
  let seen : Array[Array[Int32]] = []
  let failing = @Stream.Stream::from_arrays([[1, 2]][:]).concat(
    @Stream.Stream::fail("boom"),
  )
  let out = failing
    .grouped_within_with_clock(5, 1000, clock~)
    .run_for_each(b => {
      seen.push(b)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(out, Failure("boom"))
  assert_eq(seen, [[1, 2]])
  // max_size <= 0 is clamped to 1.
  assert_eq(
    finite.grouped_within_with_clock(0, 1000, clock~).take(2).run_collect(),
    Success([[1], [2]]),
  )
  // take stops a stream whose upstream never ends once the window fires.
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  ignore(q.try_offer(9))
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      @Stream.Stream::from_queue(q.as_dequeue())
      .grouped_within_with_clock(4, 200, clock~)
      .take(1)
      .run_collect()
    })
    audit2_settle()
    ignore(tc.adjust(200L))
    audit2_settle()
    assert_eq(task.wait(), Success([[9]]))
  })
  assert_eq(tc.pending_count(), 0)
}

///|
async test "Sink.last and Sink.summarized" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [], [3]][:],
  )
  assert_eq(s.run(@Stream.Sink::last()), Success(Some(3)))
  let empty : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(empty.run(@Stream.Sink::last()), Success(None))
  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::fail("bad")
  assert_eq(failing.run(@Stream.Sink::last()), Failure("bad"))
  // summarized runs the summary before and after the sink.
  let ticks : Ref[Int32] = { val: 0, }
  let summary : async () -> @Concurrent.Outcome[Int32, String] = () => {
    ticks.val = ticks.val + 10
    Success(ticks.val)
  }
  let sink = @Stream.Sink::sum_int().summarized(summary, (a, b) => (a, b))
  assert_eq(s.run(sink), Success((6, (10, 20))))
  // A failing summary fails the sink.
  let bad_summary : async () -> @Concurrent.Outcome[Int32, String] = () => {
    Failure("summary")
  }
  assert_eq(
    s.run(@Stream.Sink::last().summarized(bad_summary, (a, b) => a + b)),
    Failure("summary"),
  )
}

///|
async test "Channel.catch_filter, map_input_error and map_done_async" {
  let failing : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail(
    "recoverable",
  )
  let recover = (e : String) => {
    if e == "recoverable" {
      Some(@Stream.Channel::from_array([9][:]))
    } else {
      None
    }
  }
  assert_eq(failing.catch_filter(recover).run_collect(), Success(([9], ())))
  let other : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail(
    "fatal",
  )
  assert_eq(other.catch_filter(recover).run_collect(), Failure("fatal"))
  // map_input_error adapts the upstream error type seen by the downstream channel.
  let upstream : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2][:],
  ).concat(@Stream.Channel::fail("abc"))
  let downstream : @Stream.Channel[Int32, Int32, Int32, Int32, Unit, Unit] = @Stream.Channel::identity()
  let piped = upstream.pipe_to(downstream.map_input_error(s => s.length()))
  let collected : Array[Int32] = []
  let out = piped.tap(x => collected.push(x)).run_drain()
  assert_eq(out, Failure(3))
  assert_eq(collected, [1, 2])
  // map_done_async transforms or fails the terminal value.
  let ch : @Stream.Channel[Int32, Unit, String, Unit, Int32, Unit] = @Stream.Channel::from_array(
    [1][:],
  ).map_done(_ => 5)
  assert_eq(
    ch.map_done_async(d => Success(d * 2)).run_collect(),
    Success(([1], 10)),
  )
  let failed_done : @Concurrent.Outcome[(Array[Int32], Int32), String] = ch
    .map_done_async(_ => @Concurrent.Outcome::Failure("done-failed"))
    .run_collect()
  assert_eq(failed_done, Failure("done-failed"))
}

///|
async test "Channel.from_iterable chunks lazily and to_pull_scoped drives it" {
  let pulled : Ref[Int32] = { val: 0, }
  let it = [1, 2, 3, 4, 5]
    .iter()
    .map(x => {
      pulled.val = pulled.val + 1
      x
    })
  let ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_iterable(
    it,
    chunk_size=2,
  )
  let chunks : Array[Array[Int32]] = []
  let mut done = false
  @async.with_task_group(group => {
    let scope = @Async.AsyncScope::new()
    let pull = ch.to_pull_scoped(scope, group)
    assert_eq(pulled.val, 0)
    for ;; {
      match pull() {
        Emit(c) => {
          chunks.push(c)
          // Only one chunk is drawn from the iterator per pull.
          assert_true(pulled.val <= chunks.length() * 2 + 1)
        }
        Done(_) => {
          done = true
          break
        }
        Halt(_) => fail("unexpected halt")
      }
    }
    ignore(scope.close_sequential(Succeeded, 1000))
  })
  assert_true(done)
  assert_eq(chunks, [[1, 2], [3, 4], [5]])
  let empty : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_iterable(
    [].iter(),
  )
  assert_eq(empty.run_collect(), Success(([], ())))
}

///|
async test "Channel.repeat re-runs a channel per the schedule" {
  let runs : Ref[Int32] = { val: 0, }
  let ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2][:],
  ).tap(x => if x == 1 { runs.val = runs.val + 1 })
  assert_eq(
    ch.repeat(@Schedule.StepSchedule::recurs(2)).run_collect(),
    Success(([1, 2, 1, 2, 1, 2], ())),
  )
  assert_eq(runs.val, 3)
  // A failure stops repetition.
  let failing : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [7][:],
  ).concat(@Stream.Channel::fail("stop"))
  assert_eq(
    failing.repeat(@Schedule.StepSchedule::recurs(5)).run_drain(),
    Failure("stop"),
  )
}
