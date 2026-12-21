///|
// Wave 20 deep oracle cases for SqlSqlite.

///|
fn[A] oss_is_failed(out : @Concurrent.Outcome[A, @Sql.SqlError]) -> Bool {
  match out {
    Success(_) => false
    _ => true
  }
}

///|
fn[A] oss_outcome_err_json(out : @Concurrent.Outcome[A, @Sql.SqlError]) -> Json {
  match out {
    Success(_) => Json::object({ "ok": Json::boolean(true) })
    Failure(e) | FailureWithCleanup(e, _) => {
      let obj : Map[String, Json] = Map([
        ("ok", Json::boolean(false)),
        ("tag", Json::string(e.reason().tag())),
        ("retryable", Json::boolean(e.is_retryable())),
      ])
      match e.reason() {
        UniqueViolation(_, constraint~) =>
          obj["constraint"] = Json::string(constraint)
        _ => ()
      }
      Json::object(obj)
    }
    _ =>
      Json::object({
        "ok": Json::boolean(false),
        "tag": Json::string("Interrupted"),
      })
  }
}

///|
async fn oss_exec(sql : @Sql.SqlClient, q : String) -> Unit {
  ignore(oss_unwrap(sql.unsafe_(q).execute()))
}

///|
async fn oss_rows(sql : @Sql.SqlClient, q : String) -> Json {
  oss_rows_to_json(oss_unwrap(sql.unsafe_(q).execute()))
}

///|
fn oss_first_value(rows : Array[Array[@Sql.SqlValue]]) -> Json {
  oss_val_to_json(rows[0][0])
}

///|
async fn oss_run_prepared_reuse(size : Int32) -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory(prepare_cache_size=size)
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL)")
  oss_exec(sql, "INSERT INTO t VALUES (1, 'a'), (2, 'b'), (3, 'c')")
  let sel = (id : Int64) => {
    oss_rows_to_json(
      oss_unwrap(
        sql
        .unsafe_("SELECT v FROM t WHERE id = ?", params=[@Sql.SqlValue::Int(id)])
        .execute(),
      ),
    )
  }
  let by_v = (v : String) => {
    oss_rows_to_json(
      oss_unwrap(
        sql
        .unsafe_("SELECT id FROM t WHERE v = ?", params=[@Sql.SqlValue::Text(v)])
        .execute(),
      ),
    )
  }
  let r1 = sel(1L)
  let r2 = sel(2L)
  let r3 = sel(3L)
  let r1b = sel(1L)
  ignore(
    oss_unwrap(
      sql
      .unsafe_("UPDATE t SET v = ? WHERE id = ?", params=[
        @Sql.SqlValue::Text("B"),
        @Sql.SqlValue::Int(2L),
      ])
      .execute(),
    ),
  )
  let r2b = sel(2L)
  let other1 = by_v("a")
  let other2 = by_v("B")
  let other1b = by_v("a")
  let unp = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_("SELECT v FROM t WHERE id = ?", params=[@Sql.SqlValue::Int(3L)])
      .unprepared(),
    ),
  )
  let vals = oss_values_to_json(
    oss_unwrap(
      sql
      .unsafe_("SELECT id, v FROM t WHERE id >= ? ORDER BY id", params=[
        @Sql.SqlValue::Int(2L),
      ])
      .values(),
    ),
  )
  let again = sel(1L)
  Json::object({
    "r1": r1,
    "r2": r2,
    "r3": r3,
    "r1b": r1b,
    "r2b": r2b,
    "other1": other1,
    "other2": other2,
    "other1b": other1b,
    "unp": unp,
    "vals": vals,
    "again": again,
  })
}

///|
async fn oss_run_prepared_schema_change() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
  oss_exec(sql, "INSERT INTO t VALUES (1, 'a')")
  let q = "SELECT * FROM t WHERE id = ?"
  let p1 : Array[@Sql.SqlValue] = [@Sql.SqlValue::Int(1L)]
  let before = oss_rows_to_json(oss_unwrap(sql.unsafe_(q, params=p1).execute()))
  oss_exec(sql, "ALTER TABLE t ADD COLUMN w INTEGER DEFAULT 5")
  let after = oss_rows_to_json(oss_unwrap(sql.unsafe_(q, params=p1).execute()))
  let after_unprepared = oss_rows_to_json(
    oss_unwrap(sql.unsafe_(q, params=p1).unprepared()),
  )
  oss_exec(sql, "DROP TABLE t")
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, z TEXT)")
  oss_exec(sql, "INSERT INTO t VALUES (1, 'zz')")
  let recreated = oss_rows_to_json(
    oss_unwrap(sql.unsafe_(q, params=p1).execute()),
  )
  let missing = oss_outcome_err_json(
    sql.unsafe_("SELECT v FROM t WHERE id = ?", params=p1).execute(),
  )
  let missing_again = oss_outcome_err_json(
    sql.unsafe_("SELECT v FROM t WHERE id = ?", params=p1).execute(),
  )
  let ok = oss_rows_to_json(
    oss_unwrap(sql.unsafe_("SELECT z FROM t WHERE id = ?", params=p1).execute()),
  )
  Json::object({
    "before": before,
    "after": after,
    "afterUnprepared": after_unprepared,
    "recreated": recreated,
    "missing": missing,
    "missingAgain": missing_again,
    "ok": ok,
  })
}

