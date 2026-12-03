// Wire-level tests: a scripted peer talks raw NDJSON to the real server or
// client, so the exact JSON-RPC bytes, error codes and messages are pinned.

///|
fn queue_stream(q : @async.Queue[Bytes?]) -> @Stream.Stream[Bytes, Unit] {
  @Stream.Stream::from_pull((_scope, _tg) => {
    @Stream.Pull::new(async fn() {
      match q.get() {
        Some(b) => Emit([b])
        None => End
      }
    })
  })
}

///|
fn line_sink(out : @async.Queue[String]) -> @Stream.Sink[Unit, Bytes, Unit] {
  @Stream.Sink::for_each(chunk => {
    let text = @utf8.decode_lossy(chunk)
    for line in text.split("\n") {
      if !line.is_empty() {
        ignore(out.try_put(line.to_owned()))
      }
    }
    Success(())
  })
}

///|
priv struct Peer {
  input : @async.Queue[Bytes?]
  output : @async.Queue[String]
}

///|
fn Peer::new() -> Peer {
  { input: @async.Queue(kind=Unbounded), output: @async.Queue(kind=Unbounded), }
}

///|
fn Peer::send(self : Peer, line : String) -> Unit raise {
  ignore(self.input.try_put(Some(@utf8.encode(line + "\n"))))
}

///|
async fn Peer::recv(self : Peer) -> String {
  @async.with_timeout(5000, () => self.output.get())
}

///|
fn Peer::end(self : Peer) -> Unit raise {
  ignore(self.input.try_put(None))
}

///|
const INIT_2025_11_25 : String = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}"

///|
fn wire_server() -> @Mcp.McpServer raise {
  let server = @Mcp.McpServer::make(name="wire", version="1.0.0")
  server.register_tool(
    @Mcp.McpTool::make(
      "add",
      description="Add two integers",
      parameters=add_args_schema(),
      success=sum_schema(),
      handler=(args, _ctx) => { sum: args.a + args.b, },
    ),
  )
  server
}

///|
async fn with_server_peer(
  server : @Mcp.McpServer,
  f : async (Peer) -> Unit,
) -> Unit {
  @async.with_task_group(tg => {
    let peer = Peer::new()
    tg.spawn_bg(() => {
      server.serve_ndjson(queue_stream(peer.input), line_sink(peer.output))
    })
    f(peer)
    peer.end()
  })
}

///|
async test "server wire: handshake, listing, calls and JSON-RPC error codes" {
  with_server_peer(wire_server(), peer => {
    peer.send(INIT_2025_11_25)
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-11-25","capabilities":{"logging":{},"tools":{"listChanged":true},"completions":{}},"serverInfo":{"name":"wire","version":"1.0.0"}}}
      ),
    )
    peer.send("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")
    peer.send("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}")
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"add","description":"Add two integers","inputSchema":{"type":"object","properties":{"a":{"type":"integer","minimum":-2147483648,"maximum":2147483647},"b":{"type":"integer","minimum":-2147483648,"maximum":2147483647}},"required":["a","b"],"additionalProperties":true},"outputSchema":{"type":"object","properties":{"sum":{"type":"integer","minimum":-2147483648,"maximum":2147483647}},"required":["sum"],"additionalProperties":true},"annotations":{"readOnlyHint":false,"destructiveHint":true,"idempotentHint":false,"openWorldHint":true}}]}}
      ),
    )
    peer.send(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":{\"a\":2,\"b\":40}}}",
    )
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"{\"sum\":42}"}],"structuredContent":{"sum":42},"isError":false}}
      ),
    )
    peer.send("not json")
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}
      ),
    )
    peer.send("{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"no/such\"}")
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":4,"error":{"code":-32601,"message":"Method not found: no/such"}}
      ),
    )
    peer.send(
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":5}}",
    )
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":5,"error":{"code":-32602,"message":"Invalid method parameters"}}
      ),
    )
    peer.send(
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/list\",\"params\":{\"cursor\":\"x\"}}",
    )
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":6,"error":{"code":-32602,"message":"Unknown cursor"}}
      ),
    )
    peer.send(
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\",\"params\":{\"_meta\":5}}",
    )
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":7,"error":{"code":-32602,"message":"Invalid method parameters"}}
      ),
    )
    peer.send("[{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\"}]")
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"JSON-RPC batches are not supported"}}
      ),
    )
    peer.send("{\"id\":9,\"method\":\"ping\"}")
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":9,"result":{}}
      ),
    )
    peer.send(
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":{\"a\":\"x\"}}}",
    )
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":10,"result":{"_meta":{"website.effect/toolError":{"kind":"invalidInput"}},"content":[{"type":"text","text":"Invalid parameters for tool 'add': Expected number, got \"x\"\n  at [\"a\"]\nMissing key\n  at [\"b\"]"}],"isError":true}}
      ),
    )
    peer.send("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"ping\"}")
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":11,"result":{}}
      ),
    )
  })
}

