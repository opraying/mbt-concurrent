///|
// Differential oracle test for SqlSqlite against live Effect 4.2.0
// @effect/sql-sqlite-node (:memory: via node:sqlite), replayed hermetically
// across native, wasm, and js.
// Fixture: scripts/oracle/suites/sql_sqlite.mjs.

///|
fn oss_val_to_json(v : @Sql.SqlValue) -> Json {
  match v {
    Null => Json::null()
    Bool(b) => Json::boolean(b)
    Int(i) => Json::number(i.to_double())
    Double(d) => Json::number(d)
    Numeric(s) | Text(s) | Uuid(s) => Json::string(s)
    Date(d) => Json::number(d.to_double())
    Time(t) | Timestamp(t) | Timestamptz(t) => Json::number(t.to_double())
    Bytes(b) => {
      let arr : Array[Json] = Array(capacity=b.length())
      for i = 0; i < b.length(); i = i + 1 {
        arr.push(Json::number(b[i].to_int().to_double()))
      }
      Json::object({ "bytes": Json::array(arr) })
    }
    Json(j) => j
    Array(xs) => Json::array(xs.map(oss_val_to_json))
  }
}

///|
fn oss_row_to_json(row : @Sql.Row) -> Json {
  let obj : Map[String, Json] = Map([])
  for pair in row.to_pairs() {
    obj[pair.0] = oss_val_to_json(pair.1)
  }
  Json::object(obj)
}

///|
fn oss_rows_to_json(rows : Array[@Sql.Row]) -> Json {
  Json::array(rows.map(oss_row_to_json))
}

///|
fn oss_values_to_json(rows : Array[Array[@Sql.SqlValue]]) -> Json {
  Json::array(rows.map(r => Json::array(r.map(oss_val_to_json))))
}

///|
fn[A] oss_unwrap(out : @Concurrent.Outcome[A, @Sql.SqlError]) -> A raise {
  match out {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("sql_sqlite oracle unexpected sql error: " + e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      fail("sql_sqlite oracle unexpected interrupt")
    Defect(d) => fail("sql_sqlite oracle unexpected defect: " + d.to_string())
  }
}

///|
fn oss_err_to_json(
  out : @Concurrent.Outcome[Array[@Sql.Row], @Sql.SqlError],
) -> Json {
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
fn oss_camel_to_snake(s : String) -> String {
  let out = StringBuilder()
  let mut first = true
  for c in s {
    if c >= 'A' && c <= 'Z' {
      if !first {
        out.write_char('_')
      }
      out.write_char((c.to_int() + 32).unsafe_to_char())
    } else {
      out.write_char(c)
    }
    first = false
  }
  out.to_string()
}

///|
fn oss_snake_to_camel(s : String) -> String {
  let out = StringBuilder()
  let mut upper = false
  for c in s {
    if c == '_' && out.is_empty() {
      out.write_char(c)
    } else if c == '_' {
      upper = true
    } else if upper && c >= 'a' && c <= 'z' {
      out.write_char((c.to_int() - 32).unsafe_to_char())
      upper = false
    } else {
      out.write_char(c)
      upper = false
    }
  }
  out.to_string()
}

///|
async fn oss_run_crud_basic() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, qty INTEGER NOT NULL)",
      )
      .execute(),
    ),
  )
  let ins1 = oss_unwrap(
    sql
    .unsafe_("INSERT INTO items (id, name, qty) VALUES (?, ?, ?)", params=[
      @Sql.SqlValue::Int(1L),
      @Sql.SqlValue::Text("apple"),
      @Sql.SqlValue::Int(10L),
    ])
    .raw(),
  )
  let ins2 = oss_unwrap(
    sql
    .unsafe_("INSERT INTO items (id, name, qty) VALUES (?, ?, ?)", params=[
      @Sql.SqlValue::Int(2L),
      @Sql.SqlValue::Text("banana"),
      @Sql.SqlValue::Int(20L),
    ])
    .raw(),
  )
  let all1 = oss_unwrap(
    sql.unsafe_("SELECT id, name, qty FROM items ORDER BY id").execute(),
  )
  let upd = oss_unwrap(
    sql
    .unsafe_("UPDATE items SET qty = ? WHERE id = ?", params=[
      @Sql.SqlValue::Int(25L),
      @Sql.SqlValue::Int(2L),
    ])
    .raw(),
  )
  let after_upd = oss_unwrap(
    sql
    .unsafe_("SELECT id, name, qty FROM items WHERE id = ?", params=[
      @Sql.SqlValue::Int(2L),
    ])
    .execute(),
  )
  let del = oss_unwrap(
    sql
    .unsafe_("DELETE FROM items WHERE id = ?", params=[@Sql.SqlValue::Int(1L)])
    .raw(),
  )
  let remaining = oss_unwrap(
    sql.unsafe_("SELECT id, name, qty FROM items ORDER BY id").execute(),
  )
  let empty = oss_unwrap(
    sql
    .unsafe_("SELECT id, name FROM items WHERE id = ?", params=[
      @Sql.SqlValue::Int(999L),
    ])
    .execute(),
  )
  Json::object({
    "ins1Changes": Json::number(ins1.rows_affected.to_double()),
    "ins2Changes": Json::number(ins2.rows_affected.to_double()),
    "all1": oss_rows_to_json(all1),
    "updChanges": Json::number(upd.rows_affected.to_double()),
    "afterUpd": oss_rows_to_json(after_upd),
    "delChanges": Json::number(del.rows_affected.to_double()),
    "remaining": oss_rows_to_json(remaining),
    "empty": oss_rows_to_json(empty),
  })
}

