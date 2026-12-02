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
    stream_wait_until("from_pubsub to subscribe", () => {
      bus.subscriber_count() == 1
    })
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
  // (item 1 is held until item 2 has finished; the 5s bound only guards a hang)
  let two_done : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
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
        if n == 1 {
          ignore(@async.with_timeout_opt(5000, () => ignore(two_done.wait())))
        } else {
          @async.sleep(5)
          if n == 2 {
            ignore(two_done.succeed(()))
          }
        }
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
  // Part A: partial batch flushes on the 50ms window timer while the producer is
  // parked for 220ms. Both timers run on a TestClock so the interleaving is exact.
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(0, s => {
    if s == 0 {
      @Concurrent.Outcome::Success(Some((1, 1)))
    } else if s == 1 {
      @Concurrent.Outcome::Success(Some((2, 2)))
    } else if s == 2 {
      ignore(@Async.sleep(220, clock~))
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
  let out : Ref[@Concurrent.Outcome[Unit, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      out.val = Some(
        src
        .grouped_within(3, 50, clock~)
        .run_for_each(batch => {
          batch_times.push((batch, tc.now_ms()))
          @Concurrent.Outcome::Success(())
        }),
      )
    })
    // window timer for [1, 2] + producer parked before element 3
    stream_await_waiters(tc, 2)
    assert_eq(batch_times.length(), 0)
    ignore(tc.adjust(50L))
    stream_wait_until("window flush of [1, 2]", () => batch_times.length() == 1)
    // only the parked producer is left; release it
    stream_await_waiters(tc, 1)
    ignore(tc.adjust(170L))
    stream_wait_until("grouped_within to finish", () => out.val is Some(_))
  })
  assert_eq(out.val, Some(@Concurrent.Outcome::Success(())))
  assert_eq(batch_times.length(), 2)
  // [1, 2] was flushed by the timer exactly at the window, before element 3
  assert_eq(batch_times[0], ([1, 2], 50L))
  // [3, 4, 5] filled up and flushed without waiting for another window
  assert_eq(batch_times[1], ([3, 4, 5], 220L))

  // Part B: full batch flushes IMMEDIATELY without waiting for the 500ms window.
  // Virtual time is never advanced, so waiting on the window would hang (caught
  // by the generous wall-clock guard) instead of passing.
  let tc2 = @Concurrent.TestClock::new(start_ms=0L)
  let clock2 = @Async.AsyncClock::from_test_clock(tc2)
  let fast_then_stall : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [10, 20, 30][:],
  ).concat(
    @Stream.Stream::unfold_async(0, _ => {
      ignore(@Async.sleep(500, clock=clock2))
      @Concurrent.Outcome::Success(None)
    }),
  )
  let first_batch = @async.with_timeout(10_000, () => {
    fast_then_stall.grouped_within(3, 500, clock=clock2).take(1).run_collect()
  })
  assert_eq(first_batch, @Concurrent.Outcome::Success([[10, 20, 30]]))
  assert_eq(tc2.now_ms(), 0L)
}

///|
async test "debounce suppresses rapid bursts and emits settled values" {
  // Virtual time: burst 1, 2, 3 at t=0/10/20, quiet until t=420, then 4, 5 at
  // t=420/430 and the stream ends. A 150ms debounce emits 3 at t=170 and the
  // final 5 when upstream ends. Driven in 10ms TestClock ticks, so no timer
  // ever ties with another and the result does not depend on machine load.
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(0, s => {
    let wait = match s {
      1 | 2 | 4 => 10
      3 => 400
      _ => 0
    }
    if wait > 0 {
      ignore(@Async.sleep(wait, clock~))
    }
    if s < 5 {
      @Concurrent.Outcome::Success(Some((s + 1, s + 1)))
    } else {
      @Concurrent.Outcome::Success(None)
    }
  })
  let emitted : Array[(Int32, Int64)] = []
  let out : Ref[@Concurrent.Outcome[Unit, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      out.val = Some(
        src
        .debounce(150, clock~)
        .run_for_each(v => {
          emitted.push((v, tc.now_ms()))
          @Concurrent.Outcome::Success(())
        }),
      )
    })
    let mut ticks = 0
    while out.val is None {
      stream_wait_until("a TestClock waiter or completion", () => {
        tc.pending_count() >= 1 || out.val is Some(_)
      })
      for _ in 0..<16 {
        @async.pause()
      }
      if out.val is None {
        ignore(tc.adjust(10L))
        ticks = ticks + 1
        if ticks > 200 {
          fail("debounce did not finish within 2s of virtual time")
        }
      }
    }
  })
  assert_eq(out.val, Some(@Concurrent.Outcome::Success(())))
  assert_eq(emitted, [(3, 170L), (5, 430L)])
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
          @async.sleep(60_000)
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
          @async.sleep(60_000)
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

