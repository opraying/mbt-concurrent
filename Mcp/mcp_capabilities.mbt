/// - **Overlay**: builder-values — MCP capability negotiation, initialize payloads and notifications (Effect McpSchema).

///|
/// Client sampling capability; `context` and `tools` gate `includeContext`
/// and sampling tools (Effect `McpSchema.ClientCapabilities.sampling`).
#derive(Eq, @debug.Debug)
pub(all) struct SamplingCapability {
  context : Bool
  tools : Bool
}

///|
/// Client elicitation capability; an empty object means `form` only.
#derive(Eq, @debug.Debug)
pub(all) struct ElicitationCapability {
  form : Bool
  url : Bool
}

///|
/// Capabilities a client advertises in `initialize`
/// (Effect `McpSchema.ClientCapabilities`).
#derive(Eq, @debug.Debug)
pub(all) struct ClientCapabilities {
  roots : Bool
  roots_list_changed : Bool
  sampling : SamplingCapability?
  elicitation : ElicitationCapability?
  experimental : Json?
}

///|
/// Build `ClientCapabilities` (all features off by default).
pub fn ClientCapabilities::make(
  roots~ : Bool = false,
  roots_list_changed~ : Bool = false,
  sampling? : SamplingCapability,
  elicitation? : ElicitationCapability,
  experimental? : Json,
) -> ClientCapabilities {
  { roots, roots_list_changed, sampling, elicitation, experimental, }
}

///|
/// Encode as an MCP `ClientCapabilities` object.
pub fn ClientCapabilities::to_json(self : ClientCapabilities) -> Json {
  let m : Map[String, Json] = Map([])
  set_json(m, "experimental", self.experimental)
  if self.roots {
    let r : Map[String, Json] = Map([])
    if self.roots_list_changed {
      r["listChanged"] = Json::boolean(true)
    }
    m["roots"] = Json::object(r)
  }
  if self.sampling is Some(s) {
    let o : Map[String, Json] = Map([])
    if s.context {
      o["context"] = empty_object()
    }
    if s.tools {
      o["tools"] = empty_object()
    }
    m["sampling"] = Json::object(o)
  }
  if self.elicitation is Some(e) {
    let o : Map[String, Json] = Map([])
    if e.form {
      o["form"] = empty_object()
    }
    if e.url {
      o["url"] = empty_object()
    }
    m["elicitation"] = Json::object(o)
  }
  Json::object(m)
}

///|
/// Decode an MCP `ClientCapabilities` object.
pub fn ClientCapabilities::from_json(
  json : Json,
) -> ClientCapabilities raise McpError {
  let w = "client capabilities"
  let m = expect_object(json, w)
  let roots = opt_object(m, "roots", w)
  let sampling = match opt_object(m, "sampling", w) {
    None => None
    Some(s) =>
      Some({ context: s.contains("context"), tools: s.contains("tools"), })
  }
  let elicitation = match opt_object(m, "elicitation", w) {
    None => None
    Some(e) => {
      let url = e.contains("url")
      Some({ form: e.contains("form") || !url, url, })
    }
  }
  {
    roots: roots is Some(_),
    roots_list_changed: match roots {
      Some(r) => opt_bool(r, "listChanged", w).unwrap_or(false)
      None => false
    },
    sampling,
    elicitation,
    experimental: opt_object_json(m, "experimental", w),
  }
}

///|
/// Capabilities a server advertises in its `initialize` result
/// (Effect `McpSchema.ServerCapabilities`).
#derive(Eq, @debug.Debug)
pub(all) struct ServerCapabilities {
  logging : Bool
  completions : Bool
  prompts : Bool
  prompts_list_changed : Bool
  resources : Bool
  resources_subscribe : Bool
  resources_list_changed : Bool
  tools : Bool
  tools_list_changed : Bool
  experimental : Json?
  extensions : Json?
}

///|
/// Build `ServerCapabilities` (all features off by default).
pub fn ServerCapabilities::make(
  logging~ : Bool = false,
  completions~ : Bool = false,
  prompts~ : Bool = false,
  prompts_list_changed~ : Bool = false,
  resources~ : Bool = false,
  resources_subscribe~ : Bool = false,
  resources_list_changed~ : Bool = false,
  tools~ : Bool = false,
  tools_list_changed~ : Bool = false,
  experimental? : Json,
  extensions? : Json,
) -> ServerCapabilities {
  {
    logging,
    completions,
    prompts,
    prompts_list_changed,
    resources,
    resources_subscribe,
    resources_list_changed,
    tools,
    tools_list_changed,
    experimental,
    extensions,
  }
}

