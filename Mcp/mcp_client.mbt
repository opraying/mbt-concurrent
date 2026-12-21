/// - **Overlay**: raii-async — MCP client engine with stdio (NDJSON) and streamable HTTP transports (Effect McpClient).

///|
/// Default deadline of initialization and list discovery (60 s, Effect
/// `DEFAULT_TIMEOUT`).
pub const DEFAULT_CLIENT_TIMEOUT_MS : Int32 = 60000

///|
/// Grace period when closing a transport (5 s, Effect `CLOSE_TIMEOUT`).
pub const CLIENT_CLOSE_TIMEOUT_MS : Int32 = 5000

///|
/// Handlers for server-to-client requests and notifications. A handler that is
/// absent makes the client answer its request with `-32601`; the matching
/// capability is advertised only when the handler is present (unless
/// `capabilities` is given explicitly to the constructor).
pub(all) struct McpClientHandlers {
  sampling : (async (CreateMessageRequest) -> CreateMessageResult)?
  roots : (async () -> Array[Root])?
  elicitation : (async (ElicitRequest) -> ElicitResult)?
  on_notification : ((McpNotification) -> Unit)?
}

///|
/// Build `McpClientHandlers` (all optional).
pub fn McpClientHandlers::make(
  sampling? : async (CreateMessageRequest) -> CreateMessageResult,
  roots? : async () -> Array[Root],
  elicitation? : async (ElicitRequest) -> ElicitResult,
  on_notification? : (McpNotification) -> Unit,
) -> McpClientHandlers {
  { sampling, roots, elicitation, on_notification, }
}

///|
priv struct ClientTransport {
  send : async (JsonRpcMessage) -> Unit
  close : async () -> Unit
  set_version : (ProtocolVersion) -> Unit
}

///|
/// A connected, initialized MCP client (Effect `McpClient`).
pub struct McpClient {
  priv tg : @async.TaskGroup
  priv mut transport : ClientTransport?
  priv pending : Map[String, @async.Queue[Result[Json, McpClientError]]]
  priv mut next_id : Int64
  priv notifications : @async.Queue[McpNotification]
  priv handlers : McpClientHandlers
  priv version : ProtocolVersion
  priv mut capabilities : ServerCapabilities
  priv mut server_info : Implementation?
  priv mut instructions : String?
  priv timeout_ms : Int32
  priv mut closed : McpClientError?
  priv mut shut_down : Bool
}

///|
fn McpClient::new_engine(
  tg : @async.TaskGroup,
  handlers : McpClientHandlers,
  version : ProtocolVersion,
  timeout_ms : Int32,
) -> McpClient {
  {
    tg,
    transport: None,
    pending: Map([]),
    next_id: 0L,
    notifications: @async.Queue(kind=Unbounded),
    handlers,
    version,
    capabilities: ServerCapabilities::make(),
    server_info: None,
    instructions: None,
    timeout_ms,
    closed: None,
    shut_down: false,
  }
}

///|
fn McpClient::transport(
  self : McpClient,
) -> ClientTransport raise McpClientError {
  match (self.closed, self.transport) {
    (Some(e), _) => raise e
    (None, Some(t)) => t
    (None, None) => raise client_closed_error()
  }
}

///|
/// Fail every pending request and stop accepting new ones.
fn McpClient::fail_all(self : McpClient, err : McpClientError) -> Unit {
  if self.closed is None {
    self.closed = Some(err)
  }
  let qs = self.pending.values().to_array()
  self.pending.clear()
  for q in qs {
    ignore(q.try_put(Err(err)) catch { _ => false })
  }
}

///|
/// Route one message from the server.
fn McpClient::deliver(self : McpClient, msg : JsonRpcMessage) -> Unit {
  match msg {
    Response(id~, result~) =>
      if self.pending.get(id_key(id)) is Some(q) {
        self.pending.remove(id_key(id))
        ignore(q.try_put(Ok(result)) catch { _ => false })
      }
    ErrorResponse(id=Some(id), error~) =>
      if self.pending.get(id_key(id)) is Some(q) {
        self.pending.remove(id_key(id))
        ignore(
          q.try_put(Err(McpClientError::from_mcp(error))) catch {
            _ => false
          },
        )
      }
    ErrorResponse(id=None, ..) =>
      self.fail_all(
        client_protocol_error("Server returned an uncorrelated JSON-RPC error"),
      )
    Notification(method_name~, params~) => {
      let n = McpNotification::from_message(method_name, params) catch {
        _ => return
      }
      ignore(self.notifications.try_put(n) catch { _ => false })
      if self.handlers.on_notification is Some(f) {
        f(n)
      }
    }
    Request(id~, method_name~, params~) =>
      self.tg.spawn_bg(allow_failure=true, async fn() {
        let reply = self.answer(id, method_name, params)
        let t = self.transport() catch { _ => return }
        (t.send)(reply) catch {
          _ => ()
        }
      })
  }
}