///|
async fn oss_run_crud_returning() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE notes (id INTEGER PRIMARY KEY AUTOINCREMENT, body TEXT NOT NULL)",
      )
      .execute(),
    ),
  )
  let r1 = oss_unwrap(
    sql
    .unsafe_("INSERT INTO notes (body) VALUES (?) RETURNING id, body", params=[
      @Sql.SqlValue::Text("first"),
    ])
    .execute(),
  )
  let r2 = oss_unwrap(
    sql
    .unsafe_("INSERT INTO notes (body) VALUES (?) RETURNING id, body", params=[
      @Sql.SqlValue::Text("second"),
    ])
    .execute(),
  )
  let r3 = oss_unwrap(
    sql
    .unsafe_("UPDATE notes SET body = ? WHERE id = ? RETURNING id, body", params=[
      @Sql.SqlValue::Text("updated"),
      @Sql.SqlValue::Int(1L),
    ])
    .execute(),
  )
  let r4 = oss_unwrap(
    sql
    .unsafe_("DELETE FROM notes WHERE id = ? RETURNING id, body", params=[
      @Sql.SqlValue::Int(2L),
    ])
    .execute(),
  )
  Json::object({
    "r1": oss_rows_to_json(r1),
    "r2": oss_rows_to_json(r2),
    "r3": oss_rows_to_json(r3),
    "r4": oss_rows_to_json(r4),
  })
}

