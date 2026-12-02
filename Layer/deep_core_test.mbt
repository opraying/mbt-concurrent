///|
/// Regression and edge-case tests for Layer (deep core audit): fail-fast merges, bounded
/// `Layer::scoped` release, release of partially built graphs, memoization vs `fresh`,
/// and `ManagedRuntime` disposal.
async test "merge_all fails fast instead of waiting for a never-finishing sibling" {
  let hang_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("hang")
  let hang_cleaned : Ref[Bool] = { val: false, }
  let hanging : @Layer.Layer[String] = @Layer.Layer::from_async(hang_tag, _ => {
    defer {
      hang_cleaned.val = true
    }
    @async.sleep(1_000_000)
    Success(1)
  })
  let scope = @Async.AsyncScope::new()
  // Bounded live wait: the regression made this build hang forever.
  let built : @Concurrent.Outcome[
    @Concurrent.Exit[@Layer.Context, String],
    String,
  ] = @Async.timeout(10_000, () => {
    let exit = @Layer.Layer::merge_all([hanging, @Layer.Layer::fail("boom")][:]).build_scoped(
      scope,
    )
    Success(exit)
  })
  guard built is Success(ExitFailure(cause)) else {
    fail("expected a fail-fast build failure, got \{built is Success(_)}")
  }
  assert_eq(cause.first_failure(), Some("boom"))
  assert_true(hang_cleaned.val)
  ignore(scope.close_sequential(Succeeded, 0))
  // The binary merge shares the same fail-fast behaviour.
  let scope2 = @Async.AsyncScope::new()
  let built2 : @Concurrent.Outcome[
    @Concurrent.Exit[@Layer.Context, String],
    String,
  ] = @Async.timeout(10_000, () => {
    let exit = @Layer.Layer::fail("first").merge(hanging).build_scoped(scope2)
    Success(exit)
  })
  assert_true(
    built2 is Success(ExitFailure(c)) && c.first_failure() == Some("first"),
  )
  ignore(scope2.close_sequential(Succeeded, 0))
}

///|
async test "Layer::scoped cleanup_timeout_ms bounds a hanging release" {
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("slow-release")
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ => Success(1),
    (_, _) => {
      @async.sleep(1_000_000)
      Ok(())
    },
    cleanup_timeout_ms=20,
  )
  let scope = @Async.AsyncScope::new()
  assert_true(layer.build_scoped(scope).is_success())
  // Regression: the documented per-resource timeout was ignored, so close hung.
  let closed : @Concurrent.Outcome[Array[@Concurrent.CleanupFailure], String] = @Async.timeout(
    10_000,
    () => Success(scope.close_sequential(Succeeded, 0)),
  )
  guard closed is Success(fails) else { fail("scope close hung") }
  assert_eq(fails.length(), 1)
  assert_true(fails[0].message.contains("timed out"))
}

///|
async test "a failing build releases resources acquired by its siblings" {
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("acquired")
  let events : Array[String] = []
  let ok_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ => {
      events.push("acquire")
      Success(1)
    },
    (_, exit) => {
      events.push("release:\{exit is Succeeded}")
      Ok(())
    },
  )
  let scope = @Async.AsyncScope::new()
  let exit = ok_layer.merge(@Layer.Layer::fail("bad")).build_scoped(scope)
  assert_true(exit is ExitFailure(c) && c.first_failure() == Some("bad"))
  ignore(scope.close_sequential(Succeeded, 0))
  assert_eq(events.filter(e => e == "acquire").length(), 1)
  assert_eq(events.filter(e => e.has_prefix("release")).length(), 1)
  // A dependent layer never runs when its dependency fails.
  let ran : Ref[Bool] = { val: false, }
  let dep_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("dependent")
  let dependent : @Layer.Layer[String] = @Layer.Layer::sync(dep_tag, () => {
    ran.val = true
    2
  }).provide(@Layer.Layer::fail("dep failed"))
  let scope2 = @Async.AsyncScope::new()
  assert_true(dependent.build_scoped(scope2) is ExitFailure(_))
  assert_false(ran.val)
  ignore(scope2.close_sequential(Succeeded, 0))
}

///|
async test "memoized layers acquire once per build; fresh layers acquire every time" {
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("counted")
  let acquired : Ref[Int32] = { val: 0, }
  let released : Ref[Int32] = { val: 0, }
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ => {
      acquired.val = acquired.val + 1
      Success(acquired.val)
    },
    (_, _) => {
      released.val = released.val + 1
      Ok(())
    },
  )
  let scope = @Async.AsyncScope::new()
  assert_true(layer.merge(layer).build_scoped(scope).is_success())
  assert_eq(acquired.val, 1)
  ignore(scope.close_sequential(Succeeded, 0))
  assert_eq(released.val, 1)
  let scope2 = @Async.AsyncScope::new()
  assert_true(
    layer.fresh().merge(layer.fresh()).build_scoped(scope2).is_success(),
  )
  assert_eq(acquired.val, 3)
  ignore(scope2.close_sequential(Succeeded, 0))
  assert_eq(released.val, 3)
}

///|
async test "ManagedRuntime dispose is idempotent and releases once after many fork_task calls" {
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("rt")
  let released : Ref[Int32] = { val: 0, }
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ => Success(7),
    (_, _) => {
      released.val = released.val + 1
      Ok(())
    },
  )
  guard @Layer.ManagedRuntime::make(layer) is ExitSuccess(rt) else {
    fail("runtime build failed")
  }
  @async.with_task_group(group => {
    for i in 0..<50 {
      let fiber : @Async.Fiber[Int32, String] = rt
        .fork_task(group, (ctx, _) => {
          @Async.Task::sync(() => ctx.get(tag).unwrap() + i)
        })
        .unwrap()
      assert_eq(fiber.join(), ExitSuccess(7 + i))
    }
  })
  assert_eq(rt.dispose(), [])
  assert_true(rt.is_disposed())
  assert_eq(released.val, 1)
  assert_eq(rt.dispose(), [])
  assert_eq(released.val, 1)
  let after : @Concurrent.Outcome[Int32, String] = rt.run((_, _) => Success(1))
  assert_true(after is Interrupted(_) || after is Defect(_))
}
