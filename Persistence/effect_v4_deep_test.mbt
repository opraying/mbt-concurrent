///|
async test "Effect v4 PersistedQueue: visibility timeout and active take never redelivered by layer_cleanup" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let kv = @Persistence.KeyValueStore::memory()
  let q : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="vis:",
      max_attempts=3,
      visibility_timeout=@Concurrent.Duration::seconds(10L),
      clock=Some(tc.as_clock()),
      async_clock=ac,
    ) {
    Success(q) => q
    _ => fail("open failed")
  }

  // 1. Actively executing `take` handler is never redelivered by layer_cleanup even past visibility timeout!
  assert_true(q.offer("live-job") is Success(_))
  let started : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let release : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let handler_calls = Ref(0)
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      ignore(
        q.take(
          async fn(v, _r) -> @Concurrent.Outcome[String, String] {
            handler_calls.val = handler_calls.val + 1
            ignore(started.succeed(()))
            ignore(release.wait())
            @Concurrent.Outcome::Success(v)
          },
          on_store_error=e => e.to_string(),
        ),
      )
    })
    ignore(started.wait())
    // Even if clock advances past visibility_timeout, live active take is NOT redelivered.
    ignore(tc.adjust(20_000L))
    let cleanup_layer = @Persistence.PersistedQueue::layer_cleanup(q, clock=ac)
    let scope = @Async.AsyncScope::new()
    assert_true(cleanup_layer.build_with_scope(scope).is_success())
    assert_eq(q.pending_count(), 0)
    assert_eq(q.in_flight_count(), 1)
    ignore(release.succeed(()))
    ignore(scope.close(Succeeded, 2000))
  })
  assert_eq(handler_calls.val, 1)
  assert_eq(q.pending_count(), 0)
  assert_eq(q.in_flight_count(), 0)

  // 2. Manual take_receipt respects visibility_timeout: not requeued before 10s, requeued at 10s.
  assert_true(q.offer("leased-job") is Success(_))
  assert_true(q.try_take() is Success(Some(_)))
  assert_eq(q.in_flight_count(), 1)
  ignore(tc.adjust(5_000L))
  assert_eq(q.requeue_unacked(), @Concurrent.Outcome::Success(0))
  assert_eq(q.in_flight_count(), 1)
  ignore(tc.adjust(5_000L))
  assert_eq(q.requeue_unacked(), @Concurrent.Outcome::Success(1))
  assert_eq(q.in_flight_count(), 0)
  assert_eq(q.pending_count(), 1)
  q.shutdown()
}

///|
async test "Effect v4 PersistedQueue: poison-decode entry is dead-lettered and skipped without infinite loop" {
  let kv = @Persistence.KeyValueStore::memory()
  // Inject a raw poison pending record directly into KV store under queue prefix
  assert_true(
    kv.set("poison:pending/00000000000000000001", "0|NOT_AN_INT").is_success(),
  )
  assert_true(kv.set("poison:meta/seq", "1").is_success())
  let q : @Persistence.PersistedQueue[Int32] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=(n : Int32) => n.to_string(),
      decode=s => {
        try @json.parse(s[:]) catch {
          _ => Err("bad int: \{s}")
        } noraise {
          Number(n, ..) => Ok(n.to_int())
          _ => Err("not number")
        }
      },
      prefix="poison:",
      max_attempts=3,
    ) {
    Success(q) => q
    _ => fail("open failed")
  }
  assert_true(q.offer(42) is Success(_))
  assert_eq(q.pending_count(), 2)

  // try_take dead-letters the poison entry and immediately delivers healthy 42!
  let r = match q.try_take() {
    Success(Some(r)) => r
    other => fail("expected healthy 42, got \{other}")
  }
  assert_eq(r.payload, 42)
  assert_eq(q.dead_letter_count(), 1)
  assert_eq(q.pending_count(), 0)
  assert_eq(q.ack(r.id), @Concurrent.Outcome::Success(true))
  // Poison item is never delivered again.
  assert_eq(q.try_take(), @Concurrent.Outcome::Success(None))
  q.shutdown()
}

