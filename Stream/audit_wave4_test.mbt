///|
// Wave 4 audit: Sink and transduce semantics pinned to Effect 4.1.7
// (Sink.test.ts, Stream.transduce docs); see docs/AUDIT_WAVE4.md.

///|
fn[A] aw4_ok(a : A) -> @Concurrent.Outcome[A, String] {
  Success(a)
}

///|
async test "audit wave4: Sink::fold checks cont after each element, not on the initial state" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4][:],
    chunk_size=4,
  )
  // cont(10) is false, but Effect's fold still consumes one element.
  assert_eq(
    s.run(@Stream.Sink::fold(10, acc => acc < 6, (a, x) => a + x)),
    aw4_ok(11),
  )
  assert_eq(
    s.run(@Stream.Sink::fold(0, acc => acc < 6, (a, x) => a + x)),
    aw4_ok(6),
  )
  // reduce_while checks the initial state and consumes nothing.
  assert_eq(
    s.run(@Stream.Sink::reduce_while(() => 10, acc => acc < 6, (a, x) => a + x)),
    aw4_ok(10),
  )
  let e : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(
    e.run(@Stream.Sink::fold(10, acc => acc < 6, (a, x) => a + x)),
    aw4_ok(10),
  )
}

///|
async test "audit wave4: Sink::fold_until folds at most max elements and keeps the rest" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3, 4, 5], [6]][:],
  )
  assert_eq(s.run(@Stream.Sink::fold_until(0, 3, (a, x) => a + x)), aw4_ok(6))
  assert_eq(s.run(@Stream.Sink::fold_until(0, 0, (a, x) => a + x)), aw4_ok(0))
  assert_eq(
    s.run(@Stream.Sink::fold_until(0, 100, (a, x) => a + x)),
    aw4_ok(21),
  )
  assert_eq(
    s.transduce(@Stream.Sink::fold_until(0, 3, (a, x) => a + x)).run_collect(),
    aw4_ok([6, 15, 0]),
  )
}

///|
async test "audit wave4: take_while consumes the boundary element, collect_all_while keeps it" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 5, 3, 6, 1][:],
    chunk_size=2,
  )
  let rest_after = (sink : @Stream.Sink[Array[Int32], Int32, String]) => {
    sink.flat_map(head => @Stream.Sink::collect_all().map(rest => (head, rest)))
  }
  assert_eq(
    s.run(rest_after(@Stream.Sink::take_while(x => x < 4))),
    aw4_ok(([1, 2], [3, 6, 1])),
  )
  assert_eq(
    s.run(rest_after(@Stream.Sink::collect_all_while(x => x < 4))),
    aw4_ok(([1, 2], [5, 3, 6, 1])),
  )
  assert_eq(
    s.run(
      @Stream.Sink::take_while_filter(x => {
        if x < 4 {
          Some(x * 10)
        } else {
          None
        }
      }),
    ),
    aw4_ok([10, 20]),
  )
  // Effect Sink.test.ts: "takeWhileFilter consumes the first failing input".
  assert_eq(
    @Stream.Stream::from_view([1, 2, 3, 4, 1, 2][:], chunk_size=6)
    .transduce(
      @Stream.Sink::take_while_filter(x => if x < 3 { Some(x) } else { None }),
    )
    .run_collect(),
    aw4_ok([[1, 2], [], [1, 2]]),
  )
}

///|
async test "audit wave4: transduce emits a final result and the partial result before a failure" {
  let four : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4][:],
    chunk_size=3,
  )
  // Effect's documented example.
  assert_eq(
    four.transduce(@Stream.Sink::take(2)).run_collect(),
    aw4_ok([[1, 2], [3, 4], []]),
  )
  assert_eq(
    four.transduce(@Stream.Sink::collect_all()).run_collect(),
    aw4_ok([[1, 2, 3, 4]]),
  )
  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3][:],
    chunk_size=2,
  ).concat(@Stream.Stream::fail("boom"))
  let seen : Array[Array[Int32]] = []
  let outcome = failing
    .transduce(@Stream.Sink::take(5))
    .run_for_each(xs => {
      seen.push(xs)
      Success(())
    })
  assert_eq(seen, [[1, 2, 3]])
  assert_true(outcome is Failure("boom"))
  // A sink that never consumes input ends the stream instead of looping.
  assert_eq(four.transduce(@Stream.Sink::take(0)).run_collect(), aw4_ok([[]]))
}

///|
async test "audit wave4: transduce property: concatenated take(n) batches rebuild the input" {
  let report = @Testing.check_async(
    @Testing.Gen::array_of(@Testing.Gen::int_between(-5, 5), max_len=12),
    (xs, _harness) => {
      let ok : @Concurrent.Outcome[Bool, String] = Success(true)
      let bad : @Concurrent.Outcome[Bool, String] = Success(false)
      for n in 1..<=4 {
        for chunk in 1..<=3 {
          let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
            xs[:],
            chunk_size=chunk,
          )
          guard s.transduce(@Stream.Sink::take(n)).run_collect()
            is Success(batches) else {
            return bad
          }
          let flat : Array[Int32] = []
          for b in batches {
            if b.length() > n {
              return bad
            }
            flat.append(b)
          }
          // Every batch but the last is full, and the last is the remainder
          // (possibly empty).
          let full = batches.length() - 1
          if flat != xs || full != xs.length() / n {
            return bad
          }
        }
      }
      ok
    },
    runs=60,
    seed=4UL,
  )
  assert_true(report.is_passed())
}
