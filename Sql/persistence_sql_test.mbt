///|
/// Pure MoonBit tests for KeyValueStoreSql and ResultPersistenceSql
/// covering all 4 SQL dialects (SQLite, PostgreSQL, MySQL, MSSQL), missing
/// SqlClient context errors, backend error propagation, and in-memory mock
/// driver execution across native/wasm/js.

///|
fn ok_exit(s : String) -> @Concurrent.Exit[String, String] {
  @Concurrent.Exit::succeed(s)
}

///|
fn mock_kv_driver(
  dialect~ : @Sql.Dialect = Sqlite,
  fail_on? : String,
) -> (@Sql.RecordingDriver, @Sql.SqlClient) {
  let rows : Map[String, (Bytes, Int64)] = Map([])
  let driver = @Sql.RecordingDriver::new(dialect~, handler=rec => {
    if fail_on is Some(needle) && rec.sql.contains(needle) {
      raise @Sql.SqlError::unknown(
        "injected failure: \{needle}",
        operation="mock",
      )
    }
    let s = rec.sql
    if s.has_prefix("CREATE TABLE") || s.has_prefix("IF NOT EXISTS") {
      @Sql.SqlResult::empty()
    } else if s.has_prefix("INSERT INTO") || s.has_prefix("MERGE ") {
      let key = match rec.params[0] {
        Text(k) => k
        _ => ""
      }
      let value = match rec.params[1] {
        Bytes(b) => b
        Text(t) => @utf8.encode(t)
        _ => b""
      }
      let vtype = match rec.params[2] {
        Int(n) => n
        _ => 0L
      }
      rows[key] = (value, vtype)
      { command: "INSERT", rows_affected: 1L, columns: [], rows: [], }
    } else if s.has_prefix("SELECT value, value_type FROM") {
      let key = match rec.params[0] {
        Text(k) => k
        _ => ""
      }
      match rows.get(key) {
        Some((v, vt)) => {
          let r = @Sql.Row::from_pairs([
            ("value", Bytes(v)),
            ("value_type", Int(vt)),
          ])
          { command: "SELECT", rows_affected: 1L, columns: [], rows: [r], }
        }
        None => @Sql.SqlResult::empty()
      }
    } else if s.has_prefix("SELECT COUNT(*)") {
      let r = @Sql.Row::from_pairs([("count", Int(rows.length().to_int64()))])
      { command: "SELECT", rows_affected: 1L, columns: [], rows: [r], }
    } else if s.has_prefix("SELECT id FROM") {
      let out : Array[@Sql.Row] = []
      rows.each((k, _v) => out.push(@Sql.Row::from_pairs([("id", Text(k))])))
      {
        command: "SELECT",
        rows_affected: out.length().to_int64(),
        columns: [],
        rows: out,
      }
    } else if s.has_prefix("DELETE FROM") && s.contains("WHERE id =") {
      let key = match rec.params[0] {
        Text(k) => k
        _ => ""
      }
      let existed = rows.contains(key)
      ignore(rows.remove(key))
      {
        command: "DELETE",
        rows_affected: if existed {
          1L
        } else {
          0L
        },
        columns: [],
        rows: [],
      }
    } else if s.has_prefix("DELETE FROM") &&
      (s.contains("substr(") || s.contains("LIKE ")) {
      let prefix = match rec.params[0] {
        Text(p) =>
          if s.contains("LIKE ") && p.has_suffix("%") {
            let sb = StringBuilder()
            let chars = p.to_array()
            let mut i = 0
            while i < chars.length() - 1 {
              if chars[i] == '!' && i + 1 < chars.length() - 1 {
                sb.write_char(chars[i + 1])
                i = i + 2
              } else {
                sb.write_char(chars[i])
                i = i + 1
              }
            }
            sb.to_string()
          } else {
            p
          }
        _ => ""
      }
      let to_del : Array[String] = []
      rows.each((k, _v) => if k.has_prefix(prefix) { to_del.push(k) })
      for k in to_del {
        ignore(rows.remove(k))
      }
      {
        command: "DELETE",
        rows_affected: to_del.length().to_int64(),
        columns: [],
        rows: [],
      }
    } else if s.has_prefix("DELETE FROM") {
      let n = rows.length().to_int64()
      rows.clear()
      { command: "DELETE", rows_affected: n, columns: [], rows: [], }
    } else {
      @Sql.SqlResult::empty()
    }
  })
  (driver, driver.client())
}

