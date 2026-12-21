///|
test "Ref basic atomic-style operations" {
  let r = @State.Ref::new(10)
  assert_eq(r.get(), 10)
  r.set(20)
  assert_eq(r.get(), 20)
  assert_eq(r.get_and_set(30), 20)
  assert_eq(r.get(), 30)
  r.update(x => x + 5)
  assert_eq(r.get(), 35)
  assert_eq(r.update_and_get(x => x * 2), 70)
  assert_eq(r.get_and_update(x => x - 10), 70)
  assert_eq(r.get(), 60)
  let prev_str = r.modify(x => ("was-\{x}", x + 1))
  assert_eq(prev_str, "was-60")
  assert_eq(r.get(), 61)
}

///|
async test "SubscriptionRef emits initial value, serializes async updates, and unsubscribes on scope close" {
  let sref = @State.SubscriptionRef::new(0)
  let scope = @Async.AsyncScope::new()
  let sub = match sref.subscribe_scoped(scope) {
    Ok(s) => s
    Err(e) => fail(e)
  }
  assert_eq(sref.subscriber_count(), 1)
  // Initial value is immediately available on subscribe.
  assert_eq(sub.take(), Some(0))

  // 6 concurrent read-sleep-write updates must serialize without lost updates.
  @async.with_task_group(group => {
    for _ in 0..<6 {
      group.spawn_bg(() => {
        let _ : @Concurrent.Outcome[Int32, String] = sref.update_async(cur => {
          @async.sleep(3)
          @Concurrent.Outcome::Success(cur + 1)
        })
      })
    }
  })
  assert_eq(sref.get(), 6)
  // Also test set_async and failed modify_async (failed update must NOT emit).
  let failed : @Concurrent.Outcome[Int32, String] = sref.modify_async(_cur => {
    @Concurrent.Outcome::Failure("nope")
  })
  assert_eq(failed, @Concurrent.Outcome::Failure("nope"))
  assert_true(sref.set_async(100))
  assert_eq(sref.get(), 100)

  let seen = sub.take_all()
  assert_eq(seen, [1, 2, 3, 4, 5, 6, 100])

  // Closing scope auto-unsubscribes.
  let fs = scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
  assert_true(fs.is_empty())
  assert_eq(sref.subscriber_count(), 0)
  assert_false(sub.is_active())
}

///|
async test "PartitionedSemaphore shared-pool concurrency cap and zero-leak high-cardinality partitions" {
  let psem : @State.PartitionedSemaphore[String] = @State.PartitionedSemaphore::new(
    2,
  )
  assert_eq(psem.active_keys(), 0)
  assert_eq(psem.available_permits("tenant-a"), 2)

  // Concurrency cap over the shared pool.
  let max_a = @State.Ref::new(0)
  let cur_a = @State.Ref::new(0)
  @async.with_task_group(group => {
    for _ in 0..<6 {
      group.spawn_bg(() => {
        let out : @Concurrent.Outcome[Unit, String] = psem.with_permits(
          "tenant-a",
          1,
          () => {
            let now_cur = cur_a.update_and_get(x => x + 1)
            if now_cur > max_a.get() {
              max_a.set(now_cur)
            }
            @async.sleep(5)
            cur_a.update(x => x - 1)
            @Concurrent.Outcome::Success(())
          },
        )
        assert_true(out.is_success())
      })
    }
    // Another partition draws from the same shared pool: it completes once the
    // tenant-a holders release (Effect shares permits across keys).
    let out_b : @Concurrent.Outcome[Int32, String] = psem.with_permits(
      "tenant-b",
      2,
      () => @Concurrent.Outcome::Success(42),
    )
    assert_eq(out_b, @Concurrent.Outcome::Success(42))
  })
  assert_true(max_a.get() <= 2)
  assert_eq(psem.active_keys(), 0)

  // High-cardinality 1,000-key sweep + 1,000 cancelled waiters -> 0 retained keys!
  for i in 0..<1000 {
    let key = "hc-\{i}"
    let out : @Concurrent.Outcome[Int32, String] = psem.with_permit(key, () => {
      @Concurrent.Outcome::Success(i)
    })
    assert_eq(out, @Concurrent.Outcome::Success(i))
  }
  assert_eq(psem.active_keys(), 0)

  // Cancel 1,000 parked waiters across keys (hold 2 permits on key, cancel waiter for 1, release).
  @async.with_task_group(group => {
    for i in 0..<1000 {
      let key = "cancel-key-\{i}"
      assert_true(psem.try_acquire(key, 2))
      let waiter = group.spawn(allow_failure=true, () => psem.acquire(key, 1))
      @async.pause()
      waiter.cancel()
      let ok = waiter.wait() catch { _ => false }
      assert_false(ok)
      psem.release(key, 2)
    }
  })
  assert_eq(psem.active_keys(), 0)
}

