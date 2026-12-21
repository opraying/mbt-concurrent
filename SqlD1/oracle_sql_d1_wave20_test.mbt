///|
// Wave 20 deep oracle cases for SqlD1 (D1 & Durable Object SQLite).

///|
async fn osd_exec(sql : @Sql.SqlClient, q : String) -> Unit {
  ignore(osd_unwrap(sql.unsafe_(q).execute()))
}

///|
async fn osd_rows(sql : @Sql.SqlClient, q : String) -> Json {
  osd_rows_to_json(osd_unwrap(sql.unsafe_(q).execute()))
}

///|
fn[A] osd_is_failed(out : @Concurrent.Outcome[A, @Sql.SqlError]) -> Bool {
  match out {
    Success(_) => false
    _ => true
  }
}

///|
fn osd_relay_unit(
  out : @Concurrent.Outcome[Array[@Sql.Row], @Sql.SqlError],
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] {
  out.map(_ => ())
}

///|
async fn osd_run_d1_batch_ordering() -> Json {
  osd_install_d1(9101)
  defer osd_cleanup(9101)
  let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9101)).sql()
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
  let res = osd_unwrap(
    sql.batch([
      sql.unsafe_("INSERT INTO t VALUES (1, 'a')"),
      sql.unsafe_("SELECT id, v FROM t ORDER BY id"),
      sql.unsafe_("INSERT INTO t VALUES (2, 'b'), (3, 'c')"),
      sql.unsafe_("UPDATE t SET v = 'B' WHERE id = 2 RETURNING id, v"),
      sql.unsafe_("SELECT id, v FROM t ORDER BY id"),
      sql.unsafe_("DELETE FROM t WHERE id = 1 RETURNING id"),
      sql.unsafe_("SELECT COUNT(*) AS n FROM t"),
      sql.unsafe_("SELECT id FROM t WHERE id = 99"),
    ]),
  )
  let single = osd_unwrap(
    sql.batch([sql.unsafe_("SELECT v FROM t WHERE id = 3")]),
  )
  Json::object({
    "res": Json::array(res.map(osd_rows_to_json)),
    "single": Json::array(single.map(osd_rows_to_json)),
  })
}

///|
async fn osd_run_d1_batch_failure_positions() -> Json {
  let obj : Map[String, Json] = Map([])
  let mut id = 9110
  for pos in [0, 1, 2] {
    id = id + 1
    osd_install_d1(id)
    let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(id)).sql()
    osd_exec(
      sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL UNIQUE)",
    )
    osd_exec(sql, "INSERT INTO t VALUES (1, 'a')")
    let stmts = [
      sql.unsafe_("INSERT INTO t VALUES (2, 'b')"),
      sql.unsafe_("INSERT INTO t VALUES (3, 'c')"),
      sql.unsafe_("INSERT INTO t VALUES (4, 'd')"),
    ]
    stmts[pos] = if pos == 1 {
      sql.unsafe_("INSERT INTO t VALUES (9, NULL)")
    } else {
      sql.unsafe_("INSERT INTO t VALUES (1, 'dup')")
    }
    let ex = sql.batch(stmts)
    let rows = osd_rows(sql, "SELECT id, v FROM t ORDER BY id")
    let after = osd_rows(sql, "INSERT INTO t VALUES (5, 'e') RETURNING id")
    obj["pos" + pos.to_string()] = Json::object({
      "err": osd_err_to_json(ex),
      "rows": rows,
      "after": after,
    })
    osd_cleanup(id)
  }
  osd_install_d1(9120)
  defer osd_cleanup(9120)
  let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9120)).sql()
  obj["syntax"] = osd_err_to_json(
    sql.batch([sql.unsafe_("SELECT 1 AS n"), sql.unsafe_("SELEC bad")]),
  )
  obj["missing"] = osd_err_to_json(
    sql.batch([sql.unsafe_("SELECT * FROM nope")]),
  )
  Json::object(obj)
}

