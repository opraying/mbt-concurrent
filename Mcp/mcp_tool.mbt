/// - **Overlay**: higher-order — Schema-typed MCP tools and toolkits (minimal Effect ai/Tool + ai/Toolkit for McpServer).

///|
/// Text of the scrubbed tool result for unexpected handler failures (Effect
/// `INTERNAL_TOOL_ERROR_MESSAGE`).
pub const INTERNAL_TOOL_ERROR_MESSAGE : String = "Tool execution failed due to an internal server error."

///|
/// A declared tool failure. A handler raising it produces `isError: true` with
/// the JSON text of `payload` (or `message` when there is no payload), like an
/// Effect tool failing with its `failureSchema`.
#derive(Eq, @debug.Debug)
pub(all) suberror McpToolFailure {
  McpToolFailure(message~ : String, payload~ : Json?)
}

///|
/// Tool failures that dated revisions report differently (Effect
/// `InvalidToolInput` / `ToolExecutionError`).
priv suberror ToolCallError {
  InvalidToolInput(String)
  ToolExecutionError(String)
}

///|
/// A registered MCP tool: its descriptor plus a type-erased handler.
pub struct McpTool {
  priv descriptor : Tool
  priv handle : async (Json, McpServerContext) -> CallToolResult
}

///|
/// Key of the error classification `McpServer` adds to the `_meta` of a
/// failed tool result (Effect `McpSchema.TOOL_ERROR_META_KEY`). Its value is
/// `{"kind": "failure" | "invalidInput" | "internal"}` (Effect
/// `McpSchema.ToolErrorInfo`): a failure raised by the handler
/// (`McpToolFailure`), parameters that did not decode, or an internal error.
pub const TOOL_ERROR_META_KEY : String = "website.effect/toolError"

///|
fn tool_error_result(
  message : String,
  kind~ : String,
  tag? : String,
) -> CallToolResult {
  let info : Map[String, Json] = { "kind": Json::string(kind) }
  if tag is Some(t) {
    info["tag"] = Json::string(t)
  }
  {
    content: [ContentBlock::text(message)],
    structured_content: None,
    is_error: Some(true),
    meta: Some(
      Json::object(Map::from_array([(TOOL_ERROR_META_KEY, Json::object(info))])),
    ),
  }
}

///|
/// The result of a declared `McpToolFailure`: its payload as JSON text (else
/// the message), classified as `failure` with the payload's non-empty
/// `_tag`, as Effect does.
fn tool_failure_result(message : String, payload : Json?) -> CallToolResult {
  match payload {
    Some(p) => {
      let tag = match p {
        Object(m) =>
          match m.get("_tag") {
            Some(String(t)) if !t.is_empty() => Some(t)
            _ => None
          }
        _ => None
      }
      tool_error_result(p.stringify(), kind="failure", tag?)
    }
    None => tool_error_result(message, kind="failure")
  }
}

///|
/// Render a schema as a tool JSON Schema: the root schema without `$schema`,
/// with `$defs` when it has definitions (Effect `toolJsonSchema`).
pub fn[A] tool_json_schema(schema : @Schema.Schema[A]) -> Json {
  let doc = schema.to_json_schema_document()
  if doc.definitions.is_empty() {
    return doc.schema
  }
  match doc.schema {
    Object(m) => {
      let out = m.copy()
      out["$defs"] = Json::object(doc.definitions)
      Json::object(out)
    }
    other => other
  }
}

///|
fn is_object_schema(schema : Json) -> Bool {
  schema is Object(m) && m.get("type") is Some(String("object"))
}

