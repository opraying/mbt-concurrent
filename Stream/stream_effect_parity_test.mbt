/// - **Overlay**: verification — Effect v4 parity tests for Stream, Sink, Channel, Pull, ChannelSchema, and streaming compression.

///|
async fn parity_settle(n~ : Int32 = 8) -> Unit noraise {
  for _ in 0..<n {
    @async.pause()
  }
}

///|
fn[A] p_ok(v : A) -> @Concurrent.Outcome[A, String] {
  @Concurrent.Outcome::Success(v)
}

///|
fn[A] p_fail(e : String) -> @Concurrent.Outcome[A, String] {
  @Concurrent.Outcome::Failure(e)
}

///|
fn[A] p_stream(
  xs : ArrayView[A],
  chunk_size~ : Int32 = 1,
) -> @Stream.Stream[A, String] {
  @Stream.Stream::from_view(xs, chunk_size~)
}

///|
fn p_random_bytes(length : Int32) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(length, b'\x00')
  let mut state : UInt32 = 0x9e3779b9U
  for i in 0..<length {
    state = state ^ (state << 13)
    state = state ^ (state >> 17)
    state = state ^ (state << 5)
    out[i] = (state & 0xffU).to_byte()
  }
  Bytes::from_array(out)
}

///|
fn p_split_chunks(bs : Bytes, size : Int32) -> Array[Bytes] {
  let out : Array[Bytes] = []
  let mut pos : Int32 = 0
  let n = bs.length()
  while pos < n {
    let end = if pos + size < n { pos + size } else { n }
    let len = end - pos
    let arr : FixedArray[Byte] = FixedArray::make(len, b'\x00')
    for i in 0..<len {
      arr[i] = bs[pos + i]
    }
    out.push(Bytes::from_array(arr))
    pos = end
  }
  out
}

///|
fn p_split_random_chunks(bs : Bytes) -> Array[Bytes] {
  let out : Array[Bytes] = []
  let mut pos : Int32 = 0
  let n = bs.length()
  let mut state : UInt32 = 0x12345678U
  while pos < n {
    state = state ^ (state << 13)
    state = state ^ (state >> 17)
    state = state ^ (state << 5)
    let step : Int32 = (state % 17U).reinterpret_as_int() + 1
    let end = if pos + step < n { pos + step } else { n }
    let len = end - pos
    let arr : FixedArray[Byte] = FixedArray::make(len, b'\x00')
    for i in 0..<len {
      arr[i] = bs[pos + i]
    }
    out.push(Bytes::from_array(arr))
    pos = end
  }
  out
}

///|
fn p_concat_bytes(chunks : Array[Bytes]) -> Bytes {
  let mut total : Int32 = 0
  for c in chunks {
    total = total + c.length()
  }
  let out : FixedArray[Byte] = FixedArray::make(total, b'\x00')
  let mut pos : Int32 = 0
  for c in chunks {
    for i in 0..<c.length() {
      out[pos] = c[i]
      pos = pos + 1
    }
  }
  Bytes::from_array(out)
}

// ============================================================================
// 1. Stream::peel & Sink leftovers (Effect v4 Stream.test.ts & Sink.test.ts)
// ============================================================================

///|
async test "effect parity: peel with take_while consumes and collect_all_while preserves the first failing element" {
  // Single chunk
  let scope1 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
      chunk_size=5,
    )
    // Effect Sink.takeWhile consumes the first failing element.
    match src.peel(@Stream.Sink::take_while(x => x < 3), scope1, group) {
      Success((peeled, rest)) => {
        assert_eq(peeled, [1, 2])
        assert_eq(rest.run_collect(), p_ok([4, 5]))
      }
      _ => fail("expected peel success")
    }
    ignore(scope1.close_sequential(Succeeded, 5000))
  })

  // Multi-chunk with boundary on chunk edge
  let scope2 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
      [[1, 2], [3], [4, 5]][:],
    )
    match src.peel(@Stream.Sink::collect_all_while(x => x < 3), scope2, group) {
      Success((peeled, rest)) => {
        assert_eq(peeled, [1, 2])
        assert_eq(rest.run_collect(), p_ok([3, 4, 5]))
      }
      _ => fail("expected multi-chunk peel success")
    }
    ignore(scope2.close_sequential(Succeeded, 5000))
  })
}

///|
async test "effect parity: peel with drop_while preserves first non-matching element" {
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
      [[1, 2], [3, 4], [5]][:],
    )
    match src.peel(@Stream.Sink::drop_while(x => x < 3), scope, group) {
      Success((_, rest)) => assert_eq(rest.run_collect(), p_ok([3, 4, 5]))
      _ => fail("expected drop_while peel success")
    }
    ignore(scope.close_sequential(Succeeded, 5000))
  })
}

///|
async test "effect parity: peel with fold_until and fold_weighted preserves exact leftovers" {
  let scope1 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
      chunk_size=5,
    )
    let sink : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::fold(
      0,
      acc => acc < 3,
      (acc, x) => acc + x,
    )
    match src.peel(sink, scope1, group) {
      Success((sum, rest)) => {
        assert_eq(sum, 3)
        assert_eq(rest.run_collect(), p_ok([3, 4, 5]))
      }
      _ => fail("expected fold_until peel success")
    }
    ignore(scope1.close_sequential(Succeeded, 5000))
  })

  let scope2 = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
      [2, 2, 3, 1][:],
      chunk_size=4,
    )
    let sink : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::fold_weighted(
      0,
      4L,
      x => x.to_int64(),
      (acc, x) => acc + x,
    )
    match src.peel(sink, scope2, group) {
      Success((sum, rest)) => {
        assert_eq(sum, 4)
        assert_eq(rest.run_collect(), p_ok([3, 1]))
      }
      _ => fail("expected fold_weighted peel success")
    }
    ignore(scope2.close_sequential(Succeeded, 5000))
  })
}

///|
async test "effect parity: peel propagates upstream errors and finalizes scope" {
  let acq : Ref[Int32] = { val: 0, }
  let fin : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let failing : @Stream.Stream[Int32, String] = @Stream.Stream::from_pull((
      s,
      g,
    ) => {
      acq.val = acq.val + 1
      ignore(
        s.add_finalizer_or_run("peel-fail-src", _ => {
          fin.val = fin.val + 1
          Ok(())
        }),
      )
      @Stream.Stream::fail("peel-boom").to_pull(s, g)
    })
    let sink : @Stream.Sink[Array[Int32], Int32, String] = @Stream.Sink::fold(
      [],
      _ => true,
      (acc, n) => {
        let next = acc.copy()
        next.push(n)
        next
      },
    )
    match failing.peel(sink, scope, group) {
      Failure(err) => assert_eq(err, "peel-boom")
      _ => fail("expected peel failure")
    }
    ignore(scope.close_sequential(Succeeded, 5000))
  })
  assert_eq(acq.val, 1)
  assert_eq(fin.val, 1)
}

