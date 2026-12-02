/// - **Overlay**: raii-async — HTTP server abstraction, address formatting, scoped serving, and ServiceTag/Layer helpers.

///|
/// Bound TCP listening address of an HttpServer.
#derive(Eq, @debug.Debug)
pub(all) struct ServerAddress {
  host : String
  port : Int32
}

///|
/// HTTP origin URL for this address (e.g. "http://127.0.0.1:8080").
pub fn ServerAddress::url(self : ServerAddress) -> String {
  if self.host.contains(":") {
    "http://[\{self.host}]:\{self.port}"
  } else {
    "http://\{self.host}:\{self.port}"
  }
}

///|
/// Format a ServerAddress as an HTTP URL (Effect HttpServer.formatAddress).
pub fn ServerAddress::format_address(self : ServerAddress) -> String {
  self.url()
}

///|
pub impl Show for ServerAddress with fn output(self, logger) {
  logger.write_string(self.url())
}

///|
/// An HTTP server runtime that serves an HttpApp within a structured scope
/// (Effect HttpServer).
pub struct HttpServer {
  priv address_val : ServerAddress
  priv serve_fn : async (HttpApp, @Async.AsyncScope) -> @Concurrent.Outcome[
    Unit,
    HttpServerError,
  ] noraise
  priv close_fn : () -> Unit
}

///|
/// Construct an HttpServer from an address, serve loop, and optional close hook.
pub fn HttpServer::make(
  address : ServerAddress,
  serve : async (HttpApp, @Async.AsyncScope) -> @Concurrent.Outcome[
    Unit,
    HttpServerError,
  ] noraise,
  close~ : () -> Unit = () => (),
) -> HttpServer {
  { address_val: address, serve_fn: serve, close_fn: close, }
}

///|
/// Listening address of this server (reflects the OS-assigned port when bound to port 0).
pub fn HttpServer::address(self : HttpServer) -> ServerAddress {
  self.address_val
}

///|
/// Base HTTP URL of this server (e.g. "http://127.0.0.1:54321").
pub fn HttpServer::url(self : HttpServer) -> String {
  self.address_val.url()
}

///|
/// Format a ServerAddress as a URL string (Effect HttpServer.formatAddress).
pub fn HttpServer::format_address(address : ServerAddress) -> String {
  address.url()
}

///|
/// Close the underlying listening socket (idempotent).
pub fn HttpServer::close(self : HttpServer) -> Unit {
  (self.close_fn)()
}

///|
/// Serve app until cancelled or scope is closed (Effect HttpServer.serve).
/// Closing the scope or cancelling the fiber triggers graceful socket shutdown.
pub async fn HttpServer::serve(
  self : HttpServer,
  app : HttpApp,
  scope : @Async.AsyncScope,
  middleware? : HttpMiddleware,
) -> @Concurrent.Outcome[Unit, HttpServerError] noraise {
  let wrapped = match middleware {
    Some(mw) => mw.apply(app)
    None => app
  }
  (self.serve_fn)(wrapped, scope)
}

///|
/// Serve an HttpRouter until cancelled or scope is closed.
pub async fn HttpServer::serve_router(
  self : HttpServer,
  router : HttpRouter,
  scope : @Async.AsyncScope,
  middleware? : HttpMiddleware,
) -> @Concurrent.Outcome[Unit, HttpServerError] noraise {
  self.serve(router.to_http_app(), scope, middleware?)
}

///|
/// Log this server's listening address via logger (Effect HttpServer.logAddress).
pub fn HttpServer::log_address(
  self : HttpServer,
  logger : @Observe.Logger,
) -> Unit {
  logger.info("Listening on \{self.url()}")
}

///|
/// Live HttpClient targeting this server's base URL (Effect HttpServer.makeTestClient).
pub fn HttpServer::make_test_client(self : HttpServer) -> HttpClient {
  let base = self.url()
  HttpClient::live().map_request(req => req.prepend_url(base))
}

///|
/// Bind a live TCP HTTP server on host:port (use port=0 for an ephemeral OS port).
/// Supported on native and wasm; returns ServeError on js. See
/// `HttpServer::live_with` for the connection-handling behaviour and the
/// optional idle-timeout and body-size limits.
pub async fn HttpServer::live(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  max_connections? : Int32,
) -> @Concurrent.Outcome[HttpServer, HttpServerError] noraise {
  open_live_server(host, port, max_connections, None, None, None)
}

