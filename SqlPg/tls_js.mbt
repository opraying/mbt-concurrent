/// - **Overlay**: raii-async — js PostgreSQL transport stub: the js target has no TCP sockets, so connecting fails with a connection error.

///|
#warnings("-unused_async")
/// Opening a PostgreSQL transport is unsupported on the js target (no TCP sockets);
/// this always fails with a connection error. Inject a `PgTransport` to use the
/// protocol over another byte stream.
pub async fn default_transport(
  config : PgConfig,
) -> @Concurrent.Outcome[PgSocket, @Sql.SqlError] noraise {
  ignore(config)
  Failure(
    @Sql.SqlError::connection(
      "PostgreSQL TCP connections are not supported on the js target",
      operation="connect",
    ),
  )
}
