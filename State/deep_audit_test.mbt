///|
async fn sa_settle() -> Unit noraise {
  for _ in 0..<20 {
    @async.pause()
  }
}

///|
async test "deep audit cache leader cancel without followers interrupts lookup" {
  let log : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let calls : @State.Ref[Int32] = @State.Ref::new(0)
  let cache : @State.Cache[String, String, String] = @State.Cache::new(
    capacity=4,
    lookup=k => {
      calls.update(x => x + 1)
      ignore(started.succeed(()))
      match gate.wait() {
        ExitSuccess(_) => @Concurrent.Outcome::Success("v:" + k)
        ExitFailure(_) => {
          log.push("lookup-cancelled")
          @Concurrent.Outcome::Interrupted(UserRequested("x"))
        }
      }
    },
  )
  @async.with_task_group(g => {
    let t = g.spawn(allow_failure=true, () => cache.get("k"))
    ignore(started.wait())
    assert_eq(cache.stats().in_flight, 1)
    t.cancel()
    let out = t.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("c"))
    }
    assert_true(out.is_interrupted())
  })
  assert_eq(log, ["lookup-cancelled"])
  assert_eq(cache.stats().in_flight, 0)
  assert_eq(cache.size(), 0)
  // with_timeout around get is honoured promptly
  let r = @async.with_timeout_opt(50, () => cache.get("k2"))
  assert_true(r is (None | Some(Interrupted(_))))
  assert_eq(log, ["lookup-cancelled", "lookup-cancelled"])
  assert_eq(cache.stats().in_flight, 0)
  // a later get starts a fresh lookup
  ignore(gate.succeed(()))
  assert_eq(cache.get("k"), @Concurrent.Outcome::Success("v:k"))
  assert_eq(calls.get(), 3)
}

///|
async test "deep audit cache leader cancel keeps lookup while follower waits, then aborts" {
  let log : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let cache : @State.Cache[String, String, String] = @State.Cache::new(
    capacity=4,
    lookup=k => {
      ignore(started.succeed(()))
      match gate.wait() {
        ExitSuccess(_) => @Concurrent.Outcome::Success("v:" + k)
        ExitFailure(_) => {
          log.push("lookup-cancelled")
          @Concurrent.Outcome::Interrupted(UserRequested("x"))
        }
      }
    },
  )
  @async.with_task_group(g => {
    let leader = g.spawn(allow_failure=true, () => cache.get("k"))
    ignore(started.wait())
    let follower = g.spawn(allow_failure=true, () => cache.get("k"))
    sa_settle()
    leader.cancel()
    sa_settle()
    // the lookup is still alive for the follower
    assert_eq(log, [])
    assert_eq(cache.stats().in_flight, 1)
    follower.cancel()
    sa_settle()
    assert_eq(log, ["lookup-cancelled"])
    assert_eq(cache.stats().in_flight, 0)
    let _ = leader.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("c"))
    }
    let fo = follower.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("c"))
    }
    assert_true(fo.is_interrupted())
  })
  assert_eq(cache.size(), 0)
}

///|
async test "deep audit cache refresh cancel interrupts lookup and keeps old value" {
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gen : @State.Ref[Int32] = @State.Ref::new(0)
  let log : Array[String] = []
  let cache : @State.Cache[String, Int32, String] = @State.Cache::new(
    capacity=4,
    lookup=_k => {
      let n = gen.update_and_get(x => x + 1)
      if n == 1 {
        return @Concurrent.Outcome::Success(n)
      }
      ignore(started.succeed(()))
      match gate.wait() {
        ExitSuccess(_) => @Concurrent.Outcome::Success(n)
        ExitFailure(_) => {
          log.push("refresh-cancelled")
          @Concurrent.Outcome::Interrupted(UserRequested("x"))
        }
      }
    },
  )
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success(1))
  @async.with_task_group(g => {
    let t = g.spawn(allow_failure=true, () => cache.refresh("a"))
    ignore(started.wait())
    t.cancel()
    let _ = t.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("c"))
    }
  })
  assert_eq(log, ["refresh-cancelled"])
  assert_eq(cache.get_success("a"), Some(1))
}

///|
async test "deep audit queue waiter cleanup on cancel" {
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(1)
  @async.with_task_group(g => {
    let t = g.spawn(allow_failure=true, () => q.take())
    sa_settle()
    assert_eq(q.pending_takers(), 1)
    t.cancel()
    sa_settle()
    assert_eq(q.pending_takers(), 0)
    assert_true(q.try_offer(1))
    let o = g.spawn(allow_failure=true, () => q.offer(2))
    sa_settle()
    assert_eq(q.pending_offerers(), 1)
    o.cancel()
    sa_settle()
    assert_eq(q.pending_offerers(), 0)
    assert_eq(q.take_all(), [1])
  })
}

///|
async test "deep audit queue end with parked offerer delivers then Done" {
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(1)
  assert_true(q.try_offer(1))
  @async.with_task_group(g => {
    let o = g.spawn(() => q.offer(2))
    sa_settle()
    assert_true(q.end())
    assert_true(!q.is_open())
    assert_eq(q.take(), Value(1))
    assert_eq(q.take(), Value(2))
    assert_true(o.wait())
    assert_eq(q.take(), Done)
    assert_true(q.is_done())
    assert_true(!q.try_offer(3))
  })
}

