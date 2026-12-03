///|
async test "Sql 4.2.0: SqlClient rejects writes and nested transactions after database ends a transaction (890703f2)" {
  let in_tx = Ref(false)
  let log : Array[String] = []
  let conn = @Sql.SqlConnection::make(execute=(sql, _params, _prepared) => {
    log.push(sql)
    if sql == "BEGIN" {
      in_tx.val = true
      Success(@Sql.SqlResult::empty())
    } else if sql == "COMMIT" || sql == "ROLLBACK" {
      in_tx.val = false
      Success(@Sql.SqlResult::empty())
    } else if sql.contains("OR ROLLBACK") {
      // Simulate SQLite rolling back the active transaction on conflict
      in_tx.val = false
      Failure(@Sql.SqlError::unknown("constraint conflict"))
    } else {
      Success(@Sql.SqlResult::empty())
    }
  })
  let client = @Sql.SqlClient::make(
    acquirer=_scope => Success(conn),
    compiler=@Sql.Compiler::sqlite(),
    driver="sqlite",
    is_transaction=_c => in_tx.val,
  )
  let out = client.with_transaction(async fn(tx) {
    // 1. Trigger implicit database rollback and ignore the conflict error
    ignore(tx.unsafe_("INSERT OR ROLLBACK INTO items VALUES (1)").execute())
    assert_false(tx.in_transaction())
    // 2. Nested transaction must NOT issue SAVEPOINT (which in SQLite starts a new tx)
    let nested = tx.with_transaction(async fn(inner) {
      inner.unsafe_("INSERT INTO items VALUES (2)").execute().map(_ => ())
    })
    assert_true(
      nested is Failure(e) &&
      e.message().contains("the transaction has already ended"),
    )
    // 3. Subsequent write on the outer tx client must also fail cleanly
    tx.unsafe_("INSERT INTO items VALUES (2)").execute().map(_ => ())
  })
  assert_true(
    out is Failure(e) &&
    e.message().contains("the transaction has already ended"),
  )
  // Neither SAVEPOINT nor INSERT INTO items VALUES (2) nor redundant ROLLBACK ran
  assert_eq(log, ["BEGIN", "INSERT OR ROLLBACK INTO items VALUES (1)"])
}
