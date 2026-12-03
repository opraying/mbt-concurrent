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
  /// Runs after every checkout (Effect `onAcquire`).
  priv on_acquire : PgAcquireHook?
  /// Retries a checkout that fails to open a session (Effect
  /// `connectRetrySchedule`).
  priv connect_retry : @Schedule.StepSchedule[Int64, @Sql.SqlError]?
  /// One session for the client's lifetime (`make_client`).
  priv single : Bool
}

///|
/// A hook run after each checkout of a session (Effect `PgClientConfig.onAcquire`).
/// It receives the scope of that acquisition: finalizers it adds run when the
/// statement, stream, transaction, reservation or listener that checked the session
/// out ends.
pub type PgAcquireHook = async (@Async.AsyncScope) -> Unit noraise

///|
/// Why `PgClient::layer_config` failed (Effect `Config.ConfigError | SqlError`):
/// the configuration could not be loaded, or the client could not be opened.
#derive(Eq, @debug.Debug)
pub(all) suberror PgLayerError {
  /// Loading the configuration failed (missing or invalid values, including a URL
  /// that is not a PostgreSQL URL).
  Config(@Config.ConfigError)
  /// Opening the client failed.
  Sql(@Sql.SqlError)
}

///|
/// A one-line description of the failure.
pub fn PgLayerError::message(self : PgLayerError) -> String {
  match self {
    Config(e) => "invalid PostgreSQL configuration: " + e.pretty()
    Sql(e) => e.message()
  }
}

