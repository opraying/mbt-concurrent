/// - **Overlay**: sum-view — MCP protocol revisions, JSON-RPC 2.0 envelopes and per-revision wire projection (Effect McpProtocol).

///|
/// A dated MCP protocol revision supported by this SDK (Effect
/// `McpProtocol.v2024_11_05` .. `v2026_07_28`). The ordering is chronological.
/// `V2026_07_28` is the stateless revision; `all()` / `latest()` stay on the
/// latest stateful revision so default servers do not opt into it.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum ProtocolVersion {
  V2024_11_05
  V2025_03_26
  V2025_06_18
  V2025_11_25
  V2026_07_28
}

///|
/// The latest stateful revision (`2025-11-25`). The stateless
/// `2026-07-28` draft is opt-in via `v2026_07_28()`.
pub fn ProtocolVersion::latest() -> ProtocolVersion {
  V2025_11_25
}

///|
/// Effect `McpProtocol.v2024_11_05`.
pub fn ProtocolVersion::v2024_11_05() -> ProtocolVersion {
  V2024_11_05
}

///|
/// Effect `McpProtocol.v2025_03_26`.
pub fn ProtocolVersion::v2025_03_26() -> ProtocolVersion {
  V2025_03_26
}

///|
/// Effect `McpProtocol.v2025_06_18`.
pub fn ProtocolVersion::v2025_06_18() -> ProtocolVersion {
  V2025_06_18
}

///|
/// Effect `McpProtocol.v2025_11_25`.
pub fn ProtocolVersion::v2025_11_25() -> ProtocolVersion {
  V2025_11_25
}

///|
/// Effect `McpProtocol.v2026_07_28` (stateless, request-scoped).
pub fn ProtocolVersion::v2026_07_28() -> ProtocolVersion {
  V2026_07_28
}

///|
/// Whether this revision uses request-scoped metadata instead of
/// initialization and server-managed sessions (Effect `StatelessRuntimeDescriptor`).
pub fn ProtocolVersion::is_stateless(self : ProtocolVersion) -> Bool {
  self is V2026_07_28
}

///|
/// Every supported stateful revision, newest first (the default server
/// preference order). Does not include the opt-in stateless `2026-07-28`.
pub fn ProtocolVersion::all() -> Array[ProtocolVersion] {
  [V2025_11_25, V2025_06_18, V2025_03_26, V2024_11_05]
}

///|
/// The wire string, e.g. `"2025-11-25"`.
pub fn ProtocolVersion::to_string(self : ProtocolVersion) -> String {
  match self {
    V2024_11_05 => "2024-11-05"
    V2025_03_26 => "2025-03-26"
    V2025_06_18 => "2025-06-18"
    V2025_11_25 => "2025-11-25"
    V2026_07_28 => "2026-07-28"
  }
}

///|
/// Render as the wire string.
pub impl Show for ProtocolVersion with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Parse a wire revision string.
pub fn ProtocolVersion::parse(s : StringView) -> ProtocolVersion? {
  match s {
    "2024-11-05" => Some(V2024_11_05)
    "2025-03-26" => Some(V2025_03_26)
    "2025-06-18" => Some(V2025_06_18)
    "2025-11-25" => Some(V2025_11_25)
    "2026-07-28" => Some(V2026_07_28)
    _ => None
  }
}

///|
/// Server-side negotiation (Effect `selectStatefulProtocol`): the client's
/// requested revision when the server supports it, otherwise the server's
/// first (preferred) revision.
pub fn ProtocolVersion::negotiate(
  requested : StringView,
  supported : ArrayView[ProtocolVersion],
) -> ProtocolVersion {
  match ProtocolVersion::parse(requested) {
    Some(v) if supported.contains(v) => v
    _ =>
      match supported {
        [first, ..] => first
        [] => V2025_11_25
      }
  }
}

///|
/// `initialize` negotiation: only stateful revisions participate, matching
/// Effect `selectStatefulProtocol`.
pub fn ProtocolVersion::negotiate_stateful(
  requested : StringView,
  supported : ArrayView[ProtocolVersion],
) -> ProtocolVersion? {
  let stateful = []
  for v in supported {
    if !v.is_stateless() {
      stateful.push(v)
    }
  }
  guard stateful.length() > 0 else { return None }
  Some(ProtocolVersion::negotiate(requested, stateful[:]))
}

