///|
async test "constructors: empty, succeed, fail, fail_cause, die, from_view, from_iter, range, unfold, repeat_value" {
  let empty_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::empty().run_collect()
  assert_eq(empty_out, @Concurrent.Outcome::Success([]))

  let single_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::succeed(
    42,
  ).run_collect()
  assert_eq(single_out, @Concurrent.Outcome::Success([42]))

  let fail_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::fail(
    "boom",
  ).run_collect()
  assert_eq(fail_out, @Concurrent.Outcome::Failure("boom"))

  let cause_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::fail_cause(
    @Concurrent.Cause::fail("c1").append_reason(Fail("c2")),
  ).run_collect()
  assert_eq(cause_out.primary_error(), Some("c1"))

  let die_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::die(
    "fatal bug",
  ).run_collect()
  assert_true(die_out.is_defect())

  // from_view chunking preserves chunk boundaries when inspected via map_chunks
  let chunk_sizes : Array[Int32] = []
  let view_src : Array[Int32] = [1, 2, 3, 4, 5, 6, 7]
  let view_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      view_src[:],
      chunk_size=3,
    )
    .map_chunks(c => {
      chunk_sizes.push(c.length())
      c.to_owned()
    })
    .run_collect()
  assert_eq(view_out, @Concurrent.Outcome::Success([1, 2, 3, 4, 5, 6, 7]))
  assert_eq(chunk_sizes, [3, 3, 1])

  // from_iter lazy chunking
  let iter_src : Array[Int32] = [10, 20, 30, 40, 50]
  let iter_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_iter(
    iter_src.iter(),
    chunk_size=2,
  ).run_collect()
  assert_eq(iter_out, @Concurrent.Outcome::Success([10, 20, 30, 40, 50]))

  // range ascending, stepped, descending, and zero-step
  let r1 : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::range(
    0, 5,
  ).run_collect()
  assert_eq(r1, @Concurrent.Outcome::Success([0, 1, 2, 3, 4]))
  let r2 : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::range(
    1,
    10,
    step=3,
    chunk_size=2,
  ).run_collect()
  assert_eq(r2, @Concurrent.Outcome::Success([1, 4, 7]))
  let r3 : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::range(
    5,
    0,
    step=-2,
  ).run_collect()
  assert_eq(r3, @Concurrent.Outcome::Success([5, 3, 1]))
  let r0 : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::range(
    0,
    5,
    step=0,
  ).run_collect()
  assert_eq(r0, @Concurrent.Outcome::Success([]))

  // unfold and repeat_value
  let unf : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::unfold(
    1,
    s => if s <= 4 { Some((s * 10, s + 1)) } else { None },
  ).run_collect()
  assert_eq(unf, @Concurrent.Outcome::Success([10, 20, 30, 40]))

  let rep : @Concurrent.Outcome[Array[String], String] = @Stream.Stream::repeat_value(
      "x",
    )
    .take(4)
    .run_collect()
  assert_eq(rep, @Concurrent.Outcome::Success(["x", "x", "x", "x"]))
}

///|
async test "unfold_async, tick, from_pubsub, and PullStep End vs E separation" {
  // unfold_async emits values and halts with typed E without confusing End with E
  let ua : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::unfold_async(
    0,
    s => {
      @async.sleep(2)
      if s < 3 {
        @Concurrent.Outcome::Success(Some((s + 1, s + 1)))
      } else {
        @Concurrent.Outcome::Success(None)
      }
    },
  ).run_collect()
  assert_eq(ua, @Concurrent.Outcome::Success([1, 2, 3]))

  // Inspect PullStep directly via with_pull: End is distinct from Halt(Fail(E))
  let steps : Array[@Stream.PullStep[Int32, String]] = []
  let wp : @Concurrent.Outcome[Unit, String] = @Stream.Stream::succeed(9)
    .concat(@Stream.Stream::empty())
    .with_pull(pull => {
      steps.push(pull.next())
      steps.push(pull.next())
      @Concurrent.Outcome::Success(())
    })
  assert_eq(wp, @Concurrent.Outcome::Success(()))
  assert_eq(steps, [@Stream.PullStep::Emit([9]), @Stream.PullStep::End])

  // tick emits immediately then every interval_ms
  let t0 = @async.now()
  let ticks : @Concurrent.Outcome[Int32, String] = @Stream.Stream::tick(15)
    .take(3)
    .run_count()
  let elapsed = @async.now() - t0
  assert_eq(ticks, @Concurrent.Outcome::Success(3))
  assert_true(elapsed >= 20L)

  // from_pubsub subscribes and unsubscribes deterministically on take(2)
  let bus : @Async.PubSub[Int32] = @Async.PubSub::new()
  let collected : Ref[Array[Int32]] = { val: [], }
  @async.with_task_group(group => {
    let reader = group.spawn(() => {
      let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_pubsub(bus)
      s.take(2).run_collect()
    })
    @async.sleep(10)
    assert_eq(bus.subscriber_count(), 1)
    ignore(bus.publish(101))
    ignore(bus.publish(202))
    ignore(bus.publish(303))
    match reader.wait() {
      Success(arr) => collected.val = arr
      _ => abort("expected pubsub stream success")
    }
  })
  assert_eq(collected.val, [101, 202])
  // Scope closed on take(2) -> unsubscribed automatically!
  assert_eq(bus.subscriber_count(), 0)
  bus.close()
}

