///|
async test "Canonical aliases, ::make constructors, and SubscriptionRef extras" {
  // Canonical ::make aliases
  let r = @State.Ref::make(10)
  assert_eq(r.get(), 10)
  let psem : @State.PartitionedSemaphore[String] = @State.PartitionedSemaphore::make(
    1,
  )
  assert_eq(psem.available_permits("k"), 1)
  let ps : @State.PubSub[Int32] = @State.BackpressurePubSub::unbounded()
  let psub = ps.subscribe()
  assert_true(ps.try_publish(7))
  assert_eq(psub.poll(), Some(7))

  // SubscriptionRef::make + get_and_update_async, update_and_get_async, modify_some_async
  let sref = @State.SubscriptionRef::make(10)
  let sub = sref.subscribe()
  assert_eq(sub.take(), Some(10))

  // get_and_update_async returns previous value and broadcasts new value
  let prev : @Concurrent.Outcome[Int32, String] = sref.get_and_update_async(cur => {
    @Concurrent.Outcome::Success(cur + 5)
  })
  assert_eq(prev, @Concurrent.Outcome::Success(10))
  assert_eq(sref.get(), 15)

  // update_and_get_async returns new value and broadcasts new value
  let next : @Concurrent.Outcome[Int32, String] = sref.update_and_get_async(cur => {
    @Concurrent.Outcome::Success(cur * 2)
  })
  assert_eq(next, @Concurrent.Outcome::Success(30))
  assert_eq(sref.get(), 30)

  // modify_some_async returning None: NO state change and NO broadcast!
  let no_change : @Concurrent.Outcome[String, String] = sref.modify_some_async(cur => {
    if cur > 100 {
      @Concurrent.Outcome::Success(("big", Some(cur + 1)))
    } else {
      @Concurrent.Outcome::Success(("unchanged", None))
    }
  })
  assert_eq(no_change, @Concurrent.Outcome::Success("unchanged"))
  assert_eq(sref.get(), 30)

  // modify_some_async returning Some((b, next)): updates state AND broadcasts next!
  let changed : @Concurrent.Outcome[String, String] = sref.modify_some_async(cur => {
    @Concurrent.Outcome::Success(("was-\{cur}", Some(cur + 7)))
  })
  assert_eq(changed, @Concurrent.Outcome::Success("was-30"))
  assert_eq(sref.get(), 37)

  // modify_some_async returning Failure: NO state change and NO broadcast!
  let failed : @Concurrent.Outcome[String, String] = sref.modify_some_async(_cur => {
    @Concurrent.Outcome::Failure("boom")
  })
  assert_eq(failed, @Concurrent.Outcome::Failure("boom"))
  assert_eq(sref.get(), 37)

  // Subscriber must have seen ONLY [15, 30, 37] (not an extra 30 from modify_some None!)
  assert_eq(sub.take_all(), [15, 30, 37])
  sub.unsubscribe()
}

