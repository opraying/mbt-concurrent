/// - **Overlay**: raii-async — Effect-v4 `SqliteClient`: a single serialized `@Sql.SqlClient` over a host-engine SQLite connection, with `make`, `make_memory`, `scoped`, `layer`, and `layer_config`.

///|
/// A SQLite client (Effect `SqliteClient`): an `@Sql.SqlClient` (sqlite compiler,
/// transactions with `BEGIN IMMEDIATE` on writable databases, streaming) over one
/// serialized host-engine connection.
///
/// A client returned to a `with_transaction` callback is bound to that transaction:
/// its statements run on the same connection.
pub struct SqliteClient {
  priv sql : @Sql.SqlClient
  priv config : SqliteConfig
  priv db : EngineDb
  priv cache : PrepareCache
  priv closed : Ref[Bool]
}

///|
/// Why `SqliteClient::layer_config` failed (Effect `Config.ConfigError | SqlError`):
/// the configuration could not be loaded, or the client could not be opened.
#derive(Eq, @debug.Debug)
pub(all) suberror SqliteLayerError {
  /// Loading the configuration failed (missing or invalid values).
  Config(@Config.ConfigError)
  /// Opening the client failed.
  Sql(@Sql.SqlError)
}

///|
/// A one-line description of the failure.
pub fn SqliteLayerError::message(self : SqliteLayerError) -> String {
  match self {
    Config(e) => "invalid SQLite configuration: " + e.pretty()
    Sql(e) => e.message()
  }
}

///|
pub impl Show for SqliteLayerError with fn output(self, logger) {
  match self {
    Config(e) => logger.write_string("SqliteLayerError.Config(\{e})")
    Sql(e) => logger.write_string("SqliteLayerError.Sql(\{e})")
  }
}

///|
let sqlite_client_tag : @Layer.ServiceTag[SqliteClient] = @Layer.ServiceTag::new(
  "@effect/sql-sqlite/SqliteClient",
)

///|
/// The service tag of `SqliteClient` (Effect `SqliteClient.SqliteClient`). The
/// client's layers provide it together with `@Sql.SqlClient::tag()`.
pub fn SqliteClient::tag() -> @Layer.ServiceTag[SqliteClient] {
  sqlite_client_tag
}

///|
/// The host backend of this build: `"native"` (vendored SQLite 3.49.1), `"wasm"`
/// (moonrun `moonbitlang/sqlite` host imports), or `"js"` (Node.js `node:sqlite`).
pub fn engine_name() -> String {
  engine_target()
}

///|
/// The engine version string (`sqlite3_libversion` on native, `"moonrun-host"`
/// on wasm, `"node:sqlite"` on js).
pub fn engine_version_string() -> String {
  engine_version()
}

///|
fn is_pragma_host_denied(err : EngineError) -> Bool {
  err.code == 23 // SQLITE_AUTH: some hosts (moonrun) block PRAGMA.
}

///|
fn configure_connection(
  db : EngineDb,
  config : SqliteConfig,
) -> Unit raise @Sql.SqlError {
  let ms = busy_timeout_ms(config.busy_timeout)
  match engine_pragma(db, "PRAGMA busy_timeout = " + ms.to_string()) {
    Ok(_) => ()
    Err(e) =>
      if is_pragma_host_denied(e) {
        ()
      } else {
        raise e.to_sql_error("connect")
      }
  }
  if !config.disable_wal && !config.read_only {
    match engine_pragma(db, "PRAGMA journal_mode = WAL") {
      Ok(_) => ()
      Err(e) =>
        if is_pragma_host_denied(e) || config.filename == ":memory:" {
          ()
        } else {
          raise e.to_sql_error("connect")
        }
    }
  }
}

