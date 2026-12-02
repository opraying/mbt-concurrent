///|
/// Let already-runnable tasks make progress without advancing any clock.
async fn settle() -> Unit {
  for _ in 0..<30 {
    @async.pause()
  }
}

///|
fn[A] tracked(
  items : Array[A],
  log : Array[String],
  name : String,
) -> @Stream.Stream[A, String] {
  @Stream.Stream::from_view(items[:], chunk_size=1).ensuring(() => {
    log.push(name)
  })
}

///|
async test "Stream::from_pull / to_pull: manual scope drives steps and finalizers exactly once" {
  let log : Array[String] = []
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_pull((
    scope,
    _group,
  ) => {
    ignore(
      scope.add_finalizer_or_run("res", exit => {
        log.push("released:\{exit}")
        Ok(())
      }),
    )
    let n : Ref[Int32] = { val: 0, }
    @Stream.Pull::new(() => {
      n.val = n.val + 1
      if n.val <= 2 {
        Emit([n.val])
      } else {
        End
      }
    })
  })
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let pull = s.to_pull(scope, group)
    assert_eq(pull.next(), @Stream.PullStep::Emit([1]))
    assert_eq(log, [])
    // early exit: closing the scope after one element releases the resource
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_eq(log, ["released:Succeeded"])
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_eq(log.length(), 1)
    // opening on a closed scope is a defect, not a hang
    let dead = s.to_pull(scope, group)
    match dead.next() {
      Halt(cause) => assert_true(cause.find_die() is Some(_))
      other => fail("expected Halt, got \{other}")
    }
    assert_eq(log.length(), 1)
  })
  // an open_fn that raises becomes a defect
  let bad : @Stream.Stream[Int32, String] = @Stream.Stream::from_pull((
    _scope,
    _group,
  ) => raise Failure("open exploded"))
  assert_true(bad.run_collect().is_defect())
  // a raising pull step becomes a defect as well
  let bad_step : @Stream.Stream[Int32, String] = @Stream.Stream::from_pull((
    _scope,
    _group,
  ) => @Stream.Pull::new(() => raise Failure("step exploded")))
  assert_true(bad_step.run_collect().is_defect())
}

///|
async test "Pull::halt yields the cause once and then End" {
  let p : @Stream.Pull[Int32, String] = @Stream.Pull::halt(
    @Concurrent.Cause::fail("boom"),
  )
  assert_eq(p.next(), @Stream.PullStep::Halt(@Concurrent.Cause::fail("boom")))
  assert_eq(p.next(), @Stream.PullStep::End)
  assert_eq(p.next(), @Stream.PullStep::End)
}

///|
async test "Stream::run_with_cause: lossless cause incl. parallel failures and cleanup failures" {
  let multi : @Concurrent.Cause[String] = @Concurrent.Cause::fail("c1").append_reason(
    Fail("c2"),
  )
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(1).concat(
    @Stream.Stream::fail_cause(multi),
  )
  let (out, cause) = s.run_with_cause(@Stream.Sink::collect_all())
  assert_eq(out.primary_error(), Some("c1"))
  assert_eq(cause.all_failures(), ["c1", "c2"])
  // success: empty cause
  let ok : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 3)
  let (out2, cause2) = ok.run_with_cause(@Stream.Sink::count())
  assert_eq(out2, @Concurrent.Outcome::Success(3))
  assert_true(cause2.is_empty())
  // a failing finalizer is reported in the cause and never lost
  let leaky : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 3).on_exit(_exit => {
      Err("close failed")
    },
  )
  let (_, cause3) = leaky.run_with_cause(@Stream.Sink::count())
  assert_eq(cause3.all_cleanup_failures().length(), 1)
  let leaky_fail : @Stream.Stream[Int32, String] = @Stream.Stream::fail("x").on_exit(_exit => {
      Err("close failed")
    },
  )
  let (out4, cause4) = leaky_fail.run_with_cause(@Stream.Sink::count())
  assert_eq(out4.primary_error(), Some("x"))
  assert_eq(out4.cleanup_failures().length(), 1)
  assert_eq(cause4.all_failures(), ["x"])
  assert_eq(cause4.all_cleanup_failures().length(), 1)
}

