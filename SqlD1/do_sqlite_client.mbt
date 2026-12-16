///|
/// Opaque handle to Cloudflare Durable Object SQLite (`ctx.storage.sql`).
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
/// Service tag for `DoSqliteClient`.
pub fn DoSqliteClient::tag() -> @Layer.ServiceTag[DoSqliteClient] {
  do_sqlite_client_tag
}

///|
/// Builds an `@Sql.SqlConnection` over Cloudflare DO `ctx.storage.sql`.
pub fn DoSqliteClient::make_connection(
  handle : DoSqliteHandle,
) -> @Sql.SqlConnection {
  let execute : async (String, Array[@Sql.SqlValue], Bool) -> @Concurrent.Outcome[
    @Sql.SqlResult,
    @Sql.SqlError,
  ] noraise = async fn(sql, params, _prepared) noraise {
    raw_do_sqlite_execute(handle.raw, sql, params)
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
  let sql = build_sqlite_client(
    conn,
    "cloudflare-do-sqlite",
    config.database_name,
    config.transform_query_names,
    config.transform_result_names,
    config.span_attributes,
    "Cloudflare Durable Object SQLite forbids SQL BEGIN/COMMIT via exec(); use DoSqliteClient::transaction_sync(...) instead",
  )
  { raw: handle.raw, sql, config, conn, }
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
