///|
#derive(@debug.Debug)
priv suberror ParityTestBoom {
  ParityTestBoom(String)
}

///|
fn[A, E] exit_is_interrupted(ex : @Concurrent.Exit[A, E]) -> Bool {
  match ex.cause_option() {
    Some(cause) => cause.has_interrupt()
    None => false
  }
}

///|
fn[A, E] exit_fail(ex : @Concurrent.Exit[A, E]) -> E? {
  match ex.cause_option() {
    Some(cause) => cause.find_fail()
    None => None
  }
}

///|
async test "EnvRef user keys, built-in references, logging, and tracing helpers" {
  let tc = @Concurrent.TestClock::new(start_ms=5000L)
  let (base_env, log_sink, _) = @Async.Env::test_env(tc, seed=7UL)

  // User-defined EnvRef keys are distinct even with identical names
  let k1 : @Async.EnvRef[Int32] = @Async.EnvRef::make("tenant", 10)
  let k2 : @Async.EnvRef[Int32] = @Async.EnvRef::make("tenant", 20)
  assert_eq(k1.name(), "tenant")
  assert_eq(k2.name(), "tenant")
  assert_eq(base_env.get(k1), 10)
  assert_eq(base_env.get(k2), 20)

  let env1 = base_env.with_ref(k1, 99)
  assert_eq(base_env.get(k1), 10)
  assert_eq(env1.get(k1), 99)
  assert_eq(env1.get(k2), 20)
  let env2 = env1.update_ref(k1, v => v + 1)
  assert_eq(env1.get(k1), 99)
  assert_eq(env2.get(k1), 100)

  // Built-in references share storage with Env accessors
  let conc_env = base_env.with_ref(@Async.current_concurrency, Bounded(3))
  assert_eq(conc_env.concurrency(), @Async.Concurrency::Bounded(3))
  assert_eq(
    conc_env.get(@Async.current_concurrency),
    @Async.Concurrency::Bounded(3),
  )
  assert_eq(base_env.get(@Async.current_log_level), @Observe.LogLevel::Info)
  assert_eq(base_env.get(@Async.minimum_log_level), @Observe.LogLevel::Trace)
  assert_eq(base_env.get(@Async.current_log_annotations).length(), 0)
  assert_eq(base_env.get(@Async.current_log_spans).length(), 0)
  assert_true(base_env.get(@Async.tracer_enabled))
  assert_eq(base_env.get(@Async.tracer_span_annotations).length(), 0)
  assert_eq(base_env.get(@Async.tracer_span_links).length(), 0)

  // Log level, minimum filter, annotations replacement, and deterministic log spans
  let log_env = base_env
    .with_ref(@Async.current_log_level, @Observe.LogLevel::Warn)
    .with_ref(@Async.minimum_log_level, @Observe.LogLevel::Warn)
    .annotate_logs([("req", "r1"), ("env", "dev")][:])
    .annotate_logs([("env", "prod")][:])
    .with_log_span("op")
  assert_eq(log_env.get(@Async.current_log_annotations), [
    ("req", "r1"),
    ("env", "prod"),
  ])
  assert_eq(log_env.get(@Async.current_log_spans), [("op", 5000L)])
  ignore(tc.adjust(35L))
  // Below minimum_log_level -> dropped
  log_env.log_with_level(@Observe.LogLevel::Info, "dropped-info")
  // Emitted at current_log_level (Warn)
  log_env.log("warn-default", annotations=[("extra", "1")][:])
  log_env.log_fatal("fatal-msg")

  let entries = log_sink.entries()
  assert_eq(entries.length(), 2)
  assert_eq(entries[0].level, @Observe.LogLevel::Warn)
  assert_eq(entries[0].message, "warn-default")
  assert_true(entries[0].annotations.contains(("req", "r1")))
  assert_true(entries[0].annotations.contains(("env", "prod")))
  assert_true(entries[0].annotations.contains(("op", "35ms")))
  assert_true(entries[0].annotations.contains(("extra", "1")))
  assert_eq(entries[1].level, @Observe.LogLevel::Fatal)
  assert_eq(entries[1].message, "fatal-msg")

  // Span annotations, span links, annotate_current_span, make_span, make_span_scoped, with_span_scoped
  assert_false(base_env.annotate_current_span("k", "v"))
  let root_span = base_env.make_span("root", attributes=[("init", "yes")][:])
  let link : @Observe.SpanLink = {
    trace_id: root_span.trace_id(),
    span_id: root_span.span_id(),
    attributes: [],
  }
  let linked_env = base_env
    .annotate_spans([("service", "payments")][:])
    .link_spans([link][:])
  assert_eq(linked_env.span_annotations(), [("service", "payments")])
  assert_eq(linked_env.span_links().length(), 1)
  root_span.end()

  let scope = @Async.AsyncScope::new()
  let scoped_span_env = match linked_env.with_span_scoped(scope, "scoped-op") {
    Ok(e) => e
    Err(msg) => fail("unexpected with_span_scoped err: \{msg}")
  }
  assert_true(scoped_span_env.annotate_current_span("step", "one"))
  match scoped_span_env.make_span_scoped(scope, "child-op") {
    Ok(_) => ()
    Err(msg) => fail("unexpected make_span_scoped err: \{msg}")
  }
  let close_errs = scope.close_sequential(
    @Concurrent.ExitStatus::Succeeded,
    1000,
  )
  assert_eq(close_errs.length(), 0)
  assert_true(scope.is_closed())
  // Closed scope rejects new scoped spans
  assert_true(linked_env.make_span_scoped(scope, "late") is Err(_))
  assert_true(linked_env.with_span_scoped(scope, "late2") is Err(_))

  // Tracer disabled: body runs, span does NOT land in base_env.tracer()
  let completed_before = base_env.tracer().completed_spans().length()
  assert_true(completed_before >= 3)
  let disabled_env = base_env.with_tracer_enabled(false)
  assert_false(disabled_env.get(@Async.tracer_enabled))
  let disabled_out : @Concurrent.Outcome[Int32, String] = disabled_env.in_span(
    "invisible",
    (_e, _s) => @Concurrent.Outcome::Success(7),
  )
  assert_eq(disabled_out, @Concurrent.Outcome::Success(7))
  assert_eq(base_env.tracer().completed_spans().length(), completed_before)

  // All Env::with_* modifiers & getters preserve immutability
  let alt_tc = @Concurrent.TestClock::new(start_ms=9000L)
  let alt_clock = @Async.AsyncClock::from_test_clock(alt_tc)
  let (alt_logger, _) = @Observe.Logger::in_memory(clock=alt_clock.as_clock())
  let alt_tracer = @Observe.Tracer::new(clock=alt_clock.as_clock())
  let alt_console = @Concurrent.TestConsole::make()
  let reported : Ref[Int32] = { val: 0, }
  let alt_reporter = @Concurrent.ErrorReporter::make((_, _) => {
    reported.val = reported.val + 1
  })
  let custom_env = base_env
    .with_clock(alt_clock)
    .with_logger(alt_logger)
    .with_tracer(alt_tracer)
    .with_console(alt_console.as_console())
    .with_random(@Concurrent.Random::seeded(123UL))
    .with_error_reporter(alt_reporter)
    .with_span(root_span)
  assert_eq(custom_env.now_ms(), 9000L)
  assert_eq(base_env.now_ms(), 5035L)
  custom_env.logger().info("alt-log")
  custom_env
  .error_reporter()
  .report_cause_with(@Concurrent.Cause::fail("err"), s => s)
  assert_eq(reported.val, 1)
  assert_true(custom_env.current_span() is Some(_))
}