///|
/// Answer a server-to-client request with the registered handlers.
async fn McpClient::answer(
  self : McpClient,
  id : @Rpc.RequestId,
  method_name : String,
  params : Json?,
) -> JsonRpcMessage {
  let unsupported = () => {
    ErrorResponse(
      id=Some(id),
      error=McpError::method_not_found("Unsupported MCP method: \{method_name}"),
    )
  }
  let result : Json = match method_name {
    "ping" => empty_object()
    "sampling/createMessage" => {
      guard self.handlers.sampling is Some(f) else { return unsupported() }
      let req = CreateMessageRequest::from_json(
        params.unwrap_or(empty_object()),
      ) catch {
        _ =>
          return ErrorResponse(
            id=Some(id),
            error=McpError::invalid_params("Invalid method parameters"),
          )
      }
      let r = f(req) catch {
        e => return ErrorResponse(id=Some(id), error=client_handler_error(e))
      }
      r.to_json()
    }
    "roots/list" => {
      guard self.handlers.roots is Some(f) else { return unsupported() }
      let roots = f() catch {
        e => return ErrorResponse(id=Some(id), error=client_handler_error(e))
      }
      Json::object({ "roots": to_json_array(roots, Root::to_json) })
    }
    "elicitation/create" => {
      guard self.handlers.elicitation is Some(f) else { return unsupported() }
      let req = ElicitRequest::from_json(params.unwrap_or(empty_object())) catch {
        _ =>
          return ErrorResponse(
            id=Some(id),
            error=McpError::invalid_params("Invalid method parameters"),
          )
      }
      let r = f(req) catch {
        e => return ErrorResponse(id=Some(id), error=client_handler_error(e))
      }
      r.to_json()
    }
    _ => return unsupported()
  }
  Response(id~, result~)
}

///|
fn client_handler_error(e : Error) -> McpError {
  as_mcp_error(e).unwrap_or(McpError::internal_error("Internal error"))
}

///|
fn McpClient::cancel_in_background(self : McpClient, id : Int64) -> Unit {
  guard self.closed is None && self.transport is Some(t) else { return }
  let n : McpNotification = Cancelled(
    request_id=Numeric(id),
    reason=Some("Request cancelled"),
  )
  self.tg.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    @async.with_timeout(CLIENT_CLOSE_TIMEOUT_MS, async fn() {
      (t.send)(Notification(method_name=n.method_name(), params=n.params()))
    }) catch {
      _ => ()
    }
  })
}

///|
/// Send one request and wait for its result. A timeout or cancellation sends
/// `notifications/cancelled` (except for `initialize`).
async fn McpClient::request(
  self : McpClient,
  method_name : String,
  params : Json?,
  operation : String,
  timeout_ms : Int32?,
) -> Json raise McpClientError {
  let t = self.transport()
  let id = self.next_id
  self.next_id = id + 1L
  let key = id_key(Numeric(id))
  let q : @async.Queue[Result[Json, McpClientError]] = @async.Queue(
    kind=Unbounded,
  )
  self.pending[key] = q
  let mut settled = false
  defer {
    self.pending.remove(key)
    if !settled && method_name != "initialize" {
      self.cancel_in_background(id)
    }
  }
  let exchange = async fn() -> Result[Json, McpClientError] {
    (t.send)(Request(id=Numeric(id), method_name~, params~))
    q.get()
  }
  let outcome = try {
    match timeout_ms {
      None => Some(exchange())
      Some(ms) => @async.with_timeout_opt(ms, exchange)
    }
  } catch {
    McpClientError(reason~) => {
      settled = true
      raise McpClientError(reason~)
    }
    e => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      settled = true
      raise client_transport_error("MCP request failed: \{e}")
    }
  }
  match outcome {
    None => raise McpClientError(reason=TimeoutError(operation~))
    Some(Ok(j)) => {
      settled = true
      j
    }
    Some(Err(e)) => {
      settled = true
      raise e
    }
  }
}

///|
async fn McpClient::notify_server(
  self : McpClient,
  n : McpNotification,
) -> Unit raise McpClientError {
  let t = self.transport()
  (t.send)(Notification(method_name=n.method_name(), params=n.params())) catch {
    McpClientError(reason~) => raise McpClientError(reason~)
    e => raise client_transport_error("MCP notification failed: \{e}")
  }
}

///|
fn derived_capabilities(handlers : McpClientHandlers) -> ClientCapabilities {
  {
    roots: handlers.roots is Some(_),
    roots_list_changed: false,
    sampling: if handlers.sampling is Some(_) {
      Some({ context: false, tools: false, })
    } else {
      None
    },
    elicitation: if handlers.elicitation is Some(_) {
      Some({ form: true, url: false, })
    } else {
      None
    },
    experimental: None,
  }
}

