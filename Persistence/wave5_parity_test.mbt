///|
#derive(Eq, @debug.Debug)
priv struct Wave5User {
  id : Int32
  name : String
}

///|
fn wave5_user_schema() -> @Schema.Schema[Wave5User] {
  @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=(id, name) => { id, name, },
    deconstruct=u => (u.id, u.name),
  )
}

///|
async test "Wave5 KeyValueStore::to_schema_store round-trips, validates, and maps CodecError" {
  let kv = @Persistence.KeyValueStore::memory()
  let users = kv.to_schema_store(wave5_user_schema())

  let alice : Wave5User = { id: 1, name: "Alice", }
  assert_eq(users.set("u1", alice), @Concurrent.Outcome::Success(()))
  assert_eq(users.get("u1"), @Concurrent.Outcome::Success(Some(alice)))
  assert_eq(users.get("missing"), @Concurrent.Outcome::Success(None))

  let updated = users.modify_if_present("u1", u => {
    id: u.id,
    name: u.name + "!",
  })
  assert_eq(
    updated,
    @Concurrent.Outcome::Success(Some({ id: 1, name: "Alice!", })),
  )

  // Corrupt JSON in underlying store maps Schema Issue::format() into StoreError::CodecError
  assert_eq(
    kv.set("bad", "{\"id\":\"not-an-int\",\"name\":\"Bob\"}"),
    @Concurrent.Outcome::Success(()),
  )
  match users.get("bad") {
    Failure(@Persistence.StoreError::CodecError(msg)) =>
      assert_true(!msg.is_empty())
    other => fail("expected CodecError on bad decode, got \{other}")
  }

  // Schema check failure on encode maps into StoreError::CodecError
  let positive_int = @Schema.Schema::int().check(@Schema.is_positive())
  let scores = kv.to_schema_store(positive_int)
  assert_eq(scores.set("ok", 42), @Concurrent.Outcome::Success(()))
  assert_eq(scores.get("ok"), @Concurrent.Outcome::Success(Some(42)))
  match scores.set("neg", -5) {
    Failure(@Persistence.StoreError::CodecError(msg)) =>
      assert_true(!msg.is_empty())
    other => fail("expected CodecError on encode check failure, got \{other}")
  }
}