///|
/// Bind a live TCP HTTP server like `HttpServer::live`, with optional
/// production limits. Supported on native and wasm; returns ServeError on js.
///
/// Connection handling (HTTP/1.1, keep-alive):
/// - `max_connections` bounds the number of connections served concurrently;
///   further clients wait in the accept backlog.
/// - `idle_timeout` closes a connection that does not deliver a complete
///   request head within that duration (idle keep-alive connections and slow
///   "Slowloris" clients). Without it connections may idle forever.
/// - `max_body_size` bounds request bodies: a larger declared
///   `Content-Length` is refused with 413 before the body is read, and a
///   chunked body that grows past the limit fails the handler's body read (a
///   resulting `RequestParseError` is answered with 413); the connection is
///   closed in both cases.
/// - Malformed request heads are answered with 400 (505 for an unsupported
///   HTTP version, 501 for an unsupported Transfer-Encoding) and closed; a
///   request carrying both Content-Length and Transfer-Encoding is rejected
///   with 400 (request-smuggling defence).
/// - `Expect: 100-continue` is answered with `100 Continue` when the handler
///   starts reading the body; `Connection: close` (from the client or set on
///   the response) closes the connection after the response.
/// - A streamed response body that fails part-way aborts the connection so
///   the client never mistakes a truncated body for a complete one.
/// - A transient `accept` failure (out of file descriptors, a client that
///   reset before it was accepted, ...) is retried with back-off (5 ms up to
///   1 s); only closing the server or cancelling `serve` stops it.
/// - On shutdown in-flight requests are cancelled (their cleanup runs). Use
///   `HttpServer::live_graceful` to let them finish first.
pub async fn HttpServer::live_with(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  max_connections? : Int32,
  idle_timeout? : @Concurrent.Duration,
  max_body_size? : Int64,
) -> @Concurrent.Outcome[HttpServer, HttpServerError] noraise {
  open_live_server(
    host,
    port,
    max_connections,
    idle_timeout,
    max_body_size,
    None,
  )
}

///|
/// Bind a live TCP HTTP server like `HttpServer::live_with` whose shutdown is
/// graceful (Effect `NodeHttpServer` `gracefulShutdownTimeout`, default 20
/// seconds). Supported on native and wasm; returns ServeError on js.
///
/// Shutdown starts when the server is closed (`close`, scope close) or the
/// fiber running `serve` is cancelled. The listener stops accepting at once,
/// connections idle between requests are closed, and requests already in flight
/// get up to `graceful_shutdown_timeout` to finish; their responses carry
/// `Connection: close`. Requests still running after the timeout are cancelled
/// (their cleanup runs). `serve` returns, and a cancelled `serve` completes its
/// cancellation, only after the drain, so it can take up to the timeout. A zero
/// or negative timeout cancels in-flight requests immediately (like `live_with`).
pub async fn HttpServer::live_graceful(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  max_connections? : Int32,
  idle_timeout? : @Concurrent.Duration,
  max_body_size? : Int64,
  graceful_shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(
    20L,
  ),
) -> @Concurrent.Outcome[HttpServer, HttpServerError] noraise {
  open_live_server(
    host,
    port,
    max_connections,
    idle_timeout,
    max_body_size,
    Some(graceful_shutdown_timeout),
  )
}