///|
async test "uninterruptible, interruptible, uninterruptible_mask + Restore, disconnect, and exit/error hooks" {
  // 1. Task::uninterruptible completes despite outer cancellation
  let completed_unint : Ref[Bool] = { val: false, }
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let fib = @Async.Task::make(async fn() -> @Concurrent.Exit[Int32, String] noraise {
        ignore(started.succeed(()))
        ignore(gate.wait())
        completed_unint.val = true
        ExitSuccess(42)
      })
      .uninterruptible()
      .fork_child(group)
    ignore(started.wait())
    fib.interrupt_fork()
    @async.pause()
    assert_false(fib.is_done())
    ignore(gate.succeed(()))
    let ex = fib.join()
    assert_true(completed_unint.val)
    assert_eq(ex, @Concurrent.Exit::succeed(42))
  })

  // 2. Task::interruptible cancels promptly when interrupted
  let int_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let fib = @Async.Task::make(async fn() -> @Concurrent.Exit[Int32, String] noraise {
        ignore(int_started.succeed(()))
        let forever_d : @Async.Deferred[Int32, String] = @Async.Deferred::new()
        forever_d.wait()
      })
      .interruptible()
      .fork_child(group)
    ignore(int_started.wait())
    let ex = fib.interrupt()
    assert_true(exit_is_interrupted(ex))
  })

  // 3. uninterruptible_mask + Restore::run / Restore::task:
  //    acquire uninterruptibly -> restored region cancelled -> cleanup still completes uninterruptibly
  let events : Array[String] = []
  let in_restored : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let cleanup_entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let release_cleanup : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let restore_flags : Array[Bool] = []
  @async.with_task_group(group => {
    let mask_task : @Async.Task[String, String] = @Async.Task::uninterruptible_mask(restore => {
        @Async.Task::make(async fn() -> @Concurrent.Exit[String, String] noraise {
          events.push("acquire")
          restore_flags.push(restore.is_interrupted())
          let inner : @Async.Task[String, String] = restore.task(
            @Async.Task::make(async fn() -> @Concurrent.Exit[String, String] noraise {
              events.push("enter-restored")
              ignore(in_restored.succeed(()))
              let blocker : @Async.Deferred[String, String] = @Async.Deferred::new()
              blocker.wait()
            }),
          )
          let inner_exit = inner.run()
          restore_flags.push(exit_is_interrupted(inner_exit))
          restore_flags.push(restore.is_interrupted())
          // Subsequent restore.run sees already-interrupted immediately
          let skipped : @Concurrent.Exit[Int32, String] = restore.run(() => {
            events.push("should-not-run")
            ExitSuccess(1)
          })
          restore_flags.push(exit_is_interrupted(skipped))
          // Uninterruptible cleanup still awaits release_cleanup
          events.push("cleanup-start")
          ignore(cleanup_entered.succeed(()))
          ignore(release_cleanup.wait())
          events.push("cleanup-done")
          ExitSuccess("cleaned")
        })
      },
    )
    let fib = mask_task.fork_child(group)
    ignore(in_restored.wait())
    fib.interrupt_fork()
    ignore(cleanup_entered.wait())
    assert_true(events.contains("cleanup-start"))
    assert_false(fib.is_done())
    ignore(release_cleanup.succeed(()))
    let ex = fib.join()
    assert_eq(ex, @Concurrent.Exit::succeed("cleaned"))
  })
  assert_eq(restore_flags, [false, true, true, true])
  assert_eq(events, [
    "acquire", "enter-restored", "cleanup-start", "cleanup-done",
  ])

  // 4. Nested uninterruptible_mask inside outer uninterruptible region does NOT weaken outer mask
  let nested_done : Ref[Bool] = { val: false, }
  let nested_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let nested_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let fib : @Async.Fiber[Int32, String] = @Async.Fiber::fork(group, () => {
      @Async.uninterruptible_mask(_outer_restore => {
        @Async.uninterruptible_mask(inner_restore => {
          inner_restore.run(() => {
            ignore(nested_started.succeed(()))
            ignore(nested_gate.wait())
            nested_done.val = true
            ExitSuccess(99)
          })
        })
      })
    })
    ignore(nested_started.wait())
    fib.interrupt_fork()
    @async.pause()
    assert_false(nested_done.val)
    ignore(nested_gate.succeed(()))
    assert_eq(fib.join(), @Concurrent.Exit::succeed(99))
    assert_true(nested_done.val)
  })

  // 5. Concurrent restore.run regions inside one mask BOTH cancel on outer cancel
  let c1_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let c2_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let c1_interrupted : Ref[Bool] = { val: false, }
  let c2_interrupted : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let fib : @Async.Fiber[Unit, String] = @Async.Fiber::fork(group, () => {
      @Async.uninterruptible_mask(restore => {
        @async.with_task_group(inner => {
          inner.spawn_bg(() => {
            let ex : @Concurrent.Exit[Unit, String] = restore.run(() => {
              ignore(c1_started.succeed(()))
              let d : @Async.Deferred[Unit, String] = @Async.Deferred::new()
              d.wait()
            })
            c1_interrupted.val = exit_is_interrupted(ex)
          })
          inner.spawn_bg(() => {
            let ex : @Concurrent.Exit[Unit, String] = restore.run(() => {
              ignore(c2_started.succeed(()))
              let d : @Async.Deferred[Unit, String] = @Async.Deferred::new()
              d.wait()
            })
            c2_interrupted.val = exit_is_interrupted(ex)
          })
        }) catch {
          _ => ()
        }
        ExitSuccess(())
      })
    })
    ignore(c1_started.wait())
    ignore(c2_started.wait())
    let ex = fib.interrupt()
    assert_eq(ex, @Concurrent.Exit::succeed(()))
    assert_true(c1_interrupted.val)
    assert_true(c2_interrupted.val)
  })

  // 6. Task::disconnect returns immediately to cancelled caller while background cleanup finishes
  let bg_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let bg_cleanup_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let bg_cleanup_done : Ref[Bool] = { val: false, }
  @async.with_task_group(outer => {
    let caller = @Async.Task::make(async fn() -> @Concurrent.Exit[Int32, String] noraise {
        ignore(bg_started.succeed(()))
        let d : @Async.Deferred[Int32, String] = @Async.Deferred::new()
        d.wait()
      })
      .ensuring(_ => {
        ignore(bg_cleanup_gate.wait())
        bg_cleanup_done.val = true
      })
      .disconnect(outer)
      .fork_child(outer)
    ignore(bg_started.wait())
    let caller_exit = caller.interrupt()
    assert_true(exit_is_interrupted(caller_exit))
    // Caller returned BEFORE background cleanup finished!
    assert_false(bg_cleanup_done.val)
    ignore(bg_cleanup_gate.succeed(()))
  })
  // Group awaited background task teardown before exiting
  assert_true(bg_cleanup_done.val)

  // 7. on_error, on_error_if, on_exit_if, with_error_reporting
  let hook_log : Array[String] = []
  let ok_task : @Async.Task[Int32, String] = @Async.Task::succeed(5)
    .on_error(_ => hook_log.push("err-should-not-run"))
    .on_exit_if(ex => ex.is_success(), _ => hook_log.push("exit-ok"))
  assert_eq(ok_task.run(), @Concurrent.Exit::succeed(5))

  let fail_task : @Async.Task[Int32, String] = @Async.Task::fail("boom")
    .on_error(_ => hook_log.push("on-error"))
    .on_error_if(c => c.find_fail() == Some("boom"), _ => {
      hook_log.push("on-error-if-match")
    })
    .on_error_if(c => c.find_fail() == Some("other"), _ => {
      hook_log.push("on-error-if-skip")
    })
    .on_exit_if(ex => ex.is_failure(), _ => hook_log.push("exit-fail"))
  assert_true(fail_task.run().is_failure())
  assert_eq(hook_log, ["exit-ok", "on-error", "on-error-if-match", "exit-fail"])

  let reports : Array[String] = []
  let reporter = @Concurrent.ErrorReporter::make((_, msg) => reports.push(msg))
  ignore(
    (@Async.Task::fail("e1") : @Async.Task[Int32, String])
    .with_error_reporting(reporter, s => s)
    .run(),
  )
  ignore(
    (@Async.Task::fail("e2") : @Async.Task[Int32, String])
    .with_error_reporting(reporter, s => s, defects_only=true)
    .run(),
  )
  ignore(
    (
      @Async.Task::die({ message: "d1", location: "test", }) :
      @Async.Task[Int32, String])
    .with_error_reporting(reporter, s => s, defects_only=true)
    .run(),
  )
  ignore(
    (
      @Async.Task::interrupt(UserRequested("cancel")) :
      @Async.Task[Int32, String])
    .with_error_reporting(reporter, s => s)
    .run(),
  )
  assert_eq(reports.length(), 2)
  assert_true(reports[0].contains("e1"))
  assert_true(reports[1].contains("d1"))
}

