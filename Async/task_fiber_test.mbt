///|
async test "Env::test_env wires TestClock, TestConsole, Random, immutable modifiers, and nested span logging" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let (env, log_sink, test_console) = @Async.Env::test_env(tc, seed=42UL)

  assert_eq(env.now_ms(), 1000L)
  assert_eq(env.concurrency(), @Async.Concurrency::Unbounded)
  assert_true(env.current_span() is None)

  // Immutable modifiers leave base env untouched
  let bounded_env = env.with_concurrency(@Async.Concurrency::Bounded(4))
  assert_eq(env.concurrency(), @Async.Concurrency::Unbounded)
  assert_eq(bounded_env.concurrency(), @Async.Concurrency::Bounded(4))

  env.console().info("hello-console")
  assert_eq(test_console.lines(), ["hello-console"])

  // Deterministic seeded random
  let (env2, _, _) = @Async.Env::test_env(tc, seed=42UL)
  assert_eq(env.random().next_u64(), env2.random().next_u64())

  // Nested spans with virtual sleep and automatic span log correlation
  let mut outer_span_id = ""
  let mut outer_trace_id = ""
  let mut inner_span_id = ""
  let res : @Concurrent.Outcome[Int32, String] = env.in_span(
    "http.request",
    (req_env, outer_span) => {
      outer_span_id = outer_span.span_id()
      outer_trace_id = outer_span.trace_id()
      req_env.log_info("request started", annotations=[("route", "/items")][:])
      assert_true(req_env.current_span() is Some(_))
      assert_true(req_env.without_span().current_span() is None)
      let child_out : @Concurrent.Outcome[Int32, String] = req_env.in_span(
        "db.query",
        (db_env, inner_span) => {
          inner_span_id = inner_span.span_id()
          db_env.log_debug("running query")
          db_env.log_trace("trace msg")
          db_env.log_warn("slow query")
          db_env.log_error("transient notice")
          let slept : Ref[Bool] = { val: false, }
          @async.with_task_group(group => {
            group.spawn_bg(() => slept.val = db_env.sleep(250))
            @async.pause()
            ignore(tc.adjust(250L))
          })
          assert_true(slept.val)
          @Concurrent.Outcome::Success(42)
        },
        kind=@Observe.SpanKind::Client,
        attributes=[("db.system", "sqlite")][:],
      )
      child_out
    },
    kind=@Observe.SpanKind::Server,
  )
  assert_eq(res, @Concurrent.Outcome::Success(42))
  assert_eq(env.now_ms(), 1250L)

  // Verify parent-child span linkage
  let spans = env.tracer().completed_spans()
  assert_eq(spans.length(), 2)
  let db_snap = spans[0]
  let req_snap = spans[1]
  assert_eq(db_snap.name, "db.query")
  assert_eq(db_snap.trace_id, outer_trace_id)
  assert_eq(db_snap.parent_span_id, Some(outer_span_id))
  assert_eq(db_snap.duration_ms, Some(250L))
  assert_eq(req_snap.name, "http.request")
  assert_eq(req_snap.parent_span_id, None)

  // Verify automatic span correlation on logs
  let entries = log_sink.entries()
  assert_eq(entries.length(), 5)
  assert_eq(entries[0].span_id, Some(outer_span_id))
  assert_eq(entries[0].trace_id, Some(outer_trace_id))
  assert_eq(entries[1].span_id, Some(inner_span_id))
  assert_eq(entries[1].trace_id, Some(outer_trace_id))

  // in_span_exit preserves composite Cause losslessly
  let composite : @Concurrent.Cause[String] = @Concurrent.Cause::fail("e1").combine(
    @Concurrent.Cause::fail("e2"),
  )
  let ex : @Concurrent.Exit[Int32, String] = env.in_span_exit("batch", (_e, _s) => {
    @Concurrent.Exit::fail_cause(composite)
  })
  match ex {
    ExitFailure(cause) => assert_eq(cause.all_failures(), ["e1", "e2"])
    ExitSuccess(_) => fail("expected ExitFailure")
  }

  // Env::make and Env::live smoke check
  let custom = @Async.Env::make(
    clock=@Async.AsyncClock::from_test_clock(tc),
    concurrency=@Async.Concurrency::Inherit,
  )
  assert_eq(custom.now_ms(), 1250L)
  assert_eq(custom.concurrency(), @Async.Concurrency::Unbounded)
  let live = @Async.Env::live()
  assert_true(live.now_ms() >= 0L)
}