///|
fn doubling_channel() -> @Stream.Channel[
  Int32,
  Int32,
  String,
  String,
  Unit,
  Unit,
] {
  @Stream.Channel::from_pull((_scope, _group, input) => {
    async fn() noraise {
      match input.next() {
        Emit(chunk) => Emit(chunk.map(x => x * 2))
        Done(_) => Done(())
        Halt(c) => Halt(c)
      }
    }
  })
}

///|
async test "Stream::pipe_through_channel: transforms, propagates upstream failure, early exit finalizes upstream" {
  let log : Array[String] = []
  let out = tracked([1, 2, 3], log, "up")
    .pipe_through_channel(doubling_channel())
    .run_collect()
  assert_eq(out, @Concurrent.Outcome::Success([2, 4, 6]))
  assert_eq(log, ["up"])
  // upstream failure flows through the channel unchanged
  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(1).concat(
    @Stream.Stream::fail("up-failed"),
  )
  assert_eq(
    failing.pipe_through_channel(doubling_channel()).run_collect(),
    @Concurrent.Outcome::Failure("up-failed"),
  )
  // early termination downstream
  let log2 : Array[String] = []
  let pulled : Ref[Int32] = { val: 0, }
  let early = tracked([1, 2, 3, 4, 5], log2, "up")
    .tap(_ => pulled.val = pulled.val + 1)
    .pipe_through_channel(doubling_channel())
    .take(2)
    .run_collect()
  assert_eq(early, @Concurrent.Outcome::Success([2, 4]))
  assert_eq(log2, ["up"])
  assert_true(pulled.val <= 3)
}

///|
async test "Stream::pipe_through: repeatedly applies the sink (transduce semantics)" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4, 5][:],
    chunk_size=3,
  )
  assert_eq(
    s.pipe_through(@Stream.Sink::take(2)).run_collect(),
    @Concurrent.Outcome::Success([[1, 2], [3, 4], [5]]),
  )
  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3][:],
  ).concat(@Stream.Stream::fail("bad"))
  assert_eq(
    failing.pipe_through(@Stream.Sink::take(2)).run_collect(),
    @Concurrent.Outcome::Failure("bad"),
  )
}

///|
async test "Stream::halt_after / interrupt_after on a TestClock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let log : Array[String] = []
  // a slow source: one element every 10 virtual ms
  let slow : () -> @Stream.Stream[Int32, String] = () => {
    @Stream.Stream::unfold_async(0, n => {
      if clock.sleep_ms(10L) {
        @Concurrent.Outcome::Success(Some((n, n + 1)))
      } else {
        @Concurrent.Outcome::Interrupted(UserRequested("sleep cancelled"))
      }
    }).ensuring(() => log.push("closed"))
  }
  @async.with_task_group(group => {
    // halt_after: the in-flight pull is allowed to finish
    let halted = group.spawn(() => slow().halt_after(25L, clock~).run_collect())
    for _ in 0..<10 {
      settle()
      ignore(tc.adjust(5L))
    }
    settle()
    assert_eq(halted.wait(), @Concurrent.Outcome::Success([0, 1, 2]))
    assert_eq(log, ["closed"])
    // interrupt_after: the in-flight pull is cut
    log.clear()
    let cut = group.spawn(() => {
      slow().interrupt_after(25L, clock~).run_collect()
    })
    for _ in 0..<10 {
      settle()
      ignore(tc.adjust(5L))
    }
    settle()
    assert_eq(cut.wait(), @Concurrent.Outcome::Success([0, 1]))
    assert_eq(log, ["closed"])
  })
  // an upstream that ends first cancels the timer (no pending waiter left behind)
  let quick : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 3)
  assert_eq(
    quick.interrupt_after(1000L, clock~).run_collect(),
    @Concurrent.Outcome::Success([0, 1, 2]),
  )
  assert_eq(
    quick.halt_after(1000L, clock~).run_collect(),
    @Concurrent.Outcome::Success([0, 1, 2]),
  )
  settle()
  assert_eq(tc.pending_count(), 0)
}

