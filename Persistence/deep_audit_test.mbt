///|
async fn pa_open(
  kv : @Persistence.KeyValueStore,
  max_attempts~ : Int32 = 3,
  tc? : @Concurrent.TestClock,
  visibility_timeout? : @Concurrent.Duration,
) -> @Persistence.PersistedQueue[String] {
  let clock = match tc {
    Some(t) => Some(t.as_clock())
    None => None
  }
  let async_clock = match tc {
    Some(t) => Some(@Async.AsyncClock::from_test_clock(t))
    None => None
  }
  let opened = @Persistence.PersistedQueue::open(
    store=kv,
    encode=s => s,
    decode=s => Ok(s),
    prefix="deep:",
    max_attempts~,
    visibility_timeout?,
    clock~,
    async_clock?,
  )
  match opened {
    Success(q) => q
    _ => abort("deep audit: open failed")
  }
}

///|
async fn pa_settle() -> Unit {
  for _ in 0..<20 {
    @async.pause()
  }
}

///|
async test "deep audit PersistedQueue: crash between claim writes does not resurrect an acked message" {
  let kv = @Persistence.KeyValueStore::memory()
  let q1 = pa_open(kv)
  let id = match q1.offer("job") {
    Success(id) => id
    _ => fail("offer failed")
  }
  let r = match q1.try_take() {
    Success(Some(r)) => r
    _ => fail("take failed")
  }
  // Simulate a crash after `inflight/<id>` was written but before the
  // `pending/<id>` key was removed: restore the pending record by hand.
  let inflight_raw = match kv.get("deep:inflight/" + id) {
    Success(Some(raw)) => raw
    _ => fail("missing inflight record")
  }
  assert_eq(kv.set("deep:pending/" + id, inflight_raw), Success(()))
  // A restarted process sees the message in flight (pending copy is stale).
  let q2 = pa_open(kv)
  assert_eq(q2.in_flight_count(), 1)
  assert_eq(q2.pending_count(), 0)
  assert_eq(kv.has("deep:pending/" + id), Success(false))
  assert_eq(q2.ack(r.id), Success(true))
  // Another restart must not deliver the acknowledged message again.
  let q3 = pa_open(kv)
  assert_eq(q3.pending_count(), 0)
  assert_eq(q3.in_flight_count(), 0)
  assert_eq(q3.try_take(), Success(None))
  // Same for a stale pending copy next to a completion record.
  assert_eq(kv.set("deep:pending/" + id, inflight_raw), Success(()))
  let q4 = pa_open(kv)
  assert_eq(q4.pending_count(), 0)
  assert_eq(q4.try_take(), Success(None))
  assert_eq(kv.has("deep:pending/" + id), Success(false))
  // And a stale in-flight copy next to a completion record.
  assert_eq(kv.set("deep:inflight/" + id, inflight_raw), Success(()))
  let q5 = pa_open(kv)
  assert_eq(q5.in_flight_count(), 0)
  assert_eq(q5.requeue_unacked(force=true), Success(0))
  assert_eq(q5.try_take(), Success(None))
}

///|
async test "deep audit PersistedQueue: at-least-once redelivery after handler failure and cancellation, then dead-letter" {
  let kv = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let q = pa_open(kv, max_attempts=3, tc~)
  ignore(q.offer("m"))
  // Attempt 1: handler fails -> requeued after the default retry delay (1s).
  let o1 : @Concurrent.Outcome[Int32?, String] = q.take(
    (_, _) => Failure("boom"),
    on_store_error=e => e.to_string(),
  )
  assert_eq(o1, Failure("boom"))
  assert_eq(q.pending_count(), 1)
  ignore(tc.adjust(1_000L))
  // Attempt 2: handler cancelled mid-flight -> released without counting the
  // attempt (Effect: interrupts only decrement `attempts`), never lost.
  let started : @Async.Deferred[Int32, Unit] = @Async.Deferred::make()
  @async.with_task_group(g => {
    let t = g.spawn(allow_failure=true, () => {
      let o : @Concurrent.Outcome[Int32?, String] = q.take(
        (_, r) => {
          ignore(started.succeed(r.attempts))
          @async.sleep(60_000)
          Success(1)
        },
        on_store_error=e => e.to_string(),
      )
      o
    })
    assert_eq(started.wait(), @Concurrent.Exit::succeed(2))
    assert_eq(q.in_flight_count(), 1)
    t.cancel()
  })
  assert_eq(q.in_flight_count(), 0)
  assert_eq(q.pending_count(), 1)
  // Attempt 2 again: failure requeues after the second retry delay (2s).
  let o2 : @Concurrent.Outcome[Int32?, String] = q.take(
    (_, r) => {
      assert_eq(r.attempts, 2)
      Failure("again")
    },
    on_store_error=e => e.to_string(),
  )
  assert_eq(o2, Failure("again"))
  assert_eq(q.pending_count(), 1)
  ignore(tc.adjust(2_000L))
  // Attempt 3 (== max_attempts): failure dead-letters instead of requeueing.
  let o3 : @Concurrent.Outcome[Int32?, String] = q.take(
    (_, r) => {
      assert_eq(r.attempts, 3)
      Failure("final")
    },
    on_store_error=e => e.to_string(),
  )
  assert_eq(o3, Failure("final"))
  assert_eq(q.pending_count(), 0)
  assert_eq(q.dead_letter_count(), 1)
  // Dead letters survive a restart.
  let q2 = pa_open(kv, max_attempts=3)
  assert_eq(q2.dead_letter_count(), 1)
  assert_eq(q2.try_take(), Success(None))
  // Crash between the dead-letter write and the in-flight removal: the stale
  // in-flight/pending copies must not be revived on restart.
  let dl_key = match kv.keys() {
    Success(ks) =>
      match ks.iter().find_first(k => k.has_prefix("deep:dead_letter/")) {
        Some(k) => k
        None => fail("no dead-letter key")
      }
    _ => fail("keys failed")
  }
  let mid = dl_key.strip_prefix("deep:dead_letter/").unwrap().to_owned()
  let raw = kv.get(dl_key).value_option().unwrap().unwrap()
  ignore(kv.set("deep:inflight/" + mid, raw))
  ignore(kv.set("deep:pending/" + mid, raw))
  let q3 = pa_open(kv, max_attempts=3)
  assert_eq(q3.dead_letter_count(), 1)
  assert_eq(q3.in_flight_count(), 0)
  assert_eq(q3.pending_count(), 0)
  assert_eq(q3.requeue_unacked(force=true), Success(0))
  assert_eq(q3.try_take(), Success(None))
}

