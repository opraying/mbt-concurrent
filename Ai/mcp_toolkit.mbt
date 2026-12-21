/// - **Overlay**: higher-order — Effect-v4 `McpClient.toolkit` binding MCP tools into an AI toolkit.

///|
/// How an MCP tool call result is returned to the caller/model (Effect
/// `McpClient.toolkit` `resultMode`).
#derive(Eq, @debug.Debug)
pub(all) enum McpToolkitResultMode {
  /// Extract text from text, text-resource, and resource-link blocks (or
  /// stringify `structuredContent` when `content` is empty). Fails with
  /// `UnsupportedError` on binary/image/audio content.
  Text
  /// Return the full `CallToolResult` JSON and attach `toModelOutput` parts.
  Complete
}

///|
/// Options for `mcp_client_toolkit` / `McpToolkit::from_client` (Effect 4.2.0
/// `McpClient.toolkit` options).
pub(all) struct McpToolkitOptions {
  prefix : String
  tools : Array[@Mcp.Tool]?
  result_mode : McpToolkitResultMode
  failure_mode : FailureMode
  timeout : @Concurrent.Duration?
  trust_annotations : Bool
  transform_tool : ((Tool, @Mcp.Tool) -> Tool)?
}

///|
/// Default `McpToolkitOptions`: empty prefix, live tool discovery, text result
/// mode, error failure mode, no timeout, untrusted annotations, no transform.
pub fn McpToolkitOptions::default() -> McpToolkitOptions {
  {
    prefix: "",
    tools: None,
    result_mode: Text,
    failure_mode: Error,
    timeout: None,
    trust_annotations: false,
    transform_tool: None,
  }
}

///|
/// Construct `McpToolkitOptions` with named overrides.
pub fn McpToolkitOptions::make(
  prefix~ : String = "",
  tools? : ArrayView[@Mcp.Tool],
  result_mode~ : McpToolkitResultMode = Text,
  failure_mode~ : FailureMode = Error,
  timeout? : @Concurrent.Duration,
  trust_annotations~ : Bool = false,
  transform_tool? : (Tool, @Mcp.Tool) -> Tool,
) -> McpToolkitOptions {
  {
    prefix,
    tools: tools.map(ts => ts.to_owned()),
    result_mode,
    failure_mode,
    timeout,
    trust_annotations,
    transform_tool,
  }
}

///|
/// A toolkit of remote MCP tools bound to an `@Mcp.McpClient` (Effect
/// `McpClient.toolkit`).
pub struct McpToolkit {
  priv tools : Map[String, Tool]
  priv descriptors : Map[String, @Mcp.Tool]
  priv handlers : Map[
    String,
    async (Json, HandlerContext) -> HandlerResult raise AiError,
  ]
}

///|
fn is_valid_mcp_model_tool_name(name : String) -> Bool {
  let len = name.length()
  if len == 0 || len > 64 {
    return false
  }
  for c in name {
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '_' ||
      c == '-'
    if !ok {
      return false
    }
  }
  true
}

///|
fn resource_link_text(link : @Mcp.Resource) -> String {
  let label = link.title.unwrap_or(link.name)
  match link.description {
    Some(desc) => "\{label}: \{link.uri}\n\{desc}"
    None => "\{label}: \{link.uri}"
  }
}

///|
/// Convert an MCP `CallToolResult` into plain text (Effect `McpClient`
/// `toText`). Rejects image, audio, binary embedded resources, and other
/// non-text blocks with `UnsupportedError`.
pub fn mcp_result_to_text(
  result : @Mcp.CallToolResult,
) -> String raise @Mcp.McpClientError {
  let parts : Array[String] = []
  for block in result.content {
    match block {
      TextContent(text~, ..) => parts.push(text)
      ResourceLink(link) => parts.push(resource_link_text(link))
      EmbeddedResource(resource~, ..) =>
        match resource {
          TextResourceContents(text~, ..) => parts.push(text)
          BlobResourceContents(..) =>
            raise @Mcp.McpClientError(
              reason=UnsupportedError(
                description="MCP binary resources requires an application text converter",
              ),
            )
        }
      ImageContent(..) =>
        raise @Mcp.McpClientError(
          reason=UnsupportedError(
            description="MCP image content requires an application text converter",
          ),
        )
      AudioContent(..) =>
        raise @Mcp.McpClientError(
          reason=UnsupportedError(
            description="MCP audio content requires an application text converter",
          ),
        )
      ToolUseContent(..) =>
        raise @Mcp.McpClientError(
          reason=UnsupportedError(
            description="MCP tool_use content requires an application text converter",
          ),
        )
      ToolResultContent(..) =>
        raise @Mcp.McpClientError(
          reason=UnsupportedError(
            description="MCP tool_result content requires an application text converter",
          ),
        )
    }
  }
  if parts.is_empty() {
    match result.structured_content {
      Some(sc) => sc.stringify()
      None => ""
    }
  } else {
    parts.join("\n")
  }
}

