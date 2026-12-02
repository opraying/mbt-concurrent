///|
test "Wave5 Scheduler: priority ordering, FIFO, step, flush, should_yield, default" {
  let s = @Async.Scheduler::mixed(max_ops_before_yield=3)
  assert_eq(s.pending_count(), 0)
  assert_false(s.step())
  assert_false(s.should_yield(0))
  assert_false(s.should_yield(2))
  assert_true(s.should_yield(3))
  assert_true(s.should_yield(10))

  let log : Array[String] = []
  s.schedule_task(() => log.push("p0-a"))
  s.schedule_task(() => log.push("p5-a"), priority=5)
  s.schedule_task(() => log.push("p0-b"), priority=0)
  s.schedule_task(() => log.push("pneg-a"), priority=-2)
  s.schedule_task(
    () => {
      log.push("pneg-b")
      // Transitive task scheduled while running
      s.schedule_task(() => log.push("pneg-nested"), priority=-1)
    },
    priority=-2,
  )
  assert_eq(s.pending_count(), 5)
  assert_true(s.step())
  assert_eq(log, ["pneg-a"])
  assert_eq(s.pending_count(), 4)

  let drained = s.flush()
  assert_eq(drained, 5)
  assert_eq(s.pending_count(), 0)
  assert_eq(log, ["pneg-a", "pneg-b", "pneg-nested", "p0-a", "p0-b", "p5-a"])

  // Default scheduler singleton shares queue across calls
  let def_a = @Async.get_default_scheduler()
  let def_b = @Async.get_default_scheduler()
  assert_false(def_a.should_yield(2047))
  assert_true(def_a.should_yield(2048))
  let hit : Ref[Bool] = { val: false, }
  def_a.schedule_task(() => hit.val = true)
  assert_eq(def_b.flush(), 1)
  assert_true(hit.val)

  let fresh = @Async.Scheduler::default()
  assert_false(fresh.should_yield(2047))
  assert_true(fresh.should_yield(2048))
}