///|
async fn oss_run_helpers() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE products (id INTEGER PRIMARY KEY, title TEXT NOT NULL, price INTEGER NOT NULL, tag TEXT)",
      )
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql
      .sql(["INSERT INTO products ", ""], [
        @Sql.insert([
          [
            ("id", @Sql.SqlValue::Int(1L)),
            ("title", @Sql.SqlValue::Text("pen")),
            ("price", @Sql.SqlValue::Int(100L)),
            ("tag", @Sql.SqlValue::Text("office")),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql
      .sql(["INSERT INTO products ", ""], [
        @Sql.insert([
          [
            ("id", @Sql.SqlValue::Int(2L)),
            ("title", @Sql.SqlValue::Text("book")),
            ("price", @Sql.SqlValue::Int(500L)),
            ("tag", @Sql.SqlValue::Text("read")),
          ],
          [
            ("id", @Sql.SqlValue::Int(3L)),
            ("title", @Sql.SqlValue::Text("lamp")),
            ("price", @Sql.SqlValue::Int(1200L)),
            ("tag", @Sql.SqlValue::Text("home")),
          ],
          [
            ("id", @Sql.SqlValue::Int(4L)),
            ("title", @Sql.SqlValue::Text("mug")),
            ("price", @Sql.SqlValue::Int(300L)),
            ("tag", @Sql.SqlValue::Text("home")),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql
      .sql(["UPDATE products SET ", " WHERE id = ", ""], [
        @Sql.update(
          [
            ("id", @Sql.SqlValue::Int(99L)),
            ("title", @Sql.SqlValue::Text("fountain pen")),
            ("price", @Sql.SqlValue::Int(250L)),
            ("tag", @Sql.SqlValue::Text("office")),
          ],
          omit=["id"],
        ),
        @Sql.SqlValue::Int(1L),
      ])
      .execute(),
    ),
  )
  let in_ids = oss_unwrap(
    sql
    .sql(["SELECT id, title, price FROM products WHERE ", " ORDER BY id"], [
      @Sql.in_column("id", [1L, 3L, 4L]),
    ])
    .execute(),
  )
  let in_tags = oss_unwrap(
    sql
    .sql(["SELECT id, title FROM products WHERE tag IN ", " ORDER BY id"], [
      @Sql.in_(["home", "read"]),
    ])
    .execute(),
  )
  let in_single = oss_unwrap(
    sql
    .sql(["SELECT id, title FROM products WHERE ", ""], [
      @Sql.in_column("id", [2L]),
    ])
    .execute(),
  )
  Json::object({
    "inIds": oss_rows_to_json(in_ids),
    "inTags": oss_rows_to_json(in_tags),
    "inSingle": oss_rows_to_json(in_single),
  })
}

///|
async fn oss_run_values_dup() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  ignore(
    oss_unwrap(sql.unsafe_("CREATE TABLE a (id INTEGER, label TEXT)").execute()),
  )
  ignore(
    oss_unwrap(sql.unsafe_("CREATE TABLE b (id INTEGER, label TEXT)").execute()),
  )
  ignore(
    oss_unwrap(
      sql.unsafe_("INSERT INTO a VALUES (1, 'left1'), (2, 'left2')").execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql
      .unsafe_("INSERT INTO b VALUES (10, 'right1'), (20, 'right2')")
      .execute(),
    ),
  )
  let dup_q = "SELECT a.id AS id, b.id AS id, a.label AS tag, b.label AS tag FROM a JOIN b ON b.id = a.id * 10 ORDER BY a.id"
  let vals = oss_unwrap(sql.unsafe_(dup_q).values())
  let objs = oss_unwrap(sql.unsafe_(dup_q).execute())
  let raw_sel = oss_unwrap(
    sql.unsafe_("SELECT id, label FROM a ORDER BY id").raw(),
  )
  let raw_dml = oss_unwrap(
    sql.unsafe_("UPDATE a SET label = 'changed' WHERE id = 1").raw(),
  )
  Json::object({
    "vals": oss_values_to_json(vals),
    "objs": oss_rows_to_json(objs),
    "rawSel": oss_rows_to_json(raw_sel.rows),
    "rawDmlChanges": Json::number(raw_dml.rows_affected.to_double()),
  })
}

///|
async fn oss_run_transforms() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory(
    transform_query_names=oss_camel_to_snake,
    transform_result_names=oss_snake_to_camel,
  )
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE user_profiles (user_id INTEGER PRIMARY KEY, first_name TEXT NOT NULL, last_name TEXT NOT NULL, is_active INTEGER NOT NULL)",
      )
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql
      .sql(["INSERT INTO user_profiles ", ""], [
        @Sql.insert([
          [
            ("userId", @Sql.SqlValue::Int(1L)),
            ("firstName", @Sql.SqlValue::Text("Ada")),
            ("lastName", @Sql.SqlValue::Text("Lovelace")),
            ("isActive", @Sql.SqlValue::Int(1L)),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql
      .sql(["INSERT INTO user_profiles ", ""], [
        @Sql.insert([
          [
            ("userId", @Sql.SqlValue::Int(2L)),
            ("firstName", @Sql.SqlValue::Text("Grace")),
            ("lastName", @Sql.SqlValue::Text("Hopper")),
            ("isActive", @Sql.SqlValue::Int(1L)),
          ],
          [
            ("userId", @Sql.SqlValue::Int(3L)),
            ("firstName", @Sql.SqlValue::Text("Alan")),
            ("lastName", @Sql.SqlValue::Text("Turing")),
            ("isActive", @Sql.SqlValue::Int(0L)),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql
      .sql(["UPDATE user_profiles SET ", " WHERE user_id = ", ""], [
        @Sql.update(
          [
            ("userId", @Sql.SqlValue::Int(99L)),
            ("firstName", @Sql.SqlValue::Text("Ada Augusta")),
            ("isActive", @Sql.SqlValue::Int(0L)),
          ],
          omit=["userId"],
        ),
        @Sql.SqlValue::Int(1L),
      ])
      .execute(),
    ),
  )
  let rows = oss_unwrap(
    sql
    .sql(
      [
        "SELECT user_id, first_name, last_name, is_active FROM user_profiles WHERE ",
        " ORDER BY user_id",
      ],
      [@Sql.in_column("userId", [1L, 2L, 3L])],
    )
    .execute(),
  )
  let plain = oss_unwrap(
    sql
    .without_transforms()
    .unsafe_(
      "SELECT user_id, first_name FROM user_profiles WHERE user_id = ?",
      params=[@Sql.SqlValue::Int(2L)],
    )
    .execute(),
  )
  Json::object({
    "rows": oss_rows_to_json(rows),
    "plain": oss_rows_to_json(plain),
  })
}

///|
async fn oss_run_tx_basic() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE ledger (id INTEGER PRIMARY KEY, amount INTEGER NOT NULL)",
      )
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql.with_transaction(async fn(tx) {
        let _ = tx.unsafe_("INSERT INTO ledger VALUES (1, 100)").execute()
        tx.unsafe_("INSERT INTO ledger VALUES (2, 200)").execute().map(_ => ())
      }),
    ),
  )
  let after_commit = oss_unwrap(
    sql.unsafe_("SELECT id, amount FROM ledger ORDER BY id").execute(),
  )
  let rb_out = sql.with_transaction(async fn(tx) {
    let _ = tx.unsafe_("INSERT INTO ledger VALUES (3, 300)").execute()
    (
      @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("abort-tx")) :
      @Concurrent.Outcome[Unit, @Sql.SqlError])
  })
  let rb_failed = match rb_out {
    Failure(_) | FailureWithCleanup(_, _) => true
    _ => false
  }
  let after_rollback = oss_unwrap(
    sql.unsafe_("SELECT id, amount FROM ledger ORDER BY id").execute(),
  )
  Json::object({
    "afterCommit": oss_rows_to_json(after_commit),
    "rbFailed": Json::boolean(rb_failed),
    "afterRollback": oss_rows_to_json(after_rollback),
  })
}

///|
async fn oss_run_tx_nested() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE events (id INTEGER PRIMARY KEY, name TEXT NOT NULL)",
      )
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql.with_transaction(async fn(tx) {
        let _ = tx
          .unsafe_("INSERT INTO events VALUES (1, 'outer-start')")
          .execute()
        let _ = tx.with_transaction(async fn(sp1) {
          sp1
          .unsafe_("INSERT INTO events VALUES (2, 'inner1-ok')")
          .execute()
          .map(_ => ())
        })
        let _ = tx.with_transaction(async fn(sp2) {
          let _ = sp2
            .unsafe_("INSERT INTO events VALUES (3, 'inner2-rb')")
            .execute()
          (
            @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("sp-fail")) :
            @Concurrent.Outcome[Unit, @Sql.SqlError])
        })
        let _ = tx.with_transaction(async fn(sp3) {
          let _ = sp3
            .unsafe_("INSERT INTO events VALUES (4, 'inner3-ok')")
            .execute()
          let _ = sp3.with_transaction(async fn(sp4) {
            let _ = sp4
              .unsafe_("INSERT INTO events VALUES (5, 'level3-rb')")
              .execute()
            (
              @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("sp3-fail")) :
              @Concurrent.Outcome[Unit, @Sql.SqlError])
          })
          @Concurrent.Outcome::Success(())
        })
        tx
        .unsafe_("INSERT INTO events VALUES (6, 'outer-end')")
        .execute()
        .map(_ => ())
      }),
    ),
  )
  let after_nested = oss_unwrap(
    sql.unsafe_("SELECT id, name FROM events ORDER BY id").execute(),
  )
  let _ = sql.with_transaction(async fn(tx) {
    let _ = tx.unsafe_("INSERT INTO events VALUES (10, 'outer-rb')").execute()
    let _ = tx.with_transaction(async fn(sp) {
      sp
      .unsafe_(
        "INSERT INTO events VALUES (11, 'inner-committed-then-outer-rb')",
      )
      .execute()
      .map(_ => ())
    })
    (
      @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("outer-abort")) :
      @Concurrent.Outcome[Unit, @Sql.SqlError])
  })
  let after_outer_rb = oss_unwrap(
    sql.unsafe_("SELECT id, name FROM events ORDER BY id").execute(),
  )
  Json::object({
    "afterNestedCommit": oss_rows_to_json(after_nested),
    "afterOuterRollback": oss_rows_to_json(after_outer_rb),
  })
}