///|
async test "Queue and Dequeue clear, take_n, is_done, and await_completion" {
  // 1. clear drains buffered items and wakes parked offerers (tested on Queue and Dequeue).
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(2)
  let deq = q.as_dequeue()
  assert_eq(q.offer_all([1, 2][:]), [])
  let offered = @State.Ref::make(0)
  @async.with_task_group(group => {
    group.spawn_bg(() => if q.offer(3) { offered.update(x => x + 1) })
    group.spawn_bg(() => if q.offer(4) { offered.update(x => x + 1) })
    @async.pause()
    assert_eq(q.pending_offerers(), 2)
    let cleared = deq.clear()
    assert_eq(cleared, [1, 2])
  })
  assert_eq(offered.get(), 2)
  let cleared2 = q.clear()
  cleared2.sort()
  assert_eq(cleared2, [3, 4])
  assert_true(q.is_empty())

  // 2. take_n exact collection across bounded capacity + partial on end() + Done.
  let bq : @State.Queue[Int32, String] = @State.Queue::bounded(2)
  let bdeq = bq.as_dequeue()
  let batch : @State.Ref[@State.QueueItem[Array[Int32], String]] = @State.Ref::make(
    @State.QueueItem::Done,
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => batch.set(bdeq.take_n(4)))
    @async.pause()
    assert_eq(bq.offer_all([10, 20, 30, 40][:]), [])
  })
  assert_eq(batch.get(), @State.QueueItem::Value([10, 20, 30, 40]))

  // Partial take_n when ended before n items arrive
  let eq : @State.Queue[Int32, String] = @State.Queue::unbounded()
  assert_true(eq.try_offer(1))
  assert_true(eq.try_offer(2))
  assert_false(eq.is_done())
  assert_true(eq.end())
  // Still has buffered items -> NOT done yet!
  assert_false(eq.is_done())
  assert_eq(eq.take_n(5), @State.QueueItem::Value([1, 2]))
  assert_true(eq.is_done())
  assert_eq(eq.take_n(5), @State.QueueItem::Done)

  // Partial take_n when failed before n items arrive
  let fq : @State.Queue[Int32, String] = @State.Queue::unbounded()
  assert_true(fq.try_offer(77))
  assert_true(fq.fail("upstream"))
  assert_eq(fq.take_n(3), @State.QueueItem::Value([77]))
  assert_true(fq.is_done())
  assert_eq(
    fq.take_n(3),
    @State.QueueItem::Failed(@Concurrent.Cause::fail("upstream")),
  )

  // 3. await_completion wakes on end+drain and handles cancellation cleanly via defer.
  let cq : @State.Queue[Int32, String] = @State.Queue::unbounded()
  let cdeq = cq.as_dequeue()
  assert_true(cq.try_offer(42))
  // Cancel 50 await_completion waiters first to verify clean defer removal.
  @async.with_task_group(group => {
    for _ in 0..<50 {
      let t = group.spawn(allow_failure=true, () => cq.await_completion())
      @async.pause()
      t.cancel()
      let _ = t.wait() catch { _ => false }
    }
  })
  let completed_q = @State.Ref::make(false)
  let completed_d = @State.Ref::make(false)
  @async.with_task_group(group => {
    group.spawn_bg(() => completed_q.set(cq.await_completion()))
    group.spawn_bg(() => completed_d.set(cdeq.await_completion()))
    @async.pause()
    assert_true(cq.end())
    @async.pause()
    // Not done until buffered item 42 is drained!
    assert_false(cq.is_done())
    assert_false(completed_q.get())
    assert_eq(cq.poll(), Some(42))
  })
  assert_true(cq.is_done())
  assert_true(cdeq.is_done())
  assert_true(completed_q.get())
  assert_true(completed_d.get())
}