///|
fn open_client(config : SqliteConfig) -> SqliteClient raise @Sql.SqlError {
  let db = match engine_open(config.filename, config.read_only) {
    Ok(db) => db
    Err(e) => raise e.to_sql_error("connect")
  }
  errdefer ignore(engine_close(db))
  configure_connection(db, config)
  let cache = PrepareCache::new(config.prepare_cache_size)
  let closed : Ref[Bool] = { val: false, }
  let execute : @Sql.SqlExecute = fn(sql, params, prepared) {
    if closed.val || !engine_is_open(db) {
      return Failure(
        @Sql.SqlError::connection(
          "SQLite database is closed",
          operation="execute",
        ),
      )
    }
    match engine_run(db, sql, params[:], cache~, use_cache=prepared) {
      Ok(r) => Success(r)
      Err(e) => Failure(e.to_sql_error("execute"))
    }
  }
  let conn = @Sql.SqlConnection::make(execute~, is_open=() => {
    !closed.val && engine_is_open(db)
  })
  let acq = @Sql.SqlClient::make_sqlite_acquirers(connection=conn, is_transaction=_ => {
    engine_is_transaction(db)
  })
  let compiler = match config.transform_query_names {
    Some(f) => @Sql.Compiler::sqlite(transform=f)
    None => @Sql.Compiler::sqlite()
  }
  let transform_rows = match config.transform_result_names {
    Some(f) => {
      let t = @Sql.default_transforms(f)
      Some(fn(rows : ArrayView[@Sql.Row]) { t.array(rows) })
    }
    None => None
  }
  let attrs : Array[(String, String)] = [
    ("db.system.name", "sqlite"),
    ("db.namespace", config.filename),
  ]
  for pair in config.span_attributes {
    attrs.push(pair)
  }
  let begin = if config.read_only { "BEGIN" } else { "BEGIN IMMEDIATE" }
  let sql = @Sql.SqlClient::make(
    acquirer=acq.acquirer,
    transaction_acquirer=acq.transaction_acquirer,
    compiler~,
    driver="sqlite",
    transform_rows?,
    span_attributes=attrs[:],
    begin~,
    on_commit_failure=acq.on_commit_failure,
    release_savepoint=name => "RELEASE SAVEPOINT " + name,
    is_transaction?=acq.is_transaction,
  )
  { sql, config, db, cache, closed, }
}

///|
/// Opens a client from `config` (Effect `SqliteClient.make`). Access is serialized
/// through one connection. Writable clients use `BEGIN IMMEDIATE` and enable WAL
/// unless `disable_wal` is set. The caller must `close` the client, or use `scoped`
/// / the layers so the connection is closed with a scope.
pub fn SqliteClient::make(
  config : SqliteConfig,
) -> SqliteClient raise @Sql.SqlError {
  open_client(config)
}

///|
/// `make` for an in-memory database (`filename = ":memory:"`).
pub fn SqliteClient::make_memory(
  disable_wal~ : Bool = false,
  prepare_cache_size~ : Int32 = 200,
  busy_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(5L),
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  span_attributes~ : ArrayView[(String, String)] = [],
) -> SqliteClient raise @Sql.SqlError {
  SqliteClient::make(
    SqliteConfig::memory(
      disable_wal~,
      prepare_cache_size~,
      busy_timeout~,
      transform_query_names?,
      transform_result_names?,
      span_attributes~,
    ),
  )
}

///|
/// Closes the database and evicts any cached prepared statements.
pub fn SqliteClient::close(self : SqliteClient) -> Unit raise @Sql.SqlError {
  if self.closed.val {
    return
  }
  self.cache.clear()
  match engine_close(self.db) {
    Ok(_) => self.closed.val = true
    Err(e) => {
      self.closed.val = true
      raise e.to_sql_error("close")
    }
  }
}

///|
/// Opens a client and closes it when `scope` closes (Effect `SqliteClient.make`
/// with a `Scope`).
pub fn SqliteClient::scoped(
  scope : @Async.AsyncScope,
  config : SqliteConfig,
) -> @Concurrent.Outcome[SqliteClient, @Sql.SqlError] {
  let client = SqliteClient::make(config) catch { e => return Failure(e) }
  match
    scope.add_finalizer("SqlSqlite.SqliteClient", _ => {
      try {
        client.close()
        Ok(())
      } catch {
        e => Err(e.message())
      }
    }) {
    Ok(_) => Success(client)
    Err(msg) => {
      client.close() catch {
        _ => ()
      }
      Failure(@Sql.SqlError::connection(msg, operation="connect"))
    }
  }
}

///|
fn client_context(client : SqliteClient) -> @Layer.Context {
  @Layer.Context::make(sqlite_client_tag, client).add(
    @Sql.SqlClient::tag(),
    client.sql,
  )
}

///|
/// A layer from a builder that opens the client in the layer's scope.
fn SqliteClient::layer_from(
  open : async (@Async.AsyncScope) -> @Concurrent.Outcome[
    SqliteClient,
    @Sql.SqlError,
  ] noraise,
) -> @Layer.Layer[@Sql.SqlError] {
  @Layer.Layer::from_context((_input, scope) => {
    open(scope).map(client => client_context(client))
  })
}

