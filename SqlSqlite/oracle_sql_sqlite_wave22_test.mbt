///|
// Wave 22 live SQLite differential oracle runners: w22_query, w22_error, w22_transform, w22_tx.

///|
fn oss_decode_param(v : Json) -> @Sql.SqlValue raise {
  match v {
    Null => @Sql.SqlValue::Null
    True => @Sql.SqlValue::Bool(true)
    False => @Sql.SqlValue::Bool(false)
    String(s) => @Sql.SqlValue::Text(s)
    Number(n, repr~) => {
      let is_float = match repr {
        Some(r) => r.contains(".") || r.contains("e") || r.contains("E")
        None => n.floor() != n
      }
      if is_float || n > 9007199254740991.0 || n < -9007199254740991.0 {
        @Sql.SqlValue::Double(n)
      } else {
        @Sql.SqlValue::Int(n.to_int64())
      }
    }
    Object(o) =>
      match o.get("bytes") {
        Some(Array(arr)) => {
          let bs : Array[Byte] = []
          for b in arr {
            guard b is Number(n, ..) else { fail("bad byte") }
            bs.push(n.to_int().to_byte())
          }
          @Sql.SqlValue::Bytes(Bytes::from_array(bs))
        }
        _ => fail("unsupported param object")
      }
    _ => fail("unsupported param")
  }
}

///|
async fn oss_run_w22_query(input : Json) -> Json {
  guard input is Object(o) else { fail("w22_query: bad input") }
  guard o.get("query") is Some(String(query)) else {
    fail("w22_query: no query")
  }
  let mode = match o.get("mode") {
    Some(String(m)) => m
    _ => "rows"
  }
  let client = @SqlSqlite.SqliteClient::make(@SqlSqlite.SqliteConfig::memory())
  defer ignore(client.close())
  let sql = client.sql()
  if o.get("setup") is Some(Array(stmts)) {
    for s in stmts {
      guard s is String(st) else { fail("w22_query: bad setup") }
      guard sql.unsafe_(st).execute() is Success(_) else {
        fail("w22_query: setup failed: " + st)
      }
    }
  }
  let params : Array[@Sql.SqlValue] = []
  if o.get("params") is Some(Array(ps)) {
    for p in ps {
      params.push(oss_decode_param(p))
    }
  }
  let stmt = sql.unsafe_(query, params~)
  if mode == "values" {
    guard stmt.values() is Success(vs) else { fail("w22_query: values failed") }
    return oss_values_to_json(vs)
  }
  if mode == "raw" {
    guard stmt.raw() is Success(r) else { fail("w22_query: raw failed") }
    return { "changes": Json::number(r.rows_affected.to_double()) }
  }
  guard stmt.execute() is Success(rows) else {
    fail("w22_query: execute failed")
  }
  oss_rows_to_json(rows)
}

///|
async fn oss_run_w22_error(input : Json) -> Json {
  guard input is Object(o) else { fail("w22_error: bad input") }
  guard o.get("query") is Some(String(query)) else {
    fail("w22_error: no query")
  }
  let client = @SqlSqlite.SqliteClient::make(@SqlSqlite.SqliteConfig::memory())
  defer ignore(client.close())
  let sql = client.sql()
  if o.get("setup") is Some(Array(stmts)) {
    for s in stmts {
      guard s is String(st) else { fail("w22_error: bad setup") }
      if st.has_prefix("PRAGMA") {
        let _ = sql.unsafe_(st).execute()
      } else {
        guard sql.unsafe_(st).execute() is Success(_) else {
          fail("w22_error: setup failed: " + st)
        }
      }
    }
  }
  oss_err_to_json(sql.unsafe_(query).execute())
}

