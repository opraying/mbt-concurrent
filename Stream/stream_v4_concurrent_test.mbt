/// - **Overlay**: verification — Tests for v4 concurrent Stream operators, Sink v4 parity, Take::to_pull, and resource-safety under early termination, failure, and coroutine cancellation.

///|
/// Yield a few scheduler turns so background tasks reach steady state.
async fn yield_turns(n~ : Int32 = 6) -> Unit noraise {
  for _ in 0..<n {
    @async.pause()
  }
}

///|
fn[A] ok_str(value : A) -> @Concurrent.Outcome[A, String] {
  @Concurrent.Outcome::Success(value)
}

///|
fn[A] fail_str(err : String) -> @Concurrent.Outcome[A, String] {
  @Concurrent.Outcome::Failure(err)
}

///|
fn[A] stream_of(
  items : ArrayView[A],
  chunk_size~ : Int32 = 1,
) -> @Stream.Stream[A, String] {
  @Stream.Stream::from_view(items, chunk_size~)
}

///|
/// Build a stream whose resource lifecycle is recorded in `(acquired, finalized)`
/// counters.
fn[A] counted_stream(
  acquired : Ref[Int32],
  finalized : Ref[Int32],
  inner : @Stream.Stream[A, String],
) -> @Stream.Stream[A, String] {
  @Stream.Stream::from_pull((scope, group) => {
    acquired.val = acquired.val + 1
    ignore(
      scope.add_finalizer_or_run("counted_stream", _exit => {
        finalized.val = finalized.val + 1
        Ok(())
      }),
    )
    inner.to_pull(scope, group)
  })
}

///|
/// Build an infinite stream that yields `1, 2, 3, ...`, pausing each step, and
/// tracks `acquired`, `finalized`, and `pulled`.
fn counted_endless(
  acquired : Ref[Int32],
  finalized : Ref[Int32],
  pulled : Ref[Int32],
) -> @Stream.Stream[Int32, String] {
  counted_stream(
    acquired,
    finalized,
    @Stream.Stream::unfold_async(1, n => {
      @async.pause()
      pulled.val = pulled.val + 1
      ok_str(Some((n, n + 1)))
    }),
  )
}

///|
async test "v4 concurrent: merge_halt strategies, merge_left/right/result/async finalize losers" {
  // Left strategy: finite left ends -> infinite right is cancelled and finalized once
  let r_acq : Ref[Int32] = { val: 0, }
  let r_fin : Ref[Int32] = { val: 0, }
  let r_pulled : Ref[Int32] = { val: 0, }
  let left = stream_of([1, 2][:], chunk_size=1)
  let right = counted_endless(r_acq, r_fin, r_pulled)
  let res_left = left.merge_halt(right, halt_strategy=Left).run_collect()
  match res_left {
    Success(xs) => {
      assert_true(xs.contains(1))
      assert_true(xs.contains(2))
    }
    _ => fail("expected merge_halt(Left) success")
  }
  assert_eq(r_acq.val, 1)
  assert_eq(r_fin.val, 1)
  let pulled_after = r_pulled.val
  yield_turns()
  assert_eq(r_pulled.val, pulled_after)

  // Right strategy: finite right ends -> infinite left is cancelled and finalized once
  let l_acq : Ref[Int32] = { val: 0, }
  let l_fin : Ref[Int32] = { val: 0, }
  let l_pulled : Ref[Int32] = { val: 0, }
  let res_right = counted_endless(l_acq, l_fin, l_pulled)
    .merge_halt(stream_of([10, 20][:], chunk_size=1), halt_strategy=Right)
    .run_collect()
  assert_true(res_right.is_success())
  assert_eq(l_acq.val, 1)
  assert_eq(l_fin.val, 1)

  // Either strategy: empty left ends immediately -> infinite right finalized once
  let e_acq : Ref[Int32] = { val: 0, }
  let e_fin : Ref[Int32] = { val: 0, }
  let e_pulled : Ref[Int32] = { val: 0, }
  let empty_ints : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  let res_either = empty_ints
    .merge_halt(counted_endless(e_acq, e_fin, e_pulled), halt_strategy=Either)
    .run_collect()
  assert_true(res_either.is_success())
  assert_eq(e_fin.val, e_acq.val)

  // merge_left (drain_fork) emits only left elements and finalizes infinite right
  let ml_acq : Ref[Int32] = { val: 0, }
  let ml_fin : Ref[Int32] = { val: 0, }
  let ml_pulled : Ref[Int32] = { val: 0, }
  let ml = stream_of([1, 2, 3][:], chunk_size=1)
    .merge_left(counted_endless(ml_acq, ml_fin, ml_pulled))
    .run_collect()
  assert_eq(ml, ok_str([1, 2, 3]))
  assert_eq(ml_fin.val, ml_acq.val)

  // merge_right emits only right elements and finalizes infinite left
  let mr_acq : Ref[Int32] = { val: 0, }
  let mr_fin : Ref[Int32] = { val: 0, }
  let mr_pulled : Ref[Int32] = { val: 0, }
  let mr = counted_endless(mr_acq, mr_fin, mr_pulled)
    .merge_right(stream_of(["a", "b"][:], chunk_size=1))
    .run_collect()
  assert_eq(mr, ok_str(["a", "b"]))
  assert_eq(mr_fin.val, mr_acq.val)

  // merge_result tags left as Ok and right as Err
  let mres = stream_of([1, 2][:])
    .merge_result(stream_of(["x"][:]))
    .run_collect()
  match mres {
    Success(items) => {
      assert_eq(items.length(), 3)
      assert_true(items.contains(Ok(1)))
      assert_true(items.contains(Ok(2)))
      assert_true(items.contains(Err("x")))
    }
    _ => fail("expected merge_result success")
  }

  // merge_async runs effect concurrently and propagates failure
  let bg_ran : Ref[Bool] = { val: false, }
  let ma_ok = stream_of([1, 2][:], chunk_size=1)
    .map_async(x => {
      @async.pause()
      ok_str(x)
    })
    .merge_async(() => {
      bg_ran.val = true
      ok_str(())
    })
    .run_collect()
  assert_eq(ma_ok, ok_str([1, 2]))
  assert_true(bg_ran.val)

  let never_ints : @Stream.Stream[Int32, String] = @Stream.Stream::never()
  let bg_err : async () -> @Concurrent.Outcome[Unit, String] = () => {
    fail_str("bg-err")
  }
  let ma_fail = never_ints.merge_async(bg_err).run_collect()
  assert_eq(ma_fail, fail_str("bg-err"))
}