///|
async fn osd_run_d1_batch_transforms() -> Json {
  osd_install_d1(9121)
  defer osd_cleanup(9121)
  let sql = @SqlD1.D1Client::make(
    @SqlD1.D1Handle::from_handle_id(9121),
    config=@SqlD1.D1Config::make(
      transform_query_names=osd_camel_to_snake,
      transform_result_names=osd_snake_to_camel,
    ),
  ).sql()
  osd_exec(
    sql, "CREATE TABLE user_records (user_id INTEGER PRIMARY KEY, display_name TEXT)",
  )
  let res = osd_unwrap(
    sql.batch([
      sql.sql(["INSERT INTO user_records ", ""], [
        @Sql.insert([
          [
            ("userId", @Sql.SqlValue::Int(1L)),
            ("displayName", @Sql.SqlValue::Text("Ada")),
          ],
        ]),
      ]),
      sql.unsafe_("SELECT user_id, display_name FROM user_records"),
      sql
      .without_transforms()
      .unsafe_("SELECT user_id, display_name FROM user_records"),
    ]),
  )
  Json::object({ "res": Json::array(res.map(osd_rows_to_json)) })
}

///|
async fn osd_run_d1_values_raw_edges() -> Json {
  osd_install_d1(9122)
  defer osd_cleanup(9122)
  let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9122)).sql()
  osd_exec(
    sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, txt TEXT, b BLOB, f REAL)",
  )
  let empty_q = "SELECT id, txt FROM t WHERE id = 5"
  let empty_values = osd_values_to_json(
    osd_unwrap(sql.unsafe_(empty_q).values()),
  )
  let empty_raw = osd_rows_to_json(osd_unwrap(sql.unsafe_(empty_q).raw()).rows)
  let empty_rows = osd_rows(sql, empty_q)
  osd_exec(sql, "INSERT INTO t VALUES (1, NULL, NULL, NULL)")
  osd_exec(sql, "INSERT INTO t VALUES (2, '你好🚀 \"q\"', x'00ff10', 2.5)")
  osd_exec(sql, "INSERT INTO t VALUES (3, '', x'', -0.25)")
  let q = "SELECT id, txt, b, f FROM t ORDER BY id"
  let vals = osd_values_to_json(osd_unwrap(sql.unsafe_(q).values()))
  let raw = osd_rows_to_json(osd_unwrap(sql.unsafe_(q).raw()).rows)
  let rows = osd_rows(sql, q)
  let dup_q = "SELECT id AS x, txt AS x FROM t ORDER BY id"
  let dup_raw = osd_rows_to_json(osd_unwrap(sql.unsafe_(dup_q).raw()).rows)
  let dup_vals = osd_values_to_json(osd_unwrap(sql.unsafe_(dup_q).values()))
  let dml_raw = osd_unwrap(sql.unsafe_("UPDATE t SET f = 1 WHERE id = 1").raw())
  let dml_del = osd_unwrap(sql.unsafe_("DELETE FROM t WHERE id = 3").raw())
  let values_unprepared = osd_values_to_json(
    osd_unwrap(
      sql.unsafe_("SELECT id, txt FROM t ORDER BY id").values_unprepared(),
    ),
  )
  Json::object({
    "emptyValues": empty_values,
    "emptyRaw": empty_raw,
    "emptyRows": empty_rows,
    "vals": vals,
    "raw": raw,
    "rows": rows,
    "dupRaw": dup_raw,
    "dupVals": dup_vals,
    "dmlRawChanges": Json::number(dml_raw.rows_affected.to_double()),
    "dmlDeleteChanges": Json::number(dml_del.rows_affected.to_double()),
    "valuesUnprepared": values_unprepared,
  })
}

