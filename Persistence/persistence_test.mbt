///|
async test "KeyValueStore memory, utf8, modify, prefix_view, and custom backend" {
  let kv = @Persistence.KeyValueStore::memory()
  assert_eq(kv.size(), @Concurrent.Outcome::Success(0))
  assert_eq(kv.has("a"), @Concurrent.Outcome::Success(false))
  assert_eq(kv.get("a"), @Concurrent.Outcome::Success(None))

  assert_eq(kv.set("a", "hello 🌍"), @Concurrent.Outcome::Success(()))
  assert_eq(kv.has("a"), @Concurrent.Outcome::Success(true))
  assert_eq(kv.get("a"), @Concurrent.Outcome::Success(Some("hello 🌍")))
  assert_eq(kv.size(), @Concurrent.Outcome::Success(1))

  // Raw bytes + invalid UTF-8 triggers CodecError
  assert_eq(
    kv.set_bytes("bad_utf8", b"\xff\xfe"),
    @Concurrent.Outcome::Success(()),
  )
  match kv.get("bad_utf8") {
    Failure(@Persistence.StoreError::CodecError(_)) => ()
    other => fail("expected CodecError, got \{other}")
  }
  assert_eq(kv.remove("bad_utf8"), @Concurrent.Outcome::Success(true))
  assert_eq(kv.remove("bad_utf8"), @Concurrent.Outcome::Success(false))

  // modify: create, update, and delete
  let m1 = kv.modify("counter", cur => {
    match cur {
      None => Some("1")
      Some(s) => Some(s + "+1")
    }
  })
  assert_eq(m1, @Concurrent.Outcome::Success(Some("1")))
  let m2 = kv.modify("counter", cur => {
    match cur {
      None => Some("0")
      Some(s) => Some(s + "+1")
    }
  })
  assert_eq(m2, @Concurrent.Outcome::Success(Some("1+1")))
  let m3 = kv.modify("counter", _cur => None)
  assert_eq(m3, @Concurrent.Outcome::Success(None))
  assert_eq(kv.has("counter"), @Concurrent.Outcome::Success(false))

  // prefix_view isolates keys and clear()
  let users = kv.prefix_view("users:")
  let posts = kv.prefix_view("posts:")
  assert_eq(users.set("1", "alice"), @Concurrent.Outcome::Success(()))
  assert_eq(users.set("2", "bob"), @Concurrent.Outcome::Success(()))
  assert_eq(posts.set("1", "post-1"), @Concurrent.Outcome::Success(()))
  assert_eq(users.get("1"), @Concurrent.Outcome::Success(Some("alice")))
  assert_eq(kv.get("users:1"), @Concurrent.Outcome::Success(Some("alice")))

  let ukeys = match users.keys() {
    Success(ks) => {
      ks.sort()
      ks
    }
    other => fail("expected keys, got \{other}")
  }
  assert_eq(ukeys, ["1", "2"])
  assert_eq(users.size(), @Concurrent.Outcome::Success(2))

  // Clearing users view must NOT delete posts or root keys
  assert_eq(users.clear(), @Concurrent.Outcome::Success(()))
  assert_eq(users.size(), @Concurrent.Outcome::Success(0))
  assert_eq(posts.get("1"), @Concurrent.Outcome::Success(Some("post-1")))
  assert_eq(kv.get("a"), @Concurrent.Outcome::Success(Some("hello 🌍")))

  // Custom backend adapter
  let calls = Ref(0)
  let custom = @Persistence.KeyValueStore::custom(
    get=k => {
      calls.val = calls.val + 1
      if k == "fail" {
        @Concurrent.Outcome::Failure(
          @Persistence.StoreError::BackendError("io"),
        )
      } else {
        @Concurrent.Outcome::Success(Some(b"ok"))
      }
    },
    set=(_k, _v) => @Concurrent.Outcome::Success(()),
    remove=_k => @Concurrent.Outcome::Success(false),
    keys=() => @Concurrent.Outcome::Success(["x"]),
    clear=() => @Concurrent.Outcome::Success(()),
  )
  assert_eq(custom.get("good"), @Concurrent.Outcome::Success(Some("ok")))
  assert_eq(
    custom.get("fail"),
    @Concurrent.Outcome::Failure(@Persistence.StoreError::BackendError("io")),
  )
  assert_eq(calls.val, 2)
  assert_eq(custom.size(), @Concurrent.Outcome::Success(1))
}

