/// - **Overlay**: raii-async — MCP server registry, per-session JSON-RPC engine and stdio transport (Effect McpServer).

///|
/// Content returned by a resource handler (Effect: `string | Uint8Array |
/// ReadResourceResult`).
pub(all) enum ResourceContent {
  /// UTF-8 text; becomes `[{ uri, mimeType?, text }]`.
  ResourceText(String)
  /// Binary data; becomes `[{ uri, mimeType?, blob }]` (base64).
  ResourceBytes(Bytes)
  /// A full `resources/read` result, returned as is.
  ResourceResult(ReadResourceResult)
}

///|
/// Content returned by a prompt handler (Effect: `string | GetPromptResult`).
pub(all) enum PromptContent {
  /// One `user` text message.
  PromptText(String)
  /// The prompt messages.
  PromptMessages(Array[PromptMessage])
  /// A full `prompts/get` result, returned as is.
  PromptResult(GetPromptResult)
}

///|
/// Raised by `McpServerContext` reverse operations the connected client does
/// not support (Effect `McpSchema.McpReverseOperationUnsupported`).
#derive(Eq, @debug.Debug)
pub(all) suberror McpReverseOperationUnsupported {
  McpReverseOperationUnsupported(
    operation~ : String,
    protocol_version~ : String,
    reason~ : String,
  )
}

///|
/// Raised by `McpServerContext::elicit` (Effect `McpServer.ElicitationDeclined`;
/// Effect interrupts the fiber on `cancel`, this SDK raises
/// `ElicitationCancelled`).
#derive(Eq, @debug.Debug)
pub(all) suberror ElicitationError {
  ElicitationDeclined(cause~ : String?)
  ElicitationCancelled
}

///|
priv struct ResourceEntry {
  descriptor : Resource
  content : async (McpServerContext) -> ResourceContent
  middleware : Array[McpMiddleware]
}

///|
priv enum TemplatePart {
  Literal(String)
  Param(String)
}

///|
priv struct TemplateEntry {
  descriptor : ResourceTemplate
  parts : Array[TemplatePart]
  content : async (String, Map[String, String], McpServerContext) -> ResourceContent
  middleware : Array[McpMiddleware]
}

///|
priv struct PromptEntry {
  descriptor : Prompt
  content : async (Map[String, String], McpServerContext) -> PromptContent
  middleware : Array[McpMiddleware]
}

///|
/// An MCP server: registered tools, resources, resource templates, prompts and
/// completions, plus the sessions of connected clients (Effect `McpServer`).
/// Registries are mutable; registering while clients are connected sends the
/// matching `list_changed` notification.
pub struct McpServer {
  priv info : Implementation
  priv instructions : String?
  priv protocols : Array[ProtocolVersion]
  priv log_level : LoggingLevel
  priv tools : Map[String, McpTool]
  priv resources : Map[String, ResourceEntry]
  priv templates : Map[String, TemplateEntry]
  priv prompts : Map[String, PromptEntry]
  priv completions : Map[
    String,
    async (String, Map[String, String]) -> Array[String],
  ]
  priv sessions : Map[Int32, Session]
  priv http_sessions : Map[String, Session]
  priv tool_sources : Array[McpToolSource]
  priv tool_middleware : Map[String, Array[McpMiddleware]]
  priv global_middleware : Array[McpMiddleware]
  priv skills : Array[SkillRecord]
  priv mut next_session : Int32
  /// Logical clock ordering HTTP session use, for least-recently-used eviction.
  priv mut use_clock : Int64
}

///|
/// Create a server (Effect `McpServer.layer` options). `protocols` lists the
/// supported revisions in preference order (default: all, newest first);
/// `log_level` is the minimum level sent before a client calls
/// `logging/setLevel` (default `Info`).
pub fn McpServer::make(
  name~ : String,
  version~ : String,
  title? : String,
  description? : String,
  website_url? : String,
  icons? : ArrayView[Icon],
  instructions? : String,
  protocols? : ArrayView[ProtocolVersion],
  log_level~ : LoggingLevel = Info,
) -> McpServer {
  let protocols = match protocols {
    Some(p) if p.length() > 0 => p.to_owned()
    _ => ProtocolVersion::all()
  }
  {
    info: Implementation::make(
      name,
      version,
      title?,
      description?,
      website_url?,
      icons?,
    ),
    instructions,
    protocols,
    log_level,
    tools: Map([]),
    resources: Map([]),
    templates: Map([]),
    prompts: Map([]),
    completions: Map([]),
    sessions: Map([]),
    http_sessions: Map([]),
    tool_sources: [],
    tool_middleware: Map([]),
    global_middleware: [],
    skills: [],
    next_session: 0,
    use_clock: 0L,
  }
}

///|
/// The server implementation info sent in `initialize`.
pub fn McpServer::server_info(self : McpServer) -> Implementation {
  self.info
}

///|
/// Supported protocol revisions in preference order.
pub fn McpServer::protocols(self : McpServer) -> Array[ProtocolVersion] {
  self.protocols.copy()
}

///|
/// Capabilities advertised to a client (Effect: `completions` and `logging`
/// always; `tools`/`resources`/`prompts` when registered; resource
/// `subscribe` except over HTTP).
pub fn McpServer::capabilities(
  self : McpServer,
  http~ : Bool = false,
  request_scoped~ : Bool = false,
) -> ServerCapabilities {
  let has_resources = !self.resources.is_empty() ||
    !self.templates.is_empty() ||
    !self.skills.is_empty()
  let has_tools = !self.tools.is_empty() || !self.tool_sources.is_empty()
  let list_changed = !request_scoped
  {
    logging: true,
    completions: true,
    prompts: !self.prompts.is_empty(),
    prompts_list_changed: !self.prompts.is_empty() && list_changed,
    resources: has_resources,
    resources_subscribe: has_resources && !http && !request_scoped,
    resources_list_changed: has_resources && list_changed,
    tools: has_tools,
    tools_list_changed: has_tools && list_changed,
    experimental: None,
    extensions: if self.skills.is_empty() {
      None
    } else {
      Some(skills_experimental())
    },
  }
}

///|
/// Register (or replace) a tool (Effect `McpServer.registerToolkit` for one tool).
pub fn McpServer::register_tool(
  self : McpServer,
  tool : McpTool,
  middleware? : ArrayView[McpMiddleware],
) -> Unit {
  self.tools[tool.name()] = tool
  if middleware is Some(m) && m.length() > 0 {
    self.tool_middleware[tool.name()] = m.to_owned()
  }
  self.notify(ToolListChanged)
}

///|
/// Register every tool of a toolkit (Effect `McpServer.registerToolkit`).
pub fn McpServer::register_toolkit(
  self : McpServer,
  toolkit : McpToolkit,
  middleware? : ArrayView[McpMiddleware],
) -> Unit {
  for t in toolkit.tools {
    self.tools[t.name()] = t
    if middleware is Some(m) && m.length() > 0 {
      self.tool_middleware[t.name()] = m.to_owned()
    }
  }
  self.notify(ToolListChanged)
}

///|
/// Remove a tool; returns whether it existed.
pub fn McpServer::remove_tool(self : McpServer, name : String) -> Bool {
  guard self.tools.contains(name) else { return false }
  self.tools.remove(name)
  self.tool_middleware.remove(name)
  self.notify(ToolListChanged)
  true
}

