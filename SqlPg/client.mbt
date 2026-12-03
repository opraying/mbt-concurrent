/// - **Overlay**: raii-async — Effect-v4 `PgClient`: a pooled `@Sql.SqlClient` over PostgreSQL sessions, with layers (`layer`, `layer_config`, `layer_from`), COPY, raw text values, LISTEN/NOTIFY streams and pg JSON fragments.

///|
/// A PostgreSQL client (Effect `PgClient`): an `@Sql.SqlClient` (pg compiler,
/// transactions, streaming) over a pool of sessions, plus COPY, raw text values and
/// LISTEN/NOTIFY.
///
/// A client returned to a `with_transaction` callback is bound to that transaction:
/// its statements, COPYs and text-value queries run on the transaction's session.
pub struct PgClient {
  priv sql : @Sql.SqlClient
  priv pool : @State.AsyncPool[PgConnection, @Sql.SqlError]
  priv config : PgConfig
  priv transport : PgTransport
  priv random : @Crypto.SecureRandom?
  /// The sessions the pool currently holds, with the `@Sql.SqlConnection` that wraps
  /// each one (shared by every copy of the client).
  priv sessions : Array[(PgConnection, @Sql.SqlConnection)]
}

///|
let pg_client_tag : @Layer.ServiceTag[PgClient] = @Layer.ServiceTag::new(
  "@effect/sql-pg/PgClient",
)

///|
/// The service tag of `PgClient` (Effect `PgClient.PgClient`). The client's layers
/// provide it together with `@Sql.SqlClient::tag()`.
pub fn PgClient::tag() -> @Layer.ServiceTag[PgClient] {
  pg_client_tag
}

