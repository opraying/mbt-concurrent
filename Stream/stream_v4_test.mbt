///|
fn ints(
  items : Array[Int32],
  chunk_size~ : Int32 = 2,
) -> @Stream.Stream[Int32, String] {
  @Stream.Stream::from_view(items[:], chunk_size~)
}

///|
fn[A] ok(value : A) -> @Concurrent.Outcome[A, String] {
  @Concurrent.Outcome::Success(value)
}

///|
async test "v4 constructors: sync / suspend / fail_sync / fail_cause_sync are lazy and re-evaluated per run" {
  let n : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::sync(() => {
    n.val = n.val + 1
    n.val
  })
  assert_eq(n.val, 0)
  assert_eq(s.run_collect(), ok([1]))
  assert_eq(s.run_collect(), ok([2]))
  let built : Ref[Int32] = { val: 0, }
  let sus : @Stream.Stream[Int32, String] = @Stream.Stream::suspend(() => {
    built.val = built.val + 1
    ints([built.val, built.val])
  })
  assert_eq(built.val, 0)
  assert_eq(sus.run_collect(), ok([1, 1]))
  assert_eq(sus.run_collect(), ok([2, 2]))
  let f : @Stream.Stream[Int32, String] = @Stream.Stream::fail_sync(() => {
    n.val = n.val + 1
    "lazy:\{n.val}"
  })
  assert_eq(f.run_collect(), @Concurrent.Outcome::Failure("lazy:3"))
  let fc : @Stream.Stream[Int32, String] = @Stream.Stream::fail_cause_sync(() => {
    @Concurrent.Cause::die({ message: "bug", location: "t", })
  })
  assert_true(fc.run_collect().is_defect())
}

///|
async test "v4 constructors: never, iterate, from_arrays" {
  // never only ends through interruption; its scope finalizer still runs
  let log : Array[String] = []
  @async.with_task_group(group => {
    let nv : @Stream.Stream[Int32, String] = @Stream.Stream::never()
    let t = group.spawn(() => {
      nv.ensuring(() => log.push("closed")).run_collect()
    })
    settle()
    assert_eq(log, [])
    t.cancel()
    settle()
    assert_eq(log, ["closed"])
  })
  // never is cut by interrupt_when without leaking
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  ignore(gate.succeed(()))
  let nv2 : @Stream.Stream[Int32, String] = @Stream.Stream::never()
  assert_eq(nv2.interrupt_when(gate).run_collect(), ok([]))
  // iterate applies f lazily
  let calls : Ref[Int32] = { val: 0, }
  let it : @Stream.Stream[Int32, String] = @Stream.Stream::iterate(1, x => {
    calls.val = calls.val + 1
    x * 2
  })
  assert_eq(it.take(5).run_collect(), ok([1, 2, 4, 8, 16]))
  assert_eq(calls.val, 4)
  // from_arrays keeps each array as a chunk and skips empty ones
  let sizes : Array[Int32] = []
  let fa : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2, 3], [], [4], [5, 6]][:],
  )
  assert_eq(
    fa
    .map_chunks(c => {
      sizes.push(c.length())
      c.to_owned()
    })
    .run_collect(),
    ok([1, 2, 3, 4, 5, 6]),
  )
  assert_eq(sizes, [3, 1, 2])
  assert_eq(fa.run_count(), ok(6))
}