///|
async test "Effect v4 PersistedQueue: crash at max_attempts dead-letters on requeue_unacked instead of looping" {
  let kv = @Persistence.KeyValueStore::memory()
  let q1 : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="crash:",
      max_attempts=2,
    ) {
    Success(q) => q
    _ => fail("open 1 failed")
  }
  let id = match q1.offer("flaky") {
    Success(id) => id
    other => fail("offer failed: \{other}")
  }
  // Attempt 1 crashes (unacked), recovered -> requeued because 1 < 2.
  assert_true(q1.try_take() is Success(Some(_)))
  let q2 : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="crash:",
      max_attempts=2,
    ) {
    Success(q) => q
    _ => fail("open 2 failed")
  }
  assert_eq(q2.requeue_unacked(), @Concurrent.Outcome::Success(1))
  assert_eq(q2.pending_count(), 1)
  assert_eq(q2.dead_letter_count(), 0)

  // Attempt 2 crashes (unacked, attempts == 2 == max_attempts) -> requeue_unacked dead-letters it!
  let r2 = match q2.try_take() {
    Success(Some(r)) => r
    other => fail("try_take 2 failed: \{other}")
  }
  assert_eq(r2.attempts, 2)
  let q3 : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="crash:",
      max_attempts=2,
    ) {
    Success(q) => q
    _ => fail("open 3 failed")
  }
  assert_eq(q3.requeue_unacked(), @Concurrent.Outcome::Success(1))
  assert_eq(q3.pending_count(), 0)
  assert_eq(q3.in_flight_count(), 0)
  assert_eq(q3.dead_letter_count(), 1)
  assert_eq(
    q3.dead_letters(),
    @Concurrent.Outcome::Success([{ id, payload: "flaky", attempts: 2, }]),
  )
  q3.shutdown()
}

///|
async test "Effect v4 PersistedQueue: idempotent custom id deduplication and cross-queue isolation" {
  let kv = @Persistence.KeyValueStore::memory()
  let factory = @Persistence.PersistedQueue::make_factory(kv)
  let q1 = factory
    .open(name="first", encode=s => s, decode=s => Ok(s))
    .value_option()
    .unwrap()
  let q2 = factory
    .open(name="second", encode=s => s, decode=s => Ok(s))
    .value_option()
    .unwrap()

  assert_eq(
    q1.offer("v1", id="shared-id"),
    @Concurrent.Outcome::Success("shared-id"),
  )
  // Duplicate offer in same queue is ignored
  assert_eq(
    q1.offer("v1-dup", id="shared-id"),
    @Concurrent.Outcome::Success("shared-id"),
  )
  assert_eq(q1.pending_count(), 1)

  // Same custom id in a DIFFERENT queue is independent!
  assert_eq(
    q2.offer("v2", id="shared-id"),
    @Concurrent.Outcome::Success("shared-id"),
  )
  assert_eq(q2.pending_count(), 1)

  let r1 = q1.try_take().value_option().unwrap().unwrap()
  assert_eq(r1.payload, "v1")
  assert_eq(q1.ack(r1.id), @Concurrent.Outcome::Success(true))
  // Even after ack, custom id stays deduplicated until cleanup TTL expires.
  assert_eq(
    q1.offer("v1-after-ack", id="shared-id"),
    @Concurrent.Outcome::Success("shared-id"),
  )
  assert_eq(q1.try_take(), @Concurrent.Outcome::Success(None))

  let r2 = q2.try_take().value_option().unwrap().unwrap()
  assert_eq(r2.payload, "v2")
  q1.shutdown()
  q2.shutdown()
}

