///|
test "decodeNameHeader handles overlapping sentinel without panicking" {
  assert_eq(
    @Mcp.McpServer::decode_name_header("=?base64?="),
    Some("=?base64?="),
  )
  assert_eq(@Mcp.McpServer::decode_name_header("=?base64??="), Some(""))
}

///|
async test "McpMiddleware::combine preserves visibility gate and skips inner plain middleware on list" {
  @async.with_task_group(tg => {
    let trace : Array[String] = []
    let inner_plain = @Mcp.McpServer::middleware(async fn(inner, opts) {
      trace.push("inner:\{opts.method_name}:\{opts.target}")
      inner()
    })
    let gate = @Mcp.McpServer::visibility(opts => {
      trace.push("gate:\{opts.method_name}:\{opts.target}")
      opts.target != "secret"
    })
    let outer_plain = @Mcp.McpServer::middleware(async fn(inner, opts) {
      trace.push("outer:\{opts.method_name}:\{opts.target}")
      inner()
    })
    let combined = inner_plain.combine(gate).combine(outer_plain)

    let server = @Mcp.McpServer::make(name="mw-combine", version="1.0")
    server.register_tool(
      @Mcp.McpTool::make_raw(object_tool("public"), handler=(_args, _ctx) => {
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("ok")])
      }),
      middleware=[combined],
    )
    server.register_tool(
      @Mcp.McpTool::make_raw(object_tool("secret"), handler=(_args, _ctx) => {
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("nope")])
      }),
      middleware=[combined],
    )

    let client = @Mcp.McpTest::make_client(tg, server)
    defer (@async.protect_from_cancel(() => client.close()) catch { _ => () })

    let tools = client.list_tools()
    assert_eq(tools.map(t => t.name), ["public"])
    // Inner plain middleware strictly inside the visibility gate must NOT run on list.
    for entry in trace {
      assert_false(entry.has_prefix("inner:tools/list"))
    }
    assert_true(trace.contains("outer:tools/list:public"))
    assert_true(trace.contains("gate:tools/list:public"))
    assert_true(trace.contains("gate:tools/list:secret"))

    trace.clear()
    let res = client.call_tool("public", arguments=Json::object({}))
    assert_eq(res.content.length(), 1)
    // On call, outer runs outside gate, which runs outside inner.
    assert_eq(trace, [
      "outer:tools/call:public", "gate:tools/call:public", "inner:tools/call:public",
    ])

    let mut secret_failed = false
    ignore(client.call_tool("secret", arguments=Json::object({}))) catch {
      _ => secret_failed = true
    }
    assert_true(secret_failed)
  })
}

///|
async test "McpClient::request cancellation sends notifications/cancelled and server does not reply with internal error" {
  @async.with_task_group(tg => {
    let started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
    let handler_cancelled : Ref[Bool] = { val: false, }
    let server = @Mcp.McpServer::make(name="cancel-srv", version="1.0")
    server.register_tool(
      @Mcp.McpTool::make_raw(object_tool("slow"), handler=async fn(
        _args,
        _ctx,
      ) {
        ignore(started.try_put(()) catch { _ => false })
        defer (if @async.is_being_cancelled() { handler_cancelled.val = true })
        @async.sleep(10000)
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("done")])
      }),
    )
    let client = @Mcp.McpTest::make_client(tg, server)
    defer (@async.protect_from_cancel(() => client.close()) catch { _ => () })

    let call_task = tg.spawn(allow_failure=true, async fn() {
      ignore(client.call_tool("slow", arguments=Json::object({})))
    })
    started.get()
    call_task.cancel()
    // Wait briefly for notifications/cancelled to propagate to the server handler.
    for _ in 0..<50 {
      if handler_cancelled.val {
        break
      }
      @async.sleep(10)
    }
    assert_true(handler_cancelled.val)
    // Connection remains healthy after cancellation.
    client.ping()
  })
}