///|
async fn oss_run_prepared_error_reuse() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(
    sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL UNIQUE)",
  )
  oss_exec(sql, "INSERT INTO t VALUES (1, 'a')")
  let ins = (id : Int64, v : String) => {
    sql
    .unsafe_("INSERT INTO t VALUES (?, ?)", params=[
      @Sql.SqlValue::Int(id),
      @Sql.SqlValue::Text(v),
    ])
    .raw()
  }
  let ok_before = oss_unwrap(ins(2L, "b"))
  let dup = ins(1L, "c")
  let dup2 = ins(3L, "a")
  let ok_after = oss_unwrap(ins(4L, "d"))
  let bad1 = sql.unsafe_("SELEC 1").execute()
  let bad2 = sql.unsafe_("SELEC 1").execute()
  Json::object({
    "okBefore": Json::number(ok_before.rows_affected.to_double()),
    "dup": oss_outcome_err_json(dup),
    "dup2": oss_outcome_err_json(dup2),
    "okAfter": Json::number(ok_after.rows_affected.to_double()),
    "badSyntax1": oss_outcome_err_json(bad1),
    "badSyntax2": oss_outcome_err_json(bad2),
    "rows": oss_rows(sql, "SELECT id, v FROM t ORDER BY id"),
  })
}

///|
async fn oss_run_helpers_in_empty_null() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
  oss_exec(sql, "INSERT INTO t VALUES (1, 'x'), (2, NULL), (3, 'z')")
  let empty_ids : Array[Int64] = []
  let empty = sql
    .sql(["SELECT id FROM t WHERE ", " ORDER BY id"], [
      @Sql.in_column("id", empty_ids),
    ])
    .execute()
  let empty_strs : Array[String] = []
  let empty_in = sql
    .sql(["SELECT id FROM t WHERE id IN ", " ORDER BY id"], [
      @Sql.in_(empty_strs),
    ])
    .execute()
  let summarize = (out : @Concurrent.Outcome[Array[@Sql.Row], @Sql.SqlError]) => {
    match out {
      Success(rows) =>
        Json::object({
          "ok": Json::boolean(true),
          "rows": oss_rows_to_json(rows),
        })
      _ => oss_outcome_err_json(out)
    }
  }
  let with_null = oss_unwrap(
    sql
    .sql(["SELECT id FROM t WHERE ", " ORDER BY id"], [
      @Sql.in_column("v", ["x", ""]),
    ])
    .execute(),
  )
  let _ = with_null
  let with_null_rows = oss_unwrap(
    sql
    .sql(["SELECT id FROM t WHERE ", " ORDER BY id"], [
      @Sql.in_column("v", [@Sql.SqlValue::Text("x"), @Sql.SqlValue::Null]),
    ])
    .execute(),
  )
  let not_in = oss_unwrap(
    sql
    .sql(
      [
        "SELECT id FROM t WHERE id NOT IN (SELECT id FROM t WHERE ", ") ORDER BY id",
      ],
      [@Sql.in_column("id", [2L])],
    )
    .execute(),
  )
  let strings = oss_unwrap(
    sql
    .sql(["SELECT id FROM t WHERE ", " ORDER BY id"], [
      @Sql.in_column("v", ["z", "x"]),
    ])
    .execute(),
  )
  let update = oss_unwrap(
    sql
    .sql(["UPDATE t SET v = 'u' WHERE ", ""], [@Sql.in_column("id", [1L, 3L])])
    .raw(),
  )
  Json::object({
    "empty": summarize(empty),
    "emptyIn": summarize(empty_in),
    "withNull": oss_rows_to_json(with_null_rows),
    "notIn": oss_rows_to_json(not_in),
    "strings": oss_rows_to_json(strings),
    "updateChanges": Json::number(update.rows_affected.to_double()),
    "after": oss_rows(sql, "SELECT id, v FROM t ORDER BY id"),
  })
}

