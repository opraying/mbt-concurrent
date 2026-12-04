/// - **Overlay**: higher-order — Effect-v4 `Toolkit` of tools plus handlers, merge, and `handle`.

///|
/// Where a tool failure originated (Effect `Toolkit.FailureOrigin` /
/// `Tool.FailureOrigin`).
#derive(Eq, @debug.Debug)
pub(all) enum FailureOrigin {
  Parameters
  Handler
  Result
}

///|
/// Effect literal of this failure origin.
pub fn FailureOrigin::to_string(self : FailureOrigin) -> String {
  match self {
    Parameters => "parameters"
    Handler => "handler"
    Result => "result"
  }
}

///|
/// Context passed to a tool handler (Effect `Toolkit.HandlerContext`).
pub(all) struct HandlerContext {
  tool_call_id : String?
}

///|
/// Builds a handler context.
pub fn HandlerContext::make(tool_call_id? : String) -> HandlerContext {
  { tool_call_id, }
}

///|
/// Result of a successful `Toolkit.handle` call (Effect `Tool.HandlerResult`).
#derive(Eq, @debug.Debug)
pub(all) struct HandlerResult {
  result : Json
  is_failure : Bool
  failure_origin : FailureOrigin?
  preliminary : Bool
  encoded_result : Json
}

///|
/// A function that executes a tool.
pub type ToolHandler = (Json, HandlerContext) -> HandlerResult raise AiError

///|
/// A named collection of tools and, optionally, their handlers (Effect
/// `Toolkit`).
pub(all) struct Toolkit {
  tools : Map[String, Tool]
  handlers : Map[String, ToolHandler]
}

///|
/// An empty toolkit (Effect `Toolkit.empty`).
pub fn Toolkit::empty() -> Toolkit {
  { tools: Map([]), handlers: Map([]), }
}

///|
/// Build a toolkit from a list of tools (Effect `Toolkit.make`).
pub fn Toolkit::make(tools : ArrayView[Tool]) -> Toolkit {
  let map : Map[String, Tool] = Map([])
  for tool in tools {
    map[tool.name] = tool
  }
  { tools: map, handlers: Map([]), }
}

///|
/// Merge two toolkits, with `other` winning on name conflicts (Effect
/// `Toolkit.merge`).
pub fn Toolkit::merge(self : Toolkit, other : Toolkit) -> Toolkit {
  let tools : Map[String, Tool] = Map([])
  let handlers : Map[String, ToolHandler] = Map([])
  for kv in self.tools {
    tools[kv.0] = kv.1
  }
  for kv in self.handlers {
    handlers[kv.0] = kv.1
  }
  for kv in other.tools {
    tools[kv.0] = kv.1
  }
  for kv in other.handlers {
    handlers[kv.0] = kv.1
  }
  { tools, handlers, }
}

///|
/// Attach a handler for `name`. The toolkit is returned for chaining
/// (Effect `Toolkit.of` / handler installation).
pub fn Toolkit::with_handler(
  self : Toolkit,
  name : String,
  handler : (Json) -> Json raise AiError,
) -> Toolkit {
  self.with_handler_context(name, fn(params, _ctx) -> HandlerResult raise AiError {
    let result = handler(params)
    {
      result,
      is_failure: false,
      failure_origin: None,
      preliminary: false,
      encoded_result: result,
    }
  })
}

///|
/// Attach a handler that receives the tool-call context.
pub fn Toolkit::with_handler_context(
  self : Toolkit,
  name : String,
  handler : ToolHandler,
) -> Toolkit {
  let tools : Map[String, Tool] = Map([])
  let handlers : Map[String, ToolHandler] = Map([])
  for kv in self.tools {
    tools[kv.0] = kv.1
  }
  for kv in self.handlers {
    handlers[kv.0] = kv.1
  }
  handlers[name] = handler
  { tools, handlers, }
}

///|
/// Tools in this toolkit, in insertion order of the underlying map.
pub fn Toolkit::tool_list(self : Toolkit) -> Array[Tool] {
  let out : Array[Tool] = []
  for kv in self.tools {
    out.push(kv.1)
  }
  out
}

///|
/// Look up a tool by name.
pub fn Toolkit::get(self : Toolkit, name : StringView) -> Tool? {
  self.tools.get(name.to_owned())
}

///|
/// JSON-stringify tool arguments, falling back to a debug string
/// (Effect `Toolkit.stringifyToolArguments`).
pub fn stringify_tool_arguments(params : Json) -> String {
  params.stringify()
}

///|
/// Run the handler for `name` (Effect `Toolkit.handle`).
/// Parameter validation and result encoding are the handler's responsibility
/// when raw JSON is used; a missing tool raises `ToolNotFoundError`. A
/// client-executed tool raises `ToolConfigurationError`. In `failure_mode =
/// Result`, handler failures become a failed `HandlerResult` instead of an
/// error.
pub fn Toolkit::handle(
  self : Toolkit,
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
        source="Toolkit",
        operation="\{name}.handle",
        reason=ToolNotFoundError(tool_name=name, available_tools=available),
      )
    }
    Some(tool) => {
      if tool.is_client_executed() {
        raise (
          AiError::make(
            source="Toolkit",
            operation="\{name}.handle",
            reason=ToolConfigurationError(
              tool_name=name,
              description="Tool \"\{name}\" is executed by the client and has no handler",
            ),
          ),
        )
      }
      match self.handlers.get(name) {
        None =>
          raise AiError::make(
            source="Toolkit",
            operation="\{name}.handle",
            reason=ToolConfigurationError(
              tool_name=name,
              description="Tool \"\{name}\" has no handler",
            ),
          )
        Some(handler) => {
          let result = handler(params, HandlerContext::make(tool_call_id?=tool_call_id)) catch {
            error =>
              match tool.failure_mode {
                Error => raise error
                Result =>
                  {
                    result: Json::object({
                      "error": Json::string(error.to_string()),
                    }),
                    is_failure: true,
                    failure_origin: Some(Handler),
                    preliminary: false,
                    encoded_result: Json::object({
                      "error": Json::string(error.to_string()),
                    }),
                  }
              }
          }
          result
        }
      }
    }
  }
}