///|
async test "Task constructors, combinators, pipe helpers, ensuring under cancel, timeout, race, zip_concurrent, and with_span" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let (env, _sink, _console) = @Async.Env::test_env(tc)

  // Pipeline with |> free functions + with_span_task
  let tapped : Ref[Int32] = { val: 0, }
  let ensured_exit : Ref[Bool] = { val: false, }
  let pipeline : @Async.Task[Int32, String] = @Async.Task::sync(() => 10)
    |> @Async.map_task(x => x * 3)
    |> @Async.flat_map_task(x => @Async.Task::succeed(x + 12))
    |> @Async.tap_task(v => tapped.val = v)
    |> @Async.ensuring_task(ex => ensured_exit.val = ex.is_success())
    |> @Async.timeout_task(500, clock=env.clock())
    |> @Async.with_span_task(
      env,
      "pipeline.op",
      attributes=[("stage", "v1")][:],
    )

  assert_eq(pipeline.run(), @Concurrent.Exit::succeed(42))
  assert_eq(tapped.val, 42)
  assert_true(ensured_exit.val)
  assert_eq(env.tracer().completed_spans().length(), 1)
  assert_eq(env.tracer().completed_spans()[0].name, "pipeline.op")

  // Error recovery: catch_all, catch_some, or_else, map_error, tap_error
  let saw_err : Ref[String] = { val: "", }
  let recovered : @Async.Task[Int32, Int32] = @Async.Task::fail("bad-input")
    .tap_error(e => saw_err.val = e)
    .catch_some(e => {
      if e == "other" {
        Some(@Async.Task::succeed(0))
      } else {
        None
      }
    })
    .map_error(e => e.length())
    |> @Async.catch_all_task(code => @Async.Task::succeed(code * 10))
  assert_eq(recovered.run(), @Concurrent.Exit::succeed(90))
  assert_eq(saw_err.val, "bad-input")

  let fallback_ok : @Async.Task[Int32, String] = @Async.Task::fail("e1").or_else(() => {
      @Async.Task::succeed(77)
    },
  )
  assert_eq(fallback_ok.run_outcome(), @Concurrent.Outcome::Success(77))

  // Defects and interrupts bypass catch_all and or_else
  let base_defect : @Async.Task[Int32, String] = @Async.Task::die({
    message: "invariant",
    location: "test",
  })
  let defect_task : @Async.Task[Int32, String] = base_defect.catch_all(_ => {
    @Async.Task::succeed(1)
  })
  match defect_task.run() {
    ExitFailure(cause) => assert_true(cause.is_die_only())
    ExitSuccess(_) => fail("expected defect to bypass catch_all")
  }

  let base_int : @Async.Task[Int32, String] = @Async.Task::interrupt(
    UserRequested("stop"),
  )
  let int_task : @Async.Task[Int32, String] = base_int.or_else(() => {
    @Async.Task::succeed(1)
  })
  match int_task.run() {
    ExitFailure(cause) => assert_true(cause.is_interrupted_only())
    ExitSuccess(_) => fail("expected interrupt to bypass or_else")
  }

  // Task::ensuring runs protected finalizer even on external cancellation
  let fin_completed : Ref[Bool] = { val: false, }
  let fin_saw_interrupt : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let long_task : @Async.Task[Unit, String] = @Async.Task::sleep(
      @Concurrent.Duration::seconds(60L),
      clock=env.clock(),
    ).ensuring(ex => {
      @async.sleep(5)
      fin_saw_interrupt.val = match ex {
        ExitFailure(c) => c.is_interrupted_only()
        ExitSuccess(_) => false
      }
      fin_completed.val = true
    })
    let fiber = @Async.Fiber::fork_task(group, long_task)
    @async.pause()
    let ex = fiber.interrupt()
    assert_true(ex.is_failure())
  })
  assert_true(fin_completed.val)
  assert_true(fin_saw_interrupt.val)

  // Task::timeout_option & Task::timeout_to on virtual TestClock
  let timed_opt : Ref[@Concurrent.Exit[Int32?, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let slow : @Async.Task[Int32, String] = @Async.Task::sleep(
        @Concurrent.Duration::seconds(10L),
        clock=env.clock(),
      ).map(_ => 99)
      timed_opt.val = Some(
        slow
        .timeout_option(@Concurrent.Duration::seconds(2L), clock=env.clock())
        .run(),
      )
    })
    while tc.pending_count() < 2 {
      @async.pause()
    }
    ignore(tc.adjust(2000L))
  })
  assert_eq(timed_opt.val, Some(@Concurrent.Exit::succeed(None)))

  // Domain error preserved through timeout_to
  let err_through_timeout : @Async.Task[String, String] = @Async.Task::fail(
    "domain-err",
  ).timeout_to(
    1000,
    () => "timed-out",
    (n : Int32) => n.to_string(),
    clock=env.clock(),
  )
  assert_eq(err_through_timeout.run(), @Concurrent.Exit::fail("domain-err"))

  // Task::race cancels loser & Task::zip_concurrent cancels sibling on failure
  let loser_cancelled : Ref[Bool] = { val: false, }
  let slow_loser : @Async.Task[String, String] = @Async.Task::from_outcome(() => {
    defer (if @async.is_being_cancelled() { loser_cancelled.val = true })
    @async.sleep(60_000)
    @Concurrent.Outcome::Success("slow")
  })
  let fast_winner : @Async.Task[String, String] = @Async.Task::from_outcome(() => {
    @async.sleep(5)
    @Concurrent.Outcome::Success("fast")
  })
  assert_eq(
    (slow_loser |> @Async.race_task(fast_winner)).run(),
    @Concurrent.Exit::succeed("fast"),
  )
  assert_true(loser_cancelled.val)

  let zip_sibling_cancelled : Ref[Bool] = { val: false, }
  let z1 : @Async.Task[Int32, String] = @Async.Task::make(() => {
    @async.sleep(5)
    @Concurrent.Exit::fail("left-fail")
  })
  let z2 : @Async.Task[String, String] = @Async.Task::make(() => {
    defer (if @async.is_being_cancelled() { zip_sibling_cancelled.val = true })
    @async.sleep(60_000)
    @Concurrent.Exit::succeed("right-ok")
  })
  assert_eq(z1.zip_concurrent(z2).run(), @Concurrent.Exit::fail("left-fail"))
  assert_true(zip_sibling_cancelled.val)
}