///|
async test "v4 concurrent: switch_map evicts old inners, propagates failures, cleans up on early take" {
  let inner_acq : Ref[Int32] = { val: 0, }
  let inner_fin : Ref[Int32] = { val: 0, }
  let outer_acq : Ref[Int32] = { val: 0, }
  let outer_fin : Ref[Int32] = { val: 0, }

  let outer = counted_stream(
    outer_acq,
    outer_fin,
    stream_of([1, 2, 3][:], chunk_size=1).map_async(n => {
      yield_turns(n=3)
      ok_str(n)
    }),
  )
  let res = outer
    .switch_map(n => {
      if n < 3 {
        let p : Ref[Int32] = { val: 0, }
        counted_endless(inner_acq, inner_fin, p).map(x => n * 100 + x)
      } else {
        counted_stream(
          inner_acq,
          inner_fin,
          stream_of([301, 302][:], chunk_size=1),
        )
      }
    })
    .run_collect()
  match res {
    Success(xs) => {
      assert_true(xs.contains(301))
      assert_true(xs.contains(302))
    }
    _ => fail("expected switch_map success")
  }
  assert_eq(outer_acq.val, 1)
  assert_eq(outer_fin.val, 1)
  assert_eq(inner_acq.val, inner_fin.val)
  assert_true(inner_fin.val >= 1)

  // Inner failure propagates and finalizes outer + inner
  let f_outer_acq : Ref[Int32] = { val: 0, }
  let f_outer_fin : Ref[Int32] = { val: 0, }
  let f_inner_acq : Ref[Int32] = { val: 0, }
  let f_inner_fin : Ref[Int32] = { val: 0, }
  let failed = counted_stream(
      f_outer_acq,
      f_outer_fin,
      @Stream.Stream::succeed(1).concat(@Stream.Stream::never()),
    )
    .switch_map(_ => {
      let inner_err : @Stream.Stream[Int32, String] = @Stream.Stream::fail(
        "inner-boom",
      )
      counted_stream(f_inner_acq, f_inner_fin, inner_err)
    })
    .run_collect()
  assert_eq(failed, fail_str("inner-boom"))
  assert_eq(f_outer_acq.val, f_outer_fin.val)
  assert_eq(f_inner_acq.val, f_inner_fin.val)

  // Early take finalizes outer and active inners (max_concurrency=2)
  let t_outer_acq : Ref[Int32] = { val: 0, }
  let t_outer_fin : Ref[Int32] = { val: 0, }
  let t_inner_acq : Ref[Int32] = { val: 0, }
  let t_inner_fin : Ref[Int32] = { val: 0, }
  let t_pulled : Ref[Int32] = { val: 0, }
  let taken = counted_endless(t_outer_acq, t_outer_fin, t_pulled)
    .switch_map(
      n => {
        let p : Ref[Int32] = { val: 0, }
        counted_endless(t_inner_acq, t_inner_fin, p).map(k => n * 10 + k)
      },
      max_concurrency=2,
    )
    .take(3)
    .run_collect()
  match taken {
    Success(xs) => assert_eq(xs.length(), 3)
    _ => fail("expected take(3) success")
  }
  assert_eq(t_outer_acq.val, 1)
  assert_eq(t_outer_fin.val, 1)
  assert_eq(t_inner_acq.val, t_inner_fin.val)
}