///|
async fn oss_run_error(kind : String) -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let _ = sql.unsafe_("PRAGMA foreign_keys = ON").execute()
  ignore(
    oss_unwrap(
      sql.unsafe_("CREATE TABLE parents (id INTEGER PRIMARY KEY)").execute(),
    ),
  )
  ignore(oss_unwrap(sql.unsafe_("INSERT INTO parents VALUES (1)").execute()))
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE children (id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE, age INTEGER CHECK (age >= 0), parent_id INTEGER REFERENCES parents(id))",
      )
      .execute(),
    ),
  )
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "INSERT INTO children (id, email, age, parent_id) VALUES (1, 'a@b.com', 20, 1)",
      )
      .execute(),
    ),
  )
  let out = match kind {
    "unique" =>
      sql
      .unsafe_(
        "INSERT INTO children (id, email, age, parent_id) VALUES (2, 'a@b.com', 25, 1)",
      )
      .execute()
    "primary_key" =>
      sql
      .unsafe_(
        "INSERT INTO children (id, email, age, parent_id) VALUES (1, 'c@d.com', 25, 1)",
      )
      .execute()
    "not_null" =>
      sql
      .unsafe_(
        "INSERT INTO children (id, email, age, parent_id) VALUES (2, NULL, 25, 1)",
      )
      .execute()
    "check" =>
      sql
      .unsafe_(
        "INSERT INTO children (id, email, age, parent_id) VALUES (2, 'e@f.com', -5, 1)",
      )
      .execute()
    "foreign_key" =>
      sql
      .unsafe_(
        "INSERT INTO children (id, email, age, parent_id) VALUES (2, 'g@h.com', 30, 999)",
      )
      .execute()
    "syntax" => sql.unsafe_("SELEC FROM broken").execute()
    _ => sql.unsafe_("SELECT * FROM does_not_exist").execute()
  }
  oss_err_to_json(out)
}

