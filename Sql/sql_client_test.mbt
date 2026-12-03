///|
fn[A, E : Show] ok(o : @Concurrent.Outcome[A, E]) -> A raise {
  match o {
    Success(a) => a
    Failure(e) => fail("expected success, got failure: \{e}")
    _ => fail("expected success, got a non-success outcome")
  }
}

///|
fn log_of(driver : @Sql.RecordingDriver) -> Array[String] {
  driver.statements().map(s => s.to_string())
}

///|
async test "Statement runs compiled SQL with bound parameters on a leased connection" {
  let driver = @Sql.RecordingDriver::new(handler=st => {
    if st.sql.has_prefix("SELECT") {
      {
        command: "SELECT",
        rows_affected: 1L,
        columns: [{ name: "user_id", type_id: 23, }],
        rows: @Sql.rows_of(["user_id"], [[Int(7)]]),
      }
    } else {
      @Sql.SqlResult::empty()
    }
  })
  let sql = driver.client()
  let rows = ok(
    sql
    .sql(["SELECT * FROM ", " WHERE name = ", ""], [
      @Sql.identifier("users"),
      "o'brien; DROP TABLE users",
    ])
    .execute(),
  )
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get("user_id"), Some(Int(7)))
  assert_eq(log_of(driver), [
    "#1 SELECT * FROM \"users\" WHERE name = $1 [\"o'brien; DROP TABLE users\"]",
  ])
  assert_eq(driver.leased(), 0)
  // values / raw / unprepared variants
  let values = ok(sql.unsafe_("SELECT 1").values())
  assert_eq(values, [[Int(7)]])
  let raw = ok(sql.unsafe_("SELECT 1").raw())
  assert_eq(raw.command, "SELECT")
  let _ = ok(sql.unsafe_("SET x = 1").unprepared())
  assert_eq(driver.statements()[3].prepared, false)
}

///|
async test "transform_rows renames columns; without_transforms skips it" {
  let driver = @Sql.RecordingDriver::new(handler=_ => {
    command: "SELECT",
    rows_affected: 1L,
    columns: [],
    rows: @Sql.rows_of(["user_id", "meta"], [[Int(1), Json({ "inner_key": 1 })]]),
  })
  let camel = (s : String) => {
    s.replace_all(old="_k", new="K").replace_all(old="_i", new="I")
  }
  let t = @Sql.default_transforms(camel)
  let sql = driver.client(transform_rows=rows => t.array(rows))
  let rows = ok(sql.unsafe_("SELECT").execute())
  assert_eq(rows[0].columns(), ["userId", "meta"])
  assert_eq(rows[0].get("meta"), Some(Json({ "innerKey": 1 })))
  let plain = ok(sql.unsafe_("SELECT").without_transform())
  assert_eq(plain[0].columns(), ["user_id", "meta"])
  let plain2 = ok(sql.without_transforms().unsafe_("SELECT").execute())
  assert_eq(plain2[0].columns(), ["user_id", "meta"])
}

///|
async test "with_transaction commits on success and rolls back on failure" {
  let driver = @Sql.RecordingDriver::new()
  let sql = driver.client()
  let v = ok(
    sql.with_transaction(tx => {
      assert_true(tx.in_transaction())
      let _ = ok(tx.unsafe_("INSERT 1").execute())
      Success(42)
    }),
  )
  assert_eq(v, 42)
  let failed : @Concurrent.Outcome[Int32, @Sql.SqlError] = sql.with_transaction(tx => {
      let _ = ok(tx.unsafe_("INSERT 2").execute())
      Failure(@Sql.SqlError::unknown("boom"))
    },
  )
  assert_true(failed is Failure(_))
  assert_eq(log_of(driver), [
    "#1 (unprepared) BEGIN", "#1 INSERT 1", "#1 (unprepared) COMMIT", "#1 (unprepared) BEGIN",
    "#1 INSERT 2", "#1 (unprepared) ROLLBACK",
  ])
  assert_eq(driver.leased(), 0)
}

