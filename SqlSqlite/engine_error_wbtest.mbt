///|
test "transaction tags distinguish ROLLBACK TO SAVEPOINT from a full ROLLBACK" {
  assert_eq(command_tag("BEGIN IMMEDIATE"), "BEGIN")
  assert_eq(command_tag("  commit"), "COMMIT")
  assert_eq(is_rollback_to_savepoint("ROLLBACK TO SAVEPOINT sp"), true)
  assert_eq(is_rollback_to_savepoint("ROLLBACK TRANSACTION TO sp"), true)
  assert_eq(is_rollback_to_savepoint(" rollback  to  x"), true)
  assert_eq(is_rollback_to_savepoint("ROLLBACK"), false)
  assert_eq(is_rollback_to_savepoint("ROLLBACK TRANSACTION"), false)
  assert_eq(sql_closes_transaction("COMMIT"), true)
  assert_eq(sql_closes_transaction("END"), true)
  assert_eq(sql_closes_transaction("ROLLBACK"), true)
  assert_eq(sql_closes_transaction("ROLLBACK TO SAVEPOINT sp"), false)
  assert_eq(sql_closes_transaction("BEGIN"), false)
}
