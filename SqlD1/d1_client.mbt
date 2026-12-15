///|
/// Opaque handle to a Cloudflare D1 database binding (`env.DB`).
pub struct D1Handle {
  priv raw : RawD1
}

///|
/// Pops a D1 database binding stashed by `PlatformCloudflare` under `id` on `globalThis.__mbtCfBridge`.
pub fn D1Handle::from_handle_id(id : Int32) -> D1Handle {
  { raw: raw_d1_take_bridge(id), }
}

///|
/// Looks up a D1 database binding by name on `globalThis.__mbtCfEnv` or `globalThis`.
pub fn D1Handle::from_global(binding_name : String) -> D1Handle? {
  raw_d1_from_global(binding_name).map(raw => { raw, })
}

///|
/// Cloudflare D1 SQL client backed by `@Sql.SqlClient` (SQLite dialect).
pub struct D1Client {
  priv sql : @Sql.SqlClient
  priv config : D1Config
  priv conn : @Sql.SqlConnection
}

///|
let d1_client_tag : @Layer.ServiceTag[D1Client] = @Layer.ServiceTag::new(
  "@effect/sql-d1/D1Client",
)

///|
/// Service tag for `D1Client`. Layers provide both `D1Client::tag()` and `@Sql.SqlClient::tag()`.
pub fn D1Client::tag() -> @Layer.ServiceTag[D1Client] {
  d1_client_tag
}

///|
/// Builds an `@Sql.SqlConnection` over a Cloudflare D1 handle supporting `execute` and single-roundtrip `execute_batch`.
pub fn D1Client::make_connection(handle : D1Handle) -> @Sql.SqlConnection {
  let execute : async (String, Array[@Sql.SqlValue], Bool) -> @Concurrent.Outcome[
    @Sql.SqlResult,
    @Sql.SqlError,
  ] noraise = async fn(sql, params, _prepared) noraise {
    raw_d1_execute(handle.raw, sql, params)
  }
  let execute_batch : async (Array[(String, Array[@Sql.SqlValue])]) -> @Concurrent.Outcome[
    Array[@Sql.SqlResult],
    @Sql.SqlError,
  ] noraise = async fn(stmts) noraise {
    raw_d1_execute_batch(handle.raw, stmts)
  }
  @Sql.SqlConnection::make(execute~, execute_batch~, is_open=() => {
    raw_d1_is_valid(handle.raw)
  })
}

///|
/// Wraps a Cloudflare D1 handle as a `D1Client`.
pub fn D1Client::make(
  handle : D1Handle,
  config~ : D1Config = D1Config::make(),
) -> D1Client {
  let conn = D1Client::make_connection(handle)
  let sql = build_sqlite_client(
    conn,
    "cloudflare-d1",
    config.database_name,
    config.transform_query_names,
    config.transform_result_names,
    config.span_attributes,
    false,
  )
  { sql, config, conn, }
}

///|
/// Returns the underlying `@Sql.SqlClient`.
pub fn D1Client::sql(self : D1Client) -> @Sql.SqlClient {
  self.sql
}

///|
/// Returns the underlying `@Sql.SqlConnection`.
pub fn D1Client::connection(self : D1Client) -> @Sql.SqlConnection {
  self.conn
}

///|
/// Returns the `D1Config` used by this client.
pub fn D1Client::config(self : D1Client) -> D1Config {
  self.config
}

///|
/// Reports whether this client is bound inside an active transaction scope.
pub fn D1Client::in_transaction(self : D1Client) -> Bool {
  self.sql.in_transaction()
}

///|
/// Builds a `@Layer.Layer[@Sql.SqlError]` providing both `D1Client::tag()` and `@Sql.SqlClient::tag()`.
pub fn D1Client::layer(
  handle : D1Handle,
  config~ : D1Config = D1Config::make(),
) -> @Layer.Layer[@Sql.SqlError] {
  @Layer.Layer::from_context((_input, _scope) => {
    if !raw_d1_is_valid(handle.raw) {
      return Failure(d1_unsupported_error("D1Client", "connect"))
    }
    let client = D1Client::make(handle, config~)
    Success(
      @Layer.Context::make(d1_client_tag, client).add(
        @Sql.SqlClient::tag(),
        client.sql,
      ),
    )
  })
}

///|
/// Builds a `D1Client` layer by looking up `binding_name` from `globalThis.__mbtCfEnv` or `globalThis`.
pub fn D1Client::layer_from_global(
  binding_name~ : String = "DB",
  config~ : D1Config = D1Config::make(database_name=binding_name),
) -> @Layer.Layer[@Sql.SqlError] {
  @Layer.Layer::from_context((_input, _scope) => {
    match D1Handle::from_global(binding_name) {
      Some(handle) => {
        let client = D1Client::make(handle, config~)
        Success(
          @Layer.Context::make(d1_client_tag, client).add(
            @Sql.SqlClient::tag(),
            client.sql,
          ),
        )
      }
      None =>
        Failure(
          @Sql.SqlError::connection(
            "D1 binding '" + binding_name + "' not found",
            operation="connect",
          ),
        )
    }
  })
}