///|
async test "Task error, match, option, filter_map, collection, and timeout_or_else combinators" {
  // Lazy fail_sync / fail_cause_sync / fail_cause
  let lazy_count : Ref[Int32] = { val: 0, }
  let fs : @Async.Task[Int32, String] = @Async.Task::fail_sync(() => {
    lazy_count.val = lazy_count.val + 1
    "err-\{lazy_count.val}"
  })
  assert_eq(lazy_count.val, 0)
  assert_eq(exit_fail(fs.run()), Some("err-1"))
  assert_eq(exit_fail(fs.run()), Some("err-2"))

  let fcs : @Async.Task[Int32, String] = @Async.Task::fail_cause_sync(() => {
    @Concurrent.Cause::fail("cause-sync")
  })
  assert_eq(exit_fail(fcs.run()), Some("cause-sync"))
  assert_eq(
    exit_fail(
      (
        @Async.Task::fail_cause(@Concurrent.Cause::fail("fc")) :
        @Async.Task[Int32, String]).run(),
    ),
    Some("fc"),
  )

  // Option & Result constructors / combinators
  assert_eq(
    (@Async.Task::from_result(Ok(10)) : @Async.Task[Int32, String]).run(),
    @Concurrent.Exit::succeed(10),
  )
  assert_eq(
    exit_fail(
      (@Async.Task::from_result(Err("bad")) : @Async.Task[Int32, String]).run(),
    ),
    Some("bad"),
  )
  assert_eq(
    @Async.Task::from_option(Some(3)).run(),
    @Concurrent.Exit::succeed(3),
  )
  assert_eq(
    (
      @Async.Task::from_option((None : Int32?)).catch_no_such_element() :
      @Async.Task[Int32?, String]).run(),
    @Concurrent.Exit::succeed(None),
  )
  assert_eq(
    (
      @Async.Task::from_option(Some(8)).catch_no_such_element() :
      @Async.Task[Int32?, String]).run(),
    @Concurrent.Exit::succeed(Some(8)),
  )
  assert_eq(
    (@Async.Task::succeed_some(5) : @Async.Task[Int32?, String]).run(),
    @Concurrent.Exit::succeed(Some(5)),
  )
  assert_eq(
    (@Async.Task::succeed_none() : @Async.Task[Int32?, String]).run(),
    @Concurrent.Exit::succeed(None),
  )
  assert_eq(
    (@Async.Task::succeed(6) : @Async.Task[Int32, String]).as_some().run(),
    @Concurrent.Exit::succeed(Some(6)),
  )
  assert_eq(
    @Async.Task::transpose_option((None : @Async.Task[Int32, String]?)).run(),
    @Concurrent.Exit::succeed(None),
  )
  assert_eq(
    @Async.Task::transpose_option(
      Some((@Async.Task::succeed(11) : @Async.Task[Int32, String])),
    ).run(),
    @Concurrent.Exit::succeed(Some(11)),
  )

  // catch_cause, catch_cause_if, catch_defect, catch_if, or_die, or_die_with, or_else_succeed
  let die_task : @Async.Task[Int32, String] = @Async.Task::die({
    message: "kaboom",
    location: "test",
  })
  assert_eq(
    (
      die_task.catch_cause(_ => @Async.Task::succeed(1)) :
      @Async.Task[Int32, Unit]).run(),
    @Concurrent.Exit::succeed(1),
  )
  assert_eq(
    die_task
    .catch_cause_if(c => c.find_die() is Some(_), _ => @Async.Task::succeed(2))
    .run(),
    @Concurrent.Exit::succeed(2),
  )
  assert_true(
    die_task
    .catch_cause_if(c => c.find_fail() is Some(_), _ => @Async.Task::succeed(2))
    .run()
    .is_failure(),
  )
  assert_eq(
    die_task.catch_defect(d => @Async.Task::succeed(d.message.length())).run(),
    @Concurrent.Exit::succeed(6),
  )
  assert_eq(
    (@Async.Task::fail("retryable") : @Async.Task[Int32, String])
    .catch_if(e => e == "retryable", _ => @Async.Task::succeed(7))
    .run(),
    @Concurrent.Exit::succeed(7),
  )
  assert_eq(
    exit_fail(
      (@Async.Task::fail("fatal") : @Async.Task[Int32, String])
      .catch_if(e => e == "retryable", _ => @Async.Task::succeed(7))
      .run(),
    ),
    Some("fatal"),
  )
  let od : @Concurrent.Exit[Int32, Unit] = (
      @Async.Task::fail("oops") : @Async.Task[Int32, String])
    .or_die()
    .run()
  assert_true(od.cause_option().unwrap().find_die() is Some(_))
  let odw : @Concurrent.Exit[Int32, Unit] = (
      @Async.Task::fail("oops2") : @Async.Task[Int32, String])
    .or_die_with(e => { message: "wrapped:\{e}", location: "custom", })
    .run()
  assert_eq(
    odw.cause_option().unwrap().find_die().unwrap().message,
    "wrapped:oops2",
  )
  assert_eq(
    (
      (@Async.Task::fail("x") : @Async.Task[Int32, String]).or_else_succeed(() => {
        99
      }) : @Async.Task[Int32, Unit]).run(),
    @Concurrent.Exit::succeed(99),
  )

  // map_both, match_, match_cause, match_async, match_cause_async, is_success, is_failure, exit, ignore, ignore_cause
  assert_eq(
    (@Async.Task::succeed(3) : @Async.Task[Int32, String])
    .map_both(on_failure=e => e.length(), on_success=v => v * 10)
    .run(),
    @Concurrent.Exit::succeed(30),
  )
  assert_eq(
    exit_fail(
      (@Async.Task::fail("abcd") : @Async.Task[Int32, String])
      .map_both(on_failure=e => e.length(), on_success=v => v * 10)
      .run(),
    ),
    Some(4),
  )
  assert_eq(
    (
      (@Async.Task::fail("err") : @Async.Task[Int32, String]).match_(
        on_failure=e => "F:\{e}",
        on_success=v => "S:\{v}",
      ) : @Async.Task[String, Unit]).run(),
    @Concurrent.Exit::succeed("F:err"),
  )
  assert_eq(
    (
      die_task.match_cause(
        on_failure=c => if c.find_die() is Some(_) { "DIED" } else { "OTHER" },
        on_success=_ => "OK",
      ) : @Async.Task[String, Unit]).run(),
    @Concurrent.Exit::succeed("DIED"),
  )
  assert_eq(
    (
      (@Async.Task::succeed(4) : @Async.Task[Int32, String]).match_async(
        on_failure=_ => @Async.Task::succeed("no"),
        on_success=v => @Async.Task::succeed("yes:\{v}"),
      ) : @Async.Task[String, Unit]).run(),
    @Concurrent.Exit::succeed("yes:4"),
  )
  assert_eq(
    (
      die_task.match_cause_async(
        on_failure=_ => @Async.Task::succeed("recovered-cause"),
        on_success=_ => @Async.Task::succeed("ok"),
      ) : @Async.Task[String, Unit]).run(),
    @Concurrent.Exit::succeed("recovered-cause"),
  )
  assert_eq(
    (
      (@Async.Task::succeed(1) : @Async.Task[Int32, String]).is_success() :
      @Async.Task[Bool, Unit]).run(),
    @Concurrent.Exit::succeed(true),
  )
  assert_eq(
    (
      (@Async.Task::fail("e") : @Async.Task[Int32, String]).is_failure() :
      @Async.Task[Bool, Unit]).run(),
    @Concurrent.Exit::succeed(true),
  )
  assert_eq(
    (
      (@Async.Task::succeed(1) : @Async.Task[Int32, String]).is_failure() :
      @Async.Task[Bool, Unit]).run(),
    @Concurrent.Exit::succeed(false),
  )
  let exited : @Concurrent.Exit[@Concurrent.Exit[Int32, String], Unit] = (
      @Async.Task::fail("e") : @Async.Task[Int32, String])
    .exit()
    .run()
  assert_true(exited.is_success())
  assert_eq(
    (
      (@Async.Task::fail("e") : @Async.Task[Int32, String]).ignore() :
      @Async.Task[Unit, Unit]).run(),
    @Concurrent.Exit::succeed(()),
  )
  assert_true((die_task.ignore() : @Async.Task[Unit, Unit]).run().is_failure())
  assert_eq(
    (die_task.ignore_cause() : @Async.Task[Unit, Unit]).run(),
    @Concurrent.Exit::succeed(()),
  )

  // eventually retries typed failures until success, stops on defect
  let attempts : Ref[Int32] = { val: 0, }
  let ev_task : @Async.Task[Int32, Unit] = @Async.Task::suspend(() => {
    attempts.val = attempts.val + 1
    if attempts.val < 3 {
      @Async.Task::fail("not-yet")
    } else {
      @Async.Task::succeed(attempts.val)
    }
  }).eventually()
  assert_eq(ev_task.run(), @Concurrent.Exit::succeed(3))
  assert_true(
    (die_task.eventually() : @Async.Task[Int32, Unit]).run().is_failure(),
  )

  // tap, tap_defect, tap_cause_if, as_, as_void, zip, zip_with, when, filter_or_*, filter_map_or_*, flatten, flat_map, yield_now
  let tapped : Array[String] = []
  assert_eq(
    (@Async.Task::succeed(5) : @Async.Task[Int32, String])
    .tap(v => tapped.push("val:\{v}"))
    .flat_map(v => @Async.Task::succeed(v + 1))
    .as_("replaced")
    .run(),
    @Concurrent.Exit::succeed("replaced"),
  )
  ignore(
    die_task
    .tap_defect(d => tapped.push("def:\{d.message}"))
    .tap_cause_if(c => c.find_die() is Some(_), _ => tapped.push("cause-if"))
    .run(),
  )
  assert_eq(tapped, ["val:5", "def:kaboom", "cause-if"])
  assert_eq(
    (@Async.Task::succeed(1) : @Async.Task[Int32, String]).as_void().run(),
    @Concurrent.Exit::succeed(()),
  )
  assert_eq(
    (@Async.Task::succeed(2) : @Async.Task[Int32, String])
    .zip(@Async.Task::succeed(3))
    .run(),
    @Concurrent.Exit::succeed((2, 3)),
  )
  assert_eq(
    (@Async.Task::succeed(2) : @Async.Task[Int32, String])
    .zip_with(@Async.Task::succeed(3), (a, b) => a + b, concurrent=true)
    .run(),
    @Concurrent.Exit::succeed(5),
  )
  assert_eq(
    (@Async.Task::succeed(10) : @Async.Task[Int32, String])
    .when(() => false)
    .run(),
    @Concurrent.Exit::succeed(None),
  )
  assert_eq(
    (@Async.Task::succeed(10) : @Async.Task[Int32, String])
    .when(() => true)
    .run(),
    @Concurrent.Exit::succeed(Some(10)),
  )
  assert_eq(
    exit_fail(
      (@Async.Task::succeed(10) : @Async.Task[Int32, String])
      .filter_or_fail(v => v > 20, v => "too-small:\{v}")
      .run(),
    ),
    Some("too-small:10"),
  )
  assert_eq(
    (@Async.Task::succeed(10) : @Async.Task[Int32, String])
    .filter_or_else(v => v > 20, v => @Async.Task::succeed(v * 2))
    .run(),
    @Concurrent.Exit::succeed(20),
  )
  assert_eq(
    (@Async.Task::succeed(10) : @Async.Task[Int32, String])
    .filter_map_or_fail(v => if v > 5 { Some("ok:\{v}") } else { None }, _ => {
      "nope"
    })
    .run(),
    @Concurrent.Exit::succeed("ok:10"),
  )
  assert_eq(
    (@Async.Task::succeed(3) : @Async.Task[Int32, String])
    .filter_map_or_else(v => if v > 5 { Some(v) } else { None }, v => {
      @Async.Task::succeed(v + 100)
    })
    .run(),
    @Concurrent.Exit::succeed(103),
  )
  assert_eq(
    (
      @Async.Task::succeed(
        (@Async.Task::succeed(77) : @Async.Task[Int32, String]),
      ) : @Async.Task[@Async.Task[Int32, String], String])
    .flatten()
    .run(),
    @Concurrent.Exit::succeed(77),
  )
  assert_true(@Async.yield_now())
  assert_eq(
    (@Async.Task::yield_now() : @Async.Task[Unit, String]).run(),
    @Concurrent.Exit::succeed(()),
  )

  // Collection helpers: first_success_of, all_discard, all_result, for_each_discard, partition, validate, filter, filter_map*, find_first*, reduce
  assert_eq(
    @Async.Task::first_success_of(
      [
        @Async.Task::fail("e1"),
        @Async.Task::succeed(42),
        @Async.Task::fail("e3"),
      ][:],
    ).run(),
    @Concurrent.Exit::succeed(42),
  )
  assert_true(
    @Async.Task::first_success_of(
      ([][:] : ArrayView[@Async.Task[Int32, String]]),
    )
    .run()
    .is_failure(),
  )
  let disc_sum : Ref[Int32] = { val: 0, }
  assert_eq(
    (
      @Async.Task::all_discard(
        [
          @Async.Task::sync(() => disc_sum.val = disc_sum.val + 1),
          @Async.Task::sync(() => disc_sum.val = disc_sum.val + 2),
        ][:],
        concurrency=Sequential_,
      ) : @Async.Task[Unit, String]).run(),
    @Concurrent.Exit::succeed(()),
  )
  assert_eq(disc_sum.val, 3)
  assert_eq(
    (
      @Async.Task::all_result(
        [
          @Async.Task::succeed(1),
          @Async.Task::fail("bad"),
          @Async.Task::succeed(3),
        ][:],
      ) : @Async.Task[Array[Result[Int32, String]], Unit]).run(),
    @Concurrent.Exit::succeed([Ok(1), Err("bad"), Ok(3)]),
  )
  let fe_sum : Ref[Int32] = { val: 0, }
  assert_eq(
    (
      @Async.Task::for_each_discard(
        [1, 2, 3][:],
        (x, _) => @Async.Task::sync(() => fe_sum.val = fe_sum.val + x),
        concurrency=Bounded(2),
      ) : @Async.Task[Unit, String]).run(),
    @Concurrent.Exit::succeed(()),
  )
  assert_eq(fe_sum.val, 6)
  assert_eq(
    (
      @Async.Task::partition([1, 2, 3, 4][:], (x, _) => {
        if x % 2 == 0 {
          @Async.Task::succeed(x * 10)
        } else {
          @Async.Task::fail("odd:\{x}")
        }
      }) : @Async.Task[(Array[Int32], Array[String]), Unit]).run(),
    @Concurrent.Exit::succeed(([20, 40], ["odd:1", "odd:3"])),
  )
  assert_eq(
    exit_fail(
      @Async.Task::validate([1, 2, 3][:], (x, _) => {
        if x == 2 {
          @Async.Task::succeed(20)
        } else {
          @Async.Task::fail("bad:\{x}")
        }
      }).run(),
    ),
    Some(["bad:1", "bad:3"]),
  )
  assert_eq(
    (
      @Async.Task::filter([1, 2, 3, 4][:], (x, _) => {
        @Async.Task::succeed(x % 2 == 0)
      }) : @Async.Task[Array[Int32], String]).run(),
    @Concurrent.Exit::succeed([2, 4]),
  )
  assert_eq(
    (
      @Async.Task::filter(
        [1, 2, 3, 4][:],
        (x, _) => @Async.Task::succeed(x % 2 == 0),
        negate=true,
      ) : @Async.Task[Array[Int32], String]).run(),
    @Concurrent.Exit::succeed([1, 3]),
  )
  assert_eq(
    (
      @Async.Task::filter_map([1, 2, 3, 4][:], (x, _) => {
        if x % 2 == 0 {
          Some(x * 10)
        } else {
          None
        }
      }) : @Async.Task[Array[Int32], String]).run(),
    @Concurrent.Exit::succeed([20, 40]),
  )
  assert_eq(
    (
      @Async.Task::filter_map_async(
        [1, 2, 3, 4][:],
        (x, _) => @Async.Task::succeed(if x > 2 { Some(x + 1) } else { None }),
        concurrency=Bounded(2),
      ) : @Async.Task[Array[Int32], String]).run(),
    @Concurrent.Exit::succeed([4, 5]),
  )
  let checked_indices : Array[Int32] = []
  assert_eq(
    (
      @Async.Task::find_first([10, 20, 30][:], (x, i) => {
        @Async.Task::sync(() => {
          checked_indices.push(i)
          x == 20
        })
      }) : @Async.Task[Int32?, String]).run(),
    @Concurrent.Exit::succeed(Some(20)),
  )
  assert_eq(checked_indices, [0, 1])
  assert_eq(
    (
      @Async.Task::find_first_filter([1, 2, 3][:], (x, _) => {
        @Async.Task::succeed(if x == 2 { Some("two") } else { None })
      }) : @Async.Task[String?, String]).run(),
    @Concurrent.Exit::succeed(Some("two")),
  )
  assert_eq(
    (
      @Async.Task::reduce([1, 2, 3, 4][:], 0, (acc, x, _) => {
        @Async.Task::succeed(acc + x)
      }) : @Async.Task[Int32, String]).run(),
    @Concurrent.Exit::succeed(10),
  )

  // Task::timeout_or_else & Task::with_span with deterministic TestClock
  let tc = @Concurrent.TestClock::new(start_ms=100L)
  let (env, _, _) = @Async.Env::test_env(tc)
  let clock = env.clock()
  let fast = (@Async.Task::succeed(1) : @Async.Task[Int32, String])
    .timeout_or_else(50, () => @Async.Task::succeed(999), clock~)
    .with_span(env, "fast-op")
  assert_eq(fast.run(), @Concurrent.Exit::succeed(1))
  assert_eq(env.tracer().completed_spans().length(), 1)

  let slow_res : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let slow = @Async.Task::sleep(1000, clock~)
        .as_(1)
        .timeout_or_else(50, () => @Async.Task::succeed(999), clock~)
      slow_res.val = Some(slow.run())
    })
    while tc.pending_count() < 2 {
      @async.pause()
    }
    ignore(tc.adjust(60L))
  })
  assert_eq(slow_res.val, Some(@Concurrent.Exit::succeed(999)))
}

