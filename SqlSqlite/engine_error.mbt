/// - **Overlay**: sum-view — SQLite result-code names and conversion into `@Sql.SqlError`.

///|
const SQLITE_OK : Int32 = 0

///|
const SQLITE_ROW : Int32 = 100

///|
const SQLITE_DONE : Int32 = 101

///|
/// A raw SQLite failure (result code, extended code, and diagnostic message).
priv struct EngineError {
  code : Int32
  extended : Int32
  message : String
}

///|
fn sqlite_code_name(extended : Int32) -> String {
  match extended {
    2067 => "SQLITE_CONSTRAINT_UNIQUE"
    1555 => "SQLITE_CONSTRAINT_PRIMARYKEY"
    1299 => "SQLITE_CONSTRAINT_NOTNULL"
    787 => "SQLITE_CONSTRAINT_FOREIGNKEY"
    517 => "SQLITE_BUSY_SNAPSHOT"
    261 => "SQLITE_BUSY_RECOVERY"
    262 => "SQLITE_LOCKED_SHAREDCACHE"
    1802 => "SQLITE_CONSTRAINT_ROWID"
    275 => "SQLITE_CONSTRAINT_CHECK"
    1035 => "SQLITE_CONSTRAINT_FUNCTION"
    1546 => "SQLITE_CONSTRAINT_TRIGGER"
    779 => "SQLITE_CONSTRAINT_COMMITHOOK"
    283 => "SQLITE_CONSTRAINT_VTAB"
    3091 => "SQLITE_CONSTRAINT_PINNED"
    2323 => "SQLITE_CONSTRAINT_DATATYPE"
    _ =>
      match extended & 0xff {
        1 => "SQLITE_ERROR"
        2 => "SQLITE_INTERNAL"
        3 => "SQLITE_PERM"
        4 => "SQLITE_ABORT"
        5 => "SQLITE_BUSY"
        6 => "SQLITE_LOCKED"
        7 => "SQLITE_NOMEM"
        8 => "SQLITE_READONLY"
        9 => "SQLITE_INTERRUPT"
        10 => "SQLITE_IOERR"
        11 => "SQLITE_CORRUPT"
        12 => "SQLITE_NOTFOUND"
        13 => "SQLITE_FULL"
        14 => "SQLITE_CANTOPEN"
        15 => "SQLITE_PROTOCOL"
        16 => "SQLITE_EMPTY"
        17 => "SQLITE_SCHEMA"
        18 => "SQLITE_TOOBIG"
        19 => "SQLITE_CONSTRAINT"
        20 => "SQLITE_MISMATCH"
        21 => "SQLITE_MISUSE"
        22 => "SQLITE_NOLFS"
        23 => "SQLITE_AUTH"
        24 => "SQLITE_FORMAT"
        25 => "SQLITE_RANGE"
        26 => "SQLITE_NOTADB"
        27 => "SQLITE_NOTICE"
        28 => "SQLITE_WARNING"
        _ => "SQLITE_ERROR"
      }
  }
}

///|
fn EngineError::make(
  code~ : Int32,
  extended~ : Int32,
  message~ : String,
) -> EngineError {
  { code, extended, message, }
}

///|
fn EngineError::to_sql_error(
  self : EngineError,
  operation : String,
) -> @Sql.SqlError {
  let message = if self.message == "" {
    sqlite_code_name(self.extended)
  } else {
    self.message
  }
  let name = sqlite_code_name(self.extended)
  let numeric = if self.extended != 0 { self.extended } else { self.code }
  @Sql.SqlError::make(
    @Sql.classify_sqlite_error(
      code=name,
      numeric_code=numeric,
      message~,
      operation~,
      cause=self.message,
    ),
  )
}

///|
fn skip_sql_trivia(
  sql : String,
  start : Int32,
  skip_semi : Bool,
  skip_lparen : Bool,
) -> Int32 {
  let mut i = start
  let n = sql.length()
  while i < n {
    let c = sql.code_unit_at(i).to_int()
    if c == 32 ||
      c == 9 ||
      c == 10 ||
      c == 13 ||
      (skip_semi && c == 59) ||
      (skip_lparen && c == 40) {
      i += 1
    } else if c == 45 && i + 1 < n && sql.code_unit_at(i + 1).to_int() == 45 {
      // -- line comment
      i += 2
      while i < n && sql.code_unit_at(i).to_int() != 10 {
        i += 1
      }
      if i < n {
        i += 1
      }
    } else if c == 47 && i + 1 < n && sql.code_unit_at(i + 1).to_int() == 42 {
      // /* ... */ block comment
      i += 2
      let mut closed = false
      while i + 1 < n {
        if sql.code_unit_at(i).to_int() == 42 &&
          sql.code_unit_at(i + 1).to_int() == 47 {
          i += 2
          closed = true
          break
        }
        i += 1
      }
      if !closed {
        i = n
      }
    } else {
      break
    }
  }
  i
}

///|
fn extra_sql(sql : String, tail_offset : Int32) -> Bool {
  if tail_offset < 0 || tail_offset >= sql.length() {
    return false
  }
  skip_sql_trivia(sql, tail_offset, true, false) < sql.length()
}

///|
fn command_tag(sql : String) -> String {
  let (word, _) = sql_word_at(sql, 0)
  if word == "" {
    "OK"
  } else {
    word
  }
}

///|
fn skip_sql_space(sql : String, start : Int32) -> Int32 {
  skip_sql_trivia(sql, start, false, true)
}

///|
fn sql_word_at(sql : String, start : Int32) -> (String, Int32) {
  let i0 = skip_sql_space(sql, start)
  let mut i = i0
  let n = sql.length()
  while i < n {
    let c = sql.code_unit_at(i).to_int()
    if (c >= 65 && c <= 90) || (c >= 97 && c <= 122) {
      i += 1
    } else {
      break
    }
  }
  if i <= i0 {
    ("", i0)
  } else {
    (sql.clamped_view(start=i0, end=i).to_owned().to_upper(), i)
  }
}

///|
/// `ROLLBACK TO [SAVEPOINT] name` (and `ROLLBACK TRANSACTION TO ...`) leaves the
/// surrounding transaction open. A plain `ROLLBACK` / `ROLLBACK TRANSACTION`
/// ends it.
fn is_rollback_to_savepoint(sql : String) -> Bool {
  let (word, after) = sql_word_at(sql, 0)
  if word != "ROLLBACK" {
    return false
  }
  let (second, after2) = sql_word_at(sql, after)
  let next = if second == "TRANSACTION" {
    sql_word_at(sql, after2).0
  } else {
    second
  }
  next == "TO"
}

///|
/// Whether this statement ends an open transaction (COMMIT, END, or a full
/// ROLLBACK — not `ROLLBACK TO SAVEPOINT`).
fn sql_closes_transaction(sql : String) -> Bool {
  let tag = command_tag(sql)
  if tag == "COMMIT" || tag == "END" {
    true
  } else if tag == "ROLLBACK" {
    !is_rollback_to_savepoint(sql)
  } else {
    false
  }
}