///|
async test "ToDuration overload on tick, grouped_within, and debounce" {
  let ticks : @Concurrent.Outcome[Array[Unit], String] = @Stream.Stream::tick(
      @Concurrent.Duration::millis(2L),
    )
    .take(3)
    .run_collect()
  assert_eq(ticks, @Concurrent.Outcome::Success([(), (), ()]))

  let grouped : @Concurrent.Outcome[Array[Array[Int32]], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .grouped_within(2, @Concurrent.Duration::millis(50L))
    .run_collect()
  assert_eq(grouped, @Concurrent.Outcome::Success([[1, 2], [3, 4], [5]]))

  let debounced : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [10, 20, 30][:],
    )
    .debounce(@Concurrent.Duration::millis(10L))
    .run_collect()
  assert_eq(debounced, @Concurrent.Outcome::Success([30]))
}

///|
async test "bridges: from_queue, to_queue, from_backpressure_pubsub, to_pubsub, from_subscription_ref" {
  // to_queue + from_queue
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(8)
  let enq = q.as_enqueue()
  let deq = q.as_dequeue()
  let push_res = @Stream.Stream::from_view([1, 2, 3, 4][:]).to_queue(enq)
  assert_eq(push_res, @Concurrent.Outcome::Success(()))
  let pull_res = @Stream.Stream::from_queue(deq).run_collect()
  assert_eq(pull_res, @Concurrent.Outcome::Success([1, 2, 3, 4]))

  // from_backpressure_pubsub + to_pubsub
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    8,
  )
  let received : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  @async.with_task_group(group => {
    let sub_task = group.spawn(() => {
      received.val = @Stream.Stream::from_backpressure_pubsub(ps)
        .take(3)
        .run_collect()
    })
    stream_wait_until("from_backpressure_pubsub to subscribe", () => {
      ps.subscriber_count() == 1
    })
    let pub_res : @Concurrent.Outcome[Unit, String] = @Stream.Stream::from_view(
      [10, 20, 30][:],
    ).to_pubsub(ps)
    assert_eq(pub_res, @Concurrent.Outcome::Success(()))
    ignore(sub_task.wait())
  })
  assert_eq(received.val, @Concurrent.Outcome::Success([10, 20, 30]))

  // from_subscription_ref emits initial value then live updates
  let sref : @State.SubscriptionRef[Int32] = @State.SubscriptionRef::new(100)
  let updates : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  @async.with_task_group(group => {
    let watcher = group.spawn(() => {
      updates.val = @Stream.Stream::from_subscription_ref(sref)
        .take(3)
        .run_collect()
    })
    stream_wait_until("from_subscription_ref to subscribe", () => {
      sref.subscriber_count() == 1
    })
    ignore(sref.set_async(200))
    ignore(sref.set_async(300))
    ignore(watcher.wait())
  })
  assert_eq(updates.val, @Concurrent.Outcome::Success([100, 200, 300]))
}