///|
async test "nested with_transaction uses savepoints and keeps the outer transaction" {
  let driver = @Sql.RecordingDriver::new()
  let sql = driver.client(release_savepoint=name => "RELEASE SAVEPOINT " + name)
  let _ = ok(
    sql.with_transaction(tx => {
      let _ = ok(tx.unsafe_("A").execute())
      let inner : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx.with_transaction(tx2 => {
          let _ = ok(tx2.unsafe_("B").execute())
          Failure(@Sql.SqlError::unknown("inner failed"))
        },
      )
      assert_true(inner is Failure(_))
      let _ = ok(
        tx.with_transaction(tx2 => {
          tx2.with_transaction(tx3 => tx3.unsafe_("C").execute().map(_ => ()))
        }),
      )
      Success(())
    }),
  )
  assert_eq(log_of(driver), [
    "#1 (unprepared) BEGIN", "#1 A", "#1 (unprepared) SAVEPOINT effect_sql_1", "#1 B",
    "#1 (unprepared) ROLLBACK TO SAVEPOINT effect_sql_1", "#1 (unprepared) RELEASE SAVEPOINT effect_sql_1",
    "#1 (unprepared) SAVEPOINT effect_sql_1", "#1 (unprepared) SAVEPOINT effect_sql_2",
    "#1 C", "#1 (unprepared) RELEASE SAVEPOINT effect_sql_2", "#1 (unprepared) RELEASE SAVEPOINT effect_sql_1",
    "#1 (unprepared) COMMIT",
  ])
}

///|
async test "a transaction-bound client fails once its transaction has ended" {
  let driver = @Sql.RecordingDriver::new()
  let sql = driver.client()
  let leaked : Ref[@Sql.SqlClient?] = { val: None, }
  let _ = ok(
    sql.with_transaction(tx => {
      leaked.val = Some(tx)
      Success(())
    }),
  )
  guard leaked.val is Some(tx) else { fail("no tx") }
  assert_false(tx.in_transaction())
  match tx.unsafe_("SELECT 1").execute() {
    Failure(e) =>
      inspect(
        e.message(),
        content="SqlClient: the transaction has already ended",
      )
    _ => fail("expected failure")
  }
  assert_true(tx.after_commit(() => ()) is Defect(_))
}

///|
async test "after_commit runs after COMMIT, moves up from released savepoints, drops on rollback" {
  let driver = @Sql.RecordingDriver::new()
  let sql = driver.client()
  let events : Array[String] = []
  let _ = ok(
    sql.with_transaction(tx => {
      let _ = ok(tx.after_commit(() => events.push("outer")))
      let _ = ok(
        tx.with_transaction(tx2 => tx2.after_commit(() => events.push("kept"))),
      )
      let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx.with_transaction(tx2 => {
        let _ = ok(tx2.after_commit(() => events.push("dropped")))
        Failure(@Sql.SqlError::unknown("x"))
      })
      events.push("body done")
      Success(())
    }),
  )
  assert_eq(events, ["body done", "outer", "kept"])
  // Rolled-back outer transaction runs nothing.
  events.clear()
  let _ : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(tx => {
    let _ = ok(tx.after_commit(() => events.push("never")))
    Failure(@Sql.SqlError::unknown("x"))
  })
  assert_eq(events, [])
  // Outside a transaction the callback runs at once.
  let _ = ok(sql.after_commit(() => events.push("now")))
  assert_eq(events, ["now"])
}

///|
async test "a failing COMMIT fails the transaction and runs no after-commit callback" {
  let driver = @Sql.RecordingDriver::new(handler=st => {
    if st.sql == "COMMIT" {
      raise @Sql.SqlError::make(
        SerializationError(
          @Sql.SqlErrorInfo::make(message="could not serialize", code="40001"),
        ),
      )
    }
    @Sql.SqlResult::empty()
  })
  let sql = driver.client()
  let ran : Ref[Bool] = { val: false, }
  let res = sql.with_transaction(tx => {
    let _ = ok(tx.after_commit(() => ran.val = true))
    Success(1)
  })
  match res {
    Failure(e) => {
      assert_true(e.is_retryable())
      inspect(e.reason().tag(), content="SerializationError")
    }
    _ => fail("expected failure")
  }
  assert_false(ran.val)
}

///|
async test "an interrupted transaction body rolls back" {
  let driver = @Sql.RecordingDriver::new()
  let sql = driver.client()
  let started = @Async.Latch::new()
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      let _ = sql.with_transaction(tx => {
        let _ = ok(tx.unsafe_("WORK").execute())
        ignore(started.open())
        @async.sleep(1_000_000)
        Success(())
      })
    })
    ignore(started.wait())
    task.cancel()
  })
  assert_eq(driver.sql_log(), ["BEGIN", "WORK", "ROLLBACK"])
  assert_eq(driver.leased(), 0)
}