///|
async test "Fiber::fork, fork_in back-pressured scope interruption, fork_daemon, and interrupt_all" {
  // 1. fork_in interrupts fiber and back-pressures until protected teardown finishes on scope close
  let teardown_done : Ref[Bool] = { val: false, }
  let (scope_out, _cause) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Async.with_async_scope(@Concurrent.FinalizerStrategy::Sequential, 5000, scope => {
    @async.with_task_group(group => {
      let fiber_res : Result[@Async.Fiber[Unit, String], String] = @Async.Fiber::fork_in(
        group,
        scope,
        () => {
          defer (if @async.is_being_cancelled() {
            @async.protect_from_cancel(() => @async.sleep(10)) catch {
              _ => ()
            }
            teardown_done.val = true
          })
          @async.sleep(60_000)
          @Concurrent.Exit::succeed(())
        },
      )
      let fiber = match fiber_res {
        Ok(f) => f
        Err(msg) => fail("unexpected fork_in error: \{msg}")
      }
      @async.pause()
      assert_false(fiber.is_done())
      assert_true(fiber.poll() is None)
      // Close scope early while fiber is running -> must interrupt AND wait for teardown_done!
      let cfs = scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
      assert_eq(cfs.length(), 0)
      assert_true(teardown_done.val)
      assert_true(fiber.is_done())
    })
    @Concurrent.Outcome::Success(())
  })
  assert_true(scope_out.is_success())

  // fork_in on closed scope returns Err without spawning
  let closed_scope = @Async.AsyncScope::make()
  ignore(closed_scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
  let spawned : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let bad : Result[@Async.Fiber[Unit, String], String] = @Async.Fiber::fork_in(
      group,
      closed_scope,
      () => {
        spawned.val = true
        @Concurrent.Exit::succeed(())
      },
    )
    assert_true(bad is Err(_))
  })
  assert_false(spawned.val)

  // 2. Fiber::map, Fiber::zip, and Fiber::interrupt_all
  @async.with_task_group(group => {
    let f1 : @Async.Fiber[Int32, String] = @Async.Fiber::fork(group, () => {
      @async.pause()
      @Concurrent.Exit::succeed(20)
    })
    let f2 : @Async.Fiber[String, String] = @Async.Fiber::fork_outcome(group, () => {
      @async.pause()
      @Concurrent.Outcome::Success("ok")
    })
    assert_eq(f1.map(n => n + 1).run(), @Concurrent.Exit::succeed(21))
    assert_eq(f1.zip(f2).run(), @Concurrent.Exit::succeed((20, "ok")))

    let done_count : Ref[Int32] = { val: 0, }
    let w1 : @Async.Fiber[Unit, String] = @Async.Fiber::fork(group, () => {
      defer {
        done_count.val = done_count.val + 1
      }
      @async.sleep(60_000)
      @Concurrent.Exit::succeed(())
    })
    let w2 : @Async.Fiber[Unit, String] = @Async.Fiber::fork(group, () => {
      defer {
        done_count.val = done_count.val + 1
      }
      @async.sleep(60_000)
      @Concurrent.Exit::succeed(())
    })
    @async.pause()
    let exits = @Async.Fiber::interrupt_all([w1, w2][:])
    assert_eq(exits.length(), 2)
    assert_eq(done_count.val, 2)
    assert_true(w1.is_done())
    assert_true(w2.is_done())
  })

  // 3. Fiber::fork_daemon reports failures/defects to ErrorReporter and cancels on group exit
  let (reporter, get_reports) = @Concurrent.ErrorReporter::in_memory()
  let daemon_cancelled : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let _failing_daemon : @Async.Fiber[Unit, String] = @Async.Fiber::fork_daemon(
      group,
      () => @Concurrent.Exit::fail("daemon-crash"),
      error_reporter=reporter,
    )
    let _bg_daemon : @Async.Fiber[Unit, String] = @Async.Fiber::fork_daemon(
      group,
      () => {
        defer (if @async.is_being_cancelled() { daemon_cancelled.val = true })
        @async.sleep(60_000)
        @Concurrent.Exit::succeed(())
      },
      error_reporter=reporter,
    )
    @async.sleep(10)
  })
  assert_true(daemon_cancelled.val)
  // Only the failing daemon reported; normal shutdown cancellation did NOT spam reporter
  assert_eq(get_reports().length(), 1)
}

///|
async test "all2..all4 fail-fast cancellation, race, filter/find_first/replicate/forever/iterate, and ToDuration helpers" {
  // Concurrency::Inherit resolution
  assert_eq(
    @Async.Concurrency::Inherit.resolve(),
    @Async.Concurrency::Unbounded,
  )
  assert_eq(
    @Async.Concurrency::Inherit.resolve(fallback=@Async.Concurrency::Bounded(3)),
    @Async.Concurrency::Bounded(3),
  )

  // all2 / zip_concurrent, all3, all4 happy paths
  let r2 : @Concurrent.Outcome[(Int32, String), String] = @Async.zip_concurrent(
    () => @Concurrent.Outcome::Success(1),
    () => @Concurrent.Outcome::Success("two"),
  )
  assert_eq(r2, @Concurrent.Outcome::Success((1, "two")))

  let r3 : @Concurrent.Outcome[(Int32, String, Bool), String] = @Async.all3(
    () => @Concurrent.Outcome::Success(1),
    () => @Concurrent.Outcome::Success("b"),
    () => @Concurrent.Outcome::Success(true),
  )
  assert_eq(r3, @Concurrent.Outcome::Success((1, "b", true)))

  let r4 : @Concurrent.Outcome[(Int32, Int32, Int32, Int32), String] = @Async.all4(
    () => @Concurrent.Outcome::Success(1),
    () => @Concurrent.Outcome::Success(2),
    () => @Concurrent.Outcome::Success(3),
    () => @Concurrent.Outcome::Success(4),
  )
  assert_eq(r4, @Concurrent.Outcome::Success((1, 2, 3, 4)))

  // all3 fail-fast cancels slow siblings
  let cancelled : Ref[Int32] = { val: 0, }
  let ff3 : @Concurrent.Outcome[(Int32, Int32, Int32), String] = @Async.all3(
    () => {
      defer (if @async.is_being_cancelled() {
        cancelled.val = cancelled.val + 1
      })
      @async.sleep(60_000)
      @Concurrent.Outcome::Success(1)
    },
    () => {
      @async.sleep(5)
      @Concurrent.Outcome::Failure("boom-mid")
    },
    () => {
      defer (if @async.is_being_cancelled() {
        cancelled.val = cancelled.val + 1
      })
      @async.sleep(60_000)
      @Concurrent.Outcome::Success(3)
    },
  )
  assert_eq(ff3.primary_error(), Some("boom-mid"))
  assert_eq(cancelled.val, 2)

  // race
  let raced : @Concurrent.Outcome[String, String] = @Async.race(
    () => {
      @async.sleep(60_000)
      @Concurrent.Outcome::Success("slow")
    },
    () => {
      @async.sleep(5)
      @Concurrent.Outcome::Success("fast")
    },
  )
  assert_eq(raced, @Concurrent.Outcome::Success("fast"))

  // filter_concurrent preserves original order under Bounded(2)
  let evens : @Concurrent.Outcome[Array[Int32], String] = @Async.filter_concurrent(
    [1, 2, 3, 4, 5, 6][:],
    concurrency=@Async.Concurrency::Bounded(2),
    (x, _idx) => {
      if x % 2 == 0 {
        @async.pause()
      }
      @Concurrent.Outcome::Success(x % 2 == 0)
    },
  )
  assert_eq(evens, @Concurrent.Outcome::Success([2, 4, 6]))

  // find_first_concurrent short-circuits and cancels slow siblings
  let find_cancelled : Ref[Bool] = { val: false, }
  let found : @Concurrent.Outcome[Int32?, String] = @Async.find_first_concurrent(
    [10, 20, 30][:],
    concurrency=@Async.Concurrency::Unbounded,
    (x, _idx) => {
      if x == 20 {
        @async.sleep(5)
        @Concurrent.Outcome::Success(true)
      } else {
        defer (if @async.is_being_cancelled() { find_cancelled.val = true })
        @async.sleep(60_000)
        @Concurrent.Outcome::Success(false)
      }
    },
  )
  assert_eq(found, @Concurrent.Outcome::Success(Some(20)))
  assert_true(find_cancelled.val)

  let not_found : @Concurrent.Outcome[Int32?, String] = @Async.find_first_concurrent(
    [1, 3, 5][:],
    concurrency=@Async.Concurrency::Sequential_,
    (x, _) => @Concurrent.Outcome::Success(x % 2 == 0),
  )
  assert_eq(not_found, @Concurrent.Outcome::Success(None))

  // replicate
  let rep : @Concurrent.Outcome[Array[Int32], String] = @Async.replicate(
    5,
    i => @Concurrent.Outcome::Success(i * i),
    concurrency=@Async.Concurrency::Bounded(2),
  )
  assert_eq(rep, @Concurrent.Outcome::Success([0, 1, 4, 9, 16]))

  // iterate
  let iterated : @Concurrent.Outcome[Int32, String] = @Async.iterate(
    1,
    s => s < 16,
    s => {
      @async.pause()
      @Concurrent.Outcome::Success(s * 2)
    },
  )
  assert_eq(iterated, @Concurrent.Outcome::Success(16))

  // forever stops on failure and on external cancel
  let loops : Ref[Int32] = { val: 0, }
  let forever_fail : @Concurrent.Outcome[Unit, String] = @Async.forever(() => {
    loops.val = loops.val + 1
    if loops.val >= 3 {
      @Concurrent.Outcome::Failure("done-3")
    } else {
      @Concurrent.Outcome::Success(())
    }
  })
  assert_eq(forever_fail.primary_error(), Some("done-3"))
  assert_eq(loops.val, 3)

  // Top-level ToDuration helpers (sleep, timeout, timeout_exit) on virtual TestClock
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let timed_out_exit : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  let timed_out_outcome : Ref[@Concurrent.Outcome[Int32, String]?] = {
    val: None,
  }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      timed_out_exit.val = Some(
        @Async.timeout_exit(
          500,
          () => {
            ignore(@Async.sleep(5000, clock~))
            @Concurrent.Exit::succeed(1)
          },
          clock~,
        ),
      )
    })
    group.spawn_bg(() => {
      timed_out_outcome.val = Some(
        @Async.timeout(
          @Concurrent.Duration::millis(500L),
          () => {
            ignore(@Async.sleep(@Concurrent.Duration::seconds(5L), clock~))
            @Concurrent.Outcome::Success(2)
          },
          clock~,
        ),
      )
    })
    while tc.pending_count() < 4 {
      @async.pause()
    }
    ignore(tc.adjust(500L))
  })
  assert_eq(
    timed_out_exit.val,
    Some(@Concurrent.Exit::interrupt(TimedOut(500L))),
  )
  assert_eq(
    timed_out_outcome.val,
    Some(@Concurrent.Outcome::Interrupted(TimedOut(500L))),
  )
  assert_eq(tc.pending_count(), 0)
}

