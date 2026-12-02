# Streams

A `@Stream.Stream[A, E]` is a description of a pull-based sequence of `A`
values that may fail with `E`. Nothing runs until a `run_*` method (or
`run(sink)`) is called; running returns an `Outcome`. Streams are chunked
internally, back-pressured, and every resource they open is released when the
run ends, whether it completes, fails or is interrupted.

## Building and running

```moonbit check
///|
async test "a stream is a description; running it produces an Outcome" {
  let squares : @Stream.Stream[Int32, String] = @Stream.Stream::range(1, 100)
    .filter(n => n % 2 == 0)
    .map(n => n * n)
    .take(3)
  assert_eq(squares.run_collect(), Success([4, 16, 36]))
  // the same description can be run again
  assert_eq(squares.run_fold(0, (acc, n) => acc + n), Success(56))
  assert_eq(squares.run(@Stream.Sink::count()), Success(3))
}
```

## Effects per element, with bounded concurrency

`map_async` runs an async function per element. `max_concurrency` bounds how
many run at once; results keep the input order unless `unordered=true`.

```moonbit check
///|
async test "map_async bounds concurrency and keeps order" {
  let in_flight : Ref[Int32] = { val: 0, }
  let peak : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter(
    [1, 2, 3, 4, 5, 6, 7, 8].iter(),
  ).map_async(max_concurrency=3, n => {
    in_flight.val += 1
    if in_flight.val > peak.val {
      peak.val = in_flight.val
    }
    @async.pause()
    in_flight.val -= 1
    Success(n * 10)
  })
  assert_eq(s.run_collect(), Success([10, 20, 30, 40, 50, 60, 70, 80]))
  assert_true(peak.val <= 3)
}
```

## Failures

A failure ends the stream and becomes the run's `Failure`. `catch_all` switches
to a fallback stream; `retry` re-runs the stream on a `Schedule`.

```moonbit check
///|
async test "failures end the stream; catch_all switches to a fallback" {
  let readings : @Stream.Stream[Int32, String] = @Stream.Stream::callback(emitter => {
    for n in [1, 2, 3] {
      ignore(emitter.emit(n))
    }
    emitter.fail("sensor offline")
  })
  assert_eq(readings.run_collect(), Failure("sensor offline"))
  // elements emitted before the failure are kept
  let with_fallback : @Stream.Stream[Int32, String] = readings.catch_all(_ => {
    @Stream.Stream::succeed(-1)
  })
  assert_eq(with_fallback.run_collect(), Success([1, 2, 3, -1]))
}
```

A stream is a description, so running the same value again (as above, or via
`retry`) starts it over. `from_iter` takes a single-pass `Iter`, so it
replays the first `replay_limit` elements it pulled (4096 by default);
`from_iterable(() => xs.iter())` builds a fresh iterator on every run.

```moonbit check
///|
async test "a stream value can be run again" {
  let numbers : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter(
    [1, 2, 3].iter(),
  ).concat(@Stream.Stream::fail("boom"))
  assert_eq(numbers.run_collect(), Failure("boom"))
  let recovered : @Stream.Stream[Int32, String] = numbers.catch_all(_ => {
    @Stream.Stream::succeed(-1)
  })
  assert_eq(recovered.run_collect(), Success([1, 2, 3, -1]))
}
```

## Batching

`grouped(n)` turns elements into batches, the usual shape for bulk writes.

```moonbit check
///|
async test "grouped batches elements" {
  let batches : @Stream.Stream[Array[Int32], String] = @Stream.Stream::from_iter(
    [1, 2, 3, 4, 5, 6, 7].iter(),
  ).grouped(3)
  assert_eq(batches.run_collect(), Success([[1, 2, 3], [4, 5, 6], [7]]))
}
```

## Push-based sources

`Stream::callback` adapts a producer that pushes values (a socket reader, a
subscription). `emit` waits while the consumer is behind (back-pressure) and
returns `false` once the consumer has stopped; `end` and `fail` finish the
stream.

```moonbit check
///|
async test "Stream::callback adapts a push-based producer" {
  let events : @Stream.Stream[String, String] = @Stream.Stream::callback(emitter => {
    for line in ["connected", "tick", "tick", "closed"] {
      if !emitter.emit(line) {
        return
      }
    }
    emitter.end()
  })
  assert_eq(
    events.filter(e => e == "tick").run(@Stream.Sink::count()),
    Success(2),
  )
  // take(1) stops the producer early: emit returns false
  assert_eq(events.take(1).run_collect(), Success(["connected"]))
}
```

## Resource safety

`ensuring` attaches a finalizer that runs when the stream's run ends for any
reason, including early termination by `take`.

```moonbit check
///|
async test "ensuring runs when the consumer stops early" {
  let closed : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(1, 1_000_000).ensuring(() => {
      closed.val += 1
    },
  )
  assert_eq(s.take(2).run_collect(), Success([1, 2]))
  assert_eq(closed.val, 1)
}
```

HTTP bodies are streams too (`HttpBody::StreamBody`): the e2e test of the
reference service uploads a chunked body built with `Stream::from_array` (see
`examples/todo/todo_e2e_test.mbt`).