///|
async test "Stream::paginate_async: pages, laziness, failure" {
  let calls : Array[Int32] = []
  let pages : @Stream.Stream[Int32, String] = @Stream.Stream::paginate_async(
    0,
    page => {
      calls.push(page)
      let next : Int32? = if page < 3 { Some(page + 1) } else { None }
      @Concurrent.Outcome::Success(([page * 10, page * 10 + 1], next))
    },
  )
  assert_eq(
    pages.run_collect(),
    @Concurrent.Outcome::Success([0, 1, 10, 11, 20, 21, 30, 31]),
  )
  assert_eq(calls, [0, 1, 2, 3])
  calls.clear()
  // early exit never fetches pages that are not needed
  assert_eq(
    pages.take(3).run_collect(),
    @Concurrent.Outcome::Success([0, 1, 10]),
  )
  assert_eq(calls, [0, 1])
  // empty pages are skipped but pagination continues
  let sparse : @Stream.Stream[Int32, String] = @Stream.Stream::paginate_async(
    0,
    page => {
      let items : Array[Int32] = if page % 2 == 0 { [] } else { [page] }
      let next : Int32? = if page < 4 { Some(page + 1) } else { None }
      @Concurrent.Outcome::Success((items, next))
    },
  )
  assert_eq(sparse.run_collect(), @Concurrent.Outcome::Success([1, 3]))
  // failure keeps what was emitted before and halts
  let seen : Array[Int32] = []
  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::paginate_async(
    0,
    page => {
      if page == 2 {
        @Concurrent.Outcome::Failure("page 2 down")
      } else {
        @Concurrent.Outcome::Success(([page], Some(page + 1)))
      }
    },
  )
  assert_eq(
    failing.tap(x => seen.push(x)).run_collect(),
    @Concurrent.Outcome::Failure("page 2 down"),
  )
  assert_eq(seen, [0, 1])
}

///|
async test "Stream::partition_either: routes, fails both sides, scope close stops the pump" {
  let log : Array[String] = []
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let (evens, odds) = tracked([1, 2, 3, 4, 5, 6], log, "up").partition_either(
      scope,
      group,
      x => {
        let r : Result[Int32, String] = if x % 2 == 0 {
          Ok(x)
        } else {
          Err("odd:\{x}")
        }
        @Concurrent.Outcome::Success(r)
      },
    )
    let l = group.spawn(() => evens.run_collect())
    let r = group.spawn(() => odds.run_collect())
    assert_eq(l.wait(), @Concurrent.Outcome::Success([2, 4, 6]))
    assert_eq(
      r.wait(),
      @Concurrent.Outcome::Success(["odd:1", "odd:3", "odd:5"]),
    )
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_eq(log, ["up"])
  })
  // classifier failure reaches both branches
  let scope2 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 10)
    let (a, b) : (@Stream.Stream[Int32, String], @Stream.Stream[Int32, String]) = src.partition_either(
      scope2,
      group,
      x => {
        if x == 3 {
          @Concurrent.Outcome::Failure("classify failed")
        } else {
          @Concurrent.Outcome::Success(Ok(x))
        }
      },
    )
    let l = group.spawn(() => a.run_collect())
    let r = group.spawn(() => b.run_collect())
    assert_eq(l.wait(), @Concurrent.Outcome::Failure("classify failed"))
    assert_eq(r.wait(), @Concurrent.Outcome::Failure("classify failed"))
    ignore(scope2.close_sequential(Succeeded, 1000))
  })
  // closing the scope while the pump is blocked on back-pressure releases upstream
  let log3 : Array[String] = []
  let scope3 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let produced : Ref[Int32] = { val: 0, }
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::repeat_value(1)
      .tap(_ => produced.val = produced.val + 1)
      .ensuring(() => log3.push("up"))
    let (a, _b) : (@Stream.Stream[Int32, String], @Stream.Stream[Int32, String]) = src.partition_either(
      scope3,
      group,
      x => @Concurrent.Outcome::Success(Ok(x)),
      buffer_size=2,
    )
    assert_eq(a.take(1).run_collect(), @Concurrent.Outcome::Success([1]))
    settle()
    // bounded: the pump cannot run away from its consumers
    assert_true(produced.val <= 8)
    ignore(scope3.close_sequential(Succeeded, 1000))
    settle()
    assert_eq(log3, ["up"])
  })
}