///|
async test "PersistedCache L1 hit, L2 restart recovery, TTL expiration, and stale-while-revalidate" {
  let kv = @Persistence.KeyValueStore::memory()
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let lookups = Ref(0)

  let cache1 : @Persistence.PersistedCache[String, String, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=2,
    key_to_string=k => k,
    encode=v => v,
    decode=s => Ok(s),
    lookup=k => {
      lookups.val = lookups.val + 1
      @Concurrent.Outcome::Success("\{k}|v\{lookups.val}")
    },
    ttl=@Concurrent.Duration::millis(100L),
    stale_while_revalidate=@Concurrent.Duration::millis(200L),
    clock=Some(clock),
    prefix="users",
  )

  // 1. Cold miss -> calls lookup, writes L1 & L2 (payload includes '|' to test envelope parsing!)
  assert_eq(cache1.get("u1"), @Concurrent.Outcome::Success("u1|v1"))
  assert_eq(lookups.val, 1)
  assert_eq(cache1.stats().misses, 1L)
  assert_eq(cache1.stats().l2_writes, 1L)

  // 2. Warm L1 hit
  assert_eq(cache1.get("u1"), @Concurrent.Outcome::Success("u1|v1"))
  assert_eq(lookups.val, 1)
  assert_eq(cache1.stats().l1_hits, 1L)

  // 3. Simulated process restart: brand new PersistedCache over the same KeyValueStore hits L2!
  let cache2 : @Persistence.PersistedCache[String, String, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=2,
    key_to_string=k => k,
    encode=v => v,
    decode=s => Ok(s),
    lookup=async fn(k) {
      lookups.val = lookups.val + 1
      @async.sleep(5)
      @Concurrent.Outcome::Success("\{k}|v\{lookups.val}")
    },
    ttl=@Concurrent.Duration::millis(100L),
    stale_while_revalidate=@Concurrent.Duration::millis(200L),
    clock=Some(clock),
    prefix="users",
  )
  assert_eq(cache2.get("u1"), @Concurrent.Outcome::Success("u1|v1"))
  assert_eq(lookups.val, 1)
  assert_eq(cache2.stats().l2_hits, 1L)

  // 4. Advance into stale-while-revalidate window [1100, 1300): returns stale immediately + singleflight bg refresh
  clock.advance_ms(150L) // now = 1150L
  @async.with_task_group(tg => {
    // Two concurrent stale gets trigger only ONE background refresh!
    let s1 = cache2.get("u1", refresh_group=tg)
    let s2 = cache2.get("u1", refresh_group=tg)
    assert_eq(s1, @Concurrent.Outcome::Success("u1|v1"))
    assert_eq(s2, @Concurrent.Outcome::Success("u1|v1"))
    assert_eq(cache2.stats().stale_hits, 2L)
    assert_eq(cache2.stats().background_refreshes, 1L)
  })
  // After task group exits, background refresh has updated L1 + L2 to u1|v2!
  assert_eq(lookups.val, 2)
  assert_eq(cache2.get("u1"), @Concurrent.Outcome::Success("u1|v2"))
  assert_eq(cache2.stats().l1_hits, 1L)

  // 5. Advance past both TTL and stale window -> full expiration triggers fresh lookup
  clock.advance_ms(500L) // now = 1650L > 1450L
  assert_eq(cache2.get("u1"), @Concurrent.Outcome::Success("u1|v3"))
  assert_eq(lookups.val, 3)

  // 6. Explicit set, refresh, invalidate, and invalidate_all
  cache2.set("u2", "manual")
  assert_eq(cache2.get("u2"), @Concurrent.Outcome::Success("manual"))
  assert_eq(cache2.refresh("u2"), @Concurrent.Outcome::Success("u2|v4"))
  assert_eq(cache2.get("u2"), @Concurrent.Outcome::Success("u2|v4"))
  assert_true(cache2.invalidate("u2"))
  assert_false(cache2.invalidate("u2"))
  cache2.invalidate_all()
  assert_eq(cache2.get("u1"), @Concurrent.Outcome::Success("u1|v5"))
}

