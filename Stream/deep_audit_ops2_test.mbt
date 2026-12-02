///|
async test "deep audit flat_map_concurrent inner failure cancels siblings and runs finalizers" {
  let log : Array[String] = []
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    3,
    chunk_size=1,
  )
  let r = s
    .flat_map_concurrent(
      i => {
        if i == 2 {
          @Stream.Stream::from_async(() => {
            @async.sleep(5)
            @Concurrent.Outcome::Failure("inner2")
          })
        } else {
          let n : @Stream.Stream[Int32, String] = @Stream.Stream::never()
          n.ensuring(() => log.push("fin\{i}"))
        }
      },
      max_concurrency=3,
    )
    .run_collect()
  assert_eq(r, @Concurrent.Outcome::Failure("inner2"))
  log.sort()
  assert_eq(log, ["fin0", "fin1"])
}

///|
async test "deep audit switch_map cancels previous inner" {
  let log : Array[String] = []
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  let out : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  @async.with_task_group(g => {
    let t = g.spawn(() => {
      out.val = @Stream.Stream::from_queue(q.as_dequeue())
        .switch_map(i => {
          let inner : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(i).concat(
            @Stream.Stream::never(),
          )
          inner.ensuring(() => log.push("fin\{i}"))
        })
        .take(2)
        .run_collect()
    })
    for _ in 0..<20 {
      @async.pause()
    }
    ignore(q.try_offer(1))
    for _ in 0..<20 {
      @async.pause()
    }
    ignore(q.try_offer(2))
    for _ in 0..<20 {
      @async.pause()
    }
    t.wait()
  })
  assert_eq(out.val, @Concurrent.Outcome::Success([1, 2]))
  log.sort()
  assert_eq(log, ["fin1", "fin2"])
}

///|
async test "deep audit buffer sliding and dropping" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    10,
    chunk_size=1,
  )
  match s.buffer(2, strategy=Sliding).run_collect() {
    Success(xs) => assert_true(xs.length() >= 2 && xs[xs.length() - 1] == 9)
    other => fail("\{other}")
  }
  match s.buffer(2, strategy=Dropping).run_collect() {
    Success(xs) => assert_true(xs.length() >= 2 && xs[0] == 0)
    other => fail("\{other}")
  }
  assert_eq(
    s.buffer(0).run_collect(),
    @Concurrent.Outcome::Success([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
  )
}

///|
async test "deep audit map_async raising becomes defect" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 3)
  let r = s
    .map_async(i => {
      if i == 1 {
        raise Failure("raised")
      }
      @Concurrent.Outcome::Success(i)
    })
    .run_collect()
  assert_true(r is Defect(_))
  let r2 = s
    .map_async(
      i => {
        if i == 1 {
          raise Failure("raised")
        }
        @Concurrent.Outcome::Success(i)
      },
      max_concurrency=2,
    )
    .run_collect()
  assert_true(r2 is Defect(_))
}

///|
async test "deep audit on_exit status" {
  let st : Array[@Concurrent.ExitStatus] = []
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::fail("e")
  ignore(
    s
    .on_exit(ex => {
      st.push(ex)
      Ok(())
    })
    .run_collect(),
  )
  let s2 : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 3)
  ignore(
    s2
    .on_exit(ex => {
      st.push(ex)
      Ok(())
    })
    .run_collect(),
  )
  ignore(
    s2
    .on_exit(ex => {
      st.push(ex)
      Ok(())
    })
    .take(1)
    .run_collect(),
  )
  assert_eq(st.length(), 3)
  assert_true(!(st[0] is Succeeded))
  assert_true(st[1] is Succeeded)
}