///|
async test "Queue strategies (bounded, unbounded, dropping, sliding), views, and graceful end/fail" {
  // Dropping
  let dq : @State.Queue[Int32, String] = @State.Queue::dropping(2)
  assert_eq(dq.capacity(), Some(2))
  assert_true(dq.try_offer(1))
  assert_true(dq.try_offer(2))
  assert_true(dq.is_full())
  assert_false(dq.offer(3))
  assert_eq(dq.offer_all([4, 5][:]), [4, 5])
  assert_eq(dq.peek(), Some(1))
  assert_eq(dq.take_all(), [1, 2])
  assert_true(dq.is_empty())

  // Sliding
  let sq : @State.Queue[Int32, String] = @State.Queue::sliding(2)
  assert_true(sq.offer(10))
  assert_true(sq.offer(20))
  assert_true(sq.offer(30))
  assert_eq(sq.size(), 2)
  assert_eq(sq.take_all(), [20, 30])

  // Unbounded + Enqueue/Dequeue views + graceful end draining
  let uq : @State.Queue[Int32, String] = @State.Queue::unbounded()
  assert_eq(uq.capacity(), None)
  assert_false(uq.is_full())
  let enq = uq.as_enqueue()
  let deq = uq.as_dequeue()
  assert_eq(enq.offer_all([1, 2, 3][:]), [])
  assert_true(enq.end())
  assert_false(enq.offer(4))
  // Buffered items still drain before Done is observed.
  assert_eq(deq.take(), @State.QueueItem::Value(1))
  assert_eq(deq.take_up_to(2), [2, 3])
  assert_eq(deq.take(), @State.QueueItem::Done)
  assert_true(deq.is_shutdown())

  // Graceful fail preserves Cause after draining buffered items.
  let fq : @State.Queue[Int32, String] = @State.Queue::bounded(4)
  assert_true(fq.offer(99))
  assert_true(fq.fail("upstream-err"))
  assert_eq(fq.take(), @State.QueueItem::Value(99))
  assert_eq(
    fq.take(),
    @State.QueueItem::Failed(@Concurrent.Cause::fail("upstream-err")),
  )
  assert_true(fq.await_shutdown())
}

