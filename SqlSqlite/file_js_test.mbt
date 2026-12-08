///|
/// File-backed tests for the js engine. `@Platform.FileSystem::live()` is
/// unsupported on js, so cleanup and existence checks use `node:fs`.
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
  @async.now().to_string() +
  "-" +
  file_seq.val.to_string() +
  ".sqlite"
}

///|
extern "js" fn js_test_unlink(path : String) -> Unit =
  #| (path) => {
  #|   try {
  #|     const fs = process.getBuiltinModule("node:fs");
  #|     fs.unlinkSync(path);
  #|   } catch (_) {}
  #| }

///|
extern "js" fn js_test_exists(path : String) -> Bool =
  #| (path) => {
  #|   try {
  #|     const fs = process.getBuiltinModule("node:fs");
  #|     return fs.existsSync(path);
  #|   } catch (_) {
  #|     return false;
  #|   }
  #| }

///|
fn remove_temp_db(path : String) -> Unit {
  js_test_unlink(path)
  js_test_unlink(path + "-wal")
  js_test_unlink(path + "-shm")
  js_test_unlink(path + "-journal")
}

///|
fn temp_db_exists(path : String) -> Bool {
  js_test_exists(path)
}

///|
async test "file: persist across close and reopen" {
  let path = temp_db_path()
  defer remove_temp_db(path)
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
  remove_temp_db(path)
  assert_false(temp_db_exists(path), msg="temp db was not removed: " + path)
}

///|
async test "file: backup copies the database" {
  let src = temp_db_path()
  let dest = temp_db_path()
  defer remove_temp_db(src)
  defer remove_temp_db(dest)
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
  remove_temp_db(src)
  remove_temp_db(dest)
  assert_false(temp_db_exists(src), msg="src temp db was not removed: " + src)
  assert_false(
    temp_db_exists(dest),
    msg="dest temp db was not removed: " + dest,
  )
}