///|
/// Whether JSON-RPC batches are accepted (only `2025-03-26`).
pub fn ProtocolVersion::accepts_batches(self : ProtocolVersion) -> Bool {
  self is V2025_03_26
}

///|
/// Whether streamable HTTP requires the `MCP-Protocol-Version` header
/// (`2025-06-18` and later).
pub fn ProtocolVersion::requires_version_header(self : ProtocolVersion) -> Bool {
  // Effect's 2026-07-28 transport does not set `requiresVersionHeader`.
  self >= V2025_06_18 && !(self is V2026_07_28)
}

///|
/// Whether `notifications/progress` may carry `message` (`2025-03-26` and later).
pub fn ProtocolVersion::supports_progress_message(
  self : ProtocolVersion,
) -> Bool {
  self >= V2025_03_26
}

///|
/// Whether elicitation exists in this revision (`2025-06-18` and later).
pub fn ProtocolVersion::supports_elicitation(self : ProtocolVersion) -> Bool {
  self >= V2025_06_18
}

///|
/// Whether tool input and execution errors are reported as `isError` tool
/// results (`2025-11-25`) rather than JSON-RPC errors (earlier revisions).
pub fn ProtocolVersion::tool_errors_as_results(self : ProtocolVersion) -> Bool {
  self >= V2025_11_25
}

///|
/// A JSON-RPC 2.0 message as used by MCP (no batches, no `null` request ids).
#derive(Eq, @debug.Debug)
pub(all) enum JsonRpcMessage {
  Request(id~ : @Rpc.RequestId, method_name~ : String, params~ : Json?)
  Notification(method_name~ : String, params~ : Json?)
  Response(id~ : @Rpc.RequestId, result~ : Json)
  ErrorResponse(id~ : @Rpc.RequestId?, error~ : McpError)
}

///|
/// Surrogate string ids standing in for non-integer numeric request ids (for
/// example `1.5`), mapped to the raw JSON id. An entry lives from decoding the
/// request until its response is encoded.
let fractional_wire_ids : Map[String, Json] = Map([])

///|
let fractional_wire_seq : Ref[Int64] = Ref(0)

///|
/// The raw id to write instead of a surrogate while encoding the response of
/// the fractional request it stands for. It is only set by
/// `with_fractional_response_id` around the synchronous encoding of that one
/// response, so a client string id that happens to equal a surrogate is never
/// rewritten.
let fractional_encoding_raw : Ref[Json?] = Ref(None)

///|
/// A surrogate string id for a non-integer numeric id: U+0000, a marker and a
/// counter that differs for every request.
fn fractional_id_surrogate(raw : Json) -> String {
  fractional_wire_seq.val = fractional_wire_seq.val + 1L
  let s = "\u{0}mcp-fractional-id:\{fractional_wire_seq.val}"
  fractional_wire_ids[s] = raw
  s
}

///|
/// Drop a surrogate id that no response will encode (for example the raw id
/// kept for error responses of a request that was answered normally).
fn release_fractional_id(id : @Rpc.RequestId?) -> Unit {
  match id {
    Some(Text(s)) => ignore(fractional_wire_ids.remove(s))
    _ => ()
  }
}

///|
/// The surrogate carried by a decoded request, if its id is one.
fn fractional_surrogate_of(id : @Rpc.RequestId?) -> String? {
  match id {
    Some(Text(s)) if fractional_wire_ids.contains(s) => Some(s)
    _ => None
  }
}

///|
/// Run `f` (which encodes and writes one outgoing message) with the raw id of
/// `surrogate` restored in responses. Does nothing when `surrogate` is `None`.
fn[A] with_fractional_response_id(surrogate : String?, f : () -> A) -> A {
  guard surrogate is Some(s) && fractional_wire_ids.get(s) is Some(raw) else {
    return f()
  }
  let previous = fractional_encoding_raw.val
  fractional_encoding_raw.val = Some(raw)
  let result = f()
  fractional_encoding_raw.val = previous
  ignore(fractional_wire_ids.remove(s))
  result
}

///|
/// Encode a response id, restoring a non-integer numeric id when encoding the
/// response of the fractional request that owns the surrogate.
fn response_id_to_json(id : @Rpc.RequestId) -> Json {
  match (id, fractional_encoding_raw.val) {
    (Text(s), Some(raw)) if fractional_wire_ids.contains(s) => raw
    _ => request_id_to_json(id)
  }
}

