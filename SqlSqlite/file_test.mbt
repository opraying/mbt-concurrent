///|
fn[A, E : Show] file_ok(o : @Concurrent.Outcome[A, E]) -> A raise {
  match o {
    Success(a) => a
    Failure(e) => fail("expected success, got failure: \{e}")
    _ => fail("expected success, got a non-success outcome")
  }
}

///|
let file_seq : Ref[Int32] = { val: 0, }

///|
fn temp_db_path() -> String {
  file_seq.val = file_seq.val + 1
  "/tmp/mbt-sql-sqlite-wave13-" +
  @SqlSqlite.engine_name() +
  "-" +
  file_seq.val.to_string() +
  ".sqlite"
}

///|
async test "file: persist across close and reopen" {
  let path = temp_db_path()
  let first = @SqlSqlite.SqliteClient::make(@SqlSqlite.SqliteConfig::make(path))
  let sql = first.sql()
  let _ = file_ok(sql.unsafe_("DROP TABLE IF EXISTS items").raw())
  let _ = file_ok(
    sql
    .unsafe_("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)")
    .raw(),
  )
  let _ = file_ok(
    sql
    .unsafe_("INSERT INTO items (id, name) VALUES (?, ?)", params=[
      Int(1L),
      Text("persisted"),
    ])
    .raw(),
  )
  first.close()
  let second = @SqlSqlite.SqliteClient::make(
    @SqlSqlite.SqliteConfig::make(path),
  )
  let rows = file_ok(second.sql().unsafe_("SELECT name FROM items").execute())
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get("name"), Some(Text("persisted")))
  second.close()
}

///|
async test "file: backup copies the database" {
  let src = temp_db_path()
  let dest = temp_db_path()
  let client = @SqlSqlite.SqliteClient::make(
    @SqlSqlite.SqliteConfig::make(src, disable_wal=true),
  )
  let _ = file_ok(client.sql().unsafe_("DROP TABLE IF EXISTS items").raw())
  let _ = file_ok(
    client
    .sql()
    .unsafe_("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)")
    .raw(),
  )
  let _ = file_ok(
    client
    .sql()
    .unsafe_("INSERT INTO items (id, name) VALUES (1, 'copied')")
    .raw(),
  )
  let meta = file_ok(client.backup(dest))
  assert_true(meta.remaining_pages == 0L)
  client.close()
  let copy = @SqlSqlite.SqliteClient::make(
    @SqlSqlite.SqliteConfig::make(dest, read_only=true),
  )
  let rows = file_ok(copy.sql().unsafe_("SELECT name FROM items").execute())
  assert_eq(rows[0].get("name"), Some(Text("copied")))
  copy.close()
}