///|
async fn oss_run_types() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  ignore(
    oss_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE types_t (id INTEGER PRIMARY KEY, i INTEGER, f REAL, t TEXT, b BLOB)",
      )
      .execute(),
    ),
  )
  let rows_in : Array[Array[@Sql.SqlValue]] = [
    [
      @Sql.SqlValue::Int(1L),
      @Sql.SqlValue::Int(0L),
      @Sql.SqlValue::Double(0.0),
      @Sql.SqlValue::Text(""),
      @Sql.SqlValue::Bytes(b""),
    ],
    [
      @Sql.SqlValue::Int(2L),
      @Sql.SqlValue::Int(-1L),
      @Sql.SqlValue::Double(-0.25),
      @Sql.SqlValue::Text("hello\nworld"),
      @Sql.SqlValue::Bytes(b"\x00\x01\x7f\x80\xff"),
    ],
    [
      @Sql.SqlValue::Int(3L),
      @Sql.SqlValue::Int(2147483647L),
      @Sql.SqlValue::Double(3.5),
      @Sql.SqlValue::Text("你好🚀 'quotes' \"double\""),
      @Sql.SqlValue::Bytes(b"\x0a\x14\x1e"),
    ],
    [
      @Sql.SqlValue::Int(4L),
      @Sql.SqlValue::Int(-2147483648L),
      @Sql.SqlValue::Double(123.75),
      @Sql.SqlValue::Null,
      @Sql.SqlValue::Null,
    ],
    [
      @Sql.SqlValue::Int(5L),
      @Sql.SqlValue::Int(9007199254740991L),
      @Sql.SqlValue::Null,
      @Sql.SqlValue::Text("max-safe"),
      @Sql.SqlValue::Bytes(b"\xff"),
    ],
    [
      @Sql.SqlValue::Int(6L),
      @Sql.SqlValue::Int(-9007199254740991L),
      @Sql.SqlValue::Double(-99.5),
      @Sql.SqlValue::Text("min-safe"),
      @Sql.SqlValue::Bytes(b"\x00"),
    ],
    [
      @Sql.SqlValue::Int(7L),
      @Sql.SqlValue::Null,
      @Sql.SqlValue::Null,
      @Sql.SqlValue::Null,
      @Sql.SqlValue::Null,
    ],
  ]
  for params in rows_in {
    ignore(
      oss_unwrap(
        sql
        .unsafe_(
          "INSERT INTO types_t (id, i, f, t, b) VALUES (?, ?, ?, ?, ?)",
          params~,
        )
        .execute(),
      ),
    )
  }
  let rows = oss_unwrap(
    sql.unsafe_("SELECT id, i, f, t, b FROM types_t ORDER BY id").execute(),
  )
  oss_rows_to_json(rows)
}