///|
async test "bridges: from_schedule, from_async, from_task, unwrap, unwrap_scoped, with_span" {
  // from_schedule
  let sched_res : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_schedule(
    @Schedule.StepSchedule::recurs(4),
  ).run_collect()
  assert_eq(sched_res, @Concurrent.Outcome::Success([0, 1, 2, 3]))

  // from_async
  let fa : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_async(() => {
      @async.sleep(2)
      @Concurrent.Outcome::Success(99)
    },
  ).run_collect()
  assert_eq(fa, @Concurrent.Outcome::Success([99]))

  // from_task
  let task : @Async.Task[String, String] = @Async.Task::succeed("hello-task")
  assert_eq(
    @Stream.Stream::from_task(task).run_collect(),
    @Concurrent.Outcome::Success(["hello-task"]),
  )
  let fail_task : @Async.Task[String, String] = @Async.Task::fail("task-err")
  assert_eq(
    @Stream.Stream::from_task(fail_task).run_collect(),
    @Concurrent.Outcome::Failure("task-err"),
  )

  // unwrap and unwrap_scoped
  let unw : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::unwrap(() => {
    @Concurrent.Outcome::Success(@Stream.Stream::from_view([5, 6][:]))
  }).run_collect()
  assert_eq(unw, @Concurrent.Outcome::Success([5, 6]))

  let released : Ref[Bool] = { val: false, }
  let unw_sc : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::unwrap_scoped(scope => {
      ignore(
        scope.add_finalizer("unwrap-res", _exit => {
          released.val = true
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success(@Stream.Stream::from_view([7, 8][:]))
    },
  ).run_collect()
  assert_eq(unw_sc, @Concurrent.Outcome::Success([7, 8]))
  assert_true(released.val)

  // with_span records span and exact ExitStatus
  let tracer = @Observe.Tracer::new()
  let sp_ok : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2][:],
    )
    .with_span(tracer, "stream.ok", kind=Producer, attributes=[("k", "v")][:])
    .run_collect()
  assert_eq(sp_ok, @Concurrent.Outcome::Success([1, 2]))
  let spans = tracer.completed_spans()
  assert_eq(spans.length(), 1)
  assert_eq(spans[0].name, "stream.ok")
  assert_eq(spans[0].kind, @Observe.SpanKind::Producer)
  assert_eq(spans[0].status, Some(@Concurrent.ExitStatus::Succeeded))
}

///|
async test "concurrency: flat_map_concurrent, merge_with, interleave_with, race" {
  // flat_map_concurrent respects max_concurrency and cleans up on early take
  let in_flight : Ref[Int32] = { val: 0, }
  let max_seen : Ref[Int32] = { val: 0, }
  let res : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5, 6][:],
    )
    .flat_map_concurrent(
      n => {
        @Stream.Stream::from_async(() => {
          in_flight.val = in_flight.val + 1
          if in_flight.val > max_seen.val {
            max_seen.val = in_flight.val
          }
          @async.sleep(10)
          in_flight.val = in_flight.val - 1
          @Concurrent.Outcome::Success(n * 10)
        })
      },
      max_concurrency=2,
    )
    .run_collect()
  match res {
    Success(items) => {
      items.sort()
      assert_eq(items, [10, 20, 30, 40, 50, 60])
    }
    other => abort("expected Success, got \{other}")
  }
  assert_true(max_seen.val <= 2)
  assert_eq(in_flight.val, 0)

  // flat_map_concurrent + take(2) cancels remaining inner streams with 0 leaked fibers
  let cleaned : Ref[Int32] = { val: 0, }
  let early : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4][:],
    )
    .flat_map_concurrent(
      n => {
        @Stream.Stream::tick(5)
        .map(_ => n)
        .ensuring(() => cleaned.val = cleaned.val + 1)
      },
      max_concurrency=2,
    )
    .take(2)
    .run_collect()
  match early {
    Success(arr) => assert_eq(arr.length(), 2)
    other => abort("expected Success(2 items), got \{other}")
  }
  assert_true(cleaned.val >= 1)

  // merge_with
  let mw : @Concurrent.Outcome[Array[String], String] = @Stream.Stream::from_view(
      [1, 2][:],
    )
    .merge_with(@Stream.Stream::from_view(["a", "b"][:]), n => "n:\{n}", s => {
      "s:\{s}"
    })
    .run_collect()
  match mw {
    Success(items) => {
      items.sort()
      assert_eq(items, ["n:1", "n:2", "s:a", "s:b"])
    }
    other => abort("expected Success, got \{other}")
  }

  // interleave_with
  let iw : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .interleave_with(
      @Stream.Stream::from_view([10, 20, 30][:]),
      @Stream.Stream::from_view([true, false, false, true, true, false][:]),
    )
    .run_collect()
  assert_eq(iw, @Concurrent.Outcome::Success([1, 10, 20, 2, 3, 30]))

  // race: fast wins and slow loser is cancelled immediately
  let loser_cleaned : Ref[Bool] = { val: false, }
  let slow : @Stream.Stream[String, String] = @Stream.Stream::from_async(() => {
    @async.sleep(60_000)
    @Concurrent.Outcome::Success("slow")
  }).ensuring(() => loser_cleaned.val = true)
  let fast : @Stream.Stream[String, String] = @Stream.Stream::from_async(() => {
    @async.sleep(5)
    @Concurrent.Outcome::Success("fast")
  })
  let raced = slow.race(fast).run_collect()
  assert_eq(raced, @Concurrent.Outcome::Success(["fast"]))
  assert_true(loser_cleaned.val)
}

///|
async test "fan-out & grouping: broadcast, distributed_with, partition, group_by_key, group_adjacent_by" {
  // broadcast
  let b1 : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  let b2 : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  let b_scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let subs = @Stream.Stream::from_view([1, 2, 3][:]).broadcast(
      2, b_scope, group,
    )
    let t1 = group.spawn(() => b1.val = subs[0].run_collect())
    let t2 = group.spawn(() => b2.val = subs[1].run_collect())
    ignore(t1.wait())
    ignore(t2.wait())
    ignore(b_scope.close_sequential(Succeeded, 5000))
  })
  assert_eq(b1.val, @Concurrent.Outcome::Success([1, 2, 3]))
  assert_eq(b2.val, @Concurrent.Outcome::Success([1, 2, 3]))

  // partition
  let evens : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  let odds : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  let p_scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let (s_even, s_odd) = @Stream.Stream::from_view([1, 2, 3, 4, 5, 6][:]).partition(
      x => x % 2 == 0,
      p_scope,
      group,
    )
    let t1 = group.spawn(() => evens.val = s_even.run_collect())
    let t2 = group.spawn(() => odds.val = s_odd.run_collect())
    ignore(t1.wait())
    ignore(t2.wait())
    ignore(p_scope.close_sequential(Succeeded, 5000))
  })
  assert_eq(evens.val, @Concurrent.Outcome::Success([2, 4, 6]))
  assert_eq(odds.val, @Concurrent.Outcome::Success([1, 3, 5]))

  // group_by_key
  let gbk : @Concurrent.Outcome[Array[(Int32, Int32)], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5, 6][:],
    )
    .group_by_key(x => x % 2, (k, ks) => {
      @Stream.Stream::from_async(() => {
        match ks.run_fold(0, (acc, v) => acc + v) {
          Success(sum) => @Concurrent.Outcome::Success((k, sum))
          other => @Concurrent.Outcome::from_cause(other.to_cause())
        }
      })
    })
    .run_collect()
  match gbk {
    Success(pairs) => {
      pairs.sort_by((a, b) => a.0.compare(b.0))
      assert_eq(pairs, [(0, 12), (1, 9)])
    }
    other => abort("expected Success, got \{other}")
  }

  // group_adjacent_by
  let adj : @Concurrent.Outcome[Array[(Int32, Array[Int32])], String] = @Stream.Stream::from_view(
      [1, 1, 2, 2, 2, 1][:],
    )
    .group_adjacent_by(x => x)
    .run_collect()
  assert_eq(
    adj,
    @Concurrent.Outcome::Success([(1, [1, 1]), (2, [2, 2, 2]), (1, [1])]),
  )
}