///|
async test "Effect v4 PersistedQueue: offer delay defers first delivery and zero/negative delivers immediately" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let q = @Persistence.PersistedQueue::memory(
      encode=s => s,
      decode=s => Ok(s),
      clock=Some(tc.as_clock()),
      async_clock=ac,
    )
    .value_option()
    .unwrap()

  // Zero and negative delays deliver immediately.
  assert_true(
    q.offer("imm-0", delay=@Concurrent.Duration::zero()) is Success(_),
  )
  assert_true(
    q.offer("imm-neg", delay=@Concurrent.Duration::millis(-500L)) is Success(_),
  )
  assert_eq(q.try_take().value_option().unwrap().unwrap().payload, "imm-0")
  assert_eq(q.try_take().value_option().unwrap().unwrap().payload, "imm-neg")

  // Positive 3s delay does not deliver before 3s and does not consume an attempt.
  assert_true(
    q.offer("delayed", delay=@Concurrent.Duration::seconds(3L)) is Success(_),
  )
  assert_eq(q.try_take(), @Concurrent.Outcome::Success(None))
  ignore(tc.adjust(2_000L))
  assert_eq(q.try_take(), @Concurrent.Outcome::Success(None))
  ignore(tc.adjust(1_000L))
  let r = q.try_take().value_option().unwrap().unwrap()
  assert_eq(r.payload, "delayed")
  assert_eq(r.attempts, 1)
  q.shutdown()
}

///|
async test "Effect v4 PersistedQueue: infinite delay writes nothing and duplicate offer ignores delay" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let q = @Persistence.PersistedQueue::memory(
      encode=s => s,
      decode=s => Ok(s),
      clock=Some(tc.as_clock()),
    )
    .value_option()
    .unwrap()

  // Infinite delay writes neither pending item nor dedupe record.
  assert_eq(
    q.offer("never", id="inf-id", delay=@Concurrent.Duration::infinity()),
    @Concurrent.Outcome::Success("inf-id"),
  )
  assert_eq(q.pending_count(), 0)
  // Therefore the same id can be offered later and delivered!
  assert_eq(
    q.offer("real", id="inf-id"),
    @Concurrent.Outcome::Success("inf-id"),
  )
  assert_eq(q.try_take().value_option().unwrap().unwrap().payload, "real")

  // Duplicate offer does not override an earlier item's delay.
  assert_true(
    q.offer("first", id="dup-delay", delay=@Concurrent.Duration::seconds(3L))
    is Success(_),
  )
  assert_true(q.offer("second", id="dup-delay") is Success(_))
  assert_eq(q.try_take(), @Concurrent.Outcome::Success(None))
  ignore(tc.adjust(3_000L))
  assert_eq(q.try_take().value_option().unwrap().unwrap().payload, "first")
  assert_eq(q.try_take(), @Concurrent.Outcome::Success(None))
  q.shutdown()
}

///|
async test "Effect v4 PersistedQueue: cleanup prunes completed entries by TTL while preserving pending ids" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let q = @Persistence.PersistedQueue::memory(
      encode=s => s,
      decode=s => Ok(s),
      clock=Some(tc.as_clock()),
    )
    .value_option()
    .unwrap()

  // Completed item: id deduplicated within TTL, released after TTL cleanup.
  assert_true(q.offer("done-1", id="cid") is Success(_))
  let r = q.try_take().value_option().unwrap().unwrap()
  assert_eq(q.ack(r.id), @Concurrent.Outcome::Success(true))

  // Unprocessed pending item: id stays deduplicated even past TTL!
  assert_true(q.offer("pend-1", id="pid") is Success(_))

  // Within 30d TTL -> cid still deduplicated
  assert_eq(
    q.cleanup(time_to_live=@Concurrent.Duration::days(30L)),
    @Concurrent.Outcome::Success(0),
  )
  assert_true(q.offer("done-dup", id="cid") is Success(_))
  assert_eq(q.pending_count(), 1) // only pid

  // Advance 2s and run cleanup with 1s TTL -> cid pruned, pid preserved!
  ignore(tc.adjust(2_000L))
  assert_eq(
    q.cleanup(time_to_live=@Concurrent.Duration::seconds(1L)),
    @Concurrent.Outcome::Success(1),
  )
  // pid duplicate still ignored
  assert_true(q.offer("pend-dup", id="pid") is Success(_))
  // cid can now be reused!
  assert_true(q.offer("done-reused", id="cid") is Success(_))
  assert_eq(q.try_take().value_option().unwrap().unwrap().payload, "pend-1")
  assert_eq(
    q.try_take().value_option().unwrap().unwrap().payload,
    "done-reused",
  )
  assert_eq(q.try_take(), @Concurrent.Outcome::Success(None))
  q.shutdown()
}