///|
async test "v4 concurrent: zip_latest_all and race_all" {
  let empty_streams : Array[@Stream.Stream[Int32, String]] = []
  assert_eq(
    @Stream.Stream::zip_latest_all(empty_streams[:]).run_collect(),
    ok_str([]),
  )
  assert_eq(
    @Stream.Stream::race_all(empty_streams[:]).run_collect(),
    ok_str([]),
  )

  let s1 = stream_of([1, 2][:], chunk_size=1)
  let s2 = stream_of([10, 20][:], chunk_size=1)
  let s3 = stream_of([100][:], chunk_size=1)
  let zipped = @Stream.Stream::zip_latest_all([s1, s2, s3][:]).run_collect()
  match zipped {
    Success(snaps) => {
      assert_true(snaps.length() >= 1)
      assert_eq(snaps[snaps.length() - 1], [2, 20, 100])
    }
    _ => fail("expected zip_latest_all success")
  }

  let l1_acq : Ref[Int32] = { val: 0, }
  let l1_fin : Ref[Int32] = { val: 0, }
  let l2_acq : Ref[Int32] = { val: 0, }
  let l2_fin : Ref[Int32] = { val: 0, }
  let slow1 = counted_stream(l1_acq, l1_fin, @Stream.Stream::never())
  let slow2 = counted_stream(l2_acq, l2_fin, @Stream.Stream::never())
  let fast = stream_of([7, 8][:])
  let raced = @Stream.Stream::race_all([slow1, fast, slow2][:]).run_collect()
  assert_eq(raced, ok_str([7, 8]))
  assert_eq(l1_acq.val, l1_fin.val)
  assert_eq(l2_acq.val, l2_fin.val)
}

///|
async test "v4 concurrent: tap_sink, peel, combine, combine_array, zip_with_array" {
  // tap_sink: side-effect sink collects all chunks, downstream sees all elements
  let tapped : Array[Int32] = []
  let sink_fin : Ref[Int32] = { val: 0, }
  let side_sink : @Stream.Sink[Unit, Int32, String] = @Stream.Sink::for_each(x => {
    tapped.push(x)
    ok_str(())
  }).ensuring(() => sink_fin.val = sink_fin.val + 1)
  let out = stream_of([1, 2, 3, 4][:], chunk_size=2)
    .tap_sink(side_sink)
    .run_collect()
  assert_eq(out, ok_str([1, 2, 3, 4]))
  assert_eq(tapped, [1, 2, 3, 4])
  assert_eq(sink_fin.val, 1)

  // tap_sink: sink finishing early lets stream continue and finalizes sink_scope
  let early_sink_fin : Ref[Int32] = { val: 0, }
  let early_sink : @Stream.Sink[Array[Int32], Int32, String] = @Stream.Sink::take(
    1,
  ).ensuring(() => early_sink_fin.val = early_sink_fin.val + 1)
  let out_early = stream_of([1, 2, 3, 4][:], chunk_size=1)
    .tap_sink(early_sink)
    .run_collect()
  assert_eq(out_early, ok_str([1, 2, 3, 4]))
  assert_eq(early_sink_fin.val, 1)

  // tap_sink: failing sink fails the stream
  let bad_sink : @Stream.Sink[Unit, Int32, String] = @Stream.Sink::for_each(x => {
    if x == 2 {
      fail_str("sink-err")
    } else {
      ok_str(())
    }
  })
  let out_fail = stream_of([1, 2, 3, 4][:], chunk_size=1)
    .tap_sink(bad_sink)
    .run_collect()
  assert_eq(out_fail, fail_str("sink-err"))

  // peel: sink takes prefix (2 elems from a 3-elem chunk), remainder gets leftover + tail
  let peel_acq : Ref[Int32] = { val: 0, }
  let peel_fin : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let src = counted_stream(
      peel_acq,
      peel_fin,
      @Stream.Stream::from_arrays([[1, 2, 3], [4, 5]][:]),
    )
    match src.peel(@Stream.Sink::take(2), scope, group) {
      Success((prefix, rest)) => {
        assert_eq(prefix, [1, 2])
        assert_eq(rest.run_collect(), ok_str([3, 4, 5]))
        assert_true(rest.run_collect().is_defect())
      }
      _ => fail("expected peel success")
    }
    ignore(scope.close_sequential(Succeeded, 5000))
  })
  assert_eq(peel_acq.val, 1)
  assert_eq(peel_fin.val, 1)

  // combine: pull alternating elements and stop early, finalizing both sides
  let ca_acq : Ref[Int32] = { val: 0, }
  let ca_fin : Ref[Int32] = { val: 0, }
  let cb_acq : Ref[Int32] = { val: 0, }
  let cb_fin : Ref[Int32] = { val: 0, }
  let pa : Ref[Int32] = { val: 0, }
  let pb : Ref[Int32] = { val: 0, }
  let combined = counted_endless(ca_acq, ca_fin, pa)
    .combine(counted_endless(cb_acq, cb_fin, pb), 0, (step, pl, pr) => {
      if step >= 4 {
        return ok_str(None)
      }
      if step % 2 == 0 {
        match pl.next() {
          Emit(c) => ok_str(Some((c[0], step + 1)))
          End => ok_str(None)
          Halt(cause) => @Concurrent.Outcome::from_cause(cause)
        }
      } else {
        match pr.next() {
          Emit(c) => ok_str(Some((c[0] * 10, step + 1)))
          End => ok_str(None)
          Halt(cause) => @Concurrent.Outcome::from_cause(cause)
        }
      }
    })
    .run_collect()
  assert_eq(combined, ok_str([1, 10, 2, 20]))
  assert_eq(ca_acq.val, 1)
  assert_eq(ca_fin.val, 1)
  assert_eq(cb_acq.val, 1)
  assert_eq(cb_fin.val, 1)

  // combine_array: chunk-level combine
  let c_left : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3, 4]][:],
  )
  let c_right : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[10, 20], [30, 40]][:],
  )
  let c_arr = c_left
    .combine_array(c_right, (), (_s, pl, pr) => {
      match (pl.next(), pr.next()) {
        (Emit(a), Emit(b)) => {
          let out : Array[Int32] = []
          for i in 0..<a.length() {
            out.push(a[i] + b[i])
          }
          ok_str(Some((out, ())))
        }
        _ => ok_str(None)
      }
    })
    .run_collect()
  assert_eq(c_arr, ok_str([11, 22, 33, 44]))

  // zip_with_array: chunk-level zip preserving leftovers across unequal chunks
  let z_left : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2, 3], [4]][:],
  )
  let z_right : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[10], [20, 30, 40]][:],
  )
  let zwa = z_left
    .zip_with_array(z_right, (la, lb) => {
      let n = if la.length() < lb.length() { la.length() } else { lb.length() }
      let out : Array[Int32] = []
      for i in 0..<n {
        out.push(la[i] + lb[i])
      }
      let rem_l : Array[Int32] = []
      for i in n..<la.length() {
        rem_l.push(la[i])
      }
      let rem_r : Array[Int32] = []
      for i in n..<lb.length() {
        rem_r.push(lb[i])
      }
      (out, rem_l, rem_r)
    })
    .run_collect()
  assert_eq(zwa, ok_str([11, 22, 33, 44]))
}