///|
/// Install middleware for every request on this server (Effect
/// `McpServer.middleware(...).layerGlobal`).
pub fn McpServer::register_middleware(
  self : McpServer,
  middleware : McpMiddleware,
) -> Unit {
  self.global_middleware.push(middleware)
}

///|
fn McpServer::tool_stack(
  self : McpServer,
  name : String,
) -> Array[McpMiddleware] {
  middleware_for(
    self.global_middleware[:],
    self.tool_middleware.get(name).unwrap_or([]),
  )
}

///|
/// Register (or replace) a static resource (Effect `McpServer.registerResource`).
/// Text and binary content inherit the descriptor's `mime_type`.
pub fn McpServer::register_resource(
  self : McpServer,
  resource : Resource,
  content~ : async (McpServerContext) -> ResourceContent,
  middleware? : ArrayView[McpMiddleware],
) -> Unit {
  self.resources[resource.uri] = {
    descriptor: resource,
    content,
    middleware: match middleware {
      Some(m) => m.to_owned()
      None => []
    },
  }
  self.notify(ResourceListChanged)
}

///|
/// Register (or replace) a resource template (Effect
/// `McpServer.registerResource` with a URI template). `{name}` placeholders
/// match one non-empty, `/`-free, percent-decoded segment part; `completions`
/// maps argument names to completion handlers.
pub fn McpServer::register_resource_template(
  self : McpServer,
  template : ResourceTemplate,
  content~ : async (String, Map[String, String], McpServerContext) -> ResourceContent,
  completions? : ArrayView[
    (String, async (String, Map[String, String]) -> Array[String]),
  ],
  middleware? : ArrayView[McpMiddleware],
) -> Unit {
  self.templates[template.uri_template] = {
    descriptor: template,
    parts: parse_uri_template(template.uri_template),
    content,
    middleware: match middleware {
      Some(m) => m.to_owned()
      None => []
    },
  }
  if completions is Some(cs) {
    for c in cs {
      self.completions["resource/\{template.uri_template}/\{c.0}"] = c.1
    }
  }
  self.notify(ResourceListChanged)
}

///|
/// Register (or replace) a prompt (Effect `McpServer.registerPrompt`). Missing
/// `required` arguments are rejected with `InvalidParams` before `content` runs.
pub fn McpServer::register_prompt(
  self : McpServer,
  prompt : Prompt,
  content~ : async (Map[String, String], McpServerContext) -> PromptContent,
  completions? : ArrayView[
    (String, async (String, Map[String, String]) -> Array[String]),
  ],
  middleware? : ArrayView[McpMiddleware],
) -> Unit {
  self.prompts[prompt.name] = {
    descriptor: prompt,
    content,
    middleware: match middleware {
      Some(m) => m.to_owned()
      None => []
    },
  }
  if completions is Some(cs) {
    for c in cs {
      self.completions["prompt/\{prompt.name}/\{c.0}"] = c.1
    }
  }
  self.notify(PromptListChanged)
}

///|
/// Send a notification to every initialized session: `LoggingMessage` is
/// filtered by each session's level, `ResourceUpdated` goes to subscribers only,
/// and each message is projected to the session's protocol revision. HTTP
/// sessions receive it on their next response stream.
pub fn McpServer::notify(
  self : McpServer,
  notification : McpNotification,
) -> Unit {
  for _, s in self.sessions {
    s.deliver(notification)
  }
}

///|
/// Broadcast `notifications/message` (Effect logging through `McpServer`).
pub fn McpServer::log(
  self : McpServer,
  level : LoggingLevel,
  data : Json,
  logger? : String,
) -> Unit {
  self.notify(LoggingMessage(level~, logger~, data~))
}

///|
/// Tell subscribers that a resource changed (`notifications/resources/updated`).
pub fn McpServer::notify_resource_updated(
  self : McpServer,
  uri : String,
) -> Unit {
  self.notify(ResourceUpdated(uri~))
}

///|
/// Number of open client sessions (stdio, HTTP and in-memory).
pub fn McpServer::session_count(self : McpServer) -> Int32 {
  self.sessions.length()
}

// ---------------------------------------------------------------------------
// URI templates
// ---------------------------------------------------------------------------

///|
fn parse_uri_template(t : String) -> Array[TemplatePart] {
  let parts : Array[TemplatePart] = []
  let lit = StringBuilder()
  let mut i = 0
  let chars = t.to_array()
  while i < chars.length() {
    let c = chars[i]
    if c == '{' {
      let mut j = i + 1
      while j < chars.length() && chars[j] != '}' {
        j += 1
      }
      if j < chars.length() && j > i + 1 {
        if lit.to_string() != "" {
          parts.push(Literal(lit.to_string()))
          lit.reset()
        }
        parts.push(Param(String::from_array(chars[i + 1:j])))
        i = j + 1
        continue
      }
    }
    lit.write_char(c)
    i += 1
  }
  if lit.to_string() != "" {
    parts.push(Literal(lit.to_string()))
  }
  parts
}

///|
fn match_uri_template(
  parts : Array[TemplatePart],
  uri : String,
) -> Map[String, String]? {
  let params : Map[String, String] = Map([])
  let mut pos = 0
  let n = uri.length()
  for k in 0..<parts.length() {
    match parts[k] {
      Literal(l) => {
        guard pos + l.length() <= n &&
          uri.unsafe_substring(start=pos, end=pos + l.length()) == l else {
          return None
        }
        pos += l.length()
      }
      Param(name) => {
        // A parameter spans one non-empty, '/'-free run ending at the next literal.
        let mut end = pos
        let next = if k + 1 < parts.length() {
          match parts[k + 1] {
            Literal(l) => Some(l)
            Param(_) => None
          }
        } else {
          None
        }
        while end < n && uri[end] != '/' {
          if next is Some(l) &&
            end + l.length() <= n &&
            uri.unsafe_substring(start=end, end=end + l.length()) == l {
            break
          }
          end += 1
        }
        guard end > pos else { return None }
        let raw = uri.unsafe_substring(start=pos, end~)
        params[name] = percent_decode(raw)
        pos = end
      }
    }
  }
  if pos == n {
    Some(params)
  } else {
    None
  }
}

///|
fn hex_value(c : Int32) -> Int32 {
  if c >= '0'.to_int() && c <= '9'.to_int() {
    c - '0'.to_int()
  } else if c >= 'a'.to_int() && c <= 'f'.to_int() {
    c - 'a'.to_int() + 10
  } else if c >= 'A'.to_int() && c <= 'F'.to_int() {
    c - 'A'.to_int() + 10
  } else {
    -1
  }
}

///|
/// Percent-decode a URI component as UTF-8; malformed input is returned as is.
fn percent_decode(s : String) -> String {
  guard s.contains("%") else { return s }
  let bytes = @utf8.encode(s)
  let buf = Buffer(capacity=bytes.length())
  let mut i = 0
  while i < bytes.length() {
    let b = bytes[i]
    if b == b'%' && i + 2 < bytes.length() + 0 && i + 2 <= bytes.length() - 1 {
      let h = hex_value(bytes[i + 1].to_int())
      let l = hex_value(bytes[i + 2].to_int())
      if h < 0 || l < 0 {
        return s
      }
      buf.write_byte((h * 16 + l).to_byte())
      i += 3
    } else if b == b'%' {
      return s
    } else {
      buf.write_byte(b)
      i += 1
    }
  }
  @utf8.decode(buf.to_bytes()) catch {
    _ => s
  }
}