///|
async test "Stream::repeat_effect: repeats until failure, lazily" {
  let n : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::repeat_effect(() => {
    n.val = n.val + 1
    if n.val > 4 {
      @Concurrent.Outcome::Failure("exhausted")
    } else {
      @Concurrent.Outcome::Success(n.val)
    }
  })
  assert_eq(s.take(2).run_collect(), @Concurrent.Outcome::Success([1, 2]))
  assert_eq(n.val, 2)
  let seen : Array[Int32] = []
  assert_eq(
    s.tap(x => seen.push(x)).run_drain(),
    @Concurrent.Outcome::Failure("exhausted"),
  )
  assert_eq(seen, [3, 4])
  // a raising effect is a defect, not a crash
  let d : @Stream.Stream[Int32, String] = @Stream.Stream::repeat_effect(() => {
    raise Failure("kaboom")
  })
  assert_true(d.run_drain().is_defect())
}

///|
async test "Stream::repeat_schedule: repetitions, per-repetition finalizers, virtual delays" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let log : Array[String] = []
  let runs : Ref[Int32] = { val: 0, }
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::unwrap(() => {
    runs.val = runs.val + 1
    let k = runs.val
    @Concurrent.Outcome::Success(
      @Stream.Stream::from_view([k * 10, k * 10 + 1][:])
      .tap(x => log.push("emit:\{x}"))
      .ensuring(() => log.push("close:\{k}")),
    )
  })
  // recurs(2): the original run plus two repetitions
  assert_eq(
    src.repeat_schedule(@Schedule.StepSchedule::recurs(2), clock~).run_collect(),
    @Concurrent.Outcome::Success([10, 11, 20, 21, 30, 31]),
  )
  // each repetition is finalized before the next one starts
  assert_eq(log, [
    "emit:10", "emit:11", "close:1", "emit:20", "emit:21", "close:2", "emit:30",
    "emit:31", "close:3",
  ])
  // spaced schedule sleeps on the injected clock between repetitions
  runs.val = 0
  log.clear()
  @async.with_task_group(group => {
    let t = group.spawn(() => {
      src
      .repeat_schedule(@Schedule.StepSchedule::spaced(100L), clock~)
      .take(5)
      .run_collect()
    })
    settle()
    assert_eq(runs.val, 1)
    ignore(tc.adjust(99L))
    settle()
    assert_eq(runs.val, 1)
    ignore(tc.adjust(1L))
    settle()
    assert_eq(runs.val, 2)
    ignore(tc.adjust(100L))
    settle()
    assert_eq(t.wait(), @Concurrent.Outcome::Success([10, 11, 20, 21, 30]))
  })
  assert_eq(log.filter(l => l.has_prefix("close")), [
    "close:1", "close:2", "close:3",
  ])
  // failure stops repetition
  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(1).concat(
    @Stream.Stream::fail("stop"),
  )
  assert_eq(
    failing
    .repeat_schedule(@Schedule.StepSchedule::recurs(5), clock~)
    .run_collect(),
    @Concurrent.Outcome::Failure("stop"),
  )
}

