///|
/// Opaque handle to Cloudflare Durable Object SQLite (`ctx.storage.sql` or `ctx.storage`).
pub struct DoSqliteHandle {
  priv raw : RawDoSqlite
}

///|
/// Pops a DO SQLite handle stashed by `PlatformCloudflare` under `id` on `globalThis.__mbtCfBridge`.
pub fn DoSqliteHandle::from_handle_id(id : Int32) -> DoSqliteHandle {
  { raw: raw_do_sqlite_take_bridge(id), }
}

///|
/// `@Sql.SqlClient` adapter for Cloudflare Durable Object embedded SQLite (`ctx.storage.sql`).
pub struct DoSqliteClient {
  priv raw : RawDoSqlite
  priv sql : @Sql.SqlClient
  priv config : DoSqliteConfig
  priv conn : @Sql.SqlConnection
}

///|
let do_sqlite_client_tag : @Layer.ServiceTag[DoSqliteClient] = @Layer.ServiceTag::new(
  "@effect/sql-do-sqlite/DoSqliteClient",
)

///|
let do_tx_begin_sentinel : String = "\u0000__mbt_do_tx_begin__"

///|
let do_tx_rollback_sentinel : String = "\u0000__mbt_do_tx_rollback__"

///|
let do_tx_savepoint_prefix : String = "\u0000__mbt_do_tx_savepoint:"

///|
let do_tx_release_prefix : String = "\u0000__mbt_do_tx_release:"

///|
let do_tx_rollback_sp_prefix : String = "\u0000__mbt_do_tx_rollback_sp:"

///|
fn empty_tx_control_result() -> @Sql.SqlResult {
  { command: "", rows_affected: 0L, columns: [], rows: [], }
}

///|
fn parse_savepoint_depth(name : String) -> Int32 {
  let prefix = "effect_sql_"
  let suffix = if name.has_prefix(prefix) {
    name[prefix.length():].to_owned()
  } else {
    name
  }
  let mut acc = 0
  let mut saw_digit = false
  for ch in suffix {
    if ch >= '0' && ch <= '9' {
      saw_digit = true
      acc = acc * 10 + (ch.to_int() - '0'.to_int())
    } else {
      break
    }
  }
  if saw_digit && acc > 0 {
    acc
  } else {
    1
  }
}

///|
/// Service tag for `DoSqliteClient`.
pub fn DoSqliteClient::tag() -> @Layer.ServiceTag[DoSqliteClient] {
  do_sqlite_client_tag
}

///|
/// Builds an `@Sql.SqlConnection` over Cloudflare DO `ctx.storage.sql` with async
/// `ctx.storage.transaction(...)` lifecycle control hooks.
pub fn DoSqliteClient::make_connection(
  handle : DoSqliteHandle,
) -> @Sql.SqlConnection {
  let execute : async (String, Array[@Sql.SqlValue], Bool) -> @Concurrent.Outcome[
    @Sql.SqlResult,
    @Sql.SqlError,
  ] noraise = async fn(sql, params, _prepared) noraise {
    if sql == do_tx_begin_sentinel {
      raw_do_sqlite_tx_open(handle.raw, 0).map(_ => empty_tx_control_result())
    } else if sql == do_tx_rollback_sentinel {
      raw_do_sqlite_tx_rollback_and_close(handle.raw, 0).map(_ => {
        empty_tx_control_result()
      })
    } else if sql.has_prefix(do_tx_savepoint_prefix) {
      let name = sql[do_tx_savepoint_prefix.length():].to_owned()
      let depth = parse_savepoint_depth(name)
      raw_do_sqlite_tx_open(handle.raw, depth).map(_ => {
        empty_tx_control_result()
      })
    } else if sql.has_prefix(do_tx_rollback_sp_prefix) {
      let name = sql[do_tx_rollback_sp_prefix.length():].to_owned()
      let depth = parse_savepoint_depth(name)
      raw_do_sqlite_tx_mark_rollback(handle.raw, depth).map(_ => {
        empty_tx_control_result()
      })
    } else if sql.has_prefix(do_tx_release_prefix) {
      let name = sql[do_tx_release_prefix.length():].to_owned()
      let depth = parse_savepoint_depth(name)
      raw_do_sqlite_tx_close(handle.raw, depth).map(_ => {
        empty_tx_control_result()
      })
    } else {
      raw_do_sqlite_execute(handle.raw, sql, params)
    }
  }
  @Sql.SqlConnection::make(execute~, is_open=() => {
    raw_do_sqlite_is_valid(handle.raw)
  })
}