///|
async test "Wave5 EnvRef: new built-in references, service_option, and update_service_scoped" {
  let tc = @Concurrent.TestClock::new(start_ms=100L)
  let (env, _sink, _con) = @Async.Env::test_env(tc)

  // Defaults of all new Scheduler / References EnvRefs
  assert_eq(env.get(@Async.max_ops_before_yield), 2048)
  assert_eq(env.get(@Async.prevent_scheduler_yield), false)
  assert_eq(env.get(@Async.tracer_timing_enabled), true)
  assert_eq(env.get(@Async.unhandled_log_level), Some(@Observe.LogLevel::Debug))
  assert_eq(env.get(@Async.log_to_stderr), false)
  assert_eq(env.get(@Async.current_stack_frame), [])
  assert_eq(env.get(@Async.current_loggers).length(), 0)

  // service_option returns None before explicit override
  assert_eq(env.service_option(@Async.max_ops_before_yield), None)
  assert_eq(env.service_option(@Async.prevent_scheduler_yield), None)
  assert_eq(env.service_option(@Async.tracer_timing_enabled), None)
  assert_eq(env.service_option(@Async.unhandled_log_level), None)
  assert_eq(env.service_option(@Async.log_to_stderr), None)
  assert_eq(env.service_option(@Async.current_stack_frame), None)
  assert_true(env.service_option(@Async.current_loggers) is None)

  // Overriding via with_ref and dedicated Env methods makes service_option return Some
  let env2 = env
    .with_ref(@Async.max_ops_before_yield, 512)
    .with_ref(@Async.prevent_scheduler_yield, true)
    .with_tracer_timing(false)
    .with_ref(@Async.unhandled_log_level, None)
    .with_ref(@Async.log_to_stderr, true)
    .with_ref(@Async.current_stack_frame, ["root", "child"])
  assert_eq(env2.service_option(@Async.max_ops_before_yield), Some(512))
  assert_eq(env2.service_option(@Async.prevent_scheduler_yield), Some(true))
  assert_eq(env2.service_option(@Async.tracer_timing_enabled), Some(false))
  assert_eq(env2.tracer_timing_enabled(), false)
  assert_eq(env2.service_option(@Async.unhandled_log_level), Some(None))
  assert_eq(env2.service_option(@Async.log_to_stderr), Some(true))
  assert_eq(
    env2.service_option(@Async.current_stack_frame),
    Some(["root", "child"]),
  )

  // Defensive copy on current_stack_frame
  let frames = env2.get(@Async.current_stack_frame)
  frames.push("mutated")
  assert_eq(env2.get(@Async.current_stack_frame), ["root", "child"])

  // Current loggers override
  let (extra_logger, _extra_sink) = @Observe.Logger::in_memory(
    clock=tc.as_clock(),
  )
  let env_loggers = env.with_ref(@Async.current_loggers, [extra_logger])
  assert_eq(env_loggers.get(@Async.current_loggers).length(), 1)
  assert_true(env_loggers.service_option(@Async.current_loggers) is Some(_))

  // User-defined EnvRef service_option + AsyncScope::update_service_scoped
  let tenant_key : @Async.EnvRef[String] = @Async.EnvRef::make(
    "tenant", "default",
  )
  let count_key : @Async.EnvRef[Int32] = @Async.EnvRef::make("count", 10)
  assert_eq(env.service_option(tenant_key), None)
  let with_count = env.with_ref(count_key, 20)
  assert_eq(with_count.service_option(count_key), Some(20))

  let env_ref : Ref[@Async.Env] = { val: with_count, }
  let scope = @Async.AsyncScope::new()
  let out1 : @Concurrent.Outcome[@Async.Env, String] = scope.update_service_scoped(
    env_ref,
    tenant_key,
    t => t + "-scoped",
  )
  assert_true(out1.is_success())
  assert_eq(env_ref.val.service_option(tenant_key), Some("default-scoped"))

  let out2 : @Concurrent.Outcome[@Async.Env, String] = scope.update_service_scoped(
    env_ref,
    count_key,
    n => n + 5,
  )
  assert_true(out2.is_success())
  assert_eq(env_ref.val.service_option(count_key), Some(25))

  ignore(scope.close(Succeeded, 5000))
  // Previously unset key returns to None; previously overridden key returns to Some(20)
  assert_eq(env_ref.val.service_option(tenant_key), None)
  assert_eq(env_ref.val.get(tenant_key), "default")
  assert_eq(env_ref.val.service_option(count_key), Some(20))

  // Closed scope rejects without mutating env_ref
  let closed_out : @Concurrent.Outcome[@Async.Env, String] = scope.update_service_scoped(
    env_ref,
    count_key,
    n => n + 100,
  )
  assert_true(closed_out is Defect(_))
  assert_eq(env_ref.val.get(count_key), 20)
}

