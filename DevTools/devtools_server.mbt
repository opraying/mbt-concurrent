/// - **Overlay**: raii-async — Devtools WebSocket server: decodes client NDJSON, answers pings and exposes each client's requests (Effect DevToolsServer).

///|
/// A connected devtools client as seen by the server (Effect
/// `DevToolsServer.Client`): its requests (never `Ping`, which the server
/// answers itself) and a way to send responses.
pub struct DevToolsServerClient {
  priv id : Int64
  priv requests : @State.Queue[Request, @Net.SocketError]
  priv responses : @State.Queue[Response, Unit]
  priv disconnected : @State.Queue[Unit, Unit]
  priv conn : @Net.WebSocketConn
}

///|
/// Server-assigned identifier of this client, unique per server process.
pub fn DevToolsServerClient::id(self : DevToolsServerClient) -> Int64 {
  self.id
}

///|
/// The client's requests (Effect `Client.queue`). The queue ends when the
/// client disconnects cleanly and fails with the socket error otherwise.
pub fn DevToolsServerClient::queue(
  self : DevToolsServerClient,
) -> @State.Dequeue[Request, @Net.SocketError] {
  self.requests.as_dequeue()
}

///|
/// The client's requests as a stream that ends when the client disconnects.
pub fn DevToolsServerClient::requests(
  self : DevToolsServerClient,
) -> @Stream.Stream[Request, @Net.SocketError] {
  @Stream.Stream::from_queue(self.requests.as_dequeue())
}

///|
/// Wait for the next request; `None` once the client is gone.
pub async fn DevToolsServerClient::take(
  self : DevToolsServerClient,
) -> Request? noraise {
  match self.requests.take() {
    Value(r) => Some(r)
    _ => None
  }
}

///|
/// Send a response to the client (Effect `Client.send`); `Pong` is sent by
/// the server already. Returns `false` when the client is gone.
pub async fn DevToolsServerClient::send(
  self : DevToolsServerClient,
  response : Response,
) -> Bool noraise {
  self.responses.offer(response)
}

///|
/// Ask the client for a metrics snapshot; it arrives as a `MetricsSnapshot`
/// request. Returns `false` when the client is gone.
pub async fn DevToolsServerClient::request_metrics(
  self : DevToolsServerClient,
) -> Bool noraise {
  self.send(MetricsRequest)
}

///|
/// Return `true` while the client's connection is open.
pub fn DevToolsServerClient::is_connected(self : DevToolsServerClient) -> Bool {
  !self.disconnected.is_done()
}

///|
/// Wait until the client disconnects.
pub async fn DevToolsServerClient::await_disconnect(
  self : DevToolsServerClient,
) -> Unit noraise {
  ignore(self.disconnected.take())
}

///|
/// Close the client's connection.
pub fn DevToolsServerClient::close(self : DevToolsServerClient) -> Unit {
  self.conn.close()
}

///|
/// Accepts devtools clients and yields them as a stream (the connection-hub
/// counterpart of Effect `DevToolsServer.run`): mount `router` on an HTTP
/// server, or feed sockets to `serve`, and consume `clients` / `accept`.
pub struct DevToolsServer {
  priv clients : @State.Queue[DevToolsServerClient, Unit]
  priv request_capacity : Int32
  priv max_line_size : Int32
}

///|
let next_client_id : Ref[Int64] = { val: 0L, }

///|
/// Create a devtools server hub. `max_pending_clients` bounds clients
/// accepted but not yet taken (further connections wait), `request_capacity`
/// bounds each client's unread requests (a full queue applies backpressure to
/// that client's socket), and `max_line_size` bounds one NDJSON line.
pub fn DevToolsServer::make(
  max_pending_clients~ : Int32 = 64,
  request_capacity~ : Int32 = 1024,
  max_line_size~ : Int32 = 16777216,
) -> DevToolsServer {
  {
    clients: @State.Queue::bounded(
      if max_pending_clients < 1 {
        1
      } else {
        max_pending_clients
      },
    ),
    request_capacity,
    max_line_size,
  }
}

///|
/// Serve one devtools connection with this hub: the client is queued for
/// `accept` / `clients` and the call returns when it disconnects.
pub async fn DevToolsServer::serve(
  self : DevToolsServer,
  conn : @Net.WebSocketConn,
) -> Unit noraise {
  DevToolsServer::handle_socket(
    conn,
    async fn(client) {
      if self.clients.offer(client) {
        client.await_disconnect()
      }
    },
    request_capacity=self.request_capacity,
    max_line_size=self.max_line_size,
  )
}

///|
/// Wait for the next connected client; `None` after `shutdown`.
pub async fn DevToolsServer::accept(
  self : DevToolsServer,
) -> DevToolsServerClient? noraise {
  match self.clients.take() {
    Value(c) => Some(c)
    _ => None
  }
}

///|
/// The connected clients as a stream that ends at `shutdown`.
pub fn DevToolsServer::clients(
  self : DevToolsServer,
) -> @Stream.Stream[DevToolsServerClient, Unit] {
  @Stream.Stream::from_queue(self.clients.as_dequeue())
}

