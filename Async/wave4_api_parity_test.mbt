///|
test "Wave4 Stm: TxHashMap::get_hash and has_hash" {
  let map : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::from_entries(
    [("alpha", 10), ("beta", 20)][:],
  )
  let h_alpha = "alpha".hash()
  let h_beta = "beta".hash()
  let h_missing = "gamma".hash()

  let res = @Stm.run_tx(tx => {
    (
      map.get_hash(tx, "alpha", h_alpha),
      map.has_hash(tx, "alpha", h_alpha),
      map.get_hash(tx, "alpha", h_alpha + 1),
      map.has_hash(tx, "alpha", h_alpha + 1),
      map.get_hash(tx, "beta", h_beta),
      map.has_hash(tx, "gamma", h_missing),
    )
  })
  assert_eq(
    res,
    Committed((Some(10), true, (None : Int32?), false, Some(20), false)),
  )
}

///|
async test "Wave4 Task: and_then and void_" {
  let t : @Async.Task[Int32, String] = @Async.Task::succeed(21).and_then(x => {
    @Async.Task::succeed(x * 2)
  })
  assert_eq(t.run(), @Concurrent.Exit::succeed(42))

  let v : @Async.Task[Unit, String] = @Async.Task::void_()
  assert_eq(v.run(), @Concurrent.Exit::succeed(()))
}

///|
async test "Wave4 Task: context, context_with, provide_context, set_context, update_context" {
  let tc = @Concurrent.TestClock::new(start_ms=5000L)
  let (env, _sink, _con) = @Async.Env::test_env(tc)
  let key : @Async.EnvRef[String] = @Async.EnvRef::make("tenant", "default")

  let ctx_exit : @Concurrent.Exit[@Async.Env, String] = @Async.Task::context(
    env,
  ).run()
  assert_true(ctx_exit.is_success())
  assert_eq(ctx_exit.value_option().unwrap().now_ms(), 5000L)

  let with_exit : @Concurrent.Exit[String, String] = @Async.Task::context_with(
    env.with_ref(key, "acme"),
    e => @Async.Task::succeed(e.get(key)),
  ).run()
  assert_eq(with_exit, @Concurrent.Exit::succeed("acme"))

  let prov_exit : @Concurrent.Exit[String, String] = @Async.Task::provide_context(
    env.with_ref(key, "provided"),
    e => @Async.Task::succeed(e.get(key)),
  ).run()
  assert_eq(prov_exit, @Concurrent.Exit::succeed("provided"))

  let set_exit : @Concurrent.Exit[String, String] = @Async.Task::set_context(
    env.with_ref(key, "replaced"),
    e => @Async.Task::succeed(e.get(key)),
  ).run()
  assert_eq(set_exit, @Concurrent.Exit::succeed("replaced"))

  let upd_exit : @Concurrent.Exit[String, String] = @Async.Task::update_context(
    env.with_ref(key, "base"),
    e => e.update_ref(key, s => s + "+ext"),
    e => @Async.Task::succeed(e.get(key)),
  ).run()
  assert_eq(upd_exit, @Concurrent.Exit::succeed("base+ext"))
}

///|
async test "Wave4 Task: scope and with_tracer_timing" {
  let tc = @Concurrent.TestClock::new(start_ms=100L)
  let (env, _sink, _con) = @Async.Env::test_env(tc)
  assert_true(env.tracer_timing_enabled())

  let timing_off : @Concurrent.Exit[Bool, String] = @Async.Task::with_tracer_timing(
    env,
    false,
    e => @Async.Task::succeed(e.tracer_timing_enabled()),
  ).run()
  assert_eq(timing_off, @Concurrent.Exit::succeed(false))

  let scope = @Async.AsyncScope::new()
  let sc_exit : @Concurrent.Exit[@Async.AsyncScope, String] = @Async.Task::scope(
    scope,
  ).run()
  assert_true(sc_exit.is_success())
  assert_false(sc_exit.value_option().unwrap().is_closed())
  ignore(scope.close(Succeeded, 5000))
  assert_true(scope.is_closed())
}