///|
async test "deep audit callback emitter" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::callback(
    em => {
      for i in 0..<5 {
        ignore(em.emit(i))
      }
      em.end()
    },
    buffer_size=2,
  )
  assert_eq(s.run_collect(), @Concurrent.Outcome::Success([0, 1, 2, 3, 4]))
  let f : @Stream.Stream[Int32, String] = @Stream.Stream::callback(em => {
    ignore(em.emit(1))
    em.fail("cbfail")
  })
  assert_eq(f.run_collect(), @Concurrent.Outcome::Failure("cbfail"))
  // take on infinite callback terminates
  let inf : @Stream.Stream[Int32, String] = @Stream.Stream::callback(
    em => {
      let mut i = 0
      while em.emit(i) {
        i += 1
      }
    },
    buffer_size=4,
  )
  assert_eq(inf.take(3).run_collect(), @Concurrent.Outcome::Success([0, 1, 2]))
}

///|
async test "deep audit to_queue / from_queue" {
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(2)
  @async.with_task_group(g => {
    let reader = g.spawn(() => {
      @Stream.Stream::from_queue(q.as_dequeue()).run_collect()
    })
    let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
      0,
      10,
      chunk_size=3,
    )
    assert_eq(
      s.to_queue(q.as_enqueue(), end_on_complete=true),
      @Concurrent.Outcome::Success(()),
    )
    assert_eq(
      reader.wait(),
      @Concurrent.Outcome::Success([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
    )
  })
  let q2 : @State.Queue[Int32, String] = @State.Queue::unbounded()
  ignore(q2.try_offer(1))
  ignore(q2.fail("qf"))
  let got : Array[Int32] = []
  let r = @Stream.Stream::from_queue(q2.as_dequeue()).run_for_each(x => {
    got.push(x)
    @Concurrent.Outcome::Success(())
  })
  assert_eq(r, @Concurrent.Outcome::Failure("qf"))
  assert_eq(got, [1])
}

///|
async test "deep audit group_by" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    9,
    chunk_size=2,
  )
  let r = s
    .group_by(x => @Concurrent.Outcome::Success((x % 3, x)), buffer_size=2)
    .flat_map_concurrent(kv => kv.1.map(v => (kv.0, v)), max_concurrency=3)
    .run_collect()
  match r {
    Success(xs) => {
      assert_eq(xs.length(), 9)
      for p in xs {
        assert_eq(p.0, p.1 % 3)
      }
    }
    other => fail("\{other}")
  }
}

///|
async test "deep audit partition" {
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(g => {
    let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
      0,
      10,
      chunk_size=3,
    )
    let (evens, odds) = s.partition(x => x % 2 == 0, scope, g, buffer_size=2)
    let te = g.spawn(() => evens.run_collect())
    let to = g.spawn(() => odds.run_collect())
    assert_eq(te.wait(), @Concurrent.Outcome::Success([0, 2, 4, 6, 8]))
    assert_eq(to.wait(), @Concurrent.Outcome::Success([1, 3, 5, 7, 9]))
    ignore(scope.close_sequential(Succeeded, 1000))
  })
}

///|
async test "deep audit peel" {
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(g => {
    let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
      0,
      6,
      chunk_size=4,
    )
    match s.peel(@Stream.Sink::take(2), scope, g) {
      Success((head, rest)) => {
        assert_eq(head, [0, 1])
        assert_eq(
          rest.run_collect(),
          @Concurrent.Outcome::Success([2, 3, 4, 5]),
        )
      }
      _ => fail("peel failed")
    }
    ignore(scope.close_sequential(Succeeded, 1000))
  })
}

///|
async test "deep audit merge_all completes and interleaves" {
  let ss : Array[@Stream.Stream[Int32, String]] = [
    @Stream.Stream::range(0, 5),
    @Stream.Stream::range(10, 15),
    @Stream.Stream::empty(),
  ]
  match @Stream.Stream::merge_all(ss[:], buffer_size=1).run_collect() {
    Success(xs) => {
      xs.sort()
      assert_eq(xs, [0, 1, 2, 3, 4, 10, 11, 12, 13, 14])
    }
    other => fail("\{other}")
  }
  let empty : Array[@Stream.Stream[Int32, String]] = []
  assert_eq(
    @Stream.Stream::merge_all(empty[:]).run_collect(),
    @Concurrent.Outcome::Success([]),
  )
}