///|
pub impl Show for PgLayerError with fn output(self, logger) {
  match self {
    Config(e) => logger.write_string("PgLayerError.Config(\{e})")
    Sql(e) => logger.write_string("PgLayerError.Sql(\{e})")
  }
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
/// `stream_session`, when given, opens a separate session for each stream, closed
/// when the stream ends (`make_client(acquire_for_stream=true)`).
fn to_sql_connection(
  conn : PgConnection,
  stream_session? : async () -> @Concurrent.Outcome[PgConnection, @Sql.SqlError] noraise,
) -> @Sql.SqlConnection {
  @Sql.SqlConnection::make(
    execute=(sql, params, prepared) => conn.execute(sql, params, prepared~),
    execute_stream=(sql, params) => {
      guard stream_session is Some(open) else {
        return conn.stream(sql, params)
      }
      @Stream.Stream::unwrap_scoped(scope => {
        match open() {
          Success(own) => {
            match
              scope.add_finalizer("SqlPg.PgClient stream session", _ => {
                own.close()
                Ok(())
              }) {
              Ok(_) => ()
              Err(msg) => {
                own.close()
                return Failure(
                  @Sql.SqlError::connection(msg, operation="stream"),
                )
              }
            }
            Success(own.stream(sql, params))
          }
          other => relay(other)
        }
      })
    },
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
///
/// `on_acquire` runs after each checkout (Effect `onAcquire`): once per statement or
/// stream outside a transaction, and once per `with_transaction`, `reserve`,
/// `listen` and `notify`; see `PgAcquireHook`. Keep it cheap: it runs while the
/// session is held.
///
/// `connect_retry` retries a checkout that fails to open a session while the error
/// is retryable (Effect `connectRetrySchedule`): a refused or broken connection,
/// a connect timeout or SQLSTATE class 08. Authentication failures are not retried,
/// and statements and transaction bodies are never replayed. `acquire_timeout_ms`
/// bounds the retries and their delays, so bound the schedule or set it.
pub fn PgClient::make(
  config : PgConfig,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
  on_acquire? : PgAcquireHook,
  connect_retry? : @Schedule.StepSchedule[Int64, @Sql.SqlError],
) -> PgClient {
  PgClient::build(
    config,
    transport,
    random,
    transform_query_names,
    transform_result_names,
    transform_json,
    on_acquire,
    connect_retry,
    None,
    false,
  )
}

///|
/// The client of `make` (`single` is None) and `make_client` (`single` is its
/// one session, handed to the pool once).
fn PgClient::build(
  config : PgConfig,
  transport : PgTransport,
  random : @Crypto.SecureRandom?,
  transform_query_names : ((String) -> String)?,
  transform_result_names : ((String) -> String)?,
  transform_json : Bool,
  on_acquire : PgAcquireHook?,
  connect_retry : @Schedule.StepSchedule[Int64, @Sql.SqlError]?,
  single : PgConnection?,
  acquire_for_stream : Bool,
) -> PgClient {
  let sessions : Array[(PgConnection, @Sql.SqlConnection)] = []
  let max_size = if single is Some(_) {
    1
  } else if config.max_connections > 0 {
    config.max_connections
  } else {
    1
  }
  let min_size = if single is Some(_) {
    1
  } else if config.min_connections > max_size {
    max_size
  } else {
    config.min_connections
  }
  let ttl = if single is Some(_) {
    0L
  } else {
    config.connection_ttl_ms.to_int64()
  }
  let stream_session = if acquire_for_stream {
    Some(async fn() -> @Concurrent.Outcome[PgConnection, @Sql.SqlError] noraise {
      PgConnection::connect(config, transport~, random?)
    })
  } else {
    None
  }
  let pending : Ref[PgConnection?] = { val: single, }
  let pool : @State.AsyncPool[PgConnection, @Sql.SqlError] = @State.AsyncPool::make_with_strategy(
    max_size~,
    min_size~,
    idle_ttl_ms=if single is Some(_) {
      0L
    } else {
      config.idle_timeout_ms.to_int64()
    },
    acquire=() => {
      let opened : @Concurrent.Outcome[PgConnection, @Sql.SqlError] = if single
        is Some(_) {
        match pending.val {
          Some(conn) => {
            pending.val = None
            Success(conn)
          }
          None =>
            Failure(
              @Sql.SqlError::connection(
                "the PgClient's session has closed",
                operation="acquire",
              ),
            )
        }
      } else {
        PgConnection::connect(config, transport~, random?)
      }
      match opened {
        Success(conn) => {
          sessions.push((conn, to_sql_connection(conn, stream_session?)))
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
  let checkout = async fn(
    scope : @Async.AsyncScope,
  ) -> @Concurrent.Outcome[PgConnection, @Sql.SqlError] noraise {
    match connect_retry {
      None => pool.get_scoped(scope)
      Some(schedule) =>
        @Schedule.retry_while(
          schedule,
          e => e.is_retryable() && !pool.is_shutdown(),
          () => pool.get_scoped(scope),
        )
    }
  }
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
      None => checkout(scope)
      Some(ms) => {
        let got = @async.with_timeout_opt(ms, () => checkout(scope)) catch {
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
      Success(conn) => {
        if on_acquire is Some(hook) {
          hook(scope)
        }
        match sessions.search_by(s => s.0 == conn) {
          Some(i) => Success(sessions[i].1)
          None => Success(to_sql_connection(conn, stream_session?))
        }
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
  {
    sql,
    pool,
    config,
    transport,
    random,
    sessions,
    on_acquire,
    connect_retry,
    single: single is Some(_),
  }
}

///|
/// A client whose pool closes with `scope` (Effect's scoped `PgClient.make`). Opens
/// `min_connections` sessions, then fails fast when the server is unreachable or
/// rejects the credentials (it runs `SELECT 1`, retried by `connect_retry` when
/// given). The options are those of `make`.
pub async fn PgClient::scoped(
  scope : @Async.AsyncScope,
  config : PgConfig,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
  on_acquire? : PgAcquireHook,
  connect_retry? : @Schedule.StepSchedule[Int64, @Sql.SqlError],
) -> @Concurrent.Outcome[PgClient, @Sql.SqlError] noraise {
  let client = PgClient::make(
    config,
    transport~,
    random?,
    transform_query_names?,
    transform_result_names?,
    transform_json~,
    on_acquire?,
    connect_retry?,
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
/// A client over one session, opened now and closed with `scope` (Effect
/// `PgClient.makeClient`). Statements, transactions and streams take turns on that
/// session; with `acquire_for_stream` every stream opens a separate session instead,
/// closed when the stream ends. `stats` always reports the session as in use (idle
/// 0, in use 1, min and max 1). When the session breaks the client fails its
/// statements: it never reconnects. `listen` uses its own session, as for a pooled
/// client. Fails when the session cannot be opened (no retry: `connect_retry` is a
/// pool option). `config`'s pool settings (`max_connections`, `min_connections`,
/// `idle_timeout_ms`, `connection_ttl_ms`) are ignored; `acquire_timeout_ms` bounds
/// the wait for the session. The other options are those of `make`.
pub async fn PgClient::make_client(
  scope : @Async.AsyncScope,
  config : PgConfig,
  acquire_for_stream~ : Bool = false,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
  on_acquire? : PgAcquireHook,
) -> @Concurrent.Outcome[PgClient, @Sql.SqlError] noraise {
  let conn = match PgConnection::connect(config, transport~, random?) {
    Success(conn) => conn
    other => return relay(other)
  }
  let client = PgClient::build(
    config,
    transport,
    random,
    transform_query_names,
    transform_result_names,
    transform_json,
    on_acquire,
    None,
    Some(conn),
    acquire_for_stream,
  )
  match
    scope.add_finalizer("SqlPg.PgClient", _ => {
      client.close()
      Ok(())
    }) {
    Ok(_) => ()
    Err(msg) => {
      client.close()
      conn.close()
      return Defect({ message: msg, location: "PgClient::make_client", })
    }
  }
  ignore(client.pool.preallocate())
  Success(client)
}

///|
/// A layer providing the client built by `acquire` under both `PgClient::tag()` and
/// `@Sql.SqlClient::tag()` (Effect `PgClient.layerFrom`). `acquire` receives the
/// layer's scope; whatever it registers there (such as the pool shutdown of
/// `PgClient::scoped`, or the session of `PgClient::make_client`) runs when the
/// layer is released.
pub fn[E] PgClient::layer_from(
  acquire : async (@Async.AsyncScope) -> @Concurrent.Outcome[PgClient, E],
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((_, scope) => {
    acquire(scope).map(client => client_context(client))
  })
}

///|
fn client_context(client : PgClient) -> @Layer.Context {
  @Layer.Context::make(pg_client_tag, client).add(
    @Sql.SqlClient::tag(),
    client.sql,
  )
}

///|
/// A layer providing a pooled client under `PgClient::tag()` and
/// `@Sql.SqlClient::tag()` (Effect `PgClient.layer`). The pool is opened when the
/// layer is built (it fails when the server cannot be reached; see `scoped`) and
/// shut down, closing every session, when the layer's scope closes. The options are
/// those of `make`.
pub fn PgClient::layer(
  config : PgConfig,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
  on_acquire? : PgAcquireHook,
  connect_retry? : @Schedule.StepSchedule[Int64, @Sql.SqlError],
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
      on_acquire?,
      connect_retry?,
    )
  })
}

///|
/// `PgClient::layer` with the configuration loaded from `config` (Effect
/// `PgClient.layerConfig`; build the descriptor with `PgConfig::config`). It is read
/// from `config_provider`, else from the `@Layer.config_provider_tag` service of the
/// layer's input, else from the environment. As in Effect, the layer fails with
/// either error: `PgLayerError::Config` when the configuration cannot be loaded
/// (nothing is connected then), `PgLayerError::Sql` when the client cannot be
/// opened.
pub fn PgClient::layer_config(
  config : @Config.Config[PgConfig],
  config_provider? : @Config.ConfigProvider,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  transform_json~ : Bool = true,
  on_acquire? : PgAcquireHook,
  connect_retry? : @Schedule.StepSchedule[Int64, @Sql.SqlError],
) -> @Layer.Layer[PgLayerError] {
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
      Err(e) => return Failure(PgLayerError::Config(e))
    }
    PgClient::scoped(
      scope,
      resolved,
      transport~,
      random?,
      transform_query_names?,
      transform_result_names?,
      transform_json~,
      on_acquire?,
      connect_retry?,
    )
    .map(client => client_context(client))
    .map_error(e => PgLayerError::Sql(e))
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
/// Pool statistics (Effect `PgClient.poolStats`). A client from `make_client` holds
/// its one session for its lifetime, so it always reports idle 0, in use 1, nothing
/// creating or waiting, and min and max 1 (the totals still count).
pub fn PgClient::stats(self : PgClient) -> @State.PoolStats {
  let stats = self.pool.stats()
  if self.single {
    {
      ..stats,
      idle: 0,
      in_use: 1,
      creating: 0,
      pending_waiters: 0,
      min_size: 1,
      max_size: 1,
    }
  } else {
    stats
  }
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
/// Opens the session of a listener (retried by `connect_retry` when given).
async fn PgClient::listen_session(
  self : PgClient,
) -> @Concurrent.Outcome[PgConnection, @Sql.SqlError] noraise {
  let connect = async fn() -> @Concurrent.Outcome[PgConnection, @Sql.SqlError] noraise {
    PgConnection::connect(
      self.config,
      transport=self.transport,
      random?=self.random,
    )
  }
  match self.connect_retry {
    None => connect()
    Some(schedule) =>
      @Schedule.retry_while(schedule, e => e.is_retryable(), () => connect())
  }
}

///|
/// The notifications sent on `channel` (Effect `PgClient.listen`): each carries the
/// channel, the payload and the process id of the notifying backend
/// (Effect `PgConnection.Notification`). Each stream uses its own session outside
/// the pool, which closes when the stream ends; a failed session fails the stream.
/// `on_acquire` runs once the session is open (its finalizers run when the stream
/// ends). Channel names longer than PostgreSQL's 63-byte identifier limit are
/// rejected instead of being truncated.
pub fn PgClient::listen(
  self : PgClient,
  channel : String,
) -> @Stream.Stream[Notification, @Sql.SqlError] {
  @Stream.Stream::callback(emitter => {
    check_channel(channel) catch {
      e => {
        emitter.fail(e)
        return
      }
    }
    let conn = match self.listen_session() {
      Success(c) => c
      Failure(e) | FailureWithCleanup(e, _) => {
        emitter.fail(e)
        return
      }
      _ => return
    }
    let scope = @Async.AsyncScope::new()
    defer {
      conn.broken = true
      conn.socket.close()
      @async.protect_from_cancel(() => {
        ignore(scope.close_sequential(Succeeded, 5000))
      }) catch {
        _ => ()
      }
    }
    if self.on_acquire is Some(hook) {
      hook(scope)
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
        Success(n) => if n.channel == channel && !emitter.emit(n) { break }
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
