/// - **Overlay**: lifecycle — `TodoServer`: start the HTTP service, readiness flip and graceful drain on shutdown or cancellation (SIGTERM/SIGINT).

///|
/// Handle to a running server, handed to `on_listening`.
pub struct TodoServer {
  address : @Http.ServerAddress
  priv state : ServingState
  priv shutdown_requested : @Async.Deferred[Unit, Unit]
  priv draining : @Async.Deferred[Unit, Unit]
}

///|
/// Base URL of the server, e.g. `http://127.0.0.1:41235`.
pub fn TodoServer::url(self : TodoServer) -> String {
  self.address.url()
}

///|
/// Ask the server to shut down gracefully (same path as SIGTERM).
pub fn TodoServer::shutdown(self : TodoServer) -> Unit {
  ignore(self.shutdown_requested.succeed(()))
}

///|
/// Whether shutdown has started (readiness reports 503 from then on).
pub fn TodoServer::is_draining(self : TodoServer) -> Bool {
  self.state.is_draining()
}

///|
/// Wait until shutdown has started: readiness is down and the listener is
/// closed, while requests already in flight are still being served.
pub async fn TodoServer::wait_draining(self : TodoServer) -> Unit noraise {
  ignore(self.draining.wait())
}

///|
/// Serve the application found in `ctx` (see `app_layer`) until
/// `TodoServer::shutdown` is called or the calling fiber is cancelled. Under
/// `@Platform.Runtime::run_main` SIGTERM and SIGINT cancel the main fiber, so
/// both paths run the same graceful shutdown:
///
/// 1. readiness flips to 503 and the listener closes (no new connections);
/// 2. requests in flight get up to `config.shutdown_timeout` to finish (they
///    are answered with `Connection: close`), idle keep-alive connections are
///    closed at once;
/// 3. `serve` returns `Success(())` after `TodoServer::shutdown`; after a
///    cancellation the fiber unwinds instead (the outcome is `Interrupted`).
///    Either way the caller's scope then runs the layer finalizers (OTLP
///    flush, store close).
///
/// `on_listening` is called once the socket is bound (port `0` resolved).
pub async fn serve(
  ctx : @Layer.Context,
  scope : @Async.AsyncScope,
  on_listening? : (TodoServer) -> Unit,
) -> @Concurrent.Outcome[Unit, AppError] noraise {
  let (config, telemetry, store) = match
    (
      require(ctx, AppConfig::tag()),
      require(ctx, Telemetry::tag()),
      require(ctx, TodoStore::tag()),
    ) {
    (Ok(c), Ok(t), Ok(s)) => (c, t, s)
    (Err(e), _, _) | (_, Err(e), _) | (_, _, Err(e)) => return Failure(e)
  }
  let log = telemetry.logger
  if config.auto_migrate {
    match store.migrate() {
      Success(applied) =>
        if !applied.is_empty() {
          log.info("store migrated", annotations=[
            ("versions", applied.map(v => v.to_string()).join(",")),
          ])
        }
      other => return forward(other.map_error(e => StoreFailed(e)))
    }
  }
  let state = ServingState::new()
  let router = http_router(store, telemetry, state)
  let server = match
    @Http.HttpServer::live(
      host=config.host,
      port=config.port,
      options=config.server_options(),
    ) {
    Success(s) => s
    other => return forward(other.map_error(e => ServerFailed(e)))
  }
  let handle : TodoServer = {
    address: server.address(),
    state,
    shutdown_requested: @Async.Deferred::new(),
    draining: @Async.Deferred::new(),
  }
  log.info("listening", annotations=[
    ("url", handle.url()),
    ("data_dir", config.data_dir),
  ])
  if on_listening is Some(notify) {
    notify(handle)
  }
  let served : Ref[@Concurrent.Outcome[Unit, @Http.HttpServerError]] = {
    val: Success(()),
  }
  let stopped : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(g => {
    // The accept loop runs shielded: cancelling this fiber (SIGTERM) must not
    // abort requests in flight. It stops when the server is closed below.
    g.spawn_bg(() => {
      @async.protect_from_cancel(() => {
        served.val = server.serve_router(
          router,
          scope,
          middleware=telemetry.http_middleware(),
        )
        ignore(stopped.succeed(()))
        // The server can also stop on its own (fatal accept error).
        handle.shutdown()
      })
    })
    // Returns on TodoServer::shutdown, or with None once this fiber is
    // cancelled (SIGTERM/SIGINT under Runtime::run_main).
    let _ = @async.handle_cancellation(() => handle.shutdown_requested.wait())
    // `handle_cancellation` cannot revert a cancellation: in a cancelled fiber
    // every later unprotected suspension point unwinds. The drain therefore
    // runs protected; the time it may take is bounded by shutdown_timeout.
    @async.protect_from_cancel(() => {
      state.start_draining()
      log.info("shutdown: draining in-flight requests", annotations=[
        ("timeout", config.shutdown_timeout.format()),
      ])
      server.close()
      ignore(handle.draining.succeed(()))
      ignore(stopped.wait())
      log.info("shutdown complete")
    })
  }) catch {
    err => return Failure(ServerFailed(ServeError("serve task failed: \{err}")))
  }
  match served.val {
    Success(_) | Interrupted(_) | InterruptedWithCleanup(_, _) => Success(())
    other => forward(other.map_error(e => ServerFailed(e)))
  }
}