// ---------------------------------------------------------------------------
// Request context
// ---------------------------------------------------------------------------

///|
/// The context of one client request, passed to tool, resource, prompt and
/// completion handlers (Effect `McpServerClient` / `McpRequestContext`).
/// Notifications and server-to-client requests made through it travel on the
/// request's own channel (its SSE stream over HTTP).
pub struct McpServerContext {
  priv session : Session
  priv request_id : @Rpc.RequestId?
  priv meta : Json?
  priv out : (JsonRpcMessage) -> Unit
  priv headers : @Http.Headers
}

///|
/// The negotiated protocol revision.
pub fn McpServerContext::protocol_version(
  self : McpServerContext,
) -> ProtocolVersion {
  self.session.version
}

///|
/// The client's advertised capabilities (Effect `McpServer.clientCapabilities`).
pub fn McpServerContext::client_capabilities(
  self : McpServerContext,
) -> ClientCapabilities {
  self.session.client_capabilities
}

///|
/// The client's `clientInfo`, once initialized.
pub fn McpServerContext::client_info(
  self : McpServerContext,
) -> Implementation? {
  self.session.client_info
}

///|
/// The streamable-HTTP session id, if any.
pub fn McpServerContext::session_id(self : McpServerContext) -> String? {
  self.session.http_session_id
}

///|
/// HTTP headers of the current request (empty on stdio and in-memory transports).
pub fn McpServerContext::headers(self : McpServerContext) -> @Http.Headers {
  self.headers
}

///|
/// The id of the request being handled.
pub fn McpServerContext::request_id(self : McpServerContext) -> @Rpc.RequestId? {
  self.request_id
}

///|
/// The request's `params._meta` object, if any.
pub fn McpServerContext::request_meta(self : McpServerContext) -> Json? {
  self.meta
}

///|
/// Send `notifications/progress` for this request. A no-op when the client
/// sent no `_meta.progressToken`; `message` is dropped before 2025-03-26.
pub fn McpServerContext::progress(
  self : McpServerContext,
  progress : Double,
  total? : Double,
  message? : String,
) -> Unit {
  guard self.meta is Some(Object(m)) &&
    m.get("progressToken") is Some(String(_) | Number(_, ..) as token) else {
    return
  }
  let n : McpNotification = Progress(
    progress_token=token,
    progress~,
    total~,
    message~,
  )
  if project_notification(n, self.session.version) is Some(p) {
    (self.out)(Notification(method_name=p.method_name(), params=p.params()))
  }
}

///|
/// Send `notifications/message` on this request's channel when `level` is at
/// or above the session's logging level.
pub fn McpServerContext::log(
  self : McpServerContext,
  level : LoggingLevel,
  data : Json,
  logger? : String,
) -> Unit {
  guard level >= self.session.log_level else { return }
  let n : McpNotification = LoggingMessage(level~, logger~, data~)
  (self.out)(Notification(method_name=n.method_name(), params=n.params()))
}

///|
fn McpServerContext::unsupported(
  self : McpServerContext,
  operation : String,
  reason : String,
) -> McpReverseOperationUnsupported {
  McpReverseOperationUnsupported(
    operation~,
    protocol_version=self.session.version.to_string(),
    reason~,
  )
}

///|
/// Ask the client to sample an LLM (`sampling/createMessage`). Requires the
/// client's `sampling` capability (`sampling.tools` with `tools`,
/// `sampling.context` with a non-`"none"` `include_context`).
pub async fn McpServerContext::create_message(
  self : McpServerContext,
  request : CreateMessageRequest,
) -> CreateMessageResult {
  let op = "sampling/createMessage"
  guard self.session.client_capabilities.sampling is Some(s) else {
    raise self.unsupported(
      op, "Client did not advertise the sampling capability",
    )
  }
  if request.tools is Some(_) && !s.tools {
    raise self.unsupported(
      op, "Client did not advertise the sampling.tools capability",
    )
  }
  if request.include_context is Some(c) && c != "none" && !s.context {
    raise self.unsupported(
      op, "Client did not advertise the sampling.context capability",
    )
  }
  let result = self.session.client_request(
    op,
    Some(request.to_json()),
    self.out,
  )
  CreateMessageResult::from_json(result)
}

///|
/// List the client's roots (`roots/list`). Requires the `roots` capability.
pub async fn McpServerContext::list_roots(
  self : McpServerContext,
) -> Array[Root] {
  let op = "roots/list"
  guard self.session.client_capabilities.roots else {
    raise self.unsupported(op, "Client did not advertise the roots capability")
  }
  let result = self.session.client_request(op, None, self.out)
  let w = "list roots result"
  map_array(req_array(expect_object(result, w), "roots", w), Root::from_json)
}

///|
/// Send a raw `elicitation/create` request (form or URL mode). Requires
/// 2025-06-18 or later and the matching `elicitation` capability.
pub async fn McpServerContext::elicit_request(
  self : McpServerContext,
  request : ElicitRequest,
) -> ElicitResult {
  let op = "elicitation/create"
  guard self.session.version.supports_elicitation() else {
    raise self.unsupported(
      op, "Elicitation was introduced after this protocol revision",
    )
  }
  guard self.session.client_capabilities.elicitation is Some(e) else {
    raise self.unsupported(
      op, "Client did not advertise the elicitation capability",
    )
  }
  let params = match request {
    FormElicitation(..) => {
      guard e.form else {
        raise self.unsupported(
          op, "Client did not advertise the elicitation.form capability",
        )
      }
      if self.session.version < V2025_11_25 {
        without(request.to_json(), ["mode"])
      } else {
        request.to_json()
      }
    }
    UrlElicitation(..) => {
      guard self.session.version >= V2025_11_25 else {
        raise self.unsupported(
          op, "URL elicitation was introduced after this protocol revision",
        )
      }
      guard e.url else {
        raise self.unsupported(
          op, "Client did not advertise the elicitation.url capability",
        )
      }
      request.to_json()
    }
  }
  ElicitResult::from_json(
    self.session.client_request(op, Some(params), self.out),
  )
}

///|
/// Ask the user for structured input described by `schema` (Effect
/// `McpServer.elicit`): `accept` decodes the content, `decline` (or any
/// request failure) raises `ElicitationDeclined`, `cancel` raises
/// `ElicitationCancelled`.
pub async fn[A] McpServerContext::elicit(
  self : McpServerContext,
  message : String,
  schema : @Schema.Schema[A],
) -> A {
  let request : ElicitRequest = FormElicitation(
    message~,
    requested_schema=tool_json_schema(schema),
  )
  let result = self.elicit_request(request) catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      raise ElicitationDeclined(cause=Some(e.to_string()))
    }
  }
  match result {
    ElicitAccept(content) => schema.decode(content.unwrap_or(empty_object()))
    ElicitDecline => raise ElicitationDeclined(cause=None)
    ElicitCancel => raise ElicitationCancelled
  }
}

///|
/// Ping the client.
pub async fn McpServerContext::ping(self : McpServerContext) -> Unit {
  ignore(self.session.client_request("ping", None, self.out))
}

