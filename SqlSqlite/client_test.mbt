///|
fn[A, E : Show] ok(o : @Concurrent.Outcome[A, E]) -> A raise {
  match o {
    Success(a) => a
    Failure(e) => fail("expected success, got failure: \{e}")
    _ => fail("expected success, got a non-success outcome")
  }
}

///|
fn open_memory() -> @SqlSqlite.SqliteClient raise {
  @SqlSqlite.SqliteClient::make_memory()
}

///|
async test "memory: CREATE, INSERT, SELECT, and parameter binding" {
  let client = open_memory()
  let sql = client.sql()
  assert_eq(sql.driver(), "sqlite")
  assert_eq(sql.dialect().name(), "sqlite")
  let _ = ok(
    sql
    .unsafe_(
      "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, qty INTEGER, ok INTEGER, note TEXT, blob BLOB, real REAL)",
    )
    .raw(),
  )
  let _ = ok(
    sql
    .unsafe_(
      "INSERT INTO items (id, name, qty, ok, note, blob, real) VALUES (?, ?, ?, ?, ?, ?, ?)",
      params=[
        Int(1L),
        Text("alpha"),
        Int(3L),
        Int(1L),
        Null,
        Bytes(Bytes::from_array([b'\x01', b'\x02'])),
        Double(1.5),
      ],
    )
    .raw(),
  )
  let rows = ok(
    sql
    .unsafe_(
      "SELECT id, name, qty, ok, note, blob, real FROM items WHERE name = ?",
      params=[Text("alpha")],
    )
    .execute(),
  )
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get("id"), Some(Int(1L)))
  assert_eq(rows[0].get("name"), Some(Text("alpha")))
  assert_eq(rows[0].get("qty"), Some(Int(3L)))
  assert_eq(rows[0].get("ok"), Some(Int(1L)))
  assert_eq(rows[0].get("note"), Some(Null))
  assert_eq(
    rows[0].get("blob"),
    Some(Bytes(Bytes::from_array([b'\x01', b'\x02']))),
  )
  assert_eq(rows[0].get("real"), Some(Double(1.5)))
  client.close()
}

///|
async test "memory: with_transaction commits and rolls back" {
  let client = open_memory()
  let sql = client.sql()
  let _ = ok(
    sql
    .unsafe_("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)")
    .raw(),
  )
  let _ = ok(
    sql.with_transaction(tx => {
      tx
      .unsafe_("INSERT INTO items (id, name) VALUES (?, ?)", params=[
        Int(1L),
        Text("alpha"),
      ])
      .raw()
      .map(_ => 0)
    }),
  )
  let rolled : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(tx => {
    let _ = ok(
      tx
      .unsafe_("INSERT INTO items (id, name) VALUES (?, ?)", params=[
        Int(2L),
        Text("beta"),
      ])
      .raw(),
    )
    Failure(@Sql.SqlError::unknown("abort tx", operation="test"))
  })
  match rolled {
    Failure(e) => assert_eq(e.message(), "abort tx")
    _ => fail("expected rollback failure")
  }
  let rows = ok(sql.unsafe_("SELECT id, name FROM items ORDER BY id").execute())
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get("name"), Some(Text("alpha")))
  assert_false(sql.in_transaction())
  client.close()
}

///|
async test "memory: nested savepoint rolls back only the inner work" {
  let client = open_memory()
  let sql = client.sql()
  let _ = ok(
    sql
    .unsafe_("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)")
    .raw(),
  )
  let _ = ok(
    sql.with_transaction(tx => {
      let _ = ok(
        tx
        .unsafe_("INSERT INTO items (id, name) VALUES (?, ?)", params=[
          Int(1L),
          Text("keep"),
        ])
        .raw(),
      )
      let inner : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx.with_transaction(sp => {
          let _ = ok(
            sp
            .unsafe_("INSERT INTO items (id, name) VALUES (?, ?)", params=[
              Int(2L),
              Text("drop"),
            ])
            .raw(),
          )
          Failure(@Sql.SqlError::unknown("inner abort", operation="test"))
        },
      )
      match inner {
        Failure(_) => Success(0)
        _ =>
          Failure(
            @Sql.SqlError::unknown("expected inner failure", operation="test"),
          )
      }
    }),
  )
  let rows = ok(sql.unsafe_("SELECT name FROM items ORDER BY id").execute())
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get("name"), Some(Text("keep")))
  client.close()
}

