///|
fn[A, E : Show] acq_ok(o : @Concurrent.Outcome[A, E]) -> A raise {
  match o {
    Success(a) => a
    Failure(e) => fail("expected success, got failure: \{e}")
    _ => fail("expected success, got a non-success outcome")
  }
}

///|
async test "make_sqlite_acquirers leases the same connection and serializes access" {
  let in_tx : Ref[Bool] = { val: false, }
  let log : Array[String] = []
  let conn = @Sql.SqlConnection::make(
    execute=(sql, params, prepared) => {
      ignore(params)
      ignore(prepared)
      log.push(sql)
      if sql.has_prefix("BEGIN") {
        in_tx.val = true
      }
      if sql == "COMMIT" || sql == "ROLLBACK" {
        in_tx.val = false
      }
      Success(@Sql.SqlResult::empty(command="OK"))
    },
    is_open=() => true,
  )
  let acq = @Sql.SqlClient::make_sqlite_acquirers(connection=conn, is_transaction=_ => {
    in_tx.val
  })
  let compiler = @Sql.Compiler::sqlite()
  let sql = @Sql.SqlClient::make(
    acquirer=acq.acquirer,
    transaction_acquirer=acq.transaction_acquirer,
    compiler~,
    driver="sqlite",
    begin="BEGIN IMMEDIATE",
    on_commit_failure=acq.on_commit_failure,
    release_savepoint=name => "RELEASE SAVEPOINT " + name,
    is_transaction?=acq.is_transaction,
  )
  assert_eq(acq_ok(sql.unsafe_("SELECT 1").execute()).length(), 0)
  let v = acq_ok(
    sql.with_transaction(tx => {
      tx.unsafe_("INSERT INTO t VALUES (1)").execute().map(_ => 7)
    }),
  )
  assert_eq(v, 7)
  assert_eq(log, [
    "SELECT 1", "BEGIN IMMEDIATE", "INSERT INTO t VALUES (1)", "COMMIT",
  ])
  assert_false(in_tx.val)
}

///|
async test "make_sqlite_acquirers rolls back a failed transaction and swallows inactive ROLLBACK" {
  let log : Array[String] = []
  let conn = @Sql.SqlConnection::make(
    execute=(sql, params, prepared) => {
      ignore(params)
      ignore(prepared)
      log.push(sql)
      if sql == "ROLLBACK" {
        return Failure(
          @Sql.SqlError::unknown(
            "cannot rollback - no transaction is active",
            operation="execute",
          ),
        )
      }
      Success(@Sql.SqlResult::empty(command="OK"))
    },
    is_open=() => true,
  )
  let acq = @Sql.SqlClient::make_sqlite_acquirers(connection=conn)
  match (acq.on_commit_failure)(conn) {
    Success(_) => ()
    other => fail("expected inactive ROLLBACK to succeed, got \{other}")
  }
  assert_eq(log, ["ROLLBACK"])
}