// ---------------------------------------------------------------------------
// Sessions
// ---------------------------------------------------------------------------

///|
priv struct Session {
  server : McpServer
  key : Int32
  http_session_id : String?
  is_http : Bool
  mut version : ProtocolVersion
  mut client_capabilities : ClientCapabilities
  mut client_info : Implementation?
  mut ready : Bool
  request_scoped : Bool
  mut log_level : LoggingLevel
  subscriptions : Map[String, Bool]
  inflight : Map[String, () -> Unit]
  pending : Map[Int64, @async.Queue[Result[Json, McpError]]]
  mut next_id : Int64
  channel : (JsonRpcMessage) -> Unit
  backlog : Array[JsonRpcMessage]
  mut closed : Bool
  /// When the session was last addressed (`McpServer.use_clock`).
  mut last_used : Int64
  /// HTTP requests of this session still running; an active session is not
  /// evicted.
  mut active : Int32
}

///|
let backlog_limit : Int32 = 256

///|
fn McpServer::open_session(
  self : McpServer,
  http_session_id : String?,
  channel : (JsonRpcMessage) -> Unit,
  request_scoped~ : Bool = false,
) -> Session {
  let key = self.next_session
  self.next_session += 1
  let s : Session = {
    server: self,
    key,
    http_session_id,
    is_http: http_session_id is Some(_) || request_scoped,
    version: self.protocols[0],
    client_capabilities: ClientCapabilities::make(),
    client_info: None,
    ready: request_scoped,
    request_scoped,
    log_level: self.log_level,
    subscriptions: Map([]),
    inflight: Map([]),
    pending: Map([]),
    next_id: 0L,
    channel,
    backlog: [],
    closed: false,
    last_used: self.touch(),
    active: 0,
  }
  self.sessions[key] = s
  if http_session_id is Some(id) {
    self.http_sessions[id] = s
  }
  s
}

///|
/// Advance the session-use clock.
fn McpServer::touch(self : McpServer) -> Int64 {
  self.use_clock += 1L
  self.use_clock
}

///|
/// Close least recently used idle HTTP sessions until fewer than `max` remain
/// (Effect `maxSessions`). Sessions with running requests are kept, so the
/// count can stay above `max` until they become idle.
fn McpServer::evict_http_sessions(self : McpServer, max : Int32) -> Unit {
  while self.http_sessions.length() >= max {
    let mut victim : Session? = None
    for _, s in self.http_sessions {
      if s.active == 0 {
        match victim {
          Some(v) if v.last_used <= s.last_used => ()
          _ => victim = Some(s)
        }
      }
    }
    guard victim is Some(v) else { break }
    self.close_session(v)
  }
}

///|
fn McpServer::close_session(self : McpServer, s : Session) -> Unit {
  s.closed = true
  self.sessions.remove(s.key)
  if s.http_session_id is Some(id) {
    self.http_sessions.remove(id)
  }
  let cancels = s.inflight.values().to_array()
  s.inflight.clear()
  for c in cancels {
    c()
  }
  s.fail_pending("MCP session closed")
}

///|
fn Session::fail_pending(self : Session, reason : String) -> Unit {
  let qs = self.pending.values().to_array()
  self.pending.clear()
  for q in qs {
    ignore(
      q.try_put(Err(McpError::internal_error(reason))) catch {
        _ => false
      },
    )
  }
}

///|
fn is_idempotent_notification(n : McpNotification) -> Bool {
  match n {
    Initialized
    | ResourceListChanged
    | ToolListChanged
    | PromptListChanged
    | RootsListChanged => true
    _ => false
  }
}

///|
fn Session::deliver(self : Session, n : McpNotification) -> Unit {
  guard !self.closed && self.ready else { return }
  match n {
    LoggingMessage(level~, ..) if level < self.log_level => return
    ResourceUpdated(uri~) if !self.subscriptions.contains(uri) => return
    _ => ()
  }
  guard project_notification(n, self.version) is Some(p) else { return }
  let msg : JsonRpcMessage = Notification(
    method_name=p.method_name(),
    params=p.params(),
  )
  if self.is_http {
    // list_changed notifications are idempotent: keep one pending copy.
    if is_idempotent_notification(p) &&
      self.backlog.search_by(m => m == msg) is Some(_) {
      return
    }
    if self.backlog.length() >= backlog_limit {
      ignore(self.backlog.remove(0))
    }
    self.backlog.push(msg)
  } else {
    (self.channel)(msg)
  }
}

///|
fn Session::flush_backlog(
  self : Session,
  out : (JsonRpcMessage) -> Unit,
) -> Unit {
  let msgs = self.backlog.copy()
  self.backlog.clear()
  for m in msgs {
    out(m)
  }
}

///|
async fn Session::client_request(
  self : Session,
  method_name : String,
  params : Json?,
  out : (JsonRpcMessage) -> Unit,
) -> Json {
  guard !self.closed else {
    raise McpError::internal_error("MCP session closed")
  }
  let id = self.next_id
  self.next_id = id + 1L
  let q : @async.Queue[Result[Json, McpError]] = @async.Queue(kind=Unbounded)
  self.pending[id] = q
  let mut answered = false
  defer {
    self.pending.remove(id)
    if !answered && !self.closed {
      // Abandoned (cancelled) server request: tell the client to stop.
      let n : McpNotification = Cancelled(
        request_id=Numeric(id),
        reason=Some("Request cancelled"),
      )
      out(Notification(method_name=n.method_name(), params=n.params()))
    }
  }
  out(Request(id=Numeric(id), method_name~, params~))
  let r = q.get() catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      answered = true
      raise McpError::internal_error("MCP session closed")
    }
  }
  answered = true
  match r {
    Ok(j) => j
    Err(e) => raise e
  }
}

///|
fn id_key(id : @Rpc.RequestId) -> String {
  match id {
    Numeric(n) => "n:\{n}"
    Text(s) => "s:\{s}"
  }
}

///|
fn Session::handle_notification(
  self : Session,
  method_name : String,
  params : Json?,
) -> Unit {
  let n = McpNotification::from_message(method_name, params) catch {
    _ => return
  }
  match n {
    Initialized => self.ready = true
    Cancelled(request_id~, ..) =>
      match self.inflight.get(id_key(request_id)) {
        Some(cancel) => {
          self.inflight.remove(id_key(request_id))
          cancel()
        }
        None => ()
      }
    _ => ()
  }
}

///|
fn Session::handle_response(self : Session, msg : JsonRpcMessage) -> Unit {
  let (id, result) = match msg {
    Response(id=Numeric(id), result~) => (id, Ok(result))
    ErrorResponse(id=Some(Numeric(id)), error~) => (id, Err(error))
    _ => return
  }
  if self.pending.get(id) is Some(q) {
    self.pending.remove(id)
    ignore(q.try_put(result) catch { _ => false })
  }
}