///|
async test "buffering, chunking, windowing, zipping, and stateful combinators" {
  // buffer with Bounded and Sliding strategies
  let buf_res : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .buffer(4, strategy=Bounded)
    .run_collect()
  assert_eq(buf_res, @Concurrent.Outcome::Success([1, 2, 3, 4, 5]))

  // rechunk + chunks + flatten_chunks + flatten_iter
  let chunk_lens : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5, 6, 7][:],
      chunk_size=2,
    )
    .rechunk(3)
    .chunks()
    .map(c => c.length())
    .run_collect()
  assert_eq(chunk_lens, @Concurrent.Outcome::Success([3, 3, 1]))

  let flat_c : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [[1, 2], [], [3, 4]][:],
    )
    .flatten_chunks()
    .run_collect()
  assert_eq(flat_c, @Concurrent.Outcome::Success([1, 2, 3, 4]))

  let a1 : Array[Int32] = [10, 20]
  let a2 : Array[Int32] = [30]
  let flat_it : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [a1.iter(), a2.iter()][:],
    )
    .flatten_iter()
    .run_collect()
  assert_eq(flat_it, @Concurrent.Outcome::Success([10, 20, 30]))

  // take_right, drop_right, take_until (inclusive!), drop_until, intersperse
  let tr : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .take_right(2)
    .run_collect()
  assert_eq(tr, @Concurrent.Outcome::Success([4, 5]))

  let dr : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .drop_right(2)
    .run_collect()
  assert_eq(dr, @Concurrent.Outcome::Success([1, 2, 3]))

  let tu : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .take_until(x => x == 3)
    .run_collect()
  assert_eq(tu, @Concurrent.Outcome::Success([1, 2, 3]))

  let du : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .drop_until(x => x == 3)
    .run_collect()
  assert_eq(du, @Concurrent.Outcome::Success([4, 5]))

  let insp : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .intersperse(0)
    .run_collect()
  assert_eq(insp, @Concurrent.Outcome::Success([1, 0, 2, 0, 3]))

  // zip_with, zip_latest, zip_with_index, zip_with_previous, zip_with_next, zip_with_previous_and_next
  let zw : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .zip_with(@Stream.Stream::from_view([10, 20, 30][:]), (a, b) => a + b)
    .run_collect()
  assert_eq(zw, @Concurrent.Outcome::Success([11, 22, 33]))

  let zl_left : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(1)
  let zl_right : @Stream.Stream[String, String] = @Stream.Stream::unfold_async(
    0,
    i => {
      @async.sleep(5)
      if i == 0 {
        @Concurrent.Outcome::Success(Some(("a", 1)))
      } else if i == 1 {
        @Concurrent.Outcome::Success(Some(("b", 2)))
      } else {
        @Concurrent.Outcome::Success(None)
      }
    },
  )
  let zl = zl_left.zip_latest(zl_right).run_collect()
  assert_eq(zl, @Concurrent.Outcome::Success([(1, "a"), (1, "b")]))

  let zwi : @Concurrent.Outcome[Array[(String, Int32)], String] = @Stream.Stream::from_view(
      ["a", "b"][:],
    )
    .zip_with_index()
    .run_collect()
  assert_eq(zwi, @Concurrent.Outcome::Success([("a", 0), ("b", 1)]))

  let zwp : @Concurrent.Outcome[Array[(Int32?, Int32)], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .zip_with_previous()
    .run_collect()
  assert_eq(
    zwp,
    @Concurrent.Outcome::Success([(None, 1), (Some(1), 2), (Some(2), 3)]),
  )

  let zwn : @Concurrent.Outcome[Array[(Int32, Int32?)], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .zip_with_next()
    .run_collect()
  assert_eq(
    zwn,
    @Concurrent.Outcome::Success([(1, Some(2)), (2, Some(3)), (3, None)]),
  )

  let zwpn : @Concurrent.Outcome[Array[(Int32?, Int32, Int32?)], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .zip_with_previous_and_next()
    .run_collect()
  assert_eq(
    zwpn,
    @Concurrent.Outcome::Success([
      (None, 1, Some(2)),
      (Some(1), 2, Some(3)),
      (Some(2), 3, None),
    ]),
  )

  // scan_async, map_accum, map_accum_async, filter_async
  let sa : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .scan_async(0, (acc, x) => @Concurrent.Outcome::Success(acc + x))
    .run_collect()
  assert_eq(sa, @Concurrent.Outcome::Success([0, 1, 3, 6]))

  let ma : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .map_accum(0, (s, x) => (s + x, (s + x) * 10))
    .run_collect()
  assert_eq(ma, @Concurrent.Outcome::Success([10, 30, 60]))

  let maa : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .map_accum_async(0, (s, x) => @Concurrent.Outcome::Success((s + x, s + x)))
    .run_collect()
  assert_eq(maa, @Concurrent.Outcome::Success([1, 3, 6]))

  let fa : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4][:],
    )
    .filter_async(x => @Concurrent.Outcome::Success(x % 2 == 0))
    .run_collect()
  assert_eq(fa, @Concurrent.Outcome::Success([2, 4]))
}