///|
async test "Effect v4 PersistedQueue: cleanup retains dead letters until failed_time_to_live expires" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let q = @Persistence.PersistedQueue::memory(
      encode=s => s,
      decode=s => Ok(s),
      max_attempts=1,
      clock=Some(tc.as_clock()),
    )
    .value_option()
    .unwrap()

  assert_true(q.offer("bad", id="dl-id") is Success(_))
  let r = q.try_take().value_option().unwrap().unwrap()
  assert_eq(q.nack(r.id, requeue=true), @Concurrent.Outcome::Success(true))
  assert_eq(q.dead_letter_count(), 1)

  // Cleanup without failed_time_to_live retains dead letter and its id dedupe!
  ignore(tc.adjust(5_000L))
  assert_eq(
    q.cleanup(time_to_live=@Concurrent.Duration::seconds(1L)),
    @Concurrent.Outcome::Success(0),
  )
  assert_eq(q.dead_letter_count(), 1)
  assert_true(q.offer("dup", id="dl-id") is Success(_))
  assert_eq(q.pending_count(), 0)

  // Cleanup WITH failed_time_to_live prunes expired dead letter and releases id!
  assert_eq(
    q.cleanup(
      time_to_live=@Concurrent.Duration::days(30L),
      failed_time_to_live=@Concurrent.Duration::seconds(1L),
    ),
    @Concurrent.Outcome::Success(1),
  )
  assert_eq(q.dead_letter_count(), 0)
  assert_true(q.offer("reoffered", id="dl-id") is Success(_))
  assert_eq(q.try_take().value_option().unwrap().unwrap().payload, "reoffered")
  q.shutdown()
}

///|
async test "Effect v4 PersistedQueue: layer_cleanup periodically prunes completed entries on TestClock" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let ac = @Async.AsyncClock::from_test_clock(tc)
  let q = @Persistence.PersistedQueue::memory(
      encode=s => s,
      decode=s => Ok(s),
      clock=Some(tc.as_clock()),
      async_clock=ac,
    )
    .value_option()
    .unwrap()

  assert_true(q.offer("first", id="layer-id") is Success(_))
  let r = q.try_take().value_option().unwrap().unwrap()
  assert_eq(q.ack(r.id), @Concurrent.Outcome::Success(true))

  @async.with_task_group(group => {
    let scope = @Async.AsyncScope::new()
    let layer = @Persistence.PersistedQueue::layer_cleanup(
      q,
      interval=@Concurrent.Duration::minutes(1L),
      clock=ac,
      group~,
      time_to_live=@Concurrent.Duration::hours(1L),
    )
    assert_true(layer.build_with_scope(scope).is_success())

    // Within 1h TTL -> still deduplicated
    ignore(tc.adjust(120_000L))
    @async.pause()
    assert_true(q.offer("dup", id="layer-id") is Success(_))
    assert_eq(q.pending_count(), 0)

    // Advance 2h -> periodic cleanup prunes completed record, id reusable!
    ignore(tc.adjust(7_200_000L))
    @async.pause()
    assert_true(q.offer("reused", id="layer-id") is Success(_))
    assert_eq(q.try_take().value_option().unwrap().unwrap().payload, "reused")

    ignore(scope.close(Succeeded, 2000))
  })
  q.shutdown()
}