///|
fn to_sql_connection(conn : PgConnection) -> @Sql.SqlConnection {
  @Sql.SqlConnection::make(
    execute=(sql, params, prepared) => conn.execute(sql, params, prepared~),
    execute_stream=(sql, params) => conn.stream(sql, params),
    execute_batch=statements => conn.execute_batch(statements),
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
/// (Effect `PgClient.make`). Sessions that are closed, returned inside a transaction,
/// or older than `connection_ttl_ms` are discarded instead of reused; idle sessions
/// above `min_connections` close after `idle_timeout_ms`; waiting for a session is
/// bounded by `acquire_timeout_ms`. `transform_query_names` maps identifiers when
/// compiling, `transform_result_names` maps result column names (nested into JSON
/// when `transform_json`). Use `scoped` or the layers to open `min_connections`
/// sessions eagerly and close the pool with a scope.
pub fn PgClient::make(
  config : PgConfig,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
) -> PgClient {
  let sessions : Array[(PgConnection, @Sql.SqlConnection)] = []
  let max_size = if config.max_connections > 0 {
    config.max_connections
  } else {
    1
  }
  let ttl = config.connection_ttl_ms.to_int64()
  let pool : @State.AsyncPool[PgConnection, @Sql.SqlError] = @State.AsyncPool::make_with_strategy(
    max_size~,
    min_size=if config.min_connections > max_size {
      max_size
    } else {
      config.min_connections
    },
    idle_ttl_ms=config.idle_timeout_ms.to_int64(),
    acquire=() => {
      match PgConnection::connect(config, transport~, random?) {
        Success(conn) => {
          sessions.push((conn, to_sql_connection(conn)))
          Success(conn)
        }
        other => other
      }
    },
    destroy=conn => {
      match sessions.search_by(s => s.0 == conn) {
        Some(i) => ignore(sessions.remove(i))
        None => ()
      }
      conn.close()
    },
    strategy=@State.PoolStrategy::make(on_release=conn => {
      conn.is_open() &&
      conn.transaction_status() == b'I' &&
      (ttl <= 0L || @async.now() - conn.created_at < ttl)
    }),
  )
  let lease = async fn(
    scope : @Async.AsyncScope,
  ) -> @Concurrent.Outcome[@Sql.SqlConnection, @Sql.SqlError] noraise {
    if pool.is_shutdown() {
      return Failure(
        @Sql.SqlError::connection(
          "the PgClient has been closed",
          operation="acquire",
        ),
      )
    }
    let leased = match config.acquire_timeout_ms {
      None => pool.get_scoped(scope)
      Some(ms) => {
        let got = @async.with_timeout_opt(ms, () => pool.get_scoped(scope)) catch {
          _ => None
        }
        match got {
          Some(o) => o
          None if @async.is_being_cancelled() =>
            Interrupted(UserRequested("PgClient acquire cancelled"))
          None =>
            Failure(
              @Sql.SqlError::connection(
                "timed out after \{ms} ms waiting for a pooled PostgreSQL session",
                operation="acquire",
              ),
            )
        }
      }
    }
    match leased {
      Success(conn) =>
        match sessions.search_by(s => s.0 == conn) {
          Some(i) => Success(sessions[i].1)
          None => Success(to_sql_connection(conn))
        }
      other => relay(other)
    }
  }
  let transform_rows = match transform_result_names {
    Some(f) => {
      let t = @Sql.default_transforms(f, nested=transform_json)
      Some((rows : ArrayView[@Sql.Row]) => t.array(rows))
    }
    None => None
  }
  let span_attributes = config.span_attributes.copy()
  span_attributes.push(("db.system.name", "postgresql"))
  span_attributes.push(("server.address", config.host))
  span_attributes.push(("server.port", config.port.to_string()))
  span_attributes.push(("db.namespace", config.database))
  let sql = @Sql.SqlClient::make(
    acquirer=lease,
    compiler=@Sql.Compiler::pg(
      transform?=transform_query_names,
      transform_json~,
    ),
    driver="pg",
    transform_rows?,
    span_attributes~,
    commit=pg_commit,
    on_commit_failure=conn => {
      conn.execute_raw("ROLLBACK", [], prepared=false).map(_ => ())
    },
    release_savepoint=name => "RELEASE SAVEPOINT " + name,
  )
  { sql, pool, config, transport, random, sessions, }
}

///|
/// A client whose pool closes with `scope` (Effect's scoped `PgClient.make`). Opens
/// `min_connections` sessions, then fails fast when the server is unreachable or
/// rejects the credentials (it runs `SELECT 1`).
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
  ignore(client.pool.preallocate())
  match client.sql.unsafe_("SELECT 1").execute() {
    Success(_) => Success(client)
    other => relay(other)
  }
}

///|
/// A layer providing the client built by `acquire` under both `PgClient::tag()` and
/// `@Sql.SqlClient::tag()` (Effect `PgClient.layerFrom`). `acquire` receives the
/// layer's scope; whatever it registers there (such as the pool shutdown of
/// `PgClient::scoped`) runs when the layer is released.
pub fn PgClient::layer_from(
  acquire : async (@Async.AsyncScope) -> @Concurrent.Outcome[
    PgClient,
    @Sql.SqlError,
  ],
) -> @Layer.Layer[@Sql.SqlError] {
  @Layer.Layer::from_context((_, scope) => {
    acquire(scope).map(client => {
      @Layer.Context::make(pg_client_tag, client).add(
        @Sql.SqlClient::tag(),
        client.sql,
      )
    })
  })
}

///|
/// A layer providing a pooled client under `PgClient::tag()` and
/// `@Sql.SqlClient::tag()` (Effect `PgClient.layer`). The pool is opened when the
/// layer is built (it fails when the server cannot be reached; see `scoped`) and
/// shut down, closing every session, when the layer's scope closes.
pub fn PgClient::layer(
  config : PgConfig,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
) -> @Layer.Layer[@Sql.SqlError] {
  PgClient::layer_from(scope => {
    PgClient::scoped(
      scope,
      config,
      transport~,
      random?,
      transform_query_names?,
      transform_result_names?,
      transform_json~,
    )
  })
}

///|
/// `PgClient::layer` with the configuration loaded from `config` (Effect
/// `PgClient.layerConfig`; build the descriptor with `PgConfig::config`). It is read
/// from `config_provider`, else from the `@Layer.config_provider_tag` service of the
/// layer's input, else from the environment. A configuration error fails the layer
/// with a `ConnectionError` whose operation is `"config"`.
pub fn PgClient::layer_config(
  config : @Config.Config[PgConfig],
  config_provider? : @Config.ConfigProvider,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
) -> @Layer.Layer[@Sql.SqlError] {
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
      Err(e) =>
        return Failure(
          @Sql.SqlError::connection(
            "invalid PostgreSQL configuration: " + e.pretty(),
            operation="config",
          ),
        )
    }
    PgClient::scoped(
      scope,
      resolved,
      transport~,
      random?,
      transform_query_names?,
      transform_result_names?,
      transform_json~,
    ).map(client => {
      @Layer.Context::make(pg_client_tag, client).add(
        @Sql.SqlClient::tag(),
        client.sql,
      )
    })
  })
}

///|
/// The SQL client (statements, transactions, streams); bound to the transaction when
/// this client is.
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
/// Pool statistics (Effect `PgClient.poolStats`).
pub fn PgClient::stats(self : PgClient) -> @State.PoolStats {
  self.pool.stats()
}

///|
/// Closes every pooled session.
pub async fn PgClient::close(self : PgClient) -> Unit noraise {
  ignore(self.pool.shutdown())
}