///|
async test "Wave5 KeyValueStore::layer_storage adapts synchronous string storage with binary safety" {
  let backing : Map[String, String] = Map([])
  let custom_tag : @Layer.ServiceTag[@Persistence.KeyValueStore] = @Layer.ServiceTag::new(
    "wave5/storage",
  )
  let layer : @Layer.Layer[String] = @Persistence.KeyValueStore::layer_storage(
    get=k => backing.get(k),
    set=(k, v) => backing[k] = v,
    remove=k => ignore(backing.remove(k)),
    clear=() => backing.clear(),
    keys=() => {
      let out : Array[String] = []
      backing.each((k, _v) => out.push(k))
      out
    },
    tag=custom_tag,
  )
  let (out, _cause) = @Layer.with_layer(layer, ctx => {
    let kv = ctx.get(custom_tag).unwrap()
    assert_eq(kv.set("greeting", "hello"), @Concurrent.Outcome::Success(()))
    assert_eq(kv.get("greeting"), @Concurrent.Outcome::Success(Some("hello")))
    // Non-UTF-8 binary payload round-trips losslessly
    let raw = Bytes::from_array([b'\xFF', b'\x00', b'\xFE', b'\x42'])
    assert_eq(kv.set_bytes("bin", raw), @Concurrent.Outcome::Success(()))
    assert_eq(kv.get_bytes("bin"), @Concurrent.Outcome::Success(Some(raw)))
    assert_eq(kv.remove("greeting"), @Concurrent.Outcome::Success(true))
    assert_eq(kv.remove("greeting"), @Concurrent.Outcome::Success(false))
    let ks = kv.keys().value_option().unwrap()
    assert_eq(ks, ["bin"])
    assert_eq(kv.clear(), @Concurrent.Outcome::Success(()))
    assert_eq(kv.is_empty(), @Concurrent.Outcome::Success(true))
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(out, @Concurrent.Outcome::Success(true))
  assert_true(backing.is_empty())
}

///|
test "Wave5 Persistable::exit_schema round-trips Success and all Cause variants losslessly" {
  let schema = @Persistence.Persistable::exit_schema(
    @Schema.Schema::int(),
    @Schema.Schema::string(),
  )

  // ExitSuccess encodes as {"_tag":"Success","value":...}
  let ok_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(42)
  let ok_json = schema.encode(ok_exit)
  match ok_json {
    @json.Json::Object(obj) => {
      assert_eq(obj.get("_tag"), Some(@json.Json::string("Success")))
      assert_eq(obj.get("value"), Some(@json.Json::number(42.0)))
    }
    _ => fail("expected JSON object for ExitSuccess")
  }
  assert_eq(schema.decode_result(ok_json), Ok(ok_exit))

  // Typed Fail(e)
  let fail_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail(
    "not_found",
  )
  let fail_str = schema.encode_json_string_result(fail_exit).unwrap()
  assert_eq(schema.decode_json_string_result(fail_str), Ok(fail_exit))

  // Die(defect)
  let die_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::die({
    message: "boom",
    location: "worker.mbt:10",
  })
  let die_str = schema.encode_json_string_result(die_exit).unwrap()
  assert_eq(schema.decode_json_string_result(die_str), Ok(die_exit))

  // All 5 CancelReason variants
  let reasons : Array[@Concurrent.CancelReason] = [
    UserRequested("cancel"),
    SiblingFailed("peer"),
    TimedOut(1234567890123L),
    Superseded("newer"),
    Shutdown("sigterm"),
  ]
  for r in reasons {
    let int_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::interrupt(
      r,
    )
    // Effect's Cause JSON carries no interrupt reason ("fiberId": null), so
    // the reason does not survive the round trip, only the interruption.
    let encoded = schema.encode_json_string_result(int_exit).unwrap()
    assert_eq(
      encoded, "{\"_tag\":\"Failure\",\"cause\":[{\"_tag\":\"Interrupt\",\"fiberId\":null}]}",
    )
    guard schema.decode_json_string_result(encoded) is Ok(ExitFailure(cause)) else {
      fail("interrupt did not decode")
    }
    assert_true(cause.has_interrupt())
  }

  // Empty Cause
  let empty_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::ExitFailure(
    @Concurrent.Cause::empty(),
  )
  let empty_str = schema.encode_json_string_result(empty_exit).unwrap()
  assert_eq(schema.decode_json_string_result(empty_str), Ok(empty_exit))

  // Multi-reason Sequential Cause (Fail + Die + Interrupt + Cleanup)
  let multi_cause = @Concurrent.Cause::fail("e1")
    .combine(@Concurrent.Cause::die({ message: "d1", location: "loc", }))
    .combine(@Concurrent.Cause::interrupt(TimedOut(500L)))
    .combine(
      @Concurrent.Cause::cleanup({
        resource: "db",
        message: "close failed",
        timed_out: true,
      }),
    )
  let multi_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::ExitFailure(
    multi_cause,
  )
  let multi_str = schema.encode_json_string_result(multi_exit).unwrap()
  // Effect's flat reason array; the interrupt keeps no reason (see above).
  let expected_multi : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::ExitFailure(
    @Concurrent.Cause::fail("e1")
    .combine(@Concurrent.Cause::die({ message: "d1", location: "loc", }))
    .combine(
      @Concurrent.Cause::interrupt(UserRequested("interrupted (persisted)")),
    )
    .combine(
      @Concurrent.Cause::cleanup({
        resource: "db",
        message: "close failed",
        timed_out: true,
      }),
    ),
  )
  assert_eq(schema.decode_json_string_result(multi_str), Ok(expected_multi))

  // Parallel Cause decoding compatibility
  let parallel_raw =
    #|{"_tag":"Failure","cause":{"_tag":"Parallel","left":{"_tag":"Fail","error":"left-err"},"right":{"_tag":"Fail","error":"right-err"}}}
  let expected_par : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::ExitFailure(
    @Concurrent.Cause::fail("left-err").combine(
      @Concurrent.Cause::fail("right-err"),
    ),
  )
  assert_eq(schema.decode_json_string_result(parallel_raw), Ok(expected_par))
}

///|
async test "Wave5 Persistable::from_schema and ResultPersistence::layer_backing_{memory,kvs}" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let clk = tc.as_clock()
  let desc : @Persistence.Persistable[Int32, Wave5User, String] = @Persistence.Persistable::from_schema(
    success=wave5_user_schema(),
    failure=@Schema.Schema::string(),
  )
  assert_eq(desc.primary_key(7), "7")

  let custom_desc : @Persistence.Persistable[Int32, Wave5User, String] = @Persistence.Persistable::from_schema(
    success=wave5_user_schema(),
    failure=@Schema.Schema::string(),
    primary_key=k => "user:\{k}",
  )
  assert_eq(custom_desc.primary_key(7), "user:7")

  // layer_backing_memory
  let mem_layer : @Layer.Layer[String] = @Persistence.ResultPersistence::layer_backing_memory(
    clock=Some(clk),
  )
  let (mem_res, _) = @Layer.with_layer(mem_layer, ctx => {
    let rp = ctx.get(@Persistence.ResultPersistence::tag()).unwrap()
    let store = rp.make_store(store_id="users", persistable=custom_desc, time_to_live=(
      _ex,
      _k,
    ) => @Concurrent.Duration::millis(500L))
    let alice : Wave5User = { id: 7, name: "Alice", }
    assert_eq(
      store.set(7, @Concurrent.Exit::succeed(alice)),
      @Concurrent.Outcome::Success(()),
    )
    assert_eq(
      store.get(7),
      @Concurrent.Outcome::Success(Some(@Concurrent.Exit::succeed(alice))),
    )
    ignore(tc.adjust(600L))
    assert_eq(store.get(7), @Concurrent.Outcome::Success(None))
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(mem_res, @Concurrent.Outcome::Success(true))

  // layer_backing_kvs shares underlying KeyValueStore across layer builds
  let shared_kv = @Persistence.KeyValueStore::memory()
  let kvs_layer : @Layer.Layer[String] = @Persistence.ResultPersistence::layer_backing_kvs(
    shared_kv,
    clock=Some(clk),
  )
  let err_exit : @Concurrent.Exit[Wave5User, String] = @Concurrent.Exit::fail(
    "quota",
  )
  let (w_res, _) = @Layer.with_layer(kvs_layer, ctx => {
    let rp = ctx.get(@Persistence.ResultPersistence::tag()).unwrap()
    let store = rp.make_store(store_id="s1", persistable=desc)
    assert_eq(store.set(99, err_exit), @Concurrent.Outcome::Success(()))
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(w_res, @Concurrent.Outcome::Success(true))
  let (r_res, _) = @Layer.with_layer(kvs_layer, ctx => {
    let rp = ctx.get(@Persistence.ResultPersistence::tag()).unwrap()
    let store = rp.make_store(store_id="s1", persistable=desc)
    assert_eq(store.get(99), @Concurrent.Outcome::Success(Some(err_exit)))
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(r_res, @Concurrent.Outcome::Success(true))
}

///|
async test "Wave5 PersistedQueue::layer_store_memory provides PersistedQueueFactory" {
  let layer : @Layer.Layer[String] = @Persistence.PersistedQueue::layer_store_memory()
  let (res, _) = @Layer.with_layer(layer, ctx => {
    let factory = ctx.get(@Persistence.PersistedQueueFactory::tag()).unwrap()
    let q = factory
      .open(name="tasks", encode=s => s, decode=s => Ok(s))
      .value_option()
      .unwrap()
    let id = q.offer("work-1").value_option().unwrap()
    assert_true(!id.is_empty())
    let receipt = q.take_receipt().value_option().unwrap().unwrap()
    assert_eq(receipt.payload, "work-1")
    assert_eq(q.ack(receipt.id), @Concurrent.Outcome::Success(true))
    assert_true(q.is_empty())
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(res, @Concurrent.Outcome::Success(true))
}
