/// - **Overlay**: raii-async — Effect-v4 `SqlClient` and bound `Statement`: compiled execution, streaming, batches, reserved connections, and transactions with nested savepoints and after-commit hooks.

///|
/// Transaction control statements and hooks of a client.
priv struct TxControls {
  begin : String
  commit : (async (SqlConnection) -> @Concurrent.Outcome[Unit, SqlError] noraise)?
  commit_sql : String
  on_commit_failure : (async (SqlConnection) -> @Concurrent.Outcome[
    Unit,
    SqlError,
  ] noraise)?
  rollback : String
  savepoint : (String) -> String
  release_savepoint : ((String) -> String)?
  rollback_savepoint : (String) -> String
  is_transaction : ((SqlConnection) -> Bool)?
  prepare_controls : Bool
  tx_disabled_msg : String?
}

///|
/// One open transaction level: the outermost transaction (depth 0) or a savepoint.
priv struct TxLevel {
  conn : SqlConnection
  depth : Int32
  open : Ref[Bool]
  parent : TxLevel?
  callbacks : Array[async () -> Unit]
  children : @async.Mutex
}

///|
fn TxLevel::ended(self : TxLevel) -> Bool {
  let mut cur : TxLevel? = Some(self)
  while cur is Some(level) {
    if !level.open.val {
      return true
    }
    cur = level.parent
  }
  false
}

///|
fn transaction_ended() -> SqlError {
  SqlError::unknown(
    "SqlClient: the transaction has already ended",
    operation="transaction",
  )
}

///|
/// A SQL client (Effect `SqlClient`): builds statements, runs them on pooled or
/// transaction connections, and opens transactions.
///
/// A client returned to a `with_transaction` callback is bound to that transaction:
/// its statements run on the transaction's connection, and its own
/// `with_transaction` opens a savepoint. Pass it to code that must join the
/// transaction (MoonBit has no ambient fiber context, so the binding is explicit).
pub struct SqlClient {
  priv compiler : Compiler
  priv acquirer : SqlAcquirer
  priv transaction_acquirer : SqlAcquirer
  priv driver : String
  priv transform_rows : ((ArrayView[Row]) -> Array[Row])?
  priv span_attributes : Array[(String, String)]
  priv controls : TxControls
  priv tx : TxLevel?
}

///|
/// Builds a client (Effect `SqlClient.make`).
///
/// `acquirer` leases a connection for one statement; `transaction_acquirer` (default
/// `acquirer`) leases the connection a transaction pins. `transform_rows` renames
/// result columns (see `default_transforms`). Transaction control: `begin`
/// (`"BEGIN"`), `commit` (runs `"COMMIT"` unless a function is given),
/// `on_commit_failure` (cleanup after a failed commit), `rollback`
/// (`"ROLLBACK"`), `savepoint` / `rollback_savepoint` / `release_savepoint` (statement
/// builders from a savepoint name; release is skipped when absent), and
/// `prepare_transaction_controls` (run them as prepared statements).
pub fn SqlClient::make(
  acquirer~ : SqlAcquirer,
  compiler~ : Compiler,
  driver~ : String = "sql",
  transaction_acquirer? : SqlAcquirer,
  transform_rows? : (ArrayView[Row]) -> Array[Row],
  span_attributes~ : ArrayView[(String, String)] = [],
  begin~ : String = "BEGIN",
  commit? : async (SqlConnection) -> @Concurrent.Outcome[Unit, SqlError] noraise,
  on_commit_failure? : async (SqlConnection) -> @Concurrent.Outcome[
    Unit,
    SqlError,
  ] noraise,
  rollback~ : String = "ROLLBACK",
  savepoint~ : (String) -> String = name => "SAVEPOINT " + name,
  release_savepoint? : (String) -> String,
  rollback_savepoint~ : (String) -> String = name => {
    "ROLLBACK TO SAVEPOINT " + name
  },
  is_transaction? : (SqlConnection) -> Bool,
  prepare_transaction_controls~ : Bool = false,
  tx_disabled_msg? : String,
) -> SqlClient {
  {
    compiler,
    acquirer,
    transaction_acquirer: transaction_acquirer.unwrap_or(acquirer),
    driver,
    transform_rows,
    span_attributes: span_attributes.to_owned(),
    controls: {
      begin,
      commit,
      commit_sql: "COMMIT",
      on_commit_failure,
      rollback,
      savepoint,
      release_savepoint,
      rollback_savepoint,
      is_transaction,
      prepare_controls: prepare_transaction_controls,
      tx_disabled_msg,
    },
    tx: None,
  }
}