///|
/// Whether this client is bound to an open transaction.
pub fn PgClient::in_transaction(self : PgClient) -> Bool {
  self.sql.in_transaction()
}

///|
/// Runs `f` in a transaction (see `@Sql.SqlClient::with_transaction`); `f` receives a
/// client bound to it, so its COPYs and text-value queries join the transaction too.
pub async fn[A] PgClient::with_transaction(
  self : PgClient,
  f : async (PgClient) -> @Concurrent.Outcome[A, @Sql.SqlError],
  begin? : String,
) -> @Concurrent.Outcome[A, @Sql.SqlError] noraise {
  self.sql.with_transaction(tx => f({ ..self, sql: tx, }), begin?)
}

///|
/// The session behind `conn`, when this client's pool leased it.
fn PgClient::session_of(
  self : PgClient,
  conn : @Sql.SqlConnection,
) -> PgConnection? {
  for s in self.sessions {
    if physical_equal(s.1, conn) {
      return Some(s.0)
    }
  }
  None
}

///|
/// Leases a session until `scope` closes (Effect `reserve`); in a transaction it is
/// the transaction's session.
pub async fn PgClient::reserve(
  self : PgClient,
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[PgConnection, @Sql.SqlError] noraise {
  match self.sql.reserve(scope) {
    Success(conn) =>
      match self.session_of(conn) {
        Some(session) => Success(session)
        None =>
          Failure(
            @Sql.SqlError::unknown(
              "the reserved connection does not belong to this PgClient",
              operation="reserve",
            ),
          )
      }
    other => relay(other)
  }
}

///|
/// Runs `f` on a session leased for the call (the transaction's when bound).
async fn[A] PgClient::with_session(
  self : PgClient,
  f : async (PgConnection) -> @Concurrent.Outcome[A, @Sql.SqlError] noraise,
) -> @Concurrent.Outcome[A, @Sql.SqlError] noraise {
  @Async.AsyncScope::new().use_(scope => {
    match self.reserve(scope) {
      Success(session) => f(session)
      other => relay(other)
    }
  })
}

///|
/// Runs one statement and returns field metadata and positional rows of raw text
/// values, bypassing codecs and row transforms (Effect `PgClient.queryTextValues`).
/// Runs on the transaction's session when the client is bound to one.
pub async fn PgClient::query_text_values(
  self : PgClient,
  sql : String,
  params~ : ArrayView[@Sql.SqlValue] = [],
) -> @Concurrent.Outcome[PgTextResult, @Sql.SqlError] noraise {
  let params = params.to_owned()
  self.with_session(session => session.query_text_values(sql, params))
}

///|
/// Runs `COPY ... FROM STDIN` fed from `source` on a pooled session (the
/// transaction's when bound) and returns the number of rows copied; see
/// `PgConnection::copy_from` for backpressure, limits and CopyFail.
pub async fn PgClient::copy_from(
  self : PgClient,
  sql : String,
  source : @Stream.Stream[Bytes, @Sql.SqlError],
) -> @Concurrent.Outcome[Int64, @Sql.SqlError] noraise {
  self.with_session(session => session.copy_from(sql, source))
}

///|
/// `copy_from` fed from rows, each encoded with `encode_copy_text_row` (for the text
/// format, `COPY ... FROM STDIN` without format options).
pub async fn PgClient::copy_from_rows(
  self : PgClient,
  sql : String,
  rows : @Stream.Stream[Array[@Sql.SqlValue], @Sql.SqlError],
) -> @Concurrent.Outcome[Int64, @Sql.SqlError] noraise {
  self.copy_from(sql, rows.map(row => encode_copy_text_row(row)))
}

///|
/// Streams the output of `COPY ... TO STDOUT` from a session leased for as long as
/// the stream runs (the transaction's when bound); see `PgConnection::copy_to`.
pub fn PgClient::copy_to(
  self : PgClient,
  sql : String,
) -> @Stream.Stream[Bytes, @Sql.SqlError] {
  @Stream.Stream::unwrap_scoped(scope => {
    self.reserve(scope).map(session => session.copy_to(sql))
  })
}

///|
/// `copy_to` parsed with `parse_copy_text_row` (for the text format): each row's raw
/// column texts, `None` for NULL.
pub fn PgClient::copy_to_rows(
  self : PgClient,
  sql : String,
) -> @Stream.Stream[Array[String?], @Sql.SqlError] {
  self
  .copy_to(sql)
  .map_array_async(lines => {
    let out : Array[Array[String?]] = []
    for line in lines {
      out.push(parse_copy_text_row(line)) catch {
        e => return Failure(e)
      }
    }
    Success(out)
  })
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