///|
async test "deep audit queue shutdown interrupts parked takers and offerers" {
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(0)
  @async.with_task_group(g => {
    let t = g.spawn(() => q.take())
    let q2 : @State.Queue[Int32, String] = @State.Queue::bounded(1)
    ignore(q2.try_offer(0))
    let o = g.spawn(() => q2.offer(1))
    sa_settle()
    assert_true(q.shutdown())
    assert_true(q2.shutdown())
    assert_true(t.wait() is Interrupted(_))
    assert_eq(o.wait(), false)
    assert_eq(q.pending_takers(), 0)
    assert_eq(q2.pending_offerers(), 0)
    assert_true(!q.shutdown())
  })
}

///|
async test "deep audit rendezvous queue" {
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(0)
  assert_true(!q.try_offer(1))
  @async.with_task_group(g => {
    let o = g.spawn(() => q.offer(7))
    sa_settle()
    assert_eq(q.pending_offerers(), 1)
    assert_eq(q.take(), Value(7))
    assert_true(o.wait())
  })
}

///|
async test "deep audit take_n partial on end and fail" {
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  ignore(q.offer_all([1, 2][:]))
  ignore(q.end())
  assert_eq(q.take_n(5), Value([1, 2]))
  assert_eq(q.take_n(5), Done)
  let q2 : @State.Queue[Int32, String] = @State.Queue::bounded(2)
  ignore(q2.offer_all([1, 2][:]))
  ignore(q2.fail("boom"))
  assert_eq(q2.take_n(5), Value([1, 2]))
  assert_true(q2.take_n(5) is Failed(_))
  assert_true(q2.collect() is Failed(_))
}

///|
async test "deep audit queue interrupt is graceful" {
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  ignore(q.try_offer(1))
  assert_true(q.interrupt())
  assert_eq(q.take(), Value(1))
  match q.take() {
    Failed(c) => assert_true(c.has_interrupt())
    other => fail("\{other}")
  }
}

///|
async test "deep audit dequeue map / enqueue contramap" {
  let q : @State.Queue[Int32, String] = @State.Queue::dropping(2)
  let enq = q.as_enqueue().contramap((s : String) => s.length())
  assert_eq(enq.offer_all(["a", "bb", "ccc"][:]), ["ccc"])
  let deq = q.as_dequeue().map(x => x * 10)
  assert_eq(deq.take_all(), [10, 20])
  assert_true(enq.is_open())
}

///|
async test "deep audit sliding queue capacity" {
  let q : @State.Queue[Int32, String] = @State.Queue::sliding(2)
  for i in 0..<5 {
    assert_true(q.try_offer(i))
  }
  assert_eq(q.take_all(), [3, 4])
  let d : @State.Queue[Int32, String] = @State.Queue::dropping(2)
  assert_eq(d.offer_all([1, 2, 3][:]), [3])
  assert_true(!d.try_offer(4))
  assert_true(d.is_open())
}

///|
async test "deep audit pubsub end then take_between repeats the sticky end value (Effect parity)" {
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    4,
  )
  let sub = ps.subscribe()
  assert_true(ps.publish(1))
  assert_true(ps.end(-1))
  assert_true(!ps.is_open())
  assert_true(!ps.publish(2))
  // Like Effect's PubSub, after `end` the final value is sticky, so
  // take_between pads up to `min` with it.
  let got = sub.take_between(3, 5)
  assert_eq(got, [1, -1, -1])
}

///|
async test "deep audit pubsub cancelled publisher cleanup" {
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    1,
  )
  let sub = ps.subscribe()
  assert_true(ps.try_publish(1))
  @async.with_task_group(g => {
    let p = g.spawn(allow_failure=true, () => ps.publish(2))
    sa_settle()
    assert_eq(ps.pending_publishers(), 1)
    p.cancel()
    sa_settle()
    assert_eq(ps.pending_publishers(), 0)
    let p2 = g.spawn(() => ps.publish(3))
    sa_settle()
    sub.unsubscribe()
    assert_true(p2.wait())
  })
  assert_eq(ps.subscriber_count(), 0)
}

///|
async test "deep audit pubsub shutdown wakes takers" {
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::unbounded()
  let sub = ps.subscribe()
  @async.with_task_group(g => {
    let t = g.spawn(() => sub.take())
    let ta = g.spawn(() => sub.take_all())
    sa_settle()
    assert_eq(sub.pending_takers(), 2)
    assert_true(ps.shutdown())
    assert_eq(t.wait(), None)
    assert_eq(ta.wait(), [])
    assert_eq(sub.pending_takers(), 0)
    assert_true(!sub.is_active())
  })
}

///|
async test "deep audit partitioned semaphore" {
  let sem : @State.PartitionedSemaphore[String] = @State.PartitionedSemaphore::new(
    2,
  )
  assert_true(sem.try_acquire("a", 2))
  assert_true(!sem.try_acquire("a", 1))
  // Effect's PartitionedSemaphore shares one permit pool across keys.
  assert_true(!sem.try_acquire("b", 1))
  sem.release("a", 2)
  assert_eq(sem.available_permits("a"), 2)
  // requesting more permits than capacity never deadlocks
  let r = @async.with_timeout_opt(200, () => sem.acquire("c", 3))
  assert_true(r is (None | Some(false)))
  @async.with_task_group(g => {
    assert_true(sem.try_acquire("a", 2))
    let w = g.spawn(allow_failure=true, () => sem.acquire("a", 1))
    sa_settle()
    w.cancel()
    sa_settle()
    sem.release("a", 2)
    assert_eq(sem.available_permits("a"), 2)
  })
}
