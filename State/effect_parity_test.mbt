///|
suberror ParityTestErr {
  Boom(String)
}

///|
test "Ref effect parity: set_and_get, update_some, get_and_update_some, update_some_and_get, modify_some" {
  let r = @State.Ref::make(10)
  assert_eq(r.set_and_get(20), 20)
  assert_eq(r.get(), 20)

  // update_some: None leaves unchanged, Some updates
  r.update_some(v => if v > 100 { Some(v + 1) } else { None })
  assert_eq(r.get(), 20)
  r.update_some(v => if v == 20 { Some(25) } else { None })
  assert_eq(r.get(), 25)

  // get_and_update_some: returns previous value in both cases
  let prev_none = r.get_and_update_some(_ => None)
  assert_eq(prev_none, 25)
  assert_eq(r.get(), 25)
  let prev_some = r.get_and_update_some(v => Some(v + 5))
  assert_eq(prev_some, 25)
  assert_eq(r.get(), 30)

  // update_some_and_get: returns current value after optional update
  assert_eq(r.update_some_and_get(_ => None), 30)
  assert_eq(r.update_some_and_get(v => Some(v * 2)), 60)
  assert_eq(r.get(), 60)

  // modify_some: returns computed result regardless of whether state updated
  let kept = r.modify_some(v => ("kept-\{v}", None))
  assert_eq(kept, "kept-60")
  assert_eq(r.get(), 60)
  let changed = r.modify_some(v => ("changed-\{v}", Some(v + 1)))
  assert_eq(changed, "changed-60")
  assert_eq(r.get(), 61)

  // raise? error polymorphism works cleanly and leaves value unchanged
  let raised : Result[Int32, ParityTestErr] = Ok(
    r.get_and_update_some(_ => raise Boom("nope")),
  ) catch {
    e => Err(e)
  }
  assert_true(raised is Err(Boom("nope")))
  assert_eq(r.get(), 61)
}

///|
async test "SubscriptionRef effect parity: pure and async conditional updates + subscriber notifications" {
  let sref = @State.SubscriptionRef::make(1)
  let sub = sref.subscribe()
  assert_eq(sub.poll(), Some(1))

  // Pure serialized operations
  assert_eq(sref.set_and_get(2), 2)
  assert_eq(sub.poll(), Some(2))
  assert_eq(sref.get_and_set(3), 2)
  assert_eq(sub.poll(), Some(3))

  sref.update(v => v + 1)
  assert_eq(sref.get(), 4)
  assert_eq(sub.poll(), Some(4))

  assert_eq(sref.update_and_get(v => v + 1), 5)
  assert_eq(sub.poll(), Some(5))

  assert_eq(sref.get_and_update(v => v + 1), 5)
  assert_eq(sref.get(), 6)
  assert_eq(sub.poll(), Some(6))

  assert_eq(sref.modify(v => (v * 10, v + 1)), 60)
  assert_eq(sref.get(), 7)
  assert_eq(sub.poll(), Some(7))

  // Conditional pure updates: None does NOT publish to subscribers
  sref.update_some(_ => None)
  assert_eq(sub.poll(), None)
  sref.update_some(v => Some(v + 1))
  assert_eq(sub.poll(), Some(8))

  assert_eq(sref.get_and_update_some(_ => None), 8)
  assert_eq(sub.poll(), None)
  assert_eq(sref.get_and_update_some(v => Some(v + 2)), 8)
  assert_eq(sub.poll(), Some(10))

  assert_eq(sref.update_some_and_get(_ => None), 10)
  assert_eq(sub.poll(), None)
  assert_eq(sref.update_some_and_get(v => Some(v + 5)), 15)
  assert_eq(sub.poll(), Some(15))

  assert_eq(sref.modify_some(v => ("unchanged-\{v}", None)), "unchanged-15")
  assert_eq(sub.poll(), None)
  assert_eq(sref.modify_some(v => ("bumped-\{v}", Some(20))), "bumped-15")
  assert_eq(sub.poll(), Some(20))

  // Async conditional updates: None, Some, Failure
  let u_none : @Concurrent.Outcome[Unit, String] = sref.update_some_async(_ => {
    @Concurrent.Outcome::Success(None)
  })
  assert_eq(u_none, @Concurrent.Outcome::Success(()))
  assert_eq(sub.poll(), None)

  let u_some : @Concurrent.Outcome[Unit, String] = sref.update_some_async(v => {
    @Concurrent.Outcome::Success(Some(v + 1))
  })
  assert_eq(u_some, @Concurrent.Outcome::Success(()))
  assert_eq(sub.poll(), Some(21))

  let u_fail : @Concurrent.Outcome[Unit, String] = sref.update_some_async(_ => {
    @Concurrent.Outcome::Failure("bad")
  })
  assert_eq(u_fail, @Concurrent.Outcome::Failure("bad"))
  assert_eq(sref.get(), 21)
  assert_eq(sub.poll(), None)

  let g_none : @Concurrent.Outcome[Int32, String] = sref.get_and_update_some_async(_ => {
      @Concurrent.Outcome::Success(None)
    },
  )
  assert_eq(g_none, @Concurrent.Outcome::Success(21))
  assert_eq(sub.poll(), None)

  let g_some : @Concurrent.Outcome[Int32, String] = sref.get_and_update_some_async(v => {
      @Concurrent.Outcome::Success(Some(v + 9))
    },
  )
  assert_eq(g_some, @Concurrent.Outcome::Success(21))
  assert_eq(sref.get(), 30)
  assert_eq(sub.poll(), Some(30))

  let ug_none : @Concurrent.Outcome[Int32, String] = sref.update_some_and_get_async(_ => {
      @Concurrent.Outcome::Success(None)
    },
  )
  assert_eq(ug_none, @Concurrent.Outcome::Success(30))
  assert_eq(sub.poll(), None)

  let ug_some : @Concurrent.Outcome[Int32, String] = sref.update_some_and_get_async(v => {
      @Concurrent.Outcome::Success(Some(v + 10))
    },
  )
  assert_eq(ug_some, @Concurrent.Outcome::Success(40))
  assert_eq(sub.poll(), Some(40))

  sub.unsubscribe()
  assert_eq(sref.subscriber_count(), 0)
}