///|
async test "deep audit retry resubscribes" {
  let attempts : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::suspend(() => {
    attempts.val += 1
    if attempts.val < 3 {
      @Stream.Stream::succeed(attempts.val).concat(
        @Stream.Stream::fail("again"),
      )
    } else {
      @Stream.Stream::succeed(100)
    }
  })
  let r = s.retry(@Schedule.StepSchedule::recurs(5)).run_collect()
  assert_eq(r, @Concurrent.Outcome::Success([1, 2, 100]))
}

///|
async test "deep audit timeout_fail with test clock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let log : Array[String] = []
  @async.with_task_group(g => {
    let t = g.spawn(() => {
      let n : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(1).concat(
        @Stream.Stream::never(),
      )
      n
      .ensuring(() => log.push("fin"))
      .timeout_fail(100L, () => "to", clock~)
      .run_collect()
    })
    for _ in 0..<20 {
      @async.pause()
    }
    ignore(tc.adjust(150L))
    for _ in 0..<20 {
      @async.pause()
    }
    assert_eq(t.wait(), @Concurrent.Outcome::Failure("to"))
  })
  assert_eq(log, ["fin"])
}

///|
async test "deep audit aggregate_within" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 7)
  match s.aggregate_within(@Stream.Sink::collect_all_n(3), 1000).run_collect() {
    Success(xs) => assert_eq(xs, [[0, 1, 2], [3, 4, 5], [6]])
    other => fail("\{other}")
  }
}

///|
async test "deep audit grouped_within" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 7)
  assert_eq(
    s.grouped_within(3, 1000).run_collect(),
    @Concurrent.Outcome::Success([[0, 1, 2], [3, 4, 5], [6]]),
  )
}

///|
async test "deep audit zip_latest" {
  let a : @Stream.Stream[Int32, String] = @Stream.Stream::from_view([1][:])
  let b : @Stream.Stream[String, String] = @Stream.Stream::from_view(["x"][:])
  assert_eq(
    a.zip_latest(b).run_collect(),
    @Concurrent.Outcome::Success([(1, "x")]),
  )
}

///|
async test "deep audit drain fork / merge_left" {
  let a : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 3)
  let b : @Stream.Stream[String, String] = @Stream.Stream::fail("bad")
  assert_eq(
    a.concat(@Stream.Stream::never()).merge_left(b).run_collect(),
    @Concurrent.Outcome::Failure("bad"),
  )
}

///|
async test "deep audit run_head interrupts producer pump" {
  let log : Array[String] = []
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::iterate(0, x => x + 1).ensuring(() => {
      log.push("fin")
    },
  )
  assert_eq(s.buffer(4).run_head(), @Concurrent.Outcome::Success(Some(0)))
  assert_eq(log, ["fin"])
  assert_eq(
    s
    .map_async(x => @Concurrent.Outcome::Success(x), max_concurrency=4)
    .take(2)
    .run_collect(),
    @Concurrent.Outcome::Success([0, 1]),
  )
  assert_eq(log, ["fin", "fin"])
}

///|
async test "deep audit distributed_with" {
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(g => {
    let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 10)
    let outs = s.distributed_with(2, x => x % 2, scope, g, buffer_size=2)
    let a = g.spawn(() => outs[0].run_collect())
    let b = g.spawn(() => outs[1].run_collect())
    assert_eq(a.wait(), @Concurrent.Outcome::Success([0, 2, 4, 6, 8]))
    assert_eq(b.wait(), @Concurrent.Outcome::Success([1, 3, 5, 7, 9]))
    ignore(scope.close_sequential(Succeeded, 1000))
  })
}