///|
/// Build a Schema-typed tool (Effect `Tool.make` registered via
/// `McpServer.registerToolkit`). Parameters are decoded with `parameters`
/// (failures become invalid-input results), the handler result is encoded with
/// `success` into `structuredContent` plus a JSON text block (a string
/// `success` schema sends the raw string as the only text block, without
/// `outputSchema` or `structuredContent`, as Effect 4.2.0). A void `success`
/// schema (`@Schema.Schema::void_()`, see `@Schema.Schema::is_void`) returns an
/// empty `content` and no `structuredContent`; a present `null` (for example
/// `@Schema.Schema::null()`) is sent like any other value. Handler errors map
/// as in Effect: `McpError::InvalidParams` is invalid input,
/// `McpError::InternalError` an execution error, `McpToolFailure` a declared
/// failure, any other `McpError` a JSON-RPC error, and anything else the
/// scrubbed `INTERNAL_TOOL_ERROR_MESSAGE` result. Raises when `parameters` does
/// not encode to a JSON Schema with an object root.
pub fn[P, S] McpTool::make(
  name : String,
  parameters~ : @Schema.Schema[P],
  success~ : @Schema.Schema[S],
  handler~ : async (P, McpServerContext) -> S,
  title? : String,
  description? : String,
  read_only~ : Bool = false,
  destructive? : Bool,
  idempotent~ : Bool = false,
  open_world~ : Bool = true,
  icons? : ArrayView[Icon],
  meta? : Json,
) -> McpTool raise McpError {
  let input_schema = tool_json_schema(parameters)
  guard is_object_schema(input_schema) else {
    raise McpError::internal_error(
      "McpServer cannot register tool '\{name}': its parameters must encode to a JSON Schema with an object root (type: \"object\"), such as a struct schema",
    )
  }
  // Effect 4.2.0 decides by the success schema, not by the encoded value:
  // an absent (void) result has no output schema and no content.
  let absent_result = success.is_void()
  let output = tool_json_schema(success)
  // Effect 4.2.0: a string success schema yields plain text results
  let text_result = !absent_result &&
    output is Object(o) &&
    o.get("type") is Some(String("string"))
  let descriptor : Tool = {
    name,
    title,
    description,
    input_schema,
    output_schema: if !absent_result && is_object_schema(output) {
      Some(output)
    } else {
      None
    },
    annotations: Some({
      title,
      read_only_hint: Some(read_only),
      destructive_hint: Some(destructive.unwrap_or(!read_only)),
      idempotent_hint: Some(idempotent),
      open_world_hint: Some(open_world),
    }),
    icons: icons.map(i => i.to_owned()),
    meta,
  }
  let handle = async fn(args : Json, ctx : McpServerContext) -> CallToolResult {
    let input = parameters.decode(args) catch {
      e =>
        raise InvalidToolInput(
          "Invalid parameters for tool '\{name}': \{Show::to_string(e)}",
        )
    }
    let out = handler(input, ctx) catch {
      McpError::InvalidParams(message~, ..) => raise InvalidToolInput(message)
      McpError::InternalError(message~, ..) => raise ToolExecutionError(message)
      McpToolFailure(message~, payload~) =>
        return tool_failure_result(message, payload)
      e => {
        if as_mcp_error(e) is Some(m) {
          raise m
        }
        return tool_error_result(INTERNAL_TOOL_ERROR_MESSAGE, kind="internal")
      }
    }
    let encoded = success.encode(out) catch {
      _ =>
        return tool_error_result(INTERNAL_TOOL_ERROR_MESSAGE, kind="internal")
    }
    match encoded {
      _ if absent_result =>
        {
          content: [],
          structured_content: None,
          is_error: Some(false),
          meta: None,
        }
      String(text) if text_result =>
        {
          content: [ContentBlock::text(text)],
          structured_content: None,
          is_error: Some(false),
          meta: None,
        }
      _ =>
        {
          content: [ContentBlock::text(encoded.stringify())],
          structured_content: Some(encoded),
          is_error: Some(false),
          meta: None,
        }
    }
  }
  { descriptor, handle, }
}

///|
/// Build a tool from a raw JSON Schema and a handler returning the full
/// `CallToolResult`. Raises when `input_schema` has no object root.
pub fn McpTool::make_raw(
  descriptor : Tool,
  handler~ : async (Json, McpServerContext) -> CallToolResult,
) -> McpTool raise McpError {
  guard is_object_schema(descriptor.input_schema) else {
    raise McpError::internal_error(
      "McpServer cannot register tool '\{descriptor.name}': its raw JSON Schema must have an object root (type: \"object\")",
    )
  }
  let handle = async fn(args : Json, ctx : McpServerContext) -> CallToolResult {
    handler(args, ctx) catch {
      McpError::InvalidParams(message~, ..) => raise InvalidToolInput(message)
      McpError::InternalError(message~, ..) => raise ToolExecutionError(message)
      McpToolFailure(message~, payload~) =>
        tool_failure_result(message, payload)
      e => {
        if as_mcp_error(e) is Some(m) {
          raise m
        }
        tool_error_result(INTERNAL_TOOL_ERROR_MESSAGE, kind="internal")
      }
    }
  }
  { descriptor, handle, }
}

///|
/// The MCP descriptor advertised by `tools/list`.
pub fn McpTool::descriptor(self : McpTool) -> Tool {
  self.descriptor
}

///|
/// The tool name.
pub fn McpTool::name(self : McpTool) -> String {
  self.descriptor.name
}

///|
/// An ordered set of tools registered together (Effect `Toolkit`).
pub struct McpToolkit {
  priv tools : Array[McpTool]
}

///|
/// Build a toolkit; later tools replace earlier ones with the same name.
pub fn McpToolkit::make(tools : ArrayView[McpTool]) -> McpToolkit {
  let out : Array[McpTool] = []
  for t in tools {
    match out.search_by(x => x.name() == t.name()) {
      Some(i) => out[i] = t
      None => out.push(t)
    }
  }
  { tools: out, }
}

///|
/// The toolkit's tools in registration order.
pub fn McpToolkit::tools(self : McpToolkit) -> Array[McpTool] {
  self.tools.copy()
}

///|
/// Combine two toolkits (tools of `other` win on name clashes).
pub fn McpToolkit::merge(self : McpToolkit, other : McpToolkit) -> McpToolkit {
  McpToolkit::make([..self.tools, ..other.tools])
}

///|
fn as_mcp_error(e : Error) -> McpError? {
  match e {
    McpError::ParseError(message~, data~) => Some(ParseError(message~, data~))
    McpError::InvalidRequest(message~, data~) =>
      Some(InvalidRequest(message~, data~))
    McpError::MethodNotFound(message~, data~) =>
      Some(MethodNotFound(message~, data~))
    McpError::InvalidParams(message~, data~) =>
      Some(InvalidParams(message~, data~))
    McpError::InternalError(message~, data~) =>
      Some(InternalError(message~, data~))
    McpError::McpErrorBase(code~, message~, data~) =>
      Some(McpErrorBase(code~, message~, data~))
    _ => None
  }
}


///|
/// Run the type-erased handler (package-internal).
async fn McpTool::run(
  self : McpTool,
  args : Json,
  ctx : McpServerContext,
) -> CallToolResult raise Error {
  (self.handle)(args, ctx)
}
