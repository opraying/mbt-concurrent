///|
async test "for_each_concurrent handles 10,000 items with Bounded(8) without task explosion" {
  let items : Array[Int32] = []
  for i in 0..<10000 {
    items.push(i)
  }
  let in_flight : Ref[Int32] = { val: 0, }
  let peak_in_flight : Ref[Int32] = { val: 0, }
  let res : @Concurrent.Outcome[Array[Int32], String] = @Async.for_each_concurrent(
    items[:],
    concurrency=Bounded(8),
    (item, idx) => {
      in_flight.val = in_flight.val + 1
      if in_flight.val > peak_in_flight.val {
        peak_in_flight.val = in_flight.val
      }
      if idx % 250 == 0 {
        @async.pause()
      }
      in_flight.val = in_flight.val - 1
      @Concurrent.Outcome::Success(item * 2 + 1)
    },
  )
  match res {
    Success(out) => {
      assert_eq(out.length(), 10000)
      assert_eq(out[0], 1)
      assert_eq(out[9999], 19999)
      assert_true(peak_in_flight.val <= 8)
      assert_true(peak_in_flight.val >= 2)
    }
    other => fail("expected success, got \{other}")
  }
}

///|
async test "for_each_concurrent fail-fast cancels siblings and Sequential_ preserves order" {
  let seq_order : Array[Int32] = []
  let seq_res : @Concurrent.Outcome[Array[Int32], String] = @Async.for_each_concurrent(
    [10, 20, 30][:],
    concurrency=Sequential_,
    (x, idx) => {
      seq_order.push(idx)
      @Concurrent.Outcome::Success(x + idx)
    },
  )
  assert_eq(seq_res, @Concurrent.Outcome::Success([10, 21, 32]))
  assert_eq(seq_order, [0, 1, 2])

  let cancelled_count : Ref[Int32] = { val: 0, }
  let ff_res : @Concurrent.Outcome[Array[Int32], String] = @Async.for_each_concurrent(
    [0, 1, 2, 3][:],
    concurrency=Bounded(4),
    (x, _idx) => {
      if x == 1 {
        @async.sleep(5)
        @Concurrent.Outcome::Failure("boom-1")
      } else {
        defer (if @async.is_being_cancelled() {
          cancelled_count.val = cancelled_count.val + 1
        })
        @async.sleep(60_000)
        @Concurrent.Outcome::Success(x)
      }
    },
  )
  assert_eq(ff_res.primary_error(), Some("boom-1"))
  assert_eq(cancelled_count.val, 3)

  // for_each_discard_concurrent
  let sum : Ref[Int32] = { val: 0, }
  let disc : @Concurrent.Outcome[Unit, String] = @Async.for_each_discard_concurrent(
    [1, 2, 3, 4, 5][:],
    concurrency=Bounded(2),
    (x, _idx) => {
      sum.val = sum.val + x
      @Concurrent.Outcome::Success(())
    },
  )
  assert_true(disc.is_success())
  assert_eq(sum.val, 15)
}

