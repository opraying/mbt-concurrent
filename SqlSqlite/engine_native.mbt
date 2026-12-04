/// - **Overlay**: ffi-native — Vendored SQLite 3.49.1 amalgamation bindings.

///|
#external
priv type SqliteHandle

///|
#external
priv type StmtHandle

///|
priv struct EngineDb {
  handle : SqliteHandle
  open : Ref[Bool]
}

///|
priv struct EngineStmt {
  db : EngineDb
  handle : StmtHandle
}

///|
#borrow(p)
extern "c" fn c_is_null(p : SqliteHandle) -> Bool = "mbt_sqlite_is_null"

///|
#borrow(path, rescode)
extern "c" fn c_open(
  path : Bytes,
  flags : Int32,
  rescode : Ref[Int32],
) -> SqliteHandle = "mbt_sqlite_open"

///|
#borrow(db)
extern "c" fn c_close(db : SqliteHandle) -> Int32 = "mbt_sqlite_close"

///|
#borrow(db)
extern "c" fn c_errmsg(db : SqliteHandle) -> String = "mbt_sqlite_errmsg"

///|
#borrow(db)
extern "c" fn c_errcode(db : SqliteHandle) -> Int32 = "mbt_sqlite_errcode"

///|
#borrow(db)
extern "c" fn c_extended_errcode(db : SqliteHandle) -> Int32 = "mbt_sqlite_extended_errcode"

///|
#borrow(db)
extern "c" fn c_get_autocommit(db : SqliteHandle) -> Int32 = "mbt_sqlite_get_autocommit"

///|
#borrow(db)
extern "c" fn c_changes64(db : SqliteHandle) -> Int64 = "mbt_sqlite_changes64"

///|
#borrow(db)
extern "c" fn c_last_insert_rowid(db : SqliteHandle) -> Int64 = "mbt_sqlite_last_insert_rowid"

///|
extern "c" fn c_libversion() -> String = "mbt_sqlite_libversion"

///|
#borrow(db, sql, tail, rescode)
extern "c" fn c_prepare16(
  db : SqliteHandle,
  sql : String,
  sql_offset : Int32,
  sql_length : Int32,
  tail : Ref[Int32],
  rescode : Ref[Int32],
) -> StmtHandle = "mbt_sqlite_prepare16"

///|
#borrow(stmt)
extern "c" fn c_stmt_is_null(stmt : StmtHandle) -> Bool = "mbt_sqlite_stmt_is_null"

///|
#borrow(stmt)
extern "c" fn c_step(stmt : StmtHandle) -> Int32 = "mbt_sqlite_step"

///|
#borrow(stmt)
extern "c" fn c_reset(stmt : StmtHandle) -> Int32 = "mbt_sqlite_reset"

///|
#borrow(stmt)
extern "c" fn c_clear_bindings(stmt : StmtHandle) -> Int32 = "mbt_sqlite_clear_bindings"

///|
#borrow(stmt)
extern "c" fn c_finalize(stmt : StmtHandle) -> Int32 = "mbt_sqlite_finalize"

///|
#borrow(stmt)
extern "c" fn c_bind_null(stmt : StmtHandle, idx : Int32) -> Int32 = "mbt_sqlite_bind_null"

///|
#borrow(stmt)
extern "c" fn c_bind_int64(
  stmt : StmtHandle,
  idx : Int32,
  value : Int64,
) -> Int32 = "mbt_sqlite_bind_int64"

///|
#borrow(stmt)
extern "c" fn c_bind_double(
  stmt : StmtHandle,
  idx : Int32,
  value : Double,
) -> Int32 = "mbt_sqlite_bind_double"

///|
#borrow(stmt, text)
extern "c" fn c_bind_text(
  stmt : StmtHandle,
  idx : Int32,
  text : String,
  text_offset : Int32,
  text_length : Int32,
) -> Int32 = "mbt_sqlite_bind_text"