///|
async test "v4 concurrent: group_by routes, detaches abandoned substreams, propagates errors" {
  let acq : Ref[Int32] = { val: 0, }
  let fin : Ref[Int32] = { val: 0, }
  let src = counted_stream(
    acq,
    fin,
    stream_of([1, 2, 3, 4, 5, 6][:], chunk_size=2),
  )
  let sums = src
    .group_by(n => ok_str((n % 2, n)), buffer_size=4)
    .flat_map_concurrent(
      pair => {
        let (k, sub) = pair
        @Stream.Stream::from_async(() => sub.run_sum().map(s => (k, s)))
      },
      max_concurrency=4,
    )
    .run_collect()
  match sums {
    Success(pairs) => {
      assert_eq(pairs.length(), 2)
      assert_true(pairs.contains((0, 12)))
      assert_true(pairs.contains((1, 9)))
    }
    _ => fail("expected group_by sums success")
  }
  assert_eq(acq.val, 1)
  assert_eq(fin.val, 1)

  // Abandoned substream (taking 1 from evens) must NOT stall odds substream
  let detached = stream_of([1, 2, 3, 4, 5, 6, 7, 8][:], chunk_size=1)
    .group_by(n => ok_str((n % 2, n)), buffer_size=1)
    .flat_map_concurrent(
      pair => {
        let (k, sub) = pair
        if k == 0 {
          sub.take(1).map(x => (k, x))
        } else {
          sub.map(x => (k, x))
        }
      },
      max_concurrency=2,
    )
    .run_collect()
  match detached {
    Success(xs) => {
      assert_true(xs.contains((0, 2)))
      assert_true(xs.contains((1, 1)))
      assert_true(xs.contains((1, 3)))
      assert_true(xs.contains((1, 5)))
      assert_true(xs.contains((1, 7)))
    }
    _ => fail("expected detached group_by success")
  }

  // Key function failure propagates
  let err_res = stream_of([1, 2, 3][:], chunk_size=1)
    .group_by(n => if n == 2 { fail_str("bad-key") } else { ok_str((n, n)) })
    .flat_map_concurrent(pair => pair.1, max_concurrency=4)
    .run_collect()
  assert_eq(err_res, fail_str("bad-key"))
}