///|
async test "Stream::distributed_with: routing, independent early exit, single upstream finalization" {
  let log : Array[String] = []
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let parts = tracked([0, 1, 2, 3, 4, 5, 6, 7, -1], log, "up").distributed_with(
      3,
      x => x,
      scope,
      group,
    )
    assert_eq(parts.length(), 3)
    let t0 = group.spawn(() => parts[0].run_collect())
    let t1 = group.spawn(() => parts[1].take(1).run_collect())
    let t2 = group.spawn(() => parts[2].run_collect())
    assert_eq(t0.wait(), @Concurrent.Outcome::Success([0, 3, 6]))
    // partition 1 leaves early without stalling its siblings
    assert_eq(t1.wait(), @Concurrent.Outcome::Success([1]))
    // negative keys wrap into range
    assert_eq(t2.wait(), @Concurrent.Outcome::Success([2, 5, -1]))
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_eq(log, ["up"])
  })
  // upstream failure reaches every partition
  let scope2 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 4).concat(
      @Stream.Stream::fail("up-failed"),
    )
    let parts = src.distributed_with(2, x => x, scope2, group)
    let t0 = group.spawn(() => parts[0].run_collect())
    let t1 = group.spawn(() => parts[1].run_collect())
    assert_eq(t0.wait(), @Concurrent.Outcome::Failure("up-failed"))
    assert_eq(t1.wait(), @Concurrent.Outcome::Failure("up-failed"))
    ignore(scope2.close_sequential(Succeeded, 1000))
  })
  // back-pressure + scope close with nobody consuming
  let log3 : Array[String] = []
  let scope3 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let produced : Ref[Int32] = { val: 0, }
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::repeat_value(1)
      .tap(_ => produced.val = produced.val + 1)
      .ensuring(() => log3.push("up"))
    let parts = src.distributed_with(2, x => x, scope3, group, buffer_size=2)
    settle()
    assert_true(produced.val <= 4)
    assert_eq(parts.length(), 2)
    ignore(scope3.close_sequential(Succeeded, 1000))
    assert_eq(log3, ["up"])
  })
  // n <= 0
  let scope4 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 4)
    assert_eq(src.distributed_with(0, x => x, scope4, group).length(), 0)
  })
}

///|
async test "Channel::from_pull / to_pull: manual wiring, done value, closed scope" {
  let ch : @Stream.Channel[Int32, Int32, String, String, Int32, Unit] = @Stream.Channel::from_pull((
      scope,
      _group,
      input,
    ) => {
      let total : Ref[Int32] = { val: 0, }
      ignore(scope.add_finalizer_or_run("chan", _exit => Ok(())))
      async fn() noraise {
        match input.next() {
          Emit(chunk) => {
            for x in chunk {
              total.val = total.val + x
            }
            Emit(chunk.map(x => x + 1))
          }
          Done(_) => Done(total.val)
          Halt(c) => Halt(c)
        }
      }
    },
  )
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
      chunk_size=2,
    )
    let input = @Stream.ChannelInput::from_pull(src.to_pull(scope, group), ())
    let pull = ch.to_pull(scope, group, input)
    assert_eq(pull(), @Stream.ChannelStep::Emit([2, 3]))
    assert_eq(pull(), @Stream.ChannelStep::Emit([4]))
    assert_eq(pull(), @Stream.ChannelStep::Done(6))
    ignore(scope.close_sequential(Succeeded, 1000))
    let dead = ch.to_pull(scope, group, @Stream.ChannelInput::empty(()))
    match dead() {
      Halt(cause) => assert_true(cause.find_die() is Some(_))
      other => fail("expected Halt, got \{other}")
    }
  })
  // upstream failure is visible to the channel
  let scope2 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::fail("in-failed")
    let input = @Stream.ChannelInput::from_pull(src.to_pull(scope2, group), ())
    let pull = ch.to_pull(scope2, group, input)
    assert_eq(
      pull(),
      @Stream.ChannelStep::Halt(@Concurrent.Cause::fail("in-failed")),
    )
    ignore(scope2.close_sequential(Succeeded, 1000))
  })
}