///|
/// Encode one batch response, restoring a non-integer numeric request id.
fn batch_response_to_json(msg : JsonRpcMessage) -> Json {
  let surrogate = match msg {
    Response(id~, ..) => fractional_surrogate_of(Some(id))
    ErrorResponse(id~, ..) => fractional_surrogate_of(id)
    Notification(..) | Request(..) => None
  }
  with_fractional_response_id(surrogate, () => msg.to_json())
}

///|
/// If `json` is a request whose id is a non-integer number, return a copy with
/// that id replaced by a surrogate string id.
fn with_fractional_id_surrogate(json : Json) -> Json {
  guard json is Object(m) else { return json }
  guard m.get("method") is Some(String(_)) else { return json }
  guard m.get("id") is Some(Number(n, ..)) else { return json }
  if n.is_nan() || n.is_inf() || is_int64_request_id(n) {
    return json
  }
  let out : Map[String, Json] = Map([])
  for k, v in m {
    out[k] = v
  }
  out["id"] = Json::string(fractional_id_surrogate(Json::number(n)))
  Json::object(out)
}

///|
/// Encode as a JSON-RPC 2.0 object (`"jsonrpc": "2.0"`).
pub fn JsonRpcMessage::to_json(self : JsonRpcMessage) -> Json {
  let m : Map[String, Json] = { "jsonrpc": Json::string("2.0") }
  match self {
    Request(id~, method_name~, params~) => {
      m["id"] = request_id_to_json(id)
      m["method"] = Json::string(method_name)
      set_json(m, "params", params)
    }
    Notification(method_name~, params~) => {
      m["method"] = Json::string(method_name)
      set_json(m, "params", params)
    }
    Response(id~, result~) => {
      m["id"] = response_id_to_json(id)
      m["result"] = result
    }
    ErrorResponse(id~, error~) => {
      m["id"] = match id {
        Some(i) => response_id_to_json(i)
        None => Json::null()
      }
      m["error"] = error.to_json()
    }
  }
  Json::object(m)
}

///|
/// Decode one JSON-RPC 2.0 message. Anything that is not a well-formed request,
/// notification or response raises `InvalidRequest("Invalid Request")`.
pub fn JsonRpcMessage::from_json(json : Json) -> JsonRpcMessage raise McpError {
  let invalid = McpError::invalid_request("Invalid Request")
  guard json is Object(m) else { raise invalid }
  // Like Effect, the "jsonrpc" member is not validated on input.
  let params = match m.get("params") {
    None => None
    // Scalar `params` are kept so the method handler can reject them with
    // -32602 "Invalid method parameters" (unknown methods stay -32601).
    Some(p) => Some(p)
  }
  match m.get("method") {
    Some(String(name)) =>
      match m.get("id") {
        None => Notification(method_name=name, params~)
        Some(String(_) | Number(_, ..) as id) =>
          Request(
            id=request_id_from_json(id) catch { _ => raise invalid },
            method_name=name,
            params~,
          )
        // Like Effect (`request.id ?? ""`), a `null` request id reads as "".
        Some(Null) => Request(id=Text(""), method_name=name, params~)
        Some(_) => raise invalid
      }
    Some(_) => raise invalid
    None => {
      let id = match m.get("id") {
        Some(Null) => None
        Some(String(_) | Number(_, ..) as id) =>
          Some(request_id_from_json(id) catch { _ => raise invalid })
        _ => raise invalid
      }
      match (m.get("result"), m.get("error")) {
        (Some(result), None) =>
          match id {
            Some(id) => Response(id~, result~)
            None => raise invalid
          }
        (None, Some(err)) =>
          ErrorResponse(
            id~,
            error=McpError::from_json(err) catch { _ => raise invalid },
          )
        _ => raise invalid
      }
    }
  }
}

///|
/// Parse JSON-RPC text; malformed JSON raises `ParseError("Parse error")`.
pub fn JsonRpcMessage::parse(
  text : StringView,
) -> JsonRpcMessage raise McpError {
  let json = @json.parse(text) catch { _ => raise McpError::parse_error() }
  JsonRpcMessage::from_json(json)
}

///|
/// Serialize as compact JSON text.
pub fn JsonRpcMessage::to_text(self : JsonRpcMessage) -> String {
  self.to_json().stringify()
}

// ---------------------------------------------------------------------------
// Per-revision projection (Effect internal/mcpProtocol/v20xx_xx_xx.ts)
// ---------------------------------------------------------------------------