///|
/// Run one request to its response. Never raises; cancellation propagates and
/// produces no response.
async fn Session::process_request(
  self : Session,
  id : @Rpc.RequestId,
  method_name : String,
  params : Json?,
  out : (JsonRpcMessage) -> Unit,
  headers~ : @Http.Headers = @Http.Headers::empty(),
) -> JsonRpcMessage {
  let meta = match params {
    Some(Object(m)) =>
      match m.get("_meta") {
        None => None
        Some(Object(mm) as o) =>
          match mm.get("progressToken") {
            None | Some(String(_)) | Some(Number(_, ..)) => Some(o)
            Some(_) =>
              return ErrorResponse(id=Some(id), error=invalid_method_params())
          }
        Some(_) =>
          return ErrorResponse(id=Some(id), error=invalid_method_params())
      }
    _ => None
  }
  if self.request_scoped || self.version.is_stateless() {
    self.apply_stateless_profile(meta)
  }
  let ctx : McpServerContext = {
    session: self,
    request_id: Some(id),
    meta,
    out,
    headers,
  }
  // Like Effect, a known method rejects scalar/array `params` with -32602;
  // unknown methods still answer "Method not found".
  if params is Some(p) &&
    !(p is Object(_) || p is Null) &&
    self.is_known_method(method_name) {
    return ErrorResponse(id=Some(id), error=invalid_method_params())
  }
  let result = self.dispatch(method_name, params, ctx) catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      return ErrorResponse(
        id=Some(id),
        error=as_mcp_error(e).unwrap_or(
          McpError::internal_error("Internal error"),
        ),
      )
    }
  }
  Response(
    id~,
    result=stamp_stateless_result(result, self.server.info, self.version),
  )
}

///|
fn invalid_method_params() -> McpError {
  McpError::invalid_params("Invalid method parameters")
}

///|
fn decode_params(params : Json?) -> Map[String, Json] raise McpError {
  match params {
    None | Some(Null) => Map([])
    Some(Object(m)) => m
    Some(_) => raise invalid_method_params()
  }
}

///|
fn reject_cursor(p : Map[String, Json]) -> Unit raise McpError {
  match p.get("cursor") {
    None => ()
    Some(String(_)) => raise McpError::invalid_params("Unknown cursor")
    Some(_) => raise invalid_method_params()
  }
}

///|
fn feature_error(e : Error) -> McpError {
  as_mcp_error(e).unwrap_or(
    McpError::internal_error("MCP feature handler failed"),
  )
}

///|
/// Apply `initialize` synchronously so frames read after it (including a
/// pipelined batch) see the negotiated revision.
fn Session::initialize(self : Session, params : Json?) -> Json raise McpError {
  let server = self.server
  let req = InitializeRequest::from_json(params.unwrap_or(empty_object())) catch {
    _ => raise invalid_method_params()
  }
  if self.client_info is Some(_) {
    // Like Effect, a repeated `initialize` keeps the revision negotiated by
    // the first one.
    ()
  } else {
    guard ProtocolVersion::negotiate_stateful(
        req.protocol_version,
        server.protocols,
      )
      is Some(version) else {
      raise McpError::invalid_request(
        "initialize is not supported by the configured MCP protocols (requested '\{req.protocol_version}')",
      )
    }
    self.version = version
  }
  self.client_capabilities = req.capabilities
  self.client_info = Some(req.client_info)
  let v = self.version
  let m : Map[String, Json] = {
    "protocolVersion": Json::string(v.to_string()),
    "capabilities": project_capabilities(
      server.capabilities(http=self.is_http, request_scoped=self.request_scoped),
      v,
    ),
    "serverInfo": project_implementation(server.info, v),
  }
  set_string(m, "instructions", server.instructions)
  Json::object(m)
}

///|
fn is_feature_method(method_name : String) -> Bool {
  match method_name {
    "tools/list"
    | "tools/call"
    | "resources/list"
    | "resources/templates/list"
    | "resources/read"
    | "resources/subscribe"
    | "resources/unsubscribe"
    | "prompts/list"
    | "prompts/get"
    | "completion/complete"
    | "logging/setLevel" => true
    _ => false
  }
}

///|
/// Whether `method_name` is a method this session dispatches (as opposed to
/// answering "Method not found").
fn Session::is_known_method(self : Session, method_name : String) -> Bool {
  match method_name {
    "initialize" | "ping" => true
    "skills/list" | "skills/get" | "resources/directory/read" =>
      !self.server.skills.is_empty()
    _ => is_feature_method(method_name)
  }
}

