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
