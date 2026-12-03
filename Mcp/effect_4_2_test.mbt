// Effect 4.2.0: failed tool results carry McpSchema.ToolErrorInfo in _meta.

///|
fn tool_error_info(result : @Mcp.CallToolResult) -> Json? {
  match result.meta {
    Some(Object(m)) => m.get(@Mcp.TOOL_ERROR_META_KEY)
    _ => None
  }
}

///|
async test "failed tool results are classified in _meta like Effect 4.2.0" {
  @async.with_task_group(tg => {
    let server = e2e_server()
    server.register_tool(
      @Mcp.McpTool::make(
        "tagged",
        parameters=add_args_schema(),
        success=sum_schema(),
        handler=(_args, _ctx) => {
          raise @Mcp.McpToolFailure(
            message="boom",
            payload=Some(
              Json::object({
                "_tag": Json::string("Boom"),
                "message": Json::string("boom"),
              }),
            ),
          )
        },
      ),
    )
    let args = Json::object({ "a": Json::number(1), "b": Json::number(2) })
    let client = @Mcp.McpTest::make_client(tg, server)
    let kind = (name : String, arguments : Json) => {
      tool_error_info(client.call_tool(name, arguments~))
    }
    assert_eq(
      kind("fail", args),
      Some(Json::object({ "kind": Json::string("internal") })),
    )
    assert_eq(
      kind("declared", args),
      Some(Json::object({ "kind": Json::string("failure") })),
    )
    assert_eq(
      kind("tagged", args),
      Some(
        Json::object({
          "kind": Json::string("failure"),
          "tag": Json::string("Boom"),
        }),
      ),
    )
    assert_eq(
      kind("add", Json::object({ "a": Json::string("x") })),
      Some(Json::object({ "kind": Json::string("invalidInput") })),
    )
    // Successful results carry no classification
    assert_eq(kind("add", args), None)
    client.close()
  })
}

///|
async test "a string success schema returns the raw text without structured content" {
  @async.with_task_group(tg => {
    let server = e2e_server()
    server.register_tool(
      @Mcp.McpTool::make(
        "greet",
        parameters=add_args_schema(),
        success=@Schema.Schema::string(),
        handler=(_args, _ctx) => "hello \"world\"",
      ),
    )
    let client = @Mcp.McpTest::make_client(tg, server)
    let args = Json::object({ "a": Json::number(1), "b": Json::number(2) })
    let result = client.call_tool("greet", arguments=args)
    assert_eq(text_of(result), "hello \"world\"")
    assert_eq(result.structured_content, None)
    let tools = client.list_tools()
    guard tools.search_by(t => t.name == "greet") is Some(i) else {
      fail("greet")
    }
    assert_eq(tools[i].output_schema, None)
    client.close()
  })
}

///|
async test "McpServer::http_router max_sessions evicts the least recently used idle session" {
  @async.with_task_group(tg => {
    let server = wire_server()
    let next = Ref(0)
    let client = server
      .http_router(tg, max_sessions=Some(2), session_id_generator=() => {
        next.val += 1
        "s\{next.val}"
      })
      .to_client()
    let headers = [
      ("content-type", "application/json"),
      ("accept", "application/json, text/event-stream"),
    ]
    let init = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}"
    let ping = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}"
    let status_of = (body : String, sid : String?) => {
      let h = headers.copy()
      if sid is Some(_) {
        h.push(("mcp-session-id", "$SID"))
        h.push(("mcp-protocol-version", "2025-11-25"))
      }
      match client.execute(http_step_request("POST", h, Some(body), sid)) {
        Success(resp) => resp.status
        _ => -1
      }
    }
    assert_eq(status_of(init, None), 200) // s1
    assert_eq(status_of(init, None), 200) // s2
    // s1 is used again, so s2 is now the least recently used session
    assert_eq(status_of(ping, Some("s1")), 200)
    assert_eq(status_of(init, None), 200) // s3 evicts s2
    assert_eq(server.session_count(), 2)
    assert_eq(status_of(ping, Some("s2")), 404)
    assert_eq(status_of(ping, Some("s1")), 200)
    assert_eq(status_of(ping, Some("s3")), 200)
  })
}