///|
async test "v4 constructors: from_array_async / from_iter_async / from_iter_async_repeat / from_async_drain" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_array_async(() => {
    ok([1, 2, 3])
  })
  assert_eq(s.run_collect(), ok([1, 2, 3]))
  let bad : @Stream.Stream[Int32, String] = @Stream.Stream::from_array_async(() => {
    @Concurrent.Outcome::Failure("no data")
  })
  assert_eq(bad.run_collect(), @Concurrent.Outcome::Failure("no data"))
  let it : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter_async(
    () => ok([7, 8, 9].iter()),
    chunk_size=2,
  )
  assert_eq(it.run_collect(), ok([7, 8, 9]))
  let round : Ref[Int32] = { val: 0, }
  let rep : @Stream.Stream[Int32, String] = @Stream.Stream::from_iter_async_repeat(() => {
      round.val = round.val + 1
      if round.val > 3 {
        @Concurrent.Outcome::Failure("dry")
      } else {
        ok([round.val, round.val].iter())
      }
    },
  )
  assert_eq(rep.take(3).run_collect(), ok([1, 1, 2]))
  round.val = 0
  let seen : Array[Int32] = []
  assert_eq(
    rep.tap(x => seen.push(x)).run_drain(),
    @Concurrent.Outcome::Failure("dry"),
  )
  assert_eq(seen, [1, 1, 2, 2, 3, 3])
  // from_async_drain: effect runs, nothing is emitted
  let ran : Ref[Int32] = { val: 0, }
  let d : @Stream.Stream[Int32, String] = @Stream.Stream::from_async_drain(() => {
    ran.val = ran.val + 1
    ok("ignored")
  })
  assert_eq(d.run_collect(), ok([]))
  assert_eq(ran.val, 1)
  assert_eq(ints([1]).concat(d).concat(ints([2])).run_collect(), ok([1, 2]))
  let df : @Stream.Stream[Int32, String] = @Stream.Stream::from_async_drain(() => {
    let r : @Concurrent.Outcome[Unit, String] = @Concurrent.Outcome::Failure(
      "drain failed",
    )
    r
  })
  assert_eq(df.run_collect(), @Concurrent.Outcome::Failure("drain failed"))
}

///|
async test "v4 constructors: from_subscription and from_pubsub_take" {
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    8,
  )
  let sub = ps.subscribe()
  @async.with_task_group(group => {
    let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_subscription(
      sub,
    )
    let t = group.spawn(() => s.take(3).run_collect())
    settle()
    assert_true(ps.publish(1))
    assert_true(ps.publish(2))
    assert_true(ps.publish(3))
    assert_true(ps.publish(4))
    assert_eq(t.wait(), ok([1, 2, 3]))
    // the stream does not own the subscription
    assert_true(sub.is_active())
    let rest = group.spawn(() => s.run_collect())
    settle()
    ignore(ps.shutdown())
    assert_eq(rest.wait(), ok([4]))
  })
  // from_pubsub_take: subscribes for the stream lifetime, replays Take protocol
  let tp : @State.BackpressurePubSub[@Stream.Take[Int32, String]] = @State.BackpressurePubSub::bounded(
    8,
  )
  @async.with_task_group(group => {
    let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_pubsub_take(tp)
    let t = group.spawn(() => s.run_collect())
    settle()
    assert_eq(tp.subscriber_count(), 1)
    assert_true(tp.publish(@Stream.Take::chunk([1, 2][:])))
    assert_true(tp.publish(@Stream.Take::single(3)))
    assert_true(tp.publish(@Stream.Take::end()))
    assert_eq(t.wait(), ok([1, 2, 3]))
    settle()
    assert_eq(tp.subscriber_count(), 0)
    let t2 = group.spawn(() => s.run_collect())
    settle()
    assert_true(tp.publish(@Stream.Take::single(9)))
    assert_true(tp.publish(@Stream.Take::fail("upstream died")))
    assert_eq(t2.wait(), @Concurrent.Outcome::Failure("upstream died"))
    // early exit unsubscribes
    let t3 = group.spawn(() => s.take(1).run_collect())
    settle()
    assert_true(tp.publish(@Stream.Take::single(5)))
    assert_eq(t3.wait(), ok([5]))
    settle()
    assert_eq(tp.subscriber_count(), 0)
  })
}

///|
async test "v4 scoped / transform_pull" {
  // scoped: finalizers run when the stream ends, before the rest of the pipeline
  let log : Array[String] = []
  let s = tracked([1, 2], log, "inner")
    .scoped()
    .concat(
      @Stream.Stream::sync(() => {
        log.push("second starts")
        3
      }),
    )
  assert_eq(s.run_collect(), ok([1, 2, 3]))
  assert_eq(log, ["inner", "second starts"])
  // without scoped the finalizer of a plain `ensuring` waits for its scope
  let doubled = ints([1, 2, 3]).transform_pull((up, _scope, _group) => {
    @Stream.Pull::new(() => {
      match up.next() {
        Emit(chunk) => Emit(chunk.map(x => "\{x}!"))
        End => End
        Halt(c) => Halt(c)
      }
    })
  })
  assert_eq(doubled.run_collect(), ok(["1!", "2!", "3!"]))
}