///|
fn without(json : Json, keys : ArrayView[String]) -> Json {
  guard json is Object(m) else { return json }
  let out : Map[String, Json] = Map([])
  for k, v in m {
    if !keys.contains(k) {
      out[k] = v
    }
  }
  Json::object(out)
}

///|
fn project_implementation(info : Implementation, v : ProtocolVersion) -> Json {
  match v {
    V2025_11_25 | V2026_07_28 => info.to_json()
    V2025_06_18 =>
      without(info.to_json(), ["description", "websiteUrl", "icons"])
    _ =>
      without(info.to_json(), ["title", "description", "websiteUrl", "icons"])
  }
}

///|
fn project_capabilities(caps : ServerCapabilities, v : ProtocolVersion) -> Json {
  match v {
    V2024_11_05 => without(caps.to_json(), ["completions"])
    _ => caps.to_json()
  }
}

///|
/// Boolean property schemas become `{}` / `{ "not": {} }` for pre-June
/// revisions (Effect `projectLegacyToolInputSchema`).
fn project_legacy_input_schema(schema : Json) -> Json {
  // The dated pre-June `inputSchema` is `{ type, properties?, required? }`;
  // Effect's encoder drops every other member.
  guard schema is Object(src) else { return schema }
  let out : Map[String, Json] = {
    "type": src.get("type").unwrap_or(Json::string("object")),
  }
  match src.get("properties") {
    Some(Object(props)) => {
      let out_props : Map[String, Json] = Map([])
      for k, p in props {
        out_props[k] = match p {
          True => empty_object()
          False => Json::object({ "not": empty_object() })
          other => other
        }
      }
      out["properties"] = Json::object(out_props)
    }
    Some(other) => out["properties"] = other
    None => ()
  }
  if src.get("required") is Some(r) {
    out["required"] = r
  }
  if src.get("$defs") is Some(defs) {
    out["$defs"] = defs
  }
  Json::object(out)
}

///|
fn project_tool(tool : Tool, v : ProtocolVersion) -> Json {
  match v {
    V2024_11_05 => {
      let m : Map[String, Json] = { "name": Json::string(tool.name) }
      set_string(m, "description", tool.description)
      m["inputSchema"] = project_legacy_input_schema(tool.input_schema)
      Json::object(m)
    }
    V2025_03_26 => {
      let m : Map[String, Json] = { "name": Json::string(tool.name) }
      set_string(m, "description", tool.description)
      m["inputSchema"] = project_legacy_input_schema(tool.input_schema)
      if tool.title is Some(_) || tool.annotations is Some(_) {
        let a = tool.annotations.unwrap_or(ToolAnnotations::make())
        m["annotations"] = { ..a, title: tool.title, }.to_json()
      }
      Json::object(m)
    }
    V2025_06_18 => {
      let output_ok = tool.output_schema is Some(Object(o)) &&
        o.get("type") is Some(String("object"))
      let json = without(tool.to_json(), ["icons"])
      if output_ok {
        json
      } else {
        without(json, ["outputSchema"])
      }
    }
    V2025_11_25 | V2026_07_28 => tool.to_json()
  }
}

///|
fn project_resource_contents(c : ResourceContents, v : ProtocolVersion) -> Json {
  if v < V2025_06_18 {
    without(c.to_json(), ["_meta"])
  } else {
    c.to_json()
  }
}

///|
fn unsupported_feature(feature : String, v : ProtocolVersion) -> McpError {
  McpError::invalid_params("\{feature} is not supported by MCP \{v}")
}

///|
fn project_content(
  c : ContentBlock,
  v : ProtocolVersion,
) -> Json raise McpError {
  if v >= V2025_06_18 {
    return match c {
      EmbeddedResource(resource~, ..) =>
        match c.to_json() {
          Object(m) => {
            let out = m.copy()
            out["resource"] = project_resource_contents(resource, v)
            Json::object(out)
          }
          other => other
        }
      ResourceLink(r) if v < V2025_11_25 =>
        without(ResourceLink(r).to_json(), ["icons"])
      _ => c.to_json()
    }
  }
  match c {
    ResourceLink(_) =>
      raise unsupported_feature("resource_link tool content", v)
    AudioContent(..) if v == V2024_11_05 =>
      raise unsupported_feature("audio tool content", v)
    EmbeddedResource(resource~, annotations~, ..) => {
      let m : Map[String, Json] = {
        "type": Json::string("resource"),
        "resource": project_resource_contents(resource, v),
      }
      set_json(m, "annotations", annotations.map(Annotations::to_json))
      Json::object(m)
    }
    _ => without(c.to_json(), ["_meta"])
  }
}

