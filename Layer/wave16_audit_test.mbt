///|
async test "wave16 Layer::tap_error reflects cancellation while callback runs" {
  let entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let layer : @Layer.Layer[String] = @Layer.Layer::fail("boom").tap_error(_ => {
    ignore(entered.succeed(()))
    @async.sleep(60_000)
  })
  let result : Ref[@Concurrent.Exit[@Layer.Context, String]?] = { val: None, }
  @async.with_task_group(g => {
    let task = g.spawn(allow_failure=true, () => {
      let scope = @Async.AsyncScope::new()
      let ex = layer.build_scoped(scope)
      ignore(scope.close(Succeeded, 0))
      result.val = Some(ex)
    })
    ignore(entered.wait())
    task.cancel()
    ignore(task.wait() catch { _ => () })
  })
  match result.val {
    Some(ExitFailure(cause)) => {
      assert_true(cause.has_interrupt())
      assert_eq(cause.first_failure(), Some("boom"))
    }
    _ => fail("expected ExitFailure with interrupt")
  }
}

///|
async test "wave16 Layer::or_else preserves primary child-scope cleanup failures" {
  let primary : @Layer.Layer[String] = @Layer.Layer::from_context((_in, scope) => {
    ignore(scope.add_finalizer("primary-fin", _ => Err("primary cleanup boom")))
    @Concurrent.Outcome::Failure("primary failed")
  })
  // Case 1: fallback fails -> cause carries both fallback failure and primary cleanup failure.
  let scope1 = @Async.AsyncScope::new()
  let ex1 = primary
    .or_else(() => @Layer.Layer::fail("fallback failed"))
    .build_scoped(scope1)
  ignore(scope1.close(Succeeded, 0))
  match ex1 {
    ExitFailure(cause) => {
      assert_eq(cause.first_failure(), Some("fallback failed"))
      assert_true(!cause.all_cleanup_failures().is_empty())
    }
    ExitSuccess(_) => fail("expected ExitFailure when fallback fails")
  }
  // Case 2: fallback succeeds -> primary cleanup failure is still preserved.
  let scope2 = @Async.AsyncScope::new()
  let empty_layer : @Layer.Layer[String] = @Layer.Layer::empty()
  let ex2 = primary.or_else(() => empty_layer).build_scoped(scope2)
  ignore(scope2.close(Succeeded, 0))
  match ex2 {
    ExitFailure(cause) => assert_true(!cause.all_cleanup_failures().is_empty())
    ExitSuccess(_) =>
      fail("expected ExitFailure preserving primary cleanup failure")
  }
}