///|
async test "Queue batch-offer wakeup, batch-take wakeup, take_between, and shutdown interruption" {
  // 1. Batch-offer wakes ALL 10 parked takers at once.
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(16)
  let got : Array[Int32] = []
  @async.with_task_group(group => {
    for _ in 0..<10 {
      group.spawn_bg(() => {
        if q.take() is @State.QueueItem::Value(v) {
          got.push(v)
        }
      })
    }
    @async.pause()
    assert_eq(q.pending_takers(), 10)
    let rem = q.offer_all([1, 2, 3, 4, 5, 6, 7, 8, 9, 10][:])
    assert_eq(rem, [])
  })
  got.sort()
  assert_eq(got, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
  assert_eq(q.pending_takers(), 0)

  // 2. Batch-take_all wakes ALL 5 parked offerers on a bounded(5) queue.
  let bq : @State.Queue[Int32, String] = @State.Queue::bounded(5)
  assert_eq(bq.offer_all([1, 2, 3, 4, 5][:]), [])
  let offered_ok = @State.Ref::new(0)
  @async.with_task_group(group => {
    for i in 0..<5 {
      group.spawn_bg(() => {
        if bq.offer(100 + i) {
          offered_ok.update(x => x + 1)
        }
      })
    }
    @async.pause()
    assert_eq(bq.pending_offerers(), 5)
    let first_batch = bq.take_all()
    assert_eq(first_batch, [1, 2, 3, 4, 5])
  })
  assert_eq(offered_ok.get(), 5)
  assert_eq(bq.size(), 5)
  assert_eq(bq.pending_offerers(), 0)

  // 3. take_between waits for min items and works even when min > bounded capacity.
  let small : @State.Queue[Int32, String] = @State.Queue::bounded(2)
  let batch_res : @State.Ref[Array[Int32]] = @State.Ref::new([])
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      if small.take_between(5, 6) is @State.QueueItem::Value(arr) {
        batch_res.set(arr)
      }
    })
    @async.pause()
    let rem = small.offer_all([10, 20, 30, 40, 50][:])
    assert_eq(rem, [])
  })
  assert_eq(batch_res.get(), [10, 20, 30, 40, 50])

  // 4. shutdown interrupts both parked offerers and parked takers.
  let sq1 : @State.Queue[Int32, String] = @State.Queue::bounded(1)
  assert_true(sq1.offer(1))
  let offer_res = @State.Ref::new(true)
  @async.with_task_group(group => {
    group.spawn_bg(() => offer_res.set(sq1.offer(2)))
    @async.pause()
    assert_eq(sq1.pending_offerers(), 1)
    assert_true(sq1.shutdown())
  })
  assert_false(offer_res.get())
  assert_eq(sq1.pending_offerers(), 0)

  let sq2 : @State.Queue[Int32, String] = @State.Queue::bounded(2)
  let take_res : @State.Ref[@State.QueueItem[Int32, String]] = @State.Ref::new(
    @State.QueueItem::Done,
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => take_res.set(sq2.take()))
    @async.pause()
    assert_eq(sq2.pending_takers(), 1)
    assert_true(sq2.shutdown())
  })
  assert_true(take_res.get().is_interrupted())
  assert_eq(sq2.pending_takers(), 0)
}

///|
async test "Queue 1,000-cancel waiter retention check (0 leaked takers and 0 leaked offerers)" {
  let q_empty : @State.Queue[Int32, String] = @State.Queue::bounded(4)
  @async.with_task_group(group => {
    for _ in 0..<1000 {
      let t = group.spawn(allow_failure=true, () => q_empty.take())
      @async.pause()
      t.cancel()
      let _ = t.wait() catch { _ => @State.QueueItem::Done }
    }
  })
  assert_eq(q_empty.pending_takers(), 0)

  let q_full : @State.Queue[Int32, String] = @State.Queue::bounded(1)
  assert_true(q_full.offer(7))
  @async.with_task_group(group => {
    for i in 0..<1000 {
      let o = group.spawn(allow_failure=true, () => q_full.offer(i))
      @async.pause()
      o.cancel()
      let _ = o.wait() catch { _ => false }
    }
  })
  assert_eq(q_full.pending_offerers(), 0)
  assert_eq(q_full.size(), 1)
}