///|
async test "McpServer::http_router and layer_http reject a non-positive max_sessions" {
  @async.with_task_group(tg => {
    let server = wire_server()
    for limit in [0, -1] {
      let raised = try {
        ignore(server.http_router(tg, max_sessions=Some(limit)))
        None
      } catch {
        @Mcp.McpIllegalArgumentError(e) => Some(e.message)
      }
      guard raised is Some(message) else {
        fail("http_router(max_sessions=Some(\{limit})) should raise")
      }
      assert_true(message.contains("max_sessions must be a positive integer"))
      assert_true(message.contains("got \{limit}"))
    }
    // None is unbounded, and any positive limit is accepted
    ignore(server.http_router(tg, max_sessions=None))
    ignore(server.http_router(tg, max_sessions=Some(1)))
    let layer = @Mcp.McpServer::layer_http(tg, max_sessions=Some(0)).provide(
      @Layer.Layer::succeed(@Mcp.McpServer::tag(), server),
    )
    let scope = @Async.AsyncScope::new()
    match layer.build_scoped(scope) {
      ExitFailure(cause) =>
        assert_true(cause.find_fail() is Some(e) && e.message.contains("got 0"))
      _ => fail("layer_http(max_sessions=Some(0)) should fail")
    }
    ignore(scope.close_sequential(Succeeded, 5000))
  })
}

///|
async test "McpServer::http_router max_sessions never evicts a session with a running request" {
  @async.with_task_group(tg => {
    let server = wire_server()
    let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    let release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    server.register_tool(
      @Mcp.McpTool::make(
        "block",
        parameters=add_args_schema(),
        success=sum_schema(),
        handler=(args, _ctx) => {
          ignore(started.succeed(()))
          ignore(release.wait())
          { sum: args.a + args.b, }
        },
      ),
    )
    let next = Ref(0)
    let client = server
      .http_router(tg, max_sessions=Some(1), session_id_generator=() => {
        next.val += 1
        "s\{next.val}"
      })
      .to_client()
    let headers = [
      ("content-type", "application/json"),
      ("accept", "application/json, text/event-stream"),
    ]
    let init = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}"
    let ping = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}"
    let call = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"block\",\"arguments\":{\"a\":1,\"b\":2}}}"
    let status_of = async fn(body : String, sid : String?) -> Int32 {
      let h = headers.copy()
      if sid is Some(_) {
        h.push(("mcp-session-id", "$SID"))
        h.push(("mcp-protocol-version", "2025-11-25"))
      }
      match client.execute(http_step_request("POST", h, Some(body), sid)) {
        Success(resp) => {
          // read the whole (JSON or SSE) body so the request completes
          ignore(resp.text())
          resp.status
        }
        _ => -1
      }
    }
    assert_eq(status_of(init, None), 200) // s1
    // s1 is busy until \`release\` completes
    let busy = tg.spawn(() => status_of(call, Some("s1")))
    ignore(started.wait())
    // at capacity, but the only session is busy: nothing is evicted and the
    // count goes over the limit
    assert_eq(status_of(init, None), 200) // s2
    assert_eq(server.session_count(), 2)
    ignore(release.succeed(()))
    assert_eq(busy.wait(), 200)
    assert_eq(status_of(ping, Some("s1")), 200)
    // both are idle now: the next initialize evicts down to the limit,
    // least recently used first
    assert_eq(status_of(init, None), 200) // s3
    assert_eq(server.session_count(), 1)
    assert_eq(status_of(ping, Some("s1")), 404)
    assert_eq(status_of(ping, Some("s2")), 404)
    assert_eq(status_of(ping, Some("s3")), 200)
  })
}
