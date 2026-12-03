/// - **Overlay**: higher-order — Layer constructors for MCP servers, registrations and clients (Effect McpServer / McpClient layers).

///|
let mcp_server_tag : @Layer.ServiceTag[McpServer] = @Layer.ServiceTag::new(
  "opraying/concurrent/Mcp/McpServer",
)

///|
let mcp_client_tag : @Layer.ServiceTag[McpClient] = @Layer.ServiceTag::new(
  "opraying/concurrent/Mcp/McpClient",
)

///|
/// Service tag of the `McpServer` in a `@Layer.Context`.
pub fn McpServer::tag() -> @Layer.ServiceTag[McpServer] {
  mcp_server_tag
}

///|
/// Service tag of the `McpClient` in a `@Layer.Context`.
pub fn McpClient::tag() -> @Layer.ServiceTag[McpClient] {
  mcp_client_tag
}

///|
/// Layer providing a new `McpServer` (Effect `McpServer.layer`).
pub fn[E] McpServer::layer(
  name~ : String,
  version~ : String,
  title? : String,
  description? : String,
  website_url? : String,
  icons? : ArrayView[Icon],
  instructions? : String,
  protocols? : ArrayView[ProtocolVersion],
  log_level~ : LoggingLevel = Info,
) -> @Layer.Layer[E] {
  let icons = icons.map(i => i.to_owned())
  let protocols = protocols.map(p => p.to_owned())
  @Layer.Layer::sync(mcp_server_tag, () => {
    McpServer::make(
      name~,
      version~,
      title?,
      description?,
      website_url?,
      icons?=icons.map(i => i[:]),
      instructions?,
      protocols?=protocols.map(p => p[:]),
      log_level~,
    )
  })
}

///|
fn[E] with_server(
  location : String,
  f : (McpServer) -> Unit,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context(fn(ctx, _scope) {
    match ctx.get(mcp_server_tag) {
      Some(server) => {
        f(server)
        Success(ctx)
      }
      None =>
        Defect({
          message: "\{location} requires McpServer in Layer.Context",
          location,
        })
    }
  })
}

///|
/// Layer registering a toolkit on the `McpServer` from the context (Effect
/// `McpServer.toolkit`).
pub fn[E] McpServer::toolkit(toolkit : McpToolkit) -> @Layer.Layer[E] {
  with_server("McpServer::toolkit", s => s.register_toolkit(toolkit))
}

///|
/// Layer registering a static resource (Effect `McpServer.resource`).
pub fn[E] McpServer::resource(
  resource : Resource,
  content~ : async (McpServerContext) -> ResourceContent,
) -> @Layer.Layer[E] {
  with_server("McpServer::resource", s => {
    s.register_resource(resource, content~)
  })
}

///|
/// Layer registering a resource template (Effect `McpServer.resource` with a
/// URI template).
pub fn[E] McpServer::resource_template(
  template : ResourceTemplate,
  content~ : async (String, Map[String, String], McpServerContext) -> ResourceContent,
  completions? : ArrayView[
    (String, async (String, Map[String, String]) -> Array[String]),
  ],
) -> @Layer.Layer[E] {
  let completions = completions.map(c => c.to_owned())
  with_server("McpServer::resource_template", s => {
    s.register_resource_template(
      template,
      content~,
      completions?=completions.map(c => c[:]),
    )
  })
}

///|
/// Layer registering a prompt (Effect `McpServer.prompt`).
pub fn[E] McpServer::prompt(
  prompt : Prompt,
  content~ : async (Map[String, String], McpServerContext) -> PromptContent,
  completions? : ArrayView[
    (String, async (String, Map[String, String]) -> Array[String]),
  ],
) -> @Layer.Layer[E] {
  let completions = completions.map(c => c.to_owned())
  with_server("McpServer::prompt", s => {
    s.register_prompt(prompt, content~, completions?=completions.map(c => c[:]))
  })
}

///|
/// Layer serving the context's `McpServer` over stdio in `tg` (Effect
/// `McpServer.layerStdio`); `stdio` defaults to the context's
/// `@Platform.Stdio`, then `Stdio::live()`.
pub fn[E] McpServer::layer_stdio(
  tg : @async.TaskGroup,
  stdio? : @Platform.Stdio,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context(fn(ctx, _scope) {
    guard ctx.get(mcp_server_tag) is Some(server) else {
      return Defect({
        message: "McpServer::layer_stdio requires McpServer in Layer.Context",
        location: "McpServer::layer_stdio",
      })
    }
    let io = match stdio {
      Some(s) => s
      None => ctx.get(@Platform.Stdio::tag()).unwrap_or(@Platform.Stdio::live())
    }
    tg.spawn_bg(allow_failure=true, async fn() { server.run_stdio(stdio=io) })
    Success(ctx)
  })
}