///|
async test "BackpressurePubSub slow-consumer backpressure, scoped unsubscribe unblocking, and replay" {
  // 1. Bounded backpressure + scoped unsubscribe unblocks parked publisher immediately.
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    2,
  )
  let fast = ps.subscribe()
  let slow_scope = @Async.AsyncScope::new()
  let slow = match ps.subscribe_scoped(slow_scope) {
    Ok(s) => s
    Err(e) => fail(e)
  }
  assert_eq(ps.subscriber_count(), 2)
  assert_true(ps.publish(1))
  assert_true(ps.publish(2))
  // Fast subscriber drains its buffer; slow subscriber remains full at 2/2.
  assert_eq(fast.take_all(), [1, 2])
  assert_eq(slow.size(), 2)

  let third_done = @State.Ref::new(false)
  @async.with_task_group(group => {
    group.spawn_bg(() => if ps.publish(3) { third_done.set(true) })
    state_wait_until("publisher to park", () => ps.pending_publishers() == 1)
    // Publisher MUST still be suspended because slow subscriber is full!
    assert_false(third_done.get())
    assert_eq(ps.pending_publishers(), 1)

    // Closing slow_scope auto-unsubscribes slow and immediately wakes the publisher.
    let fs = slow_scope.close_sequential(
      @Concurrent.ExitStatus::Succeeded,
      5000,
    )
    assert_true(fs.is_empty())
    assert_eq(ps.subscriber_count(), 1)
  })
  assert_true(third_done.get())
  assert_eq(ps.pending_publishers(), 0)
  assert_eq(fast.take(), Some(3))
  fast.unsubscribe()
  assert_eq(ps.subscriber_count(), 0)

  // 2. Replay window delivers recent items to late subscribers without stalling.
  let rps : @State.BackpressurePubSub[String] = @State.BackpressurePubSub::sliding(
    2,
  ).with_replay(2)
  assert_true(rps.publish_all(["a", "b", "c"][:]))
  let late = rps.subscribe()
  assert_eq(late.take_all(), ["b", "c"])
  assert_true(rps.publish("d"))
  assert_eq(late.take(), Some("d"))

  // 3. Dropping strategy drops when a subscriber is full.
  let dps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::dropping(
    1,
  )
  let dsub = dps.subscribe()
  assert_true(dps.publish(1))
  assert_false(dps.publish(2))
  assert_eq(dsub.take_all(), [1])

  // 4. Shutdown wakes await_shutdown and parked subscriber takers.
  let await_done = @State.Ref::new(false)
  let taker_none = @State.Ref::new(false)
  @async.with_task_group(group => {
    group.spawn_bg(() => await_done.set(dps.await_shutdown()))
    group.spawn_bg(() => taker_none.set(dsub.take() is None))
    @async.pause()
    assert_true(dps.shutdown())
  })
  assert_true(await_done.get())
  assert_true(taker_none.get())
  assert_true(dps.is_shutdown())
}

///|
async test "AsyncPool contention, invalidation, idle reaping, 1,000-cancel retention, and shutdown" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let next_id = @State.Ref::new(1)
  let destroyed : Array[Int32] = []
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
    min_size=1,
    max_size=2,
    idle_ttl_ms=500L,
    clock=Some(clock),
    acquire=() => {
      @async.sleep(2)
      let id = next_id.get_and_update(x => x + 1)
      @Concurrent.Outcome::Success(id)
    },
    destroy=item => destroyed.push(item),
  )

  // 1. Contention: 6 concurrent fibers sharing max_size=2 never exceed 2 active items.
  let peak = @State.Ref::new(0)
  let active = @State.Ref::new(0)
  @async.with_task_group(group => {
    for _ in 0..<6 {
      group.spawn_bg(() => {
        let out : @Concurrent.Outcome[Unit, String] = pool.with_item(_item => {
          let cur = active.update_and_get(x => x + 1)
          if cur > peak.get() {
            peak.set(cur)
          }
          @async.sleep(8)
          active.update(x => x - 1)
          @Concurrent.Outcome::Success(())
        })
        assert_true(out.is_success())
      })
    }
  })
  assert_true(peak.get() <= 2)
  let st1 = pool.stats()
  assert_eq(st1.in_use, 0)
  assert_eq(st1.idle, 2)
  assert_eq(st1.total_created, 2)
  assert_eq(st1.pending_waiters, 0)

  // 2. Idle reaping respects min_size=1 and idle_ttl_ms=500.
  clock.advance_ms(600L)
  let reaped = pool.reap_idle(clock.now_ms())
  assert_eq(reaped, 1)
  assert_eq(pool.stats().idle, 1)
  assert_eq(destroyed.length(), 1)

  // 3. Invalidation destroys broken item on release and creates replacement next time.
  let used_id = @State.Ref::new(0)
  let inv_out : @Concurrent.Outcome[Unit, String] = pool.with_item(item => {
    used_id.set(item)
    assert_true(pool.invalidate(item))
    @Concurrent.Outcome::Success(())
  })
  assert_true(inv_out.is_success())
  assert_eq(pool.stats().idle, 0)
  assert_true(destroyed.contains(used_id.get()))

  // 4. get_scoped auto-returns item when AsyncScope closes.
  let scope = @Async.AsyncScope::new()
  let scoped_out = pool.get_scoped(scope)
  assert_true(scoped_out.is_success())
  assert_eq(pool.stats().in_use, 1)
  let cfs = scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
  assert_true(cfs.is_empty())
  assert_eq(pool.stats().in_use, 0)
  assert_eq(pool.stats().idle, 1)

  // 5. 1,000-cancel waiter retention check: occupy all 2 slots, cancel 1,000 waiters -> 0 leaked.
  let hold_scope = @Async.AsyncScope::new()
  assert_true(pool.get_scoped(hold_scope).is_success())
  assert_true(pool.get_scoped(hold_scope).is_success())
  assert_eq(pool.stats().in_use, 2)
  @async.with_task_group(group => {
    for _ in 0..<1000 {
      let w = group.spawn(allow_failure=true, () => {
        pool.with_item(item => @Concurrent.Outcome::Success(item))
      })
      @async.pause()
      w.cancel()
      let _ = w.wait() catch { _ => @Concurrent.Outcome::Failure("cancelled") }
    }
  })
  assert_eq(pool.stats().pending_waiters, 0)
  ignore(hold_scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(pool.stats().idle, 2)

  // 6. Shutdown destroys all idle items and marks pool closed.
  let destroyed_on_shutdown = pool.shutdown()
  assert_eq(destroyed_on_shutdown, 2)
  assert_true(pool.is_shutdown())
  assert_eq(pool.stats().idle, 0)
  let after_shut : @Concurrent.Outcome[Int32, String] = pool.with_item(x => {
    @Concurrent.Outcome::Success(x)
  })
  assert_true(after_shut.is_interrupted())
}