///|
async test "AsyncPool target_utilization idle retention, Pool alias, and use_item" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let next_id = @State.Ref::make(0)
  let destroyed : Array[Int32] = []
  let pool : @State.Pool[Int32, String] = @State.AsyncPool::make(
    max_size=6,
    min_size=1,
    idle_ttl_ms=50L,
    target_utilization=0.5,
    clock=Some(clock),
    acquire=() => {
      let id = next_id.update_and_get(x => x + 1)
      @Concurrent.Outcome::Success(id)
    },
    destroy=id => destroyed.push(id),
  )

  // Populate 6 items in pool via scoped acquisition, then release all 6 so all 6 are idle.
  let warm_scope = @Async.AsyncScope::make()
  for _ in 0..<6 {
    assert_true(pool.get_scoped(warm_scope).is_success())
  }
  assert_eq(pool.stats().in_use, 6)
  ignore(warm_scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(pool.stats().idle, 6)
  assert_eq(pool.stats().in_use, 0)

  // Hold 2 items in_use (leaving 4 idle). With target_utilization=0.5, desired total_live = ceil(2/0.5) = 4
  // (2 in_use + 2 idle). Advancing past idle_ttl_ms should reap ONLY 2 idle items!
  let hold_scope = @Async.AsyncScope::make()
  assert_true(pool.get_scoped(hold_scope).is_success())
  assert_true(pool.get_scoped(hold_scope).is_success())
  assert_eq(pool.stats().in_use, 2)
  assert_eq(pool.stats().idle, 4)

  // Test use_item alias before advancing clock (reuses a fresh idle item)
  let used : @Concurrent.Outcome[Int32, String] = pool.use_item(item => {
    @Concurrent.Outcome::Success(item * 10)
  })
  assert_true(used.is_success())
  assert_eq(pool.stats().in_use, 2)
  assert_eq(pool.stats().idle, 4)

  // Advance past idle_ttl_ms: target_utilization=0.5 retains ceil(2/0.5) = 4 total live
  // (2 in_use + 2 idle) and reaps ONLY 2 excess idle items!
  clock.advance_ms(100L)
  let reaped1 = pool.reap_idle(clock.now_ms())
  assert_eq(reaped1, 2)
  assert_eq(pool.stats().in_use, 2)
  assert_eq(pool.stats().idle, 2)

  // Release the 2 held items -> in_use=0, idle=4. After TTL, reap_idle shrinks down to min_size=1!
  ignore(hold_scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(pool.stats().in_use, 0)
  assert_eq(pool.stats().idle, 4)
  clock.advance_ms(100L)
  let reaped2 = pool.reap_idle(clock.now_ms())
  assert_eq(reaped2, 3)
  assert_eq(pool.stats().idle, 1)
  assert_eq(destroyed.length(), 5)
  ignore(pool.shutdown())
}

///|
async test "Cache::make_with positive & negative TTL caching, get_option, keys/values/entries" {
  let clock = @Concurrent.Clock::fake(start_ms=5000L)
  let calls : Map[String, Int32] = Map([])
  let fail_transient = @State.Ref::make(true)

  let cache : @State.Cache[String, Int32, String] = @State.Cache::make_with(
    capacity=4,
    clock=Some(clock),
    lookup=k => {
      let n = match calls.get(k) {
        Some(c) => c + 1
        None => 1
      }
      calls[k] = n
      if k == "flaky" && fail_transient.get() {
        @Concurrent.Outcome::Failure("temp-err-\{n}")
      } else {
        @Concurrent.Outcome::Success(n * 100)
      }
    },
    time_to_live=(exit, k) => {
      if k == "nocache" {
        @Concurrent.Duration::zero()
      } else if exit.is_success() {
        @Concurrent.Duration::millis(1000L)
      } else {
        // Short negative caching TTL for transient failures
        @Concurrent.Duration::millis(50L)
      }
    },
  )

  // 1. Positive caching (long TTL = 1000ms)
  assert_eq(cache.get("ok"), @Concurrent.Outcome::Success(100))
  assert_eq(cache.get_success("ok"), Some(100))
  clock.advance_ms(500L)
  assert_eq(cache.get_success("ok"), Some(100))
  assert_eq(calls.get("ok"), Some(1))

  // 2. Negative caching (short TTL = 50ms)
  assert_eq(cache.get("flaky"), @Concurrent.Outcome::Failure("temp-err-1"))
  assert_eq(calls.get("flaky"), Some(1))
  assert_true(cache.contains("flaky"))
  // get_option returns None for negatively cached failures
  assert_eq(cache.get_success("flaky"), None)
  // Within 50ms, get("flaky") serves the negatively cached failure WITHOUT invoking lookup again!
  clock.advance_ms(30L)
  assert_eq(cache.get("flaky"), @Concurrent.Outcome::Failure("temp-err-1"))
  assert_eq(calls.get("flaky"), Some(1))
  // After 50ms elapses, negative cache expires and lookup runs again (now succeeding!)
  fail_transient.set(false)
  clock.advance_ms(25L)
  assert_eq(cache.get("flaky"), @Concurrent.Outcome::Success(200))
  assert_eq(calls.get("flaky"), Some(2))
  assert_eq(cache.get_success("flaky"), Some(200))

  // 3. Duration::zero() => do NOT cache!
  assert_eq(cache.get("nocache"), @Concurrent.Outcome::Success(100))
  assert_false(cache.contains("nocache"))
  assert_eq(cache.get_success("nocache"), None)
  assert_eq(cache.get("nocache"), @Concurrent.Outcome::Success(200))
  assert_eq(calls.get("nocache"), Some(2))

  // 4. keys / values / entries skip expired entries
  // Currently "ok" was cached at t=5000 (expires at 6000), "flaky" at t=5555 (expires at 6555).
  assert_eq(cache.keys(), ["flaky", "ok"])
  assert_eq(cache.values(), [200, 100])
  assert_eq(cache.entries(), [("flaky", 200), ("ok", 100)])

  // Advance to t=6100 -> "ok" expired, only "flaky" remains!
  clock.advance_ms(545L)
  assert_eq(cache.keys(), ["flaky"])
  assert_eq(cache.values(), [200])
  assert_eq(cache.entries(), [("flaky", 200)])
  assert_eq(cache.get_success("ok"), None)
}

///|
async test "ScopedCache finalizers on LRU eviction, TTL expiration, refresh, invalidate, close, and leader cancel" {
  let clock = @Concurrent.Clock::fake(start_ms=10_000L)
  let acquired = @State.Ref::make(0)
  let finalized : Array[String] = []

  let sc : @State.ScopedCache[String, String, String] = @State.ScopedCache::make(
    capacity=2,
    ttl=@Concurrent.Duration::millis(100L),
    clock=Some(clock),
    lookup=(k, entry_scope) => {
      let gen = acquired.update_and_get(x => x + 1)
      let tag = "\{k}#\{gen}"
      ignore(
        entry_scope.add_finalizer(tag, _exit => {
          finalized.push(tag)
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success(tag)
    },
  )

  // 1. Load "a" (#1) and "b" (#2)
  assert_eq(sc.get("a"), @Concurrent.Outcome::Success("a#1"))
  assert_eq(sc.get("b"), @Concurrent.Outcome::Success("b#2"))
  assert_eq(sc.size(), 2)
  assert_eq(finalized, [])

  // Touch "a" via get_option so "b" is LRU, then load "c" (#3) -> "b#2" evicted & finalized!
  assert_eq(sc.get_success("a"), Some("a#1"))
  assert_eq(sc.get("c"), @Concurrent.Outcome::Success("c#3"))
  assert_false(sc.contains("b"))
  assert_true(sc.contains("a"))
  assert_true(sc.contains("c"))
  assert_eq(finalized, ["b#2"])
  assert_eq(sc.stats().evictions, 1L)

  // 2. Refresh "a": acquires "a#4" in fresh scope, swaps in, and finalizes "a#1"!
  assert_eq(sc.refresh("a"), @Concurrent.Outcome::Success("a#4"))
  assert_eq(sc.get_success("a"), Some("a#4"))
  assert_eq(finalized, ["b#2", "a#1"])

  // 3. TTL expiration: advance 150ms -> get("a") finalizes expired "a#4" and loads "a#5"!
  clock.advance_ms(150L)
  assert_eq(sc.get("a"), @Concurrent.Outcome::Success("a#5"))
  assert_true(finalized.contains("a#4"))

  // 4. invalidate("a") removes "a#5" and runs its finalizer!
  assert_true(sc.invalidate("a"))
  assert_false(sc.contains("a"))
  assert_true(finalized.contains("a#5"))

  // 5. invalidate_all and close finalize all remaining scopes (including expired "c#3")
  assert_eq(sc.invalidate_all(), 1)
  assert_true(finalized.contains("c#3"))
  assert_eq(sc.get("d"), @Concurrent.Outcome::Success("d#6"))
  assert_eq(sc.get("e"), @Concurrent.Outcome::Success("e#7"))
  let closed_count = sc.close()
  assert_eq(closed_count, 2)
  assert_true(finalized.contains("d#6"))
  assert_true(finalized.contains("e#7"))
  assert_true(sc.get("f").is_interrupted())

  // 6. Leader cancellation safety:
  // Leader registers a partial finalizer then sleeps; follower joins singleflight;
  // leader is cancelled -> partial scope finalized, in_flight=0, follower wakes cleanly!
  let cancel_finalized : Array[String] = []
  let cancel_calls = @State.Ref::make(0)
  let leader_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let leader_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let csc : @State.ScopedCache[String, String, String] = @State.ScopedCache::new(
    capacity=4,
    lookup=(k, entry_scope) => {
      let gen = cancel_calls.update_and_get(x => x + 1)
      let tag = "\{k}#\{gen}"
      ignore(
        entry_scope.add_finalizer(tag, _exit => {
          cancel_finalized.push(tag)
          Ok(())
        }),
      )
      if gen == 1 {
        ignore(leader_started.succeed(()))
        ignore(leader_gate.wait())
      }
      @Concurrent.Outcome::Success(tag)
    },
  )
  let follower_out : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::make(
    @Concurrent.Outcome::Failure("unset"),
  )
  @async.with_task_group(group => {
    let leader = group.spawn(allow_failure=true, () => csc.get("slow"))
    ignore(leader_started.wait())
    group.spawn_bg(() => follower_out.set(csc.get("slow")))
    @async.pause()
    @async.pause()
    assert_eq(csc.stats().in_flight, 1)
    leader.cancel()
    @async.pause()
    @async.pause()
    // The shared lookup stays alive for the waiting follower (Effect
    // `ScopedCache.get`): nothing finalized, flight still registered.
    assert_eq(cancel_finalized, [])
    assert_eq(csc.stats().in_flight, 1)
    ignore(leader_gate.succeed(()))
    let leader_res = leader.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
    }
    // The leader still observes its own cancellation.
    assert_true(leader_res.is_interrupted())
  })
  assert_eq(follower_out.get(), @Concurrent.Outcome::Success("slow#1"))
  assert_eq(csc.stats().in_flight, 0)
  assert_eq(cancel_finalized, [])
  // The follower's value was cached: no second acquisition.
  assert_eq(csc.get("slow"), @Concurrent.Outcome::Success("slow#1"))
  assert_eq(cancel_calls.get(), 1)
  assert_eq(csc.close(), 1)
  assert_eq(cancel_finalized, ["slow#1"])
}

///|
async test "ScopedCache leader cancel without followers finalizes the partial entry scope" {
  let finalized : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let calls = @State.Ref::make(0)
  let csc : @State.ScopedCache[String, String, String] = @State.ScopedCache::new(
    capacity=4,
    lookup=(k, entry_scope) => {
      let gen = calls.update_and_get(x => x + 1)
      let tag = "\{k}#\{gen}"
      ignore(
        entry_scope.add_finalizer(tag, _exit => {
          finalized.push(tag)
          Ok(())
        }),
      )
      if gen == 1 {
        ignore(started.succeed(()))
        ignore(gate.wait())
      }
      @Concurrent.Outcome::Success(tag)
    },
  )
  @async.with_task_group(group => {
    let leader = group.spawn(allow_failure=true, () => csc.get("k"))
    ignore(started.wait())
    leader.cancel()
    let res = leader.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
    }
    assert_true(res.is_interrupted())
  })
  assert_eq(finalized, ["k#1"])
  assert_eq(csc.stats().in_flight, 0)
  assert_eq(csc.get("k"), @Concurrent.Outcome::Success("k#2"))
  assert_eq(csc.close(), 1)
  assert_eq(finalized, ["k#1", "k#2"])
}

///|
async test "ScopedCache lookup invalidated mid-flight still answers its callers" {
  let finalized : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let calls = @State.Ref::make(0)
  let csc : @State.ScopedCache[String, String, String] = @State.ScopedCache::new(
    capacity=4,
    lookup=(k, entry_scope) => {
      let gen = calls.update_and_get(x => x + 1)
      let tag = "\{k}#\{gen}"
      ignore(
        entry_scope.add_finalizer(tag, _exit => {
          finalized.push(tag)
          Ok(())
        }),
      )
      if gen == 1 {
        ignore(started.succeed(()))
        ignore(gate.wait())
      }
      @Concurrent.Outcome::Success(tag)
    },
  )
  let follower_out : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::make(
    @Concurrent.Outcome::Failure("unset"),
  )
  let leader_out : @State.Ref[@Concurrent.Outcome[String, String]] = @State.Ref::make(
    @Concurrent.Outcome::Failure("unset"),
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => leader_out.set(csc.get("k")))
    ignore(started.wait())
    group.spawn_bg(() => follower_out.set(csc.get("k")))
    @async.pause()
    @async.pause()
    ignore(csc.invalidate("k"))
    ignore(gate.succeed(()))
  })
  // Like Effect, the invalidated lookup still answers the leader and its
  // follower, but the cache forgets the value and releases its entry scope.
  assert_eq(leader_out.get(), @Concurrent.Outcome::Success("k#1"))
  assert_eq(follower_out.get(), @Concurrent.Outcome::Success("k#1"))
  assert_eq(finalized, ["k#1"])
  assert_eq(csc.get("k"), @Concurrent.Outcome::Success("k#2"))
  assert_eq(csc.close(), 1)
  assert_eq(finalized, ["k#1", "k#2"])
}

