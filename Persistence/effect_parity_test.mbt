///|
fn parse_test_int(s : String) -> Result[Int32, String] {
  try @json.parse(s[:]) catch {
    _ => Err("not an int: \{s}")
  } noraise {
    Number(n, ..) => Ok(n.to_int())
    _ => Err("not a number: \{s}")
  }
}

///|
async test "KeyValueStore prefix isolation, clear_prefix, is_empty, modify_bytes, make_string_only, and Layer" {
  let root = @Persistence.KeyValueStore::memory()
  assert_eq(root.is_empty(), @Concurrent.Outcome::Success(true))
  assert_eq(root.set("global", "g"), @Concurrent.Outcome::Success(()))
  assert_eq(root.is_empty(), @Concurrent.Outcome::Success(false))

  // Use Effect #alias(prefix)
  let tenant_a = root.prefix("tenant:a:")
  let tenant_b = root.prefix("tenant:b:")
  assert_eq(tenant_a.is_empty(), @Concurrent.Outcome::Success(true))
  assert_eq(tenant_a.set("k1", "v1"), @Concurrent.Outcome::Success(()))
  assert_eq(tenant_a.set("k2", "v2"), @Concurrent.Outcome::Success(()))
  assert_eq(tenant_b.set("k1", "other"), @Concurrent.Outcome::Success(()))
  assert_eq(tenant_a.size(), @Concurrent.Outcome::Success(2))
  assert_eq(tenant_b.size(), @Concurrent.Outcome::Success(1))
  assert_eq(tenant_a.get("k1"), @Concurrent.Outcome::Success(Some("v1")))
  assert_eq(tenant_b.get("k1"), @Concurrent.Outcome::Success(Some("other")))

  // clear_prefix only removes tenant:a:* keys
  assert_eq(root.clear_prefix("tenant:a:"), @Concurrent.Outcome::Success(()))
  assert_eq(tenant_a.is_empty(), @Concurrent.Outcome::Success(true))
  assert_eq(tenant_b.get("k1"), @Concurrent.Outcome::Success(Some("other")))
  assert_eq(root.get("global"), @Concurrent.Outcome::Success(Some("g")))

  // modify_bytes (and #alias(modify_uint8_array) + #alias(get_uint8_array))
  let b1 = b"\x01\x02"
  let b2 = b"\x01\x02\xff"
  let seen_cur1 : Ref[Bytes?] = { val: Some(b"\x99"), }
  assert_eq(
    root.modify_bytes("bin", cur => {
      seen_cur1.val = cur
      Some(b1)
    }),
    @Concurrent.Outcome::Success(Some(b1)),
  )
  assert_eq(seen_cur1.val, None)
  let seen_cur2 : Ref[Bytes?] = { val: None, }
  assert_eq(
    root.modify_uint8_array("bin", cur => {
      seen_cur2.val = cur
      Some(b2)
    }),
    @Concurrent.Outcome::Success(Some(b2)),
  )
  assert_eq(seen_cur2.val, Some(b1))
  assert_eq(root.get_uint8_array("bin"), @Concurrent.Outcome::Success(Some(b2)))
  assert_eq(
    root.modify_bytes("bin", _ => None),
    @Concurrent.Outcome::Success(None),
  )
  assert_eq(root.has("bin"), @Concurrent.Outcome::Success(false))

  // make_string_only stores valid UTF-8 verbatim and round-trips arbitrary binary bytes losslessly
  let backing : Map[String, String] = Map([])
  let str_kv = @Persistence.KeyValueStore::make_string_only(
    get=k => @Concurrent.Outcome::Success(backing.get(k)),
    set=(k, v) => {
      backing[k] = v
      @Concurrent.Outcome::Success(())
    },
    remove=k => {
      if backing.contains(k) {
        ignore(backing.remove(k))
        @Concurrent.Outcome::Success(true)
      } else {
        @Concurrent.Outcome::Success(false)
      }
    },
    keys=() => {
      let out : Array[String] = []
      backing.each((k, _v) => out.push(k))
      @Concurrent.Outcome::Success(out)
    },
    clear=() => {
      backing.clear()
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(str_kv.set("greeting", "hello"), @Concurrent.Outcome::Success(()))
  assert_eq(backing.get("greeting"), Some("hello"))
  assert_eq(str_kv.get("greeting"), @Concurrent.Outcome::Success(Some("hello")))
  let raw_bin = b"\xff\x00\xfe\x80"
  assert_eq(str_kv.set_bytes("raw", raw_bin), @Concurrent.Outcome::Success(()))
  assert_eq(
    str_kv.get_bytes("raw"),
    @Concurrent.Outcome::Success(Some(raw_bin)),
  )

  // KeyValueStore::make alias works identically to KeyValueStore::custom
  let via_make = @Persistence.KeyValueStore::make(
    get=k => root.get_bytes(k),
    set=(k, v) => root.set(k, @utf8.decode_lossy(v)),
    remove=k => root.remove(k),
    keys=() => root.keys(),
    clear=() => root.clear(),
  )
  assert_eq(via_make.get("global"), @Concurrent.Outcome::Success(Some("g")))

  // Layer::layer_memory + Layer::layer
  let kv_layer : @Layer.Layer[String] = @Persistence.KeyValueStore::layer_memory()
  let (res, cleanup_cause) = @Layer.with_layer(kv_layer, ctx => {
    let kv = match ctx.get(@Persistence.KeyValueStore::tag()) {
      Some(s) => s
      None => return @Concurrent.Outcome::Failure("missing KeyValueStore")
    }
    ignore(kv.set("layer_key", "ok"))
    match kv.get("layer_key") {
      Success(Some(v)) => @Concurrent.Outcome::Success(v)
      _ => @Concurrent.Outcome::Failure("read failed")
    }
  })
  assert_eq(res, @Concurrent.Outcome::Success("ok"))
  assert_true(cleanup_cause.is_empty())
}

///|
async test "TypedKeyValueStore for_codec/to_typed_store CRUD, modify, prefix, and codec error" {
  let base = @Persistence.KeyValueStore::memory()
  let int_store : @Persistence.TypedKeyValueStore[Int32] = base.to_typed_store(
    encode=n => n.to_string(),
    decode=parse_test_int,
  )
  assert_eq(int_store.is_empty(), @Concurrent.Outcome::Success(true))
  assert_eq(int_store.set("count", 10), @Concurrent.Outcome::Success(()))
  assert_eq(int_store.get("count"), @Concurrent.Outcome::Success(Some(10)))
  assert_eq(
    int_store.modify("count", cur => {
      match cur {
        Some(n) => Some(n + 5)
        None => Some(1)
      }
    }),
    @Concurrent.Outcome::Success(Some(15)),
  )
  assert_eq(int_store.get("count"), @Concurrent.Outcome::Success(Some(15)))

  // Prefix isolation on typed store
  let sub = int_store.prefix("sub:")
  assert_eq(sub.set("x", 99), @Concurrent.Outcome::Success(()))
  assert_eq(sub.size(), @Concurrent.Outcome::Success(1))
  assert_eq(sub.get("x"), @Concurrent.Outcome::Success(Some(99)))
  assert_eq(sub.clear(), @Concurrent.Outcome::Success(()))
  assert_eq(sub.is_empty(), @Concurrent.Outcome::Success(true))
  assert_eq(int_store.get("count"), @Concurrent.Outcome::Success(Some(15)))

  // Modify to None removes entry
  assert_eq(
    int_store.modify("count", _ => None),
    @Concurrent.Outcome::Success(None),
  )
  assert_eq(int_store.has("count"), @Concurrent.Outcome::Success(false))

  // Corrupt underlying entry yields CodecError
  assert_eq(base.set("bad", "not_a_number"), @Concurrent.Outcome::Success(()))
  match int_store.get("bad") {
    Failure(@Persistence.StoreError::CodecError(_)) => ()
    other => fail("expected CodecError, got \{other}")
  }
}

///|
async test "Persistable and ResultPersistence TTL expiration with TestClock and Layer composition" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let clk = tc.as_clock()
  let desc : @Persistence.Persistable[String, Int32, String] = @Persistence.Persistable::make(
    primary_key=k => "user:\{k}",
    encode_success=v => v.to_string(),
    decode_success=parse_test_int,
    encode_error=e => e,
    decode_error=s => Ok(s),
  )

  // Exit round-trip serialization (Success, Failure, Defect)
  match desc.serialize_exit(@Concurrent.Exit::ExitSuccess(42)) {
    Ok(raw) =>
      assert_eq(
        desc.deserialize_exit(raw),
        Ok(@Concurrent.Exit::ExitSuccess(42)),
      )
    Err(_) => fail("serialize_exit failed")
  }
  match desc.serialize_exit(@Concurrent.Exit::fail("not_found")) {
    Ok(raw) =>
      assert_eq(
        desc.deserialize_exit(raw),
        Ok(@Concurrent.Exit::fail("not_found")),
      )
    Err(_) => fail("serialize_exit fail failed")
  }
  match
    desc.serialize_exit(
      @Concurrent.Exit::die({ message: "boom", location: "test", }),
    ) {
    Ok(raw) =>
      assert_eq(
        desc.deserialize_exit(raw),
        Ok(@Concurrent.Exit::die({ message: "boom", location: "test", })),
      )
    Err(_) => fail("serialize_exit die failed")
  }

  // ttl_to_expires_ms helper (#alias(unsafe_ttl_to_expires))
  assert_eq(
    @Persistence.ResultPersistence::unsafe_ttl_to_expires(
      clk,
      Some(@Concurrent.Duration::millis(500L)),
    ),
    Some(1_500L),
  )
  assert_eq(
    @Persistence.ResultPersistence::ttl_to_expires_ms(
      clk,
      Some(@Concurrent.Duration::Infinity),
    ),
    None,
  )

  // ResultPersistenceStore with per-exit TTL driven by TestClock
  let kv = @Persistence.KeyValueStore::memory()
  let rp = @Persistence.ResultPersistence::from_kv(kv, clock=Some(clk))
  let store = rp.make_store(store_id="users", persistable=desc, time_to_live=(
    exit,
    _k,
  ) => {
    if exit.is_success() {
      @Concurrent.Duration::millis(1_000L)
    } else {
      @Concurrent.Duration::millis(200L)
    }
  })
  let mut compute_calls = 0
  let r1 = store.get_or_compute("alice", _k => {
    compute_calls = compute_calls + 1
    @Concurrent.Exit::ExitSuccess(100)
  })
  assert_eq(
    r1,
    @Concurrent.Outcome::Success(@Concurrent.Exit::ExitSuccess(100)),
  )
  assert_eq(compute_calls, 1)

  // Still fresh at +500ms -> cache hit, no recompute
  ignore(tc.adjust(500L))
  let r2 = store.get_or_compute("alice", _k => {
    compute_calls = compute_calls + 1
    @Concurrent.Exit::ExitSuccess(200)
  })
  assert_eq(
    r2,
    @Concurrent.Outcome::Success(@Concurrent.Exit::ExitSuccess(100)),
  )
  assert_eq(compute_calls, 1)

  // Expired at +500ms more (total 1000ms) -> miss & recompute
  ignore(tc.adjust(500L))
  assert_eq(store.get("alice"), @Concurrent.Outcome::Success(None))
  let r3 = store.get_or_compute("alice", _k => {
    compute_calls = compute_calls + 1
    @Concurrent.Exit::ExitSuccess(300)
  })
  assert_eq(
    r3,
    @Concurrent.Outcome::Success(@Concurrent.Exit::ExitSuccess(300)),
  )
  assert_eq(compute_calls, 2)

  // Zero TTL skips persistence
  assert_eq(
    store.set(
      "ephemeral",
      @Concurrent.Exit::ExitSuccess(7),
      ttl=@Concurrent.Duration::zero(),
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(store.get("ephemeral"), @Concurrent.Outcome::Success(None))

  // Failure exit expires faster (200ms)
  assert_eq(
    store.set("bob", @Concurrent.Exit::fail("missing")),
    @Concurrent.Outcome::Success(()),
  )
  ignore(tc.adjust(150L))
  assert_eq(
    store.get("bob"),
    @Concurrent.Outcome::Success(Some(@Concurrent.Exit::fail("missing"))),
  )
  ignore(tc.adjust(100L))
  assert_eq(store.get("bob"), @Concurrent.Outcome::Success(None))

  // set_many & get_many
  assert_eq(
    store.set_many(
      [
        ("m1", @Concurrent.Exit::ExitSuccess(1)),
        ("m2", @Concurrent.Exit::ExitSuccess(2)),
      ][:],
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    store.get_many(["m1", "missing", "m2"][:]),
    @Concurrent.Outcome::Success([
      Some(@Concurrent.Exit::ExitSuccess(1)),
      None,
      Some(@Concurrent.Exit::ExitSuccess(2)),
    ]),
  )

  // Layer composition: KeyValueStore::layer_memory |> ResultPersistence::layer_kvs
  let kv_l : @Layer.Layer[String] = @Persistence.KeyValueStore::layer_memory()
  let rp_l : @Layer.Layer[String] = @Persistence.ResultPersistence::layer_kvs(
    on_missing=m => m,
    clock=Some(clk),
  )
  let composed = rp_l.provide_merge(kv_l)
  let (layer_out, _) = @Layer.with_layer(composed, ctx => {
    match ctx.get(@Persistence.ResultPersistence::tag()) {
      Some(p) => {
        let st = p.make_store(store_id="s", persistable=desc)
        ignore(st.set("k", @Concurrent.Exit::ExitSuccess(9)))
        match st.get("k") {
          Success(Some(ExitSuccess(v))) => @Concurrent.Outcome::Success(v)
          _ => @Concurrent.Outcome::Failure("missing")
        }
      }
      None => @Concurrent.Outcome::Failure("no ResultPersistence")
    }
  })
  assert_eq(layer_out, @Concurrent.Outcome::Success(9))
}

///|
async test "PersistedQueue transactional take, dead-letter, crash requeue, cancellation safety, and Layer" {
  let kv = @Persistence.KeyValueStore::memory()
  let q = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="jobs",
      max_attempts=2,
    ) {
    Success(q) => q
    _ => fail("open failed")
  }
  assert_true(q.is_empty())
  assert_eq(q.size(), 0)

  // offer_all + take auto-ack on Success
  let ids = match q.offer_all(["job-1", "job-2"][:]) {
    Success(xs) => xs
    other => fail("offer_all failed: \{other}")
  }
  assert_eq(ids.length(), 2)
  assert_eq(q.size(), 2)
  let handled1 = q.take(
    (payload, receipt) => {
      if receipt.attempts != 1 {
        return @Concurrent.Outcome::Failure("expected attempt 1")
      }
      @Concurrent.Outcome::Success(payload + ":done")
    },
    on_store_error=e => e.to_string(),
  )
  assert_eq(handled1, @Concurrent.Outcome::Success(Some("job-1:done")))
  assert_eq(q.size(), 1)
  assert_eq(q.in_flight_count(), 0)

  // take auto-nack on Failure requeues until max_attempts, then dead-letters
  let fail1 : @Concurrent.Outcome[String?, String] = q.take(
    (_payload, receipt) => {
      if receipt.attempts != 1 {
        return @Concurrent.Outcome::Failure("wrong attempt")
      }
      @Concurrent.Outcome::Failure("transient")
    },
    on_store_error=e => e.to_string(),
  )
  assert_eq(fail1, @Concurrent.Outcome::Failure("transient"))
  assert_eq(q.pending_count(), 1)
  assert_eq(q.dead_letter_count(), 0)

  let fail2 : @Concurrent.Outcome[String?, String] = q.take(
    (_payload, receipt) => {
      if receipt.attempts != 2 {
        return @Concurrent.Outcome::Failure("wrong attempt")
      }
      @Concurrent.Outcome::Failure("permanent")
    },
    on_store_error=e => e.to_string(),
  )
  assert_eq(fail2, @Concurrent.Outcome::Failure("permanent"))
  assert_eq(q.pending_count(), 0)
  assert_eq(q.dead_letter_count(), 1)

  // Crash recovery: claim a message, drop queue handle without ack, reopen & requeue_unacked
  ignore(q.offer("crash-job"))
  let claimed = match q.try_take() {
    Success(Some(r)) => r
    other => fail("try_take failed: \{other}")
  }
  assert_eq(claimed.payload, "crash-job")
  assert_eq(q.in_flight_count(), 1)

  let recovered = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="jobs",
      max_attempts=3,
    ) {
    Success(r) => r
    _ => fail("reopen failed")
  }
  assert_eq(recovered.in_flight_count(), 1)
  assert_eq(recovered.dead_letter_count(), 1)
  assert_eq(recovered.requeue_unacked(), @Concurrent.Outcome::Success(1))
  assert_eq(recovered.in_flight_count(), 0)
  assert_eq(recovered.pending_count(), 1)

  // Cancellation inside take handler requeues item safely instead of leaking in-flight
  let started : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let blocker : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let t = group.spawn(() => {
      recovered.take(
        (_payload, _receipt) => {
          ignore(started.succeed(()))
          blocker.wait().to_outcome()
        },
        on_store_error=e => e.to_string(),
      )
    })
    ignore(started.wait())
    t.cancel()
    let out = t.wait()
    assert_true(out.is_interrupted())
  })
  assert_eq(recovered.in_flight_count(), 0)
  assert_eq(recovered.pending_count(), 1)

  // Scoped PersistedQueue::layer automatically shuts down on scope exit
  let q_tag : @Layer.ServiceTag[@Persistence.PersistedQueue[String]] = @Layer.ServiceTag::new(
    "test/PersistedQueue",
  )
  let q_layer = @Persistence.PersistedQueue::layer(
    tag=q_tag,
    store=@Persistence.KeyValueStore::memory(),
    encode=s => s,
    decode=s => Ok(s),
  )
  let captured : Ref[@Persistence.PersistedQueue[String]?] = { val: None, }
  let (l_out, _) = @Layer.with_layer(q_layer, ctx => {
    let lq = match ctx.get(q_tag) {
      Some(x) => x
      None =>
        return @Concurrent.Outcome::Failure(@Persistence.StoreError::Closed)
    }
    captured.val = Some(lq)
    if lq.is_shutdown() {
      return @Concurrent.Outcome::Failure(@Persistence.StoreError::Closed)
    }
    ignore(lq.offer("hello"))
    @Concurrent.Outcome::Success(lq.size())
  })
  assert_eq(l_out, @Concurrent.Outcome::Success(1))
  match captured.val {
    Some(lq) => assert_true(lq.is_shutdown())
    None => fail("queue not captured")
  }
}

///|
async test "PersistedCache TestClock TTL expiration, size, and contains without invoking lookup" {
  let tc = @Concurrent.TestClock::new(start_ms=5_000L)
  let kv = @Persistence.KeyValueStore::memory()
  let mut calls = 0
  let cache : @Persistence.PersistedCache[String, String, String] = @Persistence.PersistedCache::make(
    store=kv,
    capacity=4,
    key_to_string=k => k,
    encode=v => v,
    decode=s => Ok(s),
    lookup=k => {
      calls = calls + 1
      @Concurrent.Outcome::Success("val:\{k}:\{calls}")
    },
    ttl=@Concurrent.Duration::millis(500L),
    clock=Some(tc.as_clock()),
  )
  assert_eq(cache.size(), 0)
  assert_false(cache.contains("a"))
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success("val:a:1"))
  assert_eq(cache.size(), 1)
  assert_true(cache.contains("a"))
  assert_eq(calls, 1)

  // Advance past TTL -> contains returns false without calling lookup
  ignore(tc.adjust(600L))
  assert_false(cache.contains("a"))
  assert_eq(calls, 1)
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success("val:a:2"))
  assert_eq(calls, 2)
}