///|
async fn Session::dispatch(
  self : Session,
  method_name : String,
  params : Json?,
  ctx : McpServerContext,
) -> Json raise McpError {
  let server = self.server
  let v = self.version
  match method_name {
    "initialize" => self.initialize(params)
    "ping" => empty_object()
    "tools/list" => {
      reject_cursor(decode_params(params))
      Json::object({
        "tools": Json::array(
          server
          .merged_listed_tools(ctx, server.global_middleware[:])
          .map(t => project_tool(t, v)),
        ),
      })
    }
    "tools/call" => {
      let (name, args) = {
        let p = decode_params(params)
        let name = req_string(p, "name", "tools/call") catch {
          _ => raise invalid_method_params()
        }
        let args = match p.get("arguments") {
          None => empty_object()
          Some(Object(_) as a) => a
          Some(_) => raise invalid_method_params()
        }
        (name, args)
      }
      let result = server.invoke_tool(name, args, ctx) catch {
        InvalidToolInput(message) =>
          if v.tool_errors_as_results() {
            tool_error_result(message, kind="invalidInput")
          } else {
            raise McpError::invalid_params(message)
          }
        ToolExecutionError(message) =>
          if v.tool_errors_as_results() {
            tool_error_result(message, kind="internal")
          } else {
            raise McpError::internal_error(message)
          }
        e => raise feature_error(e)
      }
      project_call_tool_result(result, v)
    }
    "resources/list" => {
      reject_cursor(decode_params(params))
      Json::object({
        "resources": Json::array(
          server.listed_resources(ctx).map(r => project_resource(r, v)),
        ),
      })
    }
    "resources/templates/list" => {
      reject_cursor(decode_params(params))
      Json::object({
        "resourceTemplates": Json::array(
          server.listed_templates(ctx).map(t => project_resource_template(t, v)),
        ),
      })
    }
    "resources/read" => {
      let uri = req_string(decode_params(params), "uri", "resources/read") catch {
        _ => raise invalid_method_params()
      }
      let (content, mime_type) = if server.resources.get(uri) is Some(entry) {
        let rstack = middleware_for(
          server.global_middleware[:],
          entry.middleware[:],
        )
        let ropts = call_options(ctx, "resources/read", uri, params)
        guard is_visible(rstack[:], ropts) else {
          raise McpErrorBase(
            code=RESOURCE_NOT_FOUND_ERROR_CODE,
            message="Resource '\{uri}' not found",
            data=None,
          )
        }
        (
          (entry.content)(ctx) catch {
            e => raise feature_error(e)
          },
          entry.descriptor.mime_type,
        )
      } else {
        let mut found = None
        for _, t in server.templates {
          if match_uri_template(t.parts, uri) is Some(ps) {
            found = Some((t, ps))
            break
          }
        }
        guard found is Some((t, ps)) else {
          raise McpErrorBase(
            code=RESOURCE_NOT_FOUND_ERROR_CODE,
            message="Resource '\{uri}' not found",
            data=None,
          )
        }
        let tstack = middleware_for(
          server.global_middleware[:],
          t.middleware[:],
        )
        let topts = call_options(ctx, "resources/read", uri, params)
        guard is_visible(tstack[:], topts) else {
          raise McpErrorBase(
            code=RESOURCE_NOT_FOUND_ERROR_CODE,
            message="Resource '\{uri}' not found",
            data=None,
          )
        }
        (
          (t.content)(uri, ps, ctx) catch {
            e => raise feature_error(e)
          },
          t.descriptor.mime_type,
        )
      }
      let result : ReadResourceResult = match content {
        ResourceText(text) =>
          {
            contents: [TextResourceContents(uri~, mime_type~, text~, meta=None)],
            meta: None,
          }
        ResourceBytes(b) =>
          {
            contents: [ResourceContents::blob(uri, b, mime_type?)],
            meta: None,
          }
        ResourceResult(r) => r
      }
      project_read_resource_result(result, v)
    }
    "resources/subscribe" | "resources/unsubscribe" => {
      let uri = req_string(decode_params(params), "uri", method_name) catch {
        _ => raise invalid_method_params()
      }
      guard !self.is_http else {
        raise McpError::method_not_found(
          "Resource subscriptions are not supported",
        )
      }
      if method_name == "resources/subscribe" {
        self.subscriptions[uri] = true
      } else {
        self.subscriptions.remove(uri)
      }
      empty_object()
    }
    "prompts/list" => {
      reject_cursor(decode_params(params))
      Json::object({
        "prompts": Json::array(
          server.listed_prompts(ctx).map(p => project_prompt(p, v)),
        ),
      })
    }
    "prompts/get" => {
      let (name, args) = {
        let p = decode_params(params)
        let name = req_string(p, "name", "prompts/get") catch {
          _ => raise invalid_method_params()
        }
        let args = opt_string_map(p, "arguments", "prompts/get") catch {
          _ => raise invalid_method_params()
        }
        (name, args.unwrap_or(Map([])))
      }
      guard server.prompts.get(name) is Some(entry) else {
        raise McpError::invalid_params("Prompt '\{name}' not found")
      }
      let pstack = middleware_for(
        server.global_middleware[:],
        entry.middleware[:],
      )
      let popts = call_options(ctx, "prompts/get", name, params)
      guard is_visible(pstack[:], popts) else {
        raise McpError::invalid_params("Prompt '\{name}' not found")
      }
      // Same issue text as Effect's Schema decode of the prompt parameters.
      let missing = entry.descriptor.arguments
        .unwrap_or([])
        .filter(a => a.required == Some(true) && !args.contains(a.name))
        .map(a => "Missing key\n  at [\{Json::string(a.name).stringify()}]")
      if missing.length() > 0 {
        raise McpError::invalid_params(missing.join("\n"))
      }
      let content = (entry.content)(args, ctx) catch {
        e => raise feature_error(e)
      }
      let result : GetPromptResult = match content {
        PromptText(text) =>
          {
            description: entry.descriptor.description,
            messages: [PromptMessage::user_text(text)],
            meta: None,
          }
        PromptMessages(messages) =>
          { description: entry.descriptor.description, messages, meta: None, }
        PromptResult(r) => r
      }
      project_get_prompt_result(result, v)
    }
    "completion/complete" => {
      let (key, value, context) = {
        let p = decode_params(params)
        let w = "completion/complete"
        let decoded = try {
          let reference = CompletionReference::from_json(req_field(p, "ref", w))
          let argument = expect_object(req_field(p, "argument", w), w)
          let arg_name = req_string(argument, "name", w)
          let value = req_string(argument, "value", w)
          let context = match opt_object(p, "context", w) {
            Some(c) => opt_string_map(c, "arguments", w).unwrap_or(Map([]))
            None => Map([])
          }
          let key = match reference {
            PromptReference(name~, ..) => "prompt/\{name}/\{arg_name}"
            ResourceTemplateReference(uri~) => "resource/\{uri}/\{arg_name}"
          }
          (key, value, context)
        } catch {
          _ => raise invalid_method_params()
        }
        decoded
      }
      guard server.completions.get(key) is Some(complete) else {
        raise McpError::invalid_params(
          "Unknown completion reference or argument",
        )
      }
      let all = complete(value, context) catch { e => raise feature_error(e) }
      let values = if all.length() > 100 { all[:100].to_owned() } else { all }
      CompleteResult::{
        values,
        total: Some(all.length()),
        has_more: Some(values.length() < all.length()),
      }.to_json()
    }
    "logging/setLevel" => {
      let level = LoggingLevel::from_json(
        req_field(decode_params(params), "level", "logging/setLevel"),
      ) catch {
        _ => raise invalid_method_params()
      }
      self.log_level = level
      empty_object()
    }
    "skills/list" => {
      guard !server.skills.is_empty() else {
        raise McpError::method_not_found("Method not found: skills/list")
      }
      reject_cursor(decode_params(params))
      let skills = []
      for rec in server.skills {
        let options = list_options(ctx, "skills/list", rec.skill.entry.uri)
        let stack = middleware_for(
          server.global_middleware[:],
          rec.middleware[:],
        )
        if is_visible(stack, options) {
          skills.push(rec.skill.entry.to_json())
        }
      }
      Json::object({ "skills": Json::array(skills) })
    }
    "skills/get" => {
      guard !server.skills.is_empty() else {
        raise McpError::method_not_found("Method not found: skills/get")
      }
      let uri = req_string(decode_params(params), "uri", "skills/get") catch {
        _ => raise invalid_method_params()
      }
      let rec = server.find_skill(uri)
      guard rec is Some(r) else {
        raise McpError::invalid_params("Skill '\{uri}' not found")
      }
      let stack = middleware_for(server.global_middleware[:], r.middleware[:])
      let options = call_options(ctx, "skills/get", uri, params)
      ignore(run_middleware_stack(stack[:], options, fn() { empty_object() })) catch {
        Hidden => raise McpError::invalid_params("Skill '\{uri}' not found")
        e => raise feature_error(e)
      }
      Json::object({ "skill": r.skill.entry.to_json() })
    }
    "resources/directory/read" => {
      guard !server.skills.is_empty() else {
        raise McpError::method_not_found(
          "Method not found: resources/directory/read",
        )
      }
      let p = decode_params(params)
      reject_cursor(p)
      let uri = req_string(p, "uri", "resources/directory/read") catch {
        _ => raise invalid_method_params()
      }
      let children = server.read_skill_directory(uri, ctx)
      Json::object({ "resources": Json::array(children.map(c => c.to_json())) })
    }
    "subscriptions/listen" if self.request_scoped || self.version.is_stateless() =>
      raise McpError::method_not_found("Method not found: subscriptions/listen")
    _ => raise McpError::method_not_found("Method not found: \{method_name}")
  }
}