///|
fn make_test_persistable() -> @Persistence.Persistable[String, String, String] {
  @Persistence.Persistable::make(
    primary_key=k => k,
    encode_success=v => v,
    decode_success=s => Ok(s),
    encode_error=e => e,
    decode_error=s => Ok(s),
  )
}

///|
async test "KeyValueStoreSql: CRUD, binary/string, clear_prefix, and Layer wiring" {
  let (driver, client) = mock_kv_driver(dialect=Sqlite)
  let layer = @Sql.KeyValueStoreSql::layer_sql(table="my_kv").provide(
    client.layer(),
  )
  let scope = @Async.AsyncScope::new()
  let built = layer.build(scope)
  guard built is ExitSuccess(ctx) else { fail("expected layer_sql to build") }
  let kv = ctx.get(@Persistence.KeyValueStore::tag()).unwrap()

  assert_eq(kv.is_empty(), Success(true))
  assert_eq(kv.set("a", "hello"), Success(()))
  assert_eq(kv.set_bytes("bin", b"\x00\xff\x80"), Success(()))
  assert_eq(kv.get("a"), Success(Some("hello")))
  assert_eq(kv.get_bytes("a"), Success(Some(@utf8.encode("hello"))))
  // Binary value read as string returns Base64, matching Effect 4.2.0
  assert_eq(kv.get("bin"), Success(Some(@base64.encode(b"\x00\xff\x80"))))
  assert_eq(kv.get_bytes("bin"), Success(Some(b"\x00\xff\x80")))
  assert_eq(kv.has("a"), Success(true))
  assert_eq(kv.has("missing"), Success(false))
  assert_eq(kv.size(), Success(2))

  // Upsert overwrite
  assert_eq(kv.set("a", "updated"), Success(()))
  assert_eq(kv.get("a"), Success(Some("updated")))

  // Prefix clear
  assert_eq(kv.set("p:1", "one"), Success(()))
  assert_eq(kv.set("p:2", "two"), Success(()))
  assert_eq(kv.set("q:1", "keep"), Success(()))
  assert_eq(kv.clear_prefix("p:"), Success(()))
  assert_eq(kv.has("p:1"), Success(false))
  assert_eq(kv.has("p:2"), Success(false))
  assert_eq(kv.has("q:1"), Success(true))

  // Remove present vs absent
  assert_eq(kv.remove("a"), Success(true))
  assert_eq(kv.remove("a"), Success(false))

  // Clear all
  assert_eq(kv.clear(), Success(()))
  assert_eq(kv.is_empty(), Success(true))
  assert_true(driver.sql_log().length() >= 8)
  ignore(scope.close(@Concurrent.ExitStatus::Succeeded, 1000))
}

