// Stream::concat_all and flattened Stream::concat: order, per-stream scopes,
// failure, early exit, and chains far longer than the native stack allows
// for one frame per nesting level.

///|
fn concat_tracked(
  id : String,
  xs : Array[Int32],
  log : Array[String],
) -> @Stream.Stream[Int32, String] {
  @Stream.Stream::from_view(xs[:])
  .tap(x => log.push("\{id}:\{x}"))
  .ensuring(() => log.push("close \{id}"))
}

///|
async test "Stream::concat_all: runs the streams in order" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::concat_all(
    [
      @Stream.Stream::range(0, 3),
      @Stream.Stream::from_view([3, 4][:], chunk_size=1),
      @Stream.Stream::empty(),
      @Stream.Stream::succeed(5),
    ][:],
  )
  assert_eq(s.run_collect(), @Concurrent.Outcome::Success([0, 1, 2, 3, 4, 5]))
  let none : @Stream.Stream[Int32, String] = @Stream.Stream::concat_all([][:])
  assert_eq(none.run_collect(), @Concurrent.Outcome::Success([]))
  let one : @Stream.Stream[Int32, String] = @Stream.Stream::concat_all(
    [@Stream.Stream::range(0, 2)][:],
  )
  assert_eq(one.run_collect(), @Concurrent.Outcome::Success([0, 1]))
  // A concatenation can be run more than once.
  assert_eq(s.run_collect(), @Concurrent.Outcome::Success([0, 1, 2, 3, 4, 5]))
}

///|
async test "Stream::concat_all: each stream's scope closes before the next opens" {
  let log : Array[String] = []
  let s = @Stream.Stream::concat_all(
    [
      concat_tracked("a", [1, 2], log),
      concat_tracked("b", [3], log),
      concat_tracked("c", [4], log),
    ][:],
  )
  assert_eq(s.run_collect(), @Concurrent.Outcome::Success([1, 2, 3, 4]))
  assert_eq(log, ["a:1", "a:2", "close a", "b:3", "close b", "c:4", "close c"])
}

///|
async test "Stream::concat_all: a failure stops the concatenation" {
  let log : Array[String] = []
  let s = @Stream.Stream::concat_all(
    [
      concat_tracked("a", [1], log),
      @Stream.Stream::fail("boom"),
      concat_tracked("c", [3], log),
    ][:],
  )
  assert_eq(s.run_collect(), @Concurrent.Outcome::Failure("boom"))
  assert_eq(log, ["a:1", "close a"])
}

///|
async test "Stream::concat_all: early exit closes the running stream only" {
  let log : Array[String] = []
  let s = @Stream.Stream::concat_all(
    [
      concat_tracked("a", [1], log),
      concat_tracked("b", [2, 3, 4], log),
      concat_tracked("c", [5], log),
    ][:],
  )
  assert_eq(s.take(2).run_collect(), @Concurrent.Outcome::Success([1, 2]))
  assert_true(log.contains("close a"))
  assert_true(log.contains("close b"))
  assert_true(!log.contains("c:5"))
  assert_true(!log.contains("close c"))
}

///|
async test "Stream::concat: nested concatenations flatten in order" {
  let r = (a : Int32, b : Int32) => @Stream.Stream::range(a, b)
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::concat_all(
    [
      r(0, 2).concat(r(2, 4)),
      @Stream.Stream::concat_all([r(4, 5), r(5, 6).concat(r(6, 7))][:]),
      @Stream.Stream::empty(),
    ][:],
  ).concat(r(7, 9).prepend(-1).append(99))
  assert_eq(
    s.run_collect(),
    @Concurrent.Outcome::Success([0, 1, 2, 3, 4, 5, 6, -1, 7, 8, 99]),
  )
}

///|
async test "Stream::concat: 20_000-long chains run without one frame per level" {
  let n = 20_000
  let expected : Array[Int32] = []
  for i in 0..<n {
    expected.push(i)
  }
  // Left-nested: ((s0 ++ s1) ++ s2) ++ ...
  let mut left : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(0)
  for i in 1..<n {
    left = left.concat(@Stream.Stream::succeed(i))
  }
  assert_eq(left.run_collect(), @Concurrent.Outcome::Success(expected))
  // Right-nested via prepend: s0 ++ (s1 ++ (s2 ++ ...))
  let mut right : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(n - 1)
  for i = n - 2; i >= 0; i = i - 1 {
    right = right.prepend(i)
  }
  assert_eq(right.run_collect(), @Concurrent.Outcome::Success(expected))
  // A failure at the end of a long chain still surfaces.
  let failing = left.concat(@Stream.Stream::fail("end"))
  assert_eq(failing.run_collect(), @Concurrent.Outcome::Failure("end"))
  // concat_all of many streams.
  let parts : Array[@Stream.Stream[Int32, String]] = []
  for i in 0..<n {
    parts.push(@Stream.Stream::succeed(i))
  }
  assert_eq(
    @Stream.Stream::concat_all(parts[:]).run_count(),
    @Concurrent.Outcome::Success(n),
  )
}