///|
/// Convert an MCP `CallToolResult` into model-facing prompt parts (Effect
/// `McpClient` `toModelOutput`): text, image/audio/blob file parts, resource
/// links, and `structuredContent` fallback.
pub fn mcp_result_to_model_output(
  result : @Mcp.CallToolResult,
) -> Array[PromptPart] {
  let parts : Array[PromptPart] = []
  for block in result.content {
    match block {
      TextContent(text~, ..) => parts.push(text_part(text~))
      ImageContent(data~, mime_type~, ..)
      | AudioContent(data~, mime_type~, ..) =>
        parts.push(file_part(media_type=mime_type, data=Base64(data)))
      ResourceLink(link) => parts.push(text_part(text=resource_link_text(link)))
      EmbeddedResource(resource~, ..) =>
        match resource {
          TextResourceContents(text~, ..) => parts.push(text_part(text~))
          BlobResourceContents(blob~, mime_type~, ..) =>
            parts.push(
              file_part(
                media_type=mime_type.unwrap_or("application/octet-stream"),
                data=Base64(blob),
              ),
            )
        }
      ToolUseContent(..) | ToolResultContent(..) => ()
    }
  }
  if parts.is_empty() {
    match result.structured_content {
      Some(sc) => parts.push(text_part(text=sc.stringify()))
      None => ()
    }
  }
  parts
}

///|
fn mcp_error_to_json(err : @Mcp.McpClientError) -> Json {
  let @Mcp.McpClientError(reason~) = err
  let m : Map[String, Json] = { "message": Json::string(reason.message()) }
  match reason {
    TransportError(..) => m["_tag"] = Json::string("TransportError")
    ProtocolError(code~, ..) => {
      m["_tag"] = Json::string("ProtocolError")
      if code is Some(c) {
        m["code"] = Json::number(c.to_double())
      }
    }
    HttpError(status~, ..) => {
      m["_tag"] = Json::string("HttpError")
      m["status"] = Json::number(status.to_double())
    }
    UnsupportedError(..) => m["_tag"] = Json::string("UnsupportedError")
    ClosedError(session_expired~, ..) => {
      m["_tag"] = Json::string("ClosedError")
      m["sessionExpired"] = Json::boolean(session_expired)
    }
    TimeoutError(operation~) => {
      m["_tag"] = Json::string("TimeoutError")
      m["operation"] = Json::string(operation)
    }
    LimitError(..) => m["_tag"] = Json::string("LimitError")
    ConfigurationError(..) => m["_tag"] = Json::string("ConfigurationError")
    ValidationError(..) => m["_tag"] = Json::string("ValidationError")
    ToolError(result~) => {
      m["_tag"] = Json::string("ToolError")
      m["result"] = result.to_json()
    }
  }
  Json::object(m)
}