///|
/// Run the `initialize` handshake and send `notifications/initialized`.
async fn McpClient::initialize(
  self : McpClient,
  client_info : Implementation,
  capabilities : ClientCapabilities,
) -> Unit raise McpClientError {
  let req : InitializeRequest = {
    protocol_version: self.version.to_string(),
    capabilities,
    client_info,
  }
  let json = self.request(
    "initialize",
    Some(req.to_json()),
    "initialization",
    Some(self.timeout_ms),
  )
  let result = InitializeResult::from_json(json) catch {
    _ => raise client_protocol_error("Invalid MCP initialization result")
  }
  guard result.protocol_version == self.version.to_string() else {
    raise McpClientError(
      reason=UnsupportedError(
        description="Server does not support the explicitly selected protocol version",
      ),
    )
  }
  self.capabilities = result.capabilities
  self.server_info = Some(result.server_info)
  self.instructions = result.instructions
  if self.transport is Some(t) {
    (t.set_version)(self.version)
  }
  self.notify_server(Initialized)
}

///|
/// Connect over an established transport and initialize.
async fn McpClient::connect(
  tg : @async.TaskGroup,
  make_transport : ((JsonRpcMessage) -> Unit, (McpClientError) -> Unit) -> ClientTransport,
  protocol_version? : ProtocolVersion,
  client_info? : Implementation,
  capabilities? : ClientCapabilities,
  handlers? : McpClientHandlers,
  timeout_ms~ : Int32,
) -> McpClient raise McpClientError {
  let handlers = handlers.unwrap_or(McpClientHandlers::make())
  let client = McpClient::new_engine(
    tg,
    handlers,
    protocol_version.unwrap_or(ProtocolVersion::latest()),
    timeout_ms,
  )
  client.transport = Some(
    make_transport(msg => client.deliver(msg), err => client.fail_all(err)),
  )
  let info = client_info.unwrap_or(
    Implementation::make("opraying-mcp-client", "1.0.0"),
  )
  let caps = capabilities.unwrap_or(derived_capabilities(handlers))
  errdefer (@async.protect_from_cancel(() => client.close()) catch { _ => () })
  client.initialize(info, caps)
  client
}

///|
/// The negotiated protocol revision.
pub fn McpClient::protocol_version(self : McpClient) -> ProtocolVersion {
  self.version
}

///|
/// The server's advertised capabilities.
pub fn McpClient::capabilities(self : McpClient) -> ServerCapabilities {
  self.capabilities
}

///|
/// The server's `serverInfo`.
pub fn McpClient::server_info(self : McpClient) -> Implementation? {
  self.server_info
}

///|
/// The server's `instructions`.
pub fn McpClient::instructions(self : McpClient) -> String? {
  self.instructions
}

///|
/// Notifications received from the server, in arrival order.
pub fn McpClient::notifications(
  self : McpClient,
) -> @async.Queue[McpNotification] {
  self.notifications
}

///|
/// Close the transport; pending and later requests fail with `ClosedError`.
/// Idempotent.
pub async fn McpClient::close(self : McpClient) -> Unit noraise {
  guard !self.shut_down else { return }
  self.shut_down = true
  // The transport may already have failed (fail_all keeps that first error);
  // it must still be closed so its writer task and process end.
  self.fail_all(
    McpClientError(
      reason=ClosedError(
        session_expired=false,
        description=Some("MCP client scope closed"),
      ),
    ),
  )
  if self.transport is Some(t) {
    @async.protect_from_cancel(async fn() { (t.close)() }) catch {
      _ => ()
    }
  }
}

///|
fn McpClient::require(
  self : McpClient,
  kind : String,
  advertised : Bool,
) -> Unit raise McpClientError {
  guard advertised else {
    raise McpClientError(
      reason=UnsupportedError(description="Server does not advertise \{kind}"),
    )
  }
  ignore(self)
}

///|
fn validate(
  result : Json,
  decode : (Json) -> Unit raise McpError,
) -> Unit raise McpClientError {
  decode(result) catch {
    _ =>
      raise McpClientError(
        reason=ValidationError(description="Invalid MCP payload"),
      )
  }
}

///|
/// Page through a list method (Effect discovery limits: `max_pages` 100,
/// `max_items` 10000; repeated cursors fail with `LimitError`).
async fn McpClient::paginate(
  self : McpClient,
  kind : String,
  key : String,
  timeout_ms : Int32?,
  max_pages : Int32,
  max_items : Int32,
) -> Array[Json] raise McpClientError {
  guard max_pages >= 0 && max_items >= 0 else {
    raise McpClientError(
      reason=ConfigurationError(
        description="MCP discovery limits must be nonnegative safe integers",
      ),
    )
  }
  let items : Array[Json] = []
  let seen : Map[String, Bool] = Map([])
  let mut cursor : String? = None
  let operation = "\{kind} discovery"
  for _ in 0..<max_pages {
    let params = match cursor {
      None => None
      Some(c) => Some(Json::object({ "cursor": Json::string(c) }))
    }
    let result = self.request(
      "\{kind}/list",
      params,
      operation,
      Some(timeout_ms.unwrap_or(self.timeout_ms)),
    )
    let page = match result {
      Object(m) =>
        match m.get(key) {
          Some(Array(a)) => a
          _ =>
            raise McpClientError(
              reason=ValidationError(description="Invalid MCP payload"),
            )
        }
      _ =>
        raise McpClientError(
          reason=ValidationError(description="Invalid MCP payload"),
        )
    }
    if items.length() + page.length() > max_items {
      raise McpClientError(
        reason=LimitError(
          description="MCP \{kind} discovery exceeded its item limit",
        ),
      )
    }
    items.push_iter(page.iter())
    match result {
      Object(m) =>
        match m.get("nextCursor") {
          Some(String(next)) => {
            if seen.contains(next) {
              raise McpClientError(
                reason=LimitError(
                  description="MCP \{kind} discovery repeated a cursor",
                ),
              )
            }
            seen[next] = true
            cursor = Some(next)
          }
          _ => return items
        }
      _ => return items
    }
  }
  raise McpClientError(
    reason=LimitError(
      description="MCP \{kind} discovery exceeded its page limit",
    ),
  )
}