///|
async test "Task::cached, cached_with_ttl, cached_invalidate_with_ttl, and Task::once with deterministic TestClock" {
  // 1. Task::cached: singleflight deduplication + caches typed failure + NEVER caches interruption
  let runs : Ref[Int32] = { val: 0, }
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let cached_ok = @Async.Task::make(async fn() -> @Concurrent.Exit[
    Int32,
    String,
  ] noraise {
    runs.val = runs.val + 1
    let n = runs.val
    ignore(gate.wait())
    ExitSuccess(n * 10)
  }).cached()

  let r1 : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  let r2 : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => r1.val = Some(cached_ok.run()))
    group.spawn_bg(() => r2.val = Some(cached_ok.run()))
    @async.pause()
    ignore(gate.succeed(()))
  })
  assert_eq(runs.val, 1)
  assert_eq(r1.val, Some(@Concurrent.Exit::succeed(10)))
  assert_eq(r2.val, Some(@Concurrent.Exit::succeed(10)))
  assert_eq(cached_ok.run(), @Concurrent.Exit::succeed(10))
  assert_eq(runs.val, 1)

  // Interrupted run is NEVER cached
  let int_runs : Ref[Int32] = { val: 0, }
  let cached_int : @Async.Task[Int32, String] = @Async.Task::suspend(() => {
    int_runs.val = int_runs.val + 1
    if int_runs.val == 1 {
      @Async.Task::interrupt(UserRequested("transient-int"))
    } else {
      @Async.Task::succeed(77)
    }
  }).cached()
  assert_true(exit_is_interrupted(cached_int.run()))
  assert_eq(cached_int.run(), @Concurrent.Exit::succeed(77))
  assert_eq(cached_int.run(), @Concurrent.Exit::succeed(77))
  assert_eq(int_runs.val, 2)

  // 2. cached_with_ttl with TestClock
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let ttl_runs : Ref[Int32] = { val: 0, }
  let cached_ttl : @Async.Task[Int32, String] = @Async.Task::sync(() => {
    ttl_runs.val = ttl_runs.val + 1
    ttl_runs.val
  }).cached_with_ttl(100, clock~)
  assert_eq(cached_ttl.run(), @Concurrent.Exit::succeed(1))
  ignore(tc.adjust(50L))
  assert_eq(cached_ttl.run(), @Concurrent.Exit::succeed(1))
  ignore(tc.adjust(50L))
  assert_eq(cached_ttl.run(), @Concurrent.Exit::succeed(2))
  assert_eq(ttl_runs.val, 2)

  // 3. cached_invalidate_with_ttl: manual invalidate + in-flight invalidation race does NOT publish stale value
  let inv_runs : Ref[Int32] = { val: 0, }
  let first_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let first_entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let (cached_inv, invalidate) = @Async.Task::make(async fn() -> @Concurrent.Exit[
    Int32,
    String,
  ] noraise {
    inv_runs.val = inv_runs.val + 1
    let id = inv_runs.val
    if id == 1 {
      ignore(first_entered.succeed(()))
      ignore(first_gate.wait())
    }
    ExitSuccess(id * 100)
  }).cached_invalidate_with_ttl(500, clock~)

  let stale_res : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => stale_res.val = Some(cached_inv.run()))
    ignore(first_entered.wait())
    // Invalidate while run #1 is still in flight
    invalidate()
    // Run #2 starts fresh immediately and caches 200
    assert_eq(cached_inv.run(), @Concurrent.Exit::succeed(200))
    // Now finish run #1; it MUST NOT overwrite cached 200 with stale 100
    ignore(first_gate.succeed(()))
  })
  assert_eq(stale_res.val, Some(@Concurrent.Exit::succeed(100)))
  assert_eq(cached_inv.run(), @Concurrent.Exit::succeed(200))
  invalidate()
  assert_eq(cached_inv.run(), @Concurrent.Exit::succeed(300))

  // 4. Task::once: executes at most once across sequential & concurrent callers; cancelled run retries
  let once_runs : Ref[Int32] = { val: 0, }
  let once_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let once_task : @Async.Task[Unit, String] = @Async.Task::make(async fn() -> @Concurrent.Exit[
    Int32,
    String,
  ] noraise {
    once_runs.val = once_runs.val + 1
    ignore(once_gate.wait())
    ExitSuccess(1)
  }).once()
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      assert_eq(once_task.run(), @Concurrent.Exit::succeed(()))
    })
    group.spawn_bg(() => {
      assert_eq(once_task.run(), @Concurrent.Exit::succeed(()))
    })
    @async.pause()
    ignore(once_gate.succeed(()))
  })
  assert_eq(once_task.run(), @Concurrent.Exit::succeed(()))
  assert_eq(once_runs.val, 1)
}