///|
/// Route one decoded message: requests are spawned in `tg` (cancellable through
/// `notifications/cancelled`), notifications and responses are applied inline.
fn Session::receive(
  self : Session,
  msg : JsonRpcMessage,
  tg : @async.TaskGroup,
  out_ : (JsonRpcMessage) -> Unit,
) -> Unit {
  // A request with a non-integer numeric id carries a surrogate id; encode its
  // responses with the original raw id.
  let surrogate = match msg {
    Request(id~, ..) => fractional_surrogate_of(Some(id))
    _ => None
  }
  let out = if surrogate is Some(_) {
    fn(m : JsonRpcMessage) {
      let answered = match m {
        Response(id~, ..) => fractional_surrogate_of(Some(id)) == surrogate
        ErrorResponse(id~, ..) => fractional_surrogate_of(id) == surrogate
        Notification(..) | Request(..) => false
      }
      if answered {
        with_fractional_response_id(surrogate, () => out_(m))
      } else {
        out_(m)
      }
    }
  } else {
    out_
  }
  match msg {
    Request(id~, method_name="initialize", params~) => {
      let result = self.initialize(params) catch {
        error => {
          out(ErrorResponse(id=Some(id), error~))
          return
        }
      }
      out(Response(id~, result~))
    }
    // Effect answers feature requests that arrive before `initialize` with
    // -32603; `ping` and unknown methods are answered normally.
    Request(id~, method_name~, ..) if self.client_info is None &&
      is_feature_method(method_name) &&
      !self.request_scoped &&
      !self.server.protocols.iter().all(v => v.is_stateless()) =>
      out(
        ErrorResponse(
          id=Some(id),
          error=McpError::internal_error("Internal error"),
        ),
      )
    Request(id~, method_name~, params~) => {
      let key = id_key(id)
      let task = tg.spawn(allow_failure=true, async fn() {
        let resp = self.process_request(id, method_name, params, out)
        self.inflight.remove(key)
        out(resp)
      })
      self.inflight[key] = () => task.cancel()
    }
    Notification(method_name~, params~) =>
      self.handle_notification(method_name, params)
    Response(..) | ErrorResponse(..) => self.handle_response(msg)
  }
}

///|
/// Handle one JSON text frame (stdio line or in-memory message), including the
/// `2025-03-26` JSON-RPC batch form.
fn Session::receive_text(
  self : Session,
  text : String,
  tg : @async.TaskGroup,
  out : (JsonRpcMessage) -> Unit,
  write_json : (Json) -> Unit,
) -> Unit {
  let json = @json.parse(text) catch {
    _ => {
      out(ErrorResponse(id=None, error=McpError::parse_error()))
      return
    }
  }
  match json {
    Array(items) => {
      guard items.length() > 0 &&
        self.version.accepts_batches() &&
        self.client_info is Some(_) &&
        !items
        .iter()
        .any(i => {
          i is Object(m) && m.get("method") is Some(String("initialize"))
        }) else {
        out(
          ErrorResponse(
            id=None,
            error=McpError::invalid_request(
              "JSON-RPC batches are not supported",
            ),
          ),
        )
        return
      }
      tg.spawn_bg(allow_failure=true, async fn() {
        let responses = self.run_batch(items, out)
        if responses.length() > 0 {
          write_json(Json::array(responses.map(r => batch_response_to_json(r))))
        }
      })
    }
    _ => {
      if json is Object(m) && m.get("method") is Some(method_val) {
        match m.get("id") {
          Some(String(_) | Number(_, ..) | Null) | None => ()
          Some(bad_id) => {
            write_json(
              stdio_defect_json(
                "Invalid request id: \{js_value_to_string(bad_id)}",
              ),
            )
            return
          }
        }
        if !(method_val is String(_)) {
          match m.get("id") {
            None => return
            Some(Null) => {
              out(
                ErrorResponse(
                  id=Some(Text("")),
                  error=McpError::method_not_found(
                    "Method not found: \{js_value_to_string(method_val)}",
                  ),
                ),
              )
              return
            }
            Some(_) => {
              let req_id = raw_request_id(json)
              let surrogate = fractional_surrogate_of(req_id)
              with_fractional_response_id(surrogate, fn() {
                out(
                  ErrorResponse(
                    id=req_id,
                    error=McpError::method_not_found(
                      "Method not found: \{js_value_to_string(method_val)}",
                    ),
                  ),
                )
              })
              return
            }
          }
        }
      }
      let msg = JsonRpcMessage::from_json(with_fractional_id_surrogate(json)) catch {
        e => {
          // Effect's stdio transport answers undecodable messages with id null.
          out(ErrorResponse(id=None, error=e))
          return
        }
      }
      self.receive(msg, tg, out)
    }
  }
}

///|
fn js_value_to_string(v : Json) -> String {
  match v {
    Null => "null"
    True => "true"
    False => "false"
    String(s) => s
    Number(n, ..) => Json::number(n).stringify()
    Array(items) =>
      items
      .map(fn(item) {
        match item {
          Null => ""
          _ => js_value_to_string(item)
        }
      })
      .join(",")
    Object(_) => "[object Object]"
  }
}

///|
fn stdio_defect_json(data : String) -> Json {
  Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": json_int(-32603),
    "error": Json::object({
      "_tag": Json::string("Defect"),
      "code": json_int(1),
      "message": Json::string("A defect occurred"),
      "data": Json::string(data),
    }),
  })
}

///|
fn raw_request_id(json : Json) -> @Rpc.RequestId? {
  match json {
    Object(m) =>
      match m.get("id") {
        Some(String(s)) => Some(Text(s))
        Some(Number(n, ..)) if is_int64_request_id(n) =>
          Some(Numeric(n.to_int64()))
        // A non-integer or out-of-Int64 numeric id is carried as a surrogate
        // string id, which error responses encode back as the IEEE-754 number.
        Some(Number(n, ..)) if !(n.is_nan() || n.is_inf()) =>
          Some(Text(fractional_id_surrogate(Json::number(n))))
        _ => None
      }
    _ => None
  }
}

///|
async fn Session::run_batch(
  self : Session,
  items : Array[Json],
  out : (JsonRpcMessage) -> Unit,
) -> Array[JsonRpcMessage] {
  let slots : Array[JsonRpcMessage?] = Array::make(items.length(), None)
  @async.with_task_group(btg => {
    for i, item in items {
      let msg = JsonRpcMessage::from_json(with_fractional_id_surrogate(item)) catch {
        e => {
          slots[i] = Some(ErrorResponse(id=raw_request_id(item), error=e))
          continue
        }
      }
      match msg {
        Request(id~, method_name~, params~) => {
          let key = id_key(id)
          let task = btg.spawn(allow_failure=true, async fn() {
            let resp = self.process_request(id, method_name, params, out)
            self.inflight.remove(key)
            slots[i] = Some(resp)
          })
          self.inflight[key] = () => task.cancel()
        }
        Notification(method_name~, params~) =>
          self.handle_notification(method_name, params)
        _ => self.handle_response(msg)
      }
    }
  }) catch {
    e => if @async.is_being_cancelled() { raise e }
  }
  slots.filter_map(x => x)
}

// ---------------------------------------------------------------------------
// Line transport (stdio and in-memory)
// ---------------------------------------------------------------------------

///|
/// Serve one client over a message-framed channel: `recv` yields one JSON text
/// per message (`Err` for a malformed frame, `None` at end of input) and
/// `write` sends one JSON text. Returns after end of input once in-flight
/// requests finished; pending server-to-client requests fail at end of input.
async fn McpServer::serve_frames(
  self : McpServer,
  recv : async () -> Result[String, McpError]?,
  write : (String) -> Unit,
) -> Unit {
  let out = (msg : JsonRpcMessage) => write(msg.to_text())
  let session = self.open_session(None, out)
  defer self.close_session(session)
  @async.with_task_group(tg => {
    while recv() is Some(frame) {
      match frame {
        Ok(text) =>
          session.receive_text(text, tg, out, j => write(j.stringify()))
        Err(e) => out(ErrorResponse(id=None, error=e))
      }
    }
    session.fail_pending("MCP client closed the connection")
  })
}