///|
async test "Cache LRU eviction, TTL expiration, refresh, 20-fiber singleflight, and leader-cancel safety" {
  let clock = @Concurrent.Clock::fake(start_ms=10_000L)
  let calls = @State.Ref::new(0)
  let cache : @State.Cache[String, Int32, String] = @State.Cache::new(
    capacity=2,
    ttl_ms=100L,
    clock=Some(clock),
    lookup=k => {
      let c = calls.update_and_get(x => x + 1)
      @async.sleep(20)
      @Concurrent.Outcome::Success(k.length() * 10 + c)
    },
  )

  // 1. 20-fiber singleflight deduplication: lookup executes ONCE for all 20 callers!
  let results : Array[Int32] = []
  @async.with_task_group(group => {
    for _ in 0..<20 {
      group.spawn_bg(() => {
        if cache.get("alpha") is @Concurrent.Outcome::Success(v) {
          results.push(v)
        }
      })
    }
  })
  assert_eq(calls.get(), 1)
  assert_eq(results.length(), 20)
  for v in results {
    assert_eq(v, 51)
  }
  assert_eq(cache.stats().in_flight, 0)

  // Hit returns CacheEither::Hit without calling lookup again.
  assert_eq(
    cache.get_either("alpha"),
    @Concurrent.Outcome::Success(@State.CacheEither::Hit(51)),
  )
  assert_eq(calls.get(), 1)

  // 2. LRU eviction order: touch "alpha", insert "beta", insert "gamma" -> "beta" is evicted!
  cache.set("beta", 200)
  // Access "alpha" so "alpha" is MRU and "beta" is LRU.
  assert_eq(cache.get("alpha"), @Concurrent.Outcome::Success(51))
  cache.set("gamma", 300)
  assert_true(cache.contains("alpha"))
  assert_true(cache.contains("gamma"))
  assert_false(cache.contains("beta"))
  assert_eq(cache.size(), 2)
  assert_eq(cache.stats().evictions, 1L)

  // 3. TTL expiration via fake clock.
  clock.advance_ms(150L)
  assert_false(cache.contains("alpha"))
  // Like Effect, an expired entry counts towards size until it is accessed.
  assert_eq(cache.size(), 1)
  assert_false(cache.contains("gamma"))
  assert_eq(cache.size(), 0)

  // 4. Refresh recomputes and caches a fresh value.
  cache.set("alpha", 1)
  let refreshed = cache.refresh("alpha")
  assert_eq(refreshed, @Concurrent.Outcome::Success(52))
  assert_eq(cache.get("alpha"), @Concurrent.Outcome::Success(52))

  // 5. Invalidate & invalidate_all.
  assert_true(cache.invalidate("alpha"))
  assert_false(cache.contains("alpha"))
  cache.set("x", 1)
  cache.set("y", 2)
  cache.invalidate_all()
  assert_eq(cache.size(), 0)

  // 6. CRITICAL SAFETY: Leader-cancellation safety!
  // Cancel Fiber A (leader) while 19 follower fibers await the same in-flight key.
  // Lookup is shielded so ALL 19 followers still receive Success without hanging!
  let leader_calls = @State.Ref::new(0)
  // The lookup stays parked on `lookup_gate` until the leader has been cancelled.
  let lookup_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let sf_cache : @State.Cache[String, String, String] = @State.Cache::new(
    capacity=8,
    lookup=k => {
      leader_calls.update(x => x + 1)
      ignore(lookup_gate.wait())
      @Concurrent.Outcome::Success("loaded:\{k}")
    },
  )
  let followers_started = @State.Ref::new(0)
  let follower_results : Array[String] = []
  let leader_outcome : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::new(
    @Concurrent.Outcome::Failure("unset"),
  )
  @async.with_task_group(group => {
    let leader = group.spawn(allow_failure=true, () => sf_cache.get("shared"))
    state_wait_until("leader lookup in flight", () => leader_calls.get() == 1)
    // Spawn 19 followers joining the exact same in-flight Deferred.
    for _ in 0..<19 {
      group.spawn_bg(() => {
        followers_started.update(x => x + 1)
        if sf_cache.get("shared") is @Concurrent.Outcome::Success(v) {
          follower_results.push(v)
        }
      })
    }
    state_wait_until("19 followers to join", () => followers_started.get() == 19)
    assert_eq(sf_cache.stats().in_flight, 1)
    assert_eq(follower_results.length(), 0)
    // Cancel the leader while lookup is in progress, then let the lookup finish.
    leader.cancel()
    ignore(lookup_gate.succeed(()))
    leader_outcome.set(
      leader.wait() catch {
        _ => @Concurrent.Outcome::Interrupted(UserRequested("task cancelled"))
      },
    )
  })
  assert_eq(leader_calls.get(), 1)
  assert_true(leader_outcome.get().is_interrupted())
  assert_eq(follower_results.length(), 19)
  for v in follower_results {
    assert_eq(v, "loaded:shared")
  }
  assert_eq(sf_cache.stats().in_flight, 0)
  // Value is also populated in cache for subsequent reads.
  assert_eq(
    sf_cache.get_either("shared"),
    @Concurrent.Outcome::Success(@State.CacheEither::Hit("loaded:shared")),
  )
}

