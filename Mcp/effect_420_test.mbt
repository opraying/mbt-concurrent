///|
async test "Mcp 4.2.0: McpTool string result returns plain text without structured_content and void omits output_schema" {
  let server = @Mcp.McpServer::make(name="test", version="1.0")
  let params_s = @Schema.Schema::struct1(
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=n => n,
    deconstruct=n => n,
  )
  let greet_tool = @Mcp.McpTool::make(
    "greet",
    parameters=params_s,
    success=@Schema.Schema::string(),
    handler=(name, _ctx) => "Hello, \{name}!",
  )
  let void_tool = @Mcp.McpTool::make(
    "noop",
    parameters=params_s,
    success=@Schema.Schema::null(),
    handler=(_name, _ctx) => (),
  )
  assert_eq(greet_tool.descriptor().output_schema, None)
  assert_eq(void_tool.descriptor().output_schema, None)
  server.register_tool(greet_tool)
  server.register_tool(void_tool)
  @async.with_task_group(tg => {
    let client = @Mcp.McpTest::make_client(tg, server)
    defer (@async.protect_from_cancel(() => client.close()) catch { _ => () })
    let greet_res = client.call_tool(
      "greet",
      arguments=Json::object({ "name": Json::string("Ada") }),
    )
    assert_eq(greet_res.content, [@Mcp.ContentBlock::text("Hello, Ada!")])
    assert_eq(greet_res.structured_content, None)
    let noop_res = client.call_tool(
      "noop",
      arguments=Json::object({ "name": Json::string("Ada") }),
    )
    assert_eq(noop_res.content, [])
    assert_eq(noop_res.structured_content, None)
  })
}

///|
async test "Mcp 4.2.0: legacy 2024-11-05 and 2025-03-26 tool input schemas preserve $defs" {
  let server = @Mcp.McpServer::make(name="defs-srv", version="1.0")
  let raw_tool = @Mcp.McpTool::make_raw(
    {
      name: "with_defs",
      title: None,
      description: Some("uses $defs"),
      input_schema: Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "item": Json::object({ "$ref": Json::string("#/$defs/Item") }),
        }),
        "$defs": Json::object({
          "Item": Json::object({ "type": Json::string("string") }),
        }),
      }),
      output_schema: None,
      annotations: None,
      icons: None,
      meta: None,
    },
    handler=(_args, _ctx) => {
      content: [@Mcp.ContentBlock::text("ok")],
      structured_content: None,
      is_error: Some(false),
      meta: None,
    },
  )
  server.register_tool(raw_tool)
  @async.with_task_group(tg => {
    for
      ver in [
        @Mcp.ProtocolVersion::V2024_11_05,
        @Mcp.ProtocolVersion::V2025_03_26,
      ] {
      let client = @Mcp.McpTest::make_client(tg, server, protocol_version=ver)
      defer (@async.protect_from_cancel(() => client.close()) catch { _ => () })
      let tools = client.list_tools()
      assert_eq(tools.length(), 1)
      match tools[0].input_schema {
        Object(m) => assert_true(m.get("$defs") is Some(Object(_)))
        _ => fail("expected object input_schema")
      }
    }
  })
}

///|
async test "Mcp 4.2.0: McpServer::http_router max_sessions evicts LRU idle session and returns 404" {
  let server = @Mcp.McpServer::make(name="cap", version="1.0")
  let seq = Ref(0)
  @async.with_task_group(tg => {
    let router = server.http_router(tg, path="/mcp", max_sessions=Some(2), session_id_generator=() => {
      seq.val += 1
      "sid-\{seq.val}"
    })
    let client = router.to_client()
    let init_body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"c\",\"version\":\"1\"}}}"
    let post = async fn(
      sid : String?,
      body : String,
    ) -> @Http.HttpClientResponse {
      let mut req = @Http.HttpClientRequest::post("http://localhost/mcp")
        .set_header("content-type", "application/json")
        .set_header("accept", "application/json, text/event-stream")
        .set_body(@Http.HttpBody::text(body, content_type="application/json"))
      if sid is Some(id) {
        req = req.set_header("mcp-session-id", id)
      }
      match client.execute(req) {
        Success(r) => r
        _ => fail("expected HTTP response")
      }
    }
    let r1 = post(None, init_body)
    assert_eq(r1.status, 200)
    assert_eq(r1.headers.get("mcp-session-id"), Some("sid-1"))
    let r2 = post(None, init_body)
    assert_eq(r2.status, 200)
    assert_eq(r2.headers.get("mcp-session-id"), Some("sid-2"))
    // Touch sid-1 so sid-2 becomes LRU
    let ping_body = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}"
    let p1 = post(Some("sid-1"), ping_body)
    assert_eq(p1.status, 200)
    // Initializing sid-3 must evict sid-2 (LRU), keeping sid-1
    let r3 = post(None, init_body)
    assert_eq(r3.status, 200)
    assert_eq(r3.headers.get("mcp-session-id"), Some("sid-3"))
    let p1_after = post(Some("sid-1"), ping_body)
    assert_eq(p1_after.status, 200)
    let p2_after = post(Some("sid-2"), ping_body)
    assert_eq(p2_after.status, 404)
  })
}