///|
async test "Sink::drain / for_each_chunk / some and StreamEmitter::emit_chunk" {
  let seen : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4, 5][:],
    chunk_size=2,
  ).tap(_ => seen.val = seen.val + 1)
  assert_eq(s.run(@Stream.Sink::drain()), @Concurrent.Outcome::Success(()))
  assert_eq(seen.val, 5)
  let failing : @Stream.Stream[Int32, String] = s.concat(
    @Stream.Stream::fail("bad"),
  )
  assert_eq(
    failing.run(@Stream.Sink::drain()),
    @Concurrent.Outcome::Failure("bad"),
  )
  // for_each_chunk sees upstream chunk boundaries and stops on the first failure
  let sizes : Array[Int32] = []
  assert_eq(
    s.run(
      @Stream.Sink::for_each_chunk(chunk => {
        sizes.push(chunk.length())
        @Concurrent.Outcome::Success(())
      }),
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(sizes, [2, 2, 1])
  sizes.clear()
  seen.val = 0
  assert_eq(
    s.run(
      @Stream.Sink::for_each_chunk(chunk => {
        sizes.push(chunk.length())
        if sizes.length() == 2 {
          @Concurrent.Outcome::Failure("chunk rejected")
        } else {
          @Concurrent.Outcome::Success(())
        }
      }),
    ),
    @Concurrent.Outcome::Failure("chunk rejected"),
  )
  assert_eq(sizes, [2, 2])
  assert_eq(seen.val, 4)
  // some: true as soon as one element matches, false on empty / no match
  seen.val = 0
  assert_eq(
    s.run(@Stream.Sink::some(x => x == 2)),
    @Concurrent.Outcome::Success(true),
  )
  assert_true(seen.val <= 2)
  assert_eq(
    s.run(@Stream.Sink::some(x => x > 10)),
    @Concurrent.Outcome::Success(false),
  )
  let empty : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(
    empty.run(@Stream.Sink::some(_ => true)),
    @Concurrent.Outcome::Success(false),
  )
  // emit_chunk keeps chunks intact, ignores empty chunks, reports closure
  let after_end : Ref[Bool] = { val: true, }
  let chunks : Array[Int32] = []
  let cb : @Stream.Stream[Int32, String] = @Stream.Stream::callback(emitter => {
    assert_true(emitter.emit_chunk([1, 2, 3][:]))
    assert_true(emitter.emit_chunk([][:]))
    assert_true(emitter.emit_chunk([4][:]))
    emitter.end()
    after_end.val = emitter.emit_chunk([5][:])
  })
  assert_eq(
    cb
    .map_chunks(c => {
      chunks.push(c.length())
      c.to_owned()
    })
    .run_collect(),
    @Concurrent.Outcome::Success([1, 2, 3, 4]),
  )
  assert_eq(chunks, [3, 1])
  assert_false(after_end.val)
  // back-pressure: a bounded emitter cannot outrun a consumer that stopped
  let emitted : Ref[Int32] = { val: 0, }
  let cancelled_seen : Ref[Bool] = { val: false, }
  let pushy : @Stream.Stream[Int32, String] = @Stream.Stream::callback(
    emitter => {
      for i in 0..<100 {
        if !emitter.emit_chunk([i, i][:]) {
          cancelled_seen.val = emitter.is_cancelled()
          break
        }
        emitted.val = emitted.val + 1
      }
    },
    buffer_size=2,
  )
  assert_eq(pushy.take(2).run_collect(), @Concurrent.Outcome::Success([0, 0]))
  settle()
  assert_true(emitted.val <= 4)
}