///|
async fn oss_run_migrator_ok() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let loader = @Sql.from_record([
    (
      "0001_create_widgets",
      async fn(tx) noraise {
        match
          tx
          .unsafe_(
            "CREATE TABLE widgets (id INTEGER PRIMARY KEY, name TEXT NOT NULL)",
          )
          .execute() {
          Success(_) =>
            tx
            .unsafe_("INSERT INTO widgets VALUES (1, 'gear')")
            .execute()
            .map(_ => ())
          Failure(e) => Failure(e)
          FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
      },
    ),
    (
      "0002_add_second_widget",
      async fn(tx) noraise {
        tx
        .unsafe_("INSERT INTO widgets VALUES (2, 'spring')")
        .execute()
        .map(_ => ())
      },
    ),
  ])
  let migrator = @Sql.Migrator::make()
  guard migrator.run(sql, loader~) is Success(first) else {
    fail("sql_sqlite oracle: first migrator run failed")
  }
  guard migrator.run(sql, loader~) is Success(second) else {
    fail("sql_sqlite oracle: second migrator run failed")
  }
  let mig_rows = oss_unwrap(
    sql
    .unsafe_(
      "SELECT migration_id, name FROM effect_sql_migrations ORDER BY migration_id",
    )
    .execute(),
  )
  let widgets = oss_unwrap(
    sql.unsafe_("SELECT id, name FROM widgets ORDER BY id").execute(),
  )
  Json::object({
    "first": Json::array(
      first.map(p => {
        Json::array([Json::number(p.0.to_double()), Json::string(p.1)])
      }),
    ),
    "second": Json::array(
      second.map(p => {
        Json::array([Json::number(p.0.to_double()), Json::string(p.1)])
      }),
    ),
    "migRows": oss_rows_to_json(mig_rows),
    "widgets": oss_rows_to_json(widgets),
  })
}