///|
async test "Semaphore with_permit/take_scoped, Deferred::complete_with, SynchronizedRef extras, AsyncRcMap capacity+touch+idle_ttl_fn, and STM atomically_typed/timeout" {
  // 1. Type aliases & #alias(make) smoke checks
  let sem : @Async.Semaphore = @Async.MultiSemaphore::make(3)
  let latch = @Async.Latch::make()
  let pubsub : @Async.PubSub[Int32] = @Async.PubSub::make()
  let fh : @Async.FiberHandle[Int32, String] = @Async.FiberHandle::make()
  let fm : @Async.FiberMap[String, Int32, String] = @Async.FiberMap::make()
  let fs : @Async.FiberSet[Int32, String] = @Async.FiberSet::make()
  let sup = @Async.Supervisor::make()
  assert_false(latch.is_open())
  assert_eq(pubsub.subscriber_count(), 0)
  assert_false(fh.is_active())
  assert_eq(fm.size(), 0)
  assert_eq(fs.size(), 0)
  assert_eq(sup.active_count(), 0)

  // MultiSemaphore::with_permit & take_scoped
  let permit_res : @Concurrent.Outcome[Int32, String] = sem.with_permit(() => {
    assert_eq(sem.available_permits(), 2)
    @Concurrent.Outcome::Success(99)
  })
  assert_eq(permit_res, @Concurrent.Outcome::Success(99))
  assert_eq(sem.available_permits(), 3)

  let (scoped_sem_out, _c) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Async.with_async_scope(@Concurrent.FinalizerStrategy::Sequential, 5000, scope => {
    assert_true(sem.take_scoped(scope, 2) is Ok(_))
    assert_eq(sem.available_permits(), 1)
    @Concurrent.Outcome::Success(())
  })
  assert_true(scoped_sem_out.is_success())
  assert_eq(sem.available_permits(), 3)

  // take_scoped on closed scope releases zero/acquires zero
  let closed = @Async.AsyncScope::make()
  ignore(closed.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
  assert_true(sem.take_scoped(closed, 2) is Err(_))
  assert_eq(sem.available_permits(), 3)

  // 2. Deferred::complete_with runs once when unsettled and skips when done
  let d : @Async.Deferred[Int32, String] = @Async.Deferred::make()
  let runs : Ref[Int32] = { val: 0, }
  assert_true(
    d.complete_with(() => {
      runs.val = runs.val + 1
      @Concurrent.Exit::succeed(55)
    }),
  )
  assert_false(
    d.complete_with(() => {
      runs.val = runs.val + 1
      @Concurrent.Exit::succeed(66)
    }),
  )
  assert_eq(runs.val, 1)
  assert_eq(d.wait(), @Concurrent.Exit::succeed(55))

  // 3. SynchronizedRef::get_and_update_async, update_and_get_async, modify_some_async
  let sref = @Async.SynchronizedRef::make(10)
  let prev : @Concurrent.Outcome[Int32, String] = sref.get_and_update_async(x => {
    @Concurrent.Outcome::Success(x + 5)
  })
  assert_eq(prev, @Concurrent.Outcome::Success(10))
  assert_eq(sref.get(), 15)

  let next_v : @Concurrent.Outcome[Int32, String] = sref.update_and_get_async(x => {
    @Concurrent.Outcome::Success(x * 2)
  })
  assert_eq(next_v, @Concurrent.Outcome::Success(30))
  assert_eq(sref.get(), 30)

  let mod_none : @Concurrent.Outcome[String, String] = sref.modify_some_async(
    "unchanged",
    x => {
      if x > 100 {
        @Concurrent.Outcome::Success(Some(("big", 0)))
      } else {
        @Concurrent.Outcome::Success(None)
      }
    },
  )
  assert_eq(mod_none, @Concurrent.Outcome::Success("unchanged"))
  assert_eq(sref.get(), 30)

  let mod_some : @Concurrent.Outcome[String, String] = sref.modify_some_async(
    "unchanged",
    x => @Concurrent.Outcome::Success(Some(("was-\{x}", x + 1))),
  )
  assert_eq(mod_some, @Concurrent.Outcome::Success("was-30"))
  assert_eq(sref.get(), 31)

  // 4. AsyncRcMap capacity LRU eviction, touch, and idle_ttl_fn
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)
  let released_keys : Array[String] = []
  let rc_map : @Async.RcMap[String, String, String] = @Async.AsyncRcMap::make(
    k => @Concurrent.Outcome::Success("val-\{k}"),
    (k, _v) => {
      released_keys.push(k)
      Ok(())
    },
    idle_ttl_fn=k => {
      if k == "sticky" {
        @Concurrent.Duration::infinity()
      } else {
        @Concurrent.Duration::millis(500L)
      }
    },
    capacity=2,
    clock=vclock,
  )

  // Borrow and release "a" at t=0, then "b" at t=100
  ignore(
    @Async.with_async_scope(@Concurrent.FinalizerStrategy::Sequential, 5000, s => {
      rc_map.get_scoped(s, "a")
    }),
  )
  ignore(tc.adjust(100L))
  ignore(
    @Async.with_async_scope(@Concurrent.FinalizerStrategy::Sequential, 5000, s => {
      rc_map.get_scoped(s, "b")
    }),
  )
  assert_eq(rc_map.size(), 2)

  // Touch "a" at t=200 so "b" becomes the oldest idle entry!
  ignore(tc.adjust(100L))
  assert_true(rc_map.touch("a"))
  assert_false(rc_map.touch("missing"))

  // Acquire "sticky" -> capacity=2 forces eviction of oldest idle entry ("b", NOT "a"!)
  ignore(
    @Async.with_async_scope(@Concurrent.FinalizerStrategy::Sequential, 5000, s => {
      rc_map.get_scoped(s, "sticky")
    }),
  )
  assert_eq(released_keys, ["b"])
  assert_eq(rc_map.size(), 2)
  assert_true(rc_map.contains("a"))
  assert_true(rc_map.contains("sticky"))
  assert_false(rc_map.contains("b"))

  // Advance by 600ms -> "a" (500ms TTL) expires, "sticky" (Infinity TTL) survives!
  ignore(tc.adjust(600L))
  assert_eq(rc_map.evict_expired(), 1)
  assert_eq(released_keys, ["b", "a"])
  assert_true(rc_map.contains("sticky"))

  // Also test RcRef alias + ScopedRef::make
  let rc_ref : @Async.RcRef[Int32, String] = @Async.AsyncRcRef::make(
    () => @Concurrent.Outcome::Success(7),
    _ => Ok(()),
  )
  let s_parent = @Async.AsyncScope::make()
  assert_eq(rc_ref.get_scoped(s_parent), @Concurrent.Outcome::Success(7))
  let sc_ref : Result[@Async.ScopedRef[Int32, String], String] = @Async.ScopedRef::make(
    s_parent, 123,
  )
  assert_true(sc_ref is Ok(_))
  ignore(s_parent.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))

  // 5. atomically_typed & atomically_timeout
  let balance = @Stm.TxRef::new(0)

  // Typed domain error settles immediately without retrying
  let err_exit : @Concurrent.Exit[Int32, String] = @Async.atomically_typed(tx => {
    let cur = tx.get(balance)
    if cur < 50 {
      Err("insufficient-funds")
    } else {
      Ok(cur)
    }
  })
  assert_eq(err_exit, @Concurrent.Exit::fail("insufficient-funds"))

  // Suspending retry wakes cleanly once TxRef commits
  let typed_res : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      typed_res.val = Some(
        @Async.atomically_typed(tx => {
          let cur = tx.get(balance)
          if cur < 100 {
            tx.retry_tx()
            return Ok(0)
          }
          tx.set(balance, cur - 100)
          Ok(cur)
        }),
      )
    })
    @async.pause()
    assert_eq(balance.waiter_count(), 1)
    ignore(@Stm.run_tx(tx => tx.set(balance, 150)))
  })
  assert_eq(typed_res.val, Some(@Concurrent.Exit::succeed(150)))
  assert_eq(balance.unsafe_get(), 50)
  assert_eq(balance.waiter_count(), 0)

  // atomically_timeout cancels parked retry waiter cleanly on virtual clock timeout
  let stm_timed : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      stm_timed.val = Some(
        @Async.atomically_timeout(
          300,
          tx => {
            let cur = tx.get(balance)
            if cur < 999 {
              tx.retry_tx()
            }
            cur
          },
          clock=vclock,
        ),
      )
    })
    while balance.waiter_count() < 1 || tc.pending_count() < 1 {
      @async.pause()
    }
    assert_eq(balance.waiter_count(), 1)
    ignore(tc.adjust(300L))
  })
  assert_eq(
    stm_timed.val,
    Some(@Concurrent.Outcome::Interrupted(TimedOut(300L))),
  )
  assert_eq(balance.waiter_count(), 0)
  assert_eq(tc.pending_count(), 0)
}

