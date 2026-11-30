///|
async fn main {
  // 1. Deterministic TestClock + Schedule algebra
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let sched = @Concurrent.Schedule::exponential(10L, 2.0, 50L).intersect(
    @Concurrent.Schedule::recurs(3),
  )
  let d0 = sched.delay_for(0).unwrap_or(-1L)
  let d2 = sched.delay_for(2).unwrap_or(-1L)
  let _ = tc.schedule_after(d0, () => ())
  let fired = tc.adjust(20L)
  println("schedule: d0=\{d0} d2=\{d2} fired=\{fired}")

  // 2. AsyncScope with child fork (LIFO)
  let log : Array[String] = []
  let (scope_out, _) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Async.with_async_scope(Sequential, 200, scope => {
    ignore(
      scope.add_finalizer("outer", _e => {
        log.push("outer")
        Ok(())
      }),
    )
    if scope.fork() is Ok(child) {
      ignore(
        child.add_finalizer("child", _e => {
          log.push("child")
          Ok(())
        }),
      )
    }
    @Concurrent.Outcome::Success(())
  })
  let joined = log.iter().join(",")
  println("scope: ok=\{scope_out.is_success()} order=[\{joined}]")

  // 3. Suspending STM (TxQueue across fibers) + PubSub + FiberMap
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(2)
  let bus : @Async.PubSub[Int32] = @Async.PubSub::new()
  let sub = bus.subscribe()
  let fmap : @Async.FiberMap[String, Unit, String] = @Async.FiberMap::new()
  let sum : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    let _ = fmap.run(group, "consumer", () => {
      for _ in 0..<3 {
        if @Async.atomically(tx => q.take(tx).unwrap_or(0)) is Success(v) {
          sum.val = sum.val + v
          ignore(bus.publish(v))
        }
      }
      @Concurrent.Outcome::Success(())
    })
    group.spawn_bg(() => {
      for x in [10, 20, 12] {
        @async.sleep(5)
        ignore(@Async.atomically(tx => q.offer(tx, x)))
      }
    })
    let mut echoed = 0
    for _ in 0..<3 {
      if sub.recv() is Some(v) {
        echoed = echoed + v
      }
    }
    assert_eq(echoed, 42)
    ignore(fmap.await_empty())
  })
  sub.unsubscribe()
  bus.close()
  println("workbench: stm_sum=\{sum.val} ok")
}