///|
async test "v4 as_value / map_both / map_array_async / result" {
  assert_eq(ints([1, 2, 3]).as_value("x").run_collect(), ok(["x", "x", "x"]))
  assert_eq(ints([1, 2]).as_("y").run_collect(), ok(["y", "y"]))
  let mb : @Concurrent.Outcome[Array[String], Int32] = ints([1, 2])
    .concat(@Stream.Stream::fail("boom"))
    .map_both(on_failure=e => e.length(), on_success=x => "v\{x}")
    .run_collect()
  assert_eq(mb, @Concurrent.Outcome::Failure(4))
  let mb2 : @Concurrent.Outcome[Array[String], Int32] = ints([1, 2])
    .map_both(on_failure=e => e.length(), on_success=x => "v\{x}")
    .run_collect()
  assert_eq(mb2, @Concurrent.Outcome::Success(["v1", "v2"]))
  // map_array_async sees whole chunks; failure stops and finalizes upstream
  let log : Array[String] = []
  let sizes : Array[Int32] = []
  let src = ints([1, 2, 3, 4, 5]).ensuring(() => log.push("up"))
  assert_eq(
    src
    .map_array_async(chunk => {
      sizes.push(chunk.length())
      ok(chunk.map(x => x * 10))
    })
    .run_collect(),
    ok([10, 20, 30, 40, 50]),
  )
  assert_eq(sizes, [2, 2, 1])
  sizes.clear()
  log.clear()
  let after : Array[String] = []
  assert_eq(
    src
    .map_array_async(chunk => {
      sizes.push(chunk.length())
      if sizes.length() == 2 {
        @Concurrent.Outcome::Failure("chunk 2 bad")
      } else {
        ok(chunk.to_owned())
      }
    })
    .catch_all(e => {
      // upstream was already finalized when recovery starts
      after.push("recover:\{log.length()}")
      @Stream.Stream::succeed(e.length())
    })
    .run_collect(),
    ok([1, 2, 11]),
  )
  assert_eq(sizes, [2, 2])
  assert_eq(after, ["recover:1"])
  // result
  let r : @Concurrent.Outcome[Array[Result[Int32, String]], Unit] = ints([1])
    .concat(@Stream.Stream::fail("e"))
    .result()
    .run_collect()
  assert_eq(r, @Concurrent.Outcome::Success([Ok(1), Err("e")]))
  let rd : @Concurrent.Outcome[Array[Result[Int32, String]], Unit] = ints([1])
    .concat(@Stream.Stream::die("bug"))
    .result()
    .run_collect()
  assert_true(rd.is_defect())
}

///|
async test "v4 map_accum_array(_async) / accumulate / split / collect / drain" {
  let running = ints([1, 2, 3, 4, 5]).map_accum_array(
    0,
    (sum, chunk) => {
      let mut s = sum
      for x in chunk {
        s = s + x
      }
      (s, [s])
    },
    on_halt=s => [-s],
  )
  assert_eq(running.run_collect(), ok([3, 10, 15, -15]))
  // state is per run
  assert_eq(running.run_collect(), ok([3, 10, 15, -15]))
  // Effect Channel.mapAccum parity: on_halt flushes its tail on upstream failure before re-raising
  let failing = ints([1, 2])
    .concat(@Stream.Stream::fail("x"))
    .map_accum_array(0, (s, chunk) => (s + chunk.length(), [s]), on_halt=_ => {
      [99]
    })
  let seen : Array[Int32] = []
  assert_eq(
    failing.tap(x => seen.push(x)).run_drain(),
    @Concurrent.Outcome::Failure("x"),
  )
  assert_eq(seen, [0, 99])
  let eff = ints([1, 2, 3, 4, 5]).map_accum_array_async(0, (n, chunk) => {
    if n == 2 {
      @Concurrent.Outcome::Failure("third chunk")
    } else {
      ok((n + 1, [chunk.length() * 100 + n]))
    }
  })
  let seen2 : Array[Int32] = []
  assert_eq(
    eff.tap(x => seen2.push(x)).run_drain(),
    @Concurrent.Outcome::Failure("third chunk"),
  )
  assert_eq(seen2, [200, 201])
  assert_eq(ints([1, 2, 3]).accumulate().run_collect(), ok([[1, 2], [1, 2, 3]]))
  assert_eq(
    ints([0, 1, 2, 0, 0, 3, 4, 5, 0, 6], chunk_size=3)
    .split(x => x == 0)
    .run_collect(),
    ok([[1, 2], [3, 4, 5], [6]]),
  )
  assert_eq(ints([0, 0]).split(x => x == 0).run_collect(), ok([]))
  assert_eq(ints([1, 2, 3]).collect().run_collect(), ok([[1, 2, 3]]))
  assert_eq(
    ints([1]).concat(@Stream.Stream::fail("c")).collect().run_collect(),
    @Concurrent.Outcome::Failure("c"),
  )
  let n : Ref[Int32] = { val: 0, }
  let drained : @Stream.Stream[String, String] = ints([1, 2, 3])
    .tap(_ => n.val = n.val + 1)
    .drain()
  assert_eq(drained.run_collect(), ok([]))
  assert_eq(n.val, 3)
}

