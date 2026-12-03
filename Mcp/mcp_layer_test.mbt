///|
fn layered_registrations() -> @Layer.Layer[String] raise {
  let add = @Mcp.McpTool::make(
    "add",
    parameters=add_args_schema(),
    success=sum_schema(),
    handler=(args, _ctx) => { sum: args.a + args.b, },
  )
  @Layer.Layer::merge_all([
    @Mcp.McpServer::toolkit(@Mcp.McpToolkit::make([add])),
    @Mcp.McpServer::resource(@Mcp.Resource::make("mem://note", "note"), content=_ => {
      ResourceText("remember")
    }),
    @Mcp.McpServer::resource_template(
      @Mcp.ResourceTemplate::make("mem://notes/{id}", "notes"),
      content=(_uri, params, _ctx) => {
        ResourceText(params.get("id").unwrap_or(""))
      },
    ),
    @Mcp.McpServer::prompt(
      {
        name: "hi",
        title: None,
        description: None,
        arguments: None,
        icons: None,
        meta: None,
      },
      content=(_args, _ctx) => PromptText("hi"),
    ),
  ])
}

///|
async test "layers: registrations, stdio and HTTP transports from one server layer" {
  @async.with_task_group(tg => {
    let (stdio, handle) = @Platform.Stdio::memory(stdin_chunks=[
      @utf8.encode(INIT_2025_11_25 + "\n"),
    ])
    let app = @Layer.Layer::merge_all([
      layered_registrations(),
      @Mcp.McpServer::layer_stdio(tg, stdio~),
      @Mcp.McpServer::layer_http(tg, path="/rpc/mcp").map_error(e => e.message),
    ]).provide_merge(@Mcp.McpServer::layer(name="layered", version="2.0.0"))
    let scope = @Async.AsyncScope::new()
    defer (@async.protect_from_cancel(() => {
      ignore(scope.close_sequential(Succeeded, 5000))
    }) catch {
      _ => ()
    })
    guard app.build_scoped(scope) is ExitSuccess(ctx) else {
      fail("layer build failed")
    }
    guard ctx.get(@Mcp.McpServer::tag()) is Some(server) &&
      ctx.get(@Http.HttpRouter::tag()) is Some(router) else {
      fail("missing McpServer or HttpRouter")
    }
    assert_eq(server.server_info().name, "layered")
    // HTTP: the router from the context serves the registered features.
    let client = @Mcp.McpClient::http(
      tg,
      "http://mcp.test/rpc/mcp",
      http_client=router.to_client(),
    )
    assert_eq(client.list_tools().map(t => t.name), ["add"])
    assert_eq(client.list_resources().map(r => r.uri), ["mem://note"])
    assert_eq(client.list_resource_templates().length(), 1)
    assert_eq(client.list_prompts().map(p => p.name), ["hi"])
    let note = client.read_resource("mem://notes/42")
    assert_eq(note.contents, [
      @Mcp.ResourceContents::text("mem://notes/42", "42"),
    ])
    client.close()
    // stdio: the background server answered initialize on the memory stdout.
    for i = 0
        i < 500 && !handle.stdout_string().contains("\"id\":1")
        i = i + 1 {
      @async.sleep(10)
    }
    let out = handle.stdout_string()
    assert_true(
      out.contains(
        "\"serverInfo\":{\"name\":\"layered\",\"version\":\"2.0.0\"}",
      ),
    )
    assert_true(out.has_suffix("\n"))
  })
}

///|
async test "layers: McpClient::layer_http uses the context HttpClient and closes with the scope" {
  @async.with_task_group(tg => {
    let server = wire_server()
    let router = server.http_router(tg, allow_session_termination=true)
    let layer = @Mcp.McpClient::layer_http(tg, "http://mcp.test/mcp").provide(
      @Layer.Layer::succeed(@Http.HttpClient::tag(), router.to_client()),
    )
    let scope = @Async.AsyncScope::new()
    guard layer.build_scoped(scope) is ExitSuccess(ctx) else {
      fail("client layer failed")
    }
    guard ctx.get(@Mcp.McpClient::tag()) is Some(client) else {
      fail("missing McpClient")
    }
    client.ping()
    assert_eq(server.session_count(), 1)
    ignore(scope.close_sequential(Succeeded, 5000))
    // The scope finalizer closed the client, which terminated the session.
    assert_eq(server.session_count(), 0)
    // A missing server fails the layer with the client error.
    let failing = @Mcp.McpClient::layer_http(tg, "http://mcp.test/none").provide(
      @Layer.Layer::succeed(@Http.HttpClient::tag(), router.to_client()),
    )
    let scope2 = @Async.AsyncScope::new()
    guard failing.build_scoped(scope2) is ExitFailure(_) else {
      fail("expected the layer to fail")
    }
    ignore(scope2.close_sequential(Succeeded, 5000))
  })
}

///|
async test "layers: registration layers require McpServer in the context" {
  let scope = @Async.AsyncScope::new()
  let orphan : @Layer.Layer[String] = @Mcp.McpServer::toolkit(
    @Mcp.McpToolkit::make([]),
  )
  guard orphan.build_scoped(scope) is ExitFailure(_) else {
    fail("expected a defect without McpServer")
  }
  ignore(scope.close_sequential(Succeeded, 5000))
}