///|
#borrow(stmt, blob)
extern "c" fn c_bind_blob(
  stmt : StmtHandle,
  idx : Int32,
  blob : Bytes,
  blob_offset : Int32,
  blob_length : Int32,
) -> Int32 = "mbt_sqlite_bind_blob"

///|
#borrow(stmt)
extern "c" fn c_column_count(stmt : StmtHandle) -> Int32 = "mbt_sqlite_column_count"

///|
#borrow(stmt, available)
extern "c" fn c_column_name(
  stmt : StmtHandle,
  idx : Int32,
  available : Ref[Int32],
) -> String = "mbt_sqlite_column_name"

///|
#borrow(stmt)
extern "c" fn c_column_type(stmt : StmtHandle, idx : Int32) -> Int32 = "mbt_sqlite_column_type"

///|
#borrow(stmt)
extern "c" fn c_column_int64(stmt : StmtHandle, idx : Int32) -> Int64 = "mbt_sqlite_column_int64"

///|
#borrow(stmt)
extern "c" fn c_column_double(stmt : StmtHandle, idx : Int32) -> Double = "mbt_sqlite_column_double"

///|
#borrow(db, stmt, rescode)
extern "c" fn c_column_text(
  db : SqliteHandle,
  stmt : StmtHandle,
  idx : Int32,
  rescode : Ref[Int32],
) -> String = "mbt_sqlite_column_text"

///|
#borrow(db, stmt, rescode)
extern "c" fn c_column_blob(
  db : SqliteHandle,
  stmt : StmtHandle,
  idx : Int32,
  rescode : Ref[Int32],
) -> Bytes = "mbt_sqlite_column_blob"

///|
fn engine_target() -> String {
  "native"
}

///|
fn engine_version() -> String {
  c_libversion()
}

///|
fn engine_error_of(db : EngineDb, fallback : Int32) -> EngineError {
  let extended = c_extended_errcode(db.handle)
  let code = c_errcode(db.handle)
  EngineError::make(
    code=if code != 0 { code } else { fallback },
    extended=if extended != 0 { extended } else { fallback },
    message=c_errmsg(db.handle),
  )
}

///|
fn engine_open(
  filename : String,
  read_only : Bool,
) -> Result[EngineDb, EngineError] {
  let flags = if read_only {
    SQLITE_OPEN_READONLY
  } else {
    SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
  }
  let rescode : Ref[Int32] = { val: SQLITE_OK, }
  let handle = c_open(c_string(filename), flags, rescode)
  if rescode.val != SQLITE_OK || c_is_null(handle) {
    let message = if c_is_null(handle) {
      if rescode.val == SQLITE_OK {
        "failed to allocate a database handle"
      } else {
        "failed to open database"
      }
    } else {
      c_errmsg(handle)
    }
    if !c_is_null(handle) {
      ignore(c_close(handle))
    }
    return Err(
      EngineError::make(code=rescode.val, extended=rescode.val, message~),
    )
  }
  Ok({ handle, open: { val: true, }, })
}

///|
fn engine_close(db : EngineDb) -> Result[Unit, EngineError] {
  if !db.open.val {
    return Ok(())
  }
  let rc = c_close(db.handle)
  if rc == SQLITE_OK {
    db.open.val = false
    Ok(())
  } else {
    Err(engine_error_of(db, rc))
  }
}

///|
fn engine_is_open(db : EngineDb) -> Bool {
  db.open.val
}

///|
fn engine_is_transaction(db : EngineDb) -> Bool {
  db.open.val && c_get_autocommit(db.handle) == 0
}

///|
fn engine_note_sql(db : EngineDb, sql : String) -> Unit {
  ignore(db)
  // Autocommit is authoritative on this backend; still classify the
  // statement so the shared ROLLBACK TO helper stays in the native build.
  ignore(sql_closes_transaction(sql))
}

///|
fn engine_changes(db : EngineDb) -> Int64 {
  c_changes64(db.handle)
}

///|
fn engine_last_insert_rowid(db : EngineDb) -> Int64 {
  c_last_insert_rowid(db.handle)
}

