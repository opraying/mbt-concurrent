///|
// Differential oracle test for SQL Persistence layers against Effect 4.2.0:
// KeyValueStoreSql::make_sql (KeyValueStore.layerSql),
// ResultPersistenceSql::make_sql (Persistence.layerBackingSql), and
// ResultPersistenceSql::make_sql_multi_table (Persistence.layerBackingSqlMultiTable)
// across pg, mysql, mssql, and sqlite dialects.
// Fixture: scripts/oracle/suites/sql_persistence.mjs (104 cases).

///|
fn osp_stmts_json(driver : @Sql.RecordingDriver) -> Json {
  Json::array(
    driver
    .statements()
    .map(st => {
      Json::object({
        "sql": Json::string(opq_normalize(st.sql)),
        "params": Json::array(st.params.map(p => p.to_json())),
      })
    }),
  )
}

///|
fn osp_str(o : Map[String, Json], key : String) -> String raise {
  guard o.get(key) is Some(String(s)) else {
    fail("sql_persistence oracle: missing \{key}")
  }
  s
}

///|
fn osp_persistable() -> @Persistence.Persistable[String, String, String] {
  @Persistence.Persistable::make(
    primary_key=k => k,
    encode_success=v => v,
    decode_success=s => Ok(s),
    encode_error=e => e,
    decode_error=s => Ok(s),
  )
}

///|
async fn osp_run_kv(
  dialect : @Sql.Dialect,
  table : String,
  op : String,
) -> Json {
  let driver = @Sql.RecordingDriver::new(dialect~)
  let client = driver.client()
  guard @Sql.KeyValueStoreSql::make_sql(client, table~) is Success(kv) else {
    fail("sql_persistence oracle: KeyValueStoreSql::make_sql failed")
  }
  if op == "ddl" {
    return osp_stmts_json(driver)
  }
  driver.clear()
  match op {
    "set_str" => ignore(kv.set("k1", "hello"))
    "set_bytes" => ignore(kv.set_bytes("k2", b"\x00\xff\x80"))
    "get" => ignore(kv.get("k1"))
    "get_bytes" => ignore(kv.get_bytes("k2"))
    "remove" => ignore(kv.remove("k1"))
    "keys" => ignore(kv.keys())
    "clear" => ignore(kv.clear())
    "clear_prefix" => ignore(kv.clear_prefix("app:"))
    "clear_prefix_special" => ignore(kv.clear_prefix("a%b_c!d[e]"))
    "set_empty_str" => ignore(kv.set("k_empty", ""))
    "set_empty_bytes" => ignore(kv.set_bytes("k_empty_b", b""))
    "has" => ignore(kv.has("k1"))
    "clear_prefix_unicode" => ignore(kv.clear_prefix("前缀:"))
    "clear_prefix_backslash" => ignore(kv.clear_prefix("dir\\sub_100%"))
    _ => fail("sql_persistence oracle: unknown kv op \{op}")
  }
  osp_stmts_json(driver)
}

///|
async fn osp_run_rp_single(
  dialect : @Sql.Dialect,
  store_id : String,
  now_ms : Int64,
  op : String,
) -> Json {
  let driver = @Sql.RecordingDriver::new(dialect~)
  let client = driver.client()
  let clock = @Concurrent.Clock::fake(start_ms=now_ms)
  guard @Sql.ResultPersistenceSql::make_sql(client, clock=Some(clock))
    is Success(rp) else {
    fail("sql_persistence oracle: ResultPersistenceSql::make_sql failed")
  }
  if op == "init" {
    return osp_stmts_json(driver)
  }
  let store = rp.make_store(store_id~, persistable=osp_persistable(), time_to_live=(
    _ex,
    k,
  ) => {
    if k == "u1" {
      @Concurrent.Duration::millis(5000L)
    } else {
      @Concurrent.Duration::Infinity
    }
  })
  driver.clear()
  match op {
    "get" => ignore(store.get("u1"))
    "get_many" => ignore(store.get_many(["u1", "u2"]))
    "set_ttl" =>
      ignore(
        store.set(
          "u1",
          @Concurrent.Exit::succeed("alice"),
          ttl=@Concurrent.Duration::millis(5000L),
        ),
      )
    "set_inf" =>
      ignore(
        store.set(
          "u2",
          @Concurrent.Exit::succeed("bob"),
          ttl=@Concurrent.Duration::Infinity,
        ),
      )
    "set_many" =>
      ignore(
        store.set_many([
          ("u1", @Concurrent.Exit::succeed("alice")),
          ("u2", @Concurrent.Exit::succeed("bob")),
        ]),
      )
    "remove" => ignore(store.remove("u1"))
    "clear" => ignore(store.clear())
    "get_many_single" => ignore(store.get_many(["u1"]))
    "set_many_single" => {
      let s1 = rp.make_store(store_id~, persistable=osp_persistable(), time_to_live=(
        _ex,
        _k,
      ) => @Concurrent.Duration::millis(1000L))
      driver.clear()
      ignore(s1.set_many([("u1", @Concurrent.Exit::succeed("solo"))]))
    }
    "set_many_all_inf" => {
      let s2 = rp.make_store(store_id~, persistable=osp_persistable(), time_to_live=(
        _ex,
        _k,
      ) => @Concurrent.Duration::Infinity)
      driver.clear()
      ignore(
        s2.set_many([
          ("u1", @Concurrent.Exit::succeed("a")),
          ("u2", @Concurrent.Exit::succeed("b")),
        ]),
      )
    }
    "set_1ms_ttl" =>
      ignore(
        store.set(
          "u3",
          @Concurrent.Exit::succeed("carol"),
          ttl=@Concurrent.Duration::millis(1L),
        ),
      )
    "get_many_three" => ignore(store.get_many(["u1", "u2", "u3"]))
    _ => fail("sql_persistence oracle: unknown rp_single op \{op}")
  }
  osp_stmts_json(driver)
}

