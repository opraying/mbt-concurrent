///|
/// White-box regressions for Async internals: per-fiber scope finalizers are unregistered
/// once the fiber settles, and retired shield tokens never leak to unrelated fibers.
async test "Fiber::fork_in unregisters its scope finalizer when the fiber settles" {
  let scope = AsyncScope::new()
  @async.with_task_group(group => {
    for i in 0..<10 {
      let fiber : Fiber[Int32, String] = Fiber::fork_in(group, scope, () => {
        ExitSuccess(i)
      }).unwrap()
      assert_eq(fiber.join(), ExitSuccess(i))
    }
    // Regression: every settled fiber left a finalizer behind (unbounded growth).
    assert_eq(scope.entries.length(), 0)
    let pending : Fiber[Int32, String] = Fiber::fork_in(group, scope, () => {
      @async.sleep(1_000_000)
      ExitSuccess(0)
    }).unwrap()
    @async.pause()
    assert_eq(scope.entries.length(), 1)
    ignore(scope.close_sequential(Succeeded, 0))
    assert_true(pending.poll() is Some(ExitFailure(_)))
  })
}

///|
async test "Fiber::fork_in finalizer honours the scope cleanup timeout" {
  let scope = AsyncScope::new()
  let gate : Deferred[Unit, Unit] = Deferred::new()
  @async.with_task_group(group => {
    let fiber : Fiber[Int32, String] = Fiber::fork_in(group, scope, () => {
      // Teardown that ignores cancellation until `gate` opens.
      @async.protect_from_cancel(() => ignore(gate.wait()))
      ExitSuccess(1)
    }).unwrap()
    @async.pause()
    // Regression: the finalizer waited under protect_from_cancel, so the timeout could
    // not bound it and close hung until the fiber finished.
    let fails = scope.close_sequential(Succeeded, 20)
    assert_eq(fails.length(), 1)
    assert_true(fails[0].timed_out)
    assert_false(fiber.is_done())
    ignore(gate.succeed(()))
    ignore(fiber.join())
  })
}

///|
async test "interruptible_mask does not re-install a retired shield token" {
  let observed : Ref[Bool?] = { val: None, }
  let task : Task[Unit, String] = Task::uninterruptible(
    Task::interruptible_mask(_ => Task::sleep(1)).flat_map(_ => {
      Task::sync(() => observed.val = Some(active_enter_shield.val is None))
    }),
  )
  assert_eq(task.run(), ExitSuccess(()))
  // Regression: after its body suspended, interruptible_mask put back the outer
  // (already retired) token, making every other fiber's restore.run uninterruptible.
  assert_eq(observed.val, Some(true))
  assert_true(active_enter_shield.val is None)
}