///|
async test "Queue take_between wakes on Closing when last parked offerer cancels" {
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(4)
  assert_eq(q.offer_all([1, 2, 3, 4][:]), [])
  let batch : @State.Ref[@State.QueueItem[Array[Int32], String]] = @State.Ref::new(
    @State.QueueItem::Done,
  )
  @async.with_task_group(group => {
    // Park an offerer on the full queue, then transition to Closing via end().
    let parked_offer = group.spawn(allow_failure=true, () => q.offer(5))
    @async.pause()
    assert_eq(q.pending_offerers(), 1)
    assert_true(q.end())
    // Drain 3 items so 1 item ([4]) remains buffered while parked_offer is still in offerers.
    assert_eq(q.take_up_to(3), [1, 2, 3])
    // Spawn take_between(3, 4) which parks because messages.length() == 1 < 3 and offerers is non-empty.
    group.spawn_bg(() => batch.set(q.take_between(3, 4)))
    // Cancel the parked offerer before it commits; its defer must wake take_between!
    parked_offer.cancel()
    let _ = parked_offer.wait() catch { _ => false }
  })
  assert_eq(batch.get(), @State.QueueItem::Value([4]))
  assert_eq(q.take(), @State.QueueItem::Done)
  assert_true(q.is_shutdown())
  assert_eq(q.pending_takers(), 0)
  assert_eq(q.pending_offerers(), 0)

  // Also verify when the last parked offerer commits in Closing state leaving < min items.
  let q2 : @State.Queue[Int32, String] = @State.Queue::bounded(4)
  assert_eq(q2.offer_all([1, 2, 3, 4][:]), [])
  let batch2 : @State.Ref[@State.QueueItem[Array[Int32], String]] = @State.Ref::new(
    @State.QueueItem::Done,
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => ignore(q2.offer(5)))
    @async.pause()
    assert_eq(q2.pending_offerers(), 1)
    assert_true(q2.end())
    assert_eq(q2.take_up_to(3), [1, 2, 3])
    group.spawn_bg(() => batch2.set(q2.take_between(3, 4)))
  })
  assert_eq(batch2.get(), @State.QueueItem::Value([4, 5]))
  assert_eq(q2.take(), @State.QueueItem::Done)
  assert_true(q2.is_shutdown())
}