///|
async test "effect parity: Sink::flat_map preserves first failing element from drop_while" {
  let sink : @Stream.Sink[Array[Int32], Int32, String] = @Stream.Sink::drop_while(x => {
      x < 3
    },
  ).flat_map(_ => @Stream.Sink::collect_all())
  assert_eq(
    @Stream.Stream::from_view([1, 2, 3, 4, 5][:], chunk_size=5).run(sink),
    p_ok([3, 4, 5]),
  )
  assert_eq(
    @Stream.Stream::from_arrays([[1], [2], [3], [4, 5]][:]).run(sink),
    p_ok([3, 4, 5]),
  )
  assert_eq(
    @Stream.Stream::from_view([5, 6][:], chunk_size=2).run(sink),
    p_ok([5, 6]),
  )
}

///|
async test "effect parity: Sink::flat_map keeps the failing element after collect_all_while and drops it after take_while_async" {
  let sink1 : @Stream.Sink[(Array[Int32], Array[Int32]), Int32, String] = @Stream.Sink::collect_all_while(x => {
      x < 4
    },
  ).flat_map(prefix => @Stream.Sink::collect_all().map(rest => (prefix, rest)))
  assert_eq(
    @Stream.Stream::from_arrays([[1, 2], [3, 4, 5], [6]][:]).run(sink1),
    p_ok(([1, 2, 3], [4, 5, 6])),
  )

  let sink2 : @Stream.Sink[(Array[Int32], Array[Int32]), Int32, String] = @Stream.Sink::take_while_async(x => {
      p_ok(x < 3)
    },
  ).flat_map(prefix => @Stream.Sink::collect_all().map(rest => (prefix, rest)))
  assert_eq(
    @Stream.Stream::from_view([1, 2, 3, 4][:], chunk_size=4).run(sink2),
    p_ok(([1, 2], [4])),
  )
}

///|
async test "effect parity: Sink::flat_map preserves leftovers across zero-consuming intermediate sinks" {
  // Ported from Sink.test.ts: "preserves leftovers when the next sink consumes no input"
  let sink1 : @Stream.Sink[Array[Int32], Int32, String] = @Stream.Sink::take(1)
    .flat_map(_ => @Stream.Sink::take(0))
    .flat_map(_ => @Stream.Sink::collect_all())
  assert_eq(
    @Stream.Stream::from_arrays([[1, 2, 3], [4, 5]][:]).run(sink1),
    p_ok([2, 3, 4, 5]),
  )

  // Nested predicate sink -> zero-consuming sink -> collect_all
  let sink2 : @Stream.Sink[Array[Int32], Int32, String] = @Stream.Sink::collect_all_while(x => {
        x < 3
      },
    )
    .flat_map(_ => @Stream.Sink::succeed(()))
    .flat_map(_ => @Stream.Sink::collect_all())
  assert_eq(
    @Stream.Stream::from_arrays([[1, 2, 3], [4, 5]][:]).run(sink2),
    p_ok([3, 4, 5]),
  )
}

///|
async test "effect parity: Sink::flat_map with head, fold_until, and empty input" {
  // Ported from Sink.test.ts: "flatMap - empty input / non-empty / with leftovers"
  let head_id : @Stream.Sink[Int32?, Int32, String] = @Stream.Sink::head().flat_map(
    @Stream.Sink::succeed,
  )
  let empty_ints : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(empty_ints.run(head_id), p_ok(None))
  assert_eq(p_stream([1, 2, 3][:]).run(head_id), p_ok(Some(1)))

  let head_and_count : @Stream.Sink[(Int32?, Int32), Int32, String] = @Stream.Sink::head().flat_map(h => {
      @Stream.Sink::count().map(c => (h, c))
    },
  )
  let multi : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3, 4, 5], [], [7, 8, 9, 10]][:],
  )
  assert_eq(multi.run(head_and_count), p_ok((Some(1), 8)))

  let fold_then_rest : @Stream.Sink[(Int32, Array[Int32]), Int32, String] = @Stream.Sink::fold(
    0,
    acc => acc < 6,
    (acc, x) => acc + x,
  ).flat_map(sum => @Stream.Sink::collect_all().map(rest => (sum, rest)))
  assert_eq(
    @Stream.Stream::from_view([1, 2, 3, 4, 5][:], chunk_size=5).run(
      fold_then_rest,
    ),
    p_ok((6, [4, 5])),
  )
}

// ============================================================================
// 2. Stream::switch_map (max_concurrency > 1 pruning & inner/outer failure)
// ============================================================================

///|
async test "effect parity: switch_map(max_concurrency=2) prunes early-completed inner without cancelling sibling" {
  let gate1 : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let gate2_done : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let inner1_cancelled : Ref[Bool] = { val: false, }

  let outer : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(1, n => {
    match n {
      1 => p_ok(Some((1, 2)))
      2 => {
        parity_settle(n=3)
        p_ok(Some((2, 3)))
      }
      3 => {
        // Wait until inner(2) finishes before emitting 3
        ignore(gate2_done.wait())
        parity_settle(n=4)
        p_ok(Some((3, 4)))
      }
      _ => p_ok(None)
    }
  })

  let result = outer
    .switch_map(
      n => {
        match n {
          1 =>
            // Slow sibling: waits on gate1, must NOT be cancelled when 3 arrives!
            @Stream.Stream::from_async(() => {
              ignore(gate1.wait())
              p_ok(100)
            }).on_exit(exit => {
              if exit is Interrupted(_) {
                inner1_cancelled.val = true
              }
              Ok(())
            })
          2 =>
            // Fast inner: completes immediately and signals gate2_done
            @Stream.Stream::from_async(() => {
              ignore(gate2_done.succeed(()))
              p_ok(200)
            })
          _ =>
            // Third inner: releases gate1 so sibling 1 can complete
            @Stream.Stream::from_async(() => {
              ignore(gate1.succeed(()))
              p_ok(300)
            })
        }
      },
      max_concurrency=2,
    )
    .run_collect()

  assert_false(inner1_cancelled.val)
  match result {
    Success(xs) => {
      assert_eq(xs.length(), 3)
      assert_true(xs.contains(100))
      assert_true(xs.contains(200))
      assert_true(xs.contains(300))
    }
    other => fail("expected all 3 inner results, got \{other}")
  }
}

