///|
priv struct Person {
  name : String
}

///|
fn person_schema() -> @Schema.Schema[Person] {
  @Schema.Schema::struct1(
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=name => { name, },
    deconstruct=p => p.name,
  )
}

///|
fn object_tool(name : String) -> @Mcp.Tool {
  {
    name,
    title: None,
    description: None,
    input_schema: Json::object({ "type": Json::string("object") }),
    output_schema: None,
    annotations: None,
    icons: None,
    meta: None,
  }
}

///|
/// A tool that exercises every server-to-client request.
fn reverse_tool() -> @Mcp.McpTool raise {
  @Mcp.McpTool::make_raw(object_tool("reverse"), handler=async fn(_args, ctx) {
    let sampled = ctx.create_message(
      @Mcp.CreateMessageRequest::make(
        [{ role: User, content: [@Mcp.ContentBlock::text("hi")], meta: None, }],
        16,
      ),
    )
    let roots = ctx.list_roots()
    let person = ctx.elicit("Your name?", person_schema())
    ctx.ping()
    @Mcp.CallToolResult::make([
      @Mcp.ContentBlock::text("\{sampled.model}|\{roots[0].uri}|\{person.name}"),
    ])
  })
}

///|
async fn[T] client_error(
  f : async () -> T raise @Mcp.McpClientError,
) -> @Mcp.McpClientError {
  let _ = f() catch { e => return e }
  fail("expected an McpClientError")
}

///|
async fn next_notification(client : @Mcp.McpClient) -> @Mcp.McpNotification {
  @async.with_timeout(5000, () => client.notifications().get())
}

///|
fn text_of(result : @Mcp.CallToolResult) -> String {
  match result.content {
    [TextContent(text~, ..), ..] => text
    _ => "<no text>"
  }
}

///|
async test "tool errors are results in 2025-11-25 and JSON-RPC errors before" {
  @async.with_task_group(tg => {
    let args = Json::object({ "a": Json::number(1), "b": Json::number(2) })
    let latest = @Mcp.McpTest::make_client(tg, e2e_server())
    let failed = latest.call_tool("fail", arguments=args)
    assert_eq(failed.is_error, Some(true))
    assert_eq(text_of(failed), @Mcp.INTERNAL_TOOL_ERROR_MESSAGE)
    let declared = latest.call_tool("declared", arguments=args)
    assert_eq(declared.is_error, Some(true))
    assert_eq(text_of(declared), "{\"reason\":\"denied\"}")
    let invalid = latest.call_tool(
      "add",
      arguments=Json::object({ "a": Json::string("x") }),
    )
    assert_eq(invalid.is_error, Some(true))
    let typed_error = client_error(() => {
      latest.call_tool_schema("fail", sum_schema(), arguments=args)
    })
    assert_eq(typed_error.reason(), ToolError(result=failed))
    let missing = client_error(() => latest.call_tool("missing"))
    assert_eq(
      missing.reason(),
      ProtocolError(
        code=Some(-32602),
        data=None,
        description=Some("Tool 'missing' not found"),
      ),
    )
    latest.close()
    let legacy = @Mcp.McpTest::make_client(
      tg,
      e2e_server(),
      protocol_version=V2025_06_18,
    )
    assert_eq(legacy.protocol_version(), V2025_06_18)
    let invalid = client_error(() => {
      legacy.call_tool(
        "add",
        arguments=Json::object({ "a": Json::string("x") }),
      )
    })
    guard invalid.reason() is ProtocolError(code=Some(-32602), ..) else {
      fail("expected -32602, got \{invalid}")
    }
    // A non-declared handler failure is scrubbed to the internal tool message.
    let failed = legacy.call_tool("fail", arguments=args)
    assert_eq(failed.is_error, Some(true))
    assert_eq(text_of(failed), @Mcp.INTERNAL_TOOL_ERROR_MESSAGE)
    legacy.close()
  })
}

///|
async test "resources, templates, prompts and completions" {
  @async.with_task_group(tg => {
    let client = @Mcp.McpTest::make_client(tg, e2e_server())
    let resources = client.list_resources()
    assert_eq(resources.map(r => r.uri), ["file:///readme.md"])
    let templates = client.list_resource_templates()
    assert_eq(templates.map(t => t.uri_template), ["users://{id}/profile"])
    let readme = client.read_resource("file:///readme.md")
    assert_eq(readme.contents, [
      TextResourceContents(
        uri="file:///readme.md",
        mime_type=Some("text/markdown"),
        text="# Hello",
        meta=None,
      ),
    ])
    let profile = client.read_resource("users://alice/profile")
    assert_eq(profile.contents, [
      @Mcp.ResourceContents::text("users://alice/profile", "user alice"),
    ])
    let not_found = client_error(() => client.read_resource("users://alice"))
    assert_eq(
      not_found.reason(),
      ProtocolError(
        code=Some(-32002),
        data=None,
        description=Some("Resource 'users://alice' not found"),
      ),
    )
    let prompts = client.list_prompts()
    assert_eq(prompts.map(p => p.name), ["greet"])
    let greeting = client.get_prompt("greet", arguments=[("name", "Ada")])
    assert_eq(greeting.description, Some("Greet someone"))
    assert_eq(greeting.messages, [@Mcp.PromptMessage::user_text("Hello, Ada!")])
    let missing = client_error(() => client.get_prompt("greet"))
    assert_eq(missing.message(), "Missing key\n  at [\"name\"] (code -32602)")
    let completed = client.complete(
      ResourceTemplateReference(uri="users://{id}/profile"),
      "id",
      "al",
    )
    assert_eq(completed.values, ["alice", "albert"])
    assert_eq(completed.total, Some(2))
    assert_eq(completed.has_more, Some(false))
    let unknown = client_error(() => {
      client.complete(PromptReference(name="greet", title=None), "name", "")
    })
    assert_eq(
      unknown.message(),
      "Unknown completion reference or argument (code -32602)",
    )
    client.close()
  })
}