///|
async test "server wire: 2025-03-26 accepts batches and 2024-11-05 projects legacy shapes" {
  with_server_peer(wire_server(), peer => {
    peer.send(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-03-26\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
    )
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26","capabilities":{"logging":{},"tools":{"listChanged":true},"completions":{}},"serverInfo":{"name":"wire","version":"1.0.0"}}}
      ),
    )
    peer.send("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")
    peer.send(
      "[{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"},{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"no/such\"}]",
    )
    inspect(
      peer.recv(),
      content=(
        #|[{"jsonrpc":"2.0","id":2,"result":{}},{"jsonrpc":"2.0","id":3,"error":{"code":-32601,"message":"Method not found: no/such"}}]
      ),
    )
    peer.send("[]")
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"JSON-RPC batches are not supported"}}
      ),
    )
  })
  with_server_peer(wire_server(), peer => {
    peer.send(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
    )
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2024-11-05","capabilities":{"logging":{},"tools":{"listChanged":true}},"serverInfo":{"name":"wire","version":"1.0.0"}}}
      ),
    )
    peer.send("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}")
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"add","description":"Add two integers","inputSchema":{"type":"object","properties":{"a":{"type":"integer","minimum":-2147483648,"maximum":2147483647},"b":{"type":"integer","minimum":-2147483648,"maximum":2147483647}},"required":["a","b"]}}]}}
      ),
    )
  })
  // An unknown requested revision negotiates to the newest supported one.
  with_server_peer(wire_server(), peer => {
    peer.send(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1999-01-01\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
    )
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-11-25","capabilities":{"logging":{},"tools":{"listChanged":true},"completions":{}},"serverInfo":{"name":"wire","version":"1.0.0"}}}
      ),
    )
  })
}

///|
async test "server wire: oversized messages are rejected" {
  @async.with_task_group(tg => {
    let peer = Peer::new()
    let server = wire_server()
    tg.spawn_bg(() => {
      server.serve_ndjson(
        queue_stream(peer.input),
        line_sink(peer.output),
        max_message_size=64,
      )
    })
    peer.send(INIT_2025_11_25)
    inspect(
      peer.recv(),
      content=(
        #|{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Message exceeds the maximum size of 64 bytes"}}
      ),
    )
    peer.end()
  })
}

// ---------------------------------------------------------------------------
// Scripted server driving the real client
// ---------------------------------------------------------------------------