///|
async test "Fiber, FiberHandle, FiberMap, and FiberSet parity additions and untested methods" {
  // Fiber::id, join, await_all, join_all, interrupt_as, interrupt_all_as, interrupt_fork, run_in, fork_scoped, fork_detach
  @async.with_task_group(group => {
    let f1 = (@Async.Task::succeed(10) : @Async.Task[Int32, String]).fork_child(
      group,
    )
    let f2 = (@Async.Task::succeed(20) : @Async.Task[Int32, String]).fork_child(
      group,
    )
    assert_true(f2.id() > f1.id())
    assert_eq(f1.join(), @Concurrent.Exit::succeed(10))
    let all_exits = @Async.Fiber::await_all([f1, f2][:])
    assert_eq(all_exits, [
      @Concurrent.Exit::succeed(10),
      @Concurrent.Exit::succeed(20),
    ])
    assert_eq(
      @Async.Fiber::join_all([f1, f2][:]),
      @Concurrent.Exit::succeed([10, 20]),
    )

    let f_fail = (@Async.Task::fail("boom") : @Async.Task[Int32, String]).fork_child(
      group,
    )
    assert_eq(exit_fail(@Async.Fiber::join_all([f1, f_fail][:])), Some("boom"))

    // interrupt_as & interrupt_all_as preserve custom CancelReason
    let b1 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    let b2 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    let b3 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    let fi1 = @Async.Fiber::fork(group, () => b1.wait())
    let fi2 = @Async.Fiber::fork(group, () => b2.wait())
    let fi3 = @Async.Fiber::fork(group, () => b3.wait())
    @async.pause()
    let ex1 = fi1.interrupt_as(@Concurrent.CancelReason::TimedOut(50L))
    assert_eq(
      ex1.cause_option().unwrap().find_interrupt(),
      Some(@Concurrent.CancelReason::TimedOut(50L)),
    )
    let exs = @Async.Fiber::interrupt_all_as(
      [fi2, fi3][:],
      @Concurrent.CancelReason::Shutdown("stop"),
    )
    assert_eq(
      exs[0].cause_option().unwrap().find_interrupt(),
      Some(@Concurrent.CancelReason::Shutdown("stop")),
    )
    assert_eq(
      exs[1].cause_option().unwrap().find_interrupt(),
      Some(@Concurrent.CancelReason::Shutdown("stop")),
    )

    // Fiber::run_in & Task::fork_scoped bind lifetime to AsyncScope
    let scope = @Async.AsyncScope::new()
    let b4 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    let b5 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    let attached = @Async.Fiber::fork(group, () => b4.wait())
    assert_true(attached.run_in(scope) is Ok(_))
    let scoped_f = match
      @Async.Task::make(() => b5.wait()).fork_scoped(group, scope) {
      Ok(f) => f
      Err(msg) => fail("unexpected fork_scoped err: \{msg}")
    }
    @async.pause()
    assert_eq(
      scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000).length(),
      0,
    )
    assert_true(attached.is_done())
    assert_true(scoped_f.is_done())
    // Already-closed scope rejects run_in and fork_scoped
    let b6 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    let late_f = @Async.Fiber::fork(group, () => b6.wait())
    assert_true(late_f.run_in(scope) is Err(_))
    assert_true(
      (@Async.Task::succeed(1) : @Async.Task[Int32, String]).fork_scoped(
        group, scope,
      )
      is Err(_),
    )

    // Task::fork_detach reports failures to error_reporter
    let daemon_reports : Ref[Int32] = { val: 0, }
    let rep = @Concurrent.ErrorReporter::make((_, _) => {
      daemon_reports.val = daemon_reports.val + 1
    })
    let df = (@Async.Task::fail("daemon-err") : @Async.Task[Int32, String]).fork_detach(
      group,
      error_reporter=rep,
    )
    ignore(df.join())
    assert_eq(daemon_reports.val, 1)
  })

  // FiberHandle::get, set, join (failure + raised defect + interrupt ignored), cancel_and_wait
  @async.with_task_group(group => {
    let handle : @Async.FiberHandle[Int32, String] = @Async.FiberHandle::new()
    assert_true(handle.get() is None)
    let ext = group.spawn(allow_failure=true, () => {
      let d : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
      ignore(d.wait())
      @Concurrent.Outcome::Success(1)
    })
    ignore(handle.set(group, ext))
    assert_true(handle.get() is Some(_))
    @async.pause()
    assert_true(handle.cancel_and_wait())
    assert_eq(handle.in_flight_count(), 0)
    assert_eq(handle.join(), @Concurrent.Outcome::Success(()))

    // Raised exception inside FiberHandle::run surfaces as Defect in join()
    ignore(handle.run(group, () => raise ParityTestBoom("handle-boom")))
    match handle.join() {
      Defect(d) => assert_true(d.message.contains("handle-boom"))
      other => fail("expected Defect from FiberHandle::join, got \{other}")
    }
    // After join consumed the failure, next join succeeds cleanly
    assert_eq(handle.join(), @Concurrent.Outcome::Success(()))
  })

  // FiberMap::get, set, join (fail-fast cancels sibling on failure & defect), remove_and_wait, clear
  @async.with_task_group(group => {
    let fmap : @Async.FiberMap[String, Int32, String] = @Async.FiberMap::new()
    let ext = group.spawn(allow_failure=true, () => {
      let d : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
      ignore(d.wait())
      @Concurrent.Outcome::Success(1)
    })
    ignore(fmap.set(group, "a", ext))
    assert_true(fmap.get("a") is Some(_))
    @async.pause()
    assert_true(fmap.remove_and_wait("a"))
    assert_false(fmap.remove_and_wait("missing"))
    assert_eq(fmap.in_flight_count(), 0)

    let sib_cancelled : Ref[Bool] = { val: false, }
    ignore(
      fmap.run(group, "slow", () => {
        defer (if @async.is_being_cancelled() { sib_cancelled.val = true })
        let d : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
        ignore(d.wait())
        @Concurrent.Outcome::Success(1)
      }),
    )
    ignore(
      fmap.run(group, "fail", () => {
        @async.pause()
        @Concurrent.Outcome::Failure("map-err")
      }),
    )
    assert_eq(fmap.join(), @Concurrent.Outcome::Failure("map-err"))
    assert_true(sib_cancelled.val)
    assert_eq(fmap.in_flight_count(), 0)

    // Raised defect in FiberMap::run surfaces in join(), and clear() resets first_failure
    ignore(fmap.run(group, "boom", () => raise ParityTestBoom("map-boom")))
    match fmap.join() {
      Defect(d) => assert_true(d.message.contains("map-boom"))
      other => fail("expected Defect from FiberMap::join, got \{other}")
    }
    ignore(fmap.run(group, "f2", () => @Concurrent.Outcome::Failure("stale")))
    @async.pause()
    ignore(fmap.clear())
    assert_eq(fmap.join(), @Concurrent.Outcome::Success(()))
  })

  // FiberSet::add, clear, join_all
  @async.with_task_group(group => {
    let fset : @Async.FiberSet[Int32, String] = @Async.FiberSet::new()
    let ext = group.spawn(allow_failure=true, () => {
      let d : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
      ignore(d.wait())
      @Concurrent.Outcome::Success(1)
    })
    ignore(fset.add(group, ext))
    @async.pause()
    assert_eq(fset.clear(), 1)
    assert_true(fset.await_empty())
    assert_eq(fset.join_all(), @Concurrent.Outcome::Success(()))
  })
}

