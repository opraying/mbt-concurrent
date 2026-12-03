/// - **Overlay**: higher-order — Hermetic recording SQL driver: a `SqlClient` whose connections log every compiled statement and answer from a scripted handler.

///|
/// A statement a `RecordingDriver` connection received.
#derive(Eq, @debug.Debug)
pub(all) struct RecordedStatement {
  /// The connection's id (1-based, in lease order of new connections).
  connection : Int32
  sql : String
  params : Array[SqlValue]
  /// Whether it ran on the prepared (extended) path.
  prepared : Bool
}

///|
pub impl Show for RecordedStatement with fn output(self, logger) {
  logger.write_string(
    "#" +
    self.connection.to_string() +
    (if self.prepared { " " } else { " (unprepared) " }) +
    self.sql,
  )
  if self.params.length() > 0 {
    logger.write_string(
      " " + Json::array(self.params.map(p => p.to_json())).stringify(),
    )
  }
}

///|
/// An in-memory driver for hermetic tests. Each lease gets a connection (a new one
/// when `reuse_connections` is false or none is idle) that records what it is asked
/// to run and answers with `handler` (default: an empty result whose command is the
/// statement's first word).
pub struct RecordingDriver {
  priv dialect : Dialect
  priv log : Array[RecordedStatement]
  priv handler : (RecordedStatement) -> SqlResult raise SqlError
  priv idle : Array[Int32]
  priv reuse : Bool
  priv next_id : Ref[Int32]
  priv leased : Ref[Int32]
  priv broken : Map[Int32, Bool]
}

///|
/// A recording driver for `dialect` (default `Pg`).
pub fn RecordingDriver::new(
  dialect~ : Dialect = Pg,
  handler~ : (RecordedStatement) -> SqlResult raise SqlError = st => {
    default_result(st)
  },
  reuse_connections~ : Bool = true,
) -> RecordingDriver {
  {
    dialect,
    log: [],
    handler,
    idle: [],
    reuse: reuse_connections,
    next_id: { val: 0, },
    leased: { val: 0, },
    broken: Map([]),
  }
}

///|
fn default_result(st : RecordedStatement) -> SqlResult {
  let word = match st.sql.find(" ") {
    Some(i) => st.sql.clamped_view(end=i).to_owned()
    None => st.sql
  }
  SqlResult::empty(command=word.to_upper())
}

///|
/// Statements received so far, in order.
pub fn RecordingDriver::statements(
  self : RecordingDriver,
) -> Array[RecordedStatement] {
  self.log.copy()
}

///|
/// The SQL text of the statements received so far.
pub fn RecordingDriver::sql_log(self : RecordingDriver) -> Array[String] {
  self.log.map(s => s.sql)
}

///|
/// Forgets the recorded statements.
pub fn RecordingDriver::clear(self : RecordingDriver) -> Unit {
  self.log.clear()
}

///|
/// Number of connections created so far.
pub fn RecordingDriver::connections_created(self : RecordingDriver) -> Int32 {
  self.next_id.val
}

///|
/// Number of connections currently leased.
pub fn RecordingDriver::leased(self : RecordingDriver) -> Int32 {
  self.leased.val
}

///|
/// Marks connection `id` as broken: its `is_open` turns false and every later
/// statement fails with a `ConnectionError`.
pub fn RecordingDriver::break_connection(
  self : RecordingDriver,
  id : Int32,
) -> Unit {
  self.broken[id] = true
}

///|
fn RecordingDriver::connection(
  self : RecordingDriver,
  id : Int32,
) -> SqlConnection {
  SqlConnection::make(
    execute=(sql, params, prepared) => {
      let st = { connection: id, sql, params, prepared, }
      self.log.push(st)
      if self.broken.contains(id) {
        return Failure(
          SqlError::connection("connection is closed", operation="execute"),
        )
      }
      try (self.handler)(st) catch {
        e => Failure(e)
      } noraise {
        r => Success(r)
      }
    },
    is_open=() => !self.broken.contains(id),
  )
}

///|
/// A SQL Server shaped compiler for recording: `[name]` identifiers (`]`
/// doubled, `.` splitting parts) and `@pN` placeholders; record updates and
/// custom fragments render nothing.
fn recording_mssql_compiler() -> Compiler {
  Compiler::make(
    dialect=Mssql,
    placeholder=i => "@p\{i}",
    on_identifier=(s, _) => {
      "[" +
      s.replace_all(old="]", new="]]").replace_all(old=".", new="].[") +
      "]"
    },
    on_record_update=(_, _, _, _, _) => ("", []),
    on_custom=(_, _, _, _) => ("", []),
  )
}

///|
/// A client over this driver. Its compiler follows the driver's dialect:
/// `Compiler::pg`, `Compiler::mysql`, a SQL Server shaped one (`[name]`
/// identifiers, `@pN` placeholders) for `Mssql`, and `Compiler::sqlite`
/// otherwise.
pub fn RecordingDriver::client(
  self : RecordingDriver,
  transform_rows? : (ArrayView[Row]) -> Array[Row],
  release_savepoint? : (String) -> String,
) -> SqlClient {
  let acquirer : SqlAcquirer = scope => {
    let id = if self.reuse && self.idle.length() > 0 {
      self.idle.unsafe_pop()
    } else {
      self.next_id.val += 1
      self.next_id.val
    }
    self.leased.val += 1
    let added = scope.add_finalizer("RecordingDriver.release", _ => {
      self.leased.val -= 1
      if !self.broken.contains(id) {
        self.idle.push(id)
      }
      Ok(())
    })
    match added {
      Ok(_) => Success(self.connection(id))
      Err(msg) => {
        self.leased.val -= 1
        Failure(SqlError::connection(msg, operation="acquire"))
      }
    }
  }
  let compiler = match self.dialect {
    Pg => Compiler::pg()
    Mysql => Compiler::mysql()
    Mssql => recording_mssql_compiler()
    _ => Compiler::sqlite()
  }
  SqlClient::make(
    acquirer~,
    compiler~,
    driver="recording",
    transform_rows?,
    release_savepoint?,
  )
}

///|
pub extend RecordedStatement with Show::{output, to_string}