///|
async test "PersistedQueue offer, take_receipt, ack, nack to dead_letter, cancellation, and crash recovery" {
  let kv = @Persistence.KeyValueStore::memory()
  let q1 : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="jobs",
      max_attempts=2,
    ) {
    Success(q) => q
    Failure(e) => fail("open failed: \{e}")
    _ => fail("open failed unexpectedly")
  }

  // Offer two jobs (including '|' in payload to verify envelope framing)
  let id1 = match q1.offer("job|alpha") {
    Success(id) => id
    other => fail("offer 1 failed: \{other}")
  }
  let id2 = match q1.offer("job|beta") {
    Success(id) => id
    other => fail("offer 2 failed: \{other}")
  }
  assert_eq(q1.pending_count(), 2)
  assert_eq(q1.in_flight_count(), 0)

  // Take first job and ack it
  let r1 = match q1.try_take() {
    Success(Some(r)) => r
    other => fail("try_take 1 failed: \{other}")
  }
  assert_eq(r1.id, id1)
  assert_eq(r1.payload, "job|alpha")
  assert_eq(r1.attempts, 1)
  assert_eq(q1.pending_count(), 1)
  assert_eq(q1.in_flight_count(), 1)
  assert_eq(q1.ack(id1), @Concurrent.Outcome::Success(true))
  assert_eq(q1.ack(id1), @Concurrent.Outcome::Success(false))
  assert_eq(q1.in_flight_count(), 0)

  // Take second job, nack attempt 1 (requeues), nack attempt 2 (dead-letter!)
  let r2_a1 = match q1.take_receipt() {
    Success(Some(r)) => r
    other => fail("take_receipt 2.1 failed: \{other}")
  }
  assert_eq(r2_a1.id, id2)
  assert_eq(r2_a1.attempts, 1)
  assert_eq(q1.nack(id2, requeue=true), @Concurrent.Outcome::Success(true))
  assert_eq(q1.pending_count(), 1)
  assert_eq(q1.dead_letter_count(), 0)

  let r2_a2 = match q1.take_receipt() {
    Success(Some(r)) => r
    other => fail("take_receipt 2.2 failed: \{other}")
  }
  assert_eq(r2_a2.id, id2)
  assert_eq(r2_a2.attempts, 2)
  assert_eq(q1.nack(id2, requeue=true), @Concurrent.Outcome::Success(true))
  assert_eq(q1.pending_count(), 0)
  assert_eq(q1.in_flight_count(), 0)
  assert_eq(q1.dead_letter_count(), 1)
  let dlq = match q1.dead_letters() {
    Success(items) => items
    other => fail("dead_letters failed: \{other}")
  }
  assert_eq(dlq, [{ id: id2, payload: "job|beta", attempts: 2, }])

  // Suspending take_receipt wakes on offer, and handles shutdown cleanly
  let got : Ref[String] = Ref("")
  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      if q1.take_receipt() is Success(Some(r)) {
        got.val = r.payload
        ignore(q1.ack(r.id))
      }
    })
    @async.pause()
    ignore(q1.offer("woken-job"))
  })
  assert_eq(got.val, "woken-job")

  // Simulate crash with 1 in-flight unacked item + 1 pending item
  let crash_inflight_id = match q1.offer("inflight-before-crash") {
    Success(id) => id
    other => fail("offer crash 1 failed: \{other}")
  }
  let _ = match q1.offer("pending-before-crash") {
    Success(id) => id
    other => fail("offer crash 2 failed: \{other}")
  }
  let taken = match q1.try_take() {
    Success(Some(r)) => r
    other => fail("try_take crash failed: \{other}")
  }
  assert_eq(taken.id, crash_inflight_id)
  // Crash! Do NOT ack `taken.id`. Re-open a brand new PersistedQueue over the same KeyValueStore.
  let q2 : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="jobs",
      max_attempts=3,
    ) {
    Success(q) => q
    Failure(e) => fail("reopen failed: \{e}")
    _ => fail("reopen failed unexpectedly")
  }
  assert_eq(q2.pending_count(), 1)
  assert_eq(q2.in_flight_count(), 1)
  assert_eq(q2.dead_letter_count(), 1)

  // Requeue unacked items and drain both pending items
  assert_eq(q2.requeue_unacked(), @Concurrent.Outcome::Success(1))
  assert_eq(q2.pending_count(), 2)
  assert_eq(q2.in_flight_count(), 0)

  let drained : Array[(String, Int32)] = []
  for _ in 0..<2 {
    match q2.try_take() {
      Success(Some(r)) => {
        drained.push((r.payload, r.attempts))
        assert_eq(q2.ack(r.id), @Concurrent.Outcome::Success(true))
      }
      other => fail("drain failed: \{other}")
    }
  }
  assert_eq(drained, [("pending-before-crash", 1), ("inflight-before-crash", 2)])
  assert_eq(q2.pending_count(), 0)
  assert_eq(q2.in_flight_count(), 0)

  // Shutdown wakes suspended consumer with None and rejects new offers with Closed
  let shutdown_result : Ref[Bool] = Ref(false)
  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      if q2.take_receipt() is Success(None) {
        shutdown_result.val = true
      }
    })
    @async.pause()
    q2.shutdown()
  })
  assert_true(q2.is_shutdown())
  assert_true(shutdown_result.val)
  assert_eq(
    q2.offer("after-close"),
    @Concurrent.Outcome::Failure(@Persistence.StoreError::Closed),
  )
}

