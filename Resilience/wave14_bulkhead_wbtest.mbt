///|
async test "wave14: Bulkhead removes cancelled waiters from deque immediately" {
  let b = Bulkhead::new(max_concurrent=1, max_queue=16)
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  @async.with_task_group(group => {
    let holder = group.spawn(no_wait=true, allow_failure=true, () => {
      ignore(
        b.with_bulkhead(() => {
          ignore(started.succeed(()))
          ignore(gate.wait())
          (@Concurrent.Outcome::Success(()) : @Concurrent.Outcome[Unit, Unit])
        }),
      )
    })
    ignore(started.wait())
    for _ in 0..<25 {
      let queued_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
      let waiter_task = group.spawn(no_wait=true, allow_failure=true, () => {
        ignore(queued_started.succeed(()))
        b.with_bulkhead(() => {
          (@Concurrent.Outcome::Success(()) : @Concurrent.Outcome[Unit, Unit])
        })
      })
      ignore(queued_started.wait())
      @async.pause()
      waiter_task.cancel()
      let out = waiter_task.wait() catch {
        _ =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("waiter task cancelled"),
          )
      }
      assert_true(out is Interrupted(_))
    }
    assert_eq(b.queued(), 0)
    assert_eq(b.waiters.length(), 0)
    ignore(gate.succeed(()))
    ignore(holder.wait())
  })
}
