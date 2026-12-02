///|
// Regressions: elements emitted before a failure survive recovery, and a
// stream value built from an `Iter` can be run more than once.

///|
async test "from_iter stream re-run keeps its elements under catch_all" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter(
    [1, 2, 3].iter(),
  ).concat(@Stream.Stream::fail("e"))
  assert_eq(s.run_collect(), Failure("e"))
  // the same value again: Effect's fromIterable re-iterates its input
  let recovered = s.catch_all(_ => {
    (@Stream.Stream::succeed(-1) : @Stream.Stream[Int32, String])
  })
  assert_eq(recovered.run_collect(), Success([1, 2, 3, -1]))
  assert_eq(recovered.run_collect(), Success([1, 2, 3, -1]))
}

///|
async test "from_iter replays under retry and in a self-zip" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter(
    [1, 2, 3].iter(),
    chunk_size=2,
  ).concat(@Stream.Stream::fail("e"))
  assert_eq(
    s.retry(@Schedule.StepSchedule::recurs(2)).take(7).run_collect(),
    Success([1, 2, 3, 1, 2, 3, 1]),
  )
  let t : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter(
    [1, 2, 3].iter(),
  )
  assert_eq(t.zip(t).run_collect(), Success([(1, 1), (2, 2), (3, 3)]))
}

///|
async test "from_iter past its replay bound is single-pass and says so" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter(
    [1, 2, 3, 4].iter().filter(x => x % 2 == 0),
    replay_limit=1,
  )
  assert_eq(s.run_collect(), Success([2, 4]))
  let seen : Array[Int32] = []
  match
    s.run_for_each(x => {
      seen.push(x)
      Success(())
    }) {
    Defect(d) => assert_true(d.message.contains("single-pass"))
    other => fail("expected a defect, got \{other}")
  }
  // the replayed prefix still arrives before the defect
  assert_eq(seen, [2])
  // an iterator that ends exactly at the bound stays re-runnable
  let exact : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter(
    [7, 8].iter(),
    replay_limit=2,
  )
  assert_eq(exact.run_collect(), Success([7, 8]))
  assert_eq(exact.run_collect(), Success([7, 8]))
  assert_eq(exact.run_collect(), Success([7, 8]))
}

///|
async test "from_iterable rebuilds the iterator per run" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_iterable(
    () => [1, 2, 3, 4].iter().filter(x => x % 2 == 0),
    chunk_size=1,
  )
  assert_eq(s.run_collect(), Success([2, 4]))
  assert_eq(s.run_collect(), Success([2, 4]))
}

///|
async test "scan_async and map_accum_async emit the prefix before a mid-chunk failure" {
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4, 5, 6][:],
  )
  let scanned = src
    .scan_async(0, (s, x) => {
      if x == 4 {
        Failure("boom")
      } else {
        Success(s + x)
      }
    })
    .catch_all(_ => {
      (@Stream.Stream::succeed(-1) : @Stream.Stream[Int32, String])
    })
  assert_eq(scanned.run_collect(), Success([0, 1, 3, 6, -1]))
  let accum = src
    .map_accum_async(0, (s, x) => {
      if x == 4 {
        Failure("boom")
      } else {
        Success((s + x, x * 10))
      }
    })
    .catch_all(_ => {
      (@Stream.Stream::succeed(-1) : @Stream.Stream[Int32, String])
    })
  assert_eq(accum.run_collect(), Success([10, 20, 30, -1]))
}

///|
async test "retry resets its schedule once an element passes again" {
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4][:],
  ).map_async(x => if x == 3 { Failure("boom") } else { Success(x) })
  // recurs(1) allows one retry per failure streak; each re-run emits 1, 2
  // first, so the schedule restarts and the stream keeps retrying
  assert_eq(
    src.retry(@Schedule.StepSchedule::recurs(1)).take(7).run_collect(),
    Success([1, 2, 1, 2, 1, 2, 1]),
  )
  // a failure with no element in between exhausts the schedule
  let bare : @Stream.Stream[Int32, String] = @Stream.Stream::fail("x")
  assert_eq(
    bare.retry(@Schedule.StepSchedule::recurs(2)).run_collect(),
    Failure("x"),
  )
}

///|
async test "Channel::retry resets its schedule once an element passes again" {
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3][:],
  ).map_async(x => if x == 3 { Failure("boom") } else { Success(x) })
  let ch = src.to_channel().retry(@Schedule.StepSchedule::recurs(1))
  assert_eq(
    @Stream.Stream::from_channel(ch).take(5).run_collect(),
    Success([1, 2, 1, 2, 1]),
  )
}
