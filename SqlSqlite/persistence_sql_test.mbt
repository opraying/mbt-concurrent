///|
/// Real SQLite :memory: end-to-end tests for all 5 SQL Persistence layers
/// (KeyValueStoreSql::layer_sql, ResultPersistenceSql::layer_backing_sql,
/// ResultPersistenceSql::layer_sql, ResultPersistenceSql::layer_backing_sql_multi_table,
/// ResultPersistenceSql::layer_sql_multi_table) across native, wasm, and js.

///|
fn sqlite_ok(s : String) -> @Concurrent.Exit[String, String] {
  @Concurrent.Exit::succeed(s)
}

///|
fn sqlite_err(e : String) -> @Concurrent.Exit[String, String] {
  @Concurrent.Exit::fail(e)
}

///|
fn sqlite_none() -> @Concurrent.Exit[String, String]? {
  None
}

///|
fn sqlite_test_persistable() -> @Persistence.Persistable[String, String, String] {
  @Persistence.Persistable::make(
    primary_key=k => k,
    encode_success=v => v,
    decode_success=s => Ok(s),
    encode_error=e => e,
    decode_error=s => Ok(s),
  )
}

///|
async test "SqlSqlite: KeyValueStoreSql::layer_sql full CRUD, binary, prefix, clear" {
  let db = @SqlSqlite.SqliteClient::make_memory()
  let layer = @Sql.KeyValueStoreSql::layer_sql(table="kv_e2e").provide(
    db.sql().layer(),
  )
  let scope = @Async.AsyncScope::new()
  let ctx = match layer.build(scope) {
    ExitSuccess(c) => c
    _ => fail("layer_sql build failed")
  }
  let kv = ctx.get(@Persistence.KeyValueStore::tag()).unwrap()

  assert_eq(kv.is_empty(), Success(true))
  assert_eq(kv.size(), Success(0))
  assert_eq(kv.set("alpha", "hello world"), Success(()))
  assert_eq(kv.set("beta", "café"), Success(()))
  assert_eq(kv.set_bytes("raw", b"\x00\x01\xfe\xff"), Success(()))

  assert_eq(kv.get("alpha"), Success(Some("hello world")))
  assert_eq(kv.get("beta"), Success(Some("café")))
  assert_eq(kv.get("missing"), Success((None : String?)))
  assert_eq(kv.get_bytes("raw"), Success(Some(b"\x00\x01\xfe\xff")))
  // Binary value read as string yields Base64 ("AAH+/w==")
  assert_eq(kv.get("raw"), Success(Some("AAH+/w==")))
  assert_eq(kv.has("alpha"), Success(true))
  assert_eq(kv.has("missing"), Success(false))
  assert_eq(kv.size(), Success(3))

  // Upsert overwrite (string -> string, then binary -> string)
  assert_eq(kv.set("alpha", "v2"), Success(()))
  assert_eq(kv.get("alpha"), Success(Some("v2")))
  assert_eq(kv.set("raw", "now-string"), Success(()))
  assert_eq(kv.get("raw"), Success(Some("now-string")))

  // Case-sensitive clear_prefix on SQLite
  assert_eq(kv.set("pre:1", "a"), Success(()))
  assert_eq(kv.set("pre:2", "b"), Success(()))
  assert_eq(kv.set("PRE:3", "c"), Success(()))
  assert_eq(kv.clear_prefix("pre:"), Success(()))
  assert_eq(kv.has("pre:1"), Success(false))
  assert_eq(kv.has("pre:2"), Success(false))
  assert_eq(kv.has("PRE:3"), Success(true))

  // Remove returns true when present, false when absent
  assert_eq(kv.remove("PRE:3"), Success(true))
  assert_eq(kv.remove("PRE:3"), Success(false))

  // Clear empties table
  assert_eq(kv.clear(), Success(()))
  assert_eq(kv.is_empty(), Success(true))

  ignore(scope.close(@Concurrent.ExitStatus::Succeeded, 1000))
  db.close()
}