///|
async test "v4 concurrent: Stream::share multicasts lazily with replay and exact finalization" {
  let acq : Ref[Int32] = { val: 0, }
  let fin : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
    let source = counted_stream(
      acq,
      fin,
      @Stream.Stream::succeed(0)
      .concat(
        @Stream.Stream::from_async_drain(() => {
          ignore(gate.wait())
          ok_str(())
        }),
      )
      .concat(stream_of([1, 2, 3][:], chunk_size=1)),
    )
    let shared = source.share(scope, group, buffer_size=16, replay=1)
    yield_turns()
    assert_eq(acq.val, 0)

    let sub1_seen_zero : @Async.Deferred[Unit, String] = @Async.Deferred::new()
    let sub1_task = group.spawn(() => {
      shared
      .tap(v => if v == 0 { ignore(sub1_seen_zero.succeed(())) })
      .run_collect()
    })
    ignore(sub1_seen_zero.wait())
    assert_eq(acq.val, 1)
    let sub2_task = group.spawn(() => shared.run_collect())
    yield_turns(n=4)
    ignore(gate.succeed(()))
    assert_eq(sub1_task.wait(), ok_str([0, 1, 2, 3]))
    assert_eq(sub2_task.wait(), ok_str([0, 1, 2, 3]))
    assert_eq(acq.val, 1)
    assert_eq(fin.val, 1)

    // Early exit of last subscriber immediately stops an endless shared stream
    let e_acq : Ref[Int32] = { val: 0, }
    let e_fin : Ref[Int32] = { val: 0, }
    let e_pulled : Ref[Int32] = { val: 0, }
    let shared_endless = counted_endless(e_acq, e_fin, e_pulled).share(
      scope,
      group,
      buffer_size=4,
    )
    let t1 = shared_endless.take(2).run_collect()
    assert_eq(t1, ok_str([1, 2]))
    assert_eq(e_acq.val, 1)
    assert_eq(e_fin.val, 1)
    let t2 = shared_endless.take(2).run_collect()
    assert_eq(t2, ok_str([1, 2]))
    assert_eq(e_acq.val, 2)
    assert_eq(e_fin.val, 2)

    ignore(scope.close_sequential(Succeeded, 5000))
  })
}

///|
async test "v4 runners & helpers: run_sum/fold_async/for_each_while/array, mk_string/bytes, limit_bytes, catch_cause_filter, partition_queue, to_pubsub_take, Take::to_pull" {
  assert_eq(stream_of([1, 2, 3, 4][:], chunk_size=2).run_sum(), ok_str(10))
  assert_eq(
    stream_of([1, 2, 3][:]).run_fold_async(0, (acc, x) => ok_str(acc + x * 2)),
    ok_str(12),
  )
  let seen : Array[Int32] = []
  let rfw = stream_of([1, 2, 3, 4][:], chunk_size=1).run_for_each_while(x => {
    seen.push(x)
    ok_str(x < 2)
  })
  assert_eq(rfw, ok_str(()))
  assert_eq(seen, [1, 2])

  let chunks_seen : Array[Int32] = []
  let arr_s : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3, 4, 5]][:],
  )
  let rfa = arr_s.run_for_each_array(c => {
    chunks_seen.push(c.length())
    ok_str(())
  })
  assert_eq(rfa, ok_str(()))
  assert_eq(chunks_seen, [2, 3])

  assert_eq(stream_of(["hel", "lo", "!"][:]).mk_string(), ok_str("hello!"))
  assert_eq(
    stream_of([b"\x01\x02", b"\x03\x04\x05"][:]).mk_bytes(),
    ok_str(b"\x01\x02\x03\x04\x05"),
  )

  // limit_bytes stops and finalizes upstream when crossing limit, switches to fallback
  let lb_acq : Ref[Int32] = { val: 0, }
  let lb_fin : Ref[Int32] = { val: 0, }
  let limited = counted_stream(
      lb_acq,
      lb_fin,
      stream_of([b"\x01\x02", b"\x03\x04\x05", b"\x06"][:], chunk_size=1),
    )
    .limit_bytes(4L, () => @Stream.Stream::succeed(b"\xff"))
    .mk_bytes()
  assert_eq(limited, ok_str(b"\x01\x02\xff"))
  assert_eq(lb_acq.val, 1)
  assert_eq(lb_fin.val, 1)

  // catch_cause_filter selectively recovers defects
  let die_s : @Stream.Stream[Int32, String] = @Stream.Stream::die(
    "boom",
    location="test",
  )
  let recovered = die_s
    .catch_cause_filter(c => {
      if c.find_die() is Some(_) {
        Some(@Stream.Stream::succeed(99))
      } else {
        None
      }
    })
    .run_collect()
  assert_eq(recovered, ok_str([99]))

  // partition_queue
  let pq_acq : Ref[Int32] = { val: 0, }
  let pq_fin : Ref[Int32] = { val: 0, }
  let pq_scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let (evens_q, odds_q) = counted_stream(
      pq_acq,
      pq_fin,
      stream_of([1, 2, 3, 4, 5][:], chunk_size=2),
    ).partition_queue(x => x % 2 == 0, pq_scope, group, buffer_size=8)
    let evens_t = group.spawn(() => {
      @Stream.Stream::from_queue(evens_q).run_collect()
    })
    let odds_t = group.spawn(() => {
      @Stream.Stream::from_queue(odds_q).run_collect()
    })
    assert_eq(evens_t.wait(), ok_str([2, 4]))
    assert_eq(odds_t.wait(), ok_str([1, 3, 5]))
    ignore(pq_scope.close_sequential(Succeeded, 5000))
  })
  assert_eq(pq_acq.val, 1)
  assert_eq(pq_fin.val, 1)

  // to_pubsub_take + from_pubsub_take roundtrip
  let ps : @State.BackpressurePubSub[@Stream.Take[Int32, String]] = @State.BackpressurePubSub::bounded(
    8,
  )
  @async.with_task_group(group => {
    let consumer = group.spawn(() => {
      @Stream.Stream::from_pubsub_take(ps).run_collect()
    })
    yield_turns(n=3)
    let pub_out = stream_of([10, 20, 30][:], chunk_size=2).to_pubsub_take(ps)
    assert_eq(pub_out, ok_str(()))
    assert_eq(consumer.wait(), ok_str([10, 20, 30]))
  })

  // Take::to_pull emits step once, then End
  let take_c : @Stream.Take[Int32, String] = @Stream.Take::chunk([1, 2][:])
  let tp = take_c.to_pull()
  assert_eq(tp.next(), @Stream.PullStep::Emit([1, 2]))
  assert_eq(tp.next(), @Stream.PullStep::End)
  let take_e : @Stream.Take[Int32, String] = @Stream.Take::fail("nope")
  let tp_err = take_e.to_pull()
  match tp_err.next() {
    Halt(c) => assert_eq(c.first_failure(), Some("nope"))
    _ => fail("expected Halt")
  }
  assert_eq(tp_err.next(), @Stream.PullStep::End)
}