///|
async test "PersistedCache singleflight miss deduplication and L1 LRU eviction to L2" {
  let kv = @Persistence.KeyValueStore::memory()
  let clock = @Concurrent.Clock::fake(start_ms=5000L)
  let lookups = Ref(0)

  let cache : @Persistence.PersistedCache[String, String, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=2,
    key_to_string=k => k,
    encode=v => v,
    decode=s => Ok(s),
    lookup=k => {
      lookups.val = lookups.val + 1
      @async.sleep(5)
      @Concurrent.Outcome::Success("val-\{k}-\{lookups.val}")
    },
    ttl=@Concurrent.Duration::seconds(60L),
    clock=Some(clock),
    prefix="sf:",
  )

  // 4 concurrent misses on same key must deduplicate into 1 lookup
  let results : Array[String] = []
  @async.with_task_group(tg => {
    for _ in 0..<4 {
      tg.spawn_bg(() => if cache.get("hot") is Success(v) { results.push(v) })
    }
  })
  assert_eq(lookups.val, 1)
  assert_eq(results, ["val-hot-1", "val-hot-1", "val-hot-1", "val-hot-1"])

  // Fill L1 capacity=2 with two more keys so "hot" is evicted from L1, then read "hot" from L2!
  cache.set("k2", "v2")
  cache.set("k3", "v3")
  assert_eq(cache.get("hot"), @Concurrent.Outcome::Success("val-hot-1"))
  assert_eq(lookups.val, 1)
  assert_eq(cache.stats().l2_hits, 1L)
}

