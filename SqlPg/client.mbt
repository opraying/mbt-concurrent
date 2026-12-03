/// - **Overlay**: raii-async — Effect-v4 `PgClient`: a pooled `@Sql.SqlClient` over PostgreSQL sessions, with LISTEN/NOTIFY streams and pg JSON fragments.

///|
/// A PostgreSQL client (Effect `PgClient`): an `@Sql.SqlClient` (pg compiler,
/// transactions, streaming) over a pool of sessions, plus LISTEN/NOTIFY.
pub struct PgClient {
  priv sql : @Sql.SqlClient
  priv pool : @State.AsyncPool[PgConnection, @Sql.SqlError]
  priv config : PgConfig
  priv transport : PgTransport
  priv random : @Crypto.SecureRandom?
}

///|
fn to_sql_connection(conn : PgConnection) -> @Sql.SqlConnection {
  @Sql.SqlConnection::make(
    execute=(sql, params, prepared) => conn.execute(sql, params, prepared~),
    execute_stream=(sql, params) => conn.stream(sql, params),
    is_open=() => conn.is_open(),
  )
}

///|
/// COMMIT that fails when the server answers ROLLBACK (the transaction had already
/// failed), as @effect/sql-pg does.
async fn pg_commit(
  conn : @Sql.SqlConnection,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  match conn.execute_raw("COMMIT", [], prepared=false) {
    Success(r) if r.command == "ROLLBACK" =>
      Failure(
        @Sql.SqlError::unknown(
          "COMMIT rolled back: the transaction had already failed",
          operation="commit",
        ),
      )
    Success(_) => Success(())
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// A client over a lazily filled pool of at most `config.max_connections` sessions
/// (Effect `PgClient.make`). Sessions that are closed, or returned inside a
/// transaction, are discarded instead of reused. `transform_query_names` maps
/// identifiers when compiling, `transform_result_names` maps result column names
/// (nested into JSON when `transform_json`).
pub fn PgClient::make(
  config : PgConfig,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
) -> PgClient {
  let pool : @State.AsyncPool[PgConnection, @Sql.SqlError] = @State.AsyncPool::make_with_strategy(
    max_size=if config.max_connections > 0 { config.max_connections } else { 1 },
    acquire=() => PgConnection::connect(config, transport~, random?),
    destroy=conn => conn.close(),
    strategy=@State.PoolStrategy::make(on_release=conn => {
      conn.is_open() && conn.transaction_status() == b'I'
    }),
  )
  let acquirer = async fn(
    scope : @Async.AsyncScope,
  ) -> @Concurrent.Outcome[@Sql.SqlConnection, @Sql.SqlError] noraise {
    pool.get_scoped(scope).map(to_sql_connection)
  }
  let transform_rows = match transform_result_names {
    Some(f) => {
      let t = @Sql.default_transforms(f, nested=transform_json)
      Some((rows : ArrayView[@Sql.Row]) => t.array(rows))
    }
    None => None
  }
  let sql = @Sql.SqlClient::make(
    acquirer~,
    compiler=@Sql.Compiler::pg(
      transform?=transform_query_names,
      transform_json~,
    ),
    driver="pg",
    transform_rows?,
    span_attributes=[
      ("db.system.name", "postgresql"),
      ("server.address", config.host),
      ("server.port", config.port.to_string()),
      ("db.namespace", config.database),
    ],
    commit=pg_commit,
    on_commit_failure=conn => {
      conn.execute_raw("ROLLBACK", [], prepared=false).map(_ => ())
    },
  )
  { sql, pool, config, transport, random, }
}

///|
/// A client whose pool closes with `scope` (Effect's scoped `PgClient.make`). Fails
/// fast when the server is unreachable or rejects the credentials (it runs
/// `SELECT 1`).
pub async fn PgClient::scoped(
  scope : @Async.AsyncScope,
  config : PgConfig,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
) -> @Concurrent.Outcome[PgClient, @Sql.SqlError] noraise {
  let client = PgClient::make(
    config,
    transport~,
    random?,
    transform_query_names?,
    transform_result_names?,
    transform_json~,
  )
  match
    scope.add_finalizer("SqlPg.PgClient", _ => {
      client.close()
      Ok(())
    }) {
    Ok(_) => ()
    Err(msg) => {
      client.close()
      return Defect({ message: msg, location: "PgClient::scoped", })
    }
  }
  match client.sql.unsafe_("SELECT 1").execute() {
    Success(_) => Success(client)
    other => relay(other)
  }
}

///|
/// The SQL client (statements, transactions, streams).
pub fn PgClient::sql(self : PgClient) -> @Sql.SqlClient {
  self.sql
}

///|
/// The configuration.
pub fn PgClient::config(self : PgClient) -> PgConfig {
  self.config
}

///|
/// A JSON parameter fragment (Effect `PgClient.json`).
pub fn PgClient::json(self : PgClient, value : Json) -> @Sql.Fragment {
  ignore(self)
  @Sql.pg_json(value)
}

///|
/// Pool statistics.
pub fn PgClient::stats(self : PgClient) -> @State.PoolStats {
  self.pool.stats()
}

///|
/// Closes every pooled session.
pub async fn PgClient::close(self : PgClient) -> Unit noraise {
  ignore(self.pool.shutdown())
}

///|
fn quote_identifier(name : String) -> String {
  "\"" + name.replace_all(old="\"", new="\"\"") + "\""
}

///|
fn check_channel(channel : String) -> Unit raise @Sql.SqlError {
  let len = @utf8.encode(channel).length()
  if len == 0 || len > 63 {
    raise @Sql.SqlError::unknown(
      "channel name must be 1 to 63 bytes, got \{len}",
      operation="listen",
    )
  }
}

///|
/// The payloads sent on `channel` (Effect `PgClient.listen`). Each stream uses its own
/// session outside the pool, which closes when the stream ends; a failed session fails
/// the stream. Channel names longer than PostgreSQL's 63-byte identifier limit are
/// rejected instead of being truncated.
pub fn PgClient::listen(
  self : PgClient,
  channel : String,
) -> @Stream.Stream[String, @Sql.SqlError] {
  @Stream.Stream::callback(emitter => {
    check_channel(channel) catch {
      e => {
        emitter.fail(e)
        return
      }
    }
    let conn = match
      PgConnection::connect(
        self.config,
        transport=self.transport,
        random?=self.random,
      ) {
      Success(c) => c
      Failure(e) | FailureWithCleanup(e, _) => {
        emitter.fail(e)
        return
      }
      _ => return
    }
    defer {
      conn.broken = true
      conn.socket.close()
    }
    match
      conn.execute("LISTEN " + quote_identifier(channel), [], prepared=false) {
      Success(_) => ()
      Failure(e) | FailureWithCleanup(e, _) => {
        emitter.fail(e)
        return
      }
      _ => return
    }
    while true {
      match conn.next_notification() {
        Success(n) =>
          if n.channel == channel && !emitter.emit(n.payload) {
            break
          }
        Failure(e) | FailureWithCleanup(e, _) => {
          emitter.fail(e)
          return
        }
        _ => return
      }
    }
    emitter.end()
  })
}

///|
/// Sends `payload` on `channel` (Effect `PgClient.notify`, via `pg_notify`).
pub async fn PgClient::notify(
  self : PgClient,
  channel : String,
  payload : String,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  check_channel(channel) catch {
    e => return Failure(e)
  }
  self.sql
  .sql(["SELECT pg_notify(", ", ", ")"], [channel, payload])
  .execute()
  .map(_ => ())
}