///|
async test "progress, logging levels, subscriptions and list_changed notifications" {
  @async.with_task_group(tg => {
    let server = e2e_server()
    let client = @Mcp.McpTest::make_client(tg, server)
    let args = Json::object({ "a": Json::number(1), "b": Json::number(1) })
    let meta = Json::object({ "progressToken": Json::string("tok") })
    ignore(client.call_tool("add", arguments=args, meta~))
    assert_eq(
      next_notification(client),
      Progress(
        progress_token=Json::string("tok"),
        progress=0.5,
        total=Some(1.0),
        message=Some("halfway"),
      ),
    )
    assert_eq(
      next_notification(client),
      LoggingMessage(level=Info, logger=None, data=Json::string("adding")),
    )
    // Raising the level filters the Info log; progress still flows.
    client.set_level(Warning)
    ignore(client.call_tool("add", arguments=args, meta~))
    guard next_notification(client) is Progress(..) else { fail("progress") }
    server.log(Error, Json::string("disk full"), logger="fs")
    assert_eq(
      next_notification(client),
      LoggingMessage(
        level=Error,
        logger=Some("fs"),
        data=Json::string("disk full"),
      ),
    )
    // Only subscribed resources produce updates.
    client.subscribe("file:///readme.md")
    server.notify_resource_updated("file:///other.md")
    server.notify_resource_updated("file:///readme.md")
    assert_eq(
      next_notification(client),
      ResourceUpdated(uri="file:///readme.md"),
    )
    client.unsubscribe("file:///readme.md")
    server.notify_resource_updated("file:///readme.md")
    ignore(server.remove_tool("declared"))
    assert_eq(next_notification(client), ToolListChanged)
    assert_eq(client.list_tools().map(t => t.name), ["add", "fail"])
    client.close()
  })
}

///|
async test "sampling, roots, elicitation and ping from server to client" {
  @async.with_task_group(tg => {
    let server = e2e_server()
    server.register_tool(reverse_tool())
    let seen : Array[String] = []
    let handlers = @Mcp.McpClientHandlers::make(
      sampling=req => {
        seen.push("sampling:\{req.max_tokens}")
        {
          role: Assistant,
          content: [@Mcp.ContentBlock::text("hello")],
          model: "test-model",
          stop_reason: Some("endTurn"),
          meta: None,
        }
      },
      roots=() => [{ uri: "file:///work", name: Some("work"), meta: None, }],
      elicitation=req => {
        guard req is FormElicitation(message~, requested_schema~) else {
          fail("expected form elicitation")
        }
        seen.push("elicit:\{message}")
        assert_eq(
          requested_schema.stringify(),
          "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}},\"required\":[\"name\"],\"additionalProperties\":false}",
        )
        ElicitAccept(Some(Json::object({ "name": Json::string("Ada") })))
      },
    )
    let client = @Mcp.McpTest::make_client(tg, server, handlers~)
    let result = client.call_tool("reverse")
    assert_eq(text_of(result), "test-model|file:///work|Ada")
    assert_eq(seen, ["sampling:16", "elicit:Your name?"])
    client.close()
    // Without handlers the client advertises nothing and the server refuses.
    let bare = @Mcp.McpTest::make_client(tg, server)
    let refused = bare.call_tool("reverse")
    assert_eq(refused.is_error, Some(true))
    bare.close()
  })
}

///|
async test "version negotiation, legacy projection and explicit version mismatch" {
  @async.with_task_group(tg => {
    let legacy = @Mcp.McpTest::make_client(
      tg,
      e2e_server(),
      protocol_version=V2024_11_05,
    )
    assert_eq(legacy.protocol_version(), V2024_11_05)
    assert_false(legacy.capabilities().completions)
    let tools = legacy.list_tools()
    // 2024-11-05 has no outputSchema or title.
    assert_true(
      tools.iter().all(t => t.output_schema is None && t.title is None),
    )
    legacy.close()
    let only_old = @Mcp.McpServer::make(name="old", version="0", protocols=[
      V2025_06_18,
    ])
    let mismatch = client_error(() => @Mcp.McpTest::make_client(tg, only_old))
    assert_eq(
      mismatch.reason(),
      UnsupportedError(
        description="Server does not support the explicitly selected protocol version",
      ),
    )
  })
}

///|
async test "timeouts cancel the server handler and closed clients fail fast" {
  @async.with_task_group(tg => {
    let server = @Mcp.McpServer::make(name="slow", version="1")
    let started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
    let cancelled : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
    server.register_tool(
      @Mcp.McpTool::make_raw(object_tool("sleep"), handler=async fn(
        _args,
        _ctx,
      ) {
        defer ignore(cancelled.try_put(()))
        ignore(started.try_put(()))
        @async.sleep(3_600_000)
        @Mcp.CallToolResult::make([])
      }),
    )
    let client = @Mcp.McpTest::make_client(tg, server)
    let timed_out = client_error(() => client.call_tool("sleep", timeout_ms=50))
    assert_eq(timed_out.reason(), TimeoutError(operation="tools/call"))
    assert_eq(timed_out.message(), "MCP tools/call deadline exceeded")
    @async.with_timeout(5000, () => started.get())
    // notifications/cancelled interrupts the handler.
    @async.with_timeout(5000, () => cancelled.get())
    client.close()
    let closed = client_error(() => client.ping())
    guard closed.reason() is ClosedError(session_expired=false, ..) else {
      fail("expected ClosedError, got \{closed}")
    }
  })
}