///|
async test "time, interruption, retry, schedule, error combinators, transduce, aggregate_within" {
  // timeout (ends cleanly on idle), timeout_fail, timeout_to: the idle timer
  // and the slow producer both run on a TestClock (see stream_run_idle_timeout)
  let to_clean = stream_run_idle_timeout((s, clock) => s.timeout(20, clock~))
  assert_eq(to_clean, @Concurrent.Outcome::Success([1]))

  let to_fail = stream_run_idle_timeout((s, clock) => {
    s.timeout_fail(20, () => "idle-timeout", clock~)
  })
  assert_eq(to_fail, @Concurrent.Outcome::Failure("idle-timeout"))

  let to_fb = stream_run_idle_timeout((s, clock) => {
    s.timeout_to(20, @Stream.Stream::from_view([99, 100][:]), clock~)
  })
  assert_eq(to_fb, @Concurrent.Outcome::Success([1, 99, 100]))

  // interrupt_when preempts slow pull immediately: element 2 is parked on a
  // TestClock that is never advanced, so only the signal can end the stream
  let iw_tc = @Concurrent.TestClock::new(start_ms=0L)
  let iw_clock = @Async.AsyncClock::from_test_clock(iw_tc)
  let parked_stream : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(
    0,
    i => {
      if i == 0 {
        @Concurrent.Outcome::Success(Some((1, 1)))
      } else {
        ignore(@Async.sleep(200, clock=iw_clock))
        @Concurrent.Outcome::Success(Some((2, 2)))
      }
    },
  )
  let sig : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let first_seen : Ref[Bool] = { val: false, }
  let iw_res : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  @async.with_task_group(group => {
    let runner = group.spawn(() => {
      iw_res.val = parked_stream
        .interrupt_when(sig)
        .tap(_ => first_seen.val = true)
        .run_collect()
    })
    // signal once element 1 is delivered and the pull of element 2 is parked
    stream_wait_until("element 1 to pass interrupt_when", () => first_seen.val)
    stream_await_waiters(iw_tc, 1)
    ignore(sig.succeed(()))
    ignore(runner.wait())
  })
  assert_eq(iw_res.val, @Concurrent.Outcome::Success([1]))
  assert_eq(iw_tc.now_ms(), 0L)

  // halt_when checks between pulls
  let halt_sig : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let hw_res : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::unfold(
      0,
      i => {
        if i == 2 {
          ignore(halt_sig.succeed(()))
        }
        if i < 5 {
          Some((i, i + 1))
        } else {
          None
        }
      },
    )
    .halt_when(halt_sig)
    .run_collect()
  assert_eq(hw_res, @Concurrent.Outcome::Success([0, 1, 2]))

  // retry recovers on third attempt
  let attempts : Ref[Int32] = { val: 0, }
  let flaky : @Stream.Stream[Int32, String] = @Stream.Stream::unwrap(() => {
    attempts.val = attempts.val + 1
    if attempts.val < 3 {
      @Concurrent.Outcome::Failure("transient")
    } else {
      @Concurrent.Outcome::Success(@Stream.Stream::from_view([42, 43][:]))
    }
  })
  let retried = flaky.retry(@Schedule.StepSchedule::recurs(3)).run_collect()
  assert_eq(retried, @Concurrent.Outcome::Success([42, 43]))
  assert_eq(attempts.val, 3)

  // schedule paces/limits elements
  let sched : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .schedule(@Schedule.StepSchedule::recurs(3))
    .run_collect()
  assert_eq(sched, @Concurrent.Outcome::Success([1, 2, 3]))

  // tap_error, catch_some, catch_cause, refine_or_die
  let seen_err : Ref[String] = { val: "", }
  let tapped : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::fail(
      "e1",
    )
    .tap_error(e => seen_err.val = e)
    .run_collect()
  assert_eq(tapped, @Concurrent.Outcome::Failure("e1"))
  assert_eq(seen_err.val, "e1")

  let cs_hit : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::fail(
      "recoverable",
    )
    .catch_some(e => {
      if e == "recoverable" {
        Some(@Stream.Stream::succeed(7))
      } else {
        None
      }
    })
    .run_collect()
  assert_eq(cs_hit, @Concurrent.Outcome::Success([7]))

  let cs_miss : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::fail(
      "fatal",
    )
    .catch_some(e => {
      if e == "recoverable" {
        Some(@Stream.Stream::succeed(7))
      } else {
        None
      }
    })
    .run_collect()
  assert_eq(cs_miss, @Concurrent.Outcome::Failure("fatal"))

  let die_src : @Stream.Stream[Int32, String] = @Stream.Stream::die(
    "defect-boom",
  )
  let cc : @Concurrent.Outcome[Array[Int32], Int32] = die_src
    .catch_cause(_c => @Stream.Stream::succeed(88))
    .run_collect()
  assert_eq(cc, @Concurrent.Outcome::Success([88]))

  let ref_ok : @Concurrent.Outcome[Array[Int32], Int32] = @Stream.Stream::fail(
      "42",
    )
    .refine_or_die(e => if e == "42" { Some(42) } else { None })
    .run_collect()
  assert_eq(ref_ok, @Concurrent.Outcome::Failure(42))

  let ref_die : @Concurrent.Outcome[Array[Int32], Int32] = @Stream.Stream::fail(
      "unknown",
    )
    .refine_or_die(e => if e == "42" { Some(42) } else { None })
    .run_collect()
  assert_true(ref_die.is_defect())

  // transduce preserves leftovers across chunk boundaries
  let trans : @Concurrent.Outcome[Array[Array[Int32]], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .transduce(@Stream.Sink::collect_all_n(2))
    .run_collect()
  assert_eq(trans, @Concurrent.Outcome::Success([[1, 2], [3, 4], [5]]))

  // aggregate_within
  let agg : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .aggregate_within(
      @Stream.Sink::collect_all_n(2).map(xs => {
        let mut s = 0
        for x in xs {
          s = s + x
        }
        s
      }),
      @Concurrent.Duration::millis(50L),
    )
    .run_collect()
  assert_eq(agg, @Concurrent.Outcome::Success([3, 7, 5]))
}

///|
async test "Sink combinators: succeed, fail, flat_map, zip, zip_concurrent, race, filter_input, contramap_chunks, collect_all_while, fold_weighted, fold_async, timed, from_queue, from_pubsub, split_lines" {
  let s_view : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4, 5][:],
  )
  assert_eq(
    s_view.run(@Stream.Sink::succeed(99)),
    @Concurrent.Outcome::Success(99),
  )
  let sink_fail_res : @Concurrent.Outcome[Int32, String] = s_view.run(
    @Stream.Sink::fail("sink-err"),
  )
  assert_eq(sink_fail_res, @Concurrent.Outcome::Failure("sink-err"))
  let sink_fc_res : @Concurrent.Outcome[Int32, String] = s_view.run(
    @Stream.Sink::fail_cause(@Concurrent.Cause::fail("c-err")),
  )
  assert_eq(sink_fc_res, @Concurrent.Outcome::Failure("c-err"))

  // flat_map + zip preserve chunk leftovers losslessly
  let fm = s_view.run(
    @Stream.Sink::collect_all_n(2).flat_map(head => {
      @Stream.Sink::collect_all().map(tail => (head, tail))
    }),
  )
  assert_eq(fm, @Concurrent.Outcome::Success(([1, 2], [3, 4, 5])))

  let zipped = s_view.run(
    @Stream.Sink::collect_all_n(2).zip_with(@Stream.Sink::sum_int(), (h, s) => {
      h.length() * 100 + s
    }),
  )
  assert_eq(zipped, @Concurrent.Outcome::Success(212))

  // zip_concurrent runs both sinks on the full stream concurrently
  let zc = s_view.run(
    @Stream.Sink::sum_int().zip_concurrent(@Stream.Sink::count()),
  )
  assert_eq(zc, @Concurrent.Outcome::Success((15, 5)))

  // race returns fastest winning sink
  let raced = s_view.run(
    @Stream.Sink::collect_all_n(1)
    .map(xs => xs[0])
    .race(
      @Stream.Sink::fold_async(0, (acc, x) => {
        @async.sleep(30)
        @Concurrent.Outcome::Success(acc + x)
      }),
    ),
  )
  assert_eq(raced, @Concurrent.Outcome::Success(1))

  // filter_input & contramap_chunks
  let filt = s_view.run(
    @Stream.Sink::collect_all().filter_input(x => x % 2 == 1),
  )
  assert_eq(filt, @Concurrent.Outcome::Success([1, 3, 5]))

  let cmc = s_view.run(
    @Stream.Sink::sum_int().contramap_chunks(xs => {
      let out : Array[Int32] = []
      for x in xs {
        out.push(x * 2)
      }
      out
    }),
  )
  assert_eq(cmc, @Concurrent.Outcome::Success(30))

  // collect_all_while
  let caw = s_view.run(@Stream.Sink::collect_all_while(x => x < 4))
  assert_eq(caw, @Concurrent.Outcome::Success([1, 2, 3]))

  // fold_weighted
  let fw = s_view.run(
    @Stream.Sink::fold_weighted(0, 6L, x => x.to_int64(), (acc, x) => acc + x),
  )
  assert_eq(fw, @Concurrent.Outcome::Success(6))

  // fold_async
  let fa = s_view.run(
    @Stream.Sink::fold_async(0, (acc, x) => {
      @Concurrent.Outcome::Success(acc + x)
    }),
  )
  assert_eq(fa, @Concurrent.Outcome::Success(15))

  // timed with deterministic TestClock
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let timed_res : @Concurrent.Outcome[@Concurrent.Duration, String] = @Stream.Stream::from_view(
      [1, 2, 3][:],
    )
    .tap(_ => ignore(tc.adjust(10L)))
    .run(@Stream.Sink::timed(clock~))
  assert_eq(
    timed_res,
    @Concurrent.Outcome::Success(@Concurrent.Duration::millis(30L)),
  )

  // Sink::from_queue
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(8)
  assert_eq(
    s_view.run(@Stream.Sink::from_queue(q.as_enqueue())),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    @Stream.Stream::from_queue(q.as_dequeue()).run_collect(),
    @Concurrent.Outcome::Success([1, 2, 3, 4, 5]),
  )

  // Sink::from_pubsub
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    8,
  )
  let ps_got : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  @async.with_task_group(group => {
    let sub = group.spawn(() => {
      ps_got.val = @Stream.Stream::from_backpressure_pubsub(ps)
        .take(3)
        .run_collect()
    })
    stream_wait_until("Sink::from_pubsub subscriber", () => {
      ps.subscriber_count() == 1
    })
    let ps_pub : @Concurrent.Outcome[Unit, String] = @Stream.Stream::from_view(
      [7, 8, 9][:],
    ).run(@Stream.Sink::from_pubsub(ps))
    assert_eq(ps_pub, @Concurrent.Outcome::Success(()))
    ignore(sub.wait())
  })
  assert_eq(ps_got.val, @Concurrent.Outcome::Success([7, 8, 9]))

  // Sink::split_lines
  let lines : @Concurrent.Outcome[Array[String], String] = @Stream.Stream::from_view(
    ["hello\r", "\nworld\nlast"][:],
  ).run(@Stream.Sink::split_lines())
  assert_eq(lines, @Concurrent.Outcome::Success(["hello", "world", "last"]))
}