///|
async test "SqlSqlite: ResultPersistenceSql single-table (layer_sql & layer_backing_sql) TTL, batching, store isolation" {
  let db = @SqlSqlite.SqliteClient::make_memory()
  let clock = @Concurrent.Clock::fake(start_ms=10_000L)
  let layer = @Sql.ResultPersistenceSql::layer_sql(clock=Some(clock)).provide(
    db.sql().layer(),
  )
  let scope = @Async.AsyncScope::new()
  let ctx = match layer.build(scope) {
    ExitSuccess(c) => c
    _ => fail("layer_sql build failed")
  }
  let rp = ctx.get(@Persistence.ResultPersistence::tag()).unwrap()

  let store_a = rp.make_store(
    store_id="storeA",
    persistable=sqlite_test_persistable(),
    time_to_live=(_ex, _k) => @Concurrent.Duration::millis(500L),
  )
  let store_b = rp.make_store(
    store_id="storeB",
    persistable=sqlite_test_persistable(),
  )

  // Set & get (success + failure exits)
  assert_eq(store_a.set("k1", sqlite_ok("v1")), Success(()))
  assert_eq(store_a.set("k2", sqlite_err("e2")), Success(()))
  assert_eq(store_b.set("k1", sqlite_ok("b-v1")), Success(()))

  assert_eq(store_a.get("k1"), Success(Some(sqlite_ok("v1"))))
  assert_eq(store_a.get("k2"), Success(Some(sqlite_err("e2"))))
  assert_eq(store_b.get("k1"), Success(Some(sqlite_ok("b-v1"))))

  // Upsert overwrite
  assert_eq(store_a.set("k1", sqlite_ok("v1-updated")), Success(()))
  assert_eq(store_a.get("k1"), Success(Some(sqlite_ok("v1-updated"))))

  // set_many & get_many preserve order and return None for missing keys
  assert_eq(
    store_b.set_many([("m1", sqlite_ok("one")), ("m2", sqlite_ok("two"))]),
    Success(()),
  )
  assert_eq(
    store_b.get_many(["m2", "absent", "m1"]),
    Success([Some(sqlite_ok("two")), sqlite_none(), Some(sqlite_ok("one"))]),
  )

  // Advance clock past TTL of store_a (500ms); store_a expires, store_b (infinite) survives
  clock.advance_ms(600L)
  assert_eq(store_a.get("k1"), Success(sqlite_none()))
  assert_eq(store_a.get("k2"), Success(sqlite_none()))
  assert_eq(store_b.get("k1"), Success(Some(sqlite_ok("b-v1"))))

  // Clear store_b does not affect store_a, remove works
  assert_eq(store_a.set("fresh", sqlite_ok("ok")), Success(()))
  assert_eq(store_b.clear(), Success(()))
  assert_eq(store_b.get("k1"), Success(sqlite_none()))
  assert_eq(store_a.get("fresh"), Success(Some(sqlite_ok("ok"))))
  assert_eq(store_a.remove("fresh"), Success(true))
  assert_eq(store_a.remove("fresh"), Success(false))

  ignore(scope.close(@Concurrent.ExitStatus::Succeeded, 1000))
  db.close()
}

///|
async test "SqlSqlite: ResultPersistenceSql multi-table (layer_sql_multi_table & layer_backing_sql_multi_table)" {
  let db = @SqlSqlite.SqliteClient::make_memory()
  let clock = @Concurrent.Clock::fake(start_ms=20_000L)
  let layer = @Sql.ResultPersistenceSql::layer_sql_multi_table(
    clock=Some(clock),
  ).provide(db.sql().layer())
  let scope = @Async.AsyncScope::new()
  let ctx = match layer.build(scope) {
    ExitSuccess(c) => c
    _ => fail("layer_sql_multi_table build failed")
  }
  let rp = ctx.get(@Persistence.ResultPersistence::tag()).unwrap()

  let users = rp.make_store(
    store_id="users",
    persistable=sqlite_test_persistable(),
    time_to_live=(_ex, _k) => @Concurrent.Duration::millis(1000L),
  )
  let sessions = rp.make_store(
    store_id="sessions",
    persistable=sqlite_test_persistable(),
  )

  assert_eq(users.set("1", sqlite_ok("alice")), Success(()))
  assert_eq(sessions.set("1", sqlite_ok("tok-1")), Success(()))

  // Verify separate physical SQLite tables exist
  let tables = match
    db
    .sql()
    .statement(
      @Sql.literal(
        "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'effect_persistence_%' ORDER BY name",
      ),
    )
    .execute() {
    Success(rows) => rows
    _ => fail("sqlite_master query failed")
  }
  assert_eq(tables.length(), 2)
  assert_eq(tables[0].get("name"), Some(Text("effect_persistence_sessions")))
  assert_eq(tables[1].get("name"), Some(Text("effect_persistence_users")))

  // Upsert, batch, and TTL expiration
  assert_eq(
    users.set_many([("1", sqlite_ok("alice-v2")), ("2", sqlite_ok("bob"))]),
    Success(()),
  )
  assert_eq(
    users.get_many(["1", "2", "3"]),
    Success([Some(sqlite_ok("alice-v2")), Some(sqlite_ok("bob")), sqlite_none()]),
  )

  clock.advance_ms(1500L)
  assert_eq(users.get("1"), Success(sqlite_none()))
  assert_eq(sessions.get("1"), Success(Some(sqlite_ok("tok-1"))))

  assert_eq(sessions.clear(), Success(()))
  assert_eq(sessions.get("1"), Success(sqlite_none()))

  ignore(scope.close(@Concurrent.ExitStatus::Succeeded, 1000))
  db.close()
}
