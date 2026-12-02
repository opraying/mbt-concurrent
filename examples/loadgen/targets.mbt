/// - **Overlay**: benchmark-targets — the servers under test: a trivial HttpServer app and an Rpc socket server with one unary call.

///|
/// The trivial app of the "plain" scenario: `GET /` answers `ok`,
/// `POST /echo` returns the request body.
pub fn plain_router() -> @Http.HttpRouter {
  @Http.HttpRouter::empty()
  .get("/", _req => Success(@Http.HttpServerResponse::text("ok")))
  .post("/echo", req => {
    match req.text() {
      Success(body) => Success(@Http.HttpServerResponse::text(body))
      _ => Success(@Http.HttpServerResponse::empty(status=400))
    }
  })
}

///|
/// The unary call of the RPC scenario: returns its payload plus one.
pub fn increment_rpc() -> @Rpc.Rpc[Int32, Int32, String] {
  @Rpc.Rpc::make(
    "Increment",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
}

///|
/// The RPC group served by `serve_rpc`.
pub fn bench_rpc_group() -> @Rpc.RpcGroup {
  @Rpc.RpcGroup::empty().add(increment_rpc())
}

///|
/// Handlers of `bench_rpc_group`.
pub fn bench_rpc_handlers() -> @Rpc.RpcHandlers {
  @Rpc.RpcHandlers::empty().handle(increment_rpc(), (n, _ctx) => Success(n + 1))
}

///|
/// Serve the plain app on `host:port` until cancelled; `on_listening`
/// receives the base URL.
pub async fn serve_plain(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  on_listening~ : async (String) -> Unit,
) -> @Concurrent.Outcome[Unit, @Http.HttpServerError] {
  let options = @Http.HttpServerOptions::new(max_connections=Some(4096))
  match @Http.HttpServer::live(host~, port~, options~) {
    Success(server) => {
      on_listening(server.url())
      let (out, _cleanup) = @Async.with_async_scope(Sequential, 5000, scope => {
        server.serve_router(plain_router(), scope)
      })
      out
    }
    other => other.map(_ => ())
  }
}

///|
/// Serve `bench_rpc_group` over TCP (ndjson framing) on `host:port` until
/// cancelled; `on_listening` receives `host:port`.
pub async fn serve_rpc(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  on_listening~ : async (String) -> Unit,
) -> @Concurrent.Outcome[Unit, @Net.SocketServerError] {
  let server = match @Net.SocketServer::listen(host~, port~) {
    Success(s) => s
    other => return other.map(_ => ())
  }
  let address = server.address()
  let (out, _cleanup) = @Async.with_async_scope(Sequential, 5000, scope => {
    serve_rpc_in(server, address, scope, on_listening)
  })
  out
}

///|
async fn serve_rpc_in(
  server : @Net.SocketServer,
  address : @Net.SocketAddress,
  scope : @Async.AsyncScope,
  on_listening : async (String) -> Unit,
) -> @Concurrent.Outcome[Unit, @Net.SocketServerError] {
  @async.with_task_group(tg => {
    let proto = @Rpc.RpcServer::make_protocol_socket_server(
      socket_server=server,
      tg~,
      serialization=@Rpc.RpcSerialization::ndjson(),
      scope~,
    )
    let _server = @Rpc.RpcServer::make(
      bench_rpc_group(),
      bench_rpc_handlers(),
      proto,
      tg,
    )
    on_listening("\{address.host}:\{address.port}")
    // Serve until this fiber is cancelled.
    let forever : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    ignore(forever.wait())
  }) catch {
    _ => ()
  }
  server.close()
  Success(())
}

///|
/// Connect one RPC client to `host:port`; its socket and fibers live in
/// `tg` / `scope`.
pub async fn connect_rpc(
  host : String,
  port : Int32,
  tg : @async.TaskGroup,
  scope : @Async.AsyncScope,
) -> @Rpc.RpcClient? {
  match @Net.Socket::connect(host, port, scope~) {
    Success(socket) =>
      Some(
        @Rpc.RpcClient::make(
          @Rpc.RpcClient::make_protocol_socket(
            socket~,
            tg~,
            serialization=@Rpc.RpcSerialization::ndjson(),
            scope~,
          ),
        ),
      )
    _ => None
  }
}