///|
async test "AsyncPool cancellation during pop_fresh_idle returns fresh item to idle without leak" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  // destroy parks on `destroy_gate` so the cancellation provably lands mid-destroy
  let destroy_started = @State.Ref::new(false)
  let destroy_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let next_id = @State.Ref::new(1)
  let destroyed : Array[Int32] = []
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
    min_size=0,
    max_size=2,
    idle_ttl_ms=100L,
    clock=Some(clock),
    acquire=() => {
      @Concurrent.Outcome::Success(next_id.get_and_update(x => x + 1))
    },
    destroy=item => {
      destroy_started.set(true)
      ignore(destroy_gate.wait())
      destroyed.push(item)
    },
  )
  // Acquire two items in separate scopes so item 1 becomes idle at t=1000 and item 2 at t=1080.
  let s1 = @Async.AsyncScope::new()
  let s2 = @Async.AsyncScope::new()
  assert_eq(pool.get_scoped(s1), @Concurrent.Outcome::Success(1))
  assert_eq(pool.get_scoped(s2), @Concurrent.Outcome::Success(2))
  ignore(s1.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  clock.advance_ms(80L)
  ignore(s2.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  // At t=1120: item 1 is expired (120 >= 100), item 2 is fresh (40 < 100).
  clock.advance_ms(40L)
  let body_ran = @State.Ref::new(false)
  let outcome : @State.Ref[@Concurrent.Outcome[Int32, String]] = @State.Ref::new(
    @Concurrent.Outcome::Failure("unset"),
  )
  @async.with_task_group(group => {
    let borrower = group.spawn(allow_failure=true, () => {
      pool.with_item(item => {
        body_ran.set(true)
        @Concurrent.Outcome::Success(item)
      })
    })
    state_wait_until("destroy of expired item 1", () => destroy_started.get())
    // Cancel while pop_fresh_idle is suspended destroying expired item 1.
    borrower.cancel()
    ignore(destroy_gate.succeed(()))
    outcome.set(
      borrower.wait() catch {
        _ => @Concurrent.Outcome::Interrupted(UserRequested("task cancelled"))
      },
    )
  })
  assert_false(body_ran.get())
  assert_true(outcome.get().is_interrupted())
  assert_eq(destroyed, [1])
  assert_eq(pool.stats().in_use, 0)
  assert_eq(pool.stats().idle, 1)
  // Fresh item 2 was returned to idle and can be borrowed cleanly by the next caller.
  let reused : @Concurrent.Outcome[Int32, String] = pool.with_item(item => {
    @Concurrent.Outcome::Success(item)
  })
  assert_eq(reused, @Concurrent.Outcome::Success(2))
}

///|
async test "Cache refresh invalidated concurrently still writes back like Effect" {
  // Effect Cache.refresh remembers `existing` at start and still `set`s the
  // completed entry after invalidate / invalidateAll of an existing key.
  let lookups_started = @State.Ref::new(0)
  let lookup_gate : @State.Ref[@Async.Deferred[Unit, Unit]] = @State.Ref::new(
    @Async.Deferred::new(),
  )
  let cache : @State.Cache[String, String, String] = @State.Cache::new(
    capacity=4,
    lookup=k => {
      lookups_started.update(x => x + 1)
      ignore(lookup_gate.get().wait())
      @Concurrent.Outcome::Success("refreshed:\{k}")
    },
  )
  cache.set("k1", "old1")
  cache.set("k2", "old2")

  // 1. invalidate(key) during in-flight refresh(key) still writes the new value.
  let r1 : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::new(
    @Concurrent.Outcome::Failure("unset"),
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => r1.set(cache.refresh("k1")))
    state_wait_until("refresh(k1) lookup in flight", () => {
      lookups_started.get() == 1
    })
    assert_true(cache.invalidate("k1"))
    ignore(lookup_gate.get().succeed(()))
  })
  assert_eq(r1.get(), @Concurrent.Outcome::Success("refreshed:k1"))
  assert_true(cache.contains("k1"))
  assert_eq(cache.get("k1"), @Concurrent.Outcome::Success("refreshed:k1"))

  // 2. invalidate_all() during in-flight refresh(key) also writes back.
  let r2 : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::new(
    @Concurrent.Outcome::Failure("unset"),
  )
  lookup_gate.set(@Async.Deferred::new())
  @async.with_task_group(group => {
    group.spawn_bg(() => r2.set(cache.refresh("k2")))
    state_wait_until("refresh(k2) lookup in flight", () => {
      lookups_started.get() == 2
    })
    cache.invalidate_all()
    ignore(lookup_gate.get().succeed(()))
  })
  assert_eq(r2.get(), @Concurrent.Outcome::Success("refreshed:k2"))
  assert_true(cache.contains("k2"))
  assert_eq(cache.size(), 1)
}

