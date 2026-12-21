/// - **Overlay**: ffi-wasm — moonrun `moonbitlang/sqlite` host-import bindings.

///|
priv struct EngineDb {
  handle : UInt64
  open : Ref[Bool]
  in_tx : Ref[Bool]
}

///|
priv struct EngineStmt {
  db : EngineDb
  handle : UInt64
}

///|
fn sqlite3_null_handle() -> UInt64 = "moonbitlang/sqlite" "sqlite3_null_handle"

///|
#unsafe_skip_stub_check
#borrow(filename, database)
fn sqlite3_open_v2_import(
  filename : Bytes,
  filename_length : Int32,
  database : Ref[UInt64],
  flags : Int32,
  vfs : UInt64,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_open_v2"

///|
fn sqlite3_errmsg16_length_import(database : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_errmsg16_length"

///|
#unsafe_skip_stub_check
#borrow(output)
fn sqlite3_errmsg16_import(
  database : UInt64,
  output : String,
  capacity : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_errmsg16"

///|
fn sqlite3_errcode_import(database : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_errcode"

///|
fn sqlite3_extended_errcode_import(database : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_extended_errcode"

///|
fn sqlite3_changes64_import(database : UInt64) -> Int64 = "moonbitlang/sqlite" "sqlite3_changes64"

///|
fn sqlite3_close_import(database : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_close"

///|
#unsafe_skip_stub_check
#borrow(sql, statement, tail)
fn sqlite3_prepare16_v2_import(
  database : UInt64,
  sql : String,
  sql_offset : Int32,
  sql_length : Int32,
  statement : Ref[UInt64],
  tail : Ref[Int32],
) -> Int32 = "moonbitlang/sqlite" "sqlite3_prepare16_v2"

///|
fn sqlite3_bind_null_import(statement : UInt64, index : Int32) -> Int32 = "moonbitlang/sqlite" "sqlite3_bind_null"

///|
fn sqlite3_bind_int64_import(
  statement : UInt64,
  index : Int32,
  value : Int64,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_bind_int64"

///|
fn sqlite3_bind_double_import(
  statement : UInt64,
  index : Int32,
  value : Double,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_bind_double"

///|
#unsafe_skip_stub_check
#borrow(value)
fn sqlite3_bind_text16_import(
  statement : UInt64,
  index : Int32,
  value : String,
  value_offset : Int32,
  value_length : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_bind_text16"

///|
#unsafe_skip_stub_check
#borrow(value)
fn sqlite3_bind_blob_import(
  statement : UInt64,
  index : Int32,
  value : Bytes,
  value_offset : Int32,
  value_length : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_bind_blob"

///|
fn sqlite3_step_import(statement : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_step"

///|
fn sqlite3_reset_import(statement : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_reset"

///|
fn sqlite3_clear_bindings_import(statement : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_clear_bindings"

///|
fn sqlite3_finalize_import(statement : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_finalize"

///|
fn sqlite3_column_count_import(statement : UInt64) -> Int32 = "moonbitlang/sqlite" "sqlite3_column_count"

///|
fn sqlite3_column_name16_length_import(
  statement : UInt64,
  column : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_column_name16_length"

///|
#unsafe_skip_stub_check
#borrow(output)
fn sqlite3_column_name16_import(
  statement : UInt64,
  column : Int32,
  output : String,
  capacity : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_column_name16"

///|
fn sqlite3_column_type_import(statement : UInt64, column : Int32) -> Int32 = "moonbitlang/sqlite" "sqlite3_column_type"

///|
fn sqlite3_column_int64_import(statement : UInt64, column : Int32) -> Int64 = "moonbitlang/sqlite" "sqlite3_column_int64"

///|
fn sqlite3_column_double_import(statement : UInt64, column : Int32) -> Double = "moonbitlang/sqlite" "sqlite3_column_double"

///|
fn sqlite3_column_text16_length_import(
  statement : UInt64,
  column : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_column_text16_length"

///|
#unsafe_skip_stub_check
#borrow(output)
fn sqlite3_column_text16_import(
  statement : UInt64,
  column : Int32,
  output : String,
  capacity : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_column_text16"

///|
fn sqlite3_column_blob_length_import(
  statement : UInt64,
  column : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_column_blob_length"

///|
#unsafe_skip_stub_check
#borrow(output)
fn sqlite3_column_blob_import(
  statement : UInt64,
  column : Int32,
  output : Bytes,
  capacity : Int32,
) -> Int32 = "moonbitlang/sqlite" "sqlite3_column_blob"

///|
fn wasm_copy_string(length : Int32, copy : (String, Int32) -> Int32) -> String {
  if length <= 0 {
    return ""
  }
  let output = String::make(length, '\u0000')
  let copied = copy(output, output.length())
  if copied != length {
    abort("SqlSqlite: wasm string length changed while being copied")
  }
  output
}

///|
fn engine_errmsg(db : EngineDb) -> String {
  let length = sqlite3_errmsg16_length_import(db.handle)
  wasm_copy_string(length, (output, cap) => {
    sqlite3_errmsg16_import(db.handle, output, cap)
  })
}

///|
fn engine_target() -> String {
  "wasm"
}

///|
fn engine_version() -> String {
  "moonrun-host"
}

///|
fn engine_error_of(db : EngineDb, fallback : Int32) -> EngineError {
  let code = sqlite3_errcode_import(db.handle)
  let extended = sqlite3_extended_errcode_import(db.handle)
  EngineError::make(
    code=if code != 0 { code } else { fallback },
    extended=if extended != 0 { extended } else { fallback },
    message=engine_errmsg(db),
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
  let bytes = c_string(filename)
  let null_handle = sqlite3_null_handle()
  let handle : Ref[UInt64] = { val: null_handle, }
  let rc = sqlite3_open_v2_import(
    bytes,
    bytes.length() - 1,
    handle,
    flags,
    null_handle,
  )
  let db : EngineDb = {
    handle: handle.val,
    open: { val: true, },
    in_tx: { val: false, },
  }
  if rc != SQLITE_OK || handle.val == sqlite3_null_handle() {
    let err = if handle.val == sqlite3_null_handle() {
      EngineError::make(code=rc, extended=rc, message="failed to open database")
    } else {
      engine_error_of(db, rc)
    }
    if handle.val != sqlite3_null_handle() {
      ignore(sqlite3_close_import(handle.val))
    }
    return Err(err)
  }
  Ok(db)
}

///|
fn engine_close(db : EngineDb) -> Result[Unit, EngineError] {
  if !db.open.val {
    return Ok(())
  }
  let rc = sqlite3_close_import(db.handle)
  if rc == SQLITE_OK {
    db.open.val = false
    db.in_tx.val = false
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
fn engine_probe_in_transaction(db : EngineDb) -> Bool {
  let statement : Ref[UInt64] = { val: sqlite3_null_handle(), }
  let tail : Ref[Int32] = { val: -1, }
  let begin_sql = "BEGIN"
  let prep_rc = sqlite3_prepare16_v2_import(
    db.handle,
    begin_sql,
    0,
    begin_sql.length(),
    statement,
    tail,
  )
  if prep_rc != SQLITE_OK || statement.val == sqlite3_null_handle() {
    return db.in_tx.val
  }
  let step_rc = sqlite3_step_import(statement.val)
  ignore(sqlite3_finalize_import(statement.val))
  if step_rc == SQLITE_DONE {
    let rb_stmt : Ref[UInt64] = { val: sqlite3_null_handle(), }
    let rb_tail : Ref[Int32] = { val: -1, }
    let rb_sql = "ROLLBACK"
    let rb_prep = sqlite3_prepare16_v2_import(
      db.handle,
      rb_sql,
      0,
      rb_sql.length(),
      rb_stmt,
      rb_tail,
    )
    if rb_prep == SQLITE_OK && rb_stmt.val != sqlite3_null_handle() {
      ignore(sqlite3_step_import(rb_stmt.val))
      ignore(sqlite3_finalize_import(rb_stmt.val))
    }
    db.in_tx.val = false
    false
  } else {
    let err = engine_error_of(db, step_rc)
    if err.message.contains("within a transaction") {
      db.in_tx.val = true
      true
    } else {
      db.in_tx.val
    }
  }
}

///|
fn engine_is_transaction(db : EngineDb) -> Bool {
  if !db.open.val {
    return false
  }
  engine_probe_in_transaction(db)
}

///|
fn engine_note_sql(db : EngineDb, sql : String) -> Unit {
  let tag = command_tag(sql)
  if tag == "BEGIN" || tag == "SAVEPOINT" {
    db.in_tx.val = true
  } else if sql_closes_transaction(sql) {
    db.in_tx.val = false
  }
}

///|
fn engine_changes(db : EngineDb) -> Int64 {
  sqlite3_changes64_import(db.handle)
}

///|
fn engine_last_insert_rowid(db : EngineDb) -> Int64 {
  ignore(db)
  0L
}

///|
fn engine_prepare(
  db : EngineDb,
  sql : String,
) -> Result[(EngineStmt, Int32), EngineError] {
  let statement : Ref[UInt64] = { val: sqlite3_null_handle(), }
  let tail : Ref[Int32] = { val: -1, }
  let rc = sqlite3_prepare16_v2_import(
    db.handle,
    sql,
    0,
    sql.length(),
    statement,
    tail,
  )
  if rc != SQLITE_OK || statement.val == sqlite3_null_handle() {
    return Err(engine_error_of(db, rc))
  }
  let off = if rc == SQLITE_OK { tail.val } else { -1 }
  Ok(({ db, handle: statement.val, }, off))
}

///|
fn engine_finalize(stmt : EngineStmt) -> Unit {
  ignore(sqlite3_finalize_import(stmt.handle))
}

///|
fn engine_reset(stmt : EngineStmt) -> Result[Unit, EngineError] {
  let rc = sqlite3_reset_import(stmt.handle)
  if rc == SQLITE_OK {
    ignore(sqlite3_clear_bindings_import(stmt.handle))
    Ok(())
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_step(stmt : EngineStmt) -> Result[Int32, EngineError] {
  let rc = sqlite3_step_import(stmt.handle)
  if rc == SQLITE_ROW || rc == SQLITE_DONE {
    Ok(rc)
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn check_bind(stmt : EngineStmt, rc : Int32) -> Result[Unit, EngineError] {
  if rc == SQLITE_OK {
    Ok(())
  } else {
    Err(engine_error_of(stmt.db, rc))
  }
}

///|
fn engine_bind_null(
  stmt : EngineStmt,
  idx : Int32,
) -> Result[Unit, EngineError] {
  check_bind(stmt, sqlite3_bind_null_import(stmt.handle, idx))
}

///|
fn engine_bind_int64(
  stmt : EngineStmt,
  idx : Int32,
  value : Int64,
) -> Result[Unit, EngineError] {
  check_bind(stmt, sqlite3_bind_int64_import(stmt.handle, idx, value))
}

///|
fn engine_bind_double(
  stmt : EngineStmt,
  idx : Int32,
  value : Double,
) -> Result[Unit, EngineError] {
  check_bind(stmt, sqlite3_bind_double_import(stmt.handle, idx, value))
}

///|
fn engine_bind_text(
  stmt : EngineStmt,
  idx : Int32,
  value : String,
) -> Result[Unit, EngineError] {
  check_bind(
    stmt,
    sqlite3_bind_text16_import(stmt.handle, idx, value, 0, value.length()),
  )
}

///|
fn engine_bind_blob(
  stmt : EngineStmt,
  idx : Int32,
  value : Bytes,
) -> Result[Unit, EngineError] {
  check_bind(
    stmt,
    sqlite3_bind_blob_import(stmt.handle, idx, value, 0, value.length()),
  )
}

///|
fn engine_column_count(stmt : EngineStmt) -> Int32 {
  sqlite3_column_count_import(stmt.handle)
}

///|
fn engine_column_name(stmt : EngineStmt, idx : Int32) -> String {
  let length = sqlite3_column_name16_length_import(stmt.handle, idx)
  if length < 0 {
    return ""
  }
  wasm_copy_string(length, (output, cap) => {
    sqlite3_column_name16_import(stmt.handle, idx, output, cap)
  })
}

///|
fn engine_column_value(
  stmt : EngineStmt,
  idx : Int32,
) -> Result[@Sql.SqlValue, EngineError] {
  match sqlite3_column_type_import(stmt.handle, idx) {
    1 => Ok(@Sql.SqlValue::Int(sqlite3_column_int64_import(stmt.handle, idx)))
    2 =>
      Ok(@Sql.SqlValue::Double(sqlite3_column_double_import(stmt.handle, idx)))
    3 => {
      let length = sqlite3_column_text16_length_import(stmt.handle, idx)
      if length < 0 {
        return Ok(@Sql.SqlValue::Text(""))
      }
      let text = wasm_copy_string(length, (output, cap) => {
        sqlite3_column_text16_import(stmt.handle, idx, output, cap)
      })
      Ok(@Sql.SqlValue::Text(text))
    }
    4 => {
      let length = sqlite3_column_blob_length_import(stmt.handle, idx)
      if length <= 0 {
        return Ok(@Sql.SqlValue::Bytes(Bytes::from_array([])))
      }
      let output = Bytes::from_array(Array::make(length, b'\x00'))
      let copied = sqlite3_column_blob_import(stmt.handle, idx, output, length)
      if copied != length {
        abort("SqlSqlite: wasm blob length changed while being copied")
      }
      Ok(@Sql.SqlValue::Bytes(output))
    }
    _ => Ok(@Sql.SqlValue::Null)
  }
}