///|
async test "effect parity: switch_map inner failure interrupts blocked outer drive_stream and sibling" {
  let outer_finalized : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let sibling_finalized : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let sibling_started : @Async.Deferred[Unit, String] = @Async.Deferred::new()

  let outer : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
      [1, 2][:],
      chunk_size=1,
    )
    .concat(@Stream.Stream::never())
    .on_exit(_ => {
      ignore(outer_finalized.succeed(()))
      Ok(())
    })

  let switched = outer.switch_map(
    n => {
      if n == 1 {
        @Stream.Stream::from_async(() => {
          ignore(sibling_started.succeed(()))
          p_ok(1)
        })
        .concat(@Stream.Stream::never())
        .on_exit(_ => {
          ignore(sibling_finalized.succeed(()))
          Ok(())
        })
      } else {
        @Stream.Stream::from_async(() => {
          ignore(sibling_started.wait())
          p_fail("inner-2-boom")
        })
      }
    },
    max_concurrency=2,
  )

  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let pull = switched.to_pull(scope, group)
    let mut saw_err : String? = None
    for ;; {
      match pull.next() {
        Emit(_) => ()
        End => break
        Halt(cause) => {
          match cause.find_error() {
            Ok(e) => saw_err = Some(e)
            Err((_ : @Concurrent.Cause[Unit])) => ()
          }
          break
        }
      }
    }
    assert_eq(saw_err, Some("inner-2-boom"))
    // Even BEFORE closing the consumer scope, blocked outer and sibling inner must already be finalized!
    assert_true(outer_finalized.is_done())
    assert_true(sibling_finalized.is_done())
    ignore(scope.close_sequential(Succeeded, 5000))
  })
}

///|
async test "effect parity: switch_map outer failure interrupts never-ending inner stream" {
  // Ported from Stream.test.ts: "switchMap interrupts a never-ending inner stream when the outer stream fails"
  let inner_fin : Ref[Int32] = { val: 0, }
  let outer : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(1).concat(
    @Stream.Stream::from_async(() => {
      parity_settle(n=4)
      p_fail("outer-boom")
    }),
  )
  let res = outer
    .switch_map(_ => {
      let never_s : @Stream.Stream[Int32, String] = @Stream.Stream::never()
      never_s.on_exit(_ => {
        inner_fin.val = inner_fin.val + 1
        Ok(())
      })
    })
    .run_collect()
  assert_eq(res, p_fail("outer-boom"))
  assert_eq(inner_fin.val, 1)
}

// ============================================================================
// 3. Stream::group_by (filtered/unopened substreams & active draining)
// ============================================================================

///|
async test "effect parity: group_by with filtered substreams and buffer_size=1 does not deadlock" {
  let out = p_stream([1, 2, 3, 4, 5, 6, 7, 8, 9, 10][:], chunk_size=1)
    .group_by(n => p_ok((n % 2, n)), buffer_size=1)
    .filter(pair => pair.0 == 0)
    .flat_map_concurrent(pair => pair.1, max_concurrency=4)
    .run_collect()
  assert_eq(out, p_ok([2, 4, 6, 8, 10]))
}

///|
async test "effect parity: group_by with unopened/ignored substreams and buffer_size=1 does not deadlock" {
  let out = p_stream([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12][:], chunk_size=1)
    .group_by(n => p_ok((n % 3, n)), buffer_size=1)
    .flat_map_concurrent(
      pair => {
        let (k, sub) = pair
        if k == 0 {
          sub
        } else {
          @Stream.Stream::empty()
        }
      },
      max_concurrency=4,
    )
    .run_collect()
  assert_eq(out, p_ok([3, 6, 9, 12]))
}

///|
async test "effect parity: group_by lets active/delivered substreams finish draining on clean completion" {
  // Slow substreams draining after outer group_by finishes emitting keys
  let res = p_stream([1, 2, 3, 4, 5, 6][:], chunk_size=1)
    .group_by(n => p_ok((n % 2, n)), buffer_size=8)
    .map_async(
      pair => {
        let (k, sub) = pair
        parity_settle(n=10)
        sub.run_collect().map(xs => (k, xs))
      },
      max_concurrency=2,
    )
    .run_collect()
  match res {
    Success(pairs) => {
      assert_eq(pairs.length(), 2)
      assert_true(pairs.contains((1, [1, 3, 5])))
      assert_true(pairs.contains((0, [2, 4, 6])))
    }
    other => fail("expected drained group_by pairs, got \{other}")
  }

  // Collecting (key, sub) pairs closes group_by cleanly with Succeeded; buffered items remain drainable
  let groups = p_stream([10, 20, 30][:], chunk_size=1)
    .group_by(n => p_ok(("all", n)), buffer_size=8)
    .run_collect()
  match groups {
    Success(gs) => {
      assert_eq(gs.length(), 1)
      assert_eq(gs[0].1.run_collect(), p_ok([10, 20, 30]))
    }
    _ => fail("expected collected group_by pair")
  }
}

// ============================================================================
// 4. Stream::share (TestClock TTL + replay after upstream completion)
// ============================================================================

///|
async test "effect parity: share sequenced without idle_time_to_live restarts upstream" {
  // Ported from Stream.test.ts: "share - sequenced"
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let source : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(
      0,
      n => {
        if clock.sleep_ms(1000L) {
          p_ok(Some((n, n + 1)))
        } else {
          @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
        }
      },
    )
    let shared = source.share(scope, group, buffer_size=16, clock~)

    let f1 = group.spawn(() => shared.take(1).run_collect())
    parity_settle()
    ignore(tc.adjust(1000L))
    parity_settle()
    assert_eq(f1.wait(), p_ok([0]))

    let f2 = group.spawn(() => shared.take(1).run_collect())
    parity_settle()
    ignore(tc.adjust(1000L))
    parity_settle()
    assert_eq(f2.wait(), p_ok([0]))

    ignore(scope.close_sequential(Succeeded, 5000))
  })
}