///|
let sql_client_tag : @Layer.ServiceTag[SqlClient] = @Layer.ServiceTag::new(
  "effect/sql/SqlClient",
)

///|
/// The service tag of the generic SQL client (Effect `SqlClient.SqlClient`). Driver
/// layers such as `@SqlPg.PgClient::layer` provide their client under it, so code
/// written against `SqlClient` runs on any driver.
pub fn SqlClient::tag() -> @Layer.ServiceTag[SqlClient] {
  sql_client_tag
}

///|
/// A layer that provides `client` under `SqlClient::tag()`.
pub fn[E] SqlClient::layer(client : SqlClient) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(sql_client_tag, client)
}

///|
/// The driver name (`"pg"`, `"sqlite"`, ...).
pub fn SqlClient::driver(self : SqlClient) -> String {
  self.driver
}

///|
/// The compiler's dialect.
pub fn SqlClient::dialect(self : SqlClient) -> Dialect {
  self.compiler.dialect()
}

///|
/// The client's compiler.
pub fn SqlClient::compiler(self : SqlClient) -> Compiler {
  self.compiler
}

///|
/// The client's span attributes (`db.system.name`, `db.namespace`, ...).
pub fn SqlClient::span_attributes(self : SqlClient) -> Array[(String, String)] {
  self.span_attributes
}

///|
fn SqlClient::ended_by_database(self : SqlClient, conn : SqlConnection) -> Bool {
  match self.controls.is_transaction {
    Some(check) => !check(conn)
    None => false
  }
}

///|
fn SqlClient::tx_ended(self : SqlClient, level : TxLevel) -> Bool {
  // Check our transaction lifetime before asking the driver: the connection may already be closed.
  level.ended() || self.ended_by_database(level.conn)
}

///|
/// Whether this client is bound to an open transaction.
pub fn SqlClient::in_transaction(self : SqlClient) -> Bool {
  match self.tx {
    Some(level) => !self.tx_ended(level)
    None => false
  }
}

///|
/// This client without identifier and row-name transforms (Effect `withoutTransforms`).
pub fn SqlClient::without_transforms(self : SqlClient) -> SqlClient {
  { ..self, compiler: self.compiler.without_transform(), transform_rows: None, }
}

///|
/// A statement from the tagged-template form (Effect `sql` template); see `sql`.
pub fn SqlClient::sql(
  self : SqlClient,
  parts : ArrayView[String],
  args : ArrayView[&SqlArg],
) -> Statement {
  { fragment: sql(parts, args), client: self, }
}

///|
/// A statement from raw SQL and its parameters (Effect `sql.unsafe`). The SQL text is
/// trusted; values belong in `params`.
pub fn SqlClient::unsafe_(
  self : SqlClient,
  sql : String,
  params~ : ArrayView[SqlValue] = [],
) -> Statement {
  { fragment: literal(sql, params~), client: self, }
}

///|
/// A statement from a fragment (Effect `statement`).
pub fn SqlClient::statement(self : SqlClient, fragment : Fragment) -> Statement {
  { fragment, client: self, }
}