///|
async fn oss_run_w22_transform(kind : String) -> Json {
  let config = if kind == "query_only_transform" {
    @SqlSqlite.SqliteConfig::memory(transform_query_names=oss_camel_to_snake)
  } else {
    @SqlSqlite.SqliteConfig::memory(
      transform_query_names=oss_camel_to_snake,
      transform_result_names=oss_snake_to_camel,
    )
  }
  let client = @SqlSqlite.SqliteClient::make(config)
  defer ignore(client.close())
  let sql = client.sql()
  guard sql
    .unsafe_(
      "CREATE TABLE users (user_id INTEGER PRIMARY KEY, first_name TEXT, last_name TEXT, http_url TEXT)",
    )
    .execute()
    is Success(_) else {
    fail("w22_transform: create failed")
  }
  match kind {
    "insert_camel_snake" => {
      guard sql
        .sql(["INSERT INTO users ", ""], [
          @Sql.insert([
            [
              ("userId", @Sql.SqlValue::Int(1L)),
              ("firstName", @Sql.SqlValue::Text("Ada")),
              ("lastName", @Sql.SqlValue::Text("Lovelace")),
              ("httpUrl", @Sql.SqlValue::Text("https://ex")),
            ],
          ]),
        ])
        .execute()
        is Success(_) else {
        fail("insert_camel_snake failed")
      }
      guard sql
        .unsafe_("SELECT user_id, first_name, last_name, http_url FROM users")
        .execute()
        is Success(rows) else {
        fail("select failed")
      }
      oss_rows_to_json(rows)
    }
    "update_camel_snake" => {
      guard sql
        .unsafe_("INSERT INTO users VALUES (1, 'Ada', 'Lovelace', 'https://a')")
        .execute()
        is Success(_) else {
        fail("ins")
      }
      guard sql
        .sql(["UPDATE users SET ", " WHERE user_id = 1"], [
          @Sql.update([
            ("firstName", @Sql.SqlValue::Text("Grace")),
            ("httpUrl", @Sql.SqlValue::Text("https://b")),
          ]),
        ])
        .execute()
        is Success(_) else {
        fail("upd")
      }
      guard sql
        .unsafe_("SELECT user_id, first_name, last_name, http_url FROM users")
        .execute()
        is Success(rows) else {
        fail("sel")
      }
      oss_rows_to_json(rows)
    }
    "nested_acronyms" => {
      guard sql
        .unsafe_(
          "SELECT 1 AS user_id, 2 AS http_url, 3 AS created_at_ms, 4 AS _leading, 5 AS alreadyCamel",
        )
        .execute()
        is Success(rows) else {
        fail("sel")
      }
      oss_rows_to_json(rows)
    }
    "empty_result" => {
      guard sql
        .unsafe_("SELECT user_id, first_name FROM users WHERE user_id = 999")
        .execute()
        is Success(rows) else {
        fail("sel")
      }
      oss_rows_to_json(rows)
    }
    "values_ignores_result_transform" => {
      guard sql
        .unsafe_("INSERT INTO users VALUES (1, 'Ada', 'Lovelace', 'u')")
        .execute()
        is Success(_) else {
        fail("ins")
      }
      guard sql.unsafe_("SELECT user_id, first_name FROM users").values()
        is Success(vs) else {
        fail("vals")
      }
      oss_values_to_json(vs)
    }
    "raw_with_transforms" => {
      guard sql
        .unsafe_("INSERT INTO users VALUES (1, 'Ada', 'Lovelace', 'u')")
        .execute()
        is Success(_) else {
        fail("ins")
      }
      guard sql.unsafe_("SELECT user_id, first_name FROM users").raw()
        is Success(r) else {
        fail("raw")
      }
      oss_rows_to_json(r.rows)
    }
    "without_transforms_preserves_snake" => {
      guard sql
        .unsafe_("INSERT INTO users VALUES (1, 'Ada', 'Lovelace', 'u')")
        .execute()
        is Success(_) else {
        fail("ins")
      }
      let plain = sql.without_transforms()
      guard plain.unsafe_("SELECT user_id, first_name FROM users").execute()
        is Success(rows) else {
        fail("sel")
      }
      oss_rows_to_json(rows)
    }
    _ => {
      guard sql
        .sql(["INSERT INTO users ", ""], [
          @Sql.insert([
            [
              ("userId", @Sql.SqlValue::Int(2L)),
              ("firstName", @Sql.SqlValue::Text("Alan")),
              ("lastName", @Sql.SqlValue::Text("Turing")),
              ("httpUrl", @Sql.SqlValue::Text("https://t")),
            ],
          ]),
        ])
        .execute()
        is Success(_) else {
        fail("ins")
      }
      guard sql.unsafe_("SELECT user_id, first_name FROM users").execute()
        is Success(rows) else {
        fail("sel")
      }
      oss_rows_to_json(rows)
    }
  }
}