///|
async test "effect parity: share with idle_time_to_live stays alive within TTL and resets after expiry" {
  // Ported from Stream.test.ts: "share - sequenced with idleTimeToLive"
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let acq : Ref[Int32] = { val: 0, }
  let fin : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let base : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(0, n => {
      if clock.sleep_ms(1000L) {
        p_ok(Some((n, n + 1)))
      } else {
        @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
      }
    })
    let source : @Stream.Stream[Int32, String] = @Stream.Stream::from_pull((
      s,
      g,
    ) => {
      acq.val = acq.val + 1
      ignore(
        s.add_finalizer_or_run("share-ttl-src", _ => {
          fin.val = fin.val + 1
          Ok(())
        }),
      )
      base.to_pull(s, g)
    })
    let shared = source.share(
      scope,
      group,
      buffer_size=16,
      idle_time_to_live=@Concurrent.Duration::seconds(1L),
      clock~,
    )

    let f1 = group.spawn(() => shared.take(1).run_collect())
    parity_settle()
    ignore(tc.adjust(1000L))
    parity_settle()
    assert_eq(f1.wait(), p_ok([0]))
    assert_eq(acq.val, 1)
    assert_eq(fin.val, 0)

    // Subscribe before 1s TTL expires -> continues from next element [1]
    let f2 = group.spawn(() => shared.take(1).run_collect())
    parity_settle()
    ignore(tc.adjust(1000L))
    parity_settle()
    assert_eq(f2.wait(), p_ok([1]))
    assert_eq(acq.val, 1)

    // Let 1s TTL expire with 0 subscribers -> upstream finalizes
    ignore(tc.adjust(1000L))
    parity_settle()
    assert_eq(fin.val, 1)

    // Subscribe after TTL expiry -> fresh run starts at [0]
    let f3 = group.spawn(() => shared.take(1).run_collect())
    parity_settle()
    ignore(tc.adjust(1000L))
    parity_settle()
    assert_eq(f3.wait(), p_ok([0]))
    assert_eq(acq.val, 2)

    ignore(scope.close_sequential(Succeeded, 5000))
  })
  assert_eq(fin.val, 2)
}

///|
async test "effect parity: share ends consumer starting after shared upstream ended within TTL" {
  // Ported from Stream.test.ts: "share - ends a consumer that starts after the shared upstream has ended"
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let acq : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let source : @Stream.Stream[Int32, String] = @Stream.Stream::from_pull((
      s,
      g,
    ) => {
      acq.val = acq.val + 1
      p_stream([1, 2, 3][:]).to_pull(s, g)
    })
    let shared = source.share(
      scope,
      group,
      buffer_size=16,
      idle_time_to_live=@Concurrent.Duration::minutes(1L),
      clock~,
    )
    assert_eq(shared.run_drain(), p_ok(()))
    assert_eq(shared.run_collect(), p_ok([]))
    assert_eq(acq.val, 1)

    // After 1 minute TTL expires, a fresh run restarts
    ignore(tc.adjust(60_000L))
    parity_settle()
    assert_eq(shared.run_collect(), p_ok([1, 2, 3]))
    assert_eq(acq.val, 2)

    ignore(scope.close_sequential(Succeeded, 5000))
  })
}

///|
async test "effect parity: share preserves replay history after upstream completion for late subscribers" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let acq : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let source : @Stream.Stream[Int32, String] = @Stream.Stream::from_pull((
      s,
      g,
    ) => {
      acq.val = acq.val + 1
      p_stream([1, 2, 3, 4][:], chunk_size=2).to_pull(s, g)
    })

    // Without TTL: replay history preserved after upstream completion
    let shared = source.share(scope, group, buffer_size=16, replay=2)
    assert_eq(shared.run_collect(), p_ok([1, 2, 3, 4]))
    assert_eq(shared.run_collect(), p_ok([3, 4]))
    assert_eq(shared.run_collect(), p_ok([3, 4]))
    assert_eq(acq.val, 1)

    // With TTL: replay history preserved within TTL, cleared after TTL expiry
    let acq2 : Ref[Int32] = { val: 0, }
    let source2 : @Stream.Stream[Int32, String] = @Stream.Stream::from_pull((
      s,
      g,
    ) => {
      acq2.val = acq2.val + 1
      p_stream([10, 20, 30][:]).to_pull(s, g)
    })
    let shared2 = source2.share(
      scope,
      group,
      buffer_size=16,
      replay=2,
      idle_time_to_live=@Concurrent.Duration::seconds(5L),
      clock~,
    )
    assert_eq(shared2.run_collect(), p_ok([10, 20, 30]))
    assert_eq(shared2.run_collect(), p_ok([20, 30]))
    assert_eq(acq2.val, 1)

    ignore(tc.adjust(5000L))
    parity_settle()
    assert_eq(shared2.run_collect(), p_ok([10, 20, 30]))
    assert_eq(acq2.val, 2)

    ignore(scope.close_sequential(Succeeded, 5000))
  })
}

// ============================================================================
// 5. Stream::debounce with TestClock & 0ms fix
// ============================================================================

///|
async test "effect parity: debounce(0ms) preserves all leading-chunk items without dropping" {
  let s1 : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4][:],
    chunk_size=4,
  )
  assert_eq(s1.debounce(0).run_collect(), p_ok([1, 2, 3, 4]))
  assert_eq(
    s1.debounce(@Concurrent.Duration::zero()).run_collect(),
    p_ok([1, 2, 3, 4]),
  )

  let s2 : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3, 4, 5]][:],
  )
  assert_eq(s2.debounce(0L).run_collect(), p_ok([1, 2, 3, 4, 5]))
}

///|
async test "effect parity: debounce drops earlier bursts within quiet window using TestClock" {
  // Ported from Stream.test.ts: "debounce - should drop earlier chunks within waitTime"
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      @Stream.Stream::from_queue(q.as_dequeue())
      .debounce(@Concurrent.Duration::seconds(1L), clock~)
      .run_collect()
    })
    parity_settle()
    // t=0: offer 1
    ignore(q.try_offer(1))
    parity_settle()
    // t=500ms: offer 2 (resets quiet timer)
    ignore(tc.adjust(500L))
    parity_settle()
    ignore(q.try_offer(2))
    parity_settle()
    // t=1500ms: 1s elapsed since 2 -> emits 2
    ignore(tc.adjust(1000L))
    parity_settle()
    // t=2000ms: offer 3
    ignore(tc.adjust(500L))
    parity_settle()
    ignore(q.try_offer(3))
    parity_settle()
    // t=2500ms: offer 4 (resets quiet timer)
    ignore(tc.adjust(500L))
    parity_settle()
    ignore(q.try_offer(4))
    parity_settle()
    // t=3500ms: 1s elapsed since 4 -> emits 4, then end
    ignore(tc.adjust(1000L))
    parity_settle()
    ignore(q.end())
    parity_settle()
    assert_eq(task.wait(), p_ok([2, 4]))
  })
}

///|
async test "effect parity: debounce fails immediately on upstream failure and handles empty streams" {
  // Ported from Stream.test.ts: "debounce - should fail immediately / work with empty streams"
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::fail("deb-err")
  assert_eq(
    failing.debounce(@Concurrent.Duration::infinity(), clock~).run_collect(),
    p_fail("deb-err"),
  )

  let empty_s : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(
    empty_s.debounce(@Concurrent.Duration::seconds(5L), clock~).run_collect(),
    p_ok([]),
  )
}

// ============================================================================
// 6. Stream::throttle with TestClock & cost weighting
// ============================================================================

