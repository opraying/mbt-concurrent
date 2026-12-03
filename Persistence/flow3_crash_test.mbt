///|
/// A store over `base` whose `set` fails ("crashes") for keys accepted by
/// `crash_on`, and whose every write first yields to the scheduler so concurrent
/// callers interleave like they would against a real async backend.
fn flow3_store(
  base : @Persistence.KeyValueStore,
  crash_on : (String) -> Bool,
) -> @Persistence.KeyValueStore {
  @Persistence.KeyValueStore::custom(
    get=k => base.get_bytes(k),
    set=(k, v) => {
      @async.pause()
      if crash_on(k) {
        @Concurrent.Outcome::Failure(
          @Persistence.StoreError::BackendError("crash"),
        )
      } else {
        base.set(k, @utf8.decode_lossy(v))
      }
    },
    remove=k => base.remove(k),
    keys=() => base.keys(),
    clear=() => base.clear(),
  )
}

///|
async fn flow3_open(
  kv : @Persistence.KeyValueStore,
) -> @Persistence.PersistedQueue[String] {
  match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="flow3:",
    ) {
    Success(q) => q
    _ => abort("open failed")
  }
}

///|
async test "PersistedQueue: a racing offer of one custom id cannot re-enqueue a consumed message" {
  let base = @Persistence.KeyValueStore::memory()
  let pending_writes = Ref(0)
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  // The second write of a pending record stalls until `gate` opens, like a slow
  // backend write racing the first producer.
  let kv = @Persistence.KeyValueStore::custom(
    get=k => base.get_bytes(k),
    set=(k, v) => {
      @async.pause()
      if k.contains("pending/") {
        pending_writes.val = pending_writes.val + 1
        if pending_writes.val == 2 {
          ignore(gate.wait())
        }
      }
      base.set(k, @utf8.decode_lossy(v))
    },
    remove=k => base.remove(k),
    keys=() => base.keys(),
    clear=() => base.clear(),
  )
  let q = flow3_open(kv)
  let results : Array[@Concurrent.Outcome[String, @Persistence.StoreError]] = []
  @async.with_task_group(g => {
    g.spawn_bg(() => results.push(q.offer("payload", id="job-1")))
    g.spawn_bg(() => results.push(q.offer("payload", id="job-1")))
    for _ in 0..<20 {
      @async.pause()
    }
    // The first producer's message is consumed and acknowledged ...
    guard q.try_take() is Success(Some(r)) else { fail("expected job-1") }
    assert_eq(q.ack(r.id), @Concurrent.Outcome::Success(true))
    // ... before the racing duplicate offer's write lands.
    ignore(gate.succeed(()))
  })
  assert_eq(results, [Success("job-1"), Success("job-1")])
  assert_eq(q.size(), 0)
  assert_true(q.try_take() is Success(None))
  let q2 = flow3_open(base)
  assert_eq(q2.size(), 0)
}

///|
async test "PersistedQueue: a crash while recording an ack keeps the message deduplicated" {
  let base = @Persistence.KeyValueStore::memory()
  let crash = Ref(false)
  let q = flow3_open(
    flow3_store(base, k => crash.val && k.contains("completed/")),
  )
  assert_eq(
    q.offer("payload", id="job-1"),
    @Concurrent.Outcome::Success("job-1"),
  )
  guard q.try_take() is Success(Some(r)) else { fail("expected job-1") }
  // The process dies while writing the completion record.
  crash.val = true
  let acked = q.ack(r.id)
  assert_true(acked is Failure(_))
  // Restart from what reached the store: the message must still be known, so a
  // producer re-offering the same idempotency key does not enqueue it again.
  let q2 = flow3_open(base)
  assert_eq(
    q2.offer("payload", id="job-1"),
    @Concurrent.Outcome::Success("job-1"),
  )
  assert_eq(q2.pending_count(), 0)
  assert_eq(q2.in_flight_count(), 1)
}

///|
async test "PersistedQueue: ack writes the completion before dropping the in-flight record" {
  let base = @Persistence.KeyValueStore::memory()
  let q = flow3_open(base)
  assert_eq(
    q.offer("payload", id="job-1"),
    @Concurrent.Outcome::Success("job-1"),
  )
  guard q.try_take() is Success(Some(r)) else { fail("expected job-1") }
  assert_eq(q.ack(r.id), @Concurrent.Outcome::Success(true))
  let q2 = flow3_open(base)
  assert_eq(
    q2.offer("payload", id="job-1"),
    @Concurrent.Outcome::Success("job-1"),
  )
  assert_eq(q2.size(), 0)
  assert_true(q2.try_take() is Success(None))
}