///|
/// Default maximum size of one NDJSON message (16 MiB, Effect's client limit).
pub const DEFAULT_MAX_MESSAGE_SIZE : Int32 = 16777216

///|
/// Splits a byte stream into UTF-8 lines without breaking multi-byte characters.
priv struct LineSplitter {
  buf : Buffer
  max : Int32
  mut overflow : Bool
}

///|
fn LineSplitter::new(max : Int32) -> LineSplitter {
  { buf: Buffer(), max, overflow: false, }
}

///|
fn LineSplitter::take(self : LineSplitter) -> Result[String, McpError]? {
  if self.overflow {
    self.overflow = false
    self.buf.reset()
    return None
  }
  let bytes = self.buf.to_bytes()
  self.buf.reset()
  let len = if bytes.length() > 0 && bytes[bytes.length() - 1] == b'\r' {
    bytes.length() - 1
  } else {
    bytes.length()
  }
  let decoded = @utf8.decode(bytes[:len]) catch {
    _ => return Some(Err(McpError::parse_error()))
  }
  // `TextDecoder` drops a leading UTF-8 BOM, so strip one per decoded line.
  let text = if decoded.has_prefix("\u{FEFF}") {
    decoded[1:].to_owned()
  } else {
    decoded
  }
  if text.trim().is_empty() {
    None
  } else {
    Some(Ok(text))
  }
}

///|
fn LineSplitter::push(
  self : LineSplitter,
  chunk : BytesView,
) -> Array[Result[String, McpError]] {
  let out = []
  for b in chunk {
    if b == b'\n' {
      if self.take() is Some(r) {
        out.push(r)
      }
    } else if !self.overflow {
      self.buf.write_byte(b)
      if self.buf.length() > self.max {
        self.overflow = true
        self.buf.reset()
        out.push(
          Err(
            McpError::invalid_request(
              "Message exceeds the maximum size of \{self.max} bytes",
            ),
          ),
        )
      }
    }
  }
  out
}

///|
/// Serve one client over newline-delimited JSON-RPC byte streams (the MCP stdio
/// framing). Returns when `input` ends and in-flight requests completed.
pub async fn[E, E2] McpServer::serve_ndjson(
  self : McpServer,
  input : @Stream.Stream[Bytes, E],
  output : @Stream.Sink[Unit, Bytes, E2],
  max_message_size~ : Int32 = DEFAULT_MAX_MESSAGE_SIZE,
) -> Unit {
  let out_q : @async.Queue[Bytes?] = @async.Queue(kind=Unbounded)
  let in_q : @async.Queue[Result[String, McpError]?] = @async.Queue(
    kind=Blocking(64),
  )
  let write = (text : String) => {
    ignore(out_q.try_put(Some(@utf8.encode(text + "\n"))) catch { _ => false })
  }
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
  @async.with_task_group(tg => {
    let writer = tg.spawn(allow_failure=true, async fn() {
      ignore(out_stream.run(output))
    })
    tg.spawn_bg(allow_failure=true, async fn() {
      let mut eof_sent = false
      defer (if !eof_sent { ignore(in_q.try_put(None) catch { _ => false }) })
      let splitter = LineSplitter::new(max_message_size)
      ignore(
        input.run_for_each(async fn(chunk) {
          for frame in splitter.push(chunk) {
            in_q.put(Some(frame))
          }
          Success(())
        }),
      )
      if splitter.take() is Some(frame) {
        in_q.put(Some(frame))
      }
      in_q.put(None)
      eof_sent = true
    })
    self.serve_frames(async fn() { in_q.get() }, write)
    ignore(out_q.try_put(None) catch { _ => false })
    writer.wait() catch {
      _ => ()
    }
  })
}

///|
/// Serve one client over the process's stdin/stdout (MCP stdio transport,
/// Effect `McpServer.layerStdio`). Returns at end of stdin.
pub async fn McpServer::run_stdio(
  self : McpServer,
  stdio? : @Platform.Stdio,
  max_message_size~ : Int32 = DEFAULT_MAX_MESSAGE_SIZE,
) -> Unit {
  let io = stdio.unwrap_or(@Platform.Stdio::live())
  self.serve_ndjson(io.stdin(), io.stdout(), max_message_size~)
}

///|
fn Session::apply_stateless_profile(self : Session, meta : Json?) -> Unit {
  guard meta is Some(Object(m)) else { return }
  if m.get("io.modelcontextprotocol/clientCapabilities") is Some(j) {
    self.client_capabilities = ClientCapabilities::from_json(j) catch {
      _ => self.client_capabilities
    }
  }
  if m.get("io.modelcontextprotocol/clientInfo") is Some(j) {
    self.client_info = Some(Implementation::from_json(j) catch { _ => return })
  }
}

///|
async fn McpServer::listed_resources(
  self : McpServer,
  ctx : McpServerContext,
) -> Array[Resource] raise McpError {
  let out : Array[Resource] = []
  for entry in self.resources.values() {
    let stack = middleware_for(self.global_middleware[:], entry.middleware[:])
    let options = list_options(ctx, "resources/list", entry.descriptor.uri)
    if is_visible(stack[:], options) {
      out.push(entry.descriptor)
    }
  }
  out
}

///|
async fn McpServer::listed_templates(
  self : McpServer,
  ctx : McpServerContext,
) -> Array[ResourceTemplate] raise McpError {
  let out : Array[ResourceTemplate] = []
  for entry in self.templates.values() {
    let stack = middleware_for(self.global_middleware[:], entry.middleware[:])
    let options = list_options(
      ctx,
      "resources/templates/list",
      entry.descriptor.uri_template,
    )
    if is_visible(stack[:], options) {
      out.push(entry.descriptor)
    }
  }
  out
}

///|
async fn McpServer::listed_prompts(
  self : McpServer,
  ctx : McpServerContext,
) -> Array[Prompt] raise McpError {
  let out : Array[Prompt] = []
  for entry in self.prompts.values() {
    let stack = middleware_for(self.global_middleware[:], entry.middleware[:])
    let options = list_options(ctx, "prompts/list", entry.descriptor.name)
    if is_visible(stack[:], options) {
      out.push(entry.descriptor)
    }
  }
  out
}

///|
fn McpServer::find_skill(self : McpServer, uri : String) -> SkillRecord? {
  for rec in self.skills {
    if rec.skill.entry.uri == uri {
      return Some(rec)
    }
  }
  None
}

///|
async fn McpServer::read_skill_directory(
  self : McpServer,
  uri : String,
  ctx : McpServerContext,
) -> Array[SkillDirectoryChild] raise McpError {
  for rec in self.skills {
    if rec.skill.directories.get(uri) is Some(children) {
      let stack = middleware_for(self.global_middleware[:], rec.middleware[:])
      let options = list_options(
        ctx,
        "resources/directory/read",
        rec.skill.entry.uri,
      )
      if is_visible(stack[:], options) {
        return children
      }
    }
  }
  raise McpError::invalid_params("Directory '\{uri}' not found")
}
