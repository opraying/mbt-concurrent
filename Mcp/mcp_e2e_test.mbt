///|
priv struct AddArgs {
  a : Int32
  b : Int32
}

///|
priv struct Sum {
  sum : Int32
}

///|
fn add_args_schema() -> @Schema.Schema[AddArgs] {
  @Schema.Schema::struct2(
    @Schema.Field::required("a", @Schema.Schema::int()),
    @Schema.Field::required("b", @Schema.Schema::int()),
    build=(a, b) => { a, b, },
    deconstruct=x => (x.a, x.b),
  )
}

///|
fn sum_schema() -> @Schema.Schema[Sum] {
  @Schema.Schema::struct1(
    @Schema.Field::required("sum", @Schema.Schema::int()),
    build=sum => { sum, },
    deconstruct=x => x.sum,
  )
}

///|
fn e2e_server() -> @Mcp.McpServer raise {
  let server = @Mcp.McpServer::make(
    name="e2e",
    version="1.2.3",
    instructions="Use the add tool.",
  )
  server.register_tool(
    @Mcp.McpTool::make(
      "add",
      description="Add two integers",
      parameters=add_args_schema(),
      success=sum_schema(),
      read_only=true,
      handler=fn(args, ctx) {
        ctx.progress(0.5, total=1.0, message="halfway")
        ctx.log(Info, Json::string("adding"))
        { sum: args.a + args.b, }
      },
    ),
  )
  server.register_tool(
    @Mcp.McpTool::make(
      "fail",
      parameters=add_args_schema(),
      success=sum_schema(),
      handler=(_args, _ctx) => fail("boom"),
    ),
  )
  server.register_tool(
    @Mcp.McpTool::make(
      "declared",
      parameters=add_args_schema(),
      success=sum_schema(),
      handler=(_args, _ctx) => {
        raise @Mcp.McpToolFailure(
          message="nope",
          payload=Some(Json::object({ "reason": Json::string("denied") })),
        )
      },
    ),
  )
  server.register_resource(
    @Mcp.Resource::make(
      "file:///readme.md",
      "readme",
      mime_type="text/markdown",
    ),
    content=fn(_ctx) { ResourceText("# Hello") },
  )
  server.register_resource_template(
    @Mcp.ResourceTemplate::make("users://{id}/profile", "user profile"),
    content=fn(uri, params, _ctx) {
      ResourceResult({
        contents: [
          @Mcp.ResourceContents::text(
            uri,
            "user \{params.get("id").unwrap_or("?")}",
          ),
        ],
        meta: None,
      })
    },
    completions=[
      (
        "id",
        fn(value, _ctx) {
          ["alice", "albert", "bob"].filter(x => x.has_prefix(value))
        },
      ),
    ],
  )
  server.register_prompt(
    {
      name: "greet",
      title: None,
      description: Some("Greet someone"),
      arguments: Some([@Mcp.PromptArgument::make("name", required=true)]),
      icons: None,
      meta: None,
    },
    content=fn(args, _ctx) {
      PromptText("Hello, \{args.get("name").unwrap_or("")}!")
    },
  )
  server
}

///|
async test "McpTest: initialize handshake negotiates 2025-11-25 and advertises capabilities" {
  @async.with_task_group(tg => {
    let client = @Mcp.McpTest::make_client(tg, e2e_server())
    assert_eq(client.protocol_version(), V2025_11_25)
    let caps = client.capabilities()
    assert_true(caps.tools && caps.tools_list_changed)
    assert_true(caps.resources && caps.resources_subscribe)
    assert_true(caps.prompts && caps.logging && caps.completions)
    assert_eq(client.server_info().map(i => i.name), Some("e2e"))
    assert_eq(client.instructions(), Some("Use the add tool."))
    client.ping()
    client.close()
  })
}

///|
async test "McpTest: tools/list and tools/call with structured content" {
  @async.with_task_group(tg => {
    let client = @Mcp.McpTest::make_client(tg, e2e_server())
    let tools = client.list_tools()
    assert_eq(tools.map(t => t.name), ["add", "fail", "declared"])
    let add = tools[0]
    assert_eq(add.annotations.bind(a => a.read_only_hint), Some(true))
    assert_eq(add.annotations.bind(a => a.destructive_hint), Some(false))
    assert_eq(add.annotations.bind(a => a.open_world_hint), Some(true))
    let result = client.call_tool(
      "add",
      arguments=Json::object({ "a": Json::number(2), "b": Json::number(3) }),
    )
    assert_eq(result.is_error, Some(false))
    assert_eq(
      result.structured_content,
      Some(Json::object({ "sum": Json::number(5) })),
    )
    assert_eq(result.content, [@Mcp.ContentBlock::text("{\"sum\":5}")])
    let typed = client.call_tool_schema(
      "add",
      sum_schema(),
      arguments=Json::object({ "a": Json::number(40), "b": Json::number(2) }),
    )
    assert_eq(typed.sum, 42)
    client.close()
  })
}