///|
async test "Queue effect parity: make, interrupt, collect, and into" {
  // Queue::make across all strategies
  let q_unbounded : @State.Queue[Int32, String] = @State.Queue::make()
  assert_eq(q_unbounded.capacity(), None)

  let q_bounded : @State.Queue[Int32, String] = @State.Queue::make(capacity=2)
  assert_eq(q_bounded.capacity(), Some(2))
  assert_true(q_bounded.try_offer(1))
  assert_true(q_bounded.try_offer(2))
  assert_false(q_bounded.try_offer(3))

  let q_drop : @State.Queue[Int32, String] = @State.Queue::make(
    capacity=2,
    strategy=Dropping,
  )
  assert_true(q_drop.try_offer(1))
  assert_true(q_drop.try_offer(2))
  assert_false(q_drop.try_offer(3))
  assert_eq(q_drop.take_all(), [1, 2])

  let q_slide : @State.Queue[Int32, String] = @State.Queue::make(
    capacity=2,
    strategy=Sliding,
  )
  assert_true(q_slide.try_offer(1))
  assert_true(q_slide.try_offer(2))
  assert_true(q_slide.try_offer(3))
  assert_eq(q_slide.take_all(), [2, 3])

  // Queue::interrupt drains buffered items first, then surfaces Failed(Cause::interrupt)
  let qi : @State.Queue[Int32, String] = @State.Queue::make()
  assert_true(qi.try_offer(10))
  assert_true(qi.try_offer(20))
  assert_true(qi.interrupt(reason=UserRequested("stop-now")))
  assert_false(qi.interrupt())
  assert_eq(qi.take(), @State.QueueItem::Value(10))
  assert_eq(qi.take(), @State.QueueItem::Value(20))
  match qi.take() {
    @State.QueueItem::Failed(cause) => {
      assert_true(cause.has_interrupt())
      assert_eq(cause.all_interrupts(), [UserRequested("stop-now")])
    }
    other => abort("expected Failed(Interrupt), got \{other}")
  }

  // Enqueue::interrupt + Dequeue::collect
  let qe : @State.Queue[Int32, String] = @State.Queue::make()
  let enq = qe.as_enqueue()
  let deq = qe.as_dequeue()
  assert_true(enq.try_offer(1))
  assert_true(enq.interrupt(reason=Shutdown("eof")))
  match deq.collect() {
    @State.QueueItem::Failed(cause) => assert_true(cause.has_interrupt())
    other =>
      abort("expected Failed(Interrupt) from Dequeue::collect, got \{other}")
  }

  // Queue::into on Success ends gracefully and collect gathers all items
  let q_ok : @State.Queue[Int32, String] = @State.Queue::make()
  let done_ok = q_ok.into(() => {
    ignore(q_ok.try_offer(7))
    ignore(q_ok.try_offer(8))
    @Concurrent.Outcome::Success("finished")
  })
  assert_true(done_ok)
  assert_eq(q_ok.collect(), @State.QueueItem::Value([7, 8]))

  // Queue::into on Failure fails the queue with domain error
  let q_fail : @State.Queue[Int32, String] = @State.Queue::make()
  let done_fail = q_fail.into(() => {
    let out : @Concurrent.Outcome[Unit, String] = @Concurrent.Outcome::Failure(
      "upstream-err",
    )
    out
  })
  assert_true(done_fail)
  match q_fail.collect() {
    @State.QueueItem::Failed(cause) =>
      assert_eq(cause.first_failure(), Some("upstream-err"))
    other => abort("expected Failed(upstream-err), got \{other}")
  }

  // Queue::into on raised exception records Defect
  let q_def : @State.Queue[Int32, String] = @State.Queue::make()
  let done_def = q_def.into(() => {
    raise Boom("crash")
    @Concurrent.Outcome::Success(())
  })
  assert_true(done_def)
  match q_def.collect() {
    @State.QueueItem::Failed(cause) => assert_true(cause.has_dies())
    other => abort("expected Failed(Defect), got \{other}")
  }
}