///|
fn[A] decode_items(
  items : Array[Json],
  f : (Json) -> A raise McpError,
) -> Array[A] raise McpClientError {
  map_array(items, f) catch {
    _ =>
      raise McpClientError(
        reason=ValidationError(description="Invalid MCP payload"),
      )
  }
}

///|
/// List all tools (`[]` when the server does not advertise tools).
pub async fn McpClient::list_tools(
  self : McpClient,
  timeout_ms? : Int32,
  max_pages~ : Int32 = 100,
  max_items~ : Int32 = 10000,
) -> Array[Tool] raise McpClientError {
  guard self.capabilities.tools else { return [] }
  decode_items(
    self.paginate("tools", "tools", timeout_ms, max_pages, max_items),
    Tool::from_json,
  )
}

///|
/// List all static resources (`[]` when not advertised).
pub async fn McpClient::list_resources(
  self : McpClient,
  timeout_ms? : Int32,
  max_pages~ : Int32 = 100,
  max_items~ : Int32 = 10000,
) -> Array[Resource] raise McpClientError {
  guard self.capabilities.resources else { return [] }
  decode_items(
    self.paginate("resources", "resources", timeout_ms, max_pages, max_items),
    Resource::from_json,
  )
}

///|
/// List all resource templates (`[]` when resources are not advertised).
pub async fn McpClient::list_resource_templates(
  self : McpClient,
  timeout_ms? : Int32,
  max_pages~ : Int32 = 100,
  max_items~ : Int32 = 10000,
) -> Array[ResourceTemplate] raise McpClientError {
  guard self.capabilities.resources else { return [] }
  decode_items(
    self.paginate(
      "resources/templates", "resourceTemplates", timeout_ms, max_pages, max_items,
    ),
    ResourceTemplate::from_json,
  )
}

///|
/// List all prompts (`[]` when not advertised).
pub async fn McpClient::list_prompts(
  self : McpClient,
  timeout_ms? : Int32,
  max_pages~ : Int32 = 100,
  max_items~ : Int32 = 10000,
) -> Array[Prompt] raise McpClientError {
  guard self.capabilities.prompts else { return [] }
  decode_items(
    self.paginate("prompts", "prompts", timeout_ms, max_pages, max_items),
    Prompt::from_json,
  )
}

///|
/// Call a tool and return the raw result (an `isError` result is returned, not
/// raised).
pub async fn McpClient::call_tool(
  self : McpClient,
  name : String,
  arguments? : Json,
  meta? : Json,
  timeout_ms? : Int32,
) -> CallToolResult raise McpClientError {
  self.require("tools", self.capabilities.tools)
  let p : Map[String, Json] = { "name": Json::string(name) }
  set_json(p, "arguments", arguments)
  set_json(p, "_meta", meta)
  let result = self.request(
    "tools/call",
    Some(Json::object(p)),
    "tools/call",
    timeout_ms,
  )
  CallToolResult::from_json(result) catch {
    _ =>
      raise McpClientError(
        reason=ValidationError(description="Invalid MCP payload"),
      )
  }
}

///|
/// Call a tool and decode its `structuredContent` with `schema` (Effect
/// `callTool` with `schema`): `isError` raises `ToolError`, a decode failure
/// raises `ValidationError("MCP structured result validation failed")`.
pub async fn[A] McpClient::call_tool_schema(
  self : McpClient,
  name : String,
  schema : @Schema.Schema[A],
  arguments? : Json,
  meta? : Json,
  timeout_ms? : Int32,
) -> A raise McpClientError {
  let result = self.call_tool(name, arguments?, meta?, timeout_ms?)
  if result.is_error == Some(true) {
    raise McpClientError(reason=ToolError(result~))
  }
  schema.decode(result.structured_content.unwrap_or(Json::null())) catch {
    _ =>
      raise McpClientError(
        reason=ValidationError(
          description="MCP structured result validation failed",
        ),
      )
  }
}