///|
async test "PersistedQueue take_receipt cancellation cleanup and nack(requeue=false)" {
  let kv = @Persistence.KeyValueStore::memory()
  let q : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="cancel:",
      max_attempts=5,
    ) {
    Success(q) => q
    Failure(e) => fail("open failed: \{e}")
    _ => fail("open failed unexpectedly")
  }

  // Cancel a suspended take_receipt consumer; subsequent offer must still deliver cleanly
  let cancelled_out : Ref[Bool] = Ref(false)
  @async.with_task_group(tg => {
    let task = tg.spawn(() => {
      let out = q.take_receipt()
      if out.is_interrupted() {
        cancelled_out.val = true
      }
      out
    })
    @async.pause()
    task.cancel()
    let _ = task.wait() catch { _ => @Concurrent.Outcome::Success(None) }
  })
  assert_true(cancelled_out.val)

  // nack(requeue=false) sends straight to dead_letter even when attempts < max_attempts
  let id = match q.offer("poison") {
    Success(id) => id
    other => fail("offer failed: \{other}")
  }
  let r = match q.take_receipt() {
    Success(Some(r)) => r
    other => fail("take_receipt failed: \{other}")
  }
  assert_eq(r.id, id)
  assert_eq(r.attempts, 1)
  assert_eq(q.nack(id, requeue=false), @Concurrent.Outcome::Success(true))
  assert_eq(q.pending_count(), 0)
  assert_eq(q.in_flight_count(), 0)
  assert_eq(q.dead_letter_count(), 1)
  assert_eq(
    q.dead_letters(),
    @Concurrent.Outcome::Success([{ id, payload: "poison", attempts: 1, }]),
  )
}

///|
async test "KeyValueStore get_many, set_many, remove_many, and binary-safe export_json/import_json" {
  let kv = @Persistence.KeyValueStore::memory()

  // set_many / get_many / remove_many
  assert_eq(
    kv.set_many([("a", "alpha"), ("b", "beta"), ("c", "gamma")][:]),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    kv.get_many(["b", "missing", "a", "c"][:]),
    @Concurrent.Outcome::Success([
      ("b", Some("beta")),
      ("missing", None),
      ("a", Some("alpha")),
      ("c", Some("gamma")),
    ]),
  )
  assert_eq(
    kv.remove_many(["a", "missing", "c"][:]),
    @Concurrent.Outcome::Success(2),
  )
  assert_eq(kv.size(), @Concurrent.Outcome::Success(1))
  assert_eq(
    kv.get_many(["a", "b"][:]),
    @Concurrent.Outcome::Success([("a", None), ("b", Some("beta"))]),
  )

  // Store arbitrary binary Bytes (invalid UTF-8, NUL bytes, 0xFF, and empty Bytes)
  let raw_bin = b"\x00\x01\x7f\x80\xfe\xff"
  let empty_bin = b""
  assert_eq(kv.set_bytes("bin/raw", raw_bin), @Concurrent.Outcome::Success(()))
  assert_eq(
    kv.set_bytes("bin/empty", empty_bin),
    @Concurrent.Outcome::Success(()),
  )

  // export_json + import_json round-trip into a brand-new KeyValueStore
  let exported = match kv.export_json() {
    Success(s) => s
    other => fail("export_json failed: \{other}")
  }
  let kv2 = @Persistence.KeyValueStore::memory()
  assert_eq(kv2.import_json(exported[:]), @Concurrent.Outcome::Success(3))
  assert_eq(kv2.get("b"), @Concurrent.Outcome::Success(Some("beta")))
  assert_eq(
    kv2.get_bytes("bin/raw"),
    @Concurrent.Outcome::Success(Some(raw_bin)),
  )
  assert_eq(
    kv2.get_bytes("bin/empty"),
    @Concurrent.Outcome::Success(Some(empty_bin)),
  )

  // Invalid inputs return StoreError::CodecError without partially mutating the store
  let kv3 = @Persistence.KeyValueStore::memory()
  assert_true(
    kv3.import_json("{not valid json"[:])
    is @Concurrent.Outcome::Failure(@Persistence.StoreError::CodecError(_)),
  )
  assert_true(
    kv3.import_json("[1, 2, 3]"[:])
    is @Concurrent.Outcome::Failure(@Persistence.StoreError::CodecError(_)),
  )
  assert_true(
    kv3.import_json("{\"ok\":\"6162\",\"bad\":123}"[:])
    is @Concurrent.Outcome::Failure(@Persistence.StoreError::CodecError(_)),
  )
  assert_true(
    kv3.import_json("{\"ok\":\"6162\",\"bad_hex\":\"xyz1\"}"[:])
    is @Concurrent.Outcome::Failure(@Persistence.StoreError::CodecError(_)),
  )
  assert_true(
    kv3.import_json("{\"odd\":\"abc\"}"[:])
    is @Concurrent.Outcome::Failure(@Persistence.StoreError::CodecError(_)),
  )
  // Atomic validation: failed imports must not have written "ok"
  assert_eq(kv3.size(), @Concurrent.Outcome::Success(0))
}