///|
async fn oss_run_helpers_multirow_returning() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT, n INTEGER)")
  let ret = oss_unwrap(
    sql
    .sql(["INSERT INTO t ", " RETURNING id, v, n"], [
      @Sql.insert([
        [
          ("id", @Sql.SqlValue::Int(1L)),
          ("v", @Sql.SqlValue::Text("a")),
          ("n", @Sql.SqlValue::Int(10L)),
        ],
        [
          ("id", @Sql.SqlValue::Int(2L)),
          ("v", @Sql.SqlValue::Text("b")),
          ("n", @Sql.SqlValue::Null),
        ],
        [
          ("id", @Sql.SqlValue::Int(3L)),
          ("v", @Sql.SqlValue::Null),
          ("n", @Sql.SqlValue::Int(30L)),
        ],
      ]),
    ])
    .execute(),
  )
  let raw = oss_unwrap(
    sql
    .sql(["INSERT INTO t ", ""], [
      @Sql.insert([
        [
          ("id", @Sql.SqlValue::Int(4L)),
          ("v", @Sql.SqlValue::Text("d")),
          ("n", @Sql.SqlValue::Int(40L)),
        ],
        [
          ("id", @Sql.SqlValue::Int(5L)),
          ("v", @Sql.SqlValue::Text("e")),
          ("n", @Sql.SqlValue::Int(50L)),
        ],
      ]),
    ])
    .raw(),
  )
  let last_id = oss_unwrap(
    sql.unsafe_("SELECT last_insert_rowid() AS r").values(),
  )
  let conflict = sql
    .sql(["INSERT INTO t ", ""], [
      @Sql.insert([
        [
          ("id", @Sql.SqlValue::Int(6L)),
          ("v", @Sql.SqlValue::Text("f")),
          ("n", @Sql.SqlValue::Int(60L)),
        ],
        [
          ("id", @Sql.SqlValue::Int(1L)),
          ("v", @Sql.SqlValue::Text("dup")),
          ("n", @Sql.SqlValue::Int(0L)),
        ],
      ]),
    ])
    .execute()
  Json::object({
    "ret": oss_rows_to_json(ret),
    "rawChanges": Json::number(raw.rows_affected.to_double()),
    "rawLastId": oss_first_value(last_id),
    "conflict": oss_outcome_err_json(conflict),
    "rows": oss_rows(sql, "SELECT id, v, n FROM t ORDER BY id"),
  })
}

///|
async fn oss_run_helpers_update_values() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
  oss_exec(sql, "INSERT INTO t VALUES (1, 'a'), (2, 'b')")
  let stmt = sql.sql(["UPDATE t SET v = u.v FROM ", " WHERE t.id = u.id"], [
    @Sql.update_values(
      [[("id", @Sql.SqlValue::Int(2L)), ("v", @Sql.SqlValue::Text("y"))]],
      "u",
    ),
  ])
  let (compiled_sql, compiled_params) = stmt.compile()
  let ex = stmt.execute()
  Json::object({
    "compiledSql": Json::string(compiled_sql),
    "compiledParams": Json::array(compiled_params.map(oss_val_to_json)),
    "result": oss_outcome_err_json(ex),
    "rows": oss_rows(sql, "SELECT id, v FROM t ORDER BY id"),
  })
}

///|
async fn oss_run_transforms_without() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory(
    transform_query_names=oss_camel_to_snake,
    transform_result_names=oss_snake_to_camel,
  )
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(
    sql, "CREATE TABLE user_profiles (user_id INTEGER PRIMARY KEY, first_name TEXT NOT NULL)",
  )
  ignore(
    oss_unwrap(
      sql
      .sql(["INSERT INTO user_profiles ", ""], [
        @Sql.insert([
          [
            ("userId", @Sql.SqlValue::Int(1L)),
            ("firstName", @Sql.SqlValue::Text("Ada")),
          ],
          [
            ("userId", @Sql.SqlValue::Int(2L)),
            ("firstName", @Sql.SqlValue::Text("Bob")),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  let q = "SELECT user_id, first_name FROM user_profiles ORDER BY user_id"
  let transformed = oss_rows(sql, q)
  let plain_client = sql.without_transforms()
  let client_plain = oss_rows(plain_client, q)
  let stmt_plain = oss_rows_to_json(
    oss_unwrap(sql.unsafe_(q).without_transform()),
  )
  let plain_values = oss_values_to_json(
    oss_unwrap(plain_client.unsafe_(q).values()),
  )
  let plain_insert = oss_unwrap(
    plain_client
    .sql(["INSERT INTO user_profiles ", ""], [
      @Sql.insert([
        [
          ("user_id", @Sql.SqlValue::Int(3L)),
          ("first_name", @Sql.SqlValue::Text("Cy")),
        ],
      ]),
    ])
    .raw(),
  )
  let where_ = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_("SELECT first_name FROM user_profiles WHERE user_id = ?", params=[
        @Sql.SqlValue::Int(3L),
      ])
      .execute(),
    ),
  )
  let plain_unprepared = oss_rows_to_json(
    oss_unwrap(
      plain_client
      .unsafe_("SELECT user_id FROM user_profiles ORDER BY user_id")
      .unprepared(),
    ),
  )
  Json::object({
    "transformed": transformed,
    "clientPlain": client_plain,
    "stmtPlain": stmt_plain,
    "plainValues": plain_values,
    "plainInsertChanges": Json::number(plain_insert.rows_affected.to_double()),
    "where": where_,
    "plainUnprepared": plain_unprepared,
  })
}

///|
async fn oss_run_transforms_result_only() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory(
    transform_result_names=oss_snake_to_camel,
  )
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (some_col TEXT, other_col_name INTEGER)")
  oss_exec(sql, "INSERT INTO t VALUES ('x', 1)")
  let q = "SELECT some_col, other_col_name FROM t"
  Json::object({
    "rows": oss_rows(sql, q),
    "plain": oss_rows_to_json(oss_unwrap(sql.unsafe_(q).without_transform())),
  })
}

///|
async fn oss_run_tx_sql_error_inside() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL)")
  oss_exec(sql, "INSERT INTO t VALUES (1, 'a')")
  let ex : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
    tx,
  ) {
    let _ = tx.unsafe_("INSERT INTO t VALUES (2, 'b')").execute()
    match tx.unsafe_("INSERT INTO t VALUES (1, 'dup')").execute() {
      Success(_) => {
        let _ = tx.unsafe_("INSERT INTO t VALUES (3, 'c')").execute()
        Success(())
      }
      Failure(e) => Failure(e)
      FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  })
  let after = oss_rows(sql, "SELECT id, v FROM t ORDER BY id")
  let committed = oss_unwrap(
    sql.with_transaction(async fn(tx) {
      tx.unsafe_("INSERT INTO t VALUES (4, 'd') RETURNING id").execute()
    }),
  )
  Json::object({
    "failed": Json::boolean(oss_is_failed(ex)),
    "error": oss_outcome_err_json(ex),
    "after": after,
    "committed": oss_rows_to_json(committed),
    "afterNext": oss_rows(sql, "SELECT id FROM t ORDER BY id"),
  })
}