///|
fn mcp_error_to_ai_error(
  tool_name : String,
  err : @Mcp.McpClientError,
) -> AiError {
  let @Mcp.McpClientError(reason~) = err
  let msg = reason.message()
  let ai_reason : AiErrorReason = match reason {
    ValidationError(..) =>
      ToolParameterValidationError(tool_name~, description=msg)
    ToolError(..) | UnsupportedError(..) =>
      InvalidToolResultError(tool_name~, description=msg)
    ConfigurationError(..) =>
      ToolConfigurationError(tool_name~, description=msg)
    TransportError(..) | ClosedError(..) | TimeoutError(..) =>
      NetworkError(
        reason=TransportError,
        operation="tools/call",
        url="mcp://\{tool_name}",
        description=Some(msg),
        cause=None,
      )
    HttpError(status~, ..) => reason_from_http_status(status, description=msg)
    ProtocolError(..) | LimitError(..) =>
      UnknownError(description=Some(msg), metadata=Map([]), http=None)
  }
  AiError::make(
    source="McpClient",
    operation="\{tool_name}.handle",
    reason=ai_reason,
  )
}

///|
fn duration_to_timeout_ms(timeout : @Concurrent.Duration?) -> Int32? {
  match timeout {
    None => None
    Some(d) =>
      match d.to_millis() {
        None => None
        Some(ms) =>
          if ms <= 0L {
            Some(1)
          } else if ms > 2147483647L {
            Some(2147483647)
          } else {
            Some(ms.to_int())
          }
      }
  }
}

///|
/// Build an `McpToolkit` from an `@Mcp.McpClient` (Effect 4.2.0
/// `McpClient.toolkit`). Discovers remote tools via `client.list_tools()`
/// unless `options.tools` is provided, validates model tool names against
/// `^[a-zA-Z0-9_-]{1,64}$`, optionally copies server annotations when
/// `trust_annotations` is true, applies `transform_tool`, and binds async
/// handlers honoring `result_mode`, `failure_mode`, and `timeout`.
pub async fn McpToolkit::from_client(
  client : @Mcp.McpClient,
  options~ : McpToolkitOptions = McpToolkitOptions::default(),
) -> McpToolkit raise @Mcp.McpClientError {
  let timeout_ms = duration_to_timeout_ms(options.timeout)
  let descriptors = match options.tools {
    Some(ts) => ts
    None => client.list_tools(timeout_ms?)
  }
  let tools : Map[String, Tool] = Map([])
  let desc_map : Map[String, @Mcp.Tool] = Map([])
  let handlers : Map[
    String,
    async (Json, HandlerContext) -> HandlerResult raise AiError,
  ] = Map([])
  for descriptor in descriptors {
    let name = "\{options.prefix}\{descriptor.name}"
    if !is_valid_mcp_model_tool_name(name) || tools.contains(name) {
      raise @Mcp.McpClientError(
        reason=ConfigurationError(
          description="Invalid or duplicate MCP model tool name: \{name}",
        ),
      )
    }
    let meta : Map[String, Json] = {
      "mcp.toolDescriptor": descriptor.to_json(),
    }
    let mut title : String? = None
    let mut readonly_ = false
    let mut destructive = true
    let mut idempotent = false
    let mut open_world = true
    if options.trust_annotations {
      match descriptor.annotations {
        Some(ann) => {
          if ann.title is Some(t) {
            title = Some(t)
          }
          if ann.read_only_hint is Some(v) {
            readonly_ = v
          }
          if ann.destructive_hint is Some(v) {
            destructive = v
          }
          if ann.idempotent_hint is Some(v) {
            idempotent = v
          }
          if ann.open_world_hint is Some(v) {
            open_world = v
          }
        }
        None => ()
      }
    }
    let annotations = ToolAnnotations::make(
      title?,
      meta~,
      readonly_~,
      destructive~,
      idempotent~,
      open_world~,
      strict=false,
    )
    let base_tool = Tool::dynamic(
      name,
      description?=descriptor.description,
      json_schema=descriptor.input_schema,
      execution=Server,
      failure_mode=options.failure_mode,
      annotations~,
    )
    let final_tool = match options.transform_tool {
      Some(f) => f(base_tool, descriptor)
      None => base_tool
    }
    let result_mode = options.result_mode
    let failure_mode = final_tool.failure_mode
    let remote_name = descriptor.name
    tools[name] = final_tool
    desc_map[name] = descriptor
    handlers[name] = async fn(
      params : Json,
      _ctx : HandlerContext,
    ) -> HandlerResult raise AiError {
      let run = async fn() -> HandlerResult raise @Mcp.McpClientError {
        guard params is Object(_) else {
          raise @Mcp.McpClientError(
            reason=ValidationError(
              description="MCP tool arguments must be a JSON object",
            ),
          )
        }
        let call_result = client.call_tool(
          remote_name,
          arguments=params,
          timeout_ms?,
        )
        if call_result.is_error == Some(true) {
          raise @Mcp.McpClientError(reason=ToolError(result=call_result))
        }
        match result_mode {
          Complete => {
            let encoded = call_result.to_json()
            {
              result: encoded,
              is_failure: false,
              failure_origin: None,
              preliminary: false,
              encoded_result: encoded,
            }
          }
          Text => {
            let text = mcp_result_to_text(call_result)
            let encoded = Json::string(text)
            {
              result: encoded,
              is_failure: false,
              failure_origin: None,
              preliminary: false,
              encoded_result: encoded,
            }
          }
        }
      }
      run() catch {
        err =>
          match failure_mode {
            Error => raise mcp_error_to_ai_error(name, err)
            Result => {
              let err_json = mcp_error_to_json(err)
              let origin : FailureOrigin = match err {
                @Mcp.McpClientError(reason=ValidationError(..)) => Parameters
                _ => Handler
              }
              {
                result: err_json,
                is_failure: true,
                failure_origin: Some(origin),
                preliminary: false,
                encoded_result: err_json,
              }
            }
          }
      }
    }
  }
  { tools, descriptors: desc_map, handlers, }
}