///|
async fn oss_run_migrator_fail() -> Json {
  let client = @SqlSqlite.SqliteClient::make_memory()
  defer (client.close() catch { _ => () })
  let sql = client.sql()
  let loader = @Sql.from_record([
    (
      "0001_ok",
      async fn(tx) noraise {
        match
          tx.unsafe_("CREATE TABLE things (id INTEGER PRIMARY KEY)").execute() {
          Success(_) =>
            tx.unsafe_("INSERT INTO things VALUES (1)").execute().map(_ => ())
          Failure(e) => Failure(e)
          FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
      },
    ),
    (
      "0002_boom",
      async fn(tx) noraise {
        tx.unsafe_("INSERT INTO things VALUES (1)").execute().map(_ => ())
      },
    ),
  ])
  let migrator = @Sql.Migrator::make()
  let failed = match migrator.run(sql, loader~, table="custom_migrations") {
    Failure(_) | FailureWithCleanup(_, _) => true
    _ => false
  }
  let mig_rows = oss_unwrap(
    sql
    .unsafe_(
      "SELECT migration_id, name FROM custom_migrations ORDER BY migration_id",
    )
    .execute(),
  )
  let table_check = oss_unwrap(
    sql
    .unsafe_(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'things'",
    )
    .execute(),
  )
  Json::object({
    "failed": Json::boolean(failed),
    "migRows": oss_rows_to_json(mig_rows),
    "tableExists": Json::boolean(table_check.length() > 0),
  })
}

///|
async test "oracle sql_sqlite: SqlSqlite matches live @effect/sql-sqlite-node 4.2.0" {
  let recorded : Map[String, Json] = Map([])
  recorded["crud_basic"] = oss_run_crud_basic()
  recorded["crud_returning"] = oss_run_crud_returning()
  recorded["helpers_insert_update_in"] = oss_run_helpers()
  recorded["values_duplicate_columns"] = oss_run_values_dup()
  recorded["transforms_camel_snake"] = oss_run_transforms()
  recorded["tx_commit_and_rollback"] = oss_run_tx_basic()
  recorded["tx_nested_savepoints"] = oss_run_tx_nested()
  for
    kind in [
      "unique", "primary_key", "not_null", "check", "foreign_key", "syntax", "missing_table",
    ] {
    recorded["error_mapping/" + kind] = oss_run_error(kind)
  }
  recorded["types_roundtrip"] = oss_run_types()
  recorded["migrator_run_and_idempotent"] = oss_run_migrator_ok()
  recorded["migrator_failure_rolls_back"] = oss_run_migrator_fail()
  for size in [0, 1, 2, 200] {
    recorded["prepared_reuse/" + size.to_string()] = oss_run_prepared_reuse(
      size,
    )
  }
  recorded["prepared_schema_change"] = oss_run_prepared_schema_change()
  recorded["prepared_error_reuse"] = oss_run_prepared_error_reuse()
  recorded["helpers_in_empty_null"] = oss_run_helpers_in_empty_null()
  recorded["helpers_multirow_insert_returning"] = oss_run_helpers_multirow_returning()
  recorded["helpers_update_values"] = oss_run_helpers_update_values()
  recorded["transforms_without"] = oss_run_transforms_without()
  recorded["transforms_result_only"] = oss_run_transforms_result_only()
  recorded["tx_sql_error_inside"] = oss_run_tx_sql_error_inside()
  recorded["tx_defect_inside"] = oss_run_tx_defect_inside()
  recorded["tx_nested_propagate"] = oss_run_tx_nested_propagate()
  recorded["tx_interrupt_inside"] = oss_run_tx_interrupt_inside()
  recorded["schema_introspection"] = oss_run_schema_introspection()
  recorded["types_params"] = oss_run_types_params()
  recorded["raw_metadata"] = oss_run_raw_metadata()
  recorded["migrator_ordering"] = oss_run_migrator_ordering()
  recorded["migrator_duplicates"] = oss_run_migrator_duplicates()
  recorded["migrator_incremental"] = oss_run_migrator_incremental()
  recorded["crud_upsert"] = oss_run_crud_upsert()
  recorded["query_aggregates"] = oss_run_query_aggregates()
  recorded["query_joins"] = oss_run_query_joins()
  recorded["schema_objects"] = oss_run_schema_objects()
  recorded["tx_manual_savepoint"] = oss_run_tx_manual_savepoint()
  recorded["tx_begin_modes"] = oss_run_tx_begin_modes()
  recorded["errors_variants"] = oss_run_errors_variants()
  recorded["types_misc"] = oss_run_types_misc()
  if @json.parse(oracle_sql_sqlite_fixture) is Object(root) &&
    root.get("cases") is Some(Array(cs)) {
    for c in cs {
      if c is Object(co) &&
        co.get("op") is Some(String(op)) &&
        co.get("in") is Some(inp) {
        match op {
          "w22_query" =>
            if inp is Object(io) && io.get("id") is Some(String(id)) {
              recorded["w22_query/" + id] = oss_run_w22_query(inp)
            }
          "w22_error" =>
            if inp is Object(io) && io.get("id") is Some(String(id)) {
              recorded["w22_error/" + id] = oss_run_w22_error(inp)
            }
          "w22_transform" =>
            if inp is Object(io) && io.get("kind") is Some(String(k)) {
              recorded["w22_transform/" + k] = oss_run_w22_transform(k)
            }
          "w22_tx" =>
            if inp is Object(io) && io.get("kind") is Some(String(k)) {
              recorded["w22_tx/" + k] = oss_run_w22_tx(k)
            }
          _ => ()
        }
      }
    }
  }
  oracle_check(
    "sql_sqlite",
    oracle_sql_sqlite_fixture,
    oracle_sql_sqlite_allowlist,
    (op, input) => {
      let key = match op {
        "prepared_reuse" =>
          match input {
            Object(o) =>
              match o.get("cacheSize") {
                Some(Number(n, ..)) =>
                  "prepared_reuse/" + n.to_int().to_string()
                _ => op
              }
            _ => op
          }
        "error_mapping" =>
          match input {
            Object(o) =>
              match o.get("kind") {
                Some(String(k)) => "error_mapping/" + k
                _ => op
              }
            _ => op
          }
        "w22_query" | "w22_error" =>
          match input {
            Object(o) =>
              match o.get("id") {
                Some(String(id)) => op + "/" + id
                _ => op
              }
            _ => op
          }
        "w22_transform" | "w22_tx" =>
          match input {
            Object(o) =>
              match o.get("kind") {
                Some(String(k)) => op + "/" + k
                _ => op
              }
            _ => op
          }
        _ => op
      }
      recorded.get(key).unwrap_or(Json::string("missing " + key))
    },
  )
}