///|
async fn osd_run_d1_helpers_params() -> Json {
  osd_install_d1(9123)
  defer osd_cleanup(9123)
  let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9123)).sql()
  osd_exec(sql, "CREATE TABLE p (id INTEGER PRIMARY KEY, title TEXT, tag TEXT)")
  ignore(
    osd_unwrap(
      sql
      .sql(["INSERT INTO p ", ""], [
        @Sql.insert([
          [
            ("id", @Sql.SqlValue::Int(1L)),
            ("title", @Sql.SqlValue::Text("pen")),
            ("tag", @Sql.SqlValue::Text("a")),
          ],
          [
            ("id", @Sql.SqlValue::Int(2L)),
            ("title", @Sql.SqlValue::Text("book")),
            ("tag", @Sql.SqlValue::Null),
          ],
          [
            ("id", @Sql.SqlValue::Int(3L)),
            ("title", @Sql.SqlValue::Text("lamp")),
            ("tag", @Sql.SqlValue::Text("b")),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .sql(["UPDATE p SET ", " WHERE id = 1"], [
        @Sql.update(
          [
            ("id", @Sql.SqlValue::Int(0L)),
            ("title", @Sql.SqlValue::Text("PEN")),
            ("tag", @Sql.SqlValue::Text("a")),
          ],
          omit=["id"],
        ),
      ])
      .execute(),
    ),
  )
  let in_ids = osd_rows_to_json(
    osd_unwrap(
      sql
      .sql(["SELECT id, title FROM p WHERE ", " ORDER BY id"], [
        @Sql.in_column("id", [1L, 3L]),
      ])
      .execute(),
    ),
  )
  let empty_ids : Array[Int64] = []
  let in_empty = sql
    .sql(["SELECT id FROM p WHERE ", ""], [@Sql.in_column("id", empty_ids)])
    .execute()
  let in_tags = osd_rows_to_json(
    osd_unwrap(
      sql
      .sql(["SELECT id FROM p WHERE tag IN ", ""], [@Sql.in_(["b"])])
      .execute(),
    ),
  )
  let params = osd_rows_to_json(
    osd_unwrap(
      sql
      .unsafe_("SELECT ? AS b, ? AS n, ? AS i, ? AS f, ? AS t, ? AS blob", params=[
        @Sql.SqlValue::Bool(true),
        @Sql.SqlValue::Null,
        @Sql.SqlValue::Int(-7L),
        @Sql.SqlValue::Double(1.5),
        @Sql.SqlValue::Text("txt"),
        @Sql.SqlValue::Bytes(Bytes::from_array([1, 2])),
      ])
      .execute(),
    ),
  )
  let safe_big = osd_rows_to_json(
    osd_unwrap(
      sql
      .unsafe_("SELECT ? AS big, ? AS neg", params=[
        @Sql.SqlValue::Int(9007199254740991L),
        @Sql.SqlValue::Int(-42L),
      ])
      .execute(),
    ),
  )
  Json::object({
    "inIds": in_ids,
    "inEmpty": match in_empty {
      Success(rows) =>
        Json::object({
          "ok": Json::boolean(true),
          "value": osd_rows_to_json(rows),
        })
      _ => osd_err_to_json(in_empty)
    },
    "inTags": in_tags,
    "params": params,
    "safeBig": safe_big,
    "rows": osd_rows(sql, "SELECT id, title, tag FROM p ORDER BY id"),
  })
}

///|
async fn osd_run_d1_error_more(kind : String) -> Json {
  osd_install_d1(9124)
  defer osd_cleanup(9124)
  let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9124)).sql()
  let _ = sql.unsafe_("PRAGMA foreign_keys = ON").execute()
  osd_exec(sql, "CREATE TABLE p (id INTEGER PRIMARY KEY)")
  osd_exec(
    sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, pid INTEGER REFERENCES p(id), age INTEGER CHECK (age >= 0))",
  )
  let out = match kind {
    "check" => sql.unsafe_("INSERT INTO t VALUES (1, NULL, -1)").execute()
    "foreign_key" => sql.unsafe_("INSERT INTO t VALUES (1, 42, 1)").execute()
    "missing_table" => sql.unsafe_("SELECT * FROM missing").execute()
    "missing_column" => sql.unsafe_("SELECT nope FROM t").execute()
    "too_many_values" =>
      sql.unsafe_("INSERT INTO t VALUES (1, 2, 3, 4)").execute()
    _ => sql.unsafe_("SELECT no_such_fn(1)").execute()
  }
  osd_err_to_json(out)
}

///|
async fn osd_run_d1_returning_upsert() -> Json {
  osd_install_d1(9125)
  defer osd_cleanup(9125)
  let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9125)).sql()
  osd_exec(sql, "CREATE TABLE kv (k TEXT PRIMARY KEY, v INTEGER NOT NULL)")
  let up = "INSERT INTO kv VALUES ('a', ?) ON CONFLICT (k) DO UPDATE SET v = v + excluded.v RETURNING k, v"
  let a = osd_rows_to_json(
    osd_unwrap(sql.unsafe_(up, params=[@Sql.SqlValue::Int(1L)]).execute()),
  )
  let b = osd_rows_to_json(
    osd_unwrap(sql.unsafe_(up, params=[@Sql.SqlValue::Int(4L)]).execute()),
  )
  Json::object({
    "a": a,
    "b": b,
    "c": osd_rows(
      sql, "INSERT INTO kv VALUES ('a', 4) ON CONFLICT (k) DO NOTHING RETURNING k, v",
    ),
    "d": osd_rows(sql, "UPDATE kv SET v = 0 WHERE k = 'zz' RETURNING k"),
    "e": osd_rows(sql, "DELETE FROM kv WHERE k = 'a' RETURNING k, v"),
    "rows": osd_rows(sql, "SELECT k, v FROM kv"),
  })
}