///|
/// Layer adding the context's `McpServer` streamable-HTTP routes to the
/// context's `@Http.HttpRouter` (created when absent) (Effect
/// `McpServer.layerHttp`). `max_sessions` is passed to
/// `McpServer::http_router`; a non-positive limit fails the layer with a
/// defect (Effect: `IllegalArgumentError`).
pub fn[E] McpServer::layer_http(
  tg : @async.TaskGroup,
  path~ : String = "/mcp",
  allowed_origins? : ArrayView[String],
  allow_session_termination~ : Bool = false,
  max_sessions~ : Int32? = Some(10_000),
) -> @Layer.Layer[E] {
  let origins = allowed_origins.map(o => o.to_owned())
  @Layer.Layer::from_context(fn(ctx, _scope) {
    if max_sessions is Some(n) && n <= 0 {
      return Defect({
        message: "McpServer::layer_http: max_sessions must be positive, got \{n}",
        location: "McpServer::layer_http",
      })
    }
    guard ctx.get(mcp_server_tag) is Some(server) else {
      return Defect({
        message: "McpServer::layer_http requires McpServer in Layer.Context",
        location: "McpServer::layer_http",
      })
    }
    let routes = server.http_router(
      tg,
      path~,
      allowed_origins?=origins.map(o => o[:]),
      allow_session_termination~,
      max_sessions~,
    )
    let router = match ctx.get(@Http.HttpRouter::tag()) {
      Some(existing) => existing.concat(routes)
      None => routes
    }
    Success(ctx.add(@Http.HttpRouter::tag(), router))
  })
}

///|
/// Layer providing an `McpClient` connected to a spawned stdio server (Effect
/// `McpClient.layerStdio`); the client is closed when the layer scope closes.
pub fn McpClient::layer_stdio(
  tg : @async.TaskGroup,
  process : @Platform.ChildProcess,
  protocol_version? : ProtocolVersion,
  client_info? : Implementation,
  handlers? : McpClientHandlers,
  timeout_ms~ : Int32 = DEFAULT_CLIENT_TIMEOUT_MS,
) -> @Layer.Layer[McpClientError] {
  @Layer.Layer::from_build(async fn(ctx, scope, _memo) {
    let spawner = ctx
      .get(@Platform.ChildProcessSpawner::tag())
      .unwrap_or(@Platform.ChildProcessSpawner::live())
    let client = McpClient::stdio(
      tg,
      scope,
      process,
      spawner~,
      protocol_version?,
      client_info?,
      handlers?,
      timeout_ms~,
    ) catch {
      e => return @Concurrent.Exit::fail(e)
    }
    ignore(
      scope.add_finalizer("McpClient::layer_stdio", async fn(_) {
        client.close()
        Ok(())
      }),
    )
    ExitSuccess(@Layer.Context::make(mcp_client_tag, client))
  })
}

///|
/// Layer providing an `McpClient` connected over streamable HTTP (Effect
/// `McpClient.layerHttp`); `http_client` defaults to the context's
/// `@Http.HttpClient`, then `HttpClient::live()`.
pub fn McpClient::layer_http(
  tg : @async.TaskGroup,
  url : String,
  protocol_version? : ProtocolVersion,
  client_info? : Implementation,
  handlers? : McpClientHandlers,
  timeout_ms~ : Int32 = DEFAULT_CLIENT_TIMEOUT_MS,
) -> @Layer.Layer[McpClientError] {
  @Layer.Layer::from_build(async fn(ctx, scope, _memo) {
    let http_client = ctx
      .get(@Http.HttpClient::tag())
      .unwrap_or(@Http.HttpClient::live())
    let client = McpClient::http(
      tg,
      url,
      http_client~,
      protocol_version?,
      client_info?,
      handlers?,
      timeout_ms~,
    ) catch {
      e => return @Concurrent.Exit::fail(e)
    }
    ignore(
      scope.add_finalizer("McpClient::layer_http", async fn(_) {
        client.close()
        Ok(())
      }),
    )
    ExitSuccess(@Layer.Context::make(mcp_client_tag, client))
  })
}
