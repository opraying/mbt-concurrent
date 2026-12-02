///|
async test "Cache leader cancel discards a value produced by an abandoned lookup" {
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let cache : @State.Cache[String, String, String] = @State.Cache::new(
    capacity=4,
    lookup=k => {
      ignore(started.succeed(()))
      // Swallows its cancellation and still produces a value.
      ignore(gate.wait())
      @Concurrent.Outcome::Success("v:" + k)
    },
  )
  @async.with_task_group(g => {
    let leader = g.spawn(allow_failure=true, () => cache.get("k"))
    ignore(started.wait())
    leader.cancel()
    let r = leader.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("c"))
    }
    assert_true(r.is_interrupted())
  })
  assert_eq(cache.size(), 0)
  assert_eq(cache.stats().in_flight, 0)
}