///|
/// Convenience constructor for `McpToolkit::from_client` matching Effect's
/// `McpClient.toolkit(client, prefix | options)`.
pub async fn mcp_client_toolkit(
  client : @Mcp.McpClient,
  prefix~ : String = "",
  options? : McpToolkitOptions,
) -> McpToolkit raise @Mcp.McpClientError {
  let opts = match options {
    Some(o) => o
    None => McpToolkitOptions::make(prefix~)
  }
  McpToolkit::from_client(client, options=opts)
}

///|
/// List all bound AI `Tool` definitions in this MCP toolkit.
pub fn McpToolkit::tool_list(self : McpToolkit) -> Array[Tool] {
  let out : Array[Tool] = []
  for kv in self.tools {
    out.push(kv.1)
  }
  out
}

///|
/// Look up a bound AI `Tool` by its model-facing name (including prefix).
pub fn McpToolkit::get(self : McpToolkit, name : StringView) -> Tool? {
  self.tools.get(name.to_owned())
}

///|
/// Look up the original remote `@Mcp.Tool` descriptor for a bound tool name.
pub fn McpToolkit::descriptor(
  self : McpToolkit,
  name : StringView,
) -> @Mcp.Tool? {
  self.descriptors.get(name.to_owned())
}

///|
/// Export the tool definitions as a schema-only `Toolkit` suitable for passing
/// tool declarations into a `LanguageModel` or `HttpLanguageModel`.
pub fn McpToolkit::to_toolkit(self : McpToolkit) -> Toolkit {
  Toolkit::make(self.tool_list()[:])
}

///|
/// Execute a bound MCP tool by its model-facing name (including prefix).
pub async fn McpToolkit::handle(
  self : McpToolkit,
  name : String,
  params : Json,
  tool_call_id? : String,
) -> HandlerResult raise AiError {
  match self.tools.get(name) {
    None => {
      let available : Array[String] = []
      for kv in self.tools {
        available.push(kv.0)
      }
      raise AiError::make(
        source="McpClient",
        operation="\{name}.handle",
        reason=ToolNotFoundError(tool_name=name, available_tools=available),
      )
    }
    Some(tool) => {
      if tool.is_client_executed() {
        raise AiError::make(
          source="McpClient",
          operation="\{name}.handle",
          reason=ToolConfigurationError(
            tool_name=name,
            description="Tool \"\{name}\" is executed by the client and has no handler",
          ),
        )
      }
      match self.handlers.get(name) {
        None =>
          raise AiError::make(
            source="McpClient",
            operation="\{name}.handle",
            reason=ToolConfigurationError(
              tool_name=name,
              description="Tool \"\{name}\" has no handler",
            ),
          )
        Some(h) => h(params, HandlerContext::make(tool_call_id?))
      }
    }
  }
}