///|
/// Read a resource.
pub async fn McpClient::read_resource(
  self : McpClient,
  uri : String,
  timeout_ms? : Int32,
) -> ReadResourceResult raise McpClientError {
  self.require("resources", self.capabilities.resources)
  let result = self.request(
    "resources/read",
    Some(Json::object({ "uri": Json::string(uri) })),
    "resources/read",
    timeout_ms,
  )
  let mut out = None
  validate(result, j => out = Some(ReadResourceResult::from_json(j)))
  out.unwrap()
}

///|
/// Subscribe to `notifications/resources/updated` for `uri`.
pub async fn McpClient::subscribe(
  self : McpClient,
  uri : String,
  timeout_ms? : Int32,
) -> Unit raise McpClientError {
  self.require("resource subscriptions", self.capabilities.resources_subscribe)
  ignore(
    self.request(
      "resources/subscribe",
      Some(Json::object({ "uri": Json::string(uri) })),
      "resources/subscribe",
      timeout_ms,
    ),
  )
}

///|
/// Cancel a resource subscription.
pub async fn McpClient::unsubscribe(
  self : McpClient,
  uri : String,
  timeout_ms? : Int32,
) -> Unit raise McpClientError {
  self.require("resource subscriptions", self.capabilities.resources_subscribe)
  ignore(
    self.request(
      "resources/unsubscribe",
      Some(Json::object({ "uri": Json::string(uri) })),
      "resources/unsubscribe",
      timeout_ms,
    ),
  )
}

///|
/// Render a prompt with string arguments.
pub async fn McpClient::get_prompt(
  self : McpClient,
  name : String,
  arguments? : ArrayView[(String, String)],
  timeout_ms? : Int32,
) -> GetPromptResult raise McpClientError {
  self.require("prompts", self.capabilities.prompts)
  let p : Map[String, Json] = { "name": Json::string(name) }
  if arguments is Some(args) {
    let m : Map[String, Json] = Map([])
    for kv in args {
      m[kv.0] = Json::string(kv.1)
    }
    p["arguments"] = Json::object(m)
  }
  let result = self.request(
    "prompts/get",
    Some(Json::object(p)),
    "prompts/get",
    timeout_ms,
  )
  let mut out = None
  validate(result, j => out = Some(GetPromptResult::from_json(j)))
  out.unwrap()
}

///|
/// Ask for argument completions (`completion/complete`).
pub async fn McpClient::complete(
  self : McpClient,
  reference : CompletionReference,
  argument_name : String,
  argument_value : String,
  context? : ArrayView[(String, String)],
  timeout_ms? : Int32,
) -> CompleteResult raise McpClientError {
  self.require("completions", self.capabilities.completions)
  let p : Map[String, Json] = {
    "ref": reference.to_json(),
    "argument": Json::object({
      "name": Json::string(argument_name),
      "value": Json::string(argument_value),
    }),
  }
  if context is Some(c) {
    let m : Map[String, Json] = Map([])
    for kv in c {
      m[kv.0] = Json::string(kv.1)
    }
    p["context"] = Json::object({ "arguments": Json::object(m) })
  }
  let result = self.request(
    "completion/complete",
    Some(Json::object(p)),
    "completion/complete",
    timeout_ms,
  )
  let mut out = None
  validate(result, j => out = Some(CompleteResult::from_json(j)))
  out.unwrap()
}

///|
/// Set the minimum level of `notifications/message` (`logging/setLevel`).
pub async fn McpClient::set_level(
  self : McpClient,
  level : LoggingLevel,
  timeout_ms? : Int32,
) -> Unit raise McpClientError {
  self.require("logging", self.capabilities.logging)
  ignore(
    self.request(
      "logging/setLevel",
      Some(Json::object({ "level": level.to_json() })),
      "logging/setLevel",
      timeout_ms,
    ),
  )
}

///|
/// Ping the server.
pub async fn McpClient::ping(
  self : McpClient,
  timeout_ms? : Int32,
) -> Unit raise McpClientError {
  ignore(self.request("ping", None, "ping", timeout_ms))
}

///|
/// Tell the server the client's roots changed.
pub async fn McpClient::notify_roots_list_changed(
  self : McpClient,
) -> Unit raise McpClientError {
  self.notify_server(RootsListChanged)
}

// ---------------------------------------------------------------------------
// NDJSON (stdio) transport
// ---------------------------------------------------------------------------