///|
async test "combinators: map, filter, filter_map, flat_map, tap, tap_async, scan, take/drop, concat, zip, interleave, changes, grouped" {
  let tapped : Array[Int32] = []
  let pipe_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::range(
      1,
      10,
      chunk_size=3,
    )
    .filter(x => x % 2 == 1) // 1, 3, 5, 7, 9
    .tap(x => tapped.push(x))
    .filter_map(x => if x > 1 { Some(x * 2) } else { None }) // 6, 10, 14, 18
    .drop(1) // 10, 14, 18
    .take(2) // 10, 14
    .prepend(0) // 0, 10, 14
    .append(99) // 0, 10, 14, 99
    .run_collect()
  assert_eq(pipe_out, @Concurrent.Outcome::Success([0, 10, 14, 99]))
  assert_true(tapped.length() >= 3)

  // tap_async is lazy per element so take(2) only taps 2 elements
  let async_tapped : Array[Int32] = []
  let ta_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
      chunk_size=5,
    )
    .tap_async(x => {
      async_tapped.push(x)
      @Concurrent.Outcome::Success(())
    })
    .take(2)
    .run_collect()
  assert_eq(ta_out, @Concurrent.Outcome::Success([1, 2]))
  assert_eq(async_tapped, [1, 2])

  // flat_map with per-inner-stream scoped finalizer ordering
  let fm_log : Array[String] = []
  let fm_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2][:],
    )
    .flat_map(n => {
      @Stream.Stream::from_view([n * 10, n * 10 + 1][:]).ensuring(() => {
        fm_log.push("closed-\{n}")
      })
    })
    .run_collect()
  assert_eq(fm_out, @Concurrent.Outcome::Success([10, 11, 20, 21]))
  assert_eq(fm_log, ["closed-1", "closed-2"])

  // scan
  let sc : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .scan(0, (acc, x) => acc + x)
    .run_collect()
  assert_eq(sc, @Concurrent.Outcome::Success([0, 1, 3, 6]))

  // take_while & drop_while
  let tw : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 2, 1][:],
      chunk_size=2,
    )
    .take_while(x => x < 4)
    .run_collect()
  assert_eq(tw, @Concurrent.Outcome::Success([1, 2, 3]))

  let dw : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 2][:],
      chunk_size=2,
    )
    .drop_while(x => x < 3)
    .run_collect()
  assert_eq(dw, @Concurrent.Outcome::Success([3, 4, 2]))

  // zip closes infinite partner scope cleanly
  let inf_closed : Ref[Bool] = { val: false, }
  let inf : @Stream.Stream[Int32, String] = @Stream.Stream::repeat_value(7).ensuring(() => {
      inf_closed.val = true
    },
  )
  let zipped : @Concurrent.Outcome[Array[(Int32, Int32)], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
      chunk_size=2,
    )
    .zip(inf)
    .run_collect()
  assert_eq(zipped, @Concurrent.Outcome::Success([(1, 7), (2, 7), (3, 7)]))
  assert_true(inf_closed.val)

  // interleave
  let il : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 3, 5, 7][:],
      chunk_size=2,
    )
    .interleave(@Stream.Stream::from_view([2, 4][:]))
    .run_collect()
  assert_eq(il, @Concurrent.Outcome::Success([1, 2, 3, 4, 5, 7]))

  // changes & grouped
  let ch : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 1, 2, 2, 2, 3, 1, 1][:],
      chunk_size=3,
    )
    .changes()
    .run_collect()
  assert_eq(ch, @Concurrent.Outcome::Success([1, 2, 3, 1]))

  let grp : @Concurrent.Outcome[Array[Array[Int32]], String] = @Stream.Stream::range(
      1,
      8,
      chunk_size=2,
    )
    .grouped(3)
    .run_collect()
  assert_eq(grp, @Concurrent.Outcome::Success([[1, 2, 3], [4, 5, 6], [7]]))
}