///|
async test "BackpressurePubSub effect parity: capacity, size, is_empty, is_full" {
  let unbounded : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::unbounded()
  assert_eq(unbounded.capacity(), None)
  assert_eq(unbounded.size(), 0)
  assert_true(unbounded.is_empty())
  assert_false(unbounded.is_full())

  let hub : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    2,
  ).with_replay(2)
  assert_eq(hub.capacity(), Some(2))
  assert_eq(hub.size(), 0)
  assert_true(hub.is_empty())
  assert_false(hub.is_full())

  // Replay-only buffer with 0 subscribers does not inflate live size
  assert_true(hub.try_publish(100))
  assert_eq(hub.size(), 0)
  assert_true(hub.is_empty())

  let fast = hub.subscribe()
  let slow = hub.subscribe()
  // Replayed item is not counted in live lag; drain replay first
  assert_eq(fast.poll(), Some(100))
  assert_eq(slow.poll(), Some(100))

  assert_true(hub.try_publish(1))
  assert_eq(hub.size(), 1)
  assert_false(hub.is_empty())
  assert_false(hub.is_full())

  // fast consumes 1, slow lags at 2 -> hub size reports slowest subscriber (2) and is_full == true
  assert_eq(fast.poll(), Some(1))
  assert_true(hub.try_publish(2))
  assert_eq(hub.size(), 2)
  assert_true(hub.is_full())

  assert_eq(slow.take_all(), [1, 2])
  assert_eq(fast.poll(), Some(2))
  assert_eq(hub.size(), 0)
  assert_true(hub.is_empty())
  assert_false(hub.is_full())

  fast.unsubscribe()
  slow.unsubscribe()
}