///|
async test "Effect v4 PersistedCache: user lookup is interruptible on cancellation" {
  let kv = @Persistence.KeyValueStore::memory()
  let lookup_started : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let lookup_interrupted = Ref(false)
  let lookup_finished = Ref(false)
  let cache : @Persistence.PersistedCache[String, String, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=4,
    key_to_string=k => k,
    encode=v => v,
    decode=s => Ok(s),
    lookup=async fn(_k) {
      ignore(lookup_started.succeed(()))
      let res = @async.handle_cancellation(() => @async.sleep(60_000)) catch {
        _ => None
      }
      if res is None {
        lookup_interrupted.val = true
        return @Concurrent.Outcome::Interrupted(
          UserRequested("lookup cancelled"),
        )
      }
      lookup_finished.val = true
      @Concurrent.Outcome::Success("late")
    },
    ttl=@Concurrent.Duration::minutes(5L),
  )
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => cache.get("slow"))
    ignore(lookup_started.wait())
    task.cancel()
    let out = task.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("task cancelled"))
    }
    assert_true(out.is_interrupted())
  })
  assert_true(lookup_interrupted.val)
  assert_false(lookup_finished.val)
  assert_false(cache.contains("slow"))
}

///|
async test "Effect v4 PersistedCache: caches typed Exit failures and defects across L1 and L2 restarts" {
  let kv = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let fail_calls = Ref(0)
  let defect_calls = Ref(0)

  let cache1 : @Persistence.PersistedCache[String, Int32, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=8,
    key_to_string=k => k,
    encode=v => v.to_string(),
    decode=s => {
      try @json.parse(s[:]) catch {
        _ => Err("bad")
      } noraise {
        Number(n, ..) => Ok(n.to_int())
        _ => Err("bad")
      }
    },
    encode_error=e => e,
    decode_error=s => Ok(s),
    lookup=k => {
      if k == "missing" {
        fail_calls.val = fail_calls.val + 1
        @Concurrent.Outcome::Failure("not-found")
      } else {
        defect_calls.val = defect_calls.val + 1
        @Concurrent.Outcome::Defect({
          message: "boom-defect",
          location: "test",
        })
      }
    },
    ttl=@Concurrent.Duration::hours(1L),
    clock=Some(tc.as_clock()),
    prefix="errcache:",
  )

  // Typed failure cached in L1 & L2
  assert_eq(cache1.get("missing"), @Concurrent.Outcome::Failure("not-found"))
  assert_eq(cache1.get("missing"), @Concurrent.Outcome::Failure("not-found"))
  assert_eq(fail_calls.val, 1)

  // Defect cached in L1 & L2
  assert_true(cache1.get("boom") is Defect(_))
  assert_eq(defect_calls.val, 1)

  // Recreate cache over same KV store (fresh L1) -> hits persisted L2 failures & defects!
  let cache2 : @Persistence.PersistedCache[String, Int32, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=8,
    key_to_string=k => k,
    encode=v => v.to_string(),
    decode=s => {
      try @json.parse(s[:]) catch {
        _ => Err("bad")
      } noraise {
        Number(n, ..) => Ok(n.to_int())
        _ => Err("bad")
      }
    },
    encode_error=e => e,
    decode_error=s => Ok(s),
    lookup=_k => {
      fail_calls.val = fail_calls.val + 1
      defect_calls.val = defect_calls.val + 1
      @Concurrent.Outcome::Success(999)
    },
    ttl=@Concurrent.Duration::hours(1L),
    clock=Some(tc.as_clock()),
    prefix="errcache:",
  )
  assert_eq(cache2.get("missing"), @Concurrent.Outcome::Failure("not-found"))
  match cache2.get("boom") {
    Defect(d) => assert_eq(d.message, "boom-defect")
    other => fail("expected persisted defect, got \{other}")
  }
  assert_eq(fail_calls.val, 1)
  assert_eq(defect_calls.val, 1)

  // set_exit directly seeds Exit::fail and Exit::succeed
  cache2.set_exit("seeded-err", @Concurrent.Exit::fail("seeded"))
  assert_eq(cache2.get("seeded-err"), @Concurrent.Outcome::Failure("seeded"))
}