///|
async fn osp_run_rp_multi(
  dialect : @Sql.Dialect,
  store_id : String,
  now_ms : Int64,
  op : String,
) -> Json {
  let driver = @Sql.RecordingDriver::new(dialect~)
  let client = driver.client()
  let clock = @Concurrent.Clock::fake(start_ms=now_ms)
  let rp = @Sql.ResultPersistenceSql::make_sql_multi_table(
    client,
    clock=Some(clock),
  )
  let store = rp.make_store(store_id~, persistable=osp_persistable(), time_to_live=(
    _ex,
    k,
  ) => {
    if k == "o1" {
      @Concurrent.Duration::millis(3000L)
    } else {
      @Concurrent.Duration::Infinity
    }
  })
  // Trigger lazy table creation once
  ignore(store.get("__init__"))
  if op == "init" {
    // First 2 statements are CREATE TABLE and expired cleanup
    let stmts = driver.statements()
    let init_only : Array[Json] = []
    let limit = if stmts.length() >= 2 { 2 } else { stmts.length() }
    for i in 0..<limit {
      let st = stmts[i]
      init_only.push(
        Json::object({
          "sql": Json::string(opq_normalize(st.sql)),
          "params": Json::array(st.params.map(p => p.to_json())),
        }),
      )
    }
    return Json::array(init_only)
  }
  driver.clear()
  match op {
    "get" => ignore(store.get("o1"))
    "get_many" => ignore(store.get_many(["o1", "o2"]))
    "set_ttl" =>
      ignore(
        store.set(
          "o1",
          @Concurrent.Exit::succeed("ok"),
          ttl=@Concurrent.Duration::millis(3000L),
        ),
      )
    "set_inf" =>
      ignore(
        store.set(
          "o2",
          @Concurrent.Exit::succeed("done"),
          ttl=@Concurrent.Duration::Infinity,
        ),
      )
    "set_many" =>
      ignore(
        store.set_many([
          ("o1", @Concurrent.Exit::succeed("ok")),
          ("o2", @Concurrent.Exit::succeed("done")),
        ]),
      )
    "remove" => ignore(store.remove("o1"))
    "clear" => ignore(store.clear())
    "get_many_single" => ignore(store.get_many(["o1"]))
    "set_many_single" => {
      let s1 = rp.make_store(store_id~, persistable=osp_persistable(), time_to_live=(
        _ex,
        _k,
      ) => @Concurrent.Duration::millis(1000L))
      ignore(s1.get("__init__"))
      driver.clear()
      ignore(s1.set_many([("o1", @Concurrent.Exit::succeed("solo"))]))
    }
    "set_many_all_inf" => {
      let s2 = rp.make_store(store_id~, persistable=osp_persistable(), time_to_live=(
        _ex,
        _k,
      ) => @Concurrent.Duration::Infinity)
      ignore(s2.get("__init__"))
      driver.clear()
      ignore(
        s2.set_many([
          ("o1", @Concurrent.Exit::succeed("a")),
          ("o2", @Concurrent.Exit::succeed("b")),
        ]),
      )
    }
    "set_1ms_ttl" =>
      ignore(
        store.set(
          "o3",
          @Concurrent.Exit::succeed("one"),
          ttl=@Concurrent.Duration::millis(1L),
        ),
      )
    "get_many_three" => ignore(store.get_many(["o1", "o2", "o3"]))
    _ => fail("sql_persistence oracle: unknown rp_multi op \{op}")
  }
  osp_stmts_json(driver)
}

///|
async test "oracle sql_persistence: KeyValueStoreSql and ResultPersistenceSql match Effect per dialect" {
  let kv_ops = [
    "ddl", "set_str", "set_bytes", "get", "get_bytes", "remove", "keys", "clear",
    "clear_prefix", "clear_prefix_special", "set_empty_str", "set_empty_bytes", "has",
    "clear_prefix_unicode", "clear_prefix_backslash",
  ]
  let rp_ops = [
    "init", "get", "get_many", "set_ttl", "set_inf", "set_many", "remove", "clear",
    "get_many_single", "set_many_single", "set_many_all_inf", "set_1ms_ttl", "get_many_three",
  ]
  let recorded : Map[String, Json] = Map([])
  for dialect_name in ["pg", "mysql", "mssql", "sqlite"] {
    let dialect = opq_dialect(dialect_name)
    for op in kv_ops {
      recorded["kv/\{dialect_name}/\{op}"] = osp_run_kv(
        dialect, "kv_oracle", op,
      )
    }
    for op in rp_ops {
      recorded["rp_single/\{dialect_name}/\{op}"] = osp_run_rp_single(
        dialect, "users", 10000L, op,
      )
      recorded["rp_multi/\{dialect_name}/\{op}"] = osp_run_rp_multi(
        dialect, "orders", 20000L, op,
      )
    }
  }
  oracle_check(
    "sql_persistence",
    oracle_sql_persistence_fixture,
    oracle_sql_persistence_allowlist,
    (kind, input) => {
      guard input is Object(o) else {
        fail("sql_persistence oracle: bad input \{input.stringify()}")
      }
      let dialect = osp_str(o, "dialect")
      let op = osp_str(o, "op")
      let key = "\{kind}/\{dialect}/\{op}"
      recorded.get(key).unwrap_or(Json::string("missing \{key}"))
    },
  )
}