///|
async test "Waiter cancellation safety across Queue, PubSub, AsyncPool, and PartitionedSemaphore" {
  // 1. Queue: cancelled blocked offerer & cancelled blocked taker leave 0 leaked waiters and no lost item
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(1)
  assert_true(q.try_offer(1))
  @async.with_task_group(group => {
    let offer_task = group.spawn(() => q.offer(2))
    @async.pause()
    @async.pause()
    assert_eq(q.pending_offerers(), 1)
    offer_task.cancel()
    let _ = offer_task.try_wait()
  })
  assert_eq(q.pending_offerers(), 0)
  assert_eq(q.poll(), Some(1))

  let received : @State.Ref[@State.QueueItem[Int32, String]?] = @State.Ref::make(
    None,
  )
  @async.with_task_group(group => {
    let cancel_taker = group.spawn(() => q.take())
    @async.pause()
    @async.pause()
    assert_eq(q.pending_takers(), 1)
    cancel_taker.cancel()
    let _ = Some(cancel_taker.wait()) catch { _ => None }
    assert_eq(q.pending_takers(), 0)

    let live_taker = group.spawn(() => received.set(Some(q.take())))
    @async.pause()
    assert_true(q.offer(99))
    live_taker.wait()
  })
  assert_eq(received.get(), Some(@State.QueueItem::Value(99)))
  assert_eq(q.pending_takers(), 0)

  // 2. BackpressurePubSub: cancelled blocked publisher & cancelled blocked subscriber taker leave 0 leaked waiters
  let hub : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    1,
  )
  let sub = hub.subscribe()
  assert_true(hub.try_publish(10))
  @async.with_task_group(group => {
    let pub_task = group.spawn(() => hub.publish(20))
    @async.pause()
    @async.pause()
    assert_eq(hub.pending_publishers(), 1)
    pub_task.cancel()
    let _ = pub_task.try_wait()
  })
  assert_eq(hub.pending_publishers(), 0)
  assert_eq(sub.poll(), Some(10))

  let sub_got : @State.Ref[Int32?] = @State.Ref::make(None)
  @async.with_task_group(group => {
    let cancel_sub = group.spawn(() => sub.take())
    @async.pause()
    @async.pause()
    assert_eq(sub.pending_takers(), 1)
    cancel_sub.cancel()
    let _ = Some(cancel_sub.wait()) catch { _ => None }
    assert_eq(sub.pending_takers(), 0)

    let live_sub = group.spawn(() => sub_got.set(sub.take()))
    @async.pause()
    assert_true(hub.try_publish(30))
    live_sub.wait()
  })
  assert_eq(sub_got.get(), Some(30))
  assert_eq(sub.pending_takers(), 0)
  sub.unsubscribe()

  // 3. AsyncPool: cancelled waiter waiting on exhausted pool leaves 0 pending_waiters and no leaked item
  let created = @State.Ref::make(0)
  let destroyed = @State.Ref::make(0)
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
    max_size=1,
    acquire=() => {
      let id = created.update_and_get(v => v + 1)
      @Concurrent.Outcome::Success(id)
    },
    destroy=_ => destroyed.update(v => v + 1),
  )
  let hold_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let held_ready : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let next_got = @State.Ref::make(0)
  @async.with_task_group(group => {
    let holder = group.spawn(() => {
      let _ = pool.with_item(item => {
        ignore(held_ready.succeed(()))
        let _ = hold_gate.wait()
        @Concurrent.Outcome::Success(item)
      })
    })
    let _ = held_ready.wait()

    let cancelled_waiter = group.spawn(() => {
      pool.with_item(item => @Concurrent.Outcome::Success(item))
    })
    @async.pause()
    @async.pause()
    assert_eq(pool.stats().pending_waiters, 1)
    cancelled_waiter.cancel()
    let _ = Some(cancelled_waiter.wait()) catch { _ => None }
    assert_eq(pool.stats().pending_waiters, 0)

    let live_waiter = group.spawn(() => {
      match pool.with_item(item => @Concurrent.Outcome::Success(item)) {
        @Concurrent.Outcome::Success(v) => next_got.set(v)
        _ => ()
      }
    })
    @async.pause()
    assert_eq(pool.stats().pending_waiters, 1)
    ignore(hold_gate.succeed(()))
    holder.wait()
    live_waiter.wait()
  })
  assert_eq(next_got.get(), 1)
  assert_eq(created.get(), 1)
  assert_eq(pool.stats().pending_waiters, 0)
  assert_eq(pool.stats().in_use, 0)
  assert_eq(pool.shutdown(), 1)
  assert_eq(destroyed.get(), 1)

  // 4. PartitionedSemaphore: capacity + available alias + cancelled waiter leaves 0 leaked permits/keys
  let psem : @State.PartitionedSemaphore[String] = @State.PartitionedSemaphore::make(
    2,
  )
  assert_eq(psem.capacity(), 2)
  assert_eq(psem.available("k"), 2)
  assert_true(psem.try_acquire("k", 2))
  assert_eq(psem.available("k"), 0)

  @async.with_task_group(group => {
    let blocked = group.spawn(() => psem.acquire("k", 1))
    @async.pause()
    @async.pause()
    blocked.cancel()
    let _ = blocked.try_wait()
  })
  psem.release("k", 2)
  assert_eq(psem.available("k"), 2)
  assert_eq(psem.active_keys(), 0)
  assert_true(psem.try_acquire("k", 2))
  psem.release("k", 2)
  assert_eq(psem.active_keys(), 0)

  // 5. SubscriptionRef: cancelled waiter on internal mutex leaves state untouched and lock unblocked
  let sref = @State.SubscriptionRef::make(10)
  let lock_held : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let lock_release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let holder = group.spawn(() => {
      let _ : @Concurrent.Outcome[Int32, String] = sref.update_async(v => {
        ignore(lock_held.succeed(()))
        let _ = lock_release.wait()
        @Concurrent.Outcome::Success(v + 1)
      })
    })
    let _ = lock_held.wait()
    let waiter = group.spawn(() => sref.update(v => v + 100))
    @async.pause()
    @async.pause()
    waiter.cancel()
    let _ = Some(waiter.wait()) catch { _ => None }
    ignore(lock_release.succeed(()))
    holder.wait()
  })
  assert_eq(sref.get(), 11)
  assert_eq(sref.update_and_get(v => v + 1), 12)
}