///|
async test "PersistedQueue peek, drain_batch, and clear" {
  let kv = @Persistence.KeyValueStore::memory()
  let q : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="batch:",
      max_attempts=1,
    ) {
    Success(q) => q
    Failure(e) => fail("open failed: \{e}")
    _ => fail("open failed unexpectedly")
  }

  // Empty peek & drain_batch
  assert_eq(q.peek(), @Concurrent.Outcome::Success(None))
  assert_eq(q.drain_batch(3), @Concurrent.Outcome::Success([]))
  assert_eq(q.drain_batch(0), @Concurrent.Outcome::Success([]))

  // Offer 4 items
  let id1 = match q.offer("m1") {
    Success(id) => id
    other => fail("offer failed: \{other}")
  }
  let id2 = match q.offer("m2") {
    Success(id) => id
    other => fail("offer failed: \{other}")
  }
  let id3 = match q.offer("m3") {
    Success(id) => id
    other => fail("offer failed: \{other}")
  }
  let id4 = match q.offer("m4") {
    Success(id) => id
    other => fail("offer failed: \{other}")
  }

  // peek returns next pending item WITHOUT moving to inflight
  let expected_peek : @Persistence.QueueReceipt[String] = {
    id: id1,
    payload: "m1",
    attempts: 0,
  }
  assert_eq(q.peek(), @Concurrent.Outcome::Success(Some(expected_peek)))
  assert_eq(q.peek(), @Concurrent.Outcome::Success(Some(expected_peek)))
  assert_eq(q.pending_count(), 4)
  assert_eq(q.in_flight_count(), 0)

  // drain_batch(2) moves first 2 items into inflight non-blockingly
  let batch = match q.drain_batch(2) {
    Success(bs) => bs
    other => fail("drain_batch failed: \{other}")
  }
  assert_eq(batch, [
    { id: id1, payload: "m1", attempts: 1, },
    { id: id2, payload: "m2", attempts: 1, },
  ])
  assert_eq(q.pending_count(), 2)
  assert_eq(q.in_flight_count(), 2)

  // Peek now shows m3!
  assert_eq(
    q.peek(),
    @Concurrent.Outcome::Success(Some({ id: id3, payload: "m3", attempts: 0, })),
  )

  // Send id1 to dead-letter (max_attempts=1), keep id2 inflight, id3 & id4 pending
  assert_eq(q.nack(id1), @Concurrent.Outcome::Success(true))
  assert_eq(q.pending_count(), 2)
  assert_eq(q.in_flight_count(), 1)
  assert_eq(q.dead_letter_count(), 1)

  // clear() clears pending (2) + inflight (1) + dead-letter (1) = 4 entries durably!
  assert_eq(q.clear(), @Concurrent.Outcome::Success(4))
  assert_eq(q.pending_count(), 0)
  assert_eq(q.in_flight_count(), 0)
  assert_eq(q.dead_letter_count(), 0)
  assert_eq(q.peek(), @Concurrent.Outcome::Success(None))

  // Reopen on same store verifies durable clear and monotonic sequence IDs!
  let q2 : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="batch:",
      max_attempts=1,
    ) {
    Success(q) => q
    Failure(e) => fail("reopen failed: \{e}")
    _ => fail("reopen failed unexpectedly")
  }
  assert_eq(q2.pending_count(), 0)
  assert_eq(q2.in_flight_count(), 0)
  assert_eq(q2.dead_letter_count(), 0)
  let id5 = match q2.offer("m5") {
    Success(id) => id
    other => fail("offer after clear failed: \{other}")
  }
  assert_true(id5 > id4)
}