///|
async test "map_async enforces max_concurrency bound in ordered and unordered modes" {
  // Ordered mode: max_concurrency = 3, verify peak <= 3 and output order preserved
  let active : Ref[Int32] = { val: 0, }
  let peak : Ref[Int32] = { val: 0, }
  let ord_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::range(
      1,
      10,
      chunk_size=4,
    )
    .map_async(
      n => {
        active.val = active.val + 1
        if active.val > peak.val {
          peak.val = active.val
        }
        defer {
          active.val = active.val - 1
        }
        // Reverse delay so later items finish faster, proving ordering is preserved
        @async.sleep((10 - n) * 5)
        @Concurrent.Outcome::Success(n * 10)
      },
      max_concurrency=3,
      unordered=false,
    )
    .run_collect()
  assert_eq(
    ord_out,
    @Concurrent.Outcome::Success([10, 20, 30, 40, 50, 60, 70, 80, 90]),
  )
  assert_eq(active.val, 0)
  assert_true(peak.val >= 2 && peak.val <= 3)

  // Unordered mode: max_concurrency = 2, fast item overtakes slow item
  let u_active : Ref[Int32] = { val: 0, }
  let u_peak : Ref[Int32] = { val: 0, }
  let unord_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4][:],
    )
    .map_async(
      n => {
        u_active.val = u_active.val + 1
        if u_active.val > u_peak.val {
          u_peak.val = u_active.val
        }
        defer {
          u_active.val = u_active.val - 1
        }
        let delay = if n == 1 { 50 } else { 5 }
        @async.sleep(delay)
        @Concurrent.Outcome::Success(n)
      },
      max_concurrency=2,
      unordered=true,
    )
    .run_collect()
  match unord_out {
    Success(arr) => {
      assert_eq(arr.length(), 4)
      // Item 2 finished well before item 1
      assert_eq(arr[0], 2)
      let sorted = arr.copy()
      sorted.sort()
      assert_eq(sorted, [1, 2, 3, 4])
    }
    _ => abort("expected unordered map_async success")
  }
  assert_eq(u_active.val, 0)
  assert_true(u_peak.val <= 2)
}

///|
async test "grouped_within flushes partial batch on timer AND full batch immediately" {
  // Part A: partial batch flushes on window timer (50ms) well before the 220ms pause ends
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(0, s => {
    if s == 0 {
      @Concurrent.Outcome::Success(Some((1, 1)))
    } else if s == 1 {
      @Concurrent.Outcome::Success(Some((2, 2)))
    } else if s == 2 {
      @async.sleep(220)
      @Concurrent.Outcome::Success(Some((3, 3)))
    } else if s == 3 {
      @Concurrent.Outcome::Success(Some((4, 4)))
    } else if s == 4 {
      @Concurrent.Outcome::Success(Some((5, 5)))
    } else {
      @Concurrent.Outcome::Success(None)
    }
  })
  let batch_times : Array[(Array[Int32], Int64)] = []
  let t0 = @async.now()
  let out : @Concurrent.Outcome[Unit, String] = src
    .grouped_within(3, 50)
    .run_for_each(batch => {
      batch_times.push((batch, @async.now() - t0))
      @Concurrent.Outcome::Success(())
    })
  assert_eq(out, @Concurrent.Outcome::Success(()))
  assert_eq(batch_times.length(), 2)
  assert_eq(batch_times[0].0, [1, 2])
  assert_eq(batch_times[1].0, [3, 4, 5])
  assert_true(batch_times[0].1 >= 30L && batch_times[0].1 < 180L)

  // Part B: full batch flushes IMMEDIATELY without waiting for a 500ms window
  let fast_then_stall : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [10, 20, 30][:],
  ).concat(
    @Stream.Stream::unfold_async(0, _ => {
      @async.sleep(500)
      @Concurrent.Outcome::Success(None)
    }),
  )
  let t1 = @async.now()
  let first_batch = fast_then_stall.grouped_within(3, 500).take(1).run_collect()
  let full_elapsed = @async.now() - t1
  assert_eq(first_batch, @Concurrent.Outcome::Success([[10, 20, 30]]))
  assert_true(full_elapsed < 200L)
}

