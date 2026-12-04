///|
async test "Effect v4 Pool: AsyncPool::make eagerly preallocates min_size items" {
  let count = @State.Ref::make(0)
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::make(
    min_size=5,
    max_size=10,
    acquire=() => @Concurrent.Outcome::Success(count.update_and_get(n => n + 1)),
    destroy=_item => count.update(n => n - 1),
  )
  assert_eq(count.get(), 5)
  assert_eq(pool.stats().idle, 5)
  assert_eq(pool.stats().total_created, 5)
  let closed = pool.shutdown()
  assert_eq(closed, 5)
  assert_eq(count.get(), 0)
}

///|
async test "Effect v4 Pool: concurrency shares items across borrowers and respects max_size" {
  let count = @State.Ref::make(0)
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::make_duration(
    min_size=2,
    max_size=4,
    concurrency=3,
    idle_ttl=@Concurrent.Duration::seconds(60L),
    acquire=() => @Concurrent.Outcome::Success(count.update_and_get(n => n + 1)),
    destroy=_item => count.update(n => n - 1),
  )
  assert_eq(count.get(), 2)
  @async.with_task_group(group => {
    for _ in 0..<12 {
      group.spawn_bg(() => {
        ignore(
          pool.with_item(_item => {
            ignore(gate.wait())
            @Concurrent.Outcome::Success(())
          }),
        )
      })
    }
    @async.pause()
    @async.pause()
    // 12 concurrent borrowers across concurrency=3 -> exactly 4 live items (max_size).
    assert_eq(count.get(), 4)
    assert_eq(pool.stats().in_use, 12)
    ignore(gate.succeed(()))
  })
  assert_eq(pool.stats().in_use, 0)
  assert_eq(pool.stats().idle, 4)
  ignore(pool.shutdown())
  assert_eq(count.get(), 0)
}