///|
fn project_call_tool_result(
  r : CallToolResult,
  v : ProtocolVersion,
) -> Json raise McpError {
  let m : Map[String, Json] = Map([])
  // Effect's dated CallToolResult schemas put `_meta` first
  set_json(m, "_meta", r.meta)
  // Effect `unwrapStringStructuredContent`: a string result is mirrored as
  // its JSON text; since no revision carries non-object structuredContent,
  // the mirror is unquoted.
  let blocks = match (r.structured_content, r.content) {
    (Some(String(s) as j), [TextContent(text~, annotations~, meta~)]) if text ==
      j.stringify() => [TextContent(text=s, annotations~, meta~)]
    _ => r.content
  }
  let content = Json::array(map_array_view(blocks, c => project_content(c, v)))
  m["content"] = content
  if v >= V2025_06_18 && r.structured_content is Some(Object(_) as s) {
    m["structuredContent"] = s
  }
  set_bool(m, "isError", r.is_error)
  Json::object(m)
}

///|
fn[A] map_array_view(
  xs : Array[A],
  f : (A) -> Json raise McpError,
) -> Array[Json] raise McpError {
  let out = []
  for x in xs {
    out.push(f(x))
  }
  out
}

///|
fn project_resource(r : Resource, v : ProtocolVersion) -> Json {
  match v {
    V2025_11_25 | V2026_07_28 => r.to_json()
    V2025_06_18 => without(r.to_json(), ["icons"])
    _ => without(r.to_json(), ["title", "icons", "_meta"])
  }
}

///|
fn project_resource_template(t : ResourceTemplate, v : ProtocolVersion) -> Json {
  match v {
    V2025_11_25 | V2026_07_28 => t.to_json()
    V2025_06_18 => without(t.to_json(), ["icons"])
    _ => without(t.to_json(), ["title", "icons", "_meta"])
  }
}

///|
fn project_prompt(p : Prompt, v : ProtocolVersion) -> Json {
  match v {
    V2025_11_25 | V2026_07_28 => p.to_json()
    V2025_06_18 => without(p.to_json(), ["icons"])
    _ => {
      let m : Map[String, Json] = { "name": Json::string(p.name) }
      set_string(m, "description", p.description)
      if p.arguments is Some(args) {
        m["arguments"] = Json::array(
          args.map(a => without(a.to_json(), ["title"])),
        )
      }
      Json::object(m)
    }
  }
}

///|
fn project_read_resource_result(
  r : ReadResourceResult,
  v : ProtocolVersion,
) -> Json {
  let m : Map[String, Json] = {
    "contents": Json::array(
      r.contents.map(c => project_resource_contents(c, v)),
    ),
  }
  set_json(m, "_meta", r.meta)
  Json::object(m)
}

///|
fn project_get_prompt_result(
  r : GetPromptResult,
  v : ProtocolVersion,
) -> Json raise McpError {
  let m : Map[String, Json] = Map([])
  set_string(m, "description", r.description)
  m["messages"] = Json::array(
    map_array_view(r.messages, msg => {
      Json::object({
        "role": msg.role.to_json(),
        "content": project_content(msg.content, v),
      })
    }),
  )
  set_json(m, "_meta", r.meta)
  Json::object(m)
}

///|
fn project_notification(
  n : McpNotification,
  v : ProtocolVersion,
) -> McpNotification? {
  match n {
    Progress(progress_token~, progress~, total~, message=Some(_)) if !v.supports_progress_message() =>
      Some(Progress(progress_token~, progress~, total~, message=None))
    ElicitationComplete(..) if v < V2025_11_25 => None
    other => Some(other)
  }
}

///|
/// Stamp a 2026-07-28 result with `resultType: "complete"` and
/// `io.modelcontextprotocol/serverInfo` in `_meta`.
fn stamp_stateless_result(
  json : Json,
  info : Implementation,
  v : ProtocolVersion,
) -> Json {
  guard v is V2026_07_28 else { return json }
  guard json is Object(m) else { return json }
  let out = m.copy()
  out["resultType"] = Json::string("complete")
  let meta : Map[String, Json] = match out.get("_meta") {
    Some(Object(mm)) => mm.copy()
    _ => Map([])
  }
  meta["io.modelcontextprotocol/serverInfo"] = project_implementation(info, v)
  out["_meta"] = Json::object(meta)
  Json::object(out)
}