///|
/// Encode as an MCP `ServerCapabilities` object.
pub fn ServerCapabilities::to_json(self : ServerCapabilities) -> Json {
  let m : Map[String, Json] = Map([])
  set_json(m, "extensions", self.extensions)
  set_json(m, "experimental", self.experimental)
  // Key order follows Effect's encoder.
  if self.logging {
    m["logging"] = empty_object()
  }
  if self.prompts {
    m["prompts"] = Json::object({
      "listChanged": Json::boolean(self.prompts_list_changed),
    })
  }
  if self.resources {
    m["resources"] = Json::object({
      "subscribe": Json::boolean(self.resources_subscribe),
      "listChanged": Json::boolean(self.resources_list_changed),
    })
  }
  if self.tools {
    m["tools"] = Json::object({
      "listChanged": Json::boolean(self.tools_list_changed),
    })
  }
  if self.completions {
    m["completions"] = empty_object()
  }
  Json::object(m)
}

///|
/// Decode an MCP `ServerCapabilities` object.
pub fn ServerCapabilities::from_json(
  json : Json,
) -> ServerCapabilities raise McpError {
  let w = "server capabilities"
  let m = expect_object(json, w)
  let prompts = opt_object(m, "prompts", w)
  let resources = opt_object(m, "resources", w)
  let tools = opt_object(m, "tools", w)
  fn flag(o : Map[String, Json]?, key : String) -> Bool raise McpError {
    match o {
      Some(x) => opt_bool(x, key, w).unwrap_or(false)
      None => false
    }
  }

  {
    logging: opt_object(m, "logging", w) is Some(_),
    completions: opt_object(m, "completions", w) is Some(_),
    prompts: prompts is Some(_),
    prompts_list_changed: flag(prompts, "listChanged"),
    resources: resources is Some(_),
    resources_subscribe: flag(resources, "subscribe"),
    resources_list_changed: flag(resources, "listChanged"),
    tools: tools is Some(_),
    tools_list_changed: flag(tools, "listChanged"),
    experimental: opt_object_json(m, "experimental", w),
    extensions: opt_object_json(m, "extensions", w),
  }
}

///|
/// `initialize` request parameters (Effect `McpSchema.Initialize` payload).
#derive(Eq, @debug.Debug)
pub(all) struct InitializeRequest {
  protocol_version : String
  capabilities : ClientCapabilities
  client_info : Implementation
}

///|
/// Encode as `initialize` params.
pub fn InitializeRequest::to_json(self : InitializeRequest) -> Json {
  Json::object({
    "protocolVersion": Json::string(self.protocol_version),
    "capabilities": self.capabilities.to_json(),
    "clientInfo": self.client_info.to_json(),
  })
}

///|
/// Decode `initialize` params.
pub fn InitializeRequest::from_json(
  json : Json,
) -> InitializeRequest raise McpError {
  let w = "initialize request"
  let m = expect_object(json, w)
  {
    protocol_version: req_string(m, "protocolVersion", w),
    capabilities: ClientCapabilities::from_json(req_field(m, "capabilities", w)),
    client_info: Implementation::from_json(req_field(m, "clientInfo", w)),
  }
}

///|
/// `initialize` result (Effect `McpSchema.InitializeResult`).
#derive(Eq, @debug.Debug)
pub(all) struct InitializeResult {
  protocol_version : String
  capabilities : ServerCapabilities
  server_info : Implementation
  instructions : String?
}

///|
/// Encode as the `initialize` result.
pub fn InitializeResult::to_json(self : InitializeResult) -> Json {
  let m : Map[String, Json] = {
    "protocolVersion": Json::string(self.protocol_version),
    "capabilities": self.capabilities.to_json(),
    "serverInfo": self.server_info.to_json(),
  }
  set_string(m, "instructions", self.instructions)
  Json::object(m)
}

///|
/// Decode the `initialize` result.
pub fn InitializeResult::from_json(
  json : Json,
) -> InitializeResult raise McpError {
  let w = "initialize result"
  let m = expect_object(json, w)
  {
    protocol_version: req_string(m, "protocolVersion", w),
    capabilities: ServerCapabilities::from_json(req_field(m, "capabilities", w)),
    server_info: Implementation::from_json(req_field(m, "serverInfo", w)),
    instructions: opt_string(m, "instructions", w),
  }
}

///|
/// An MCP notification in either direction (Effect `McpSchema`
/// `*Notification` classes). Unknown methods are kept as `Custom`.
#derive(Eq, @debug.Debug)
pub(all) enum McpNotification {
  Initialized
  Cancelled(request_id~ : @Rpc.RequestId, reason~ : String?)
  Progress(
    progress_token~ : Json,
    progress~ : Double,
    total~ : Double?,
    message~ : String?,
  )
  LoggingMessage(level~ : LoggingLevel, logger~ : String?, data~ : Json)
  ResourceUpdated(uri~ : String)
  ResourceListChanged
  ToolListChanged
  PromptListChanged
  RootsListChanged
  ElicitationComplete(elicitation_id~ : String)
  Custom(method_name~ : String, params~ : Json?)
}