///|
async test "v4 Sink parity constructors, folds, transforms, and lifecycle hooks" {
  let empty_ints : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  let runs : Ref[Int32] = { val: 0, }
  let s_sync : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::sync(() => {
    runs.val = runs.val + 1
    runs.val
  })
  assert_eq(empty_ints.run(s_sync), ok_str(1))
  assert_eq(empty_ints.run(s_sync), ok_str(2))

  let s_susp : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::suspend(() => {
    @Stream.Sink::sum()
  })
  assert_eq(stream_of([1, 2, 3][:]).run(s_susp), ok_str(6))
  assert_eq(
    empty_ints.run(@Stream.Sink::from_async(() => ok_str(42))),
    ok_str(42),
  )
  let s_fail : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::fail_sync(() => {
    "boom"
  })
  assert_eq(empty_ints.run(s_fail), fail_str("boom"))
  let s_fail_c : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::fail_cause_sync(() => {
      @Concurrent.Cause::fail("c")
    },
  )
  assert_eq(empty_ints.run(s_fail_c), fail_str("c"))
  assert_eq(
    stream_of([1, 2, 3][:]).run(
      @Stream.Sink::unwrap(() => ok_str(@Stream.Sink::sum())),
    ),
    ok_str(6),
  )
  assert_eq(
    stream_of([1, 2, 3][:]).run(@Stream.Sink::sum().as_value("ok")),
    ok_str("ok"),
  )

  // map_async, map_input_async, map_input_chunks_async
  assert_eq(
    stream_of([1, 2, 3][:]).run(
      @Stream.Sink::sum().map_async(n => ok_str(n * 10)),
    ),
    ok_str(60),
  )
  assert_eq(
    stream_of([1, 2, 3][:]).run(
      @Stream.Sink::sum().map_input_async(n => ok_str(n * 2)),
    ),
    ok_str(12),
  )
  let arr_in : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3]][:],
  )
  assert_eq(
    arr_in.run(
      @Stream.Sink::sum().map_input_chunks_async(c => {
        let out : Array[Int32] = []
        for x in c {
          out.push(x + 1)
        }
        ok_str(out)
      }),
    ),
    ok_str(9),
  )

  // catch_cause, on_exit, ensuring
  let exit_seen : Ref[Bool] = { val: false, }
  let ensured : Ref[Int32] = { val: 0, }
  let recovered = empty_ints.run(
    @Stream.Sink::fail("e1")
    .on_exit(st => {
      exit_seen.val = st is Failed(_)
      Ok(())
    })
    .ensuring(() => ensured.val = ensured.val + 1)
    .catch_cause(_ => @Stream.Sink::succeed(77)),
  )
  assert_eq(recovered, ok_str(77))
  assert_true(exit_seen.val)
  assert_eq(ensured.val, 1)

  // find, find_async, take_until, take_until_async, take_while_async
  assert_eq(
    stream_of([1, 3, 4, 6][:]).run(@Stream.Sink::find(x => x % 2 == 0)),
    ok_str(Some(4)),
  )
  assert_eq(
    stream_of([1, 3, 5][:]).run(@Stream.Sink::find(x => x % 2 == 0)),
    ok_str(None),
  )
  assert_eq(
    stream_of([1, 3, 6, 8][:]).run(@Stream.Sink::find_async(x => ok_str(x > 5))),
    ok_str(Some(6)),
  )
  assert_eq(
    stream_of([1, 2, 3, 4][:]).run(@Stream.Sink::take_until(x => x == 3)),
    ok_str([1, 2, 3]),
  )
  assert_eq(
    stream_of([1, 2, 3, 4][:]).run(
      @Stream.Sink::take_until_async(x => ok_str(x == 2)),
    ),
    ok_str([1, 2]),
  )
  assert_eq(
    stream_of([1, 2, 3, 4][:]).run(
      @Stream.Sink::take_while_async(x => ok_str(x < 3)),
    ),
    ok_str([1, 2]),
  )

  // for_each_while_chunk, fold_chunks, reduce*, with_duration
  let chunk_lens : Array[Int32] = []
  let chunk_src : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3], [4, 5]][:],
  )
  let fwc = chunk_src.run(
    @Stream.Sink::for_each_while_chunk(c => {
      chunk_lens.push(c.length())
      ok_str(c.length() > 1)
    }),
  )
  assert_eq(fwc, ok_str(()))
  assert_eq(chunk_lens, [2, 1])

  let fold_src : @Stream.Stream[Int32, String] = @Stream.Stream::from_arrays(
    [[1, 2], [3, 4, 5]][:],
  )
  assert_eq(
    fold_src.run(@Stream.Sink::fold_chunks(0, (acc, c) => acc + c.length())),
    ok_str(5),
  )
  assert_eq(
    stream_of([1, 2, 3][:]).run(@Stream.Sink::reduce(() => 10, (a, x) => a + x)),
    ok_str(16),
  )
  assert_eq(
    stream_of([1, 2, 3][:]).run(
      @Stream.Sink::reduce_async(() => 0, (a, x) => ok_str(a + x)),
    ),
    ok_str(6),
  )
  assert_eq(
    stream_of([1, 2, 3, 4][:]).run(
      @Stream.Sink::reduce_while(() => 0, s => s < 3, (a, x) => a + x),
    ),
    ok_str(3),
  )
  assert_eq(
    stream_of([1, 2, 3, 4][:]).run(
      @Stream.Sink::reduce_while_async(() => 0, s => s < 3, (a, x) => {
        ok_str(a + x)
      }),
    ),
    ok_str(3),
  )

  // with_duration on TestClock
  let tc = @Concurrent.TestClock::new()
  let aclk = @Async.AsyncClock::from_test_clock(tc)
  let timed_out = stream_of([1, 2][:], chunk_size=1)
    .tap(_ => ignore(tc.adjust(25L)))
    .run(@Stream.Sink::sum().with_duration(clock=aclk))
  assert_eq(timed_out, ok_str((3, @Concurrent.Duration::millis(50L))))

  // Sink::never cancels cleanly
  @async.with_task_group(group => {
    let t = group.spawn(() => {
      let s : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::never()
      empty_ints.run(s)
    })
    yield_turns(n=3)
    t.cancel()
    let _ = @async.protect_from_cancel(() => ignore(t.wait())) catch { _ => () }
  })
}