///|
/// Connect over newline-delimited JSON-RPC byte streams and initialize: `input`
/// carries server output, `output` receives client messages. The reader and
/// writer run in `tg`; `close` ends `output`.
pub async fn[E, E2] McpClient::ndjson(
  tg : @async.TaskGroup,
  input : @Stream.Stream[Bytes, E],
  output : @Stream.Sink[Unit, Bytes, E2],
  protocol_version? : ProtocolVersion,
  client_info? : Implementation,
  capabilities? : ClientCapabilities,
  handlers? : McpClientHandlers,
  timeout_ms~ : Int32 = DEFAULT_CLIENT_TIMEOUT_MS,
  max_message_size~ : Int32 = DEFAULT_MAX_MESSAGE_SIZE,
  on_close? : async () -> Unit,
) -> McpClient raise McpClientError {
  guard max_message_size > 0 else {
    raise McpClientError(
      reason=ConfigurationError(
        description="maxMessageBytes must be a positive safe integer",
      ),
    )
  }
  McpClient::connect(
    tg,
    (deliver, fail) => {
      let out_q : @async.Queue[Bytes?] = @async.Queue(kind=Unbounded)
      let writer_done : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
      let ended : Ref[Bool] = { val: false, }
      let out_stream : @Stream.Stream[Bytes, E2] = @Stream.Stream::from_pull(fn(
        _scope,
        _tg,
      ) {
        @Stream.Pull::new(async fn() {
          match out_q.get() {
            Some(b) => Emit([b])
            None => End
          }
        })
      })
      tg.spawn_bg(allow_failure=true, async fn() {
        defer ignore(writer_done.try_put(()) catch { _ => false })
        match out_stream.run(output) {
          Success(_) => ()
          _ =>
            if !ended.val {
              fail(client_transport_error("MCP stdin failed"))
            }
        }
      })
      tg.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        let splitter = LineSplitter::new(max_message_size)
        let mut broken : McpClientError? = None
        // The first malformed frame fails the transport (Effect fails the
        // stdout stream); later frames are drained and ignored.
        let handle = fn(frame : Result[String, McpError]) {
          guard broken is None else { return }
          let err = match frame {
            Err(InvalidRequest(..)) =>
              McpClientError(
                reason=LimitError(
                  description="MCP message exceeds maxMessageBytes",
                ),
              )
            Err(_) => client_protocol_error("Invalid MCP JSON")
            Ok(text) => {
              let msg = client_parse_message(text) catch {
                err => {
                  broken = Some(err)
                  fail(err)
                  return
                }
              }
              deliver(msg)
              return
            }
          }
          broken = Some(err)
          fail(err)
        }
        let r = input.run_for_each(fn(chunk) {
          for frame in splitter.push(chunk) {
            handle(frame)
          }
          Success(())
        })
        if splitter.take() is Some(frame) {
          handle(frame)
        }
        let err = match (broken, r) {
          (Some(e), _) => e
          (None, Success(_)) =>
            client_transport_error("MCP server closed stdout")
          (None, _) => client_transport_error("MCP stdout failed")
        }
        fail(err)
      })
      {
        send: msg => {
          guard !ended.val else { raise client_closed_error() }
          let bytes = @utf8.encode(msg.to_text() + "\n")
          if bytes.length() - 1 > max_message_size {
            raise McpClientError(
              reason=LimitError(
                description="MCP message exceeds maxMessageBytes",
              ),
            )
          }
          ignore(out_q.try_put(Some(bytes)))
        },
        close: async fn() {
          if !ended.val {
            ended.val = true
            ignore(out_q.try_put(None) catch { _ => false })
            ignore(
              @async.with_timeout_opt(CLIENT_CLOSE_TIMEOUT_MS, async fn() {
                writer_done.get()
              }),
            )
          }
          if on_close is Some(f) {
            f()
          }
        },
        set_version: _ => (),
      }
    },
    protocol_version?,
    client_info?,
    capabilities?,
    handlers?,
    timeout_ms~,
  )
}

///|
/// Spawn an MCP server process and connect over its stdio (Effect
/// `McpClient.stdio`). stdin/stdout are piped, stderr is inherited. Closing the
/// client closes the child's stdin, waits up to 5 s for it to exit, then kills
/// it. The process is also owned by `scope`.
pub async fn McpClient::stdio(
  tg : @async.TaskGroup,
  scope : @Async.AsyncScope,
  process : @Platform.ChildProcess,
  spawner? : @Platform.ChildProcessSpawner,
  protocol_version? : ProtocolVersion,
  client_info? : Implementation,
  capabilities? : ClientCapabilities,
  handlers? : McpClientHandlers,
  timeout_ms~ : Int32 = DEFAULT_CLIENT_TIMEOUT_MS,
  max_message_size~ : Int32 = DEFAULT_MAX_MESSAGE_SIZE,
) -> McpClient raise McpClientError {
  let spawner = spawner.unwrap_or(@Platform.ChildProcessSpawner::live())
  let child = match
    spawner.spawn(process.stdin(Pipe).stdout(Pipe).stderr(Inherit), scope) {
    Success(h) => h
    _ =>
      raise McpClientError(
        reason=TransportError(description=Some("Cannot spawn MCP server")),
      )
  }
  McpClient::ndjson(
    tg,
    child.stdout(),
    child.stdin(),
    protocol_version?,
    client_info?,
    capabilities?,
    handlers?,
    timeout_ms~,
    max_message_size~,
    on_close=async fn() {
      let exited = @async.with_timeout_opt(CLIENT_CLOSE_TIMEOUT_MS, async fn() {
        child.exit_code()
      })
      if exited is None {
        ignore(child.kill(signal=SigTerm))
      }
    },
  )
}

// ---------------------------------------------------------------------------
// Streamable HTTP transport
// ---------------------------------------------------------------------------