///|
async test "v4 take/drop effectful families close upstream early and propagate predicate failure" {
  let log : Array[String] = []
  let pulled : Ref[Int32] = { val: 0, }
  let src : () -> @Stream.Stream[Int32, String] = () => {
    @Stream.Stream::range(1, 100, chunk_size=1)
    .tap(_ => pulled.val = pulled.val + 1)
    .ensuring(() => log.push("up"))
  }
  let after : Array[String] = []
  let probe : () -> @Stream.Stream[Int32, String] = () => {
    @Stream.Stream::sync(() => {
      after.push("up-closed=\{log.length()}")
      0
    })
  }
  assert_eq(
    src().take_while_async(x => ok(x < 4)).concat(probe()).run_collect(),
    ok([1, 2, 3, 0]),
  )
  // upstream was closed before the next stage began, not at the end of the run
  assert_eq(after, ["up-closed=1"])
  assert_eq(pulled.val, 4)
  pulled.val = 0
  assert_eq(
    src().take_until_async(x => ok(x == 3)).run_collect(),
    ok([1, 2, 3]),
  )
  assert_eq(pulled.val, 3)
  assert_eq(
    src()
    .take_while_async(x => {
      if x == 3 {
        @Concurrent.Outcome::Failure("pred failed")
      } else {
        ok(true)
      }
    })
    .run_collect(),
    @Concurrent.Outcome::Failure("pred failed"),
  )
  assert_eq(
    src()
    .take_until_async(_ => raise Failure("pred raised"))
    .run_collect()
    .is_defect(),
    true,
  )
  let evals : Ref[Int32] = { val: 0, }
  assert_eq(
    ints([1, 2, 3, 1, 2])
    .drop_while_async(x => {
      evals.val = evals.val + 1
      ok(x < 3)
    })
    .run_collect(),
    ok([3, 1, 2]),
  )
  assert_eq(evals.val, 3)
  assert_eq(
    ints([1, 2, 3, 1, 2]).drop_until_async(x => ok(x == 3)).run_collect(),
    ok([1, 2]),
  )
  assert_eq(
    ints([1, 2])
    .drop_until_async(_ => @Concurrent.Outcome::Failure("d"))
    .run_collect(),
    @Concurrent.Outcome::Failure("d"),
  )
  assert_eq(
    ints([1, 2])
    .drop_while_async(_ => @Concurrent.Outcome::Failure("dw"))
    .run_collect(),
    @Concurrent.Outcome::Failure("dw"),
  )
  pulled.val = 0
  assert_eq(
    src()
    .take_while_filter(x => if x < 3 { Some("n\{x}") } else { None })
    .run_collect(),
    ok(["n1", "n2"]),
  )
  assert_eq(pulled.val, 3)
  assert_eq(
    ints([1, 2, 3, 1])
    .drop_while_filter(x => if x < 3 { Some(()) } else { None })
    .run_collect(),
    ok([3, 1]),
  )
  assert_eq(
    ints([1, 2, 3, 4])
    .filter_map_async(x => ok(if x % 2 == 0 { Some(x * 10) } else { None }))
    .run_collect(),
    ok([20, 40]),
  )
  assert_eq(
    ints([1, 2, 3, 4])
    .filter_map_async(x => {
      if x == 3 {
        @Concurrent.Outcome::Failure("fm")
      } else {
        ok(Some(x))
      }
    })
    .run_collect(),
    @Concurrent.Outcome::Failure("fm"),
  )
}