///|
async test "AsyncClock::as_clock, ToDuration timeouts, callback cleanup, and while_loop" {
  // 1. AsyncClock::as_clock delegates advance_ms to TestClock::adjust
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)
  let sync_clock = vclock.as_clock()
  assert_eq(sync_clock.now_ms(), 1000L)
  sync_clock.advance_ms(250L)
  assert_eq(tc.now_ms(), 1250L)
  assert_eq(vclock.now_ms(), 1250L)
  let live_sync = @Async.AsyncClock::live().as_clock()
  live_sync.advance_ms(100L)
  assert_true(live_sync.now_ms() >= 0L)

  // 2. AsyncClock::sleep, timeout_outcome, timeout_exit with ToDuration (Int32 + Duration)
  let sleep_ok : Ref[Bool] = { val: false, }
  let to_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  let to_ex : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => sleep_ok.val = vclock.sleep(100))
    group.spawn_bg(() => {
      to_out.val = Some(
        vclock.timeout_outcome(150, () => {
          ignore(vclock.sleep(500))
          @Concurrent.Outcome::Success(1)
        }),
      )
    })
    group.spawn_bg(() => {
      to_ex.val = Some(
        vclock.timeout_exit(@Concurrent.Duration::millis(200L), () => {
          ignore(vclock.sleep(500))
          @Concurrent.Exit::succeed(2)
        }),
      )
    })
    while tc.pending_count() < 5 {
      @async.pause()
    }
    ignore(tc.adjust(200L))
  })
  assert_true(sleep_ok.val)
  assert_eq(to_out.val, Some(@Concurrent.Outcome::Interrupted(TimedOut(150L))))
  assert_eq(to_ex.val, Some(@Concurrent.Exit::interrupt(TimedOut(200L))))
  assert_eq(tc.pending_count(), 0)

  // Fast timeout_exit preserves typed failure cause losslessly
  let fast_ex : @Concurrent.Exit[Int32, String] = vclock.timeout_exit(100, () => {
    @Concurrent.Exit::fail("bad")
  })
  assert_eq(fast_ex, @Concurrent.Exit::fail("bad"))

  // Top-level timeout_outcome/timeout_option/timeout_to with Duration
  let dur_ok : @Concurrent.Outcome[Int32, String] = @Async.timeout(
    @Concurrent.Duration::seconds(1L),
    () => @Concurrent.Outcome::Success(7),
  )
  assert_eq(dur_ok, @Concurrent.Outcome::Success(7))
  let dur_opt : @Concurrent.Outcome[Int32?, String] = @Async.timeout_option(
    @Concurrent.Duration::zero(),
    () => @Concurrent.Outcome::Success(7),
  )
  assert_eq(dur_opt, @Concurrent.Outcome::Success(None))
  let dur_to : @Concurrent.Outcome[String, String] = @Async.timeout_to(
    @Concurrent.Duration::zero(),
    () => "fallback",
    n => "ok:\{n}",
    () => @Concurrent.Outcome::Success(7),
  )
  assert_eq(dur_to, @Concurrent.Outcome::Success("fallback"))

  // 3. callback: sync completion, async completion, and cancellation cleanup
  let cb_sync : @Concurrent.Exit[Int32, String] = @Async.callback(resume_ => {
    resume_(@Concurrent.Exit::succeed(42))
    None
  })
  assert_eq(cb_sync, @Concurrent.Exit::succeed(42))

  let cb_async : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  let saved_resume : Ref[((@Concurrent.Exit[Int32, String]) -> Unit)?] = {
    val: None,
  }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      cb_async.val = Some(
        @Async.callback(resume_ => {
          saved_resume.val = Some(resume_)
          None
        }),
      )
    })
    while saved_resume.val is None {
      @async.pause()
    }
    match saved_resume.val {
      Some(r) => r(@Concurrent.Exit::succeed(99))
      None => fail("missing resume callback")
    }
  })
  assert_eq(cb_async.val, Some(@Concurrent.Exit::succeed(99)))

  let cleanup_ran : Ref[Bool] = { val: false, }
  let cb_cancelled : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let f = @Async.Fiber::fork(group, () => {
      @Async.callback(_resume => {
        Some(async fn() {
          @async.pause()
          cleanup_ran.val = true
        })
      })
    })
    @async.pause()
    @async.pause()
    cb_cancelled.val = Some(f.interrupt())
  })
  assert_true(cleanup_ran.val)
  match cb_cancelled.val {
    Some(ExitFailure(c)) => assert_true(c.has_interrupt())
    other =>
      fail(
        "expected interrupt exit from callback, got \{@debug.to_string(other)}",
      )
  }

  // 4. while_loop: normal completion and early stop on failure
  let seen : Array[Int32] = []
  let mut idx = 0
  let loop_ok : @Concurrent.Outcome[Unit, String] = @Async.while_loop(
    () => idx < 4,
    () => {
      let cur = idx
      idx = idx + 1
      @Concurrent.Outcome::Success(cur * 10)
    },
    v => seen.push(v),
  )
  assert_eq(loop_ok, @Concurrent.Outcome::Success(()))
  assert_eq(seen, [0, 10, 20, 30])

  let seen2 : Array[Int32] = []
  let mut idx2 = 0
  let loop_fail : @Concurrent.Outcome[Unit, String] = @Async.while_loop(
    () => idx2 < 5,
    () => {
      let cur = idx2
      idx2 = idx2 + 1
      if cur == 2 {
        @Concurrent.Outcome::Failure("stop-at-2")
      } else {
        @Concurrent.Outcome::Success(cur)
      }
    },
    v => seen2.push(v),
  )
  assert_eq(loop_fail, @Concurrent.Outcome::Failure("stop-at-2"))
  assert_eq(seen2, [0, 1])
}