///|
/// Bind a live server, serve app in a background task, run body with the
/// bound ServerAddress, and perform graceful scoped shutdown on return, error,
/// or cancellation.
pub async fn[A] HttpServer::with_live(
  app : HttpApp,
  body : async (ServerAddress) -> @Concurrent.Outcome[A, HttpServerError],
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  middleware? : HttpMiddleware,
  max_connections? : Int32,
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  match HttpServer::live(host~, port~, max_connections?) {
    Success(server) => server.serve_with(app, body, middleware?)
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Serve app on this (already bound) server in a background task while body
/// runs with the server address, then shut the server down gracefully on
/// return, error, or cancellation (the listening socket is always closed).
/// Combine with `HttpServer::live_with` to scope a server that uses limits.
pub async fn[A] HttpServer::serve_with(
  self : HttpServer,
  app : HttpApp,
  body : async (ServerAddress) -> @Concurrent.Outcome[A, HttpServerError],
  middleware? : HttpMiddleware,
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  let server = self
  let scope = @Async.AsyncScope::new()
  let result : Ref[@Concurrent.Outcome[A, HttpServerError]] = {
    val: Interrupted(UserRequested("HttpServer::with_live not completed")),
  }
  let ran = @async.handle_cancellation(() => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(no_wait=true, allow_failure=true, async fn() {
        ignore(server.serve(app, scope, middleware?))
      })
      let out = guarded("HttpServer::with_live", () => body(server.address()))
      result.val = out
      serve_task.cancel()
      server.close()
    })
  }) catch {
    err => {
      @async.protect_from_cancel(() => {
        server.close()
        ignore(scope.close_sequential(Failed(@debug.to_string(err)), 5000))
      }) catch {
        _ => ()
      }
      return Defect({
        message: "HttpServer::with_live raised: \{@debug.to_string(err)}",
        location: "HttpServer::with_live",
      })
    }
  }
  let exit_status : @Concurrent.ExitStatus = match ran {
    Some(_) => result.val.exit_status_with(e => e.message())
    None =>
      Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "HttpServer::with_live cancelled",
        ),
      )
  }
  @async.protect_from_cancel(() => {
    server.close()
    ignore(scope.close_sequential(exit_status, 5000))
  }) catch {
    _ => ()
  }
  match ran {
    Some(_) => result.val
    None => Interrupted(UserRequested("HttpServer::with_live cancelled"))
  }
}

///|
let http_server_tag : @Layer.ServiceTag[HttpServer] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/HttpServer",
)

///|
/// Service tag under which an HttpServer is registered in a @Layer.Context.
pub fn HttpServer::tag() -> @Layer.ServiceTag[HttpServer] {
  http_server_tag
}

///|
/// Layer that provides server under HttpServer::tag().
pub fn[E] HttpServer::layer(server : HttpServer) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(http_server_tag, server)
}

///|
/// Pass this server's formatted address URL to `f`
/// (Effect HttpServer.addressFormattedWith).
pub fn[A] HttpServer::address_formatted_with(
  self : HttpServer,
  f : (String) -> A,
) -> A {
  f(HttpServer::format_address(self.address_val))
}

///|
/// Attach address logging to a layer providing `HttpServer`
/// (Effect HttpServer.withLogAddress).
pub fn[E] HttpServer::with_log_address(
  layer : @Layer.Layer[E],
  logger : @Observe.Logger,
) -> @Layer.Layer[E] {
  layer.tap(fn(ctx) {
    if ctx.get(http_server_tag) is Some(server) {
      server.log_address(logger)
    }
  })
}

///|
/// Layer that provides a test `HttpClient` targeting `server` under
/// `HttpClient::tag()` (Effect HttpServer.layerTestClient).
pub fn[E] HttpServer::layer_test_client(server : HttpServer) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(HttpClient::tag(), server.make_test_client())
}

///|
/// Layer providing the common platform services needed by HTTP server tests:
/// `@Platform.FileSystem` (defaults to noop), `@Platform.Path` (POSIX),
/// weak `EtagGenerator`, and `HttpPlatform` (Effect HttpServer.layerServices).
pub fn[E] HttpServer::layer_services(
  fs? : @Platform.FileSystem,
) -> @Layer.Layer[E] {
  let resolved_fs = fs.unwrap_or(@Platform.FileSystem::make_noop())
  let fs_layer : @Layer.Layer[E] = @Platform.FileSystem::layer(resolved_fs)
  let path_layer : @Layer.Layer[E] = @Platform.Path::layer_posix()
  let etag_layer : @Layer.Layer[E] = Etag::layer_weak()
  let platform_layer : @Layer.Layer[E] = HttpPlatform::layer(
    fs=resolved_fs,
    etag_generator=Etag::weak_generator(),
  )
  @Layer.Layer::merge_all([fs_layer, path_layer, etag_layer, platform_layer])
}
