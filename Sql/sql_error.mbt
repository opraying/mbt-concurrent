/// - **Overlay**: sum-view — Effect-v4 `SqlError` with its tagged reasons and retryability, plus the SQLite and PostgreSQL error classifiers.

///|
/// Detail shared by every `SqlErrorReason`: a message, the operation that failed
/// (`"connect"`, `"execute"`, `"commit"`, ...), a rendered cause, the driver error code
/// (a PostgreSQL SQLSTATE, a SQLite code, ...) and further driver fields such as
/// `("detail", ...)` or `("table", ...)` in the order the driver sent them.
#derive(Eq, @debug.Debug)
pub(all) struct SqlErrorInfo {
  message : String?
  operation : String?
  cause : String?
  code : String?
  fields : Array[(String, String)]
}

///|
/// Builds a `SqlErrorInfo`.
pub fn SqlErrorInfo::make(
  message? : String,
  operation? : String,
  cause? : String,
  code? : String,
  fields~ : ArrayView[(String, String)] = [],
) -> SqlErrorInfo {
  { message, operation, cause, code, fields: fields.to_owned(), }
}

///|
/// The value of driver field `name`, if present.
pub fn SqlErrorInfo::field(self : SqlErrorInfo, name : StringView) -> String? {
  for pair in self.fields {
    if name == pair.0[:] {
      return Some(pair.1)
    }
  }
  None
}

///|
/// Why a SQL operation failed (Effect `SqlErrorReason`).
#derive(Eq, @debug.Debug)
pub(all) enum SqlErrorReason {
  /// The connection could not be opened, broke, or was closed (retryable).
  ConnectionError(SqlErrorInfo)
  /// The server rejected the credentials, or the client refused the server's
  /// authentication method.
  AuthenticationError(SqlErrorInfo)
  /// The role lacks a privilege.
  AuthorizationError(SqlErrorInfo)
  /// The statement does not parse or names something that does not exist.
  SqlSyntaxError(SqlErrorInfo)
  /// A unique constraint, named by `constraint` (`"unknown"` when the driver does
  /// not say), was violated.
  UniqueViolation(SqlErrorInfo, constraint~ : String)
  /// Another integrity constraint was violated.
  ConstraintError(SqlErrorInfo)
  /// The transaction was chosen as a deadlock victim (retryable).
  DeadlockError(SqlErrorInfo)
  /// A serializable transaction could not be serialized (retryable).
  SerializationError(SqlErrorInfo)
  /// A lock could not be acquired in time (retryable).
  LockTimeoutError(SqlErrorInfo)
  /// The statement exceeded its timeout or was cancelled (retryable).
  StatementTimeoutError(SqlErrorInfo)
  /// Anything else.
  UnknownError(SqlErrorInfo)
}

///|
/// The Effect tag of this reason (`"ConnectionError"`, `"UniqueViolation"`, ...).
pub fn SqlErrorReason::tag(self : SqlErrorReason) -> String {
  match self {
    ConnectionError(_) => "ConnectionError"
    AuthenticationError(_) => "AuthenticationError"
    AuthorizationError(_) => "AuthorizationError"
    SqlSyntaxError(_) => "SqlSyntaxError"
    UniqueViolation(_, ..) => "UniqueViolation"
    ConstraintError(_) => "ConstraintError"
    DeadlockError(_) => "DeadlockError"
    SerializationError(_) => "SerializationError"
    LockTimeoutError(_) => "LockTimeoutError"
    StatementTimeoutError(_) => "StatementTimeoutError"
    UnknownError(_) => "UnknownError"
  }
}

///|
/// The detail carried by this reason.
pub fn SqlErrorReason::info(self : SqlErrorReason) -> SqlErrorInfo {
  match self {
    ConnectionError(i)
    | AuthenticationError(i)
    | AuthorizationError(i)
    | SqlSyntaxError(i)
    | UniqueViolation(i, ..)
    | ConstraintError(i)
    | DeadlockError(i)
    | SerializationError(i)
    | LockTimeoutError(i)
    | StatementTimeoutError(i)
    | UnknownError(i) => i
  }
}

///|
/// Whether retrying the operation can succeed: true for connection, deadlock,
/// serialization, lock-timeout and statement-timeout reasons (Effect `isRetryable`).
pub fn SqlErrorReason::is_retryable(self : SqlErrorReason) -> Bool {
  match self {
    ConnectionError(_)
    | DeadlockError(_)
    | SerializationError(_)
    | LockTimeoutError(_)
    | StatementTimeoutError(_) => true
    _ => false
  }
}

///|
/// The reason's message, or `""` when none was set (Effect `SqlErrorReason.message`).
pub fn SqlErrorReason::message(self : SqlErrorReason) -> String {
  match self.info().message {
    Some(m) => m
    None => ""
  }
}

///|
pub impl Show for SqlErrorReason with fn output(self, logger) {
  logger.write_string(self.tag() + ": " + self.message())
}

///|
/// A failed SQL operation (Effect `SqlError`); `reason` says why.
#derive(Eq, @debug.Debug)
pub(all) suberror SqlError {
  SqlError(reason~ : SqlErrorReason)
}

///|
/// Wraps a reason.
pub fn SqlError::make(reason : SqlErrorReason) -> SqlError {
  SqlError(reason~)
}

///|
/// The reason of this error.
pub fn SqlError::reason(self : SqlError) -> SqlErrorReason {
  let SqlError(reason~) = self
  reason
}