///|
async test "Task Effect-v4 combinators: all*, for_each, race*, scoped, bracket, delay, timed, sandbox, flip, option, result, on_interrupt, forever, replicate" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)

  // Task::all & Task::all_validate
  let all_ok : @Concurrent.Exit[Array[Int32], String] = @Async.Task::all(
    [@Async.Task::succeed(1), @Async.Task::succeed(2), @Async.Task::succeed(3)][:],
    concurrency=Bounded(2),
  ).run()
  assert_eq(all_ok, @Concurrent.Exit::succeed([1, 2, 3]))

  let val_fail : @Concurrent.Exit[Array[Int32], String] = @Async.Task::all_validate(
    [@Async.Task::fail("e1"), @Async.Task::succeed(2), @Async.Task::fail("e3")][:],
  ).run()
  match val_fail {
    ExitFailure(cause) => assert_eq(cause.all_failures(), ["e1", "e3"])
    other => fail("expected combined failures, got \{other}")
  }

  // Task::all2 / all3 / all4
  let t2 : @Concurrent.Exit[(Int32, String), String] = @Async.Task::all2(
    @Async.Task::succeed(1),
    @Async.Task::succeed("a"),
  ).run()
  assert_eq(t2, @Concurrent.Exit::succeed((1, "a")))
  let t3 : @Concurrent.Exit[(Int32, String, Bool), String] = @Async.Task::all3(
    @Async.Task::succeed(1),
    @Async.Task::succeed("a"),
    @Async.Task::succeed(true),
  ).run()
  assert_eq(t3, @Concurrent.Exit::succeed((1, "a", true)))
  let t4 : @Concurrent.Exit[(Int32, String, Bool, Int64), String] = @Async.Task::all4(
    @Async.Task::succeed(1),
    @Async.Task::succeed("a"),
    @Async.Task::succeed(true),
    @Async.Task::succeed(4L),
  ).run()
  assert_eq(t4, @Concurrent.Exit::succeed((1, "a", true, 4L)))

  // Task::for_each
  let fe : @Concurrent.Exit[Array[Int32], String] = @Async.Task::for_each(
    [10, 20, 30][:],
    (x, i) => @Async.Task::succeed(x + i),
    concurrency=Sequential_,
  ).run()
  assert_eq(fe, @Concurrent.Exit::succeed([10, 21, 32]))

  // Task::race_all & Task::race_first
  let ra : @Concurrent.Exit[String, String] = @Async.Task::race_all(
    [
      @Async.Task::fail("err-fast"),
      @Async.Task::make(() => {
        @async.pause()
        @Concurrent.Exit::succeed("winner")
      }),
    ][:],
  ).run()
  assert_eq(ra, @Concurrent.Exit::succeed("winner"))

  let rf : @Concurrent.Exit[String, String] = @Async.Task::race_first(
    [
      @Async.Task::fail("err-first"),
      @Async.Task::make(() => {
        @async.sleep(100)
        @Concurrent.Exit::succeed("too-late")
      }),
    ][:],
  ).run()
  assert_eq(rf, @Concurrent.Exit::fail("err-first"))

  // Task::scoped merges cleanup failures into lossless Cause
  let scoped_events : Array[String] = []
  let scoped_ex : @Concurrent.Exit[Int32, String] = @Async.Task::scoped(scope => {
    ignore(
      scope.add_finalizer("res-1", st => {
        scoped_events.push("close-1:\{st}")
        Err("cleanup-boom")
      }),
    )
    @Async.Task::fail("primary-err")
  }).run()
  assert_eq(scoped_events.length(), 1)
  match scoped_ex {
    ExitFailure(cause) => {
      assert_eq(cause.all_failures(), ["primary-err"])
      assert_eq(cause.all_cleanup_failures().length(), 1)
    }
    other => fail("expected primary + cleanup failure, got \{other}")
  }

  // Task::acquire_use_release passes ExitStatus and cleans up
  let rel_statuses : Array[@Concurrent.ExitStatus] = []
  let br_ok : @Concurrent.Exit[Int32, String] = @Async.Task::acquire_use_release(
    acquire=@Async.Task::succeed(10),
    use_=r => @Async.Task::succeed(r * 3),
    release=(_r, st) => {
      rel_statuses.push(st)
      Ok(())
    },
  ).run()
  assert_eq(br_ok, @Concurrent.Exit::succeed(30))
  assert_eq(rel_statuses, [@Concurrent.ExitStatus::Succeeded])

  // Task::suspend re-evaluates lazily on every run
  let mut calls = 0
  let susp : @Async.Task[Int32, String] = @Async.Task::suspend(() => {
    calls = calls + 1
    @Async.Task::succeed(calls)
  })
  assert_eq(calls, 0)
  assert_eq(susp.run(), @Concurrent.Exit::succeed(1))
  assert_eq(susp.run(), @Concurrent.Exit::succeed(2))

  // Task::never suspends until externally interrupted, triggering Task::on_interrupt
  let interrupt_seen : Ref[Bool] = { val: false, }
  let never_exit : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let t : @Async.Task[Int32, String] = @Async.Task::never().on_interrupt(_ => {
      @async.pause()
      interrupt_seen.val = true
    })
    let fib = @Async.Fiber::fork_task(group, t)
    @async.pause()
    @async.pause()
    never_exit.val = Some(fib.interrupt())
  })
  assert_true(interrupt_seen.val)
  match never_exit.val {
    Some(ExitFailure(c)) => assert_true(c.has_interrupt())
    other => fail("expected interrupt exit, got \{@debug.to_string(other)}")
  }

  // on_interrupt does NOT run on success or typed fail
  let non_int_fired : Ref[Bool] = { val: false, }
  let non_int_task : @Async.Task[Int32, String] = @Async.Task::fail("typed")
  let _ = non_int_task.on_interrupt(_ => non_int_fired.val = true).run()
  assert_true(!non_int_fired.val)

  // Task::delay and Task::timed on virtual clock
  let timed_res : Ref[@Concurrent.Exit[(@Concurrent.Duration, Int32), String]?] = {
    val: None,
  }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let t : @Async.Task[Int32, String] = @Async.Task::succeed(77).delay(
        250,
        clock=vclock,
      )
      timed_res.val = Some(t.timed(clock=vclock).run())
    })
    while tc.pending_count() < 1 {
      @async.pause()
    }
    ignore(tc.adjust(250L))
  })
  assert_eq(
    timed_res.val,
    Some(@Concurrent.Exit::succeed((@Concurrent.Duration::millis(250L), 77))),
  )

  // Task::sandbox / unsandbox round-trip (including Die)
  let defect : @Concurrent.Defect = { message: "boom", location: "test", }
  let die_task : @Async.Task[Int32, String] = @Async.Task::die(defect)
  let sandboxed = die_task.sandbox().run()
  assert_eq(sandboxed, @Concurrent.Exit::fail(@Concurrent.Cause::die(defect)))
  assert_eq(die_task.sandbox().unsandbox().run(), @Concurrent.Exit::die(defect))

  // Task::flip, Task::option, Task::result, Task::tap_cause
  let ok_task : @Async.Task[Int32, String] = @Async.Task::succeed(5)
  let err_task : @Async.Task[Int32, String] = @Async.Task::fail("bad")
  assert_eq(ok_task.flip().run(), @Concurrent.Exit::fail(5))
  assert_eq(err_task.flip().run(), @Concurrent.Exit::succeed("bad"))
  assert_eq(die_task.flip().run(), @Concurrent.Exit::die(defect))

  assert_eq(ok_task.option().run(), @Concurrent.Exit::succeed(Some(5)))
  assert_eq(err_task.option().run(), @Concurrent.Exit::succeed(None))
  assert_eq(die_task.option().run(), @Concurrent.Exit::die(defect))

  assert_eq(ok_task.result().run(), @Concurrent.Exit::succeed(Ok(5)))
  assert_eq(err_task.result().run(), @Concurrent.Exit::succeed(Err("bad")))
  assert_eq(die_task.result().run(), @Concurrent.Exit::die(defect))

  let tapped_causes : Array[@Concurrent.Cause[String]] = []
  let _ = err_task.tap_cause(c => tapped_causes.push(c)).run()
  let _ = ok_task.tap_cause(c => tapped_causes.push(c)).run()
  assert_eq(tapped_causes, [@Concurrent.Cause::fail("bad")])

  // Task::forever stops on first failure
  let mut ticks = 0
  let forever_ex : @Concurrent.Exit[Unit, String] = @Async.Task::make(() => {
      ticks = ticks + 1
      if ticks >= 3 {
        @Concurrent.Exit::fail("done-3")
      } else {
        @Concurrent.Exit::succeed(())
      }
    })
    .forever()
    .run()
  assert_eq(forever_ex, @Concurrent.Exit::fail("done-3"))
  assert_eq(ticks, 3)

  // Task::replicate
  let mut rep_n = 0
  let rep_ex : @Concurrent.Exit[Array[Int32], String] = @Async.Task::make(() => {
      rep_n = rep_n + 1
      @Concurrent.Exit::succeed(rep_n)
    })
    .replicate(3, concurrency=Sequential_)
    .run()
  assert_eq(rep_ex, @Concurrent.Exit::succeed([1, 2, 3]))
}

