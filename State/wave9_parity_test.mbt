// Wave 9: ScopedCache.getOption waits for an in-flight lookup like Effect.

///|
async test "ScopedCache::get_option awaits an in-flight lookup (Effect ScopedCache.getOption)" {
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let calls = @State.Ref::make(0)
  let sc : @State.ScopedCache[String, Int32, String] = @State.ScopedCache::make(
    capacity=4,
    lookup=(_k, _scope) => {
      calls.update(n => n + 1)
      ignore(gate.wait())
      @Concurrent.Outcome::Success(7)
    },
  )
  let opt_res : @State.Ref[@Concurrent.Outcome[Int32?, String]] = @State.Ref::make(
    @Concurrent.Outcome::Failure("unset"),
  )
  assert_eq(sc.get_option("k"), @Concurrent.Outcome::Success(None))
  @async.with_task_group(group => {
    group.spawn_bg(() => ignore(sc.get("k")))
    @async.pause()
    group.spawn_bg(() => opt_res.set(sc.get_option("k")))
    @async.pause()
    // Still waiting; getSuccess does not wait.
    assert_eq(opt_res.get(), @Concurrent.Outcome::Failure("unset"))
    assert_eq(sc.get_success("k"), None)
    ignore(gate.succeed(()))
  })
  assert_eq(calls.get(), 1)
  assert_eq(opt_res.get(), @Concurrent.Outcome::Success(Some(7)))
  assert_eq(sc.get_option("k"), @Concurrent.Outcome::Success(Some(7)))
  ignore(sc.close())
  match sc.get_option("k") {
    Interrupted(_) => ()
    other => fail("expected Interrupted, got \{other}")
  }
}

///|
async test "ScopedCache::get_option returns an in-flight lookup's failure" {
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let sc : @State.ScopedCache[String, Int32, String] = @State.ScopedCache::make(
    capacity=4,
    lookup=(_k, _scope) => {
      ignore(gate.wait())
      @Concurrent.Outcome::Failure("nope")
    },
  )
  let opt_res : @State.Ref[@Concurrent.Outcome[Int32?, String]] = @State.Ref::make(
    @Concurrent.Outcome::Success(None),
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => ignore(sc.get("k")))
    @async.pause()
    group.spawn_bg(() => opt_res.set(sc.get_option("k")))
    @async.pause()
    ignore(gate.succeed(()))
  })
  assert_eq(opt_res.get(), @Concurrent.Outcome::Failure("nope"))
}