///|
/// Incrementally decodes UTF-8 text from byte chunks, holding back an
/// incomplete trailing line.
priv struct Utf8Lines {
  mut pending : Bytes
}

///|
fn Utf8Lines::push(self : Utf8Lines, chunk : Bytes, last : Bool) -> String {
  let all = self.pending + chunk
  let mut cut = all.length()
  if !last {
    cut = 0
    for i = all.length() - 1; i >= 0; i = i - 1 {
      if all[i] == b'\n' {
        cut = i + 1
        break
      }
    }
  }
  self.pending = all[cut:].to_owned()
  @utf8.decode_lossy(all[:cut])
}

///|
/// Effect `parseMessage`: malformed JSON vs a JSON value that is not JSON-RPC.
fn client_parse_error(e : McpError) -> McpClientError {
  match e {
    ParseError(..) => client_protocol_error("Invalid MCP JSON")
    _ => client_protocol_error("Invalid JSON-RPC message")
  }
}

///|
/// Effect `parseMessage`: decode JSON text against `McpSchema.JsonRpcMessage`
/// (which requires `"jsonrpc": "2.0"`).
fn client_parse_message(
  text : StringView,
) -> JsonRpcMessage raise McpClientError {
  let json = @json.parse(text) catch {
    _ => raise client_protocol_error("Invalid MCP JSON")
  }
  guard json is Object(m) && m.get("jsonrpc") is Some(String("2.0")) else {
    raise client_protocol_error("Invalid JSON-RPC message")
  }
  JsonRpcMessage::from_json(json) catch {
    e => raise client_parse_error(e)
  }
}

///|
fn response_media_type(resp : @Http.HttpClientResponse) -> String? {
  media_types(resp.headers.get("content-type")).get(0)
}

///|
async fn http_error(resp : @Http.HttpClientResponse) -> McpClientError noraise {
  let remote = if response_media_type(resp) == Some("application/json") {
    match resp.text() {
      Success(text) =>
        match
          (JsonRpcMessage::parse(text) catch {
            _ => Notification(method_name="", params=None)
          }) {
          ErrorResponse(error~, ..) => Some(error)
          _ => None
        }
      Interrupted(_) | InterruptedWithCleanup(_, _) => {
        @async.pause()
        None
      }
      _ => None
    }
  } else {
    None
  }
  McpClientError(
    reason=HttpError(
      status=resp.status,
      code=remote.map(e => e.code()),
      data=remote.bind(e => e.data()),
      description=remote.map(e => e.message()),
      www_authenticate=resp.headers.get("www-authenticate"),
      retry_after=resp.headers.get("retry-after"),
    ),
  )
}