///|
async fn osd_run_d1_aggregates_joins() -> Json {
  osd_install_d1(9126)
  defer osd_cleanup(9126)
  let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9126)).sql()
  osd_exec(sql, "CREATE TABLE u (id INTEGER PRIMARY KEY, name TEXT)")
  osd_exec(
    sql, "CREATE TABLE o (id INTEGER PRIMARY KEY, uid INTEGER, amount REAL)",
  )
  osd_exec(sql, "INSERT INTO u VALUES (1, 'ann'), (2, 'bob'), (3, 'cy')")
  osd_exec(sql, "INSERT INTO o VALUES (1, 1, 10.5), (2, 1, 2.25), (3, 2, 7)")
  Json::object({
    "left": osd_rows(
      sql, "SELECT u.name, COUNT(o.id) AS n, SUM(o.amount) AS total FROM u LEFT JOIN o ON o.uid = u.id GROUP BY u.id ORDER BY u.id",
    ),
    "empty": osd_rows(
      sql, "SELECT COUNT(*) AS n, SUM(amount) AS total, AVG(amount) AS avg FROM o WHERE uid = 99",
    ),
    "sub": osd_rows_to_json(
      osd_unwrap(
        sql
        .unsafe_(
          "SELECT name FROM u WHERE id IN (SELECT uid FROM o WHERE amount > ?) ORDER BY id",
          params=[@Sql.SqlValue::Int(5L)],
        )
        .execute(),
      ),
    ),
    "win": osd_rows(
      sql, "SELECT uid, amount, ROW_NUMBER() OVER (ORDER BY id) AS rn FROM o ORDER BY rn",
    ),
  })
}

///|
async fn osd_run_d1_batch_params() -> Json {
  osd_install_d1(9127)
  defer osd_cleanup(9127)
  let sql = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9127)).sql()
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT, b BLOB)")
  let res = osd_unwrap(
    sql.batch([
      sql.unsafe_("INSERT INTO t VALUES (?, ?, ?)", params=[
        @Sql.SqlValue::Int(1L),
        @Sql.SqlValue::Text("你好"),
        @Sql.SqlValue::Bytes(Bytes::from_array([0, 128, 255])),
      ]),
      sql.unsafe_("INSERT INTO t VALUES (?, ?, ?)", params=[
        @Sql.SqlValue::Int(2L),
        @Sql.SqlValue::Null,
        @Sql.SqlValue::Null,
      ]),
      sql.unsafe_("SELECT id, v, b FROM t ORDER BY id"),
      sql.unsafe_("SELECT id, v FROM t WHERE v = ?", params=[
        @Sql.SqlValue::Text("missing"),
      ]),
    ]),
  )
  let again = osd_unwrap(
    sql.batch([
      sql.unsafe_("SELECT COUNT(*) AS n FROM t"),
      sql.unsafe_("SELECT COUNT(*) AS n FROM t"),
    ]),
  )
  Json::object({
    "res": Json::array(res.map(osd_rows_to_json)),
    "again": Json::array(again.map(osd_rows_to_json)),
  })
}

///|
fn osd_do(id : Int32) -> @Sql.SqlClient {
  osd_install_do(id, true, "")
  @SqlD1.DoSqliteClient::make(@SqlD1.DoSqliteHandle::from_handle_id(id)).sql()
}

