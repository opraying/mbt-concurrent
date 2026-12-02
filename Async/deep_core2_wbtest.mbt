///|
/// White-box regressions (second deep pass): fibers interrupted before their first
/// scheduling still run their body's `defer` blocks, and `Fiber::run_in` unregisters
/// its scope finalizer once the fiber settles.
async test "Fiber::fork_in interrupted before start still unregisters its finalizer" {
  let scope = AsyncScope::new()
  let cleaned : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for _ in 0..<5 {
      let fiber : Fiber[Int32, String] = Fiber::fork_in(group, scope, () => {
        defer {
          cleaned.val += 1
        }
        @async.sleep(1_000_000)
        ExitSuccess(1)
      }).unwrap()
      // Cancel before the fiber was ever scheduled.
      fiber.interrupt_fork()
      assert_true(fiber.join() is ExitFailure(_))
    }
  })
  // Regression: the pre-start short-circuit skipped the body, so neither the user's
  // `defer` nor fork_in's own unregistration ran, leaking one finalizer per fiber.
  assert_eq(cleaned.val, 5)
  assert_eq(scope.entries.length(), 0)
}

///|
async test "Fiber::run_in unregisters its finalizer when the fiber settles" {
  let scope = AsyncScope::new()
  @async.with_task_group(group => {
    for i in 0..<10 {
      let fiber : Fiber[Int32, String] = Fiber::fork(group, () => {
        @async.pause()
        ExitSuccess(i)
      })
      assert_eq(fiber.run_in(scope), Ok(()))
      assert_eq(fiber.join(), ExitSuccess(i))
    }
    // Regression: every bound fiber left its finalizer registered forever.
    assert_eq(scope.entries.length(), 0)
    // Binding an already settled fiber registers nothing.
    let done : Fiber[Int32, String] = Fiber::fork(group, () => ExitSuccess(7))
    ignore(done.join())
    assert_eq(done.run_in(scope), Ok(()))
    assert_eq(scope.entries.length(), 0)
    // A still running fiber stays bound and is interrupted by the scope close.
    let pending : Fiber[Int32, String] = Fiber::fork(group, () => {
      @async.sleep(1_000_000)
      ExitSuccess(0)
    })
    assert_eq(pending.run_in(scope), Ok(()))
    @async.pause()
    assert_eq(scope.entries.length(), 1)
    ignore(scope.close_sequential(Succeeded, 0))
    assert_true(pending.poll() is Some(ExitFailure(_)))
  })
}

///|
async test "Fiber::run_in on a closed scope interrupts the fiber and returns Err" {
  let scope = AsyncScope::new()
  ignore(scope.close_sequential(Succeeded, 0))
  @async.with_task_group(group => {
    let fiber : Fiber[Int32, String] = Fiber::fork(group, () => {
      @async.sleep(1_000_000)
      ExitSuccess(0)
    })
    assert_true(fiber.run_in(scope) is Err(_))
    assert_true(fiber.join() is ExitFailure(_))
    assert_eq(scope.entries.length(), 0)
  })
}