///|
async test "Wave5 Fiber & Task: current fiber tracking, with_fiber, yield_now_with, await_all_children" {
  // Outside a forked fiber
  assert_eq(@Async.Fiber::get_current(), None)
  let outer_id : @Concurrent.Exit[UInt64, String] = @Async.Task::fiber().run()
  assert_eq(outer_id, @Concurrent.Exit::succeed(0UL))

  let outer_succeed : @Concurrent.Exit[UInt64, String] = @Async.Task::with_fiber_succeed(id => {
      id + 10UL
    },
  ).run()
  assert_eq(outer_succeed, @Concurrent.Exit::succeed(10UL))

  let inside_with_fiber : Ref[UInt64?] = { val: None, }
  let wf_res : @Concurrent.Exit[UInt64, String] = @Async.Task::with_fiber(id => {
    @Async.Task::sync(() => {
      inside_with_fiber.val = @Async.Fiber::get_current()
      id
    })
  }).run()
  assert_eq(wf_res, @Concurrent.Exit::succeed(0UL))
  assert_eq(inside_with_fiber.val, Some(0UL))
  assert_eq(@Async.Fiber::get_current(), None)

  // Inside a forked fiber (including yield_now_with)
  let id_f1 : Ref[UInt64] = { val: 0UL, }
  let id_f2 : Ref[UInt64] = { val: 0UL, }
  @async.with_task_group(group => {
    let f1 : @Async.Fiber[(UInt64, UInt64, UInt64), String] = @Async.Fiber::fork_task(
      group,
      @Async.Task::fiber().flat_map(id1 => {
        @Async.Task::yield_now_with(priority=-1).flat_map(_ => {
          @Async.Task::with_fiber(id2 => {
            @Async.Task::with_fiber_succeed(id3 => (id1, id2, id3))
          })
        })
      }),
    )
    let ex1 = f1.join()
    id_f1.val = f1.id()
    assert_eq(ex1, @Concurrent.Exit::succeed((f1.id(), f1.id(), f1.id())))
    assert_true(f1.id() > 0UL)

    let f2 : @Async.Fiber[UInt64?, String] = @Async.Fiber::fork(group, () => {
      let seen = @Async.Fiber::get_current()
      ignore(
        (@Async.Task::yield_now_with(priority=1) : @Async.Task[Unit, String]).run(),
      )
      @Concurrent.Exit::succeed(seen)
    })
    let ex2 = f2.join()
    id_f2.val = f2.id()
    assert_eq(ex2, @Concurrent.Exit::succeed(Some(f2.id())))
    assert_true(id_f1.val != f2.id())
  })
  assert_true(@Async.Fiber::get_current() != Some(id_f1.val))
  assert_true(@Async.Fiber::get_current() != Some(id_f2.val))

  // Task::await_all_children waits for spawned child fibers before returning parent exit
  let child_done : Ref[Bool] = { val: false, }
  let parent_exit : @Concurrent.Exit[String, String] = @Async.Task::await_all_children(group => {
      let _child : @Async.Fiber[Unit, String] = @Async.Fiber::fork(group, () => {
        ignore(
          (@Async.Task::yield_now_with() : @Async.Task[Unit, String]).run(),
        )
        ignore(
          (@Async.Task::yield_now_with() : @Async.Task[Unit, String]).run(),
        )
        child_done.val = true
        @Concurrent.Exit::succeed(())
      })
      @Async.Task::succeed("parent-done")
    },
  ).run()
  assert_eq(parent_exit, @Concurrent.Exit::succeed("parent-done"))
  assert_true(child_done.val)
}