///|
async test "effect parity: throttle enforce free elements, no bandwidth, and token refill on TestClock" {
  // Ported from Stream.test.ts: throttleEnforce free elements / no bandwidth / refill bucket tokens
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)

  // Free elements (cost = 0) pass even with 0 units and infinite window
  assert_eq(
    p_stream([1, 2, 3, 4][:])
    .throttle(
      0,
      @Concurrent.Duration::infinity(),
      shaping=false,
      cost=_ => 0,
      clock~,
    )
    .run_collect(),
    p_ok([1, 2, 3, 4]),
  )

  // No bandwidth (units = 0, cost = 1) drops all elements
  assert_eq(
    p_stream([1, 2, 3, 4][:])
    .throttle(
      0,
      @Concurrent.Duration::infinity(),
      shaping=false,
      cost=_ => 1,
      clock~,
    )
    .run_collect(),
    p_ok([]),
  )

  // Refill bucket tokens: 10 items spaced 100ms apart, 1 unit / 200ms enforce -> [0, 2, 4, 6, 8]
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(0, n => {
      if n >= 10 {
        return p_ok(None)
      }
      if clock.sleep_ms(100L) {
        p_ok(Some((n, n + 1)))
      } else {
        @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
      }
    })
    let task = group.spawn(() => {
      src
      .throttle(
        1,
        @Concurrent.Duration::millis(200L),
        shaping=false,
        cost=_ => 1,
        clock~,
      )
      .run_collect()
    })
    for _ in 0..<12 {
      parity_settle()
      ignore(tc.adjust(100L))
    }
    parity_settle()
    assert_eq(task.wait(), p_ok([0, 2, 4, 6, 8]))
  })
}

///|
async test "effect parity: throttle shape with cost weighting on TestClock" {
  // Ported from Stream.test.ts: "throttleShape"
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let timestamps : Array[(Int32, Int64)] = []
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      p_stream([1, 2, 3][:], chunk_size=1)
      .throttle(
        1,
        @Concurrent.Duration::seconds(1L),
        shaping=true,
        cost=x => x,
        clock~,
      )
      .tap(x => timestamps.push((x, clock.now_ms())))
      .run_collect()
    })
    parity_settle()
    // Item 1 (cost=1) emitted immediately at t=0
    assert_eq(timestamps, [(1, 0L)])
    // Item 2 (cost=2) needs 2s
    ignore(tc.adjust(1000L))
    parity_settle()
    assert_eq(timestamps, [(1, 0L)])
    ignore(tc.adjust(1000L))
    parity_settle()
    assert_eq(timestamps, [(1, 0L), (2, 2000L)])
    // Item 3 (cost=3) needs 3s -> emitted at t=5000ms
    ignore(tc.adjust(3000L))
    parity_settle()
    assert_eq(task.wait(), p_ok([1, 2, 3]))
    assert_eq(timestamps, [(1, 0L), (2, 2000L), (3, 5000L)])
  })
}

///|
async test "effect parity: throttle shape with burst, free elements, and zero-duration infinite bandwidth" {
  // Ported from Stream.test.ts: throttleShape - with burst / free elements / infinite bandwidth
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)

  // Infinite bandwidth (duration = 0) emits immediately despite huge cost
  assert_eq(
    p_stream([1, 2][:])
    .throttle(
      1,
      @Concurrent.Duration::zero(),
      shaping=true,
      cost=_ => 100_000,
      clock~,
    )
    .run_collect(),
    p_ok([1, 2]),
  )

  // Free elements (cost = 0) emit immediately despite infinite window
  assert_eq(
    p_stream([1, 2, 3, 4][:])
    .throttle(
      1,
      @Concurrent.Duration::infinity(),
      shaping=true,
      cost=_ => 0,
      clock~,
    )
    .run_collect(),
    p_ok([1, 2, 3, 4]),
  )

  // With burst = 2 (max_tokens = 3): after 2s idle -> 2 tokens -> cost 2 immediate; after 4s idle -> 3 tokens -> cost 3 immediate
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  let timestamps : Array[(Int32, Int64)] = []
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      @Stream.Stream::from_queue(q.as_dequeue())
      .throttle(
        1,
        @Concurrent.Duration::seconds(1L),
        burst=2,
        shaping=true,
        cost=x => x,
        clock~,
      )
      .tap(x => timestamps.push((x, clock.now_ms())))
      .run_collect()
    })
    parity_settle()
    ignore(q.try_offer(1))
    parity_settle()
    ignore(tc.adjust(2000L))
    parity_settle()
    ignore(q.try_offer(2))
    parity_settle()
    ignore(tc.adjust(4000L))
    parity_settle()
    ignore(q.try_offer(3))
    parity_settle()
    ignore(q.end())
    parity_settle()
    assert_eq(task.wait(), p_ok([1, 2, 3]))
    assert_eq(timestamps, [(1, 0L), (2, 2000L), (3, 6000L)])
  })
}

///|
async test "effect parity: throttle default sliding window driven deterministically by TestClock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let times : Array[Int64] = []
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      p_stream([1, 2, 3, 4, 5][:], chunk_size=5)
      .throttle(2, @Concurrent.Duration::millis(100L), clock~)
      .tap(_ => times.push(clock.now_ms()))
      .run_collect()
    })
    parity_settle()
    assert_eq(times, [0L, 0L])
    ignore(tc.adjust(100L))
    parity_settle()
    assert_eq(times, [0L, 0L, 100L, 100L])
    ignore(tc.adjust(100L))
    parity_settle()
    assert_eq(task.wait(), p_ok([1, 2, 3, 4, 5]))
    assert_eq(times, [0L, 0L, 100L, 100L, 200L])
  })
}

// ============================================================================
// 7. ChannelSchema::duplex error shape
// ============================================================================