///|
async test "Stream::callback pushes items and cancels producer on early take" {
  let cancelled_seen : Ref[Bool] = { val: false, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::callback(
    emitter => {
      for i in 1..<=100 {
        if emitter.is_cancelled() || !emitter.emit(i) {
          cancelled_seen.val = true
          return
        }
        @async.pause()
      }
      emitter.end()
    },
    buffer_size=2,
  )
  let out = s.take(3).run_collect()
  assert_eq(out, @Concurrent.Outcome::Success([1, 2, 3]))
}

///|
async test "Stream UTF-8 and NDJSON codecs handle arbitrary cross-chunk splits" {
  // Multi-byte UTF-8: ASCII + 2-byte 'é' + 3-byte '中' + 4-byte '🚀'
  let original = "hi-é-中-🚀!"
  let full_bytes : @Concurrent.Outcome[Array[Bytes], String] = @Stream.Stream::succeed(
      original,
    )
    .encode_utf8()
    .run_collect()
  let raw = match full_bytes {
    Success(arr) => arr[0]
    _ => fail("expected encode_utf8 success")
  }
  // Split into 1-byte chunks so every multi-byte codepoint crosses chunk boundaries!
  let byte_chunks : Array[Bytes] = []
  for i in 0..<raw.length() {
    byte_chunks.push(Bytes::from_array([raw[i]]))
  }
  let decoded : @Concurrent.Outcome[Array[String], String] = @Stream.Stream::from_view(
      byte_chunks[:],
    )
    .decode_utf8(on_invalid=msg => msg)
    .run_collect()
  match decoded {
    Success(parts) => {
      let sb = StringBuilder()
      for p in parts {
        sb.write_string(p)
      }
      assert_eq(sb.to_string(), original)
    }
    _ => fail("expected lossless split UTF-8 decode")
  }

  // NDJSON encode & split decode
  let objs : Array[@json.Json] = [
    @json.Json::number(1.0),
    @json.Json::string("two"),
    @json.Json::boolean(true),
  ]
  let ndjson_out : @Concurrent.Outcome[Array[@json.Json], String] = @Stream.Stream::from_view(
      objs[:],
    )
    .ndjson_encode()
    .flat_map(s => {
      // Split each line in half to test cross-chunk framing
      let mid = s.length() / 2
      @Stream.Stream::from_view([s[:mid].to_owned(), s[mid:].to_owned()][:])
    })
    .ndjson_decode(on_invalid=msg => msg)
    .run_collect()
  assert_eq(ndjson_out, @Concurrent.Outcome::Success(objs))
}

///|
async test "Stream v0.4.0 combinators: paginate, sliding, dedupe, changes_by, throttle enforcing, and new Sinks" {
  // paginate
  let pages : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::paginate(
    0,
    cursor => {
      if cursor >= 6 {
        ([], None)
      } else {
        ([cursor + 1, cursor + 2], Some(cursor + 2))
      }
    },
  ).run_collect()
  assert_eq(pages, @Concurrent.Outcome::Success([1, 2, 3, 4, 5, 6]))

  // sliding
  let wins : @Concurrent.Outcome[Array[Array[Int32]], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .sliding(3, step=1)
    .run_collect()
  assert_eq(
    wins,
    @Concurrent.Outcome::Success([[1, 2, 3], [2, 3, 4], [3, 4, 5]]),
  )

  // dedupe & changes_by
  let deduped : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 1, 3, 2, 4][:],
    )
    .dedupe()
    .run_collect()
  assert_eq(deduped, @Concurrent.Outcome::Success([1, 2, 3, 4]))

  let chg : @Concurrent.Outcome[Array[(String, Int32)], String] = @Stream.Stream::from_view(
      [("a", 1), ("a", 2), ("b", 3), ("a", 4)][:],
    )
    .changes_by(p => p.0)
    .run_collect()
  assert_eq(chg, @Concurrent.Outcome::Success([("a", 1), ("b", 3), ("a", 4)]))

  // throttle enforcing (shaping=false) with Duration
  let dropped : @Concurrent.Outcome[Array[Int32], String] = @Stream.Stream::from_view(
      [1, 2, 3, 4, 5][:],
    )
    .throttle(2, @Concurrent.Duration::seconds(1L), shaping=false)
    .run_collect()
  assert_eq(dropped, @Concurrent.Outcome::Success([1, 2]))

  // New Sinks: sum_int64, sum_double, every, some, contains, for_each_while
  assert_eq(
    (
      @Stream.Stream::from_view([10L, 20L, 30L][:]) :
      @Stream.Stream[Int64, String]).run(@Stream.Sink::sum_int64()),
    @Concurrent.Outcome::Success(60L),
  )
  assert_eq(
    (@Stream.Stream::from_view([1.5, 2.5][:]) : @Stream.Stream[Double, String]).run(
      @Stream.Sink::sum_double(),
    ),
    @Concurrent.Outcome::Success(4.0),
  )
  assert_eq(
    (@Stream.Stream::from_view([2, 4, 6][:]) : @Stream.Stream[Int32, String]).run(
      @Stream.Sink::every(x => x % 2 == 0),
    ),
    @Concurrent.Outcome::Success(true),
  )
  assert_eq(
    (@Stream.Stream::from_view([1, 3, 5][:]) : @Stream.Stream[Int32, String]).run(
      @Stream.Sink::contains(3),
    ),
    @Concurrent.Outcome::Success(true),
  )
  let seen : Array[Int32] = []
  let few : @Concurrent.Outcome[Unit, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4][:],
  ).run(
    @Stream.Sink::for_each_while(x => {
      if x >= 3 {
        @Concurrent.Outcome::Success(false)
      } else {
        seen.push(x)
        @Concurrent.Outcome::Success(true)
      }
    }),
  )
  assert_eq(few, @Concurrent.Outcome::Success(()))
  assert_eq(seen, [1, 2])
}