///|
async test "resource safety: coroutine cancellation finalizes every concurrent operator exactly once" {
  let verify_cancel = async fn(
    build : (@Stream.Stream[Int32, String]) -> @Stream.Stream[Int32, String],
  ) -> Unit {
    let acq : Ref[Int32] = { val: 0, }
    let fin : Ref[Int32] = { val: 0, }
    let pulled : Ref[Int32] = { val: 0, }
    @async.with_task_group(group => {
      let src = counted_endless(acq, fin, pulled)
      let task = group.spawn(allow_failure=true, () => {
        ignore(build(src).run_drain())
      })
      yield_turns(n=8)
      task.cancel()
      let _ = @async.protect_from_cancel(() => ignore(task.wait())) catch {
        _ => ()
      }
    })
    assert_eq(acq.val, 1)
    assert_eq(fin.val, 1)
    let after = pulled.val
    yield_turns(n=6)
    assert_eq(pulled.val, after)
  }

  verify_cancel(s => {
    s.map_async(
      x => {
        @async.pause()
        ok_str(x)
      },
      max_concurrency=3,
    )
  })
  verify_cancel(s => {
    s.map_async(
      x => {
        @async.pause()
        ok_str(x)
      },
      max_concurrency=3,
      unordered=true,
    )
  })
  verify_cancel(s => s.flat_map(x => @Stream.Stream::succeed(x)))
  verify_cancel(s => {
    s.flat_map_concurrent(
      x => stream_of([x, x + 1][:], chunk_size=1),
      max_concurrency=3,
    )
  })
  verify_cancel(s => {
    s.switch_map(
      x => {
        @Stream.Stream::unfold_async(0, k => {
          @async.pause()
          ok_str(Some((x + k, k + 1)))
        })
      },
      max_concurrency=2,
    )
  })
  verify_cancel(s => s.merge(@Stream.Stream::never()))
  verify_cancel(s => s.merge_halt(@Stream.Stream::never(), halt_strategy=Either))
  verify_cancel(s => s.buffer(4))
  verify_cancel(s => s.buffer_array(4))
  verify_cancel(s => {
    s.tap_sink(
      @Stream.Sink::for_each(_ => {
        @async.pause()
        ok_str(())
      }),
    )
  })
  verify_cancel(s => {
    s
    .group_by(x => ok_str((x % 3, x)), buffer_size=4)
    .flat_map_concurrent(pair => pair.1, max_concurrency=4)
  })
  verify_cancel(s => s.debounce(@Concurrent.Duration::millis(50L)))

  // broadcast cancellation + scope close
  let b_acq : Ref[Int32] = { val: 0, }
  let b_fin : Ref[Int32] = { val: 0, }
  let b_pulled : Ref[Int32] = { val: 0, }
  let b_scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let subs = counted_endless(b_acq, b_fin, b_pulled).broadcast(
      2,
      b_scope,
      group,
      buffer_size=4,
    )
    let c1 = group.spawn(allow_failure=true, () => ignore(subs[0].run_drain()))
    let c2 = group.spawn(allow_failure=true, () => ignore(subs[1].run_drain()))
    yield_turns(n=6)
    c1.cancel()
    c2.cancel()
    let _ = @async.protect_from_cancel(() => ignore(c1.wait())) catch {
      _ => ()
    }
    let _ = @async.protect_from_cancel(() => ignore(c2.wait())) catch {
      _ => ()
    }
    ignore(b_scope.close_sequential(Succeeded, 5000))
  })
  assert_eq(b_acq.val, 1)
  assert_eq(b_fin.val, 1)
  let b_after = b_pulled.val
  yield_turns(n=6)
  assert_eq(b_pulled.val, b_after)
}