///|
async fn oss_run_tx_defect_inside() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  let ex : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
    tx,
  ) {
    let _ = tx.unsafe_("INSERT INTO t VALUES (1)").execute()
    @Concurrent.Outcome::Defect({ message: "boom", location: "oracle", })
  })
  let after = oss_rows(sql, "SELECT id FROM t ORDER BY id")
  let next : @Concurrent.Outcome[String, @Sql.SqlError] = sql.with_transaction(async fn(
    tx,
  ) {
    match tx.unsafe_("INSERT INTO t VALUES (2)").execute() {
      Success(_) => Success("ok")
      Failure(e) => Failure(e)
      FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  })
  Json::object({
    "died": Json::boolean(oss_is_failed(ex)),
    "after": after,
    "next": match next {
      Success(s) => Json::string(s)
      _ => Json::null()
    },
    "afterNext": oss_rows(sql, "SELECT id FROM t ORDER BY id"),
  })
}

///|
async fn oss_run_tx_nested_propagate() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  let ex : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
    tx,
  ) {
    let _ = tx.unsafe_("INSERT INTO t VALUES (1)").execute()
    match
      tx.with_transaction(async fn(sp) {
        let _ = sp.unsafe_("INSERT INTO t VALUES (2)").execute()
        sp.unsafe_("INSERT INTO t VALUES (1)").execute().map(_ => ())
      }) {
      Success(_) =>
        tx.unsafe_("INSERT INTO t VALUES (3)").execute().map(_ => ())
      Failure(e) => Failure(e)
      FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  })
  let after = oss_rows(sql, "SELECT id FROM t ORDER BY id")
  ignore(
    oss_unwrap(
      sql.with_transaction(async fn(tx) {
        let _ = tx.unsafe_("INSERT INTO t VALUES (10)").execute()
        let _ = tx.with_transaction(async fn(sp) {
          let _ = sp.unsafe_("INSERT INTO t VALUES (11)").execute()
          sp.unsafe_("INSERT INTO t VALUES (10)").execute().map(_ => ())
        })
        tx.unsafe_("INSERT INTO t VALUES (12)").execute().map(_ => ())
      }),
    ),
  )
  Json::object({
    "failed": Json::boolean(oss_is_failed(ex)),
    "error": oss_outcome_err_json(ex),
    "after": after,
    "afterCaught": oss_rows(sql, "SELECT id FROM t ORDER BY id"),
  })
}

///|
async fn oss_run_tx_interrupt_inside() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  let interrupted : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      let out : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(async fn(
          tx,
        ) {
          let _ = tx.unsafe_("INSERT INTO t VALUES (1)").execute()
          @async.sleep(5000)
          tx.unsafe_("INSERT INTO t VALUES (2)").execute().map(_ => ())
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
  let after = oss_rows(sql, "SELECT id FROM t ORDER BY id")
  let next = oss_rows(sql, "INSERT INTO t VALUES (3) RETURNING id")
  Json::object({
    "interrupted": Json::boolean(interrupted.val),
    "after": after,
    "next": next,
  })
}

///|
async fn oss_run_schema_introspection() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(
    sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT DEFAULT 'anon')",
  )
  oss_exec(sql, "CREATE INDEX t_name ON t (name)")
  oss_exec(sql, "CREATE VIEW tv AS SELECT id FROM t")
  let objects = oss_rows(
    sql, "SELECT type, name, tbl_name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name",
  )
  let ddl = oss_values_to_json(
    oss_unwrap(
      sql.unsafe_("SELECT sql FROM sqlite_master WHERE name = 't'").values(),
    ),
  )
  Json::object({ "objects": objects, "ddl": ddl })
}