///|
async test "a broken connection is not rolled back" {
  let driver = @Sql.RecordingDriver::new()
  let sql = driver.client()
  let res : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(tx => {
    driver.break_connection(1)
    tx.unsafe_("X").execute().map(_ => ())
  })
  assert_true(res is Failure(_))
  assert_eq(driver.sql_log(), ["BEGIN", "X"])
}

///|
async test "batch runs statements in order on one connection" {
  let driver = @Sql.RecordingDriver::new(reuse_connections=false)
  let sql = driver.client()
  let results = ok(
    sql.batch([
      sql.sql(["INSERT INTO t VALUES (", ")"], [1]),
      sql.sql(["INSERT INTO t VALUES (", ")"], [2]),
    ]),
  )
  assert_eq(results.length(), 2)
  assert_eq(log_of(driver), [
    "#1 INSERT INTO t VALUES ($1) [1]", "#1 INSERT INTO t VALUES ($1) [2]",
  ])
  assert_eq(ok(sql.batch([])).length(), 0)
}

///|
async test "stream leases a connection for the stream and emits rows" {
  let driver = @Sql.RecordingDriver::new(handler=_ => {
    command: "SELECT",
    rows_affected: 3L,
    columns: [],
    rows: @Sql.rows_of(["n"], [[Int(1)], [Int(2)], [Int(3)]]),
  })
  let sql = driver.client()
  let rows = ok(sql.unsafe_("SELECT n").stream().run_collect())
  assert_eq(rows.map(r => r.get("n")), [
    Some(Int(1)),
    Some(Int(2)),
    Some(Int(3)),
  ])
  assert_eq(driver.leased(), 0)
  // Inside a transaction the stream uses the transaction's connection.
  let _ = ok(
    sql.with_transaction(tx => {
      let streamed = ok(tx.unsafe_("SELECT n").stream().run_collect())
      assert_eq(streamed.length(), 3)
      Success(())
    }),
  )
  assert_eq(driver.statements().map(s => s.connection), [1, 1, 1, 1])
}

///|
async test "reserve pins a connection until its scope closes" {
  let driver = @Sql.RecordingDriver::new()
  let sql = driver.client()
  let scope = @Async.AsyncScope::new()
  let conn = ok(sql.reserve(scope))
  assert_eq(driver.leased(), 1)
  let _ = ok(conn.execute("SELECT 1", []))
  let _ = scope.close_sequential(Succeeded, 1000)
  assert_eq(driver.leased(), 0)
}

///|
test "on_dialect picks the client's dialect" {
  let pg = @Sql.RecordingDriver::new().client()
  let lite = @Sql.RecordingDriver::new(dialect=Sqlite).client()
  let pick = (c : @Sql.SqlClient) => {
    c.on_dialect(
      sqlite=() => "s",
      pg=() => "p",
      mysql=() => "m",
      mssql=() => "ms",
      clickhouse=() => "c",
    )
  }
  assert_eq(pick(pg), "p")
  assert_eq(pick(lite), "s")
  assert_eq(lite.on_dialect_or_else(or_else=() => 0, pg=() => 1), 0)
  assert_eq(pg.on_dialect_or_else(or_else=() => 0, pg=() => 1), 1)
  assert_eq(lite.dialect().name(), "sqlite")
}

///|
async test "SqlClient::layer provides the client under SqlClient::tag" {
  let driver = @Sql.RecordingDriver::new()
  let scope = @Async.AsyncScope::new()
  let layer : @Layer.Layer[@Sql.SqlError] = @Sql.SqlClient::layer(
    driver.client(),
  )
  match layer.build_scoped(scope) {
    ExitSuccess(ctx) => {
      guard ctx.get(@Sql.SqlClient::tag()) is Some(sql) else {
        fail("no SqlClient")
      }
      let _ = ok(sql.unsafe_("SELECT 1").execute())
      assert_eq(driver.sql_log(), ["SELECT 1"])
    }
    ExitFailure(_) => fail("layer failed")
  }
  ignore(scope.close_sequential(Succeeded, 1000))
  assert_eq(@Sql.SqlClient::tag().name(), "effect/sql/SqlClient")
}