///|
async test "all_concurrent, all_validate lossless cause accumulation, and partition_concurrent" {
  let tasks : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => @Concurrent.Outcome::Success(1),
    () => @Concurrent.Outcome::Failure("err-a"),
    () => @Concurrent.Outcome::Success(3),
    () => @Concurrent.Outcome::Defect({ message: "boom", location: "t3", }),
    () => @Concurrent.Outcome::Failure("err-b"),
  ]
  let validated = @Async.all_validate(tasks[:], concurrency=Bounded(2))
  match validated {
    ExitFailure(cause) => {
      assert_eq(cause.all_failures(), ["err-a", "err-b"])
      assert_eq(cause.all_defects().length(), 1)
      assert_eq(cause.size(), 3)
    }
    ExitSuccess(_) => fail("expected ExitFailure")
  }

  let ok_tasks : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => @Concurrent.Outcome::Success(10),
    () => @Concurrent.Outcome::Success(20),
    () => @Concurrent.Outcome::Success(30),
  ]
  assert_eq(
    @Async.all_validate(ok_tasks[:], concurrency=Bounded(2)),
    @Concurrent.Exit::succeed([10, 20, 30]),
  )
  assert_eq(
    @Async.all_concurrent(ok_tasks[:], concurrency=Bounded(2)),
    @Concurrent.Outcome::Success([10, 20, 30]),
  )

  let (oks, causes) = @Async.partition_concurrent(
    [1, 2, 3, 4, 5, 6][:],
    concurrency=Bounded(3),
    (x, _idx) => {
      if x % 2 == 0 {
        @Concurrent.Outcome::Success(x * 10)
      } else {
        @Concurrent.Outcome::Failure("odd:\{x}")
      }
    },
  )
  assert_eq(oks, [20, 40, 60])
  assert_eq(causes.length(), 3)
  assert_eq(causes[0].first_failure(), Some("odd:1"))
  assert_eq(causes[1].first_failure(), Some("odd:3"))
  assert_eq(causes[2].first_failure(), Some("odd:5"))
}

///|
async test "race_all waits for first Success while race_first settles on first Outcome" {
  let loser_cancelled : Ref[Bool] = { val: false, }
  let racers_all : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => {
      @async.sleep(5)
      @Concurrent.Outcome::Failure("fast-err")
    },
    () => {
      @async.sleep(15)
      @Concurrent.Outcome::Success(42)
    },
    () => {
      defer (if @async.is_being_cancelled() { loser_cancelled.val = true })
      @async.sleep(60_000)
      @Concurrent.Outcome::Success(99)
    },
  ]
  let won = @Async.race_all(racers_all[:])
  assert_eq(won, @Concurrent.Outcome::Success(42))
  assert_true(loser_cancelled.val)

  // All fail in race_all returns failure
  let all_fail : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => @Concurrent.Outcome::Failure("f1"),
    () => @Concurrent.Outcome::Failure("f2"),
  ]
  assert_eq(@Async.race_all(all_fail[:]).primary_error(), Some("f1"))

  // race_first returns first settlement even if it is Failure, cancelling slower Success
  let slow_cancelled : Ref[Bool] = { val: false, }
  let racers_first : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => {
      @async.sleep(5)
      @Concurrent.Outcome::Failure("first-boom")
    },
    () => {
      defer (if @async.is_being_cancelled() { slow_cancelled.val = true })
      @async.sleep(60_000)
      @Concurrent.Outcome::Success(7)
    },
  ]
  assert_eq(
    @Async.race_first(racers_first[:]).primary_error(),
    Some("first-boom"),
  )
  assert_true(slow_cancelled.val)
}

///|
async test "timeout_outcome, timeout_to, and timeout_option cancel slow work and preserve errors" {
  let body_cancelled : Ref[Bool] = { val: false, }
  let timed : @Concurrent.Outcome[Int32, String] = @Async.timeout_outcome(15, () => {
    defer (if @async.is_being_cancelled() { body_cancelled.val = true })
    @async.sleep(60_000)
    @Concurrent.Outcome::Success(1)
  })
  assert_eq(
    timed.cancel_reason(),
    Some(@Concurrent.CancelReason::TimedOut(15L)),
  )
  assert_true(body_cancelled.val)

  let fast : @Concurrent.Outcome[Int32?, String] = @Async.timeout_option(500, () => {
    @Concurrent.Outcome::Success(77)
  })
  assert_eq(fast, @Concurrent.Outcome::Success(Some(77)))

  let opt_timed : @Concurrent.Outcome[Int32?, String] = @Async.timeout_option(
    10,
    () => {
      @async.sleep(60_000)
      @Concurrent.Outcome::Success(77)
    },
  )
  assert_eq(opt_timed, @Concurrent.Outcome::Success(None))

  let to_res : @Concurrent.Outcome[String, String] = @Async.timeout_to(
    10,
    () => "fallback",
    v => "ok:\{v}",
    () => {
      @async.sleep(60_000)
      @Concurrent.Outcome::Success(5)
    },
  )
  assert_eq(to_res, @Concurrent.Outcome::Success("fallback"))

  // Domain error is preserved verbatim by timeout_to
  let err_res : @Concurrent.Outcome[String, String] = @Async.timeout_to(
    200,
    () => "fallback",
    (v : Int32) => "ok:\{v}",
    () => @Concurrent.Outcome::Failure("domain-err"),
  )
  assert_eq(err_res, @Concurrent.Outcome::Failure("domain-err"))
}