///|
async test "FiberHandle/FiberMap only_if_missing, keys, run_task, and FiberSet::join_all fail-fast" {
  let handle : @Async.FiberHandle[Int32, String] = @Async.FiberHandle::new()
  let fmap : @Async.FiberMap[String, Int32, String] = @Async.FiberMap::new()
  let fset : @Async.FiberSet[Int32, String] = @Async.FiberSet::new()

  @async.with_task_group(group => {
    // FiberHandle only_if_missing keeps existing active task alive
    let gate : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    let second_started : Ref[Bool] = { val: false, }
    let t1 = handle.run_task(group, @Async.Task::make(() => gate.wait()))
    @async.pause()
    let t2 = handle.run(
      group,
      () => {
        second_started.val = true
        @Concurrent.Outcome::Success(2)
      },
      only_if_missing=true,
    )
    ignore(gate.succeed(1))
    let r1 = t1.wait() catch { _ => @Concurrent.Outcome::Failure("wait-err") }
    let r2 = t2.wait() catch { _ => @Concurrent.Outcome::Failure("wait-err") }
    assert_eq(r1, @Concurrent.Outcome::Success(1))
    assert_true(r2 is Interrupted(_))
    assert_true(!second_started.val)
    assert_true(handle.await_idle())

    // FiberMap only_if_missing + keys + run_task
    let mgate : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    let map_second_started : Ref[Bool] = { val: false, }
    let mt1 = fmap.run_task(group, "k1", @Async.Task::make(() => mgate.wait()))
    @async.pause()
    assert_eq(fmap.keys(), ["k1"])
    let mt2 = fmap.run(
      group,
      "k1",
      () => {
        map_second_started.val = true
        @Concurrent.Outcome::Success(99)
      },
      only_if_missing=true,
    )
    ignore(mgate.succeed(11))
    assert_eq(
      mt1.wait() catch {
        _ => @Concurrent.Outcome::Failure("err")
      },
      @Concurrent.Outcome::Success(11),
    )
    let mr2 = mt2.wait() catch { _ => @Concurrent.Outcome::Failure("err") }
    assert_true(mr2 is Interrupted(_))
    assert_true(!map_second_started.val)
    assert_true(fmap.await_empty())

    // FiberSet::join_all all-success via run_task
    ignore(fset.run_task(group, @Async.Task::succeed(1)))
    ignore(fset.run_task(group, @Async.Task::succeed(2)))
    assert_eq(fset.join_all(), @Concurrent.Outcome::Success(()))

    // FiberSet::join_all fails fast and cancels remaining slow fiber
    let slow_cancelled : Ref[Bool] = { val: false, }
    ignore(
      fset.run(group, () => {
        let d : @Async.Deferred[Int32, String] = @Async.Deferred::new()
        let ex = d.wait()
        if ex.is_failure() {
          slow_cancelled.val = true
        }
        ex.to_outcome()
      }),
    )
    ignore(
      fset.run_task(
        group,
        @Async.Task::make(() => {
          @async.pause()
          @Concurrent.Exit::fail("set-boom")
        }),
      ),
    )
    assert_eq(fset.join_all(), @Concurrent.Outcome::Failure("set-boom"))
    assert_true(slow_cancelled.val)
    assert_eq(fset.in_flight_count(), 0)
  })
}