///|
async test "Wave5 Task & Scope: provide, provide_service_effect, acquire_disposable, on_exit_primitive, eager combinators" {
  let tc = @Concurrent.TestClock::new(start_ms=250L)
  let (base_env, _sink, _con) = @Async.Env::test_env(tc)
  let api_key : @Async.EnvRef[String] = @Async.EnvRef::make("api_key", "none")

  // Task::provide
  let provided : @Concurrent.Exit[String, String] = @Async.Task::provide(
    env => @Async.Task::succeed(env.get(api_key)),
    base_env.with_ref(api_key, "secret-1"),
  ).run()
  assert_eq(provided, @Concurrent.Exit::succeed("secret-1"))

  // Task::provide_service_effect (success + short-circuit on acquire failure)
  let pse_ok : @Concurrent.Exit[(String, Int64), String] = @Async.Task::provide_service_effect(
    @Async.Task::succeed("dyn-key"),
    api_key,
    env => @Async.Task::succeed((env.get(api_key), env.now_ms())),
    base_env~,
  ).run()
  assert_eq(pse_ok, @Concurrent.Exit::succeed(("dyn-key", 250L)))

  let use_called : Ref[Bool] = { val: false, }
  let pse_fail : @Concurrent.Exit[String, String] = @Async.Task::provide_service_effect(
    @Async.Task::fail("acquire-boom"),
    api_key,
    env => {
      use_called.val = true
      @Async.Task::succeed(env.get(api_key))
    },
    base_env~,
  ).run()
  assert_eq(pse_fail, @Concurrent.Exit::fail("acquire-boom"))
  assert_false(use_called.val)

  // AsyncScope::acquire_disposable
  let disposed : Array[String] = []
  let scope = @Async.AsyncScope::new()
  let res : @Concurrent.Outcome[String, String] = scope.acquire_disposable(
    "conn",
    () => @Concurrent.Outcome::Success("handle-1"),
    h => disposed.push(h),
  )
  assert_eq(res, @Concurrent.Outcome::Success("handle-1"))
  assert_eq(disposed, [])
  ignore(scope.close(Succeeded, 5000))
  assert_eq(disposed, ["handle-1"])

  // Task::on_exit_primitive (uninterruptible default + interruptible=true)
  let unint_fin_ran : Ref[Bool] = { val: false, }
  let ex_unint : @Concurrent.Exit[Int32, String] = @Async.Task::succeed(7)
    .on_exit_primitive(_ex => unint_fin_ran.val = true)
    .run()
  assert_eq(ex_unint, @Concurrent.Exit::succeed(7))
  assert_true(unint_fin_ran.val)

  // Interruptible finalizer can be interrupted when cancelled
  let fin_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let fin_completed : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let fib : @Async.Fiber[Int32, String] = @Async.Fiber::fork_task(
      group,
      @Async.Task::succeed(9).on_exit_primitive(
        _ex => {
          ignore(fin_started.succeed(()))
          @async.sleep(60_000)
          fin_completed.val = true
        },
        interruptible=true,
      ),
    )
    ignore(fin_started.wait())
    let cancelled = fib.interrupt()
    assert_true(cancelled is ExitFailure(cause) && cause.is_interrupted_only())
    assert_false(fin_completed.val)
  })

  // Eager combinators
  let m1 : @Concurrent.Exit[Int32, String] = (
      @Async.Task::succeed(20) : @Async.Task[Int32, String])
    .map_eager(x => x + 1)
    .flat_map_eager(x => @Async.Task::succeed(x * 2))
    .run()
  assert_eq(m1, @Concurrent.Exit::succeed(42))

  let m2 : @Concurrent.Exit[Int32, Int32] = (
      @Async.Task::fail("err") : @Async.Task[Int32, String])
    .map_error_eager(s => s.length())
    .run()
  assert_eq(m2, @Concurrent.Exit::fail(3))

  let m3 : @Concurrent.Exit[String, Int32] = (
      @Async.Task::succeed(5) : @Async.Task[Int32, String])
    .map_both_eager(on_failure=s => s.length(), on_success=n => "v=\{n}")
    .run()
  assert_eq(m3, @Concurrent.Exit::succeed("v=5"))

  let m4 : @Concurrent.Exit[String, Int32] = (
      @Async.Task::fail("abc") : @Async.Task[Int32, String])
    .map_both_eager(on_failure=s => s.length(), on_success=n => "v=\{n}")
    .run()
  assert_eq(m4, @Concurrent.Exit::fail(3))

  let m5 : @Concurrent.Exit[Int32, String] = (
      @Async.Task::fail("bad") : @Async.Task[Int32, String])
    .catch_eager(e => @Async.Task::succeed(e.length()))
    .run()
  assert_eq(m5, @Concurrent.Exit::succeed(3))

  let m6 : @Concurrent.Exit[String, Unit] = (
      @Async.Task::fail("oops") : @Async.Task[Int32, String])
    .match_eager(on_failure=e => "err:" + e, on_success=n => "ok:\{n}")
    .run()
  assert_eq(m6, @Concurrent.Exit::succeed("err:oops"))

  let m7 : @Concurrent.Exit[String, Unit] = (
      @Async.Task::die({ message: "kaboom", location: "test", }) :
      @Async.Task[Int32, String])
    .match_cause_eager(
      on_failure=c => if c.find_die() is Some(d) { d.message } else { "other" },
      on_success=_ => "ok",
    )
    .run()
  assert_eq(m7, @Concurrent.Exit::succeed("kaboom"))

  let m8 : @Concurrent.Exit[String, String] = (
      @Async.Task::fail("e1") : @Async.Task[Int32, String])
    .match_cause_effect_eager(
      on_failure=c => {
        match c.find_fail() {
          Some(e) => @Async.Task::succeed("recovered:" + e)
          None => @Async.Task::fail("unexpected")
        }
      },
      on_success=_ => @Async.Task::succeed("ok"),
    )
    .run()
  assert_eq(m8, @Concurrent.Exit::succeed("recovered:e1"))
}