///|
async test "effect parity: ChannelSchema::duplex surfaces input schema failures directly as Schema without double-wrapping" {
  let pos_int : @Schema.Schema[Int32] = @Schema.Schema::int().check(
    @Schema.is_positive(),
  )
  let id_wire : @Stream.Channel[
    @json.Json,
    @json.Json,
    @Stream.ChannelSchemaError[String],
    @Stream.ChannelSchemaError[String],
    Unit,
    Unit,
  ] = @Stream.Channel::identity()
  let duplex_id = @Stream.ChannelSchema::duplex(
    id_wire,
    input_schema=pos_int,
    output_schema=pos_int,
  )

  // Invalid input (-5 fails is_positive) must surface as Schema(issue), NOT Upstream(Schema(issue))!
  let bad_in : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [-5][:],
  )
  match bad_in.pipe_to(duplex_id).run_collect() {
    Failure(err) => {
      assert_true(err.is_schema())
      assert_false(err.is_upstream())
      assert_true(err.issue() is Some(_))
      assert_true(err.upstream_error() is None)
    }
    other => fail("expected direct Schema failure, got \{other}")
  }

  // Same check for duplex_unknown with a custom wire channel that maps input errors to String
  let wire : @Stream.Channel[
    @json.Json,
    @json.Json,
    String,
    @Stream.ChannelSchemaError[String],
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull((_scope, _group, input) => {
    async fn() -> @Stream.ChannelStep[@json.Json, String, Unit] noraise {
      match input.next() {
        Emit(chunk) => Emit(chunk)
        Done(d) => Done(d)
        Halt(c) => Halt(c.map_error(_ => "wire-forwarded"))
      }
    }
  })
  let duplex_wire = @Stream.ChannelSchema::duplex_unknown(
    wire,
    input_schema=pos_int,
    output_schema=pos_int,
  )
  match bad_in.pipe_to(duplex_wire).run_collect() {
    Failure(err) => {
      assert_true(err.is_schema())
      assert_false(err.is_upstream())
      assert_true(err.issue() is Some(_))
    }
    other =>
      fail("expected direct Schema failure on duplex_unknown, got \{other}")
  }
}

///|
async test "effect parity: ChannelSchema::duplex distinguishes output schema, upstream error, and is reusable" {
  let pos_int : @Schema.Schema[Int32] = @Schema.Schema::int().check(
    @Schema.is_positive(),
  )
  let str_schema : @Schema.Schema[String] = @Schema.Schema::string()

  let wire : @Stream.Channel[
    @json.Json,
    @json.Json,
    String,
    @Stream.ChannelSchemaError[String],
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull((_scope, _group, input) => {
    async fn() -> @Stream.ChannelStep[@json.Json, String, Unit] noraise {
      match input.next() {
        Emit(chunk) => {
          let out : Array[@json.Json] = []
          for j in chunk {
            match j {
              Number(n, ..) if n == 99.0 =>
                return Halt(@Concurrent.Cause::fail("wire-error"))
              Number(n, ..) if n == 42.0 =>
                // Emit invalid output JSON (number instead of string)
                out.push(@json.Json::number(42.0))
              Number(n, ..) => out.push(@json.Json::string("ok-\{n.to_int()}"))
              _ => return Halt(@Concurrent.Cause::fail("unexpected"))
            }
          }
          Emit(out)
        }
        Done(d) => Done(d)
        Halt(c) =>
          Halt(
            c.map_error(e => {
              match e {
                Upstream(u) => "up:\{u}"
                Schema(i) => i.format()
              }
            }),
          )
      }
    }
  })

  let duplex = @Stream.ChannelSchema::duplex(
    wire,
    input_schema=pos_int,
    output_schema=str_schema,
  )

  // Run 1: input schema failure
  let r1 = (
      @Stream.Channel::from_array([-1][:]) :
      @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit])
    .pipe_to(duplex)
    .run_collect()
  match r1 {
    Failure(err) => assert_true(err.is_schema())
    other => fail("expected input schema error, got \{other}")
  }

  // Run 2 (reusing same duplex): wire error -> Upstream("wire-error")
  let r2 = (
      @Stream.Channel::from_array([99][:]) :
      @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit])
    .pipe_to(duplex)
    .run_collect()
  match r2 {
    Failure(err) => {
      assert_true(err.is_upstream())
      assert_eq(err.upstream_error(), Some("wire-error"))
    }
    other => fail("expected wire upstream error, got \{other}")
  }

  // Run 3: output schema failure -> Schema(issue)
  let r3 = (
      @Stream.Channel::from_array([42][:]) :
      @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit])
    .pipe_to(duplex)
    .run_collect()
  match r3 {
    Failure(err) => {
      assert_true(err.is_schema())
      assert_false(err.is_upstream())
    }
    other => fail("expected output schema error, got \{other}")
  }

  // Run 4: upstream source error -> Upstream("up:src-err")
  let r4 = (
      @Stream.Channel::fail("src-err") :
      @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit])
    .pipe_to(duplex)
    .run_collect()
  match r4 {
    Failure(err) => {
      assert_true(err.is_upstream())
      assert_eq(err.upstream_error(), Some("up:src-err"))
    }
    other => fail("expected upstream error, got \{other}")
  }

  // Run 5: valid round-trip
  let r5 = (
      @Stream.Channel::from_array([7][:]) :
      @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit])
    .pipe_to(duplex)
    .run_collect()
  assert_eq(r5, @Concurrent.Outcome::Success((["ok-7"], ())))
}

// ============================================================================
// 8. Pull & Channel done/error exits (Effect v4 Pull.test.ts & Channel.test.ts)
// ============================================================================

///|
async test "effect parity: Pull match_async and Take done/fail/defect/interrupt exits" {
  // Pull::empty -> on_done
  let empty_p : @Stream.Pull[Int32, String] = @Stream.Pull::empty()
  let d = empty_p.match_async(
    on_success=_ => p_ok("emit"),
    on_failure=_ => p_ok("fail"),
    on_done=() => p_ok("done"),
  )
  assert_eq(d, p_ok("done"))

  // Pull::halt with typed failure -> on_failure sees exact cause
  let fail_p : @Stream.Pull[Int32, String] = @Stream.Pull::halt(
    @Concurrent.Cause::fail("pull-err"),
  )
  let f = fail_p.match_async(
    on_success=_ => p_ok("emit"),
    on_failure=cause => {
      let found : Result[String, @Concurrent.Cause[Unit]] = cause.find_error()
      match found {
        Ok(e) => p_ok("err:\{e}")
        Err(_) => p_ok("other")
      }
    },
    on_done=() => p_ok("done"),
  )
  assert_eq(f, p_ok("err:pull-err"))

  // Pull::halt with combined die + fail preserves defect in cause
  let die_cause : @Concurrent.Cause[String] = @Concurrent.Cause::fail("e").combine(
    @Concurrent.Cause::die({ message: "boom", location: "pull-test", }),
  )
  let die_p : @Stream.Pull[Int32, String] = @Stream.Pull::halt(die_cause)
  let has_die = die_p.match_async(
    on_success=_ => p_ok(false),
    on_failure=c => p_ok(c.has_dies()),
    on_done=() => p_ok(false),
  )
  assert_eq(has_die, p_ok(true))

  // Take::from_pull_step <-> Take::to_pull_step <-> Take::to_pull round-trip
  let t_emit : @Stream.Take[Int32, String] = @Stream.Take::from_pull_step(
    Emit([10, 20]),
  )
  let p_from_take = t_emit.to_pull()
  match p_from_take.next() {
    Emit(xs) => assert_eq(xs, [10, 20])
    _ => fail("expected Emit([10, 20])")
  }
  assert_true(p_from_take.next() is End)

  let t_end : @Stream.Take[Int32, String] = @Stream.Take::from_pull_step(End)
  assert_true(t_end.to_pull().next() is End)

  let t_halt : @Stream.Take[Int32, String] = @Stream.Take::from_pull_step(
    Halt(@Concurrent.Cause::interrupt(UserRequested("stop"))),
  )
  match t_halt.to_pull().next() {
    Halt(c) => assert_true(c.is_interrupted_only())
    _ => fail("expected interrupt Halt")
  }
}

