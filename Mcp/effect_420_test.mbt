///|
async test "Mcp 4.2.0: a null success schema has no output schema and returns no content" {
  let server = @Mcp.McpServer::make(name="test", version="1.0")
  let params_s = @Schema.Schema::struct1(
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=n => n,
    deconstruct=n => n,
  )
  let void_tool = @Mcp.McpTool::make(
    "noop",
    parameters=params_s,
    success=@Schema.Schema::null(),
    handler=(_name, _ctx) => (),
  )
  assert_eq(void_tool.descriptor().output_schema, None)
  server.register_tool(void_tool)
  @async.with_task_group(tg => {
    let client = @Mcp.McpTest::make_client(tg, server)
    defer (@async.protect_from_cancel(() => client.close()) catch { _ => () })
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