///|
async test "Wave5 STM: with_permit_scoped acquires, blocks on contention, and releases on cancel" {
  let sem = @Stm.TxSemaphore::new(1)

  // Basic success + failure release
  let ok : @Concurrent.Outcome[Int32, String] = @Async.with_permit_scoped(sem, () => {
    assert_eq(@Stm.run_tx(tx => sem.available(tx)), Committed(0))
    @Concurrent.Outcome::Success(99)
  })
  assert_eq(ok, @Concurrent.Outcome::Success(99))
  assert_eq(@Stm.run_tx(tx => sem.available(tx)), Committed(1))

  let failed : @Concurrent.Outcome[Int32, String] = @Async.with_permit_scoped(
    sem,
    () => @Concurrent.Outcome::Failure("domain-err"),
  )
  assert_eq(failed, @Concurrent.Outcome::Failure("domain-err"))
  assert_eq(@Stm.run_tx(tx => sem.available(tx)), Committed(1))

  // Contention: fiber 2 suspends via STM retry until fiber 1 releases permit
  let hold_entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let release_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let order : Array[String] = []
  @async.with_task_group(group => {
    let f1 : @Async.Fiber[Unit, String] = @Async.Fiber::fork_outcome(group, () => {
      @Async.with_permit_scoped(sem, () => {
        order.push("f1-enter")
        ignore(hold_entered.succeed(()))
        ignore(release_gate.wait())
        order.push("f1-exit")
        @Concurrent.Outcome::Success(())
      })
    })
    ignore(hold_entered.wait())
    let f2 : @Async.Fiber[Unit, String] = @Async.Fiber::fork_outcome(group, () => {
      @Async.with_permit_scoped(sem, () => {
        order.push("f2-enter")
        @Concurrent.Outcome::Success(())
      })
    })
    ignore((@Async.Task::yield_now_with() : @Async.Task[Unit, String]).run())
    // f2 must still be waiting
    assert_eq(order, ["f1-enter"])
    ignore(release_gate.succeed(()))
    assert_true(f1.join().is_success())
    assert_true(f2.join().is_success())
  })
  assert_eq(order, ["f1-enter", "f1-exit", "f2-enter"])
  assert_eq(@Stm.run_tx(tx => sem.available(tx)), Committed(1))

  // Cancellation while holding permit releases it atomically
  let cancel_entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let f : @Async.Fiber[Unit, String] = @Async.Fiber::fork_outcome(group, () => {
      @Async.with_permit_scoped(sem, () => {
        ignore(cancel_entered.succeed(()))
        @async.sleep(60_000)
        @Concurrent.Outcome::Success(())
      })
    })
    ignore(cancel_entered.wait())
    assert_eq(@Stm.run_tx(tx => sem.available(tx)), Committed(0))
    let ex = f.interrupt()
    assert_true(ex is ExitFailure(cause) && cause.is_interrupted_only())
  })
  assert_eq(@Stm.run_tx(tx => sem.available(tx)), Committed(1))
}