///|
/// Build the application layers in a fresh scope and `serve` until shutdown;
/// the scope then closes, running layer finalizers in reverse order. This is
/// what the `serve` subcommand runs; tests call it with an in-memory `kv`
/// and an in-memory `log_sink`.
pub async fn run_server(
  config : AppConfig,
  kv? : @Persistence.KeyValueStore,
  log_sink? : (String) -> Unit,
  otlp_client? : @Http.HttpClient,
  on_listening? : (TodoServer) -> Unit,
) -> @Concurrent.Outcome[Unit, AppError] noraise {
  let cleanup_ms = match config.shutdown_timeout.to_millis() {
    Some(ms) if ms > 0L && ms < 600000L => ms.to_int() + 5000
    _ => 15000
  }
  let result : Ref[@Concurrent.Outcome[Unit, AppError]] = { val: Success(()), }
  // Without an explicit sink, logs go through a `LogWriter` (see there).
  let writer = if log_sink is None { Some(LogWriter::new()) } else { None }
  let log_sink = match writer {
    Some(w) => Some(w.sink())
    None => log_sink
  }
  @async.with_task_group(group => {
    if writer is Some(w) {
      group.spawn_bg(() => @async.protect_from_cancel(() => w.run()))
    }
    // Runs on every exit, cancellation included: the writer then drains.
    defer (match writer {
      Some(w) => w.close()
      None => ()
    })
    let (out, cleanup) = @Async.with_async_scope(Sequential, cleanup_ms, scope => {
      let layer = app_layer(config, kv?, log_sink?, otlp_client?, group~)
      match layer.build_scoped(scope) {
        ExitSuccess(ctx) => serve(ctx, scope, on_listening?)
        ExitFailure(cause) => @Concurrent.Outcome::from_cause(cause)
      }
    })
    result.val = if !cleanup.is_empty() && out is Success(_) {
      @Concurrent.Outcome::from_cause(cleanup)
    } else {
      out
    }
  }) catch {
    err => return Failure(ServerFailed(ServeError("run_server: \{err}")))
  }
  result.val
}

///|
/// Build the application layers (no HTTP server) in a fresh scope and run
/// `f` with the store: used by the `migrate` and `seed` subcommands.
pub async fn[A] with_store(
  config : AppConfig,
  f : async (TodoStore, Telemetry) -> @Concurrent.Outcome[A, AppError],
  kv? : @Persistence.KeyValueStore,
  log_sink? : (String) -> Unit,
) -> @Concurrent.Outcome[A, AppError] noraise {
  let (out, _cleanup) = @Layer.with_layer(app_layer(config, kv?, log_sink?), ctx => {
    match (require(ctx, TodoStore::tag()), require(ctx, Telemetry::tag())) {
      (Ok(store), Ok(telemetry)) => f(store, telemetry)
      (Err(e), _) | (_, Err(e)) => Failure(e)
    }
  })
  out
}