///|
async test "Resource manual and auto_refresh on TestClock with clean scope shutdown" {
  // 1. Resource::manual
  let man_scope = @Async.AsyncScope::make()
  let man_gen = @State.Ref::make(0)
  let man_closed : Array[String] = []
  let man_fail = @State.Ref::make(false)

  let man_res = match
    @State.Resource::manual(man_scope, gen_scope => {
      let g = man_gen.update_and_get(x => x + 1)
      let tag = "v\{g}"
      ignore(
        gen_scope.add_finalizer(tag, _exit => {
          man_closed.push(tag)
          Ok(())
        }),
      )
      if man_fail.get() {
        @Concurrent.Outcome::Failure("acquire-fail-\{g}")
      } else {
        @Concurrent.Outcome::Success(tag)
      }
    }) {
    Success(r) => r
    _ => fail("manual acquire failed")
  }
  assert_eq(man_res.get(), "v1")
  assert_eq(man_res.refresh_count(), 0)
  assert_eq(man_closed, [])

  // Manual refresh swaps in v2 and closes v1
  assert_eq(man_res.refresh(), @Concurrent.Outcome::Success("v2"))
  assert_eq(man_res.get(), "v2")
  assert_eq(man_res.refresh_count(), 1)
  assert_eq(man_closed, ["v1"])

  // Failed refresh closes failed child scope v3 and keeps v2 live!
  man_fail.set(true)
  assert_eq(man_res.refresh(), @Concurrent.Outcome::Failure("acquire-fail-3"))
  assert_eq(man_res.get(), "v2")
  assert_eq(man_res.refresh_count(), 1)
  assert_eq(man_closed, ["v1", "v3"])

  let cfs = man_res.close()
  assert_true(cfs.is_empty())
  assert_eq(man_closed, ["v1", "v3", "v2"])
  ignore(man_scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))

  // 2. Resource::auto_refresh driven deterministically by TestClock
  let tc = @Concurrent.TestClock::make(start_ms=0L)
  let aclock = @Async.AsyncClock::from_test_clock(tc)
  let auto_scope = @Async.AsyncScope::make()
  let auto_gen = @State.Ref::make(0)
  let auto_closed : Array[String] = []
  let sched = @Schedule.StepSchedule::spaced(@Concurrent.Duration::millis(100L))

  @async.with_task_group(group => {
    let auto_out : @Concurrent.Outcome[@State.Resource[String, String], String] = @State.Resource::auto_refresh(
      group,
      auto_scope,
      gen_scope => {
        let g = auto_gen.update_and_get(x => x + 1)
        let tag = "gen-\{g}"
        ignore(
          gen_scope.add_finalizer(tag, _exit => {
            auto_closed.push(tag)
            Ok(())
          }),
        )
        @Concurrent.Outcome::Success(tag)
      },
      sched,
      clock=aclock,
    )
    let auto_res = match auto_out {
      Success(r) => r
      _ => fail("auto_refresh failed")
    }

    // Let background loop register its first sleep on TestClock.
    @async.pause()
    assert_eq(auto_res.get(), "gen-1")
    assert_eq(auto_res.refresh_count(), 0)
    assert_eq(tc.pending_count(), 1)

    // Tick 1 at t=100ms -> gen-2 installed, gen-1 closed!
    ignore(tc.adjust(100L))
    for _ in 0..<20 {
      if auto_res.refresh_count() == 1 && tc.pending_count() == 1 {
        break
      }
      @async.pause()
    }
    assert_eq(auto_res.get(), "gen-2")
    assert_eq(auto_res.refresh_count(), 1)
    assert_eq(auto_closed, ["gen-1"])
    assert_eq(tc.pending_count(), 1)

    // Tick 2 at t=200ms -> gen-3 installed, gen-2 closed!
    ignore(tc.adjust(100L))
    for _ in 0..<20 {
      if auto_res.refresh_count() == 2 && tc.pending_count() == 1 {
        break
      }
      @async.pause()
    }
    assert_eq(auto_res.get(), "gen-3")
    assert_eq(auto_res.refresh_count(), 2)
    assert_eq(auto_closed, ["gen-1", "gen-2"])

    // Closing owner scope stops background refresher (0 TestClock waiters) and closes gen-3!
    let scope_fs = auto_scope.close_sequential(
      @Concurrent.ExitStatus::Succeeded,
      500,
    )
    assert_true(scope_fs.is_empty())
    assert_eq(tc.pending_count(), 0)
    assert_eq(auto_closed, ["gen-1", "gen-2", "gen-3"])
  })
}