///|
/// Picks the branch for the client's dialect (Effect `sql.onDialect`).
pub fn[A] SqlClient::on_dialect(
  self : SqlClient,
  sqlite~ : () -> A,
  pg~ : () -> A,
  mysql~ : () -> A,
  mssql~ : () -> A,
  clickhouse~ : () -> A,
) -> A {
  match self.dialect() {
    Sqlite => sqlite()
    Pg => pg()
    Mysql => mysql()
    Mssql => mssql()
    Clickhouse => clickhouse()
  }
}

///|
/// Picks the branch for the client's dialect, or `or_else` (Effect `sql.onDialectOrElse`).
pub fn[A] SqlClient::on_dialect_or_else(
  self : SqlClient,
  or_else~ : () -> A,
  sqlite? : () -> A,
  pg? : () -> A,
  mysql? : () -> A,
  mssql? : () -> A,
  clickhouse? : () -> A,
) -> A {
  let branch = match self.dialect() {
    Sqlite => sqlite
    Pg => pg
    Mysql => mysql
    Mssql => mssql
    Clickhouse => clickhouse
  }
  match branch {
    Some(f) => f()
    None => or_else()
  }
}

///|
/// Runs `f` on a connection: the transaction's when bound, else one leased for the call.
async fn[A] SqlClient::with_connection(
  self : SqlClient,
  f : async (SqlConnection) -> @Concurrent.Outcome[A, SqlError] noraise,
) -> @Concurrent.Outcome[A, SqlError] noraise {
  match self.tx {
    Some(level) =>
      if self.tx_ended(level) {
        Failure(transaction_ended())
      } else {
        f(level.conn)
      }
    None =>
      @Async.AsyncScope::new().use_(scope => {
        match (self.acquirer)(scope) {
          Success(conn) => f(conn)
          other => relay(other)
        }
      })
  }
}