///|
async test "Effect v4 PersistedCache: stale schema decode failure recomputes and replaces L2 entry" {
  let kv = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  // Seed an old-schema value directly into L2
  assert_true(
    kv.set("schema:u1", "9999999|9999999|old-v1-payload").is_success(),
  )
  let calls = Ref(0)
  let cache : @Persistence.PersistedCache[String, Int32, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=4,
    key_to_string=k => k,
    encode=n => n.to_string(),
    decode=s => {
      try @json.parse(s[:]) catch {
        _ => Err("old schema")
      } noraise {
        Number(n, ..) => Ok(n.to_int())
        _ => Err("old schema")
      }
    },
    lookup=_k => {
      calls.val = calls.val + 1
      @Concurrent.Outcome::Success(42)
    },
    ttl=@Concurrent.Duration::hours(1L),
    clock=Some(tc.as_clock()),
    prefix="schema:",
  )
  assert_eq(cache.get("u1"), @Concurrent.Outcome::Success(42))
  assert_eq(calls.val, 1)

  // Fresh cache instance now hits the replaced valid L2 value without invoking lookup!
  let fresh : @Persistence.PersistedCache[String, Int32, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=4,
    key_to_string=k => k,
    encode=n => n.to_string(),
    decode=s => {
      try @json.parse(s[:]) catch {
        _ => Err("old schema")
      } noraise {
        Number(n, ..) => Ok(n.to_int())
        _ => Err("old schema")
      }
    },
    lookup=_k => @Concurrent.Outcome::Failure("should not run"),
    ttl=@Concurrent.Duration::hours(1L),
    clock=Some(tc.as_clock()),
    prefix="schema:",
  )
  assert_eq(fresh.get("u1"), @Concurrent.Outcome::Success(42))
}

///|
async test "Effect v4 KeyValueStore: modify_if_present leaves missing keys untouched across string, bytes, and typed stores" {
  let kv = @Persistence.KeyValueStore::memory()
  let invoked = Ref(false)
  assert_eq(
    kv.modify_if_present("missing", v => {
      invoked.val = true
      v + "bar"
    }),
    @Concurrent.Outcome::Success(None),
  )
  assert_false(invoked.val)
  assert_eq(kv.size(), @Concurrent.Outcome::Success(0))

  assert_eq(kv.set("foo", "bar"), @Concurrent.Outcome::Success(()))
  assert_eq(
    kv.modify_if_present("foo", v => v + "bar"),
    @Concurrent.Outcome::Success(Some("barbar")),
  )
  assert_eq(kv.get("foo"), @Concurrent.Outcome::Success(Some("barbar")))

  // Bytes variant
  assert_eq(
    kv.modify_bytes_if_present("missing-b", b => b),
    @Concurrent.Outcome::Success(None),
  )
  assert_eq(kv.set_bytes("bin", b"\x01"), @Concurrent.Outcome::Success(()))
  assert_eq(
    kv.modify_bytes_if_present("bin", _b => b"\x02"),
    @Concurrent.Outcome::Success(Some(b"\x02")),
  )

  // Typed store variant
  let typed : @Persistence.TypedKeyValueStore[Int32] = kv.to_typed_store(
    encode=(n : Int32) => n.to_string(),
    decode=s => {
      try @json.parse(s[:]) catch {
        _ => Err("bad")
      } noraise {
        Number(n, ..) => Ok(n.to_int())
        _ => Err("bad")
      }
    },
  )
  assert_eq(
    typed.modify_if_present("no-int", n => n + 1),
    @Concurrent.Outcome::Success(None),
  )
  assert_eq(typed.set("age", 42), @Concurrent.Outcome::Success(()))
  assert_eq(
    typed.modify_if_present("age", n => n + 1),
    @Concurrent.Outcome::Success(Some(43)),
  )
}