///|
async test "Wave5 SchemaTask: decode/encode/make/check/transform effects" {
  let int_schema = @Schema.Schema::int()
  let pos_int_schema = int_schema.filter(n => n > 0, expected="positive int")

  // decode_unknown_effect & decode_effect
  let dec_ok = @Async.SchemaTask::decode_unknown_effect(
    pos_int_schema,
    @json.Json::number(42.0),
  ).run()
  assert_eq(dec_ok, @Concurrent.Exit::succeed(42))

  let dec_fail = @Async.SchemaTask::decode_effect(
    pos_int_schema,
    @json.Json::number(-5.0),
  ).run()
  assert_true(dec_fail.is_failure())

  // encode_unknown_effect & encode_effect
  let enc_ok = @Async.SchemaTask::encode_effect(pos_int_schema, 7).run()
  assert_eq(enc_ok, @Concurrent.Exit::succeed(@json.Json::number(7.0)))

  let enc_unk = @Async.SchemaTask::encode_unknown_effect(
    pos_int_schema,
    -1,
    disable_checks=true,
  ).run()
  assert_eq(enc_unk, @Concurrent.Exit::succeed(@json.Json::number(-1.0)))

  // make_effect
  let mk_ok = @Async.SchemaTask::make_effect(pos_int_schema, 12).run()
  assert_eq(mk_ok, @Concurrent.Exit::succeed(12))

  let mk_fail = @Async.SchemaTask::make_effect(pos_int_schema, 0).run()
  assert_true(mk_fail.is_failure())

  let mk_unchecked = @Async.SchemaTask::make_effect(
    pos_int_schema,
    0,
    disable_checks=true,
  ).run()
  assert_eq(mk_unchecked, @Concurrent.Exit::succeed(0))

  // check_effect
  let custom_issue = @Schema.Issue::InvalidValue(
    actual=None,
    message="custom async error",
  )
  let check_even = @Async.SchemaTask::check_effect(
    n => {
      ignore((@Async.Task::yield_now_with() : @Async.Task[Unit, String]).run())
      if n < 0 {
        Err(custom_issue)
      } else {
        Ok(n % 2 == 0)
      }
    },
    expected="even number",
  )
  assert_eq(check_even(8).run(), @Concurrent.Exit::succeed(8))
  let odd_ex = check_even(3).run()
  assert_true(odd_ex.is_failure())
  match odd_ex {
    ExitFailure(cause) =>
      match cause.find_fail() {
        Some(@Schema.Issue::Filter(expected~, ..)) =>
          assert_eq(expected, "even number")
        _ => fail("expected Filter issue")
      }
    _ => fail("expected failure")
  }
  assert_eq(check_even(-2).run(), @Concurrent.Exit::fail(custom_issue))

  // transform_effect
  let xform = @Async.SchemaTask::transform_effect(
    decode=s => {
      ignore((@Async.Task::yield_now_with() : @Async.Task[Unit, String]).run())
      if s == "ok" {
        @Concurrent.Exit::succeed(1)
      } else {
        @Concurrent.Exit::fail(
          @Schema.Issue::InvalidValue(actual=None, message="bad token"),
        )
      }
    },
    encode=n => @Concurrent.Exit::succeed(if n == 1 { "ok" } else { "other" }),
  )
  assert_eq(xform.decode_effect("ok").run(), @Concurrent.Exit::succeed(1))
  assert_true(xform.decode_effect("nope").run().is_failure())
  assert_eq(xform.encode_effect(1).run(), @Concurrent.Exit::succeed("ok"))

  // transform_optional_effect
  let opt_xform = @Async.SchemaTask::transform_optional_effect(opt => {
    match opt {
      Some(n) =>
        if n >= 0 {
          @Concurrent.Exit::succeed(Some(n * 10))
        } else {
          @Concurrent.Exit::fail(
            @Schema.Issue::InvalidValue(actual=None, message="negative"),
          )
        }
      None => @Concurrent.Exit::succeed(None)
    }
  })
  assert_eq(opt_xform(Some(3)).run(), @Concurrent.Exit::succeed(Some(30)))
  assert_eq(opt_xform(None).run(), @Concurrent.Exit::succeed(None))
  assert_true(opt_xform(Some(-1)).run().is_failure())
}