///|
/// Leases a connection until `scope` closes (Effect `reserve`). In a transaction it is
/// the transaction's connection.
pub async fn SqlClient::reserve(
  self : SqlClient,
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[SqlConnection, SqlError] noraise {
  match self.tx {
    Some(level) =>
      if self.tx_ended(level) {
        Failure(transaction_ended())
      } else {
        Success(level.conn)
      }
    None => (self.transaction_acquirer)(scope)
  }
}

///|
fn SqlClient::apply_transform(
  self : SqlClient,
  rows : Array[Row],
) -> Array[Row] {
  match self.transform_rows {
    Some(f) => f(rows[:])
    None => rows
  }
}

///|
/// Runs statements, in order, on one connection (Effect `sql.batch` / `executeBatch`).
pub async fn SqlClient::batch(
  self : SqlClient,
  statements : ArrayView[Statement],
) -> @Concurrent.Outcome[Array[Array[Row]], SqlError] noraise {
  if statements.length() == 0 {
    return Success([])
  }
  let compiled = statements.map(s => s.compile())
  self.with_connection(conn => {
    conn
    .execute_batch(compiled)
    .map(results => {
      results.mapi((i, r) => statements[i].client.apply_transform(r.rows))
    })
  })
}

///|
/// Queues `effect` to run after the outermost transaction commits (Effect
/// `afterCommit`); a savepoint's callbacks move to its parent when it is released,
/// and are dropped on rollback. Outside a transaction `effect` runs at once.
/// Callback errors are ignored. Fails with a defect when the bound transaction has
/// already ended.
pub async fn SqlClient::after_commit(
  self : SqlClient,
  effect : async () -> Unit,
) -> @Concurrent.Outcome[Unit, SqlError] noraise {
  match self.tx {
    None => {
      run_callback(effect)
      Success(())
    }
    Some(level) =>
      if level.ended() {
        Defect({
          message: "SqlClient.afterCommit: the transaction has already ended",
          location: "SqlClient::after_commit",
        })
      } else {
        level.callbacks.push(effect)
        Success(())
      }
  }
}

///|
async fn run_callback(effect : async () -> Unit) -> Unit noraise {
  let _ = @async.handle_cancellation(effect) catch { _ => None }
}

///|
async fn run_control(
  controls : TxControls,
  conn : SqlConnection,
  sql : String,
) -> @Concurrent.Outcome[Unit, SqlError] noraise {
  let res = if controls.prepare_controls {
    conn.execute_raw(sql, [])
  } else {
    (conn.execute_fn)(sql, [], false)
  }
  res.map(_ => ())
}

///|
/// Runs `f` in a transaction (Effect `withTransaction`): BEGIN, then COMMIT when `f`
/// succeeds, or ROLLBACK when it fails, is interrupted or dies. Called on a client
/// bound to a transaction it opens a savepoint instead (released on success, rolled
/// back to on failure); sibling savepoints run one at a time. `f` receives the
/// transaction-bound client. `begin` replaces the client's BEGIN statement (Effect
/// `BeginTransaction`), e.g. `"BEGIN ISOLATION LEVEL SERIALIZABLE"`.
pub async fn[A] SqlClient::with_transaction(
  self : SqlClient,
  f : async (SqlClient) -> @Concurrent.Outcome[A, SqlError],
  begin? : String,
) -> @Concurrent.Outcome[A, SqlError] noraise {
  self.with_transaction_lift(f, lift=e => e, begin?)
}

///|
/// `with_transaction` for a callback with its own error type; `lift` embeds the
/// transaction's own `SqlError`s into it.
pub async fn[A, E] SqlClient::with_transaction_lift(
  self : SqlClient,
  f : async (SqlClient) -> @Concurrent.Outcome[A, E],
  lift~ : (SqlError) -> E,
  begin? : String,
) -> @Concurrent.Outcome[A, E] noraise {
  match self.tx {
    None => self.top_level_transaction(f, lift, begin)
    Some(parent) => self.savepoint_transaction(parent, f, lift)
  }
}

///|
async fn[A, E] SqlClient::top_level_transaction(
  self : SqlClient,
  f : async (SqlClient) -> @Concurrent.Outcome[A, E],
  lift : (SqlError) -> E,
  begin : String?,
) -> @Concurrent.Outcome[A, E] noraise {
  let controls = self.controls
  if controls.begin.is_empty() {
    let msg = controls.tx_disabled_msg.unwrap_or(
      self.driver +
      " does not support SQL BEGIN/COMMIT transactions; use batch() or transaction_sync()",
    )
    return Failure(lift(SqlError::unknown(msg, operation="begin")))
  }
  let committed : Ref[Bool] = { val: false, }
  let callbacks : Ref[Array[async () -> Unit]] = { val: [], }
  let result : @Concurrent.Outcome[A, E] = @Async.AsyncScope::new().use_(scope => {
    let conn = match
      shielded("SqlClient.transaction acquire", () => {
        (self.transaction_acquirer)(scope)
      }) {
      Success(c) => c
      other => return relay(other).map_error(lift)
    }
    let began = match begin {
      Some(stmt) => (conn.execute_fn)(stmt, [], false).map(_ => ())
      None => run_control(controls, conn, controls.begin)
    }
    match began {
      Success(_) => ()
      other => return relay(other).map_error(lift)
    }
    let level : TxLevel = {
      conn,
      depth: 0,
      open: { val: true, },
      parent: None,
      callbacks: [],
      children: @async.Mutex(),
    }
    let out = guarded("SqlClient.with_transaction", () => {
      f({ ..self, tx: Some(level), })
    })
    level.open.val = false
    shielded("SqlClient.transaction finalize", () => {
      match out {
        Success(_) => {
          let commit_res = match controls.commit {
            Some(commit) => commit(conn)
            None => run_control(controls, conn, controls.commit_sql)
          }
          match commit_res {
            Success(_) => {
              committed.val = true
              callbacks.val = level.callbacks
              out
            }
            other => {
              if controls.on_commit_failure is Some(cleanup) {
                match cleanup(conn) {
                  Success(_) => ()
                  Failure(e) | FailureWithCleanup(e, _) =>
                    return Defect({
                      message: "SqlClient: COMMIT failed and its cleanup failed: " +
                      e.message(),
                      location: "SqlClient::with_transaction",
                    })
                  _ => ()
                }
              }
              relay(other).map_error(lift)
            }
          }
        }
        _ =>
          if conn.is_open() && !self.ended_by_database(conn) {
            match run_control(controls, conn, controls.rollback) {
              Success(_) => out
              Failure(e) | FailureWithCleanup(e, _) =>
                Defect({
                  message: "SqlClient: ROLLBACK failed: " + e.message(),
                  location: "SqlClient::with_transaction",
                })
              _ => out
            }
          } else {
            out
          }
      }
    })
  })
  if committed.val {
    for cb in callbacks.val {
      run_callback(cb)
    }
  }
  result
}

///|
async fn[A, E] SqlClient::savepoint_transaction(
  self : SqlClient,
  parent : TxLevel,
  f : async (SqlClient) -> @Concurrent.Outcome[A, E],
  lift : (SqlError) -> E,
) -> @Concurrent.Outcome[A, E] noraise {
  let controls = self.controls
  parent.children.acquire()
  defer parent.children.release()
  if self.tx_ended(parent) {
    return Failure(lift(transaction_ended()))
  }
  let id = parent.depth + 1
  let name = "effect_sql_" + id.to_string()
  let conn = parent.conn
  match run_control(controls, conn, (controls.savepoint)(name)) {
    Success(_) => ()
    other => return relay(other).map_error(lift)
  }
  let level : TxLevel = {
    conn,
    depth: id,
    open: { val: true, },
    parent: Some(parent),
    callbacks: [],
    children: @async.Mutex(),
  }
  let out = guarded("SqlClient.with_transaction", () => {
    f({ ..self, tx: Some(level), })
  })
  level.open.val = false
  if parent.ended() {
    return if out is Success(_) {
      Failure(lift(transaction_ended()))
    } else {
      out
    }
  }
  shielded("SqlClient.savepoint finalize", () => {
    let undo : @Concurrent.Outcome[Unit, SqlError] = if out is Success(_) {
      Success(())
    } else if self.ended_by_database(conn) {
      Success(())
    } else {
      run_control(controls, conn, (controls.rollback_savepoint)(name))
    }
    match undo {
      Success(_) => ()
      Failure(e) | FailureWithCleanup(e, _) =>
        return Defect({
          message: "SqlClient: ROLLBACK TO SAVEPOINT failed: " + e.message(),
          location: "SqlClient::with_transaction",
        })
      other => return relay(other).map_error(lift)
    }
    if controls.release_savepoint is Some(release) && !self.tx_ended(parent) {
      match run_control(controls, conn, release(name)) {
        Success(_) => ()
        Failure(e) | FailureWithCleanup(e, _) =>
          return Defect({
            message: "SqlClient: RELEASE SAVEPOINT failed: " + e.message(),
            location: "SqlClient::with_transaction",
          })
        other => return relay(other).map_error(lift)
      }
    }
    if out is Success(_) {
      for cb in level.callbacks {
        parent.callbacks.push(cb)
      }
    }
    out
  })
}

///|
/// A fragment bound to the client that runs it (Effect `Statement`).
pub struct Statement {
  priv fragment : Fragment
  priv client : SqlClient
}

///|
/// The statement's fragment.
pub fn Statement::fragment(self : Statement) -> Fragment {
  self.fragment
}

///|
/// The SQL text and parameters this statement sends (Effect `compile`).
pub fn Statement::compile(
  self : Statement,
  without_transform~ : Bool = false,
) -> (String, Array[SqlValue]) {
  self.client.compiler.compile(self.fragment, without_transform~)
}

///|
async fn[A] Statement::run(
  self : Statement,
  without_transform : Bool,
  f : async (SqlConnection, String, Array[SqlValue]) -> @Concurrent.Outcome[
    A,
    SqlError,
  ] noraise,
) -> @Concurrent.Outcome[A, SqlError] noraise {
  let (sql, params) = self.compile(without_transform~)
  self.client.with_connection(conn => f(conn, sql, params))
}

///|
/// Runs the statement as a prepared statement and returns its rows, renamed by the
/// client's row transform (Effect: yielding the statement).
pub async fn Statement::execute(
  self : Statement,
) -> @Concurrent.Outcome[Array[Row], SqlError] noraise {
  self.run(false, (conn, sql, params) => {
    conn.execute(sql, params).map(rows => self.client.apply_transform(rows))
  })
}

///|
/// Runs the statement without identifier or row transforms (Effect `withoutTransform`).
pub async fn Statement::without_transform(
  self : Statement,
) -> @Concurrent.Outcome[Array[Row], SqlError] noraise {
  self.run(true, (conn, sql, params) => conn.execute(sql, params))
}

///|
/// Runs the statement and returns the driver's full result (Effect `raw`).
pub async fn Statement::raw(
  self : Statement,
) -> @Concurrent.Outcome[SqlResult, SqlError] noraise {
  self.run(true, (conn, sql, params) => conn.execute_raw(sql, params))
}

///|
/// Runs the statement and returns its rows as value arrays (Effect `values`).
pub async fn Statement::values(
  self : Statement,
) -> @Concurrent.Outcome[Array[Array[SqlValue]], SqlError] noraise {
  self.run(false, (conn, sql, params) => conn.execute_values(sql, params))
}

///|
/// Unprepared variant of `values` (Effect `valuesUnprepared`).
pub async fn Statement::values_unprepared(
  self : Statement,
) -> @Concurrent.Outcome[Array[Array[SqlValue]], SqlError] noraise {
  self.run(false, (conn, sql, params) => {
    conn.execute_values_unprepared(sql, params)
  })
}

///|
/// Runs the statement without preparing it (Effect `unprepared`).
pub async fn Statement::unprepared(
  self : Statement,
) -> @Concurrent.Outcome[Array[Row], SqlError] noraise {
  self.run(false, (conn, sql, params) => {
    conn
    .execute_unprepared(sql, params)
    .map(rows => self.client.apply_transform(rows))
  })
}

///|
/// Streams the statement's rows (Effect `stream`). Outside a transaction the stream
/// leases a connection for as long as it runs.
pub fn Statement::stream(self : Statement) -> @Stream.Stream[Row, SqlError] {
  let (sql, params) = self.compile()
  let transform = self.client.transform_rows
  let stream = match self.client.tx {
    Some(level) =>
      @Stream.Stream::unwrap(() => {
        if level.ended() {
          Failure(transaction_ended())
        } else {
          Success(level.conn.execute_stream(sql, params))
        }
      })
    None =>
      @Stream.Stream::unwrap_scoped(scope => {
        match (self.client.acquirer)(scope) {
          Success(conn) => Success(conn.execute_stream(sql, params))
          other => relay(other)
        }
      })
  }
  match transform {
    Some(f) => stream.map_array(rows => f(rows))
    None => stream
  }
}

///|
/// The shared-connection acquirers a SQLite driver uses (Effect
/// `SqlClient.makeSqliteAcquirers`).
///
/// SQLite is one connection with serialized access: both ordinary statements and
/// transactions take the same permit, and `on_commit_failure` rolls back after a
/// failed `COMMIT`. If that rollback fails, the connection is poisoned until a later
/// acquire can roll it back; if that also fails, acquires keep failing with a
/// `ConnectionError`. When `is_transaction` is absent, a `ROLLBACK` that reports
/// "no transaction is active" is treated as success.
pub(all) struct SqliteAcquirers {
  acquirer : SqlAcquirer
  transaction_acquirer : SqlAcquirer
  on_commit_failure : async (SqlConnection) -> @Concurrent.Outcome[
    Unit,
    SqlError,
  ] noraise
  is_transaction : ((SqlConnection) -> Bool)?
}

///|
fn is_no_transaction_error(error : SqlError) -> Bool {
  fn from_text(s : String) -> Bool {
    s.to_lower().contains("no transaction is active")
  }

  let info = error.reason().info()
  let from_info = match (info.message, info.cause) {
    (Some(m), _) => from_text(m)
    (None, Some(c)) => from_text(c)
    (None, None) => false
  }
  from_text(error.message()) || from_info
}

///|
async fn sqlite_rollback(
  conn : SqlConnection,
  is_transaction : ((SqlConnection) -> Bool)?,
) -> @Concurrent.Outcome[Unit, SqlError] noraise {
  match is_transaction {
    Some(check) =>
      if check(conn) {
        conn.execute_unprepared("ROLLBACK", []).map(_ => ())
      } else {
        Success(())
      }
    None =>
      match conn.execute_unprepared("ROLLBACK", []) {
        Success(_) => Success(())
        Failure(e) | FailureWithCleanup(e, _) =>
          if is_no_transaction_error(e) {
            Success(())
          } else {
            Failure(e)
          }
        other => relay(other)
      }
  }
}

///|
/// Builds shared-connection acquirers for a SQLite driver (Effect
/// `SqlClient.makeSqliteAcquirers`).
///
/// `connection` is the single session every statement and transaction leases.
/// Access is serialized with an internal semaphore of one permit. Pass
/// `is_transaction` when the driver can report whether a transaction is open.
pub fn SqlClient::make_sqlite_acquirers(
  connection~ : SqlConnection,
  is_transaction? : (SqlConnection) -> Bool,
) -> SqliteAcquirers {
  let semaphore = @Async.MultiSemaphore::new(1)
  let poisoned : Ref[SqlError?] = { val: None, }
  let lease : SqlAcquirer = async fn(scope) noraise {
    if @async.is_being_cancelled() {
      return Interrupted(UserRequested("SQLite acquire cancelled"))
    }
    match semaphore.take_scoped(scope, 1) {
      Ok(_) => ()
      Err(msg) =>
        if msg.contains("cancelled") {
          return Interrupted(UserRequested(msg))
        } else {
          return Failure(SqlError::connection(msg, operation="acquire"))
        }
    }
    match poisoned.val {
      None => Success(connection)
      Some(prev) =>
        match sqlite_rollback(connection, is_transaction) {
          Success(_) => {
            poisoned.val = None
            Success(connection)
          }
          Failure(e) | FailureWithCleanup(e, _) => {
            let wrapped = SqlError::connection(
              "SQLite connection cannot be reused after failed COMMIT cleanup",
              operation="rollback",
              cause=e.message(),
            )
            poisoned.val = Some(wrapped)
            ignore(prev)
            Failure(wrapped)
          }
          other => relay(other)
        }
    }
  }
  let on_commit_failure : async (SqlConnection) -> @Concurrent.Outcome[
    Unit,
    SqlError,
  ] noraise = async fn(conn) noraise {
    match sqlite_rollback(conn, is_transaction) {
      Success(_) => Success(())
      Failure(e) | FailureWithCleanup(e, _) => {
        poisoned.val = Some(
          SqlError::connection(
            "SQLite connection cannot be reused after failed COMMIT cleanup",
            operation="rollback",
            cause=e.message(),
          ),
        )
        Failure(e)
      }
      other => relay(other)
    }
  }
  {
    acquirer: lease,
    transaction_acquirer: lease,
    on_commit_failure,
    is_transaction,
  }
}