///|
/// A layer providing a client under `SqliteClient::tag()` and
/// `@Sql.SqlClient::tag()` (Effect `SqliteClient.layer`). The database is opened
/// when the layer is built and closed when the layer's scope closes.
pub fn SqliteClient::layer(
  config : SqliteConfig,
) -> @Layer.Layer[@Sql.SqlError] {
  SqliteClient::layer_from(scope => SqliteClient::scoped(scope, config))
}

///|
/// `SqliteClient::layer` for an in-memory database.
pub fn SqliteClient::layer_memory(
  disable_wal~ : Bool = false,
  prepare_cache_size~ : Int32 = 200,
  busy_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(5L),
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  span_attributes~ : ArrayView[(String, String)] = [],
) -> @Layer.Layer[@Sql.SqlError] {
  SqliteClient::layer(
    SqliteConfig::memory(
      disable_wal~,
      prepare_cache_size~,
      busy_timeout~,
      transform_query_names?,
      transform_result_names?,
      span_attributes~,
    ),
  )
}

///|
/// `SqliteClient::layer` with the configuration loaded from `config` (Effect
/// `SqliteClient.layerConfig`; build the descriptor with `SqliteConfig::config`).
/// It is read from `config_provider`, else from the `@Layer.config_provider_tag`
/// service of the layer's input, else from the environment. The layer fails with
/// `SqliteLayerError::Config` when the configuration cannot be loaded, or
/// `SqliteLayerError::Sql` when the client cannot be opened.
pub fn SqliteClient::layer_config(
  config : @Config.Config[SqliteConfig],
  config_provider? : @Config.ConfigProvider,
) -> @Layer.Layer[SqliteLayerError] {
  @Layer.Layer::from_context((input, scope) => {
    let provider = match config_provider {
      Some(p) => p
      None =>
        match input.get(@Layer.config_provider_tag) {
          Some(p) => p
          None => @Config.ConfigProvider::from_env()
        }
    }
    let resolved = match config.load(provider) {
      Ok(c) => c
      Err(e) => return Failure(SqliteLayerError::Config(e))
    }
    SqliteClient::scoped(scope, resolved)
    .map(client => client_context(client))
    .map_error(e => SqliteLayerError::Sql(e))
  })
}

///|
/// The SQL client (statements, transactions, streams); bound to the transaction when
/// this client is.
pub fn SqliteClient::sql(self : SqliteClient) -> @Sql.SqlClient {
  self.sql
}

///|
/// The configuration this client was opened with.
pub fn SqliteClient::config(self : SqliteClient) -> SqliteConfig {
  self.config
}

///|
/// Whether this client is bound to an open transaction.
pub fn SqliteClient::in_transaction(self : SqliteClient) -> Bool {
  self.sql.in_transaction()
}

///|
/// Copies the database to `destination` with `VACUUM INTO` (Effect
/// `SqliteClient.backup`). The destination file must not already exist. Page counts
/// are taken from `PRAGMA page_count` on the destination when it can be opened, else
/// `total_pages` is 0 and `remaining_pages` is 0.
pub async fn SqliteClient::backup(
  self : SqliteClient,
  destination : String,
) -> @Concurrent.Outcome[BackupMetadata, @Sql.SqlError] noraise {
  if destination.contains("'") {
    return Failure(
      @Sql.SqlError::unknown(
        "backup destination must not contain a single quote",
        operation="backup",
      ),
    )
  }
  match self.sql.unsafe_("VACUUM INTO '" + destination + "'").raw() {
    Success(_) => ()
    other => return relay_sql(other)
  }
  let pages = try {
    let copy = SqliteClient::make(
      SqliteConfig::make(destination, read_only=true),
    )
    let count = match copy.sql.unsafe_("PRAGMA page_count").values() {
      Success(rows) =>
        match rows {
          [[Int(n)]] => n
          _ => 0L
        }
      _ => 0L
    }
    copy.close() catch {
      _ => ()
    }
    count
  } catch {
    _ => 0L
  }
  Success({ total_pages: pages, remaining_pages: 0L, })
}

///|
/// Metadata returned from `SqliteClient::backup` (Effect `BackupMetadata`).
pub(all) struct BackupMetadata {
  total_pages : Int64
  remaining_pages : Int64
}

///|
fn[A] relay_sql(
  o : @Concurrent.Outcome[A, @Sql.SqlError],
) -> @Concurrent.Outcome[BackupMetadata, @Sql.SqlError] {
  match o {
    Success(_) =>
      @Concurrent.Outcome::Defect({
        message: "relay of a success",
        location: "SqlSqlite.relay_sql",
      })
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}