///|
async test "v4 changes_with(_async) / flatten_take / flatten / flatten_async" {
  assert_eq(
    ints([1, 1, 2, 12, 3, 3, 13])
    .changes_with((a, b) => a % 10 == b % 10)
    .run_collect(),
    ok([1, 2, 3]),
  )
  assert_eq(
    ints([1, 1, 2, 2, 1]).changes_with_async((a, b) => ok(a == b)).run_collect(),
    ok([1, 2, 1]),
  )
  assert_eq(
    ints([1, 1, 2])
    .changes_with_async((_, _) => @Concurrent.Outcome::Failure("eq failed"))
    .run_collect(),
    @Concurrent.Outcome::Failure("eq failed"),
  )
  let takes : Array[@Stream.Take[Int32, String]] = [
    @Stream.Take::chunk([1, 2][:]),
    @Stream.Take::single(3),
    @Stream.Take::end(),
    @Stream.Take::single(4),
  ]
  let ts : @Stream.Stream[@Stream.Take[Int32, String], String] = @Stream.Stream::from_view(
    takes[:],
    chunk_size=1,
  )
  assert_eq(ts.flatten_take().run_collect(), ok([1, 2, 3]))
  let takes2 : Array[@Stream.Take[Int32, String]] = [
    @Stream.Take::single(1),
    @Stream.Take::fail("take failed"),
    @Stream.Take::single(2),
  ]
  let seen : Array[Int32] = []
  let ts2 : @Stream.Stream[@Stream.Take[Int32, String], String] = @Stream.Stream::from_view(
    takes2[:],
  )
  assert_eq(
    ts2.flatten_take().tap(x => seen.push(x)).run_collect(),
    @Concurrent.Outcome::Failure("take failed"),
  )
  assert_eq(seen, [1])
  // flatten sequential keeps order and finalizes each inner before the next
  let log : Array[String] = []
  let nested : @Stream.Stream[@Stream.Stream[Int32, String], String] = @Stream.Stream::from_view(
    [tracked([1, 2], log, "a"), tracked([3], log, "b")][:],
  )
  assert_eq(
    nested.flatten().tap(x => log.push("e\{x}")).run_collect(),
    ok([1, 2, 3]),
  )
  assert_eq(log, ["e1", "e2", "a", "e3", "b"])
  log.clear()
  let conc = nested.flatten(max_concurrency=2).run_collect()
  assert_eq(conc.map(a => a.length()), ok(3))
  assert_eq(log.length(), 2)
  // early exit of a concurrent flatten finalizes every inner stream exactly once
  log.clear()
  let endless : @Stream.Stream[@Stream.Stream[Int32, String], String] = @Stream.Stream::from_view(
    [
      @Stream.Stream::repeat_value(1).ensuring(() => log.push("x")),
      @Stream.Stream::repeat_value(2).ensuring(() => log.push("y")),
    ][:],
  )
  assert_eq(endless.flatten(max_concurrency=2).take(5).run_count(), ok(5))
  log.sort()
  assert_eq(log, ["x", "y"])
  let effects : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => ok(1),
    () => ok(2),
    () => @Concurrent.Outcome::Failure("third"),
  ]
  let es : @Stream.Stream[
    async () -> @Concurrent.Outcome[Int32, String],
    String,
  ] = @Stream.Stream::from_view(effects[:])
  assert_eq(es.take(2).flatten_async().run_collect(), ok([1, 2]))
  assert_eq(
    es.flatten_async().run_collect(),
    @Concurrent.Outcome::Failure("third"),
  )
}

///|
async test "v4 cross / zip_left / zip_right / zip_latest_with / intersperse_affixes / when" {
  assert_eq(
    ints([1, 2]).cross(ints([10, 20])).run_collect(),
    ok([(1, 10), (1, 20), (2, 10), (2, 20)]),
  )
  assert_eq(
    ints([1, 2]).cross_with(ints([10, 20]), (a, b) => a + b).run_collect(),
    ok([11, 21, 12, 22]),
  )
  assert_eq(
    ints([1, 2])
    .cross_with(@Stream.Stream::fail("right"), (a, b) => a + b)
    .run_collect(),
    @Concurrent.Outcome::Failure("right"),
  )
  assert_eq(ints([1, 2, 3]).zip_left(ints([7, 8])).run_collect(), ok([1, 2]))
  assert_eq(ints([1, 2, 3]).zip_right(ints([7, 8])).run_collect(), ok([7, 8]))
  let zl = ints([1]).zip_latest_with(ints([10]), (a, b) => a + b).run_collect()
  assert_eq(zl, ok([11]))
  assert_eq(
    ints([1, 2, 3])
    .intersperse_affixes(start=-1, middle=0, end=-2)
    .run_collect(),
    ok([-1, 1, 0, 2, 0, 3, -2]),
  )
  let empty : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(
    empty.intersperse_affixes(start=-1, middle=0, end=-2).run_collect(),
    ok([-1, -2]),
  )
  let opened : Ref[Int32] = { val: 0, }
  let guarded = ints([1, 2]).tap(_ => opened.val = opened.val + 1)
  assert_eq(guarded.when(() => ok(true)).run_collect(), ok([1, 2]))
  opened.val = 0
  assert_eq(guarded.when(() => ok(false)).run_collect(), ok([]))
  assert_eq(opened.val, 0)
  assert_eq(
    guarded.when(() => @Concurrent.Outcome::Failure("cond")).run_collect(),
    @Concurrent.Outcome::Failure("cond"),
  )
}