///|
async test "AsyncClock virtual time runs 10-minute sleeps in 0ms and leaks 0 waiters under 500-cancel storm" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let order : Array[String] = []

  @async.with_task_group(group => {
    group.spawn_bg(() => {
      if clock.sleep(@Concurrent.Duration::minutes(10L)) {
        order.push("10m:\{clock.now_ms()}")
      }
    })
    group.spawn_bg(() => {
      if clock.sleep(@Concurrent.Duration::seconds(30L)) {
        order.push("30s:\{clock.now_ms()}")
      }
    })
    @async.pause()
    assert_eq(tc.pending_count(), 2)
    ignore(tc.adjust(30_000L))
    @async.pause()
    assert_eq(order, ["30s:31000"])
    assert_eq(tc.pending_count(), 1)
    ignore(tc.adjust(570_000L))
    @async.pause()
    assert_eq(order, ["30s:31000", "10m:601000"])
    assert_eq(tc.pending_count(), 0)
  })

  // Deterministic virtual timeout via AsyncClock::timeout_outcome
  let v_timed : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      v_timed.val = Some(
        clock.timeout_outcome(@Concurrent.Duration::seconds(5L), () => {
          ignore(clock.sleep(@Concurrent.Duration::hours(1L)))
          @Concurrent.Outcome::Success(1)
        }),
      )
    })
    while tc.pending_count() < 2 {
      @async.pause()
    }
    ignore(tc.adjust(5_000L))
  })
  assert_eq(tc.pending_count(), 0)
  match v_timed.val {
    Some(out) =>
      assert_eq(
        out.cancel_reason(),
        Some(@Concurrent.CancelReason::TimedOut(5000L)),
      )
    None => fail("expected virtual timeout outcome")
  }

  // Cancellation storm: 500 concurrent virtual sleeps all cancelled -> 0 leaked waiters!
  @async.with_task_group(group => {
    let tasks : Array[@async.Task[Bool]] = []
    for _ in 0..<500 {
      tasks.push(
        group.spawn(allow_failure=true, () => {
          clock.sleep(@Concurrent.Duration::hours(24L))
        }),
      )
    }
    @async.pause()
    assert_eq(tc.pending_count(), 500)
    for t in tasks {
      t.cancel()
    }
    for t in tasks {
      let ok = t.wait() catch { _ => false }
      assert_false(ok)
    }
  })
  assert_eq(tc.pending_count(), 0)
}