///|
/// Poll `cond` until it holds instead of sleeping a fixed time and hoping it
/// does; `deadline_ms` (wall clock) is only a hang guard.
async fn stream_wait_until(
  what : String,
  cond : () -> Bool,
  deadline_ms~ : Int64 = 10_000L,
) -> Unit {
  let start = @async.now()
  while !cond() {
    if @async.now() - start > deadline_ms {
      fail("timed out waiting for \{what}")
    }
    @async.sleep(1)
  }
}

///|
/// Wait until `tc` has at least `n` registered waiters, then let any fiber that
/// was already woken run, so the waiters counted are the ones actually blocked.
async fn stream_await_waiters(tc : @Concurrent.TestClock, n : Int32) -> Unit {
  stream_wait_until("\{n} TestClock waiter(s)", () => tc.pending_count() >= n)
  for _ in 0..<16 {
    @async.pause()
  }
  stream_wait_until("\{n} TestClock waiter(s)", () => tc.pending_count() >= n)
}

///|
/// Run `build(slow)` to completion on a fresh TestClock, where `slow` emits 1 at
/// once and then parks 200ms (virtual) before emitting 2; virtual time is advanced
/// by exactly 20ms once both the idle timer and the parked producer are waiting.
async fn stream_run_idle_timeout(
  build : (@Stream.Stream[Int32, String], @Async.AsyncClock) -> @Stream.Stream[
    Int32,
    String,
  ],
) -> @Concurrent.Outcome[Array[Int32], String] {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let slow : @Stream.Stream[Int32, String] = @Stream.Stream::unfold_async(0, i => {
    if i == 0 {
      @Concurrent.Outcome::Success(Some((1, 1)))
    } else {
      ignore(@Async.sleep(200, clock~))
      @Concurrent.Outcome::Success(Some((2, 2)))
    }
  })
  let res : Ref[@Concurrent.Outcome[Array[Int32], String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => res.val = Some(build(slow, clock).run_collect()))
    // idle timer (20ms) + producer parked for 200ms
    stream_await_waiters(tc, 2)
    ignore(tc.adjust(20L))
    stream_wait_until("idle-timeout stream to finish", () => res.val is Some(_))
  })
  // the parked producer was never resumed: only the 20ms idle window elapsed
  assert_eq(tc.now_ms(), 20L)
  match res.val {
    Some(o) => o
    None => fail("idle-timeout stream produced no outcome")
  }
}
