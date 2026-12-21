///|
// Wave 22 live D1 & DO SQLite differential oracle runners.

///|
fn osd_decode_param(v : Json) -> @Sql.SqlValue raise {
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
    _ => fail("osd_decode_param: unsupported param")
  }
}

///|
async fn osd_run_d1_w22_query(input : Json) -> Json {
  guard input is Object(o) else { fail("d1_w22_query: bad input") }
  guard o.get("query") is Some(String(query)) else {
    fail("d1_w22_query: no query")
  }
  osd_install_d1(9201)
  defer osd_cleanup(9201)
  let client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9201))
  let sql = client.sql()
  if o.get("setup") is Some(Array(stmts)) {
    for s in stmts {
      guard s is String(st) else { fail("d1_w22_query: bad setup") }
      ignore(osd_unwrap(sql.unsafe_(st).execute()))
    }
  }
  let params : Array[@Sql.SqlValue] = []
  if o.get("params") is Some(Array(ps)) {
    for p in ps {
      params.push(osd_decode_param(p))
    }
  }
  osd_rows_to_json(osd_unwrap(sql.unsafe_(query, params~).execute()))
}

///|
async fn osd_run_d1_w22_error(input : Json) -> Json {
  guard input is Object(o) else { fail("d1_w22_error: bad input") }
  guard o.get("query") is Some(String(query)) else {
    fail("d1_w22_error: no query")
  }
  osd_install_d1(9202)
  defer osd_cleanup(9202)
  let client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9202))
  let sql = client.sql()
  if o.get("setup") is Some(Array(stmts)) {
    for s in stmts {
      guard s is String(st) else { fail("d1_w22_error: bad setup") }
      ignore(osd_unwrap(sql.unsafe_(st).execute()))
    }
  }
  osd_err_to_json(sql.unsafe_(query).execute())
}

///|
async fn osd_run_do_w22(kind : String) -> Json {
  osd_install_do(9203, true, "")
  defer osd_cleanup(9203)
  let client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9203),
  )
  let sql = client.sql()
  ignore(
    osd_unwrap(
      sql
      .unsafe_("CREATE TABLE log (id INTEGER PRIMARY KEY, tag TEXT)")
      .execute(),
    ),
  )
  match kind {
    "cte_window_json" =>
      osd_rows_to_json(
        osd_unwrap(
          sql
          .unsafe_(
            "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 4) SELECT x, json_array(x, x*2) AS j FROM c ORDER BY x",
          )
          .execute(),
        ),
      )
    "param_edge_values" =>
      osd_rows_to_json(
        osd_unwrap(
          sql
          .unsafe_("SELECT ? AS i, ? AS f, ? AS s, ? AS n", params=[
            @Sql.SqlValue::Int(9007199254740991L),
            @Sql.SqlValue::Double(1.0e100),
            @Sql.SqlValue::Text("你好🚀"),
            @Sql.SqlValue::Null,
          ])
          .execute(),
        ),
      )
    "empty_tx_commit" => {
      let r = osd_unwrap(
        sql.with_transaction(fn(_tx) { @Concurrent.Outcome::Success("ok") }),
      )
      let rows = osd_unwrap(sql.unsafe_("SELECT * FROM log").execute())
      { "r": Json::string(r), "rows": osd_rows_to_json(rows) }
    }
    "savepoint_sequential" => {
      ignore(
        osd_unwrap(
          sql.with_transaction(async fn(tx1) {
            ignore(tx1.unsafe_("INSERT INTO log VALUES (1, 'outer')").execute())
            let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx1.with_transaction(async fn(
                tx2,
              ) {
                ignore(
                  tx2.unsafe_("INSERT INTO log VALUES (2, 'bad')").execute(),
                )
                @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("nope"))
              },
            )
            let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx1.with_transaction(async fn(
                tx3,
              ) {
                ignore(
                  tx3.unsafe_("INSERT INTO log VALUES (3, 'good')").execute(),
                )
                @Concurrent.Outcome::Success(())
              },
            )
            @Concurrent.Outcome::Success(())
          }),
        ),
      )
      osd_rows_to_json(
        osd_unwrap(sql.unsafe_("SELECT id, tag FROM log ORDER BY id").execute()),
      )
    }
    "outer_rollback_undoes_inner" => {
      let ex : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
        tx1,
      ) {
        let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx1.with_transaction(async fn(
            tx2,
          ) {
            ignore(tx2.unsafe_("INSERT INTO log VALUES (1, 'inner')").execute())
            @Concurrent.Outcome::Success(())
          },
        )
        @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("outer"))
      })
      let rows = osd_unwrap(sql.unsafe_("SELECT id, tag FROM log").execute())
      { "ok": Json::boolean(ex is Success(_)), "rows": osd_rows_to_json(rows) }
    }
    "returning_in_tx" => {
      let ret = osd_unwrap(
        sql.with_transaction(async fn(tx) {
          tx
          .unsafe_("INSERT INTO log VALUES (7, 'ret') RETURNING id, tag")
          .execute()
        }),
      )
      let rows = osd_unwrap(sql.unsafe_("SELECT id, tag FROM log").execute())
      { "ret": osd_rows_to_json(ret), "rows": osd_rows_to_json(rows) }
    }
    "reuse_after_rollback" => {
      let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
        tx,
      ) {
        ignore(tx.unsafe_("INSERT INTO log VALUES (1, 'rolled')").execute())
        @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("boom"))
      })
      ignore(
        osd_unwrap(
          sql.with_transaction(async fn(tx) {
            tx.unsafe_("INSERT INTO log VALUES (2, 'ok')").execute()
          }),
        ),
      )
      osd_rows_to_json(
        osd_unwrap(sql.unsafe_("SELECT id, tag FROM log ORDER BY id").execute()),
      )
    }
    _ => {
      ignore(
        osd_unwrap(sql.unsafe_("INSERT INTO log VALUES (1, 'a')").execute()),
      )
      osd_rows_to_json(
        osd_unwrap(
          sql
          .unsafe_(
            "INSERT INTO log VALUES (1, 'b'),(2, 'c') ON CONFLICT(id) DO UPDATE SET tag = excluded.tag RETURNING id, tag",
          )
          .execute(),
        ),
      )
    }
  }
}