///|
async test "ScopedCache refresh invalidated concurrently still writes back like Effect" {
  // Effect ScopedCache.refresh of an existing key always `set`s on a
  // non-interrupted completion, even after invalidate / invalidateAll.
  let lookups_started = @State.Ref::new(0)
  let lookup_gate : @State.Ref[@Async.Deferred[Unit, Unit]] = @State.Ref::new(
    @Async.Deferred::new(),
  )
  let cache : @State.ScopedCache[String, String, String] = @State.ScopedCache::make(
    capacity=4,
    lookup=(k, _scope) => {
      lookups_started.update(x => x + 1)
      ignore(lookup_gate.get().wait())
      @Concurrent.Outcome::Success("refreshed:\{k}")
    },
  )
  cache.set("k1", "old1")
  cache.set("k2", "old2")

  // 1. invalidate(key) during in-flight refresh(key) still writes the new value.
  let r1 : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::new(
    @Concurrent.Outcome::Failure("unset"),
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => r1.set(cache.refresh("k1")))
    state_wait_until("scoped refresh(k1) lookup in flight", () => {
      lookups_started.get() == 1
    })
    assert_true(cache.invalidate("k1"))
    ignore(lookup_gate.get().succeed(()))
  })
  assert_eq(r1.get(), @Concurrent.Outcome::Success("refreshed:k1"))
  assert_true(cache.contains("k1"))
  assert_eq(cache.get("k1"), @Concurrent.Outcome::Success("refreshed:k1"))

  // 2. invalidate_all() during in-flight refresh(key) also writes back.
  let r2 : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::new(
    @Concurrent.Outcome::Failure("unset"),
  )
  lookup_gate.set(@Async.Deferred::new())
  @async.with_task_group(group => {
    group.spawn_bg(() => r2.set(cache.refresh("k2")))
    state_wait_until("scoped refresh(k2) lookup in flight", () => {
      lookups_started.get() == 2
    })
    ignore(cache.invalidate_all())
    ignore(lookup_gate.get().succeed(()))
  })
  assert_eq(r2.get(), @Concurrent.Outcome::Success("refreshed:k2"))
  assert_true(cache.contains("k2"))
  assert_eq(cache.size(), 1)
  ignore(cache.close())
}

///|
/// Poll `cond` until it holds instead of sleeping a fixed time and hoping it
/// does; `deadline_ms` (wall clock) is only a hang guard.
async fn state_wait_until(
  what : String,
  cond : () -> Bool,
  deadline_ms~ : Int64 = 10_000L,
) -> Unit {
  let start = @async.now()
  while !cond() {
    if @async.now() - start > deadline_ms {
      fail("timed out waiting for \{what}")
    }
    @async.sleep(1)
  }
}
