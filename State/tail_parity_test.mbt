///|
async test "Queue: flush, flush_unsafe, and wait (Queue.await parity)" {
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(4)
  assert_true(q.try_offer(10))
  q.flush_unsafe()
  q.flush()
  @async.with_task_group(async fn(group) {
    let waiter = @Async.Fiber::fork(group, async fn() -> @Concurrent.Exit[
      Bool,
      String,
    ] {
      @Concurrent.Exit::succeed(q.wait())
    })
    assert_eq(q.take(), @State.QueueItem::Value(10))
    assert_true(q.end())
    assert_eq(waiter.wait(), @Concurrent.Exit::succeed(true))
  })
}

///|
async test "PubSub: make_atomic_bounded, make_atomic_unbounded, end, and end_unsafe" {
  let ps1 : @State.BackpressurePubSub[String] = @State.BackpressurePubSub::make_atomic_bounded(
    4,
    replay=2,
  )
  assert_true(ps1.try_publish("r1"))
  assert_true(ps1.try_publish("r2"))
  let sub = ps1.subscribe()
  assert_true(ps1.try_publish("live"))
  assert_true(ps1.end("bye"))
  assert_false(ps1.end_unsafe("again"))
  assert_false(ps1.try_publish("after"))
  assert_eq(sub.take(), Some("r1"))
  assert_eq(sub.take(), Some("r2"))
  assert_eq(sub.take(), Some("live"))
  assert_eq(sub.take(), Some("bye"))
  assert_eq(sub.take(), Some("bye"))
  assert_true(ps1.shutdown())
  assert_eq(sub.take(), None)

  let ps2 : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::make_atomic_unbounded(
    replay=1,
  )
  assert_true(ps2.try_publish(1))
  assert_true(ps2.try_publish(2))
  let sub2 = ps2.subscribe()
  assert_true(ps2.end_unsafe(99))
  assert_eq(sub2.take_all(), [2])
  assert_eq(sub2.take_all(), [99])
}

///|
async test "Pool: make_with_strategy and reserve" {
  let acquired : Array[Int32] = []
  let destroyed : Array[Int32] = []
  let next_id : @State.Ref[Int32] = @State.Ref::make(0)
  let strat : @State.PoolStrategy[Int32] = @State.PoolStrategy::make(
    on_acquire=fn(id) { acquired.push(id) },
    on_release=fn(id) { id != 1 },
    should_reap=fn(id, age) { id == 2 && age >= 50L },
  )
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::make_with_strategy(
    max_size=3,
    acquire=fn() {
      let id = next_id.update_and_get(v => v + 1)
      @Concurrent.Outcome::Success(id)
    },
    destroy=fn(id) { destroyed.push(id) },
    strategy=strat,
    clock=Some(tc.as_clock()),
  )

  // Item 1: reserve works once while leased, and on_release rejects reuse -> destroyed
  let mut reserved_first = false
  let mut reserved_second = true
  let mut reserved_missing = true
  let res1 = pool.with_item(fn(id) {
    if id == 1 {
      reserved_first = pool.reserve(id)
      reserved_second = pool.reserve(id)
      reserved_missing = pool.reserve(999)
    }
    @Concurrent.Outcome::Success(id)
  })
  assert_eq(res1, @Concurrent.Outcome::Success(1))
  assert_true(reserved_first)
  assert_false(reserved_second)
  assert_false(reserved_missing)
  assert_eq(acquired, [1])
  assert_eq(destroyed, [1])

  // Item 2: reused into idle, then reaped by custom should_reap after 50ms
  let res2 = pool.with_item(fn(id) { @Concurrent.Outcome::Success(id) })
  assert_eq(res2, @Concurrent.Outcome::Success(2))
  assert_eq(destroyed, [1])
  ignore(tc.adjust(60L))
  assert_eq(pool.reap_idle(tc.now_ms()), 1)
  assert_eq(destroyed, [1, 2])
  ignore(pool.shutdown())
}

///|
async test "ScopedCache: set seeds, overwrites, and closes replaced/evicted scopes" {
  let closed : Array[String] = []
  let cache : @State.ScopedCache[String, Int32, String] = @State.ScopedCache::make(
    capacity=2,
    lookup=fn(k, scope) {
      ignore(
        scope.add_finalizer("close:\{k}", fn(_status) {
          closed.push(k)
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success(100)
    },
  )

  // Populate "a" via lookup (attaches finalizer), then overwrite via set -> closes "a"
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success(100))
  assert_eq(closed, [])
  cache.set("a", 200)
  assert_eq(cache.get_success("a"), Some(200))
  assert_eq(closed, ["a"])

  // Populate "b" via lookup, then seed "c" -> LRU capacity 2 evicts "a", then "d" evicts "b" (closing "b")
  assert_eq(cache.get("b"), @Concurrent.Outcome::Success(100))
  cache.set("c", 300)
  cache.set("d", 400)
  assert_eq(cache.get_success("c"), Some(300))
  assert_eq(cache.get_success("d"), Some(400))
  assert_eq(closed, ["a", "b"])
  ignore(cache.close())
}