///|
async test "v4 forever / repeat_elements" {
  let log : Array[String] = []
  let runs : Ref[Int32] = { val: 0, }
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::suspend(() => {
    runs.val = runs.val + 1
    let k = runs.val
    ints([k]).ensuring(() => log.push("close\{k}"))
  })
  assert_eq(src.forever().take(3).run_collect(), ok([1, 2, 3]))
  // each repetition is closed before the next starts; the last one on early exit
  assert_eq(log, ["close1", "close2", "close3"])
  // failure ends the loop
  let n : Ref[Int32] = { val: 0, }
  let flaky : @Stream.Stream[Int32, String] = @Stream.Stream::suspend(() => {
    n.val = n.val + 1
    if n.val == 3 {
      @Stream.Stream::fail("third run")
    } else {
      ints([n.val])
    }
  })
  let seen : Array[Int32] = []
  assert_eq(
    flaky.forever().tap(x => seen.push(x)).run_drain(),
    @Concurrent.Outcome::Failure("third run"),
  )
  assert_eq(seen, [1, 2])
  // an empty stream repeated forever stays cancellable
  @async.with_task_group(group => {
    let e : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
    let t = group.spawn(() => e.forever().run_drain())
    settle()
    t.cancel()
    settle()
  })
  // repeat_elements on a virtual clock
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  assert_eq(
    ints([1, 2])
    .repeat_elements(@Schedule.StepSchedule::recurs(2), clock~)
    .run_collect(),
    ok([1, 1, 1, 2, 2, 2]),
  )
  @async.with_task_group(group => {
    let out : Array[Int32] = []
    let t = group.spawn(() => {
      ints([7, 8])
      .repeat_elements(@Schedule.StepSchedule::spaced(50L), clock~)
      .take(4)
      .tap(x => out.push(x))
      .run_drain()
    })
    settle()
    assert_eq(out, [7])
    ignore(tc.adjust(50L))
    settle()
    assert_eq(out, [7, 7])
    ignore(tc.adjust(100L))
    settle()
    ignore(tc.adjust(50L))
    settle()
    assert_eq(t.wait(), ok(()))
    assert_eq(out, [7, 7, 7, 7])
  })
}