///|
/// The JSON-RPC method name.
pub fn McpNotification::method_name(self : McpNotification) -> String {
  match self {
    Initialized => "notifications/initialized"
    Cancelled(..) => "notifications/cancelled"
    Progress(..) => "notifications/progress"
    LoggingMessage(..) => "notifications/message"
    ResourceUpdated(..) => "notifications/resources/updated"
    ResourceListChanged => "notifications/resources/list_changed"
    ToolListChanged => "notifications/tools/list_changed"
    PromptListChanged => "notifications/prompts/list_changed"
    RootsListChanged => "notifications/roots/list_changed"
    ElicitationComplete(..) => "notifications/elicitation/complete"
    Custom(method_name~, ..) => method_name
  }
}

///|
/// The JSON-RPC `params` (absent for parameterless notifications).
pub fn McpNotification::params(self : McpNotification) -> Json? {
  match self {
    ResourceListChanged | ToolListChanged | PromptListChanged =>
      // Effect sends these with an empty `params` object.
      Some(Json::object({}))
    Initialized | RootsListChanged => None
    Cancelled(request_id~, reason~) => {
      let m : Map[String, Json] = {
        "requestId": request_id_to_json(request_id),
      }
      set_string(m, "reason", reason)
      Some(Json::object(m))
    }
    Progress(progress_token~, progress~, total~, message~) => {
      let m : Map[String, Json] = {
        "progressToken": progress_token,
        "progress": Json::number(progress),
      }
      set_double(m, "total", total)
      set_string(m, "message", message)
      Some(Json::object(m))
    }
    LoggingMessage(level~, logger~, data~) => {
      let m : Map[String, Json] = { "level": level.to_json() }
      set_string(m, "logger", logger)
      m["data"] = data
      Some(Json::object(m))
    }
    ResourceUpdated(uri~) => Some(Json::object({ "uri": Json::string(uri) }))
    ElicitationComplete(elicitation_id~) =>
      Some(Json::object({ "elicitationId": Json::string(elicitation_id) }))
    Custom(params~, ..) => params
  }
}

///|
/// Decode a notification from its JSON-RPC method and params.
pub fn McpNotification::from_message(
  method_name : String,
  params : Json?,
) -> McpNotification raise McpError {
  let w = method_name
  let obj = () => expect_object(params.unwrap_or(empty_object()), w)
  match method_name {
    "notifications/initialized" => Initialized
    "notifications/cancelled" => {
      let m = obj()
      Cancelled(
        request_id=request_id_from_json(req_field(m, "requestId", w)),
        reason=opt_string(m, "reason", w),
      )
    }
    "notifications/progress" => {
      let m = obj()
      let token = req_field(m, "progressToken", w)
      guard token is (String(_) | Number(_, ..)) else {
        raise decode_error(w, "progressToken", "a string or number")
      }
      Progress(
        progress_token=token,
        progress=req_double(m, "progress", w),
        total=opt_double(m, "total", w),
        message=opt_string(m, "message", w),
      )
    }
    "notifications/message" => {
      let m = obj()
      LoggingMessage(
        level=LoggingLevel::from_json(req_field(m, "level", w)),
        logger=opt_string(m, "logger", w),
        data=req_field(m, "data", w),
      )
    }
    "notifications/resources/updated" =>
      ResourceUpdated(uri=req_string(obj(), "uri", w))
    "notifications/resources/list_changed" => ResourceListChanged
    "notifications/tools/list_changed" => ToolListChanged
    "notifications/prompts/list_changed" => PromptListChanged
    "notifications/roots/list_changed" => RootsListChanged
    "notifications/elicitation/complete" =>
      ElicitationComplete(elicitation_id=req_string(obj(), "elicitationId", w))
    _ => Custom(method_name~, params~)
  }
}

///|
/// Encode a JSON-RPC request id (`string | number`).
fn request_id_to_json(id : @Rpc.RequestId) -> Json {
  match id {
    Numeric(n) => json_int64(n)
    Text(s) => Json::string(s)
  }
}

///|
/// Decode a JSON-RPC request id (`string | integer`).
fn is_int64_request_id(n : Double) -> Bool {
  !n.is_nan() &&
  !n.is_inf() &&
  n == n.floor() &&
  n >= -9223372036854775808.0 &&
  n <= 9223372036854774784.0
}

///|
fn request_id_from_json(json : Json) -> @Rpc.RequestId raise McpError {
  match json {
    String(s) => Text(s)
    Number(n, ..) if is_int64_request_id(n) => Numeric(n.to_int64())
    _ => raise McpError::invalid_request("Invalid Request")
  }
}