///|
async fn osd_run_do_values_raw_edges() -> Json {
  let sql = osd_do(9130)
  defer osd_cleanup(9130)
  osd_exec(
    sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, txt TEXT, b BLOB, f REAL)",
  )
  let empty_q = "SELECT id, txt FROM t WHERE id = 5"
  osd_exec(sql, "INSERT INTO t VALUES (1, NULL, NULL, NULL)")
  ignore(
    osd_unwrap(
      sql
      .unsafe_("INSERT INTO t VALUES (2, '你好🚀', ?, 2.5)", params=[
        @Sql.SqlValue::Bytes(Bytes::from_array([0, 255, 16])),
      ])
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .unsafe_("INSERT INTO t VALUES (3, '', ?, -0.25)", params=[
        @Sql.SqlValue::Bytes(Bytes::from_array([])),
      ])
      .execute(),
    ),
  )
  let q = "SELECT id, txt, b, f FROM t ORDER BY id"
  let dup_q = "SELECT id AS x, txt AS x, b AS x FROM t ORDER BY id"
  Json::object({
    "emptyValues": osd_values_to_json(osd_unwrap(sql.unsafe_(empty_q).values())),
    "emptyRaw": osd_rows_to_json(osd_unwrap(sql.unsafe_(empty_q).raw()).rows),
    "vals": osd_values_to_json(osd_unwrap(sql.unsafe_(q).values())),
    "raw": osd_rows_to_json(osd_unwrap(sql.unsafe_(q).raw()).rows),
    "rows": osd_rows(sql, q),
    "dupVals": osd_values_to_json(osd_unwrap(sql.unsafe_(dup_q).values())),
  })
}

///|
async fn osd_run_do_tx_non_sql_errors() -> Json {
  osd_install_do(9131, true, "")
  defer osd_cleanup(9131)
  let client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9131),
  )
  let sql = client.sql()
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  let die : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
    tx,
  ) {
    let _ = tx.unsafe_("INSERT INTO t VALUES (1)").execute()
    @Concurrent.Outcome::Defect({ message: "boom", location: "oracle", })
  })
  let after_die = osd_rows(sql, "SELECT id FROM t ORDER BY id")
  let sql_err : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
      tx,
    ) {
      let _ = tx.unsafe_("INSERT INTO t VALUES (2)").execute()
      osd_relay_unit(tx.unsafe_("INSERT INTO t VALUES (2)").execute())
    },
  )
  let after_sql_err = osd_rows(sql, "SELECT id FROM t ORDER BY id")
  let str_fail : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
      tx,
    ) {
      let _ = tx.unsafe_("INSERT INTO t VALUES (3)").execute()
      Failure(@Sql.SqlError::unknown("plain-string"))
    },
  )
  let after_str = osd_rows(sql, "SELECT id FROM t ORDER BY id")
  let ok = osd_unwrap(
    sql.with_transaction(async fn(tx) {
      tx.unsafe_("INSERT INTO t VALUES (4) RETURNING id").execute()
    }),
  )
  Json::object({
    "die": Json::boolean(osd_is_failed(die)),
    "afterDie": after_die,
    "sqlErr": osd_err_to_json(sql_err),
    "afterSqlErr": after_sql_err,
    "strFail": Json::boolean(osd_is_failed(str_fail)),
    "afterStr": after_str,
    "ok": osd_rows_to_json(ok),
  })
}