///|
async test "v4 error recovery: catch_defect / catch_if / catch_cause_if / or_else_succeed / or_else_if_empty / or_die / ignore / ignore_cause" {
  let log : Array[String] = []
  let dying = tracked([1], log, "up").concat(@Stream.Stream::die("bug"))
  assert_eq(
    dying.catch_defect(d => ints([d.message.length()])).run_collect(),
    ok([1, 3]),
  )
  let failing = ints([1]).concat(@Stream.Stream::fail("typed"))
  assert_eq(
    failing.catch_defect(_ => ints([0])).run_collect(),
    @Concurrent.Outcome::Failure("typed"),
  )
  assert_eq(
    failing.catch_if(e => e == "typed", _ => ints([9])).run_collect(),
    ok([1, 9]),
  )
  assert_eq(
    failing.catch_if(e => e == "other", _ => ints([9])).run_collect(),
    @Concurrent.Outcome::Failure("typed"),
  )
  assert_true(
    dying.catch_if(_ => true, _ => ints([9])).run_collect().is_defect(),
  )
  assert_eq(
    failing
    .catch_cause_if(c => c.find_fail() is Some("typed"), _ => ints([8]))
    .run_collect(),
    ok([1, 8]),
  )
  assert_eq(
    failing.catch_cause_if(_ => false, _ => ints([8])).run_collect(),
    @Concurrent.Outcome::Failure("typed"),
  )
  let oes : @Concurrent.Outcome[Array[Int32], Unit] = failing
    .or_else_succeed(e => e.length())
    .run_collect()
  assert_eq(oes, @Concurrent.Outcome::Success([1, 5]))
  // or_else_if_empty
  let empty : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  log.clear()
  assert_eq(
    empty
    .ensuring(() => log.push("primary closed"))
    .or_else_if_empty(() => {
      log.push("fallback built")
      ints([4, 5])
    })
    .run_collect(),
    ok([4, 5]),
  )
  assert_eq(log, ["primary closed", "fallback built"])
  let built : Ref[Bool] = { val: false, }
  assert_eq(
    ints([1])
    .or_else_if_empty(() => {
      built.val = true
      ints([4])
    })
    .run_collect(),
    ok([1]),
  )
  assert_false(built.val)
  let fe : @Stream.Stream[Int32, String] = @Stream.Stream::fail(
    "not empty, failed",
  )
  assert_eq(
    fe.or_else_if_empty(() => ints([4])).run_collect(),
    @Concurrent.Outcome::Failure("not empty, failed"),
  )
  // or_die
  let od : @Concurrent.Outcome[Array[Int32], Unit] = failing
    .or_die(render=e => "fatal:\{e}")
    .run_collect()
  match od {
    Defect(d) => assert_eq(d.message, "fatal:typed")
    other => fail("expected defect, got \{other}")
  }
  let od2 : @Concurrent.Outcome[Array[Int32], Unit] = ints([1, 2])
    .or_die()
    .run_collect()
  assert_eq(od2, @Concurrent.Outcome::Success([1, 2]))
  // ignore / ignore_cause
  let ig : @Concurrent.Outcome[Array[Int32], Unit] = failing
    .ignore()
    .run_collect()
  assert_eq(ig, @Concurrent.Outcome::Success([1]))
  let ig2 : @Concurrent.Outcome[Array[Int32], Unit] = dying
    .ignore()
    .run_collect()
  assert_true(ig2.is_defect())
  let ic : @Concurrent.Outcome[Array[Int32], Unit] = dying
    .ignore_cause()
    .run_collect()
  assert_eq(ic, @Concurrent.Outcome::Success([1]))
  let interrupted : @Stream.Stream[Int32, String] = @Stream.Stream::fail_cause(
    @Concurrent.Cause::interrupt(UserRequested("stop")),
  )
  let ic2 : @Concurrent.Outcome[Array[Int32], Unit] = interrupted
    .ignore_cause()
    .run_collect()
  assert_true(ic2.is_interrupted())
}