///|
async test "Deferred, Latch, MultiSemaphore, SynchronizedRef, and PubSub parity additions and untested methods" {
  // Deferred::complete, fail, fail_cause, die, sync, fail_sync, fail_cause_sync, die_sync
  let d1 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d1.complete(@Concurrent.Exit::succeed(1)))
  let called : Ref[Int32] = { val: 0, }
  assert_false(
    d1.sync(() => {
      called.val = called.val + 1
      2
    }),
  )
  assert_false(
    d1.fail_sync(() => {
      called.val = called.val + 1
      "e"
    }),
  )
  assert_false(
    d1.fail_cause_sync(() => {
      called.val = called.val + 1
      @Concurrent.Cause::fail("e")
    }),
  )
  assert_false(
    d1.die_sync(() => {
      called.val = called.val + 1
      { message: "m", location: "l", }
    }),
  )
  assert_eq(called.val, 0)

  let d2 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d2.fail("f"))
  assert_eq(exit_fail(d2.wait()), Some("f"))

  let d3 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d3.fail_cause(@Concurrent.Cause::fail("fc")))
  assert_eq(exit_fail(d3.wait()), Some("fc"))

  let d4 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d4.die({ message: "d", location: "t", }))
  assert_eq(d4.wait().cause_option().unwrap().find_die().unwrap().message, "d")

  let d5 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d5.sync(() => 55))
  assert_eq(d5.wait(), @Concurrent.Exit::succeed(55))

  let d6 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d6.fail_sync(() => "fs"))
  assert_eq(exit_fail(d6.wait()), Some("fs"))

  let d7 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d7.fail_cause_sync(() => @Concurrent.Cause::fail("fcs")))
  assert_eq(exit_fail(d7.wait()), Some("fcs"))

  let d8 : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  assert_true(d8.die_sync(() => { message: "ds", location: "t", }))
  assert_eq(d8.wait().cause_option().unwrap().find_die().unwrap().message, "ds")

  // Latch::open
  let latch = @Async.Latch::new()
  assert_false(latch.is_open())
  assert_true(latch.open())
  assert_false(latch.open())
  assert_true(latch.when_open())

  // MultiSemaphore::resize, release_all, with_permits, with_permits_if_available
  let sem = @Async.MultiSemaphore::new(2)
  assert_true(sem.try_acquire(2))
  assert_eq(sem.available_permits(), 0)
  let unavail : @Concurrent.Outcome[Int32?, String] = sem.with_permits_if_available(
    1,
    () => @Concurrent.Outcome::Success(1),
  )
  assert_eq(unavail, @Concurrent.Outcome::Success(None))

  let woke : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      assert_true(sem.acquire(2))
      woke.val = true
    })
    @async.pause()
    assert_false(woke.val)
    // Growing capacity wakes blocked waiter!
    sem.resize(4)
  })
  assert_true(woke.val)
  assert_eq(sem.available_permits(), 0)
  assert_eq(sem.release_all(), 4)
  assert_eq(sem.available_permits(), 4)
  let wp : @Concurrent.Outcome[Int32, String] = sem.with_permits(3, () => {
    assert_eq(sem.available_permits(), 1)
    @Concurrent.Outcome::Success(9)
  })
  assert_eq(wp, @Concurrent.Outcome::Success(9))
  assert_eq(sem.available_permits(), 4)
  let avail : @Concurrent.Outcome[Int32?, String] = sem.with_permits_if_available(
    2,
    () => @Concurrent.Outcome::Success(12),
  )
  assert_eq(avail, @Concurrent.Outcome::Success(Some(12)))
  assert_eq(sem.available_permits(), 4)

  // SynchronizedRef pure & async methods + lock serialization
  let sref = @Async.SynchronizedRef::new(10)
  assert_eq(sref.modify(v => (v + 1, v * 2)), 11)
  assert_eq(sref.get(), 20)
  assert_eq(sref.modify_some("default", _ => None), "default")
  assert_eq(sref.modify_some("default", v => Some(("hit", v + 5))), "hit")
  assert_eq(sref.get(), 25)
  sref.set(30)
  assert_eq(sref.set_and_get(35), 35)
  assert_eq(sref.get_and_set(40), 35)
  sref.update(v => v + 2)
  assert_eq(sref.update_and_get(v => v + 3), 45)
  assert_eq(sref.get_and_update(v => v + 5), 45)
  assert_eq(sref.get(), 50)
  sref.update_some(_ => None)
  sref.update_some(v => Some(v + 1))
  assert_eq(sref.update_some_and_get(v => Some(v + 1)), 52)
  assert_eq(sref.get_and_update_some(v => Some(v + 8)), 52)
  assert_eq(sref.get(), 60)

  let m_out : @Concurrent.Outcome[String, String] = sref.modify_async(v => {
    @Concurrent.Outcome::Success(("was:\{v}", v + 10))
  })
  assert_eq(m_out, @Concurrent.Outcome::Success("was:60"))
  let us_out : @Concurrent.Outcome[Int32, String] = sref.update_some_async(v => {
    @Concurrent.Outcome::Success(Some(v + 5))
  })
  assert_eq(us_out, @Concurrent.Outcome::Success(75))
  let gus_out : @Concurrent.Outcome[Int32, String] = sref.get_and_update_some_async(v => {
      @Concurrent.Outcome::Success(Some(v + 5))
    },
  )
  assert_eq(gus_out, @Concurrent.Outcome::Success(75))
  assert_eq(sref.get(), 80)

  // Verify pure `update` waits for in-flight `modify_async`
  let order : Array[String] = []
  let lock_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let lock_held : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      ignore(
        (
          sref.modify_async(v => {
            ignore(lock_held.succeed(()))
            ignore(lock_gate.wait())
            order.push("async")
            @Concurrent.Outcome::Success(((), v + 1))
          }) : @Concurrent.Outcome[Unit, String]),
      )
    })
    ignore(lock_held.wait())
    group.spawn_bg(() => {
      sref.update(v => {
        order.push("sync")
        v + 10
      })
    })
    @async.pause()
    assert_eq(order, [])
    ignore(lock_gate.succeed(()))
  })
  assert_eq(order, ["async", "sync"])
  assert_eq(sref.get(), 91)

  // PubSub::publish_all & Subscription::try_recv
  let bus : @Async.PubSub[Int32] = @Async.PubSub::new()
  let sub = bus.subscribe()
  assert_eq(sub.try_recv(), None)
  assert_eq(bus.publish_all([1, 2, 3][:]), 3)
  assert_eq(sub.try_recv(), Some(1))
  assert_eq(sub.try_recv(), Some(2))
  assert_eq(sub.try_recv(), Some(3))
  assert_eq(sub.try_recv(), None)
  sub.unsubscribe()
  bus.close()
}