///|
async test "Dequeue::map, Enqueue::contramap, and PubSubSubscription::take_between" {
  // 1. Covariant Dequeue::map across poll, peek, take, take_up_to, take_all, take_n, take_between, clear
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  let eq : @State.Enqueue[String, String] = q
    .as_enqueue()
    .contramap(s => s.length())
  let dq : @State.Dequeue[String, String] = q
    .as_dequeue()
    .map(n => n * 10)
    .map(n => "len*10=\{n}")

  assert_true(eq.try_offer("ab")) // 2 -> "len*10=20"
  assert_true(eq.offer("abcd")) // 4 -> "len*10=40"
  assert_eq(eq.offer_all(["a", "abc", "abcde"][:]), []) // 1, 3, 5
  assert_eq(eq.size(), 5)
  assert_eq(dq.size(), 5)
  assert_eq(dq.peek(), Some("len*10=20"))
  assert_eq(dq.poll(), Some("len*10=20"))
  assert_eq(dq.take(), @State.QueueItem::Value("len*10=40"))
  assert_eq(dq.take_up_to(1), ["len*10=10"])
  assert_eq(dq.take_n(2), @State.QueueItem::Value(["len*10=30", "len*10=50"]))
  assert_true(dq.is_empty())

  // take_between & take_all & clear on mapped Dequeue
  assert_eq(eq.offer_all(["x", "xx", "xxx"][:]), [])
  assert_eq(
    dq.take_between(2, 2),
    @State.QueueItem::Value(["len*10=10", "len*10=20"]),
  )
  assert_eq(dq.take_all(), ["len*10=30"])
  assert_true(eq.try_offer("zzzz"))
  assert_eq(dq.clear(), ["len*10=40"])

  // Contramapped Enqueue::offer_all on Dropping queue returns unaccepted original B items!
  let drop_q : @State.Queue[Int32, String] = @State.Queue::dropping(2)
  let drop_eq : @State.Enqueue[String, String] = drop_q
    .as_enqueue()
    .contramap(s => s.length())
  let rejected = drop_eq.offer_all(["one", "two", "three", "four"][:])
  assert_eq(rejected, ["three", "four"])
  assert_eq(drop_q.as_dequeue().take_all(), [3, 3])

  // Graceful end propagates through mapped Dequeue
  assert_true(eq.end())
  assert_eq(dq.take(), @State.QueueItem::Done)
  assert_true(dq.is_done())

  // 2. PubSubSubscription::take_between (buffered, incremental > capacity, and early stop on shutdown/unsub)
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    2,
  )
  let sub = ps.subscribe()
  assert_true(ps.try_publish(1))
  assert_true(ps.try_publish(2))
  // Buffered fast-path
  assert_eq(sub.take_between(1, 2), [1, 2])
  // Invalid bounds
  assert_eq(sub.take_between(3, 2), [])
  assert_eq(sub.take_between(0, 0), [])

  // Incremental take_between where min (4) > subscriber_capacity (2) must not deadlock!
  let collected : Array[Int32] = []
  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      let batch = sub.take_between(4, 5)
      for x in batch {
        collected.push(x)
      }
    })
    @async.pause()
    assert_true(ps.publish(10))
    assert_true(ps.publish(20))
    assert_true(ps.publish(30))
    assert_true(ps.publish(40))
  })
  assert_eq(collected, [10, 20, 30, 40])

  // Early stop on unsubscribe returns items collected so far
  let partial : Array[Int32] = []
  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      let batch = sub.take_between(3, 5)
      for x in batch {
        partial.push(x)
      }
    })
    @async.pause()
    assert_true(ps.publish(99))
    @async.pause()
    sub.unsubscribe()
  })
  assert_eq(partial, [99])
  assert_eq(sub.take_between(1, 2), [])
}