///|
async fn osd_run_do_tx_nested_three() -> Json {
  let sql = osd_do(9132)
  defer osd_cleanup(9132)
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  let ins = (tx : @Sql.SqlClient, id : Int32) => {
    ignore(
      tx.unsafe_("INSERT INTO t VALUES (" + id.to_string() + ")").execute(),
    )
  }
  ignore(
    osd_unwrap(
      sql.with_transaction(async fn(tx) {
        ins(tx, 1)
        ignore(
          tx.with_transaction(async fn(l2) {
            ins(l2, 2)
            let _ = l2.with_transaction(async fn(l3) {
              ins(l3, 3)
              ignore(
                l3.with_transaction(async fn(l4) {
                  osd_relay_unit(
                    l4.unsafe_("INSERT INTO t VALUES (4)").execute(),
                  )
                }),
              )
              (
                Failure(@Sql.SqlError::unknown("l3")) :
                @Concurrent.Outcome[Unit, @Sql.SqlError])
            })
            ignore(
              l2.with_transaction(async fn(l3) {
                ins(l3, 5)
                let _ = l3.with_transaction(fn(_l4) {
                  (
                    @Concurrent.Outcome::Defect({
                      message: "l4",
                      location: "oracle",
                    }) : @Concurrent.Outcome[Unit, @Sql.SqlError])
                })
                Success(())
              }),
            )
            Success(())
          }),
        )
        let _ = tx.with_transaction(async fn(l2) {
          ins(l2, 6)
          ignore(
            l2.with_transaction(async fn(l3) {
              osd_relay_unit(l3.unsafe_("INSERT INTO t VALUES (7)").execute())
            }),
          )
          (
            Failure(@Sql.SqlError::unknown("l2")) :
            @Concurrent.Outcome[Unit, @Sql.SqlError])
        })
        ins(tx, 8)
        Success(())
      }),
    ),
  )
  let rows = osd_rows(sql, "SELECT id FROM t ORDER BY id")
  let prop : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
    tx,
  ) {
    tx.with_transaction(async fn(inner) {
      ins(inner, 20)
      osd_relay_unit(inner.unsafe_("INSERT INTO t VALUES (1)").execute())
    })
  })
  Json::object({
    "rows": rows,
    "prop": osd_err_to_json(prop),
    "afterProp": osd_rows(sql, "SELECT id FROM t ORDER BY id"),
  })
}

///|
async fn osd_run_do_tx_result_reuse() -> Json {
  let sql = osd_do(9133)
  defer osd_cleanup(9133)
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
  let r1 = osd_unwrap(
    sql.with_transaction(async fn(tx) {
      tx.unsafe_("INSERT INTO t VALUES (1, 'a') RETURNING id, v").execute()
    }),
  )
  let r2 : @Concurrent.Outcome[Int32, @Sql.SqlError] = sql.with_transaction(fn(
    _tx,
  ) {
    Success(42)
  })
  let r3 : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(fn(
    _tx,
  ) {
    Failure(@Sql.SqlError::unknown("x"))
  })
  let r4 = osd_unwrap(
    sql.with_transaction(async fn(tx) {
      tx.unsafe_("SELECT id, v FROM t").execute()
    }),
  )
  let seq : Array[Json] = []
  for i = 10; i < 13; i = i + 1 {
    let ex : @Concurrent.Outcome[Int32, @Sql.SqlError] = sql.with_transaction(async fn(
      tx,
    ) {
      let _ = tx
        .unsafe_("INSERT INTO t VALUES (?, 'loop')", params=[
          @Sql.SqlValue::Int(i.to_int64()),
        ])
        .execute()
      if i == 11 {
        Failure(@Sql.SqlError::unknown("skip"))
      } else {
        Success(i)
      }
    })
    seq.push(
      match ex {
        Success(v) => Json::number(v.to_double())
        _ => Json::string("failed")
      },
    )
  }
  Json::object({
    "r1": osd_rows_to_json(r1),
    "r2": match r2 {
      Success(v) => Json::number(v.to_double())
      _ => Json::null()
    },
    "r3": Json::boolean(osd_is_failed(r3)),
    "r4": osd_rows_to_json(r4),
    "seq": Json::array(seq),
    "rows": osd_rows(sql, "SELECT id, v FROM t ORDER BY id"),
  })
}

///|
async fn osd_run_do_tx_interrupt() -> Json {
  let sql = osd_do(9134)
  defer osd_cleanup(9134)
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  let interrupted : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      let out : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
          tx,
        ) {
          let _ = tx.unsafe_("INSERT INTO t VALUES (1)").execute()
          @async.sleep(5000)
          osd_relay_unit(tx.unsafe_("INSERT INTO t VALUES (2)").execute())
        },
      )
      match out {
        Interrupted(_) | InterruptedWithCleanup(_, _) => interrupted.val = true
        _ => ()
      }
    })
    @async.sleep(20)
    task.cancel()
  })
  let after = osd_rows(sql, "SELECT id FROM t ORDER BY id")
  let next = osd_unwrap(
    sql.with_transaction(async fn(tx) {
      tx.unsafe_("INSERT INTO t VALUES (3) RETURNING id").execute()
    }),
  )
  Json::object({
    "interrupted": Json::boolean(interrupted.val),
    "after": after,
    "next": osd_rows_to_json(next),
  })
}