///|
async test "debounce suppresses rapid bursts and emits settled values" {
  // Burst 1, 2, 3 spaced 10ms apart; quiet 80ms -> emits 3; then 4, 5 spaced 10ms -> stream ends -> emits 5
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(0, s => {
    match s {
      0 => @Concurrent.Outcome::Success(Some((1, 1)))
      1 => {
        @async.sleep(10)
        @Concurrent.Outcome::Success(Some((2, 2)))
      }
      2 => {
        @async.sleep(10)
        @Concurrent.Outcome::Success(Some((3, 3)))
      }
      3 => {
        @async.sleep(80)
        @Concurrent.Outcome::Success(Some((4, 4)))
      }
      4 => {
        @async.sleep(10)
        @Concurrent.Outcome::Success(Some((5, 5)))
      }
      _ => @Concurrent.Outcome::Success(None)
    }
  })
  let out = src.debounce(40).run_collect()
  assert_eq(out, @Concurrent.Outcome::Success([3, 5]))
}

///|
async test "throttle enforces max_items per window_ms without dropping elements" {
  let t0 = @async.now()
  let out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .throttle(2, 35)
    .run_collect()
  let elapsed = @async.now() - t0
  assert_eq(out, @Concurrent.Outcome::Success([1, 2, 3, 4, 5]))
  // 5 items at 2 per 35ms needs 2 full window waits (>= ~60ms allowing timer jitter)
  assert_true(elapsed >= 55L)
}

///|
async test "split_lines handles LF, CR, CRLF, cross-chunk CRLF, empty lines, and trailing text" {
  let chunks : Array[String] = [
    "alpha\nbeta\r", "\ngamma\rdelta\n", "\n", "hel", "lo\r", "", "\nworld",
  ]
  let out : @Concurrent.Outcome[Array[String], String] = @Stream.Stream::from_view(
      chunks[:],
      chunk_size=2,
    )
    .split_lines()
    .run_collect()
  assert_eq(
    out,
    @Concurrent.Outcome::Success([
      "alpha", "beta", "gamma", "delta", "", "hello", "world",
    ]),
  )

  // Trailing newline does not emit an extra empty line
  let out2 : @Concurrent.Outcome[Array[String], String] = @Stream.Stream::from_view(
      ["one\ntwo\n"][:],
    )
    .split_lines()
    .run_collect()
  assert_eq(out2, @Concurrent.Outcome::Success(["one", "two"]))
}

///|
async test "error recovery: map_error, catch_all, or_else preserve defects" {
  let mapped : @Concurrent.Outcome[Array[Int32], Int32] = @Stream.Stream::fail(
      "err",
    )
    .map_error(s => s.length())
    .run_collect()
  assert_eq(mapped, @Concurrent.Outcome::Failure(3))

  let recovered : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::succeed(
      1,
    )
    .concat(@Stream.Stream::fail("oops"))
    .catch_all(e => @Stream.Stream::succeed(e.length()))
    .run_collect()
  assert_eq(recovered, @Concurrent.Outcome::Success([1, 4]))

  let fallback : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::fail(
      "bad",
    )
    .or_else(() => @Stream.Stream::from_view([7, 8][:]))
    .run_collect()
  assert_eq(fallback, @Concurrent.Outcome::Success([7, 8]))

  // catch_all MUST NOT swallow defects (even when combined with a Fail in Cause)!
  let dying : @Stream.Stream[Int32, String] = @Stream.Stream::die(
    "invariant broken",
  )
  let defect_not_caught : @Concurrent.Outcome[Array[Int32], String] = dying
    .catch_all(_e => @Stream.Stream::succeed(0))
    .run_collect()
  assert_true(defect_not_caught.is_defect())

  let recover_called : Ref[Bool] = { val: false, }
  let combined_cause : @Concurrent.Cause[String] = @Concurrent.Cause::fail("e").combine(
    @Concurrent.Cause::die({ message: "combined-defect", location: "test", }),
  )
  let combined_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::fail_cause(
      combined_cause,
    )
    .catch_all(_e => {
      recover_called.val = true
      @Stream.Stream::succeed(0)
    })
    .run_collect()
  assert_false(recover_called.val)
  assert_true(combined_out.is_defect())

  let combined_int : @Concurrent.Cause[String] = @Concurrent.Cause::fail("e").combine(
    @Concurrent.Cause::interrupt(UserRequested("combined-cancel")),
  )
  let combined_int_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::fail_cause(
      combined_int,
    )
    .catch_all(_e => {
      recover_called.val = true
      @Stream.Stream::succeed(0)
    })
    .run_collect()
  assert_false(recover_called.val)
  assert_true(combined_int_out.is_interrupted())
}