///|
async test "effect parity: Channel switch_map, or_else_if_empty, and pipe_to_or_fail" {
  // Ported from Channel.test.ts: switchMap cancels previous never inner when last emits empty
  let src : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2, 3][:],
  )
  let switched = src.switch_map(
    n => {
      if n == 3 {
        @Stream.Channel::from_array([30][:])
      } else {
        @Stream.Channel::never()
      }
    },
    max_concurrency=1,
  )
  assert_eq(switched.run_collect(), p_ok(([30], ())))

  // or_else_if_empty uses fallback only when primary emits 0 items
  let empty_ch : @Stream.Channel[Int32, Unit, String, Unit, Int32, Unit] = @Stream.Channel::end(
    1,
  )
  let fb_ch : @Stream.Channel[Int32, Unit, String, Unit, Int32, Unit] = @Stream.Channel::from_array(
    [7, 8][:],
  ).map_done(_ => 2)
  assert_eq(
    empty_ch.or_else_if_empty(() => fb_ch).run_collect(),
    p_ok(([7, 8], 2)),
  )

  let non_empty_ch : @Stream.Channel[Int32, Unit, String, Unit, Int32, Unit] = @Stream.Channel::from_array(
    [1][:],
  ).map_done(_ => 10)
  assert_eq(
    non_empty_ch.or_else_if_empty(() => fb_ch).run_collect(),
    p_ok(([1], 10)),
  )

  // pipe_to_or_fail propagates upstream error even if downstream ignores input
  let up_err : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail(
    "up-fail",
  )
  let down_pull : @Stream.Channel[Int32, Int32, String, String, Unit, Unit] = @Stream.Channel::identity()
  assert_eq(up_err.pipe_to_or_fail(down_pull).run_collect(), p_fail("up-fail"))
}

// ============================================================================
// 9. Streaming compression: 1-byte & random chunk splits + spin guards
// ============================================================================

///|
async test "effect parity: gzip/deflate/zlib 1-byte chunk splits with buffer_size=1" {
  let sb = StringBuilder()
  for i in 0..<64 {
    sb.write_string("row-\{i}: streaming 1-byte split compression test!\n")
  }
  let payload = @utf8.encode(sb.to_string())
  let one_byte_in = p_split_chunks(payload, 1)

  // gzip 1-byte input + buffer_size=1 compress -> 1-byte compressed chunks + buffer_size=1 decompress
  let gz_chunks = match
    p_stream(one_byte_in[:], chunk_size=1)
    .compress_gzip(buffer_size=1)
    .run_collect() {
    Success(cs) => cs
    other => fail("gzip compress failed: \{other}")
  }
  let gz_bytes = p_concat_bytes(gz_chunks)
  let gz_1b = p_split_chunks(gz_bytes, 1)
  let gz_out = match
    p_stream(gz_1b[:], chunk_size=1)
    .decompress_gzip(on_invalid=s => s, buffer_size=1)
    .run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("gzip 1-byte decompress failed: \{other}")
  }
  assert_eq(gz_out, payload)

  // deflate 1-byte input + buffer_size=1 round-trip
  let fl_chunks = match
    p_stream(one_byte_in[:], chunk_size=1)
    .compress_deflate(buffer_size=1)
    .run_collect() {
    Success(cs) => cs
    other => fail("deflate compress failed: \{other}")
  }
  let fl_bytes = p_concat_bytes(fl_chunks)
  let fl_1b = p_split_chunks(fl_bytes, 1)
  let fl_out = match
    p_stream(fl_1b[:], chunk_size=1)
    .decompress_deflate(on_invalid=s => s, buffer_size=1)
    .run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("deflate 1-byte decompress failed: \{other}")
  }
  assert_eq(fl_out, payload)

  // zlib 1-byte input + buffer_size=1 round-trip
  let zl_chunks = match
    p_stream(one_byte_in[:], chunk_size=1)
    .compress_zlib(buffer_size=1)
    .run_collect() {
    Success(cs) => cs
    other => fail("zlib compress failed: \{other}")
  }
  let zl_bytes = p_concat_bytes(zl_chunks)
  let zl_1b = p_split_chunks(zl_bytes, 1)
  let zl_out = match
    p_stream(zl_1b[:], chunk_size=1)
    .decompress_zlib(on_invalid=s => s, buffer_size=1)
    .run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("zlib 1-byte decompress failed: \{other}")
  }
  assert_eq(zl_out, payload)
}

///|
async test "effect parity: gzip/deflate/zlib random binary & random chunk splits + multi-member gzip" {
  // Inspired by HttpCompression.test.ts randomBytes
  let random_payload = p_random_bytes(4096)
  let rand_in = p_split_random_chunks(random_payload)

  for buf_sz in [1, 3, 7, 16] {
    // gzip
    let gz = match
      p_stream(rand_in[:], chunk_size=1)
      .compress_gzip(buffer_size=buf_sz)
      .run_collect() {
      Success(cs) => p_concat_bytes(cs)
      other => fail("gzip rand compress failed: \{other}")
    }
    let gz_dec = match
      p_stream(p_split_random_chunks(gz)[:], chunk_size=1)
      .decompress_gzip(on_invalid=s => s, buffer_size=buf_sz)
      .run_collect() {
      Success(cs) => p_concat_bytes(cs)
      other => fail("gzip rand decompress failed: \{other}")
    }
    assert_eq(gz_dec, random_payload)

    // deflate
    let fl = match
      p_stream(rand_in[:], chunk_size=1)
      .compress_deflate(buffer_size=buf_sz)
      .run_collect() {
      Success(cs) => p_concat_bytes(cs)
      other => fail("deflate rand compress failed: \{other}")
    }
    let fl_dec = match
      p_stream(p_split_random_chunks(fl)[:], chunk_size=1)
      .decompress_deflate(on_invalid=s => s, buffer_size=buf_sz)
      .run_collect() {
      Success(cs) => p_concat_bytes(cs)
      other => fail("deflate rand decompress failed: \{other}")
    }
    assert_eq(fl_dec, random_payload)

    // zlib
    let zl = match
      p_stream(rand_in[:], chunk_size=1)
      .compress_zlib(buffer_size=buf_sz)
      .run_collect() {
      Success(cs) => p_concat_bytes(cs)
      other => fail("zlib rand compress failed: \{other}")
    }
    let zl_dec = match
      p_stream(p_split_random_chunks(zl)[:], chunk_size=1)
      .decompress_zlib(on_invalid=s => s, buffer_size=buf_sz)
      .run_collect() {
      Success(cs) => p_concat_bytes(cs)
      other => fail("zlib rand decompress failed: \{other}")
    }
    assert_eq(zl_dec, random_payload)
  }

  // Multi-member concatenated gzip split into 1-byte chunks
  let part1 = @utf8.encode("member-one-")
  let part2 = @utf8.encode("member-two!")
  let m1 = match
    p_stream([part1][:]).compress_gzip(buffer_size=8).run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("m1 failed: \{other}")
  }
  let m2 = match
    p_stream([part2][:]).compress_gzip(buffer_size=8).run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("m2 failed: \{other}")
  }
  let combined = p_concat_bytes([m1, m2])
  let multi_out = match
    p_stream(p_split_chunks(combined, 1)[:], chunk_size=1)
    .decompress_gzip(on_invalid=s => s, buffer_size=1)
    .run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("multi-member 1-byte gzip failed: \{other}")
  }
  assert_eq(multi_out, @utf8.encode("member-one-member-two!"))
}