///|
async fn oss_run_w22_tx(kind : String) -> Json {
  let client = @SqlSqlite.SqliteClient::make(@SqlSqlite.SqliteConfig::memory())
  defer ignore(client.close())
  let sql = client.sql()
  guard sql
    .unsafe_("CREATE TABLE log (id INTEGER PRIMARY KEY, tag TEXT)")
    .execute()
    is Success(_) else {
    fail("w22_tx: create failed")
  }
  match kind {
    "empty_commit" => {
      guard sql.with_transaction(fn(_tx) { @Concurrent.Outcome::Success("ok") })
        is Success(res) else {
        fail("empty_commit")
      }
      guard sql.unsafe_("SELECT * FROM log").execute() is Success(rows) else {
        fail("sel")
      }
      { "res": Json::string(res), "rows": oss_rows_to_json(rows) }
    }
    "readonly_select" => {
      guard sql.unsafe_("INSERT INTO log VALUES (1, 'init')").execute()
        is Success(_) else {
        fail("ins")
      }
      guard sql.with_transaction(async fn(tx) {
          tx.unsafe_("SELECT id, tag FROM log").execute()
        })
        is Success(rows) else {
        fail("ro")
      }
      oss_rows_to_json(rows)
    }
    "deep_savepoints_4" => {
      guard sql.with_transaction(async fn(tx1) {
          ignore(tx1.unsafe_("INSERT INTO log VALUES (1, 'l1')").execute())
          tx1.with_transaction(async fn(tx2) {
            ignore(tx2.unsafe_("INSERT INTO log VALUES (2, 'l2')").execute())
            let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx2.with_transaction(async fn(
                tx3,
              ) {
                ignore(
                  tx3.unsafe_("INSERT INTO log VALUES (3, 'l3')").execute(),
                )
                let _ = tx3.with_transaction(async fn(tx4) {
                  ignore(
                    tx4.unsafe_("INSERT INTO log VALUES (4, 'l4')").execute(),
                  )
                  @Concurrent.Outcome::Success(())
                })
                @Concurrent.Outcome::Failure(
                  @Sql.SqlError::unknown("rollback_l3"),
                )
              },
            )
            ignore(
              tx2.unsafe_("INSERT INTO log VALUES (5, 'after_l3')").execute(),
            )
            @Concurrent.Outcome::Success(())
          })
        })
        is Success(_) else {
        fail("deep_savepoints_4")
      }
      guard sql.unsafe_("SELECT id, tag FROM log ORDER BY id").execute()
        is Success(rows) else {
        fail("sel")
      }
      oss_rows_to_json(rows)
    }
    "savepoint_sequential" => {
      guard sql.with_transaction(async fn(tx1) {
          ignore(tx1.unsafe_("INSERT INTO log VALUES (1, 'outer')").execute())
          let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx1.with_transaction(async fn(
              tx2,
            ) {
              ignore(tx2.unsafe_("INSERT INTO log VALUES (2, 'bad')").execute())
              @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("nope"))
            },
          )
          let _ = tx1.with_transaction(async fn(tx3) {
            ignore(tx3.unsafe_("INSERT INTO log VALUES (3, 'good')").execute())
            @Concurrent.Outcome::Success(())
          })
          @Concurrent.Outcome::Success(())
        })
        is Success(_) else {
        fail("savepoint_sequential")
      }
      guard sql.unsafe_("SELECT id, tag FROM log ORDER BY id").execute()
        is Success(rows) else {
        fail("sel")
      }
      oss_rows_to_json(rows)
    }
    "outer_rollback_undoes_committed_inner" => {
      let ex : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
        tx1,
      ) {
        let _ = tx1.with_transaction(async fn(tx2) {
          ignore(
            tx2.unsafe_("INSERT INTO log VALUES (1, 'inner_ok')").execute(),
          )
          @Concurrent.Outcome::Success(())
        })
        @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("outer_fail"))
      })
      guard sql.unsafe_("SELECT id, tag FROM log").execute() is Success(rows) else {
        fail("sel")
      }
      { "ok": Json::boolean(ex is Success(_)), "rows": oss_rows_to_json(rows) }
    }
    "foreign_key_deferred" => {
      let _ = sql.unsafe_("PRAGMA foreign_keys = ON").execute()
      guard sql.unsafe_("CREATE TABLE p (id INTEGER PRIMARY KEY)").execute()
        is Success(_) else {
        fail("p")
      }
      guard sql
        .unsafe_(
          "CREATE TABLE c (pid INTEGER REFERENCES p(id) DEFERRABLE INITIALLY DEFERRED)",
        )
        .execute()
        is Success(_) else {
        fail("c")
      }
      let ex_bad = sql.with_transaction(async fn(tx) {
        tx.unsafe_("INSERT INTO c VALUES (99)").execute()
      })
      guard sql.with_transaction(async fn(tx) {
          ignore(tx.unsafe_("INSERT INTO c VALUES (1)").execute())
          ignore(tx.unsafe_("INSERT INTO p VALUES (1)").execute())
          @Concurrent.Outcome::Success(())
        })
        is Success(_) else {
        fail("good fk")
      }
      guard sql.unsafe_("SELECT pid FROM c").execute() is Success(c_rows) else {
        fail("sel")
      }
      { "bad": oss_err_to_json(ex_bad), "cRows": oss_rows_to_json(c_rows) }
    }
    "reuse_after_rollback" => {
      let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
        tx,
      ) {
        ignore(tx.unsafe_("INSERT INTO log VALUES (1, 'rolled')").execute())
        @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("boom"))
      })
      guard sql.with_transaction(async fn(tx) {
          tx.unsafe_("INSERT INTO log VALUES (2, 'committed')").execute()
        })
        is Success(_) else {
        fail("reuse")
      }
      guard sql.unsafe_("SELECT id, tag FROM log ORDER BY id").execute()
        is Success(rows) else {
        fail("sel")
      }
      oss_rows_to_json(rows)
    }
    _ => {
      guard sql.with_transaction(async fn(tx) {
          tx
          .unsafe_("INSERT INTO log VALUES (10, 'ret') RETURNING id, tag")
          .execute()
        })
        is Success(ret) else {
        fail("ret")
      }
      guard sql.unsafe_("SELECT id, tag FROM log").execute() is Success(rows) else {
        fail("sel")
      }
      { "ret": oss_rows_to_json(ret), "rows": oss_rows_to_json(rows) }
    }
  }
}