///|
async test "AsyncPool::make_duration and Cache::invalidate_when" {
  // 1. AsyncPool::make_duration with Duration idle_ttl on fake clock
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let created = @State.Ref::make(0)
  let destroyed : Array[Int32] = []
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::make_duration(
    max_size=4,
    min_size=1,
    idle_ttl=@Concurrent.Duration::millis(100L),
    clock=Some(clock),
    acquire=() => {
      @Concurrent.Outcome::Success(created.update_and_get(x => x + 1))
    },
    destroy=item => destroyed.push(item),
  )

  // Acquire 2 items concurrently so both are created and then returned to idle
  let scope = @Async.AsyncScope::make()
  let a = pool.get_scoped(scope)
  let b = pool.get_scoped(scope)
  assert_eq(a, @Concurrent.Outcome::Success(1))
  assert_eq(b, @Concurrent.Outcome::Success(2))
  ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  assert_eq(pool.stats().idle, 2)

  // Before TTL (50ms) -> nothing reaped
  clock.advance_ms(50L)
  assert_eq(pool.reap_idle(clock.now_ms()), 0)

  // After TTL (120ms) -> 1 idle item reaped, 1 retained by min_size=1
  clock.advance_ms(70L)
  assert_eq(pool.reap_idle(clock.now_ms()), 1)
  assert_eq(destroyed.length(), 1)
  assert_eq(pool.stats().idle, 1)
  assert_eq(pool.shutdown(), 1)

  // 2. Cache::invalidate_when removes matching keys and returns count
  let cache : @State.Cache[String, Int32, String] = @State.Cache::make(
    capacity=10,
    lookup=k => @Concurrent.Outcome::Success(k.length()),
  )
  cache.set("user:1", 1)
  cache.set("user:2", 2)
  cache.set("session:1", 10)
  cache.set("session:2", 20)
  assert_eq(cache.size(), 4)
  assert_eq(cache.invalidate_keys_when(k => k.has_prefix("session:")), 2)
  assert_eq(cache.size(), 2)
  assert_false(cache.contains("session:1"))
  assert_false(cache.contains("session:2"))
  assert_true(cache.contains("user:1"))
  assert_true(cache.contains("user:2"))
  assert_eq(cache.invalidate_keys_when(k => k.has_prefix("missing:")), 0)
}