///|
/// The reason's message, or its tag when empty (Effect `SqlError.message`).
pub fn SqlError::message(self : SqlError) -> String {
  let m = self.reason().message()
  if m != "" {
    m
  } else {
    self.reason().tag()
  }
}

///|
/// Whether retrying can succeed (Effect `SqlError.isRetryable`).
pub fn SqlError::is_retryable(self : SqlError) -> Bool {
  self.reason().is_retryable()
}

///|
/// A `ConnectionError` reason.
pub fn SqlError::connection(
  message : String,
  operation? : String,
  cause? : String,
) -> SqlError {
  SqlError(
    reason=ConnectionError(SqlErrorInfo::make(message~, operation?, cause?)),
  )
}

///|
/// An `UnknownError` reason.
pub fn SqlError::unknown(
  message : String,
  operation? : String,
  cause? : String,
) -> SqlError {
  SqlError(
    reason=UnknownError(SqlErrorInfo::make(message~, operation?, cause?)),
  )
}

///|
pub impl Show for SqlError with fn output(self, logger) {
  logger.write_string("SqlError(")
  logger.write_string("\{self.reason()}")
  logger.write_string(")")
}

///|
fn normalize_constraint(s : String?) -> String {
  match s {
    Some(c) => {
      let t = c.trim(chars=" \t\r\n").to_owned()
      if t == "" {
        "unknown"
      } else {
        t
      }
    }
    None => "unknown"
  }
}

///|
fn sqlite_code_matches(code : String, expected : String) -> Bool {
  code == expected || code.has_prefix(expected + "_")
}

///|
/// Classifies a SQLite failure (Effect `classifySqliteError`) from its symbolic code
/// (`"SQLITE_CONSTRAINT_UNIQUE"`, ...), its numeric (extended) result code and its
/// message. A unique violation's constraint is `constraint` or the text after
/// `UNIQUE constraint failed:` in `cause`.
pub fn classify_sqlite_error(
  code? : String,
  numeric_code? : Int32,
  message? : String,
  operation? : String,
  cause? : String,
  constraint? : String,
) -> SqlErrorReason {
  let info = SqlErrorInfo::make(message?, operation?, cause?, code?)
  if code == Some("SQLITE_CONSTRAINT_UNIQUE") || numeric_code == Some(2067) {
    let extract = (text : String) => {
      match text.find("UNIQUE constraint failed:") {
        Some(i) => Some(text.clamped_view(start=i + 25).to_owned())
        None => None
      }
    }
    let named = match constraint {
      Some(_) => constraint
      None =>
        match cause {
          Some(text) =>
            match extract(text) {
              Some(c) => Some(c)
              None =>
                match message {
                  Some(m) => extract(m)
                  None => None
                }
            }
          None =>
            match message {
              Some(m) => extract(m)
              None => None
            }
        }
    }
    return UniqueViolation(info, constraint=normalize_constraint(named))
  }
  if code is Some(c) {
    if sqlite_code_matches(c, "SQLITE_AUTH") {
      return AuthenticationError(info)
    }
    if sqlite_code_matches(c, "SQLITE_PERM") {
      return AuthorizationError(info)
    }
    if sqlite_code_matches(c, "SQLITE_CONSTRAINT") {
      return ConstraintError(info)
    }
    if sqlite_code_matches(c, "SQLITE_BUSY") ||
      sqlite_code_matches(c, "SQLITE_LOCKED") {
      return LockTimeoutError(info)
    }
    if sqlite_code_matches(c, "SQLITE_CANTOPEN") {
      return ConnectionError(info)
    }
  }
  match numeric_code {
    Some(n) =>
      match n & 0xff {
        23 => AuthenticationError(info)
        3 => AuthorizationError(info)
        19 => ConstraintError(info)
        5 | 6 => LockTimeoutError(info)
        14 => ConnectionError(info)
        _ => UnknownError(info)
      }
    None => UnknownError(info)
  }
}

///|
/// Classifies a PostgreSQL SQLSTATE as `@effect/sql-pg` does: class `08` connection,
/// `28` authentication, `42501` authorization, other `42` syntax, `23505` unique
/// violation, other `23` constraint, `40P01` deadlock, `40001` serialization, `55P03`
/// lock timeout, `57014` statement timeout or cancel; anything else is unknown.
pub fn classify_sql_state(
  code : String?,
  info : SqlErrorInfo,
  constraint? : String,
) -> SqlErrorReason {
  guard code is Some(c) else { return UnknownError(info) }
  if c.has_prefix("08") {
    ConnectionError(info)
  } else if c.has_prefix("28") {
    AuthenticationError(info)
  } else if c == "42501" {
    AuthorizationError(info)
  } else if c.has_prefix("42") {
    SqlSyntaxError(info)
  } else if c == "23505" {
    UniqueViolation(info, constraint=normalize_constraint(constraint))
  } else if c.has_prefix("23") {
    ConstraintError(info)
  } else if c == "40P01" {
    DeadlockError(info)
  } else if c == "40001" {
    SerializationError(info)
  } else if c == "55P03" {
    LockTimeoutError(info)
  } else if c == "57014" {
    StatementTimeoutError(info)
  } else {
    UnknownError(info)
  }
}

///|
pub extend SqlErrorReason with Show::{output, to_string}

///|
pub extend SqlError with Show::{output, to_string}