///|
async test "KeyValueStoreSql: dialect SQL generation (pg, mysql, mssql) and error propagation" {
  // PG dialect
  let (pg_drv, pg_client) = mock_kv_driver(dialect=Pg)
  let kv_pg = match @Sql.KeyValueStoreSql::make_sql(pg_client) {
    Success(k) => k
    _ => fail("pg make_sql failed")
  }
  assert_eq(kv_pg.set("k", "v"), Success(()))
  assert_eq(kv_pg.clear_prefix("a%b_"), Success(()))
  let pg_sql = pg_drv.sql_log()
  assert_true(pg_sql[0].contains("BYTEA"))
  assert_true(pg_sql[1].contains("ON CONFLICT (id) DO UPDATE"))
  assert_true(pg_sql[2].contains("ESCAPE '!'"))

  // MySQL dialect
  let (my_drv, my_client) = mock_kv_driver(dialect=Mysql)
  let kv_my = match @Sql.KeyValueStoreSql::make_sql(my_client) {
    Success(k) => k
    _ => fail("mysql make_sql failed")
  }
  assert_eq(kv_my.set("k", "v"), Success(()))
  assert_eq(kv_my.clear_prefix("x:"), Success(()))
  let my_sql = my_drv.sql_log()
  assert_true(my_sql[0].contains("VARCHAR(191)"))
  assert_true(my_sql[1].contains("ON DUPLICATE KEY UPDATE"))
  assert_true(my_sql[2].contains("utf8mb4_bin"))

  // MSSQL dialect
  let (ms_drv, ms_client) = mock_kv_driver(dialect=Mssql)
  let kv_ms = match @Sql.KeyValueStoreSql::make_sql(ms_client) {
    Success(k) => k
    _ => fail("mssql make_sql failed")
  }
  assert_eq(kv_ms.set("k", "v"), Success(()))
  assert_eq(kv_ms.clear_prefix("x:"), Success(()))
  let ms_sql = ms_drv.sql_log()
  assert_true(ms_sql[0].contains("sysobjects"))
  assert_true(ms_sql[1].contains("MERGE"))
  assert_true(ms_sql[2].contains("Latin1_General_100_BIN2"))

  // Missing SqlClient in Context fails cleanly
  let scope = @Async.AsyncScope::new()
  match @Sql.KeyValueStoreSql::layer_sql().build(scope) {
    ExitFailure(_) => ()
    _ => fail("expected Failure when SqlClient missing")
  }
  ignore(scope.close(@Concurrent.ExitStatus::Succeeded, 1000))

  // Backend error propagation
  let (_, err_client) = mock_kv_driver(dialect=Sqlite, fail_on="SELECT value")
  let kv_err = match @Sql.KeyValueStoreSql::make_sql(err_client) {
    Success(k) => k
    _ => fail("make_sql should succeed")
  }
  match kv_err.get("k") {
    Failure(BackendError(msg)) => assert_true(msg.contains("injected failure"))
    other => fail("expected BackendError, got \{other}")
  }
}

///|
async test "ResultPersistenceSql: dialect SQL for single-table and multi-table layers + missing SqlClient" {
  // Missing SqlClient in Context fails cleanly for all 4 layers
  let scope = @Async.AsyncScope::new()
  match @Sql.ResultPersistenceSql::layer_backing_sql().build(scope) {
    ExitFailure(_) => ()
    _ => fail("expected layer_backing_sql Failure when SqlClient missing")
  }
  match @Sql.ResultPersistenceSql::layer_sql().build(scope) {
    ExitFailure(_) => ()
    _ => fail("expected layer_sql Failure when SqlClient missing")
  }
  match
    @Sql.ResultPersistenceSql::layer_backing_sql_multi_table().build(scope) {
    ExitFailure(_) => ()
    _ =>
      fail(
        "expected layer_backing_sql_multi_table Failure when SqlClient missing",
      )
  }
  match @Sql.ResultPersistenceSql::layer_sql_multi_table().build(scope) {
    ExitFailure(_) => ()
    _ => fail("expected layer_sql_multi_table Failure when SqlClient missing")
  }
  ignore(scope.close(@Concurrent.ExitStatus::Succeeded, 1000))

  // Verify PG single-table DDL & upsert SQL
  let pg_drv = @Sql.RecordingDriver::new(dialect=Pg)
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let rp_pg = match
    @Sql.ResultPersistenceSql::make_sql(pg_drv.client(), clock=Some(clock)) {
    Success(r) => r
    _ => fail("pg ResultPersistenceSql::make_sql failed")
  }
  let store_pg = rp_pg.make_store(
    store_id="users",
    persistable=make_test_persistable(),
    time_to_live=(_ex, _k) => @Concurrent.Duration::millis(5000L),
  )
  assert_eq(store_pg.set("u1", ok_exit("alice")), Success(()))
  let logs = pg_drv.sql_log()
  assert_true(logs[0].contains("PRIMARY KEY (store_id, id)"))
  assert_true(logs[1].contains("CREATE INDEX"))
  assert_true(logs[2].contains("ON CONFLICT (store_id, id) DO UPDATE"))

  // Verify MSSQL multi-table DDL & MERGE SQL
  let ms_drv = @Sql.RecordingDriver::new(dialect=Mssql)
  let rp_ms = @Sql.ResultPersistenceSql::make_sql_multi_table(
    ms_drv.client(),
    clock=Some(clock),
  )
  let store_ms = rp_ms.make_store(
    store_id="orders",
    persistable=make_test_persistable(),
  )
  assert_eq(store_ms.set("o1", ok_exit("ok")), Success(()))
  let ms_logs = ms_drv.sql_log()
  assert_true(ms_logs[0].contains("effect_persistence_orders"))
  assert_true(ms_logs[2].contains("MERGE"))
}