///|
async test "Effect v4 Pool: usage TTL shrinks to min in idle order and retains active shared items" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let next_id = @State.Ref::make(0)
  let finalized : Array[Int32] = []
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::make_duration(
    min_size=1,
    max_size=3,
    idle_ttl=@Concurrent.Duration::millis(1000L),
    clock=Some(tc.as_clock()),
    acquire=() => {
      @Concurrent.Outcome::Success(next_id.update_and_get(n => n + 1))
    },
    destroy=id => finalized.push(id),
  )
  let s1 = @Async.AsyncScope::make()
  let s2 = @Async.AsyncScope::make()
  let s3 = @Async.AsyncScope::make()
  assert_eq(pool.get_scoped(s1), @Concurrent.Outcome::Success(1))
  assert_eq(pool.get_scoped(s2), @Concurrent.Outcome::Success(2))
  assert_eq(pool.get_scoped(s3), @Concurrent.Outcome::Success(3))

  // Release in order: 2 (t=1100), 1 (t=1200), 3 (t=1300)
  ignore(tc.adjust(100L))
  ignore(s2.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  ignore(tc.adjust(100L))
  ignore(s1.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  ignore(tc.adjust(100L))
  ignore(s3.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))

  // At t=2000 (ages 900, 800, 700): nothing expired yet.
  ignore(tc.adjust(700L))
  assert_eq(pool.reap_idle_now(), 0)
  assert_eq(finalized, [])

  // At t=3000: 2 and 1 reaped in idle order; 3 retained to satisfy min_size=1.
  ignore(tc.adjust(1000L))
  assert_eq(pool.reap_idle_now(), 2)
  assert_eq(finalized, [2, 1])
  assert_eq(pool.stats().idle, 1)
  assert_eq(
    pool.with_item(x => @Concurrent.Outcome::Success(x)),
    @Concurrent.Outcome::Success(3),
  )
  ignore(pool.shutdown())

  // Active shared item is never reaped while a borrower holds it.
  let shared_created = @State.Ref::make(0)
  let shared_destroyed : Array[Int32] = []
  let shared_pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::make_duration(
    min_size=0,
    max_size=2,
    concurrency=2,
    idle_ttl=@Concurrent.Duration::millis(500L),
    clock=Some(tc.as_clock()),
    acquire=() => {
      @Concurrent.Outcome::Success(shared_created.update_and_get(n => n + 1))
    },
    destroy=id => shared_destroyed.push(id),
  )
  let hold = @Async.AsyncScope::make()
  assert_eq(shared_pool.get_scoped(hold), @Concurrent.Outcome::Success(1))
  let tmp = @Async.AsyncScope::make()
  assert_eq(shared_pool.get_scoped(tmp), @Concurrent.Outcome::Success(1))
  assert_eq(shared_pool.get_scoped(tmp), @Concurrent.Outcome::Success(2))
  ignore(tmp.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  // Item 1 still has 1 active borrower in `hold`; item 2 is idle.
  ignore(tc.adjust(600L))
  assert_eq(shared_pool.reap_idle_now(), 1)
  assert_eq(shared_destroyed, [2])
  ignore(hold.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  ignore(shared_pool.shutdown())
}

///|
async test "Effect v4 Pool: reserve_scoped excludes item from sharing and supports overlapping reservations" {
  let next_id = @State.Ref::make(0)
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::make(
    min_size=0,
    max_size=2,
    concurrency=2,
    acquire=() => {
      @Concurrent.Outcome::Success(next_id.update_and_get(n => n + 1))
    },
    destroy=_item => (),
  )
  let owner = @Async.AsyncScope::make()
  let res1 = @Async.AsyncScope::make()
  let res2 = @Async.AsyncScope::make()
  assert_eq(pool.get_scoped(owner), @Concurrent.Outcome::Success(1))
  assert_true(pool.reserve_scoped(1, res1))
  assert_true(pool.reserve_scoped(1, res2))

  // Item 1 is reserved -> next two checkouts must open and share item 2.
  assert_eq(pool.get_scoped(owner), @Concurrent.Outcome::Success(2))
  assert_eq(pool.get_scoped(owner), @Concurrent.Outcome::Success(2))

  // Pool is saturated (item 1 reserved, item 2 at 2/2). Waiter blocks until BOTH reservations close.
  let waiter_res : @State.Ref[@Concurrent.Outcome[Int32, String]?] = @State.Ref::make(
    None,
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => waiter_res.set(Some(pool.get_scoped(owner))))
    @async.pause()
    assert_eq(waiter_res.get(), None)
    // Closing only res1 keeps item 1 reserved because res2 is still open.
    ignore(res1.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
    @async.pause()
    assert_eq(waiter_res.get(), None)
    // Closing res2 releases item 1 back to shared circulation -> waiter gets item 1.
    ignore(res2.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  })
  assert_eq(waiter_res.get(), Some(@Concurrent.Outcome::Success(1)))
  assert_eq(next_id.get(), 2)
  ignore(owner.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  ignore(pool.shutdown())
}

///|
async test "Effect v4 Cache: synchronous Interrupt is never cached even with positive time_to_live" {
  let calls = @State.Ref::make(0)
  let cache : @State.Cache[String, Int32, String] = @State.Cache::make_with(
    capacity=4,
    time_to_live=(_exit, _key) => @Concurrent.Duration::hours(1L),
    lookup=_key => {
      let n = calls.update_and_get(c => c + 1)
      if n == 1 {
        @Concurrent.Outcome::Interrupted(UserRequested("sync interrupt"))
      } else {
        @Concurrent.Outcome::Success(42)
      }
    },
  )
  assert_true(cache.get("k").is_interrupted())
  assert_false(cache.contains("k"))
  assert_eq(cache.size(), 0)
  assert_eq(cache.get("k"), @Concurrent.Outcome::Success(42))
  assert_eq(calls.get(), 2)
}

///|
async test "Effect v4 Cache: put_exit_lru prunes expired slots before evicting live LRU entries" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let cache : @State.Cache[String, Int32, String] = @State.Cache::make_with(
    capacity=2,
    clock=Some(tc.as_clock()),
    time_to_live=(_exit, key) => {
      if key == "short" {
        @Concurrent.Duration::millis(50L)
      } else {
        @Concurrent.Duration::millis(500L)
      }
    },
    lookup=k => @Concurrent.Outcome::Success(k.length()),
  )
  // Put "live" first (LRU tail), then "short" (MRU head).
  assert_eq(cache.get("live"), @Concurrent.Outcome::Success(4))
  assert_eq(cache.get("short"), @Concurrent.Outcome::Success(5))
  assert_eq(cache.size(), 2)

  // Advance 100ms so "short" (MRU) expires while "live" (LRU) is still valid.
  ignore(tc.adjust(100L))
  // Loading "fresh" must prune expired "short" instead of evicting "live"!
  assert_eq(cache.get("fresh"), @Concurrent.Outcome::Success(5))
  assert_true(cache.contains("live"))
  assert_true(cache.contains("fresh"))
  assert_false(cache.contains("short"))
  assert_eq(cache.stats().evictions, 0L)
}

///|
async test "Effect v4 Cache: get_option awaits in-flight lookup and cancel keeps lookup alive" {
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let calls = @State.Ref::make(0)
  let cache : @State.Cache[String, Int32, String] = @State.Cache::make(
    capacity=8,
    lookup=_k => {
      calls.update(n => n + 1)
      ignore(gate.wait())
      @Concurrent.Outcome::Success(42)
    },
  )
  let opt_res : @State.Ref[Int32?] = @State.Ref::make(None)
  let get_res : @State.Ref[@Concurrent.Outcome[Int32, String]] = @State.Ref::make(
    @Concurrent.Outcome::Failure("unset"),
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => get_res.set(cache.get("k")))
    @async.pause()
    // Cancelled get_option waiter does not abort the shared lookup.
    let cancelled_waiter = group.spawn(allow_failure=true, () => {
      cache.get_option("k")
    })
    @async.pause()
    cancelled_waiter.cancel()
    let _ = cancelled_waiter.wait() catch { _ => Success(None) }
    // Another get_option waiter joins the same in-flight lookup and receives Some(42).
    group.spawn_bg(() => {
      opt_res.set(
        match cache.get_option("k") {
          Success(v) => v
          _ => None
        },
      )
    })
    @async.pause()
    assert_eq(cache.stats().in_flight, 1)
    // get_success polls (Effect Cache.getSuccess): None while the lookup runs.
    assert_eq(cache.get_success("k"), None)
    ignore(gate.succeed(()))
  })
  assert_eq(calls.get(), 1)
  assert_eq(get_res.get(), @Concurrent.Outcome::Success(42))
  assert_eq(opt_res.get(), Some(42))
}