///|
async test "external cancellation returns Interrupted (never Defect) across all concurrent ops" {
  // 1. for_each_concurrent (Bounded)
  let fe_out : Ref[@Concurrent.Outcome[Array[Int32], String]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      fe_out.val = Some(
        @Async.for_each_concurrent([1, 2, 3, 4][:], concurrency=Bounded(2), (
          x,
          _i,
        ) => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(x)
        }),
      )
    })
    @async.sleep(10)
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  match fe_out.val {
    Some(out) => {
      assert_true(out.is_interrupted())
      assert_false(out.is_defect())
    }
    None => fail("expected for_each_concurrent outcome")
  }

  // 2. for_each_discard_concurrent (Bounded)
  let fed_out : Ref[@Concurrent.Outcome[Unit, String]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      fed_out.val = Some(
        @Async.for_each_discard_concurrent(
          [1, 2, 3, 4][:],
          concurrency=Bounded(2),
          (_x, _i) => {
            @async.sleep(60_000)
            @Concurrent.Outcome::Success(())
          },
        ),
      )
    })
    @async.sleep(10)
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  match fed_out.val {
    Some(out) => {
      assert_true(out.is_interrupted())
      assert_false(out.is_defect())
    }
    None => fail("expected for_each_discard_concurrent outcome")
  }

  // 3. all_validate (Bounded)
  let av_out : Ref[@Concurrent.Exit[Array[Int32], String]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      let tasks : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
        () => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(1)
        },
        () => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(2)
        },
      ]
      av_out.val = Some(@Async.all_validate(tasks[:], concurrency=Bounded(2)))
    })
    @async.sleep(10)
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  match av_out.val {
    Some(ExitFailure(cause)) => {
      assert_true(cause.has_interrupt())
      assert_eq(cause.all_defects().length(), 0)
    }
    _ => fail("expected ExitFailure with interrupt and 0 defects")
  }

  // 4. partition_concurrent (Bounded)
  let part_causes : Ref[Array[@Concurrent.Cause[String]]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      let (_oks, cs) = @Async.partition_concurrent(
        [1, 2][:],
        concurrency=Bounded(2),
        (x, _i) => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(x)
        },
      )
      part_causes.val = Some(cs)
    })
    @async.sleep(10)
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  match part_causes.val {
    Some(cs) => {
      assert_true(cs.length() > 0)
      for c in cs {
        assert_true(c.has_interrupt())
        assert_eq(c.all_defects().length(), 0)
      }
    }
    None => fail("expected partition_concurrent causes")
  }

  // 5. race_all
  let ra_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      let racers : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
        () => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(1)
        },
        () => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(2)
        },
      ]
      ra_out.val = Some(@Async.race_all(racers[:]))
    })
    @async.sleep(10)
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  match ra_out.val {
    Some(out) => {
      assert_true(out.is_interrupted())
      assert_false(out.is_defect())
    }
    None => fail("expected race_all outcome")
  }

  // 6. race_first
  let rf_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      let racers : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
        () => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(1)
        },
        () => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(2)
        },
      ]
      rf_out.val = Some(@Async.race_first(racers[:]))
    })
    @async.sleep(10)
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  match rf_out.val {
    Some(out) => {
      assert_true(out.is_interrupted())
      assert_false(out.is_defect())
    }
    None => fail("expected race_first outcome")
  }

  // 7. timeout_outcome external cancel (before timeout fires) -> UserRequested Interrupted, never Defect
  let to_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      to_out.val = Some(
        @Async.timeout_outcome(60_000, () => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(1)
        }),
      )
    })
    @async.sleep(10)
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  match to_out.val {
    Some(out) => {
      assert_true(out.is_interrupted())
      assert_false(out.is_defect())
      assert_true(out.cancel_reason() is Some(UserRequested(_)))
    }
    None => fail("expected timeout_outcome outcome")
  }

  // 8. AsyncClock::timeout_outcome external cancel -> UserRequested Interrupted, never Defect
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let vto_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      vto_out.val = Some(
        clock.timeout_outcome(@Concurrent.Duration::seconds(10L), () => {
          @async.sleep(60_000)
          @Concurrent.Outcome::Success(1)
        }),
      )
    })
    @async.sleep(10)
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  match vto_out.val {
    Some(out) => {
      assert_true(out.is_interrupted())
      assert_false(out.is_defect())
      assert_true(out.cancel_reason() is Some(UserRequested(_)))
    }
    None => fail("expected AsyncClock::timeout_outcome outcome")
  }
  assert_eq(tc.pending_count(), 0)
}