///|
async test "memory: unique constraint is classified" {
  let client = open_memory()
  let sql = client.sql()
  let _ = ok(
    sql
    .unsafe_("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT UNIQUE)")
    .raw(),
  )
  let _ = ok(sql.unsafe_("INSERT INTO items (id, name) VALUES (1, 'a')").raw())
  match sql.unsafe_("INSERT INTO items (id, name) VALUES (2, 'a')").raw() {
    Failure(e) => assert_eq(e.reason().tag(), "UniqueViolation")
    _ => fail("expected unique violation")
  }
  client.close()
}

///|
async test "memory: layer_memory provides SqliteClient and SqlClient" {
  let layer = @SqlSqlite.SqliteClient::layer_memory()
  let scope = @Async.AsyncScope::new()
  let ctx = match layer.build_scoped(scope) {
    ExitSuccess(ctx) => ctx
    ExitFailure(cause) => fail("layer: \{cause}")
  }
  guard ctx.get(@Sql.SqlClient::tag()) is Some(sql) &&
    ctx.get(@SqlSqlite.SqliteClient::tag()) is Some(client) else {
    fail("missing services")
  }
  assert_eq(client.config().filename, ":memory:")
  let _ = ok(sql.unsafe_("CREATE TABLE t (id INTEGER PRIMARY KEY)").raw())
  let _ = ok(sql.unsafe_("INSERT INTO t (id) VALUES (7)").raw())
  let values = ok(sql.unsafe_("SELECT id FROM t").values())
  assert_eq(values, [[Int(7L)]])
  ignore(scope.close_sequential(Succeeded, 2000))
  match sql.unsafe_("SELECT 1").execute() {
    Failure(_) => ()
    _ => fail("expected failure after close")
  }
}

///|
async test "memory: layer_config loads the filename and opens the client" {
  let layer = @SqlSqlite.SqliteClient::layer_config(
    @SqlSqlite.SqliteConfig::config(
      filename=@Config.Config::string("SQLITE_FILENAME"),
    ),
    config_provider=@Config.ConfigProvider::from_map({
      "SQLITE_FILENAME": ":memory:",
    }),
  )
  let scope = @Async.AsyncScope::new()
  let ctx = match layer.build_scoped(scope) {
    ExitSuccess(ctx) => ctx
    ExitFailure(cause) => fail("layer_config: \{cause}")
  }
  guard ctx.get(@Sql.SqlClient::tag()) is Some(sql) else {
    fail("missing SqlClient")
  }
  let rows = ok(sql.unsafe_("SELECT 1 AS one").execute())
  assert_eq(rows[0].get("one"), Some(Int(1L)))
  ignore(scope.close_sequential(Succeeded, 2000))
}

///|
async test "memory: compiled identifier uses the sqlite dialect" {
  let client = open_memory()
  let sql = client.sql()
  let _ = ok(
    sql.unsafe_("CREATE TABLE users (user_id INTEGER PRIMARY KEY)").raw(),
  )
  let _ = ok(sql.unsafe_("INSERT INTO users (user_id) VALUES (7)").raw())
  let rows = ok(
    sql.sql(["SELECT * FROM ", ""], [@Sql.identifier("users")]).execute(),
  )
  assert_eq(rows[0].get("user_id"), Some(Int(7L)))
  client.close()
}

///|
test "engine_name is one of the supported backends" {
  let name = @SqlSqlite.engine_name()
  assert_true(
    name == "native" || name == "wasm" || name == "js",
    msg="unexpected engine " + name,
  )
  assert_true(@SqlSqlite.engine_version_string().length() > 0)
}

///|
async test "memory: INSERT RETURNING reports rows_affected, and SELECT keeps the last DML count" {
  let client = open_memory()
  let sql = client.sql()
  let _ = ok(
    sql
    .unsafe_("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)")
    .raw(),
  )
  let inserted = ok(
    sql
    .unsafe_("INSERT INTO items (id, name) VALUES (1, 'alpha') RETURNING id")
    .raw(),
  )
  assert_eq(inserted.rows.length(), 1)
  assert_eq(inserted.rows[0].get("id"), Some(Int(1L)))
  assert_eq(inserted.rows_affected, 1L)
  let selected = ok(sql.unsafe_("SELECT name FROM items").raw())
  assert_eq(selected.rows.length(), 1)
  assert_eq(selected.rows_affected, 1L)
  let updated = ok(
    sql.unsafe_("UPDATE items SET name = 'beta' WHERE id = 1").raw(),
  )
  assert_eq(updated.rows_affected, 1L)
  client.close()
}