///|
/// Connect to a streamable-HTTP MCP endpoint and initialize (Effect
/// `McpClient.http`). Tracks the `mcp-session-id`, sends
/// `mcp-protocol-version`, reads JSON or SSE responses, answers server
/// requests found in SSE streams, and sends `DELETE` on close.
pub async fn McpClient::http(
  tg : @async.TaskGroup,
  url : String,
  http_client? : @Http.HttpClient,
  headers? : ArrayView[(String, String)],
  protocol_version? : ProtocolVersion,
  client_info? : Implementation,
  capabilities? : ClientCapabilities,
  handlers? : McpClientHandlers,
  timeout_ms~ : Int32 = DEFAULT_CLIENT_TIMEOUT_MS,
  max_message_size~ : Int32 = DEFAULT_MAX_MESSAGE_SIZE,
) -> McpClient raise McpClientError {
  guard max_message_size > 0 else {
    raise McpClientError(
      reason=ConfigurationError(
        description="maxMessageBytes must be a positive safe integer",
      ),
    )
  }
  let client = http_client.unwrap_or(@Http.HttpClient::live())
  let extra = match headers {
    Some(h) => h.to_owned()
    None => []
  }
  let version : Ref[ProtocolVersion] = {
    val: protocol_version.unwrap_or(ProtocolVersion::latest()),
  }
  let session : Ref[String?] = { val: None, }
  let failed : Ref[McpClientError?] = { val: None, }
  let base_headers = fn() -> @Http.Headers {
    let h = @Http.Headers::from_input(extra)
      .set("accept", "application/json, text/event-stream")
      .set(MCP_PROTOCOL_VERSION_HEADER, version.val.to_string())
    match session.val {
      Some(s) => h.set(MCP_SESSION_ID_HEADER, s)
      None => h
    }
  }
  McpClient::connect(
    tg,
    (deliver, _fail) => {
      let post = async fn(
        msg : JsonRpcMessage,
      ) -> @Http.HttpClientResponse raise McpClientError {
        if failed.val is Some(e) {
          raise e
        }
        let text = msg.to_text()
        if @utf8.encode(text).length() > max_message_size {
          raise McpClientError(
            reason=LimitError(description="MCP message exceeds maxMessageBytes"),
          )
        }
        let resp = match
          client.post(
            url,
            headers=base_headers(),
            body=@Http.HttpBody::text(text, content_type="application/json"),
          ) {
          Success(r) => r
          Interrupted(_) | InterruptedWithCleanup(_, _) => {
            @async.pause()
            raise McpClientError(
              reason=TransportError(description=Some("MCP HTTP request failed")),
            )
          }
          _ =>
            raise McpClientError(
              reason=TransportError(description=Some("MCP HTTP request failed")),
            )
        }
        if session.val is Some(_) && resp.status == 404 {
          let e = McpClientError(
            reason=ClosedError(session_expired=true, description=None),
          )
          failed.val = Some(e)
          raise e
        }
        if resp.status < 200 || resp.status >= 300 {
          raise http_error(resp)
        }
        if resp.headers.get(MCP_SESSION_ID_HEADER) is Some(s) {
          session.val = Some(s)
        }
        resp
      }
      let read_response = async fn(
        resp : @Http.HttpClientResponse,
        id : @Rpc.RequestId,
      ) -> Unit raise McpClientError {
        let found : Ref[Bool] = { val: false, }
        let handle = fn(text : String) raise McpClientError {
          let msg = client_parse_message(text)
          match msg {
            Response(id=rid, ..) | ErrorResponse(id=Some(rid), ..) =>
              if rid != id {
                raise client_protocol_error(
                  "HTTP MCP response id does not match its request",
                )
              } else {
                found.val = true
                deliver(msg)
              }
            ErrorResponse(id=None, error~) => {
              found.val = true
              deliver(ErrorResponse(id=Some(id), error~))
            }
            _ => deliver(msg)
          }
        }
        match response_media_type(resp) {
          Some("application/json") => {
            let text = match resp.text() {
              Success(t) => t
              Interrupted(_) | InterruptedWithCleanup(_, _) => {
                @async.pause()
                raise McpClientError(
                  reason=TransportError(
                    description=Some("Cannot read MCP response"),
                  ),
                )
              }
              _ =>
                raise McpClientError(
                  reason=TransportError(
                    description=Some("Cannot read MCP response"),
                  ),
                )
            }
            if @utf8.encode(text).length() > max_message_size {
              raise McpClientError(
                reason=LimitError(
                  description="MCP response exceeds maxMessageBytes",
                ),
              )
            }
            handle(text)
          }
          Some("text/event-stream") => {
            let events : Array[String] = []
            let parser = @Encoding.Sse::make_parser(
              ev => if ev is Event(e) && e.data != "" { events.push(e.data) },
              max_event_size=max_message_size,
            )
            let lines : Utf8Lines = { pending: b"", }
            let error : Ref[McpClientError?] = { val: None, }
            let drain = fn() {
              let batch = events.copy()
              events.clear()
              for data in batch {
                guard error.val is None && !found.val else { break }
                handle(data) catch {
                  e => error.val = Some(e)
                }
              }
            }
            let r = resp
              .stream()
              .run_for_each_while(fn(chunk) {
                if parser.feed(lines.push(chunk, false)) is Some(_) {
                  drain()
                  if error.val is None && !found.val {
                    error.val = Some(
                      McpClientError(
                        reason=LimitError(
                          description="MCP SSE event exceeds maxMessageBytes",
                        ),
                      ),
                    )
                  }
                  return Success(false)
                }
                drain()
                Success(error.val is None && !found.val)
              })
            if error.val is None && !found.val {
              // Like Effect, an event that is not terminated by a blank line
              // before the stream ends is not dispatched.
              ignore(parser.feed(lines.push(b"", true)))
              drain()
            }
            if error.val is Some(e) {
              raise e
            }
            if r is (Interrupted(_) | InterruptedWithCleanup(_, _)) {
              @async.pause()
            }
            if !found.val && !(r is Success(_)) {
              raise McpClientError(
                reason=TransportError(
                  description=Some("Cannot read MCP response"),
                ),
              )
            }
          }
          _ =>
            raise client_protocol_error("Unsupported MCP response Content-Type")
        }
        if !found.val {
          raise McpClientError(
            reason=TransportError(
              description=Some(
                "MCP response ended before the terminal response",
              ),
            ),
          )
        }
      }
      {
        send: async fn(msg) {
          let resp = post(msg)
          match msg {
            Request(id~, ..) => {
              if resp.status == 202 || resp.status == 204 {
                raise client_protocol_error("MCP request received no response")
              }
              read_response(resp, id)
            }
            _ => ()
          }
        },
        close: async fn() {
          if failed.val is None {
            failed.val = Some(
              McpClientError(
                reason=ClosedError(
                  session_expired=false,
                  description=Some("MCP HTTP transport closed"),
                ),
              ),
            )
            if session.val is Some(_) {
              ignore(
                @async.with_timeout_opt(CLIENT_CLOSE_TIMEOUT_MS, async fn() {
                  ignore(client.del(url, headers=base_headers()))
                }),
              )
            }
          }
        },
        set_version: v => version.val = v,
      }
    },
    protocol_version?,
    client_info?,
    capabilities?,
    handlers?,
    timeout_ms~,
  )
}