///|
async test "Sink combinators and Stream runners: collect_all, drain, count, head, last, fold, fold_until, for_each, take, sum_int, mk_string, map, contramap" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    1,
    6,
    chunk_size=2,
  )
  assert_eq(s.run_drain(), @Concurrent.Outcome::Success(()))
  assert_eq(s.run_count(), @Concurrent.Outcome::Success(5))
  assert_eq(s.run_head(), @Concurrent.Outcome::Success(Some(1)))
  assert_eq(s.run_last(), @Concurrent.Outcome::Success(Some(5)))
  assert_eq(s.run_fold(0, (a, b) => a + b), @Concurrent.Outcome::Success(15))
  assert_eq(s.run(@Stream.Sink::sum_int()), @Concurrent.Outcome::Success(15))
  assert_eq(
    s.run(@Stream.Sink::take(3)),
    @Concurrent.Outcome::Success([1, 2, 3]),
  )

  // fold_until stops early mid-stream
  let fu : @Concurrent.Outcome[Int32, String] = s.run(
    @Stream.Sink::fold_until(0, acc => acc < 6, (acc, x) => acc + x),
  )
  assert_eq(fu, @Concurrent.Outcome::Success(6))

  // Sink::map + Sink::contramap + mk_string
  let str_sink : @Stream.Sink[String, Int32, String] = @Stream.Sink::mk_string(
      "-",
    )
    .contramap(n => "\{n}")
    .map(joined => "[\{joined}]")
  assert_eq(s.run(str_sink), @Concurrent.Outcome::Success("[1-2-3-4-5]"))

  // Empty stream head/last
  let empty : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(empty.run_head(), @Concurrent.Outcome::Success(None))
  assert_eq(empty.run_last(), @Concurrent.Outcome::Success(None))
}

///|
async test "concurrent merge + take(3) cancels infinite upstream producers and runs ensuring & scoped_acquire_release finalizers with 0 leaked fibers" {
  let active_producers : Ref[Int32] = { val: 0, }
  let released_resources : Array[String] = []
  let ensured_logs : Array[String] = []

  fn make_infinite_producer(
    name : String,
    base : Int32,
    delay_ms : Int32,
  ) -> @Stream.Stream[Int32, String] {
    @Stream.Stream::scoped_acquire_release(
      () => {
        active_producers.val = active_producers.val + 1
        @Concurrent.Outcome::Success(name)
      },
      (res, _exit) => {
        released_resources.push(res)
        active_producers.val = active_producers.val - 1
        Ok(())
      },
      resource=name,
    )
    .flat_map(_res => {
      @Stream.Stream::unfold_async(0, i => {
        if i > 0 {
          @async.sleep(delay_ms)
        }
        @Concurrent.Outcome::Success(Some((base + i, i + 1)))
      })
    })
    .ensuring(() => ensured_logs.push("ensured:\{name}"))
  }

  let s1 = make_infinite_producer("prod-A", 100, 15)
  let s2 = make_infinite_producer("prod-B", 200, 15)
  let s3 = make_infinite_producer("prod-C", 300, 15)

  let out = @Stream.Stream::merge_all([s1, s2, s3][:], buffer_size=2)
    .take(3)
    .run_collect()

  match out {
    Success(items) => assert_eq(items.length(), 3)
    _ => abort("expected merge_all + take(3) to succeed")
  }
  // Immediately after run_collect returns: 0 leaked fibers and all 3 producers finalized!
  assert_eq(active_producers.val, 0)
  assert_eq(released_resources.length(), 3)
  assert_eq(ensured_logs.length(), 3)

  // Also verify binary Stream::merge with outer cancellation cleans up all fibers/finalizers
  let cancel_active : Ref[Int32] = { val: 0, }
  let cancel_ensured : Ref[Int32] = { val: 0, }
  let p1 : @Stream.Stream[Int32, String] = @Stream.Stream::scoped_acquire_release(
      () => {
        cancel_active.val = cancel_active.val + 1
        @Concurrent.Outcome::Success("p1")
      },
      (_r, _e) => {
        cancel_active.val = cancel_active.val - 1
        Ok(())
      },
    )
    .flat_map(_ => @Stream.Stream::tick(20).map(_ => 1))
    .ensuring(() => cancel_ensured.val = cancel_ensured.val + 1)
  let p2 : @Stream.Stream[Int32, String] = @Stream.Stream::scoped_acquire_release(
      () => {
        cancel_active.val = cancel_active.val + 1
        @Concurrent.Outcome::Success("p2")
      },
      (_r, _e) => {
        cancel_active.val = cancel_active.val - 1
        Ok(())
      },
    )
    .flat_map(_ => @Stream.Stream::tick(20).map(_ => 2))
    .ensuring(() => cancel_ensured.val = cancel_ensured.val + 1)

  let timed = @async.with_timeout_opt(45, () => p1.merge(p2).run_drain())
  match timed {
    None => ()
    Some(o) => assert_true(o.is_interrupted())
  }
  assert_eq(cancel_active.val, 0)
  assert_eq(cancel_ensured.val, 2)
}