///|
async test "memory: engine stays in a transaction after ROLLBACK TO SAVEPOINT" {
  let client = open_memory()
  let sql = client.sql()
  let _ = ok(
    sql
    .unsafe_("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)")
    .raw(),
  )
  let _ = ok(
    sql.with_transaction(tx => {
      let _ = ok(
        tx.unsafe_("INSERT INTO items (id, name) VALUES (1, 'keep')").raw(),
      )
      let inner : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx.with_transaction(sp => {
          let _ = ok(
            sp.unsafe_("INSERT INTO items (id, name) VALUES (2, 'drop')").raw(),
          )
          Failure(@Sql.SqlError::unknown("inner abort", operation="test"))
        },
      )
      match inner {
        Failure(_) => ()
        _ => fail("expected inner failure")
      }
      // After ROLLBACK TO SAVEPOINT the outer transaction must still be open
      // so this INSERT is rolled back if the outer callback fails.
      let _ = ok(
        tx.unsafe_("INSERT INTO items (id, name) VALUES (3, 'also-keep')").raw(),
      )
      Success(0)
    }),
  )
  let rows = ok(sql.unsafe_("SELECT name FROM items ORDER BY id").execute())
  assert_eq(rows.length(), 2)
  assert_eq(rows[0].get("name"), Some(Text("keep")))
  assert_eq(rows[1].get("name"), Some(Text("also-keep")))
  assert_false(sql.in_transaction())
  client.close()
}

///|
async test "memory: with_transaction handles ON CONFLICT ROLLBACK cleanly without cleanup failure" {
  let client = open_memory()
  let sql = client.sql()
  let _ = ok(
    sql
    .unsafe_("CREATE TABLE u (id INTEGER PRIMARY KEY ON CONFLICT ROLLBACK)")
    .raw(),
  )
  let _ = ok(sql.unsafe_("INSERT INTO u (id) VALUES (1)").raw())

  // SQLite auto-rolls back the transaction on conflict; sqlite_rollback must
  // detect that no transaction is active and return a clean Failure (not
  // FailureWithCleanup from a failing ROLLBACK).
  let out : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(tx => {
    match tx.unsafe_("INSERT INTO u (id) VALUES (1)").raw() {
      Success(_) => Success(())
      Failure(e) => Failure(e)
      FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
      Defect(d) => Defect(d)
    }
  })
  match out {
    Failure(_) => ()
    other =>
      fail(
        "expected clean Failure after ON CONFLICT ROLLBACK, got: " +
        @debug.to_string(other),
      )
  }

  // Connection remains usable for a subsequent transaction.
  let _ = ok(
    sql.with_transaction(tx => {
      let _ = ok(tx.unsafe_("INSERT INTO u (id) VALUES (2)").raw())
      Success(())
    }),
  )
  let rows = ok(sql.unsafe_("SELECT id FROM u ORDER BY id").execute())
  assert_eq(rows.length(), 2)
  assert_false(sql.in_transaction())
  client.close()
}

///|
async test "memory: comment-prefixed SQL updates command tag" {
  let client = open_memory()
  let sql = client.sql()
  let _ = ok(sql.unsafe_("CREATE TABLE c (id INTEGER PRIMARY KEY)").raw())
  let sel = ok(sql.unsafe_("-- leading line comment\nSELECT 1 AS v").raw())
  assert_eq(sel.command, "SELECT")
  let ins = ok(
    sql.unsafe_("/* block */ /* two */ INSERT INTO c (id) VALUES (1)").raw(),
  )
  assert_eq(ins.command, "INSERT")
  client.close()
}

///|
async test "memory: single-statement prepare rejects trailing statements on all targets" {
  let client = open_memory()
  let sql = client.sql()
  match sql.unsafe_("SELECT 1; SELECT 2").raw() {
    Failure(_) => ()
    _ => fail("expected multi-statement SQL to be rejected")
  }
  let ok_comment = ok(sql.unsafe_("SELECT 1 AS v; -- trailing comment").raw())
  assert_eq(ok_comment.rows.length(), 1)
  client.close()
}