///|
fn init_line(version : String, capabilities : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{\"protocolVersion\":\"\{version}\",\"capabilities\":\{capabilities},\"serverInfo\":{\"name\":\"scripted\",\"version\":\"1\"}}}"
}

///|
async fn scripted_client(
  tg : @async.TaskGroup,
  respond : (String, Json, Json?) -> Array[String],
  init? : String,
  seen? : @async.Queue[String],
) -> @Mcp.McpClient raise @Mcp.McpClientError {
  let peer = Peer::new()
  let init = init.unwrap_or(init_line("2025-11-25", "{\"tools\":{}}"))
  tg.spawn_bg(no_wait=true, () => {
    while true {
      let line = peer.output.get()
      if seen is Some(q) {
        ignore(q.try_put(line))
      }
      guard @json.parse(line) is Object(m) else { continue }
      let replies = match (m.get("method"), m.get("id")) {
        (Some(String("initialize")), _) => [init]
        (Some(String(method_name)), Some(id)) =>
          respond(method_name, id, m.get("params"))
        (Some(String(method_name)), None) =>
          respond(method_name, Json::null(), m.get("params"))
        _ => []
      }
      for r in replies {
        if r == "<eof>" {
          peer.end()
        } else {
          peer.send(r)
        }
      }
    }
  })
  @Mcp.McpClient::ndjson(
    tg,
    queue_stream(peer.input),
    line_sink(peer.output),
    timeout_ms=5000,
  )
}

///|
fn result_line(id : Json, result : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":\{id.stringify()},\"result\":\{result}}"
}

///|
fn tool_json(name : String) -> String {
  "{\"name\":\"\{name}\",\"inputSchema\":{\"type\":\"object\"}}"
}

///|
async test "client wire: pagination follows cursors and enforces limits" {
  @async.with_task_group(tg => {
    let client = scripted_client(tg, (method_name, id, params) => {
      guard method_name == "tools/list" else { return [] }
      let cursor = match params {
        Some(Object(p)) =>
          match p.get("cursor") {
            Some(String(c)) => c
            _ => ""
          }
        _ => ""
      }
      match cursor {
        "" =>
          [
            result_line(
              id,
              "{\"tools\":[\{tool_json("a")},\{tool_json("b")}],\"nextCursor\":\"p2\"}",
            ),
          ]
        "p2" =>
          [
            result_line(
              id,
              "{\"tools\":[\{tool_json("c")}],\"nextCursor\":\"loop\"}",
            ),
          ]
        _ =>
          [
            result_line(
              id,
              "{\"tools\":[\{tool_json("d")}],\"nextCursor\":\"loop\"}",
            ),
          ]
      }
    })
    let repeated = client_error(() => client.list_tools())
    inspect(
      repeated.message(),
      content=(
        #|MCP tools discovery repeated a cursor
      ),
    )
    let pages = client_error(() => client.list_tools(max_pages=2))
    inspect(
      pages.message(),
      content=(
        #|MCP tools discovery exceeded its page limit
      ),
    )
    let items = client_error(() => client.list_tools(max_items=2))
    inspect(
      items.message(),
      content=(
        #|MCP tools discovery exceeded its item limit
      ),
    )
    let config = client_error(() => client.list_tools(max_items=-1))
    inspect(
      config.message(),
      content=(
        #|MCP discovery limits must be nonnegative safe integers
      ),
    )
    client.close()
  })
}

///|
async test "client wire: server requests, invalid results and transport failures" {
  @async.with_task_group(tg => {
    let seen : @async.Queue[String] = @async.Queue(kind=Unbounded)
    let client = scripted_client(
      tg,
      (method_name, id, _params) => {
        match method_name {
          "notifications/initialized" =>
            [
              "{\"jsonrpc\":\"2.0\",\"id\":\"s1\",\"method\":\"sampling/createMessage\",\"params\":{}}",
              "{\"jsonrpc\":\"2.0\",\"id\":\"s2\",\"method\":\"ping\"}",
            ]
          "tools/call" => [result_line(id, "{\"content\":5}")]
          "ping" => ["{\"jsonrpc\":\"2.0\",\"id\":"]
          _ => []
        }
      },
      seen~,
    )
    inspect(
      @async.with_timeout(5000, () => seen.get()),
      content=(
        #|{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"opraying-mcp-client","version":"1.0.0"}}}
      ),
    )
    inspect(
      @async.with_timeout(5000, () => seen.get()),
      content=(
        #|{"jsonrpc":"2.0","method":"notifications/initialized"}
      ),
    )
    inspect(
      @async.with_timeout(5000, () => seen.get()),
      content=(
        #|{"jsonrpc":"2.0","id":"s1","error":{"code":-32601,"message":"Unsupported MCP method: sampling/createMessage"}}
      ),
    )
    inspect(
      @async.with_timeout(5000, () => seen.get()),
      content=(
        #|{"jsonrpc":"2.0","id":"s2","result":{}}
      ),
    )
    let invalid = client_error(() => client.call_tool("x"))
    @debug.debug_inspect(
      invalid.reason(),
      content=(
        #|ValidationError(description="Invalid MCP payload")
      ),
    )
    let broken = client_error(() => client.ping())
    @debug.debug_inspect(
      broken.reason(),
      content=(
        #|ProtocolError(
        #|  code=None,
        #|  data=None,
        #|  description=Some("Invalid MCP JSON"),
        #|)
      ),
    )
    client.close()
    let eof = scripted_client(tg, (method_name, _id, _params) => {
      match method_name {
        "ping" => ["<eof>"]
        _ => []
      }
    })
    let closed = client_error(() => eof.ping())
    @debug.debug_inspect(
      closed.reason(),
      content=(
        #|TransportError(description=Some("MCP server closed stdout"))
      ),
    )
    eof.close()
    let bad_init = client_error(() => {
      scripted_client(
        tg,
        (_, _, _) => [],
        init="{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{\"protocolVersion\":\"2025-11-25\"}}",
      )
    })
    @debug.debug_inspect(
      bad_init.reason(),
      content=(
        #|ProtocolError(
        #|  code=None,
        #|  data=None,
        #|  description=Some("Invalid MCP initialization result"),
        #|)
      ),
    )
    let rejected = client_error(() => {
      scripted_client(
        tg,
        (_, _, _) => [],
        init="{\"jsonrpc\":\"2.0\",\"id\":0,\"error\":{\"code\":-32602,\"message\":\"Unsupported protocol version\",\"data\":{\"supported\":[\"2024-11-05\"]}}}",
      )
    })
    @debug.debug_inspect(
      rejected.reason(),
      content=(
        #|ProtocolError(
        #|  code=Some(-32602),
        #|  data=Some(Object({ "supported": Array([String("2024-11-05")]) })),
        #|  description=Some("Unsupported protocol version"),
        #|)
      ),
    )
  })
}
