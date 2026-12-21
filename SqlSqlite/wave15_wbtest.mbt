///|
test "engine_is_transaction tracks top-level SAVEPOINT, auto-rollback, and comments" {
  let db = match engine_open(":memory:", false) {
    Ok(d) => d
    Err(e) => fail(e.message)
  }
  assert_false(engine_is_transaction(db))
  assert_true(
    engine_run(
      db,
      "CREATE TABLE u (id INTEGER PRIMARY KEY ON CONFLICT ROLLBACK)",
      [],
    )
    is Ok(_),
  )
  assert_true(engine_run(db, "INSERT INTO u (id) VALUES (1)", []) is Ok(_))

  // Top-level SAVEPOINT starts a transaction; RELEASE closes it.
  assert_true(engine_run(db, "SAVEPOINT top_sp", []) is Ok(_))
  assert_true(engine_is_transaction(db))
  assert_true(engine_run(db, "RELEASE SAVEPOINT top_sp", []) is Ok(_))
  assert_false(engine_is_transaction(db))

  // Auto-rollback on conflict inside explicit BEGIN must leave engine_is_transaction false.
  assert_true(engine_run(db, "BEGIN", []) is Ok(_))
  assert_true(engine_is_transaction(db))
  assert_true(engine_run(db, "INSERT INTO u (id) VALUES (1)", []) is Err(_))
  assert_false(engine_is_transaction(db))

  // Comment-prefixed BEGIN / ROLLBACK TO SAVEPOINT / COMMIT.
  assert_true(engine_run(db, "/* start */ BEGIN", []) is Ok(_))
  assert_true(engine_is_transaction(db))
  assert_true(engine_run(db, "SAVEPOINT sp1", []) is Ok(_))
  assert_true(
    engine_run(
      db,
      "/* rollback */ ROLLBACK /* mid */ TO /* mid2 */ SAVEPOINT sp1",
      [],
    )
    is Ok(_),
  )
  assert_true(engine_is_transaction(db))
  assert_true(engine_run(db, "/* done */ COMMIT", []) is Ok(_))
  assert_false(engine_is_transaction(db))

  // Keyword scanner skips leading comments.
  assert_eq(command_tag("-- line comment\nSELECT 1"), "SELECT")
  assert_eq(
    command_tag("/* block */ /* two */ INSERT INTO u VALUES (2)"),
    "INSERT",
  )
  assert_true(is_rollback_to_savepoint("/* c */ ROLLBACK /* c2 */ TO sp"))
  assert_true(engine_close(db) is Ok(_))
}