///|
async fn oss_run_types_params() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let b = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_("SELECT ? AS b, ? AS c", params=[
        @Sql.SqlValue::Bool(true),
        @Sql.SqlValue::Bool(false),
      ])
      .execute(),
    ),
  )
  let u = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_("SELECT ? AS u, ? AS n", params=[
        @Sql.SqlValue::Null,
        @Sql.SqlValue::Null,
      ])
      .execute(),
    ),
  )
  let neg = sql
    .unsafe_("SELECT ? AS n", params=[@Sql.SqlValue::Int(-5L)])
    .execute()
  let safe_big = sql
    .unsafe_("SELECT ? AS s, ? AS t", params=[
      @Sql.SqlValue::Int(42L),
      @Sql.SqlValue::Int(-42L),
    ])
    .execute()
  let multi = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_("SELECT ? AS a, ? AS b, ? AS c", params=[
        @Sql.SqlValue::Int(1L),
        @Sql.SqlValue::Text("two"),
        @Sql.SqlValue::Double(3.5),
      ])
      .execute(),
    ),
  )
  Json::object({
    "b": b,
    "u": u,
    "neg": oss_outcome_err_json(neg),
    "safeBig": match safe_big {
      Success(rows) => oss_rows_to_json(rows)
      _ => oss_outcome_err_json(safe_big)
    },
    "multi": multi,
  })
}

///|
async fn oss_run_raw_metadata() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT)")
  let last = () => {
    oss_first_value(
      oss_unwrap(sql.unsafe_("SELECT last_insert_rowid() AS r").values()),
    )
  }
  let i1 = oss_unwrap(
    sql.unsafe_("INSERT INTO t (v) VALUES ('a'), ('b')").raw(),
  )
  let l1 = last()
  let i2 = oss_unwrap(sql.unsafe_("INSERT INTO t (v) VALUES ('c')").raw())
  let l2 = last()
  let upd = oss_unwrap(sql.unsafe_("UPDATE t SET v = 'z' WHERE id > 10").raw())
  let del = oss_unwrap(sql.unsafe_("DELETE FROM t WHERE id = 1").raw())
  let q = "SELECT id, v FROM t WHERE id = 99"
  Json::object({
    "i1": Json::object({
      "changes": Json::number(i1.rows_affected.to_double()),
      "lastInsertRowid": l1,
    }),
    "i2": Json::object({
      "changes": Json::number(i2.rows_affected.to_double()),
      "lastInsertRowid": l2,
    }),
    "upd": Json::object({
      "changes": Json::number(upd.rows_affected.to_double()),
    }),
    "del": Json::object({
      "changes": Json::number(del.rows_affected.to_double()),
    }),
    "emptyValues": oss_values_to_json(oss_unwrap(sql.unsafe_(q).values())),
    "emptyRaw": oss_rows_to_json(oss_unwrap(sql.unsafe_(q).raw()).rows),
    "emptyUnprepValues": oss_values_to_json(
      oss_unwrap(sql.unsafe_(q).values_unprepared()),
    ),
    "blobRaw": oss_rows_to_json(
      oss_unwrap(sql.unsafe_("SELECT x'00ff10' AS b, NULL AS n").raw()).rows,
    ),
  })
}

///|
fn oss_mig_kind(
  out : @Concurrent.Outcome[Array[(Int32, String)], @Sql.MigrationError],
) -> String? {
  match out {
    Failure(MigrationError(kind~, ..))
    | FailureWithCleanup(MigrationError(kind~, ..), _) =>
      Some(@debug.to_string(kind))
    _ => None
  }
}

///|
fn oss_applied_json(applied : Array[(Int32, String)]) -> Json {
  Json::array(
    applied.map(p => {
      Json::array([Json::number(p.0.to_double()), Json::string(p.1)])
    }),
  )
}