///|
async test "merge_all failure cancels sibling producers and map_async + take cancels in-flight workers" {
  // Sibling failure in merge_all cancels infinite sibling and runs its finalizer
  let sibling_active : Ref[Int32] = { val: 0, }
  let sibling_finalized : Ref[Bool] = { val: false, }
  let inf_sib : @Stream.Stream[Int32, String] = @Stream.Stream::scoped_acquire_release(
    () => {
      sibling_active.val = sibling_active.val + 1
      @Concurrent.Outcome::Success("sib")
    },
    (_r, _e) => {
      sibling_active.val = sibling_active.val - 1
      sibling_finalized.val = true
      Ok(())
    },
  ).flat_map(_ => @Stream.Stream::tick(20).map(_ => 1))
  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(
    0,
    s => {
      if s == 0 {
        @async.sleep(25)
        @Concurrent.Outcome::Failure("producer-crash")
      } else {
        @Concurrent.Outcome::Success(None)
      }
    },
  )
  let merged_fail = @Stream.Stream::merge_all(
    [inf_sib, failing][:],
    buffer_size=2,
  ).run_collect()
  assert_eq(merged_fail.primary_error(), Some("producer-crash"))
  assert_eq(sibling_active.val, 0)
  assert_true(sibling_finalized.val)

  // map_async + take(2) cancels slow in-flight workers and runs upstream ensuring
  let workers_active : Ref[Int32] = { val: 0, }
  let upstream_finalized : Ref[Bool] = { val: false, }
  let ma_out : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::range(
      1, 20,
    )
    .ensuring(() => upstream_finalized.val = true)
    .map_async(
      n => {
        workers_active.val = workers_active.val + 1
        defer {
          workers_active.val = workers_active.val - 1
        }
        if n <= 2 {
          @async.sleep(5)
        } else {
          @async.sleep(400)
        }
        @Concurrent.Outcome::Success(n)
      },
      max_concurrency=4,
    )
    .take(2)
    .run_collect()
  assert_eq(ma_out, @Concurrent.Outcome::Success([1, 2]))
  assert_eq(workers_active.val, 0)
  assert_true(upstream_finalized.val)

  // map_async(unordered=true) worker failure reports non-Succeeded ExitStatus to upstream on_exit
  let observed_exit : Ref[@Concurrent.ExitStatus?] = { val: None, }
  let unord_fail : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::unfold_async(
      1,
      n => {
        if n > 1 {
          @async.sleep(10)
        }
        if n <= 10 {
          @Concurrent.Outcome::Success(Some((n, n + 1)))
        } else {
          @Concurrent.Outcome::Success(None)
        }
      },
    )
    .on_exit(status => {
      observed_exit.val = Some(status)
      Ok(())
    })
    .map_async(
      n => {
        if n == 1 {
          @async.sleep(15)
          @Concurrent.Outcome::Failure("worker-boom")
        } else {
          @async.sleep(200)
          @Concurrent.Outcome::Success(n)
        }
      },
      max_concurrency=2,
      unordered=true,
    )
    .run_collect()
  assert_eq(unord_fail.primary_error(), Some("worker-boom"))
  match observed_exit.val {
    Some(Succeeded) | None =>
      abort("expected non-Succeeded ExitStatus on unordered map_async failure")
    Some(_) => ()
  }
}
