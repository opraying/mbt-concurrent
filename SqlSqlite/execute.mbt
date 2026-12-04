/// - **Overlay**: raii-sync — Bind `@Sql.SqlValue` parameters, step a prepared statement, and collect a `@Sql.SqlResult`.

///|
priv struct PrepareCache {
  entries : Array[(String, EngineStmt)]
  capacity : Int32
}

///|
fn PrepareCache::new(capacity : Int32) -> PrepareCache {
  { entries: [], capacity: if capacity < 0 { 0 } else { capacity }, }
}

///|
fn PrepareCache::clear(self : PrepareCache) -> Unit {
  for e in self.entries {
    engine_finalize(e.1)
  }
  self.entries.clear()
}

///|
fn PrepareCache::take(self : PrepareCache, sql : String) -> EngineStmt? {
  let mut i = 0
  while i < self.entries.length() {
    if self.entries[i].0 == sql {
      let stmt = self.entries[i].1
      ignore(self.entries.remove(i))
      return Some(stmt)
    }
    i += 1
  }
  None
}

///|
fn PrepareCache::put(
  self : PrepareCache,
  sql : String,
  stmt : EngineStmt,
) -> Unit {
  if self.capacity <= 0 {
    engine_finalize(stmt)
    return
  }
  while self.entries.length() >= self.capacity {
    let old = self.entries.remove(0)
    engine_finalize(old.1)
  }
  self.entries.push((sql, stmt))
}

///|
fn multiple_statement_error() -> EngineError {
  EngineError::make(
    code=21,
    extended=21,
    message="SqlSqlite: multiple SQL statements in one prepare",
  )
}

///|
fn bind_value(
  stmt : EngineStmt,
  idx : Int32,
  value : @Sql.SqlValue,
) -> Result[Unit, EngineError] {
  match value {
    Null => engine_bind_null(stmt, idx)
    Bool(b) => engine_bind_int64(stmt, idx, if b { 1L } else { 0L })
    Int(n) => engine_bind_int64(stmt, idx, n)
    Double(d) => engine_bind_double(stmt, idx, d)
    Bytes(b) => engine_bind_blob(stmt, idx, b)
    Text(s) | Numeric(s) | Uuid(s) => engine_bind_text(stmt, idx, s)
    Json(j) => engine_bind_text(stmt, idx, j.stringify())
    Date(d) => engine_bind_text(stmt, idx, @Sql.format_date(d))
    Time(t) => engine_bind_text(stmt, idx, @Sql.format_time(t))
    Timestamp(t) => engine_bind_text(stmt, idx, @Sql.format_timestamp(t, false))
    Timestamptz(t) =>
      engine_bind_text(stmt, idx, @Sql.format_timestamp(t, true))
    Array(xs) =>
      engine_bind_text(
        stmt,
        idx,
        Json::array(xs.map(v => v.to_json())).stringify(),
      )
  }
}

///|
fn bind_all(
  stmt : EngineStmt,
  params : ArrayView[@Sql.SqlValue],
) -> Result[Unit, EngineError] {
  let mut i = 0
  while i < params.length() {
    match bind_value(stmt, i + 1, params[i]) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    i += 1
  }
  Ok(())
}

///|
fn collect_result(
  db : EngineDb,
  stmt : EngineStmt,
  sql : String,
) -> Result[@Sql.SqlResult, EngineError] {
  let rows : Array[@Sql.Row] = []
  let names : Array[String] = []
  let mut got_names = false
  while true {
    match engine_step(stmt) {
      Err(e) => return Err(e)
      Ok(rc) =>
        if rc == SQLITE_DONE {
          break
        } else {
          if !got_names {
            let n = engine_column_count(stmt)
            let mut c = 0
            while c < n {
              names.push(engine_column_name(stmt, c))
              c += 1
            }
            got_names = true
          }
          let values : Array[@Sql.SqlValue] = []
          let mut c = 0
          while c < names.length() {
            match engine_column_value(stmt, c) {
              Ok(v) => values.push(v)
              Err(e) => return Err(e)
            }
            c += 1
          }
          rows.push(@Sql.Row::make(names[:], values[:]))
        }
    }
  }
  engine_note_sql(db, sql)
  ignore(engine_last_insert_rowid(db))
  let columns = names.map(name => @Sql.Column::{ name, type_id: 0, })
  Ok({
    command: command_tag(sql),
    rows_affected: engine_changes(db),
    columns,
    rows,
  })
}

///|
fn prepare_one(db : EngineDb, sql : String) -> Result[EngineStmt, EngineError] {
  match engine_prepare(db, sql) {
    Err(e) => Err(e)
    Ok((stmt, tail)) =>
      if extra_sql(sql, tail) {
        engine_finalize(stmt)
        Err(multiple_statement_error())
      } else {
        Ok(stmt)
      }
  }
}

///|
/// Runs one SQL statement on `db`. When `cache` is given and `use_cache` is
/// true, prepared statements are reused after `engine_reset`.
fn engine_run(
  db : EngineDb,
  sql : String,
  params : ArrayView[@Sql.SqlValue],
  cache? : PrepareCache,
  use_cache~ : Bool = false,
) -> Result[@Sql.SqlResult, EngineError] {
  let cached = if use_cache {
    match cache {
      Some(c) => c.take(sql)
      None => None
    }
  } else {
    None
  }
  let stmt = match cached {
    Some(s) =>
      match engine_reset(s) {
        Ok(_) => s
        Err(_) => {
          engine_finalize(s)
          match prepare_one(db, sql) {
            Ok(fresh) => fresh
            Err(e) => return Err(e)
          }
        }
      }
    None =>
      match prepare_one(db, sql) {
        Ok(s) => s
        Err(e) => return Err(e)
      }
  }
  match bind_all(stmt, params) {
    Ok(_) => ()
    Err(e) => {
      if use_cache {
        match cache {
          Some(c) => c.put(sql, stmt)
          None => engine_finalize(stmt)
        }
      } else {
        engine_finalize(stmt)
      }
      return Err(e)
    }
  }
  let result = collect_result(db, stmt, sql)
  if use_cache {
    match cache {
      Some(c) => c.put(sql, stmt)
      None => engine_finalize(stmt)
    }
  } else {
    engine_finalize(stmt)
  }
  result
}

///|
fn engine_pragma(db : EngineDb, sql : String) -> Result[Unit, EngineError] {
  match engine_run(db, sql, []) {
    Ok(_) => Ok(())
    Err(e) => Err(e)
  }
}