///|
/// Wraps a DO SQLite handle as a `DoSqliteClient`.
pub fn DoSqliteClient::make(
  handle : DoSqliteHandle,
  config~ : DoSqliteConfig = DoSqliteConfig::make(),
) -> DoSqliteClient {
  let conn = DoSqliteClient::make_connection(handle)
  let in_tx = (_conn : @Sql.SqlConnection) => {
    raw_do_sqlite_in_transaction(handle.raw)
  }
  let acq = @Sql.SqlClient::make_sqlite_acquirers(
    connection=conn,
    is_transaction=in_tx,
  )
  let attrs = make_sqlite_span_attrs(
    config.database_name,
    config.span_attributes,
  )
  let compiler = make_sqlite_compiler(config.transform_query_names)
  let transform_rows = make_sqlite_row_transform(config.transform_result_names)
  let sql = @Sql.SqlClient::make(
    acquirer=acq.acquirer,
    transaction_acquirer=acq.transaction_acquirer,
    compiler~,
    driver="cloudflare-do-sqlite",
    transform_rows?,
    span_attributes=attrs,
    begin=do_tx_begin_sentinel,
    commit=async fn(_conn) noraise { raw_do_sqlite_tx_close(handle.raw, 0) },
    rollback=do_tx_rollback_sentinel,
    savepoint=name => do_tx_savepoint_prefix + name,
    release_savepoint=name => do_tx_release_prefix + name,
    rollback_savepoint=name => do_tx_rollback_sp_prefix + name,
    is_transaction=in_tx,
  )
  { raw: handle.raw, sql, config, conn, }
}

///|
/// Runs `f` inside an async Cloudflare Durable Object `ctx.storage.transaction(...)` scope,
/// committing on `Success` and rolling back automatically on `Failure`, `Defect`, or `Interrupted`.
/// Nested calls on the transaction-bound `@Sql.SqlClient` open nested `storage.transaction(...)` levels.
pub async fn[A] DoSqliteClient::with_transaction(
  self : DoSqliteClient,
  f : async (@Sql.SqlClient) -> @Concurrent.Outcome[A, @Sql.SqlError],
) -> @Concurrent.Outcome[A, @Sql.SqlError] noraise {
  self.sql.with_transaction(f)
}

///|
/// `with_transaction` for a callback with its own error type; `lift` embeds transaction `SqlError`s into `E`.
pub async fn[A, E] DoSqliteClient::with_transaction_lift(
  self : DoSqliteClient,
  f : async (@Sql.SqlClient) -> @Concurrent.Outcome[A, E],
  lift~ : (@Sql.SqlError) -> E,
) -> @Concurrent.Outcome[A, E] noraise {
  self.sql.with_transaction_lift(f, lift~)
}

///|
/// Synchronously executes a statement against Durable Object `ctx.storage.sql` (usable inside `transaction_sync`).
pub fn DoSqliteClient::exec_sync(
  self : DoSqliteClient,
  sql : String,
  params~ : ArrayView[@Sql.SqlValue] = [],
) -> @Sql.SqlResult raise @Sql.SqlError {
  raw_do_sqlite_exec_sync(self.raw, sql, params.to_owned())
}

///|
/// Runs `f` inside `ctx.storage.transactionSync(...)`, committing on return and rolling back automatically on error.
pub fn[A] DoSqliteClient::transaction_sync(
  self : DoSqliteClient,
  f : () -> A raise @Sql.SqlError,
) -> A raise @Sql.SqlError {
  raw_do_sqlite_transaction_sync(self.raw, f)
}

///|
/// Returns the underlying `@Sql.SqlClient`.
pub fn DoSqliteClient::sql(self : DoSqliteClient) -> @Sql.SqlClient {
  self.sql
}

///|
/// Returns the underlying `@Sql.SqlConnection`.
pub fn DoSqliteClient::connection(self : DoSqliteClient) -> @Sql.SqlConnection {
  self.conn
}

///|
/// Returns the `DoSqliteConfig` used by this client.
pub fn DoSqliteClient::config(self : DoSqliteClient) -> DoSqliteConfig {
  self.config
}

///|
/// Reports whether this client is inside an active transaction scope.
pub fn DoSqliteClient::in_transaction(self : DoSqliteClient) -> Bool {
  self.sql.in_transaction()
}

///|
/// Builds a `@Layer.Layer[@Sql.SqlError]` providing both `DoSqliteClient::tag()` and `@Sql.SqlClient::tag()`.
pub fn DoSqliteClient::layer(
  handle : DoSqliteHandle,
  config~ : DoSqliteConfig = DoSqliteConfig::make(),
) -> @Layer.Layer[@Sql.SqlError] {
  @Layer.Layer::from_context((_input, _scope) => {
    if !raw_do_sqlite_is_valid(handle.raw) {
      return Failure(d1_unsupported_error("DoSqliteClient", "connect"))
    }
    let client = DoSqliteClient::make(handle, config~)
    Success(
      @Layer.Context::make(do_sqlite_client_tag, client).add(
        @Sql.SqlClient::tag(),
        client.sql,
      ),
    )
  })
}