///|
async test "resource safety: early termination and upstream failure finalize every concurrent operator exactly once" {
  let verify_early = async fn(
    build : (@Stream.Stream[Int32, String]) -> @Stream.Stream[Int32, String],
  ) -> Unit {
    let acq : Ref[Int32] = { val: 0, }
    let fin : Ref[Int32] = { val: 0, }
    let pulled : Ref[Int32] = { val: 0, }
    let out = build(counted_endless(acq, fin, pulled)).take(2).run_collect()
    match out {
      Success(xs) => assert_eq(xs.length(), 2)
      _ => fail("expected take(2) success")
    }
    assert_eq(acq.val, 1)
    assert_eq(fin.val, 1)
    let after = pulled.val
    yield_turns(n=6)
    assert_eq(pulled.val, after)
  }

  verify_early(s => s.map_async(x => ok_str(x), max_concurrency=3))
  verify_early(s => {
    s.map_async(x => ok_str(x), max_concurrency=3, unordered=true)
  })
  verify_early(s => s.flat_map(x => stream_of([x, x + 1][:])))
  verify_early(s => {
    s.flat_map_concurrent(x => @Stream.Stream::succeed(x), max_concurrency=3)
  })
  verify_early(s => {
    s.switch_map(x => @Stream.Stream::succeed(x), max_concurrency=2)
  })
  verify_early(s => s.merge(@Stream.Stream::never()))
  verify_early(s => s.merge_halt(@Stream.Stream::never(), halt_strategy=Left))
  verify_early(s => s.buffer(4))
  verify_early(s => s.buffer_array(4))
  verify_early(s => s.tap_sink(@Stream.Sink::drain()))
  verify_early(s => {
    s
    .group_by(x => ok_str((x % 2, x)), buffer_size=4)
    .flat_map_concurrent(pair => pair.1, max_concurrency=4)
  })

  let verify_fail = async fn(
    build : (@Stream.Stream[Int32, String]) -> @Stream.Stream[Int32, String],
  ) -> Unit {
    let acq : Ref[Int32] = { val: 0, }
    let fin : Ref[Int32] = { val: 0, }
    let failing = counted_stream(
      acq,
      fin,
      stream_of([1, 2][:], chunk_size=1).concat(@Stream.Stream::fail("up-err")),
    )
    let out = build(failing).run_collect()
    assert_eq(out, fail_str("up-err"))
    assert_eq(acq.val, 1)
    assert_eq(fin.val, 1)
  }

  verify_fail(s => s.map_async(x => ok_str(x), max_concurrency=2))
  verify_fail(s => s.flat_map(x => @Stream.Stream::succeed(x)))
  verify_fail(s => {
    s.flat_map_concurrent(x => @Stream.Stream::succeed(x), max_concurrency=2)
  })
  verify_fail(s => {
    s.switch_map(x => @Stream.Stream::succeed(x), max_concurrency=2)
  })
  verify_fail(s => s.merge(@Stream.Stream::succeed(99)))
  verify_fail(s => s.buffer(4))
  verify_fail(s => s.buffer_array(4))
  verify_fail(s => s.tap_sink(@Stream.Sink::drain()))
  verify_fail(s => {
    s
    .group_by(x => ok_str((x % 2, x)), buffer_size=4)
    .flat_map_concurrent(pair => pair.1, max_concurrency=2)
  })
}
