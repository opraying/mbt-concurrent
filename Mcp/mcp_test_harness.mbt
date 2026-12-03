/// - **Overlay**: raii-async — In-memory MCP client/server pairs for tests (Effect McpTest).

///|
/// Namespace for in-memory MCP test clients (Effect `McpTest`).
pub(all) struct McpTest {}

///|
/// Connect an initialized client to `server` through an in-memory JSON-RPC
/// channel (Effect `McpTest.makeClient`). Every message is serialized to JSON
/// text and parsed again, so the wire codecs are exercised. The server session
/// runs in `tg` until the client is closed. `client_info` defaults to
/// `{ name: "McpTest", version: "1.0.0" }`.
pub async fn McpTest::make_client(
  tg : @async.TaskGroup,
  server : McpServer,
  protocol_version? : ProtocolVersion,
  client_info? : Implementation,
  capabilities? : ClientCapabilities,
  handlers? : McpClientHandlers,
  timeout_ms~ : Int32 = DEFAULT_CLIENT_TIMEOUT_MS,
) -> McpClient raise McpClientError {
  let to_server : @async.Queue[Result[String, McpError]?] = @async.Queue(
    kind=Unbounded,
  )
  let closed : Ref[Bool] = { val: false, }
  let client_deliver : Ref[((JsonRpcMessage) -> Unit)?] = { val: None, }
  tg.spawn_bg(allow_failure=true, async fn() {
    server.serve_frames(async fn() { to_server.get() }, text => {
      guard client_deliver.val is Some(deliver) else { return }
      let msg = JsonRpcMessage::parse(text) catch { _ => return }
      deliver(msg)
    })
  })
  McpClient::connect(
    tg,
    (deliver, _fail) => {
      client_deliver.val = Some(deliver)
      {
        send: msg => {
          guard !closed.val else { raise client_closed_error() }
          ignore(to_server.try_put(Some(Ok(msg.to_text()))))
        },
        close: fn() {
          if !closed.val {
            closed.val = true
            ignore(to_server.try_put(None) catch { _ => false })
          }
        },
        set_version: _ => (),
      }
    },
    protocol_version?,
    client_info=client_info.unwrap_or(Implementation::make("McpTest", "1.0.0")),
    capabilities?,
    handlers?,
    timeout_ms~,
  )
}

///|
/// Connect an initialized client to `server` over streamable HTTP served from
/// memory (`McpServer::http_router` bridged by `HttpRouter::to_client`), with
/// no sockets. `client_info` defaults to `{ name: "McpTest", version: "1.0.0" }`.
pub async fn McpTest::make_http_client(
  tg : @async.TaskGroup,
  server : McpServer,
  path~ : String = "/mcp",
  protocol_version? : ProtocolVersion,
  client_info? : Implementation,
  capabilities? : ClientCapabilities,
  handlers? : McpClientHandlers,
  allow_session_termination~ : Bool = true,
  timeout_ms~ : Int32 = DEFAULT_CLIENT_TIMEOUT_MS,
) -> McpClient raise McpClientError {
  let router = server.http_router_checked(
    tg,
    path~,
    allow_session_termination~,
    max_sessions=Some(10_000),
  )
  McpClient::http(
    tg,
    "http://mcp.test\{path}",
    http_client=router.to_client(),
    protocol_version?,
    client_info=client_info.unwrap_or(Implementation::make("McpTest", "1.0.0")),
    capabilities?,
    handlers?,
    timeout_ms~,
  )
}
