///|
/// Regression tests for Layer (second deep audit pass): concurrent `ManagedRuntime::dispose`
/// waits for the in-progress teardown instead of returning early.
async test "ManagedRuntime: a concurrent dispose waits for the in-progress teardown" {
  let events : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("svc")
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ctx => @Concurrent.Outcome::Success(1),
    (_v, _exit) => {
      events.push("layer-closed")
      Ok(())
    },
  )
  let rt = match @Layer.ManagedRuntime::make(layer) {
    ExitSuccess(r) => r
    ExitFailure(_) => fail("expected ManagedRuntime::make to succeed")
  }
  @async.with_task_group(group => {
    let _ = rt.fork_task(group, (_ctx, _env) => {
      @Async.Task::make(async fn() -> @Concurrent.Exit[Unit, String] {
        ignore(started.succeed(()))
        ignore(@async.handle_cancellation(() => @async.sleep(1_000_000)))
        @async.protect_from_cancel(() => ignore(gate.wait()))
        events.push("fiber-cleanup")
        @Concurrent.Exit::succeed(())
      })
    })
    ignore(started.wait())
    let first = group.spawn(() => rt.dispose())
    @async.pause()
    let second = group.spawn(() => {
      let cfs = rt.dispose()
      events.push("second-returned")
      cfs
    })
    @async.pause()
    @async.pause()
    // Regression: the second call returned [] at once, before any teardown happened.
    assert_eq(events, [])
    ignore(gate.succeed(()))
    assert_eq(second.wait(), [])
    assert_eq(first.wait(), [])
  })
  assert_eq(events, ["fiber-cleanup", "layer-closed", "second-returned"])
  assert_true(rt.is_disposed())
}

///|
async test "ManagedRuntime: a dispose from an interrupted managed fiber does not deadlock" {
  let calls : Ref[Int32] = { val: 0, }
  let rt = match @Layer.ManagedRuntime::make(@Layer.Layer::empty()) {
    ExitSuccess(r) => r
    ExitFailure(_) => fail("expected ManagedRuntime::make to succeed")
  }
  let rt_ref : Ref[@Layer.ManagedRuntime[String]?] = { val: Some(rt), }
  @async.with_task_group(group => {
    let fiber : @Async.Fiber[Unit, String] = rt
      .fork_task(group, (_ctx, _env) => {
        @Async.Task::make(() => {
          ignore(@async.handle_cancellation(() => @async.sleep(1_000_000)))
          // Still interrupted while the outer dispose drains this fiber: must not wait.
          if rt_ref.val is Some(r) {
            calls.val += 1
            ignore(r.dispose())
          }
          @Concurrent.Exit::succeed(())
        })
      })
      .unwrap()
    @async.pause()
    assert_eq(rt.dispose(), [])
    assert_true(fiber.is_done())
  })
  assert_eq(calls.val, 1)
}

///|
async test "SupervisorLayer::layer combines with an existing supervisor and observes the runtime" {
  let outer_log : Array[String] = []
  let inner_log : Array[String] = []
  let outer = @Async.Supervisor::new(on_start=n => outer_log.push(n))
  let inner = @Async.Supervisor::new(on_start=n => inner_log.push(n))
  // `outer` is built first; the inner layer sees it and installs `outer.combine(inner)`.
  let layer : @Layer.Layer[String] = @Layer.SupervisorLayer::layer(inner).provide_merge(
    @Layer.SupervisorLayer::layer(outer),
  )
  let rt = match @Layer.ManagedRuntime::make(layer) {
    ExitSuccess(r) => r
    ExitFailure(_) => fail("expected ManagedRuntime::make to succeed")
  }
  // Lazy build: the supervisor is installed by the first build.
  assert_true(rt.build() is ExitSuccess(_))
  let sup = rt.service(@Layer.supervisor_tag).unwrap()
  let out : @Concurrent.Outcome[Int32, String] = rt.run((_ctx, _env) => {
    Success(1)
  })
  assert_eq(out, Success(1))
  let exit : @Concurrent.Exit[Int32, String] = rt.run_task((_ctx, _env) => {
    @Async.Task::succeed(2)
  })
  assert_eq(exit, ExitSuccess(2))
  @async.with_task_group(group => {
    let fiber : @Async.Fiber[Int32, String] = rt
      .fork_task(group, (_ctx, _env) => @Async.Task::succeed(3))
      .unwrap()
    assert_eq(fiber.join(), ExitSuccess(3))
  })
  let expected = [
    "ManagedRuntime::run", "ManagedRuntime::run_task", "ManagedRuntime::fork_task",
  ]
  assert_eq(inner_log, expected)
  assert_eq(outer_log, expected)
  assert_eq(sup.completed_count(), 3)
  assert_eq(sup.active_count(), 0)
  ignore(rt.dispose())
}