///|
async fn osd_run_do_manual_savepoint() -> Json {
  let sql = osd_do(9135)
  defer osd_cleanup(9135)
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  ignore(
    osd_unwrap(
      sql.with_transaction(async fn(tx) {
        let _ = tx.unsafe_("INSERT INTO t VALUES (1)").execute()
        let _ = tx.unsafe_("SAVEPOINT manual").execute()
        let _ = tx.unsafe_("INSERT INTO t VALUES (2)").execute()
        let _ = tx.unsafe_("ROLLBACK TO SAVEPOINT manual").execute()
        let _ = tx.unsafe_("RELEASE SAVEPOINT manual").execute()
        osd_relay_unit(tx.unsafe_("INSERT INTO t VALUES (3)").execute())
      }),
    ),
  )
  Json::object({
    "rows": osd_rows(sql, "SELECT id FROM t ORDER BY id"),
    "outside": osd_err_to_json(sql.unsafe_("RELEASE SAVEPOINT nope").execute()),
  })
}

///|
async fn osd_run_do_errors_real() -> Json {
  let sql = osd_do(9136)
  defer osd_cleanup(9136)
  osd_exec(
    sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, e TEXT NOT NULL UNIQUE, age INTEGER CHECK (age > 0))",
  )
  osd_exec(sql, "INSERT INTO t VALUES (1, 'a', 1)")
  Json::object({
    "uniq": osd_err_to_json(
      sql.unsafe_("INSERT INTO t VALUES (2, 'a', 1)").execute(),
    ),
    "pk": osd_err_to_json(
      sql.unsafe_("INSERT INTO t VALUES (1, 'b', 1)").execute(),
    ),
    "nn": osd_err_to_json(
      sql.unsafe_("INSERT INTO t VALUES (3, NULL, 1)").execute(),
    ),
    "ck": osd_err_to_json(
      sql.unsafe_("INSERT INTO t VALUES (3, 'c', -1)").execute(),
    ),
    "syn": osd_err_to_json(sql.unsafe_("SELEC 1").execute()),
    "missing": osd_err_to_json(sql.unsafe_("SELECT * FROM nope").execute()),
    "rows": osd_rows(sql, "SELECT id, e, age FROM t"),
  })
}