///|
async test "Effect v4 ScopedCache: ref-counted caller scopes delay cleanup on invalidate and eviction" {
  let finalized : Array[String] = []
  let gen = @State.Ref::make(0)
  let sc : @State.ScopedCache[String, String, String] = @State.ScopedCache::make(
    capacity=2,
    lookup=(k, scope) => {
      let id = "\{k}#\{gen.update_and_get(n => n + 1)}"
      ignore(
        scope.add_finalizer(id, _exit => {
          finalized.push(id)
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success(id)
    },
  )
  let b1 = @Async.AsyncScope::make()
  let b2 = @Async.AsyncScope::make()
  assert_eq(sc.get("a", scope=b1), @Concurrent.Outcome::Success("a#1"))
  assert_eq(sc.get("a", scope=b2), @Concurrent.Outcome::Success("a#1"))

  // Invalidate while b1 & b2 still hold leases -> entry removed from cache, but NOT finalized yet!
  assert_true(sc.invalidate("a"))
  assert_false(sc.contains("a"))
  assert_eq(finalized, [])

  // Closing b1 leaves b2 holding a lease -> still not finalized.
  ignore(b1.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(finalized, [])

  // Closing b2 drops lease count to 0 -> immediately finalized!
  ignore(b2.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(finalized, ["a#1"])

  // Also test LRU eviction while borrowed:
  let b3 = @Async.AsyncScope::make()
  assert_eq(sc.get("x", scope=b3), @Concurrent.Outcome::Success("x#2"))
  assert_eq(sc.get("y"), @Concurrent.Outcome::Success("y#3"))
  assert_eq(sc.get("z"), @Concurrent.Outcome::Success("z#4"))
  // "x#2" was evicted by capacity=2, but b3 still holds it -> not finalized yet.
  assert_false(sc.contains("x"))
  assert_eq(finalized, ["a#1"])
  ignore(b3.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(finalized, ["a#1", "x#2"])
  ignore(sc.close())
}

///|
async test "Effect v4 ScopedCache: concurrent singleflight follower with scope shares ref-counted lease" {
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let finalized : Array[String] = []
  let sc : @State.ScopedCache[String, String, String] = @State.ScopedCache::make(
    capacity=4,
    lookup=(k, scope) => {
      ignore(gate.wait())
      ignore(
        scope.add_finalizer(k, _exit => {
          finalized.push(k)
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success("v:\{k}")
    },
  )
  let s_leader = @Async.AsyncScope::make()
  let s_follower = @Async.AsyncScope::make()
  let leader_out : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::make(
    @Concurrent.Outcome::Failure("unset"),
  )
  let follower_out : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::make(
    @Concurrent.Outcome::Failure("unset"),
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => leader_out.set(sc.get("k", scope=s_leader)))
    @async.pause()
    group.spawn_bg(() => follower_out.set(sc.get("k", scope=s_follower)))
    @async.pause()
    ignore(gate.succeed(()))
  })
  assert_eq(leader_out.get(), @Concurrent.Outcome::Success("v:k"))
  assert_eq(follower_out.get(), @Concurrent.Outcome::Success("v:k"))
  assert_true(sc.invalidate("k"))
  assert_eq(finalized, [])
  ignore(s_leader.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(finalized, [])
  ignore(s_follower.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(finalized, ["k"])
  ignore(sc.close())
}

///|
async test "Effect v4 PubSub: sticky end preserves replay for late subscribers and shutdown still terminates" {
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::unbounded().with_replay(
    2,
  )
  let sub = ps.subscribe()
  assert_true(ps.publish_all([1, 2, 3][:]))
  assert_true(ps.end(0))
  assert_false(ps.end(-1))
  assert_false(ps.publish(4))
  assert_false(ps.try_publish(4))

  // Active subscriber drains buffered items first, then gets sticky final value 0 repeatedly.
  assert_eq(sub.take_all(), [1, 2, 3])
  assert_eq(sub.take(), Some(0))
  assert_eq(sub.take(), Some(0))
  assert_eq(sub.take_all(), [0])

  // Late subscriber receives replay [2, 3] followed by sticky final value 0.
  let late = ps.subscribe()
  assert_eq(late.take_between(3, 3), [2, 3, 0])
  assert_eq(late.take(), Some(0))

  // Shutdown overrides ended state and terminates all subscribers with None / [].
  assert_true(ps.shutdown())
  assert_eq(sub.take(), None)
  assert_eq(late.take(), None)
  assert_eq(late.take_all(), [])
}

///|
async test "Effect v4 PubSub: end rejects suspended backpressured publisher without post-end delivery" {
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    1,
  )
  let fast = ps.subscribe()
  let slow = ps.subscribe()
  assert_true(ps.publish(1))
  let pub_result : @State.Ref[Bool?] = @State.Ref::make(None)
  @async.with_task_group(group => {
    // Buffer full on `slow`, so publish(2) suspends.
    group.spawn_bg(() => pub_result.set(Some(ps.publish(2))))
    @async.pause()
    assert_eq(fast.take(), Some(1))
    assert_true(ps.end(0))
  })
  assert_eq(pub_result.get(), Some(false))
  assert_eq(fast.take(), Some(0))
  assert_eq(slow.take(), Some(1))
  assert_eq(slow.take(), Some(0))
  assert_eq(fast.take(), Some(0))
}

///|
async test "Effect v4 PubSub: take_all suspends when empty and wakes on publish, end, or shutdown" {
  // 1. Wakes on publish with all items published before wake.
  let ps1 : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::unbounded()
  let sub1 = ps1.subscribe()
  let batch1 : @State.Ref[Array[Int32]?] = @State.Ref::make(None)
  @async.with_task_group(group => {
    group.spawn_bg(() => batch1.set(Some(sub1.take_all())))
    @async.pause()
    assert_eq(batch1.get(), None)
    assert_true(ps1.try_publish(10))
    assert_true(ps1.try_publish(20))
  })
  assert_eq(batch1.get(), Some([10, 20]))

  // 2. Wakes on shutdown with empty array.
  let ps2 : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::unbounded()
  let sub2 = ps2.subscribe()
  let batch2 : @State.Ref[Array[Int32]?] = @State.Ref::make(None)
  @async.with_task_group(group => {
    group.spawn_bg(() => batch2.set(Some(sub2.take_all())))
    @async.pause()
    assert_eq(batch2.get(), None)
    assert_true(ps2.shutdown())
  })
  assert_eq(batch2.get(), Some([]))
}

///|
async test "Effect v4 Queue: take_between drains waiting batch on fail and returns terminal failure afterwards" {
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  assert_eq(q.offer_all([1, 2][:]), [])
  let taken : @State.Ref[@State.QueueItem[Array[Int32], String]?] = @State.Ref::make(
    None,
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => taken.set(Some(q.take_between(5, 8))))
    @async.pause()
    assert_eq(taken.get(), None)
    assert_true(q.fail("boom"))
  })
  assert_eq(taken.get(), Some(@State.QueueItem::Value([1, 2])))
  assert_true(q.is_done())
  assert_eq(
    q.take_between(5, 8),
    @State.QueueItem::Failed(@Concurrent.Cause::fail("boom")),
  )
  // Even min=0 on a terminally failed queue surfaces the terminal failure.
  assert_eq(
    q.take_between(0, 5),
    @State.QueueItem::Failed(@Concurrent.Cause::fail("boom")),
  )
}

///|
async test "Effect v4 Queue: take_between bounded incremental path drains on fail and preserves items on cancel" {
  // 1. Bounded incremental drain on fail:
  let q1 : @State.Queue[Int32, String] = @State.Queue::bounded(2)
  assert_eq(q1.offer_all([1, 2][:]), [])
  let res1 : @State.Ref[@State.QueueItem[Array[Int32], String]?] = @State.Ref::make(
    None,
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => res1.set(Some(q1.take_between(5, 8))))
    @async.pause()
    assert_eq(res1.get(), None)
    assert_true(q1.fail("err-inc"))
  })
  assert_eq(res1.get(), Some(@State.QueueItem::Value([1, 2])))
  assert_eq(
    q1.take_between(5, 8),
    @State.QueueItem::Failed(@Concurrent.Cause::fail("err-inc")),
  )

  // 2. Bounded incremental cancel restores partially accumulated items:
  let q2 : @State.Queue[Int32, String] = @State.Queue::bounded(2)
  assert_eq(q2.offer_all([7, 8][:]), [])
  @async.with_task_group(group => {
    let taker = group.spawn(allow_failure=true, () => q2.take_between(4, 4))
    @async.pause()
    taker.cancel()
    let _ = taker.wait() catch { _ => @State.QueueItem::Done }
  })
  assert_eq(q2.take_all(), [7, 8])
}

///|
async test "AsyncPool with group: cancelled borrower stops waiting while its item is still being created" {
  let gate = @Async.Latch::new()
  let created : @State.Ref[Int32] = @State.Ref::new(0)
  let destroyed : @State.Ref[Int32] = @State.Ref::new(0)
  let a_done : @State.Ref[Bool] = @State.Ref::new(false)
  let a_out : @State.Ref[@Concurrent.Outcome[Int32, String]?] = @State.Ref::new(
    None,
  )
  @async.with_task_group(group => {
    let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
      max_size=1,
      acquire=() => {
        ignore(gate.wait())
        created.set(created.get() + 1)
        @Concurrent.Outcome::Success(created.get())
      },
      destroy=_ => destroyed.set(destroyed.get() + 1),
      group~,
    )
    let a = group.spawn(() => {
      let out = pool.with_item(n => @Concurrent.Outcome::Success(n))
      a_out.set(Some(out))
      a_done.set(true)
    })
    for i = 0; i < 1000 && pool.stats().creating < 1; i = i + 1 {
      @async.pause()
    }
    assert_eq(pool.stats().creating, 1)
    // Cancel the borrower while acquire is blocked on the gate: it must return now.
    a.cancel()
    for i = 0; i < 1000 && !a_done.get(); i = i + 1 {
      @async.pause()
    }
    assert_true(a_done.get())
    assert_true(a_out.get() is Some(Interrupted(_)))
    assert_eq(pool.stats().creating, 1)
    // The creation completes later: the item joins the idle set (no leak, no extra build).
    ignore(gate.open())
    for i = 0; i < 1000 && pool.stats().idle < 1; i = i + 1 {
      @async.pause()
    }
    let stats = pool.stats()
    assert_eq(stats.idle, 1)
    assert_eq(stats.creating, 0)
    assert_eq(stats.in_use, 0)
    assert_eq(stats.pending_waiters, 0)
    assert_eq(
      pool.with_item(n => @Concurrent.Outcome::Success(n * 10)),
      @Concurrent.Outcome::Success(10),
    )
    assert_eq(created.get(), 1)
    assert_eq(pool.shutdown(), 1)
    assert_eq(destroyed.get(), 1)
  })
}

///|
async test "AsyncPool with group: detached creation failure is delivered to the requesting borrower" {
  let attempts : @State.Ref[Int32] = @State.Ref::new(0)
  @async.with_task_group(group => {
    let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
      max_size=1,
      acquire=() => {
        attempts.set(attempts.get() + 1)
        if attempts.get() == 1 {
          @Concurrent.Outcome::Failure("boom")
        } else {
          @Concurrent.Outcome::Success(attempts.get())
        }
      },
      destroy=_ => (),
      group~,
    )
    let first : @Concurrent.Outcome[Int32, String] = pool.with_item(n => {
      @Concurrent.Outcome::Success(n)
    })
    assert_eq(first, @Concurrent.Outcome::Failure("boom"))
    assert_eq(pool.stats().creating, 0)
    let second : @Concurrent.Outcome[Int32, String] = pool.with_item(n => {
      @Concurrent.Outcome::Success(n)
    })
    assert_eq(second, @Concurrent.Outcome::Success(2))
    ignore(pool.shutdown())
  })
}