///|
async test "Wave4 Task: annotate_logs_scoped applies during scope and restores on close" {
  let tc = @Concurrent.TestClock::new(start_ms=10L)
  let (base_env, sink, _con) = @Async.Env::test_env(tc)
  let env_ref : Ref[@Async.Env] = { val: base_env, }

  let scope = @Async.AsyncScope::new()
  env_ref.val.log("before")
  let ex = @Async.Task::annotate_logs_scoped(
    scope,
    env_ref,
    [("request_id", "req-42")][:],
  ).run()
  assert_eq(ex, @Concurrent.Exit::succeed(()))
  env_ref.val.log("inside")
  ignore(scope.close(Succeeded, 5000))
  env_ref.val.log("after")

  let entries = sink.entries()
  assert_eq(entries.length(), 3)
  assert_eq(entries[0].annotations, [])
  assert_eq(entries[1].annotations, [("request_id", "req-42")])
  assert_eq(entries[2].annotations, [])

  // Closed scope returns failure without mutating env_ref
  let closed_ex = @Async.Task::annotate_logs_scoped(
    scope,
    env_ref,
    [("x", "y")][:],
  ).run()
  assert_true(closed_ex.is_failure())
}

///|
async test "Wave4 Async: interruptible_mask basic execution and cancellation" {
  let ok : @Concurrent.Exit[Int32, String] = @Async.interruptible_mask(restore => {
    restore.run(() => @Concurrent.Exit::succeed(77))
  })
  assert_eq(ok, @Concurrent.Exit::succeed(77))

  let task_ok : @Concurrent.Exit[Int32, String] = @Async.Task::interruptible_mask(restore => {
      restore.task(@Async.Task::succeed(88))
    },
  ).run()
  assert_eq(task_ok, @Concurrent.Exit::succeed(88))

  // Cancellation interrupts the body of interruptible_mask
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let result : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      let ex : @Concurrent.Exit[Int32, String] = @Async.interruptible_mask(_restore => {
        ignore(started.succeed(()))
        @async.sleep(10_000)
        @Concurrent.Exit::succeed(1)
      })
      result.val = Some(ex)
    })
    ignore(started.wait())
    t.cancel()
    ignore(t.wait() catch { _ => () })
  })
  assert_true(
    match result.val {
      Some(ExitFailure(c)) => c.has_interrupt()
      _ => false
    },
  )
}

///|
async test "Wave4 FiberHandle: runtime and make_runtime" {
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let (handle, run_fn) : (
      @Async.FiberHandle[Int32, String],
      async (@Async.Task[Int32, String]) -> @async.Task[
        @Concurrent.Outcome[Int32, String],
      ] noraise,
    ) = @Async.FiberHandle::make_runtime(group, scope~, wait_previous=true)
    let t1 = run_fn(@Async.Task::succeed(10))
    assert_eq(t1.wait(), @Concurrent.Outcome::Success(10))

    let run_fn2 = handle.runtime(group, only_if_missing=false)
    let t2 = run_fn2(@Async.Task::succeed(20))
    assert_eq(t2.wait(), @Concurrent.Outcome::Success(20))
    assert_true(handle.await_idle())
  })
  ignore(scope.close(Succeeded, 5000))
}

///|
async test "Wave4 FiberMap: runtime and make_runtime" {
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let (fmap, run_fn) : (
      @Async.FiberMap[String, Int32, String],
      async (String, @Async.Task[Int32, String]) -> @async.Task[
        @Concurrent.Outcome[Int32, String],
      ] noraise,
    ) = @Async.FiberMap::make_runtime(group, scope~)
    let ta = run_fn("a", @Async.Task::succeed(1))
    let tb = fmap.runtime(group)("b", @Async.Task::succeed(2))
    assert_eq(ta.wait(), @Concurrent.Outcome::Success(1))
    assert_eq(tb.wait(), @Concurrent.Outcome::Success(2))
    assert_true(fmap.await_empty())
  })
  ignore(scope.close(Succeeded, 5000))
}

///|
async test "Wave4 FiberSet: runtime and make_runtime" {
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let (fset, run_fn) : (
      @Async.FiberSet[Int32, String],
      (@Async.Task[Int32, String]) -> @async.Task[
        @Concurrent.Outcome[Int32, String],
      ],
    ) = @Async.FiberSet::make_runtime(group, scope~)
    let t1 = run_fn(@Async.Task::succeed(100))
    let t2 = fset.runtime(group)(@Async.Task::succeed(200))
    assert_eq(t1.wait(), @Concurrent.Outcome::Success(100))
    assert_eq(t2.wait(), @Concurrent.Outcome::Success(200))
    assert_true(fset.await_empty())
  })
  ignore(scope.close(Succeeded, 5000))
}