///|
async test "v4 taps and lifecycle hooks: tap_cause / tap_defect / tap_both / on_start / on_first / on_end / on_error" {
  let log : Array[String] = []
  let failing = ints([1, 2]).concat(@Stream.Stream::fail("typed"))
  assert_eq(
    failing
    .tap_cause(c => {
      log.push("cause:\{c.all_failures().length()}")
      ok(())
    })
    .run_collect(),
    @Concurrent.Outcome::Failure("typed"),
  )
  assert_eq(log, ["cause:1"])
  assert_eq(
    failing
    .tap_cause(_ => @Concurrent.Outcome::Failure("tap failed"))
    .run_collect(),
    @Concurrent.Outcome::Failure("tap failed"),
  )
  log.clear()
  assert_eq(
    ints([1])
    .tap_cause(_ => {
      log.push("never")
      ok(())
    })
    .run_collect(),
    ok([1]),
  )
  assert_eq(log, [])
  let dying = ints([1]).concat(@Stream.Stream::die("bug"))
  assert_true(
    dying
    .tap_defect(d => {
      log.push("defect:\{d.message}")
      ok(())
    })
    .run_collect()
    .is_defect(),
  )
  assert_eq(log, ["defect:bug"])
  log.clear()
  assert_eq(
    failing
    .tap_defect(_ => {
      log.push("never")
      ok(())
    })
    .run_collect(),
    @Concurrent.Outcome::Failure("typed"),
  )
  assert_eq(log, [])
  assert_eq(
    failing
    .tap_both(
      on_element=x => {
        log.push("el:\{x}")
        ok(())
      },
      on_error=e => {
        log.push("err:\{e}")
        ok(())
      },
    )
    .run_collect(),
    @Concurrent.Outcome::Failure("typed"),
  )
  assert_eq(log, ["el:1", "el:2", "err:typed"])
  log.clear()
  assert_eq(
    ints([1, 2])
    .tap_both(
      on_element=x => {
        if x == 2 {
          @Concurrent.Outcome::Failure("el failed")
        } else {
          ok(())
        }
      },
      on_error=e => {
        log.push("err:\{e}")
        ok(())
      },
    )
    .run_collect(),
    @Concurrent.Outcome::Failure("el failed"),
  )
  // hooks
  log.clear()
  let hooked = ints([1, 2, 3])
    .tap(x => log.push("pull:\{x}"))
    .on_start(() => {
      log.push("start")
      ok(())
    })
    .on_first(x => {
      log.push("first:\{x}")
      ok(())
    })
    .on_end(() => {
      log.push("end")
      ok(())
    })
  assert_eq(log, [])
  assert_eq(hooked.run_collect(), ok([1, 2, 3]))
  assert_eq(log, ["start", "pull:1", "pull:2", "first:1", "pull:3", "end"])
  // on_end does not run on early exit or failure
  log.clear()
  assert_eq(hooked.take(1).run_collect(), ok([1]))
  assert_false(log.contains("end"))
  log.clear()
  assert_eq(
    failing
    .on_end(() => {
      log.push("end")
      ok(())
    })
    .run_collect(),
    @Concurrent.Outcome::Failure("typed"),
  )
  assert_eq(log, [])
  // failing hooks fail the stream
  let pulled : Ref[Int32] = { val: 0, }
  assert_eq(
    ints([1])
    .tap(_ => pulled.val = pulled.val + 1)
    .on_start(() => @Concurrent.Outcome::Failure("no start"))
    .run_collect(),
    @Concurrent.Outcome::Failure("no start"),
  )
  assert_eq(pulled.val, 0)
  assert_eq(
    ints([1])
    .on_first(_ => @Concurrent.Outcome::Failure("no first"))
    .run_collect(),
    @Concurrent.Outcome::Failure("no first"),
  )
  assert_eq(
    ints([1]).on_end(() => @Concurrent.Outcome::Failure("no end")).run_collect(),
    @Concurrent.Outcome::Failure("no end"),
  )
  // on_error: runs for failures and for interruption, not for success
  log.clear()
  assert_eq(
    failing
    .on_error(c => log.push("cleanup:\{c.all_failures().length()}"))
    .run_collect(),
    @Concurrent.Outcome::Failure("typed"),
  )
  assert_eq(log, ["cleanup:1"])
  log.clear()
  assert_eq(ints([1]).on_error(_ => log.push("never")).run_collect(), ok([1]))
  assert_eq(log, [])
  @async.with_task_group(group => {
    let nv : @Stream.Stream[Int32, String] = @Stream.Stream::never()
    let t = group.spawn(() => {
      nv.on_error(c => log.push("interrupted:\{c.has_interrupt()}")).run_drain()
    })
    settle()
    t.cancel()
    settle()
    assert_eq(log, ["interrupted:true"])
  })
}

///|
async test "v4 buffer_array / aggregate" {
  let log : Array[String] = []
  let produced : Ref[Int32] = { val: 0, }
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::range(
      0,
      1000,
      chunk_size=2,
    )
    .tap(_ => produced.val = produced.val + 1)
    .ensuring(() => log.push("up"))
  let sizes : Array[Int32] = []
  assert_eq(
    src
    .buffer_array(2)
    .map_chunks(c => {
      sizes.push(c.length())
      c.to_owned()
    })
    .take(4)
    .run_collect(),
    ok([0, 1, 2, 3]),
  )
  // chunk boundaries survive, the producer is bounded and finalized exactly once
  assert_eq(sizes[0], 2)
  assert_true(produced.val <= 12)
  assert_eq(log, ["up"])
  assert_eq(
    ints([1, 2, 3])
    .concat(@Stream.Stream::fail("up"))
    .buffer_array(4)
    .run_collect(),
    @Concurrent.Outcome::Failure("up"),
  )
  assert_eq(
    ints([1, 2, 3, 4, 5]).aggregate(@Stream.Sink::take(2)).run_collect(),
    ok([[1, 2], [3, 4], [5]]),
  )
  assert_eq(
    ints([1, 2, 3])
    .concat(@Stream.Stream::fail("agg"))
    .aggregate(@Stream.Sink::take(2))
    .run_collect(),
    @Concurrent.Outcome::Failure("agg"),
  )
}