///|
async fn oss_run_migrator_ordering() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let step = (create : String, name : String) => {
    async fn(
      tx : @Sql.SqlClient,
    ) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
      match tx.unsafe_(create).execute() {
        Success(_) =>
          tx
          .unsafe_("INSERT INTO log (name) VALUES (?)", params=[
            @Sql.SqlValue::Text(name),
          ])
          .execute()
          .map(_ => ())
        Failure(e) => Failure(e)
        FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    }
  }
  let loader = @Sql.from_record([
    (
      "0003_c",
      step(
        "CREATE TABLE IF NOT EXISTS log (seq INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT)",
        "c",
      ),
    ),
    (
      "0001_a",
      step(
        "CREATE TABLE IF NOT EXISTS log (seq INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT)",
        "a",
      ),
    ),
    (
      "0002_b",
      step(
        "CREATE TABLE IF NOT EXISTS log (seq INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT)",
        "b",
      ),
    ),
  ])
  let applied = oss_unwrap_mig(@Sql.Migrator::make().run(sql, loader~))
  Json::object({
    "applied": oss_applied_json(applied),
    "log": oss_rows(sql, "SELECT seq, name FROM log ORDER BY seq"),
  })
}

///|
fn oss_unwrap_mig(
  out : @Concurrent.Outcome[Array[(Int32, String)], @Sql.MigrationError],
) -> Array[(Int32, String)] raise {
  match out {
    Success(v) => v
    _ => fail("sql_sqlite oracle: migrator run failed")
  }
}

///|
async fn oss_run_migrator_duplicates() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let dup_loader = @Sql.from_record([
    (
      "0001_x",
      async fn(tx) noraise {
        tx.unsafe_("CREATE TABLE x (id INTEGER)").execute().map(_ => ())
      },
    ),
    (
      "1_y",
      async fn(tx) noraise {
        tx.unsafe_("CREATE TABLE y (id INTEGER)").execute().map(_ => ())
      },
    ),
  ])
  let out = @Sql.Migrator::make().run(sql, loader=dup_loader)
  Json::object({
    "failed": Json::boolean(
      match out {
        Success(_) => false
        _ => true
      },
    ),
    "kind": match oss_mig_kind(out) {
      Some(k) => Json::string(k)
      None => Json::null()
    },
    "tables": oss_rows(
      sql, "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('x', 'y') ORDER BY name",
    ),
  })
}

///|
async fn oss_run_migrator_incremental() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let mk = (table : String) => {
    async fn(
      tx : @Sql.SqlClient,
    ) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
      tx
      .unsafe_("CREATE TABLE " + table + " (id INTEGER)")
      .execute()
      .map(_ => ())
    }
  }
  let migrator = @Sql.Migrator::make()
  let first = oss_unwrap_mig(
    migrator.run(
      sql,
      loader=@Sql.from_record([("0001_a", mk("a")), ("0002_b", mk("b"))]),
    ),
  )
  let second = oss_unwrap_mig(
    migrator.run(
      sql,
      loader=@Sql.from_record([
        ("0001_a", mk("a")),
        ("0002_b", mk("b")),
        ("0003_c", mk("c")),
      ]),
    ),
  )
  let third = oss_unwrap_mig(
    migrator.run(
      sql,
      loader=@Sql.from_record([("0001_a", mk("a")), ("0004_d", mk("d"))]),
    ),
  )
  let fourth = oss_unwrap_mig(
    migrator.run(
      sql,
      loader=@Sql.from_record([("0000_early", mk("e")), ("0005_e", mk("ee"))]),
    ),
  )
  Json::object({
    "first": oss_applied_json(first),
    "second": oss_applied_json(second),
    "third": oss_applied_json(third),
    "fourth": oss_applied_json(fourth),
    "migRows": oss_rows(
      sql, "SELECT migration_id, name FROM effect_sql_migrations ORDER BY migration_id",
    ),
    "tables": oss_rows(
      sql, "SELECT name FROM sqlite_master WHERE type = 'table' AND name <> 'effect_sql_migrations' ORDER BY name",
    ),
  })
}

///|
async fn oss_run_crud_upsert() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(
    sql, "CREATE TABLE kv (k TEXT PRIMARY KEY, v INTEGER NOT NULL, hits INTEGER NOT NULL DEFAULT 0)",
  )
  let up = (v : Int64) => {
    oss_rows_to_json(
      oss_unwrap(
        sql
        .unsafe_(
          "INSERT INTO kv (k, v) VALUES (?, ?) ON CONFLICT (k) DO UPDATE SET v = v + excluded.v, hits = hits + 1 RETURNING k, v, hits",
          params=[@Sql.SqlValue::Text("a"), @Sql.SqlValue::Int(v)],
        )
        .execute(),
      ),
    )
  }
  let a = up(1L)
  let b = up(5L)
  let c = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_(
        "INSERT INTO kv (k, v) VALUES (?, ?) ON CONFLICT (k) DO NOTHING RETURNING k, v, hits",
        params=[@Sql.SqlValue::Text("a"), @Sql.SqlValue::Int(5L)],
      )
      .execute(),
    ),
  )
  let d = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_("UPDATE kv SET v = 0 WHERE k = ? RETURNING k", params=[
        @Sql.SqlValue::Text("missing"),
      ])
      .execute(),
    ),
  )
  let ign = oss_unwrap(
    sql
    .unsafe_("INSERT OR IGNORE INTO kv (k, v) VALUES (?, ?)", params=[
      @Sql.SqlValue::Text("a"),
      @Sql.SqlValue::Int(9L),
    ])
    .raw(),
  )
  Json::object({
    "a": a,
    "b": b,
    "c": c,
    "d": d,
    "ignChanges": Json::number(ign.rows_affected.to_double()),
    "rows": oss_rows(sql, "SELECT k, v, hits FROM kv ORDER BY k"),
  })
}