///|
/// An HTTP router accepting devtools WebSocket connections on `path`
/// (default `/`, where Effect's client connects) for this hub.
pub fn DevToolsServer::router(
  self : DevToolsServer,
  path~ : String = "/",
) -> @Http.HttpRouter {
  @Http.HttpRouter::empty().websocket(path, async fn(conn, _request) {
    self.serve(conn)
  })
}

///|
/// Stop yielding clients: `accept` returns `None` and `clients` ends once the
/// pending ones are taken. Connected clients are not closed.
pub fn DevToolsServer::shutdown(self : DevToolsServer) -> Unit {
  ignore(self.clients.end())
}

///|
/// Serve the devtools protocol on one WebSocket (the per-connection body of
/// Effect `DevToolsServer.run`): NDJSON requests are decoded, `Ping` is
/// answered with `Pong`, other requests go to the client's queue, and
/// `handle` runs with the client. The connection is closed when `handle`
/// returns; a client that disconnects ends (or, on a socket or protocol
/// error, fails) its queue, so `handle` sees the end.
pub async fn DevToolsServer::handle_socket(
  conn : @Net.WebSocketConn,
  handle : async (DevToolsServerClient) -> Unit,
  request_capacity~ : Int32 = 1024,
  max_line_size~ : Int32 = 16777216,
) -> Unit noraise {
  next_client_id.val = next_client_id.val + 1L
  let client : DevToolsServerClient = {
    id: next_client_id.val,
    requests: @State.Queue::bounded(
      if request_capacity < 1 {
        1
      } else {
        request_capacity
      },
    ),
    responses: @State.Queue::unbounded(),
    disconnected: @State.Queue::bounded(1),
    conn,
  }
  let finish = fn(error : @Net.SocketError?) {
    match error {
      Some(e) => ignore(client.requests.fail(e))
      None => ignore(client.requests.end())
    }
    ignore(client.responses.end())
    ignore(client.disconnected.end())
  }
  defer {
    finish(None)
    conn.close()
  }
  let run = async fn() {
    @async.with_task_group(g => {
      // Reader: NDJSON requests; Ping is answered here.
      g.spawn_bg(allow_failure=true, () => {
        let lines = LineSplitter::new(max_line_size)
        for ;; {
          match conn.recv() {
            Success(Some(message)) =>
              match lines.feed(message_text(message)) {
                Some(complete) =>
                  for line in complete {
                    if is_blank_line(line) {
                      continue
                    }
                    match (Ok(Request::decode(line)) catch { e => Err(e) }) {
                      Ok(Ping) => ignore(client.responses.try_offer(Pong))
                      Ok(request) =>
                        if !client.requests.offer(request) {
                          finish(None)
                          return
                        }
                      Err(err) => {
                        ignore(
                          conn.send_close(
                            code=1007,
                            reason="invalid devtools request",
                          ),
                        )
                        finish(
                          Some(ReadError("invalid devtools request: \{err}")),
                        )
                        return
                      }
                    }
                  }
                None => {
                  ignore(
                    conn.send_close(code=1009, reason="devtools line too long"),
                  )
                  finish(Some(ReadError("devtools request line too long")))
                  return
                }
              }
            Success(None) => {
              finish(None)
              return
            }
            Failure(e) | FailureWithCleanup(e, _) => {
              finish(Some(e))
              return
            }
            _ => {
              finish(None)
              return
            }
          }
        }
      })
      // Writer: responses as NDJSON chunks.
      let writer = g.spawn(no_wait=true, allow_failure=true, () => {
        for ;; {
          match client.responses.take() {
            Value(first) => {
              let batch = [first.encode()]
              for r in client.responses.take_up_to(255) {
                batch.push(r.encode())
              }
              if !(conn.send_text(ndjson_chunk(batch[:])) is Success(_)) {
                return
              }
            }
            _ => return
          }
        }
      })
      // The handler owns the connection's lifetime; responses it queued are
      // flushed (bounded) before the connection closes.
      g.spawn_bg(allow_failure=true, () => {
        handle(client)
        ignore(client.responses.end())
        ignore(@async.with_timeout_opt(1000, () => writer.wait()))
        g.return_immediately()
      })
    })
  }
  run() catch {
    _ => ()
  }
}

///|
/// Run a devtools server on `host:port` (default `127.0.0.1:34437`, the
/// Effect devtools port) and call `handle` for every client (Effect
/// `DevToolsServer.run`). `on_listen` receives the bound address (useful
/// with `port=0`). Runs until cancelled or the server fails.
pub async fn DevToolsServer::run(
  handle : async (DevToolsServerClient) -> Unit,
  host~ : String = "127.0.0.1",
  port~ : Int32 = 34437,
  path~ : String = "/",
  on_listen? : (@Http.ServerAddress) -> Unit,
) -> @Concurrent.Outcome[Unit, @Http.HttpServerError] noraise {
  let server = match @Http.HttpServer::live(host~, port~) {
    Success(s) => s
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  defer server.close()
  if on_listen is Some(f) {
    f(server.address())
  }
  let router = @Http.HttpRouter::empty().websocket(path, async fn(
    conn,
    _request,
  ) {
    DevToolsServer::handle_socket(conn, handle)
  })
  let scope = @Async.AsyncScope::new()
  let out = server.serve_router(router, scope)
  ignore(
    @async.protect_from_cancel(() => scope.close_sequential(Succeeded, 5000)) catch {
      _ => []
    },
  )
  out
}