///|
fn engine_prepare(
  db : EngineDb,
  sql : String,
) -> Result[(EngineStmt, Int32), EngineError] {
  let tail : Ref[Int32] = { val: -1, }
  let rescode : Ref[Int32] = { val: SQLITE_OK, }
  let handle = c_prepare16(db.handle, sql, 0, sql.length(), tail, rescode)
  if rescode.val != SQLITE_OK || c_stmt_is_null(handle) {
    return Err(engine_error_of(db, rescode.val))
  }
  Ok(({ db, handle, }, tail.val))
}

///|
fn engine_finalize(stmt : EngineStmt) -> Unit {
  ignore(c_finalize(stmt.handle))
}

///|
fn engine_reset(stmt : EngineStmt) -> Result[Unit, EngineError] {
  let rc = c_reset(stmt.handle)
  if rc == SQLITE_OK {
    ignore(c_clear_bindings(stmt.handle))
    Ok(())
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_step(stmt : EngineStmt) -> Result[Int32, EngineError] {
  let rc = c_step(stmt.handle)
  if rc == SQLITE_ROW || rc == SQLITE_DONE {
    Ok(rc)
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_bind_null(
  stmt : EngineStmt,
  idx : Int32,
) -> Result[Unit, EngineError] {
  let rc = c_bind_null(stmt.handle, idx)
  if rc == SQLITE_OK {
    Ok(())
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_bind_int64(
  stmt : EngineStmt,
  idx : Int32,
  value : Int64,
) -> Result[Unit, EngineError] {
  let rc = c_bind_int64(stmt.handle, idx, value)
  if rc == SQLITE_OK {
    Ok(())
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_bind_double(
  stmt : EngineStmt,
  idx : Int32,
  value : Double,
) -> Result[Unit, EngineError] {
  let rc = c_bind_double(stmt.handle, idx, value)
  if rc == SQLITE_OK {
    Ok(())
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_bind_text(
  stmt : EngineStmt,
  idx : Int32,
  value : String,
) -> Result[Unit, EngineError] {
  let rc = c_bind_text(stmt.handle, idx, value, 0, value.length())
  if rc == SQLITE_OK {
    Ok(())
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_bind_blob(
  stmt : EngineStmt,
  idx : Int32,
  value : Bytes,
) -> Result[Unit, EngineError] {
  let rc = c_bind_blob(stmt.handle, idx, value, 0, value.length())
  if rc == SQLITE_OK {
    Ok(())
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_column_count(stmt : EngineStmt) -> Int32 {
  c_column_count(stmt.handle)
}

///|
fn engine_column_name(stmt : EngineStmt, idx : Int32) -> String {
  let available : Ref[Int32] = { val: 0, }
  let name = c_column_name(stmt.handle, idx, available)
  if available.val == 0 {
    ""
  } else {
    name
  }
}

///|
fn engine_column_value(
  stmt : EngineStmt,
  idx : Int32,
) -> Result[@Sql.SqlValue, EngineError] {
  match c_column_type(stmt.handle, idx) {
    1 => Ok(@Sql.Int(c_column_int64(stmt.handle, idx)))
    2 => Ok(@Sql.Double(c_column_double(stmt.handle, idx)))
    3 => {
      let rescode : Ref[Int32] = { val: SQLITE_OK, }
      let text = c_column_text(stmt.db.handle, stmt.handle, idx, rescode)
      if rescode.val != SQLITE_OK {
        return Err(engine_error_of(stmt.db, rescode.val))
      }
      Ok(@Sql.Text(text))
    }
    4 => {
      let rescode : Ref[Int32] = { val: SQLITE_OK, }
      let blob = c_column_blob(stmt.db.handle, stmt.handle, idx, rescode)
      if rescode.val != SQLITE_OK {
        return Err(engine_error_of(stmt.db, rescode.val))
      }
      Ok(@Sql.Bytes(blob))
    }
    _ => Ok(@Sql.Null)
  }
}