///|
async fn oss_run_query_aggregates() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE s (g TEXT, n INTEGER)")
  oss_exec(
    sql, "INSERT INTO s VALUES ('a', 1), ('a', 2), ('b', 5), ('b', NULL), ('c', 7)",
  )
  let empty_agg = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_("SELECT COUNT(*) AS cnt, SUM(n) AS total FROM s WHERE g = ?", params=[
        @Sql.SqlValue::Text("zz"),
      ])
      .execute(),
    ),
  )
  let cte = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_(
        "WITH big AS (SELECT * FROM s WHERE n > ?) SELECT g, n FROM big ORDER BY n DESC",
        params=[@Sql.SqlValue::Int(2L)],
      )
      .execute(),
    ),
  )
  Json::object({
    "agg": oss_rows(
      sql, "SELECT g, COUNT(*) AS cnt, SUM(n) AS total, AVG(n) AS avg, MAX(n) AS mx FROM s GROUP BY g ORDER BY g",
    ),
    "emptyAgg": empty_agg,
    "expr": oss_rows(
      sql, "SELECT typeof(n) AS t, COALESCE(n, -1) AS c, n / 2 AS half, CAST(n AS TEXT) AS txt FROM s ORDER BY rowid",
    ),
    "cte": cte,
    "win": oss_rows(
      sql, "SELECT g, n, ROW_NUMBER() OVER (ORDER BY rowid) AS rn FROM s ORDER BY rn",
    ),
  })
}

///|
async fn oss_run_query_joins() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE u (id INTEGER PRIMARY KEY, name TEXT)")
  oss_exec(
    sql, "CREATE TABLE o (id INTEGER PRIMARY KEY, uid INTEGER, amount REAL)",
  )
  oss_exec(sql, "INSERT INTO u VALUES (1, 'ann'), (2, 'bob'), (3, 'cy')")
  oss_exec(sql, "INSERT INTO o VALUES (1, 1, 10.5), (2, 1, 2.25), (3, 2, 7.0)")
  let sub = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_(
        "SELECT name FROM u WHERE id IN (SELECT uid FROM o WHERE amount > ?) ORDER BY id",
        params=[@Sql.SqlValue::Int(5L)],
      )
      .execute(),
    ),
  )
  let scalar = oss_rows_to_json(
    oss_unwrap(
      sql
      .unsafe_(
        "SELECT (SELECT COUNT(*) FROM o) AS orders, (SELECT name FROM u WHERE id = ?) AS third",
        params=[@Sql.SqlValue::Int(3L)],
      )
      .execute(),
    ),
  )
  Json::object({
    "left": oss_rows(
      sql, "SELECT u.name, SUM(o.amount) AS total FROM u LEFT JOIN o ON o.uid = u.id GROUP BY u.id ORDER BY u.id",
    ),
    "sub": sub,
    "exists": oss_rows(
      sql, "SELECT name, EXISTS (SELECT 1 FROM o WHERE o.uid = u.id) AS has_orders FROM u ORDER BY id",
    ),
    "scalar": scalar,
  })
}

///|
async fn oss_run_schema_objects() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
  oss_exec(sql, "CREATE TABLE audit (msg TEXT)")
  oss_exec(sql, "CREATE INDEX t_v ON t (v)")
  oss_exec(sql, "CREATE VIEW tv AS SELECT id, upper(v) AS uv FROM t")
  oss_exec(
    sql, "CREATE TRIGGER t_ai AFTER INSERT ON t BEGIN INSERT INTO audit VALUES ('ins:' || NEW.v); END",
  )
  oss_exec(sql, "INSERT INTO t VALUES (1, 'a'), (2, 'b')")
  let plan = oss_values_to_json(
    oss_unwrap(
      sql
      .unsafe_("EXPLAIN QUERY PLAN SELECT id FROM t WHERE v = ?", params=[
        @Sql.SqlValue::Text("a"),
      ])
      .values(),
    ),
  )
  Json::object({
    "view": oss_rows(sql, "SELECT * FROM tv ORDER BY id"),
    "audit": oss_rows(sql, "SELECT msg FROM audit ORDER BY rowid"),
    "objs": oss_rows(
      sql, "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name",
    ),
    "planUsesIndex": Json::boolean(plan.stringify().contains("t_v")),
  })
}