///|
async fn osd_run_do_without_transforms() -> Json {
  osd_install_do(9137, true, "")
  defer osd_cleanup(9137)
  let sql = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9137),
    config=@SqlD1.DoSqliteConfig::make(
      transform_query_names=osd_camel_to_snake,
      transform_result_names=osd_snake_to_camel,
    ),
  ).sql()
  osd_exec(
    sql, "CREATE TABLE user_records (user_id INTEGER PRIMARY KEY, display_name TEXT)",
  )
  ignore(
    osd_unwrap(
      sql
      .sql(["INSERT INTO user_records ", ""], [
        @Sql.insert([
          [
            ("userId", @Sql.SqlValue::Int(1L)),
            ("displayName", @Sql.SqlValue::Text("Ada")),
          ],
          [
            ("userId", @Sql.SqlValue::Int(2L)),
            ("displayName", @Sql.SqlValue::Text("Bob")),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  let q = "SELECT user_id, display_name FROM user_records ORDER BY user_id"
  Json::object({
    "transformed": osd_rows(sql, q),
    "plain": osd_rows(sql.without_transforms(), q),
    "stmtPlain": osd_rows_to_json(
      osd_unwrap(sql.unsafe_(q).without_transform()),
    ),
    "unprepared": osd_rows_to_json(
      osd_unwrap(
        sql
        .unsafe_(
          "SELECT user_id, display_name FROM user_records WHERE user_id = ?",
          params=[@Sql.SqlValue::Int(2L)],
        )
        .unprepared(),
      ),
    ),
    "inIds": osd_rows_to_json(
      osd_unwrap(
        sql
        .sql(["SELECT user_id FROM user_records WHERE ", " ORDER BY user_id"], [
          @Sql.in_column("userId", [2L, 1L]),
        ])
        .execute(),
      ),
    ),
  })
}

///|
async fn osd_run_do_helpers() -> Json {
  let sql = osd_do(9138)
  defer osd_cleanup(9138)
  osd_exec(sql, "CREATE TABLE p (id INTEGER PRIMARY KEY, title TEXT, tag TEXT)")
  let ret = osd_unwrap(
    sql
    .sql(["INSERT INTO p ", " RETURNING id, title, tag"], [
      @Sql.insert([
        [
          ("id", @Sql.SqlValue::Int(1L)),
          ("title", @Sql.SqlValue::Text("pen")),
          ("tag", @Sql.SqlValue::Text("a")),
        ],
        [
          ("id", @Sql.SqlValue::Int(2L)),
          ("title", @Sql.SqlValue::Text("book")),
          ("tag", @Sql.SqlValue::Null),
        ],
      ]),
    ])
    .execute(),
  )
  ignore(
    osd_unwrap(
      sql
      .sql(["UPDATE p SET ", " WHERE id = 2"], [
        @Sql.update(
          [
            ("id", @Sql.SqlValue::Int(0L)),
            ("title", @Sql.SqlValue::Text("BOOK")),
            ("tag", @Sql.SqlValue::Text("b")),
          ],
          omit=["id"],
        ),
      ])
      .execute(),
    ),
  )
  let empty_ids : Array[Int64] = []
  let in_empty = sql
    .sql(["SELECT id FROM p WHERE ", ""], [@Sql.in_column("id", empty_ids)])
    .execute()
  let params = osd_rows_to_json(
    osd_unwrap(
      sql
      .unsafe_("SELECT ? AS b, ? AS i, ? AS f, ? AS t", params=[
        @Sql.SqlValue::Bool(true),
        @Sql.SqlValue::Int(-7L),
        @Sql.SqlValue::Double(1.5),
        @Sql.SqlValue::Text("txt"),
      ])
      .execute(),
    ),
  )
  Json::object({
    "ret": osd_rows_to_json(ret),
    "inEmpty": match in_empty {
      Success(rows) =>
        Json::object({
          "ok": Json::boolean(true),
          "value": osd_rows_to_json(rows),
        })
      _ => osd_err_to_json(in_empty)
    },
    "rows": osd_rows(sql, "SELECT id, title, tag FROM p ORDER BY id"),
    "params": params,
  })
}

///|
async fn osd_run_do_tx_sql_client() -> Json {
  osd_install_do(9139, true, "")
  defer osd_cleanup(9139)
  let client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9139),
  )
  let sql = client.sql()
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  ignore(
    osd_unwrap(
      sql.with_transaction(async fn(tx) {
        let _ = tx.unsafe_("INSERT INTO t VALUES (1)").execute()
        let inner : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx.with_transaction(async fn(
            sp,
          ) {
            let _ = sp.unsafe_("INSERT INTO t VALUES (2)").execute()
            Failure(@Sql.SqlError::unknown("inner"))
          },
        )
        if inner is Success(_) {
          let _ = tx.unsafe_("INSERT INTO t VALUES (99)").execute()
        }
        Success(())
      }),
    ),
  )
  let rows = osd_rows(sql, "SELECT id FROM t ORDER BY id")
  let ex : @Concurrent.Outcome[Unit, @Sql.SqlError] = client.with_transaction(async fn(
    tx,
  ) {
    let _ = tx.unsafe_("INSERT INTO t VALUES (3)").execute()
    Failure(@Sql.SqlError::unknown("client-level"))
  })
  Json::object({
    "rows": rows,
    "clientFailed": Json::boolean(osd_is_failed(ex)),
    "after": osd_rows(sql, "SELECT id FROM t ORDER BY id"),
  })
}

///|
async fn osd_run_do_schema_objects() -> Json {
  let sql = osd_do(9140)
  defer osd_cleanup(9140)
  osd_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
  osd_exec(sql, "CREATE TABLE audit (msg TEXT)")
  osd_exec(
    sql, "CREATE TRIGGER t_ai AFTER INSERT ON t BEGIN INSERT INTO audit VALUES ('ins:' || NEW.v); END",
  )
  osd_exec(sql, "CREATE VIEW tv AS SELECT upper(v) AS uv FROM t")
  osd_exec(sql, "INSERT INTO t VALUES (1, 'a'), (2, 'b')")
  Json::object({
    "view": osd_rows(sql, "SELECT uv FROM tv ORDER BY uv"),
    "audit": osd_rows(sql, "SELECT msg FROM audit ORDER BY rowid"),
    "objs": osd_rows(
      sql, "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name",
    ),
  })
}