///|
async test "Previously untested existing Async APIs: AsyncScope, AsyncClock, bracket_protected, speculative wave, Rc*, ScopedRef, Supervisor, Concurrency" {
  // AsyncClock::current_time_nanos & sleep_ms with TestClock
  let tc = @Concurrent.TestClock::new(start_ms=250L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  assert_eq(clock.current_time_nanos(), 250000000L)
  let woke_sleep : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    group.spawn_bg(() => woke_sleep.val = clock.sleep_ms(40L))
    while tc.pending_count() < 1 {
      @async.pause()
    }
    ignore(tc.adjust(40L))
  })
  assert_true(woke_sleep.val)

  // AsyncScope::acquire_release, add_finalizer_or_run, close_parallel, late_cleanup_failures, use_
  let log : Array[String] = []
  let scope = @Async.AsyncScope::new()
  let acq : @Concurrent.Outcome[String, String] = scope.acquire_release(
    "res-a",
    () => @Concurrent.Outcome::Success("handle-a"),
    (r, _) => {
      log.push("rel:\{r}")
      Ok(())
    },
  )
  assert_eq(acq, @Concurrent.Outcome::Success("handle-a"))
  assert_true(
    scope.add_finalizer_or_run("fin-b", _ => {
      log.push("fin-b")
      Ok(())
    })
    is Ok(_),
  )
  let par_errs = scope.close_parallel(@Concurrent.ExitStatus::Succeeded, 1000)
  assert_eq(par_errs.length(), 0)
  assert_true(scope.is_closed())
  assert_true(log.contains("rel:handle-a"))
  assert_true(log.contains("fin-b"))
  // Late registration on closed scope executes immediately and records failure
  let late_res = scope.add_finalizer_or_run("late-fail", _ => Err("late-err"))
  assert_true(late_res is Err(_))
  assert_eq(scope.late_cleanup_failures().length(), 1)

  // AsyncScope::use_ closes the scope and attaches cleanup failures
  let scope2 = @Async.AsyncScope::new()
  ignore(scope2.add_finalizer("bad-fin", _ => Err("cleanup-broke")))
  let use_out : @Concurrent.Outcome[Int32, String] = scope2.use_(_ => {
    @Concurrent.Outcome::Success(5)
  })
  assert_true(scope2.is_closed())
  assert_true(use_out is Defect(_))

  // bracket_protected
  let bp_released : Ref[Bool] = { val: false, }
  let bp_out : @Concurrent.Outcome[Int32, String] = @Async.bracket_protected(
    "bp-res",
    1000,
    () => @Concurrent.Outcome::Success(10),
    _ => {
      bp_released.val = true
      Ok(())
    },
    r => @Concurrent.Outcome::Success(r + 5),
  )
  assert_eq(bp_out, @Concurrent.Outcome::Success(15))
  assert_true(bp_released.val)

  // run_speculative_wave: failing/raising task never cancels siblings
  let wave_tasks : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => {
      @async.pause()
      @Concurrent.Outcome::Failure("e1")
    },
    () => {
      @async.pause()
      raise ParityTestBoom("wave-boom")
    },
    () => {
      @async.pause()
      @Concurrent.Outcome::Success(42)
    },
  ]
  let wave_res = @Async.run_speculative_wave(wave_tasks[:])
  assert_eq(wave_res.length(), 3)
  assert_eq(wave_res[0], @Concurrent.Outcome::Failure("e1"))
  assert_true(wave_res[1] is Defect(_))
  assert_eq(wave_res[2], @Concurrent.Outcome::Success(42))

  // AsyncRcRef::from_scoped, AsyncRcMap::from_scoped + invalidate_all
  let rc_released : Ref[Int32] = { val: 0, }
  let rc_ref : @Async.AsyncRcRef[String, String] = @Async.AsyncRcRef::from_scoped(s => {
      ignore(
        s.add_finalizer("rc-ref", _ => {
          rc_released.val = rc_released.val + 1
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success("shared")
    },
  )
  let s_rc = @Async.AsyncScope::new()
  assert_eq(rc_ref.get_scoped(s_rc), @Concurrent.Outcome::Success("shared"))
  ignore(s_rc.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
  assert_eq(rc_released.val, 1)

  let rc_map_released : Ref[Int32] = { val: 0, }
  let rc_map : @Async.AsyncRcMap[String, String, String] = @Async.AsyncRcMap::from_scoped(
    (k, s) => {
      ignore(
        s.add_finalizer("rc-map-\{k}", _ => {
          rc_map_released.val = rc_map_released.val + 1
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success("val:\{k}")
    },
    idle_ttl_ms=60000L,
    clock~,
  )
  let s_map = @Async.AsyncScope::new()
  assert_eq(
    rc_map.get_scoped(s_map, "k1"),
    @Concurrent.Outcome::Success("val:k1"),
  )
  assert_eq(
    rc_map.get_scoped(s_map, "k2"),
    @Concurrent.Outcome::Success("val:k2"),
  )
  ignore(s_map.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
  assert_eq(rc_map.invalidate_all(), 2)
  assert_eq(rc_map_released.val, 2)

  // ScopedRef::new + set_async
  let owner = @Async.AsyncScope::new()
  let sref_scoped : @Async.ScopedRef[Int32, String] = match
    @Async.ScopedRef::new(owner, 1) {
    Ok(r) => r
    Err(msg) => fail("unexpected ScopedRef::new err: \{msg}")
  }
  assert_eq(sref_scoped.get(), 1)
  assert_eq(
    sref_scoped.set_async(_ => @Concurrent.Outcome::Success(2)),
    @Concurrent.Outcome::Success(2),
  )
  assert_eq(sref_scoped.get(), 2)
  ignore(owner.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))

  // Supervisor::on_start & on_end manual hooks
  let sup_events : Array[String] = []
  let sup = @Async.Supervisor::new(
    on_start=n => sup_events.push("start:\{n}"),
    on_end=(n, _) => sup_events.push("end:\{n}"),
  )
  sup.on_start("job1")
  assert_eq(sup.active_count(), 1)
  sup.on_end("job1", @Concurrent.ExitStatus::Succeeded)
  assert_eq(sup.active_count(), 0)
  assert_eq(sup.completed_count(), 1)
  assert_eq(sup_events, ["start:job1", "end:job1"])

  // Concurrency::output / Show
  assert_eq(Show::to_string(@Async.Concurrency::Unbounded), "Unbounded")
  assert_eq(Show::to_string(@Async.Concurrency::Bounded(4)), "Bounded(4)")
  assert_eq(Show::to_string(@Async.Concurrency::Sequential_), "Sequential_")
  assert_eq(Show::to_string(@Async.Concurrency::Inherit), "Inherit")
}