///|
async test "ScopedCache::make_with dynamic TTL, zero-TTL immediate close, keys, and invalidate_when" {
  let clock = @Concurrent.Clock::fake(start_ms=20_000L)
  let acquired = @State.Ref::make(0)
  let finalized : Array[String] = []
  let fail_flaky = @State.Ref::make(true)

  let sc : @State.ScopedCache[String, String, String] = @State.ScopedCache::make_with(
    capacity=6,
    clock=Some(clock),
    lookup=(k, entry_scope) => {
      let gen = acquired.update_and_get(x => x + 1)
      let tag = "\{k}#\{gen}"
      ignore(
        entry_scope.add_finalizer(tag, _exit => {
          finalized.push(tag)
          Ok(())
        }),
      )
      if k == "flaky" && fail_flaky.get() {
        @Concurrent.Outcome::Failure("err-\{gen}")
      } else {
        @Concurrent.Outcome::Success(tag)
      }
    },
    time_to_live=(exit, k) => {
      if k == "ephemeral" {
        @Concurrent.Duration::zero()
      } else if !exit.is_success() {
        @Concurrent.Duration::millis(40L)
      } else if k.has_prefix("short:") {
        @Concurrent.Duration::millis(50L)
      } else {
        @Concurrent.Duration::millis(500L)
      }
    },
  )

  // 1. Zero-TTL stores with expiresAt = now (Effect ScopedCache parity):
  // expired immediately on next access and its scope closes once drained.
  assert_eq(sc.get("ephemeral"), @Concurrent.Outcome::Success("ephemeral#1"))
  assert_eq(sc.size(), 1)
  assert_eq(sc.get_option("ephemeral"), @Concurrent.Outcome::Success(None))
  assert_false(sc.contains("ephemeral"))
  assert_eq(sc.get_success("ephemeral"), None)
  assert_eq(finalized, ["ephemeral#1"])

  // 2. Per-key dynamic positive TTLs + keys()
  assert_eq(sc.get("short:a"), @Concurrent.Outcome::Success("short:a#2"))
  assert_eq(sc.get("long:b"), @Concurrent.Outcome::Success("long:b#3"))
  assert_eq(sc.get("long:c"), @Concurrent.Outcome::Success("long:c#4"))
  assert_eq(sc.keys(), ["long:c", "long:b", "short:a"])

  // 3. Negative caching: failed lookup's partial scope is closed immediately,
  // failure is cached for 40ms without calling lookup again, then expires!
  assert_eq(sc.get("flaky"), @Concurrent.Outcome::Failure("err-5"))
  assert_eq(finalized, ["ephemeral#1", "flaky#5"])
  assert_true(sc.contains("flaky"))
  assert_eq(sc.get_success("flaky"), None)
  clock.advance_ms(20L)
  // Still negatively cached (no new lookup!)
  assert_eq(sc.get("flaky"), @Concurrent.Outcome::Failure("err-5"))
  assert_eq(acquired.get(), 5)
  // Advance past 40ms -> negative entry expires, lookup succeeds now!
  fail_flaky.set(false)
  clock.advance_ms(25L)
  assert_eq(sc.get("flaky"), @Concurrent.Outcome::Success("flaky#6"))
  assert_eq(sc.get_success("flaky"), Some("flaky#6"))

  // 4. Advance past short:a's 50ms TTL (total elapsed = 65ms): keys() excludes expired "short:a"
  clock.advance_ms(20L)
  assert_eq(sc.keys(), ["flaky", "long:c", "long:b"])

  // 5. invalidate_when removes matching entries and closes their scopes under protect_from_cancel!
  assert_eq(sc.invalidate_keys_when(k => k.has_prefix("long:")), 2)
  assert_false(sc.contains("long:b"))
  assert_false(sc.contains("long:c"))
  assert_true(sc.contains("flaky"))
  assert_true(finalized.contains("long:b#3"))
  assert_true(finalized.contains("long:c#4"))
  assert_false(finalized.contains("flaky#6"))
  assert_eq(sc.keys(), ["flaky"])

  // Clean close finalizes remaining "flaky#6" (and expired "short:a#2" if not yet drained)
  ignore(sc.close())
  assert_true(finalized.contains("flaky#6"))
  assert_true(finalized.contains("short:a#2"))
  assert_eq(sc.keys(), [])
}