///|
async test "timeout_option and timeout_to honour an injected TestClock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)
  let opt_out : Ref[@Concurrent.Outcome[Int32?, String]?] = { val: None, }
  let to_out : Ref[@Concurrent.Outcome[String, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      opt_out.val = Some(
        @Async.timeout_option(
          100,
          () => {
            ignore(vclock.sleep(1000))
            @Concurrent.Outcome::Success(1)
          },
          clock=vclock,
        ),
      )
    })
    group.spawn_bg(() => {
      to_out.val = Some(
        @Async.timeout_to(
          100,
          () => "timed-out",
          n => "ok:\{n}",
          () => {
            ignore(vclock.sleep(1000))
            @Concurrent.Outcome::Success(2)
          },
          clock=vclock,
        ),
      )
    })
    // Two deadline timers + two body sleeps registered on the virtual clock.
    for i = 0; i < 10_000 && tc.pending_count() < 4; i = i + 1 {
      @async.pause()
    }
    assert_eq(tc.pending_count(), 4)
    ignore(tc.adjust(100L))
  })
  assert_eq(opt_out.val, Some(@Concurrent.Outcome::Success(None)))
  assert_eq(to_out.val, Some(@Concurrent.Outcome::Success("timed-out")))
  assert_eq(tc.pending_count(), 0)
}