///|
async test "deep audit PersistedQueue: visibility lease blocks redelivery until expiry (TestClock)" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let kv = @Persistence.KeyValueStore::memory()
  let q = pa_open(
    kv,
    tc~,
    visibility_timeout=@Concurrent.Duration::millis(1_000L),
  )
  ignore(q.offer("leased"))
  let r = match q.try_take() {
    Success(Some(r)) => r
    _ => fail("take failed")
  }
  assert_eq(q.requeue_unacked(), Success(0))
  ignore(tc.adjust(999L))
  assert_eq(q.requeue_unacked(), Success(0))
  // The lease survives a restart too.
  let q2 = pa_open(
    kv,
    tc~,
    visibility_timeout=@Concurrent.Duration::millis(1_000L),
  )
  assert_eq(q2.requeue_unacked(), Success(0))
  ignore(tc.adjust(1L))
  assert_eq(q2.requeue_unacked(), Success(1))
  let r2 = match q2.try_take() {
    Success(Some(r)) => r
    _ => fail("redelivery failed")
  }
  assert_eq(r2.id, r.id)
  assert_eq(r2.attempts, 2)
  // A stale ack from the first consumer is a no-op on the restarted handle.
  assert_eq(q2.ack(r2.id), Success(true))
  assert_eq(q2.ack(r.id), Success(false))
}

///|
async test "deep audit PersistedQueue: cancelled take_receipt waiter is cleaned up and does not swallow items" {
  let kv = @Persistence.KeyValueStore::memory()
  let q = pa_open(kv)
  @async.with_task_group(g => {
    let waiter = g.spawn(allow_failure=true, () => q.take_receipt())
    pa_settle()
    waiter.cancel()
    pa_settle()
    ignore(q.offer("after-cancel"))
    let live = g.spawn(() => q.take_receipt())
    match live.wait() {
      Success(Some(r)) => assert_eq(r.payload, "after-cancel")
      other => fail("live taker got \{other}")
    }
  })
  assert_eq(q.in_flight_count(), 1)
  // Shutdown wakes parked takers with Success(None).
  @async.with_task_group(g => {
    let parked = g.spawn(() => q.take_receipt())
    pa_settle()
    q.shutdown()
    assert_eq(parked.wait(), Success(None))
  })
  assert_eq(q.offer("x"), Failure(@Persistence.StoreError::Closed))
}

///|
async test "deep audit PersistedQueue: delayed offer is delivered to a parked taker once the TestClock advances" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let kv = @Persistence.KeyValueStore::memory()
  let q = pa_open(kv, tc~)
  ignore(q.offer("later", delay=@Concurrent.Duration::millis(500L)))
  assert_eq(q.try_take(), Success(None))
  @async.with_task_group(g => {
    let parked = g.spawn(() => q.take_receipt())
    pa_settle()
    ignore(tc.adjust(499L))
    pa_settle()
    assert_eq(q.in_flight_count(), 0)
    ignore(tc.adjust(1L))
    match parked.wait() {
      Success(Some(r)) => assert_eq(r.payload, "later")
      other => fail("parked taker got \{other}")
    }
  })
}