///|
async test "effect parity: decompress gzip/deflate/zlib fail cleanly on truncated/corrupt/trailing 1-byte streams without spinning" {
  let payload = @utf8.encode("hello compression error handling!")
  let valid_gz = match p_stream([payload][:]).compress_gzip().run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("compress_gzip failed: \{other}")
  }
  let valid_fl = match p_stream([payload][:]).compress_deflate().run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("compress_deflate failed: \{other}")
  }
  let valid_zl = match p_stream([payload][:]).compress_zlib().run_collect() {
    Success(cs) => p_concat_bytes(cs)
    other => fail("compress_zlib failed: \{other}")
  }

  // Truncated 1-byte splits must fail via on_invalid, never spin
  let trunc_gz = p_split_chunks(valid_gz, 1)[:valid_gz.length() - 3]
  assert_true(
    p_stream(trunc_gz, chunk_size=1)
    .decompress_gzip(on_invalid=s => s, buffer_size=1)
    .run_collect()
    .is_failure(),
  )

  let trunc_fl = p_split_chunks(valid_fl, 1)[:valid_fl.length() - 2]
  assert_true(
    p_stream(trunc_fl, chunk_size=1)
    .decompress_deflate(on_invalid=s => s, buffer_size=1)
    .run_collect()
    .is_failure(),
  )

  let trunc_zl = p_split_chunks(valid_zl, 1)[:valid_zl.length() - 2]
  assert_true(
    p_stream(trunc_zl, chunk_size=1)
    .decompress_zlib(on_invalid=s => s, buffer_size=1)
    .run_collect()
    .is_failure(),
  )

  // Trailing garbage on deflate & zlib must fail via on_invalid
  let trailing_fl = p_concat_bytes([valid_fl, b"\x01\x02\x03"])
  assert_true(
    p_stream(p_split_chunks(trailing_fl, 1)[:], chunk_size=1)
    .decompress_deflate(on_invalid=s => s, buffer_size=1)
    .run_collect()
    .is_failure(),
  )

  let trailing_zl = p_concat_bytes([valid_zl, b"\xde\xad"])
  assert_true(
    p_stream(p_split_chunks(trailing_zl, 1)[:], chunk_size=1)
    .decompress_zlib(on_invalid=s => s, buffer_size=1)
    .run_collect()
    .is_failure(),
  )

  // Corrupt bytes on all 3 codecs
  let garbage : Array[Bytes] = p_split_chunks(b"\xff\xfe\xfd\xfc\xfb\xfa", 1)
  assert_true(
    p_stream(garbage[:], chunk_size=1)
    .decompress_gzip(on_invalid=s => s, buffer_size=1)
    .run_collect()
    .is_failure(),
  )
  assert_true(
    p_stream(garbage[:], chunk_size=1)
    .decompress_deflate(on_invalid=s => s, buffer_size=1)
    .run_collect()
    .is_failure(),
  )
  assert_true(
    p_stream(garbage[:], chunk_size=1)
    .decompress_zlib(on_invalid=s => s, buffer_size=1)
    .run_collect()
    .is_failure(),
  )
}

///|
async test "effect parity: Sink::take_until and take_until_async preserve leftovers and stop at match" {
  // Ported from Sink.test.ts: "takeUntil / takeUntilEffect preserves leftovers and stops at the match"
  let r1 = p_stream([1, 2, 3, 4][:], chunk_size=4)
    .concat(@Stream.Stream::fail("pulled past the match"))
    .transduce(@Stream.Sink::take_until(n => n % 2 == 0))
    .take(2)
    .run_collect()
  assert_eq(r1, p_ok([[1, 2], [3, 4]]))

  for cs in [1, 4] {
    let seen : Array[Int32] = []
    let r2 = p_stream([1, 2, 3, 4][:], chunk_size=cs)
      .concat(@Stream.Stream::fail("pulled past the match"))
      .transduce(
        @Stream.Sink::take_until_async(n => {
          seen.push(n)
          p_ok(n % 2 == 0)
        }),
      )
      .take(2)
      .run_collect()
    assert_eq(r2, p_ok([[1, 2], [3, 4]]))
    assert_eq(seen, [1, 2, 3, 4])
  }
}

///|
async test "effect parity: Sink::from_transform, ignore_leftover, and map_end observe and propagate leftovers" {
  let custom : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::from_transform((
      pull,
      _scope,
    ) => {
      match pull.next() {
        Emit(chunk) if !chunk.is_empty() => p_ok((chunk[0], [99]))
        _ => p_ok((0, []))
      }
    },
  )

  // custom leftover [99] is fed into next sink in flat_map
  let composed = custom.flat_map(first => {
    @Stream.Sink::collect_all().map(rest => (first, rest))
  })
  assert_eq(p_stream([1, 2, 3][:]).run(composed), p_ok((1, [99, 2, 3])))

  // ignore_leftover drops [99] while still preserving unpulled stream elements [2, 3]
  let ignored = custom
    .ignore_leftover()
    .flat_map(first => @Stream.Sink::collect_all().map(rest => (first, rest)))
  assert_eq(p_stream([1, 2, 3][:]).run(ignored), p_ok((1, [2, 3])))

  // map_end observes the actual leftover slice
  let seen_lo = custom.map_end((v, lo) => (v, lo.length()))
  assert_eq(p_stream([1, 2][:]).run(seen_lo), p_ok((1, 1)))
}
