// Native live tests: real sockets on 127.0.0.1 and real child processes and
// OS pipes. Hermetic: only /bin/sh and /bin/cat are spawned, ports are
// ephemeral, and every wait is bounded by an explicit timeout.

///|
async test "live: streamable HTTP over 127.0.0.1 with SSE and session termination" {
  @async.with_task_group(tg => {
    let server = e2e_server()
    let router = server.http_router(tg, allow_session_termination=true)
    let failure : Ref[String?] = { val: None, }
    let outcome = @Http.HttpServer::with_live(
      router.to_http_app(),
      host="127.0.0.1",
      port=0,
      async fn(addr) {
        let run = async fn() {
          let client = @Mcp.McpClient::http(tg, "\{addr.url()}/mcp")
          assert_eq(client.protocol_version(), V2025_11_25)
          assert_eq(server.session_count(), 1)
          assert_eq(client.list_tools().length(), 3)
          let result = client.call_tool(
            "add",
            arguments=Json::object({
              "a": Json::number(2),
              "b": Json::number(3),
            }),
            meta=Json::object({ "progressToken": Json::string("live") }),
          )
          assert_eq(
            result.structured_content,
            Some(Json::object({ "sum": Json::number(5) })),
          )
          // The progress notification travelled in the SSE response stream.
          guard next_notification(client)
            is Progress(message=Some("halfway"), ..) else {
            fail("expected SSE progress")
          }
          let readme = client.read_resource("file:///readme.md")
          assert_eq(readme.contents.length(), 1)
          client.close()
          assert_eq(server.session_count(), 0)
        }
        run() catch {
          e => failure.val = Some(e.to_string())
        }
        Success(())
      },
    )
    assert_eq(failure.val, None)
    guard outcome is Success(_) else { fail("live HTTP server failed") }
  })
}

///|
async test "live: stdio client against a scripted /bin/sh server process" {
  // A minimal NDJSON MCP server written in POSIX sh: it answers initialize and
  // tools/list with canned lines and exits when stdin closes.
  let script =
    #|IFS= read -r line || exit 1
    #|printf '%s\n' '{"jsonrpc":"2.0","id":0,"result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{}},"serverInfo":{"name":"sh","version":"1"}}}'
    #|IFS= read -r line || exit 1
    #|IFS= read -r line || exit 1
    #|printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"tools":[{"name":"echo","inputSchema":{"type":"object"}}]}}'
    #|while IFS= read -r line; do :; done
    #|exit 0
  @async.with_task_group(tg => {
    let scope = @Async.AsyncScope::new()
    defer (@async.protect_from_cancel(() => {
      ignore(scope.close_sequential(Succeeded, 5000))
    }) catch {
      _ => ()
    })
    let client = @Mcp.McpClient::stdio(
      tg,
      scope,
      @Platform.ChildProcess::make("/bin/sh", args=["-c", script]),
    )
    assert_eq(client.server_info().map(i => i.name), Some("sh"))
    assert_eq(client.list_tools().map(t => t.name), ["echo"])
    // Closing ends the child's stdin; the script exits on EOF.
    client.close()
    let closed = client_error(() => client.ping())
    guard closed.reason() is ClosedError(..) else {
      fail("expected ClosedError, got \{closed}")
    }
  })
}

///|
async test "live: stdio client reports a server that exits" {
  @async.with_task_group(tg => {
    let scope = @Async.AsyncScope::new()
    defer (@async.protect_from_cancel(() => {
      ignore(scope.close_sequential(Succeeded, 5000))
    }) catch {
      _ => ()
    })
    let gone = client_error(() => {
      @Mcp.McpClient::stdio(
        tg,
        scope,
        // Read the initialize frame first: exiting before the client writes
        // would race the stdin write (EPIPE, "MCP stdin failed") against EOF.
        @Platform.ChildProcess::make("/bin/sh", args=["-c", "read line; exit 3"]),
        timeout_ms=10000,
      )
    })
    assert_eq(
      gone.reason(),
      TransportError(description=Some("MCP server closed stdout")),
    )
  })
}

///|
async test "live: server and client over real OS pipes relayed by /bin/cat" {
  // client -> cat#1 -> server and server -> cat#2 -> client: every frame
  // crosses two OS pipes, so chunk boundaries are whatever the kernel picks.
  @async.with_task_group(tg => {
    let scope = @Async.AsyncScope::new()
    defer (@async.protect_from_cancel(() => {
      ignore(scope.close_sequential(Succeeded, 5000))
    }) catch {
      _ => ()
    })
    let spawner = @Platform.ChildProcessSpawner::live()
    let relay = () => {
      @Platform.ChildProcess::make("/bin/cat")
      .stdin(Pipe)
      .stdout(Pipe)
      .stderr(Inherit)
    }
    guard spawner.spawn(relay(), scope) is Success(to_server) &&
      spawner.spawn(relay(), scope) is Success(to_client) else {
      fail("cannot spawn /bin/cat")
    }
    let server = e2e_server()
    tg.spawn_bg(() => server.serve_ndjson(to_server.stdout(), to_client.stdin()))
    let client = @Mcp.McpClient::ndjson(
      tg,
      to_client.stdout(),
      to_server.stdin(),
    )
    assert_eq(client.server_info().map(i => i.name), Some("e2e"))
    // A large argument forces frames bigger than a pipe buffer.
    let big = "x".repeat(200_000)
    server.register_tool(
      @Mcp.McpTool::make_raw(object_tool("len"), handler=(args, _ctx) => {
        let n = match args {
          Object(m) =>
            match m.get("s") {
              Some(String(s)) => s.length()
              _ => -1
            }
          _ => -1
        }
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("\{n}")])
      }),
    )
    let result = client.call_tool(
      "len",
      arguments=Json::object({ "s": Json::string(big) }),
    )
    assert_eq(text_of(result), "200000")
    let sum = client.call_tool_schema(
      "add",
      sum_schema(),
      arguments=Json::object({ "a": Json::number(1), "b": Json::number(2) }),
    )
    assert_eq(sum.sum, 3)
    client.close()
  })
}