///|
async fn oss_run_tx_manual_savepoint() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  ignore(
    oss_unwrap(
      sql.with_transaction(async fn(tx) {
        let _ = tx.unsafe_("INSERT INTO t VALUES (1)").execute()
        let _ = tx.unsafe_("SAVEPOINT manual").execute()
        let _ = tx.unsafe_("INSERT INTO t VALUES (2)").execute()
        let _ = tx.unsafe_("ROLLBACK TO SAVEPOINT manual").execute()
        let _ = tx.unsafe_("RELEASE SAVEPOINT manual").execute()
        tx.unsafe_("INSERT INTO t VALUES (3)").execute().map(_ => ())
      }),
    ),
  )
  Json::object({
    "after": oss_rows(sql, "SELECT id FROM t ORDER BY id"),
    "outsideErr": oss_outcome_err_json(
      sql.unsafe_("RELEASE SAVEPOINT nope").execute(),
    ),
  })
}

///|
async fn oss_run_tx_begin_modes() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  oss_exec(sql, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
  let obj : Map[String, Json] = Map([])
  for mode in ["BEGIN", "BEGIN IMMEDIATE", "BEGIN EXCLUSIVE", "BEGIN DEFERRED"] {
    let out : @Concurrent.Outcome[Array[@Sql.Row], @Sql.SqlError] = sql.with_transaction(
      async fn(tx) {
        tx.unsafe_("INSERT INTO t DEFAULT VALUES RETURNING id").execute()
      },
      begin=mode,
    )
    obj[mode] = match out {
      Success(rows) => oss_rows_to_json(rows)
      _ => oss_outcome_err_json(out)
    }
  }
  let bad : @Concurrent.Outcome[Array[@Sql.Row], @Sql.SqlError] = sql.with_transaction(
    async fn(tx) { tx.unsafe_("INSERT INTO t DEFAULT VALUES").execute() },
    begin="BEGIN NONSENSE",
  )
  obj["bad"] = oss_outcome_err_json(bad)
  obj["rows"] = oss_rows(sql, "SELECT id FROM t ORDER BY id")
  Json::object(obj)
}

///|
async fn oss_run_errors_variants() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let _ = sql.unsafe_("PRAGMA foreign_keys = ON").execute()
  oss_exec(sql, "CREATE TABLE p (id INTEGER PRIMARY KEY)")
  oss_exec(
    sql, "CREATE TABLE c (id INTEGER PRIMARY KEY, pid INTEGER REFERENCES p(id), code TEXT UNIQUE)",
  )
  oss_exec(sql, "INSERT INTO p VALUES (1)")
  oss_exec(sql, "INSERT INTO c VALUES (1, 1, 'x')")
  let restrict = sql.unsafe_("DELETE FROM p WHERE id = 1").execute()
  oss_exec(sql, "INSERT INTO c VALUES (2, 1, 'y')")
  let uniq_update = sql
    .unsafe_("UPDATE c SET code = 'x' WHERE id = 2")
    .execute()
  let missing_bind = sql.unsafe_("SELECT ? AS a", params=[]).execute()
  let missing_col = sql.unsafe_("SELECT nope FROM c").execute()
  let too_many_cols = sql.unsafe_("INSERT INTO c VALUES (3, 1)").execute()
  let bad_fn = sql.unsafe_("SELECT no_such_fn(1)").execute()
  Json::object({
    "restrict": oss_outcome_err_json(restrict),
    "uniqUpdate": oss_outcome_err_json(uniq_update),
    "missingBind": oss_outcome_err_json(missing_bind),
    "missingCol": oss_outcome_err_json(missing_col),
    "tooManyCols": oss_outcome_err_json(too_many_cols),
    "badFn": oss_outcome_err_json(bad_fn),
    "rows": oss_rows(sql, "SELECT id, pid, code FROM c ORDER BY id"),
  })
}

///|
async fn oss_run_types_misc() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let date = sql
    .unsafe_("SELECT ? AS d", params=[@Sql.SqlValue::Null])
    .execute()
  let numeric = oss_rows(
    sql, "SELECT 1.0 AS f, 1 AS i, '1' AS t, x'31' AS b, NULL AS n",
  )
  let inf_rows = oss_unwrap(
    sql.unsafe_("SELECT 1e308 * 10 AS inf, -1e308 * 10 AS ninf").execute(),
  )
  let inf = Json::array(
    inf_rows.map(row => {
      let m : Map[String, Json] = Map([])
      for pair in row.to_pairs() {
        m[pair.0] = match pair.1 {
          Double(d) =>
            if d == 1.0 / 0.0 {
              Json::string("Infinity")
            } else if d == -1.0 / 0.0 {
              Json::string("-Infinity")
            } else {
              Json::number(d)
            }
          other => oss_val_to_json(other)
        }
      }
      Json::object(m)
    }),
  )
  Json::object({
    "date": match date {
      Success(rows) =>
        Json::object({
          "ok": Json::boolean(true),
          "rows": oss_rows_to_json(rows),
        })
      _ => oss_outcome_err_json(date)
    },
    "numeric": numeric,
    "inf": inf,
  })
}