///|
async test "Deterministic TestClock TTL and capacity eviction in Cache, ScopedCache, SubscriptionRef, and Resource" {
  let tc = @Concurrent.TestClock::make(start_ms=1_000L)
  let sync_clock = tc.as_clock()
  let async_clock = @Async.AsyncClock::from_test_clock(tc)

  // 1. Cache: deterministic TestClock TTL boundary + LRU capacity eviction
  let cache_loads = @State.Ref::make(0)
  let cache : @State.Cache[String, Int32, String] = @State.Cache::make(
    capacity=2,
    lookup=_k => {
      let id = cache_loads.update_and_get(v => v + 1)
      @Concurrent.Outcome::Success(id)
    },
    ttl_ms=50L,
    clock=Some(sync_clock),
  )
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success(1))
  assert_eq(cache.get("b"), @Concurrent.Outcome::Success(2))
  // Touch "a" so "b" is LRU, then insert "c" -> evicts "b"
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success(1))
  assert_eq(cache.get("c"), @Concurrent.Outcome::Success(3))
  assert_false(cache.contains("b"))
  assert_eq(cache.stats().evictions, 1L)

  // Advance 49ms -> still valid; +1ms (50ms total) -> expired
  ignore(tc.adjust(49L))
  assert_eq(cache.get_success("a"), Some(1))
  ignore(tc.adjust(1L))
  assert_eq(cache.get_success("a"), None)
  assert_eq(cache.entries().length(), 0)
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success(4))

  // 2. ScopedCache: entries/values (MRU-to-LRU), deterministic TestClock TTL + capacity eviction finalizers
  let released : Array[String] = []
  let sc_loads = @State.Ref::make(0)
  let sc : @State.ScopedCache[String, String, String] = @State.ScopedCache::make(
    capacity=2,
    lookup=(k, scope) => {
      let id = sc_loads.update_and_get(v => v + 1)
      let val = "\{k}-\{id}"
      ignore(
        scope.add_finalizer("sc-\{val}", _ => {
          released.push(val)
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success(val)
    },
    ttl=@Concurrent.Duration::millis(100L),
    clock=Some(sync_clock),
  )
  assert_eq(sc.get("k1"), @Concurrent.Outcome::Success("k1-1"))
  assert_eq(sc.get("k2"), @Concurrent.Outcome::Success("k2-2"))
  // MRU order: k2 then k1
  assert_eq(sc.entries(), [("k2", "k2-2"), ("k1", "k1-1")])
  assert_eq(sc.values(), ["k2-2", "k1-1"])

  // Inserting k3 evicts LRU (k1) and runs its finalizer immediately
  assert_eq(sc.get("k3"), @Concurrent.Outcome::Success("k3-3"))
  assert_eq(released, ["k1-1"])
  assert_eq(sc.values(), ["k3-3", "k2-2"])

  // Advance TestClock past TTL -> entries/values omit expired entries, reload runs old finalizer
  ignore(tc.adjust(100L))
  assert_eq(sc.entries(), [])
  assert_eq(sc.values(), [])
  assert_eq(sc.get("k2"), @Concurrent.Outcome::Success("k2-4"))
  assert_true(released.contains("k2-2"))
  ignore(sc.close())
  assert_eq(sc.entries(), [])
  assert_eq(sc.values(), [])

  // 3. SubscriptionRef with TestClock-driven timed updates and scoped auto-unsubscribe
  let sref = @State.SubscriptionRef::make(0)
  let observed : Array[Int32] = []
  let _ : (@Concurrent.Outcome[Unit, String], @Concurrent.Cause[String]) = @Async.with_async_scope(
    Sequential,
    5000,
    scope => {
      let sub = match sref.subscribe_scoped(scope) {
        Ok(s) => s
        Err(e) => abort(e)
      }
      assert_eq(sub.poll(), Some(0))
      @async.with_task_group(group => {
        group.spawn_bg(() => {
          ignore(async_clock.sleep_ms(25L))
          sref.update(v => v + 10)
          ignore(async_clock.sleep_ms(25L))
          sref.update(v => v + 20)
        })
        @async.pause()
        @async.pause()
        ignore(tc.adjust(25L))
        @async.pause()
        @async.pause()
        if sub.poll() is Some(v) {
          observed.push(v)
        }
        ignore(tc.adjust(25L))
        @async.pause()
        @async.pause()
        if sub.poll() is Some(v) {
          observed.push(v)
        }
      })
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(observed, [10, 30])
  assert_eq(sref.subscriber_count(), 0)

  // 4. Resource::auto_refresh on TestClock: deterministic ticks, old generation finalized, failure keeps previous value
  let gen_id = @State.Ref::make(0)
  let res_closed : Array[Int32] = []
  let _ : (@Concurrent.Outcome[Unit, String], @Concurrent.Cause[String]) = @Async.with_async_scope(
    Sequential,
    5000,
    scope => {
      @async.with_task_group(group => {
        let sched = @Schedule.StepSchedule::spaced(
          @Concurrent.Duration::millis(40L),
        ).both(@Schedule.StepSchedule::recurs(3))
        let res = match
          @State.Resource::auto_refresh(
            group,
            scope,
            gen_scope => {
              let id = gen_id.update_and_get(v => v + 1)
              if id == 2 {
                return @Concurrent.Outcome::Failure("transient-refresh-error")
              }
              ignore(
                gen_scope.add_finalizer("res-\{id}", _ => {
                  res_closed.push(id)
                  Ok(())
                }),
              )
              @Concurrent.Outcome::Success(id)
            },
            sched,
            clock=async_clock,
          ) {
          @Concurrent.Outcome::Success(r) => r
          _ => abort("expected Resource success")
        }
        assert_eq(res.get(), 1)
        // Tick 1 (40ms): attempt 2 fails -> value stays 1, gen 1 NOT closed
        @async.pause()
        @async.pause()
        ignore(tc.adjust(40L))
        @async.pause()
        @async.pause()
        assert_eq(res.get(), 1)
        assert_eq(res_closed, [])

        // Tick 2 (40ms): attempt 3 succeeds -> value becomes 3, gen 1 closed
        ignore(tc.adjust(40L))
        @async.pause()
        @async.pause()
        assert_eq(res.get(), 3)
        assert_eq(res_closed, [1])
        ignore(res.close())
      })
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(res_closed, [1, 3])
}
