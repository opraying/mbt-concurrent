/// - **Overlay**: raii-async — Per-request dynamic tool sources (Effect `McpServer.registerToolSource` / `toolSource`).

///|
/// A per-request tool source (Effect `McpServer.ToolSourceOptions`).
///
/// - `list` runs on every `tools/list` (uncached). Failures fail the list
///   request as JSON-RPC errors. A name returned more than once is listed once.
/// - `call` handles unregistered tool names accepted by `owns`. Raise
///   `Hidden` (or fail as an unknown tool) to report a name this source does
///   not have.
/// - `owns` selects which unregistered names this source handles (defaults to
///   all).
///
/// Registered tools always take precedence over sourced tools.
pub(all) struct McpToolSource {
  list : async (McpServerContext) -> Array[Tool]
  call : async (String, Json, McpServerContext) -> CallToolResult
  owns : ((String) -> Bool)?
  middleware : Array[McpMiddleware]
}

///|
/// Build a tool source (Effect `McpServer.registerToolSource` options).
pub fn McpToolSource::make(
  list~ : async (McpServerContext) -> Array[Tool],
  call~ : async (String, Json, McpServerContext) -> CallToolResult,
  owns? : (String) -> Bool,
  middleware? : ArrayView[McpMiddleware],
) -> McpToolSource {
  {
    list,
    call,
    owns,
    middleware: match middleware {
      Some(m) => m.to_owned()
      None => []
    },
  }
}

///|
fn McpToolSource::owns_name(self : McpToolSource, name : String) -> Bool {
  match self.owns {
    Some(f) => f(name)
    None => true
  }
}

///|
/// Register a per-request tool source (Effect `McpServer.registerToolSource`).
pub fn McpServer::register_tool_source(
  self : McpServer,
  source : McpToolSource,
  middleware? : ArrayView[McpMiddleware],
) -> Unit {
  let source = match middleware {
    Some(m) if m.length() > 0 => {
      let mw = source.middleware.copy()
      for x in m {
        mw.push(x)
      }
      { ..source, middleware: mw }
    }
    _ => source
  }
  self.tool_sources.push(source)
  self.notify(ToolListChanged)
}

///|
async fn McpServer::merged_listed_tools(
  self : McpServer,
  ctx : McpServerContext,
  global_mw : ArrayView[McpMiddleware],
) -> Array[Tool] raise McpError {
  let seen : Map[String, Bool] = Map([])
  let out : Array[Tool] = []
  for tool in self.tools.values() {
    let name = tool.name()
    let desc = tool.descriptor()
    let local_mw = self.tool_middleware.get(name).unwrap_or([])
    let stack = middleware_for(global_mw, local_mw[:])
    let options = list_options(ctx, "tools/list", name)
    if is_visible(stack[:], options) {
      seen[name] = true
      out.push(desc)
    }
  }
  let mut index = 0
  for source in self.tool_sources {
    let stack = middleware_for(global_mw, source.middleware[:])
    let list_opts = list_options(ctx, "tools/list", "")
    let listed = run_source_list(source, ctx, stack[:], list_opts)
    for desc in listed {
      if seen.contains(desc.name) {
        continue
      }
      if !source.owns_name(desc.name) {
        continue
      }
      if earlier_source_owns(self.tool_sources, index, desc.name) {
        continue
      }
      let vis = list_options(ctx, "tools/list", desc.name)
      if is_visible(stack[:], vis) {
        seen[desc.name] = true
        out.push(desc)
      }
    }
    index = index + 1
  }
  out
}

///|
fn earlier_source_owns(
  sources : Array[McpToolSource],
  current_index : Int32,
  name : String,
) -> Bool {
  for i = 0; i < current_index; i = i + 1 {
    if sources[i].owns_name(name) {
      return true
    }
  }
  false
}

///|
async fn run_source_list(
  source : McpToolSource,
  ctx : McpServerContext,
  stack : ArrayView[McpMiddleware],
  options : McpMiddlewareOptions,
) -> Array[Tool] raise McpError {
  let non_gates = []
  for mw in stack {
    if !mw.is_gate {
      non_gates.push(mw)
    }
  }
  guard non_gates.length() > 0 else {
    return (source.list)(ctx) catch { e => raise feature_error(e) }
  }
  let slot : Ref[Array[Tool]?] = { val: None }
  try {
    ignore(
      run_middleware_stack(non_gates[:], options, async fn() {
        let tools = (source.list)(ctx) catch { e => raise feature_error(e) }
        slot.val = Some(tools)
        empty_object()
      }),
    )
  } catch {
    Hidden => return []
    e => raise feature_error(e)
  }
  slot.val.unwrap_or([])
}

///|
async fn McpServer::call_sourced_tool(
  self : McpServer,
  name : String,
  args : Json,
  ctx : McpServerContext,
  global_mw : ArrayView[McpMiddleware],
) -> CallToolResult {
  for source in self.tool_sources {
    if !source.owns_name(name) {
      continue
    }
    let stack = middleware_for(global_mw, source.middleware[:])
    let options = call_options(ctx, "tools/call", name, Some(args))
    let slot : Ref[CallToolResult?] = { val: None }
    try {
      ignore(
        run_middleware_stack(stack[:], options, async fn() {
          let result = (source.call)(name, args, ctx)
          slot.val = Some(result)
          empty_object()
        }),
      )
    } catch {
      Hidden => raise Hidden
      e => raise e
    }
    guard slot.val is Some(r) else { raise Hidden }
    return r
  }
  raise Hidden
}

///|
async fn McpServer::invoke_tool(
  self : McpServer,
  name : String,
  args : Json,
  ctx : McpServerContext,
) -> CallToolResult {
  if self.tools.get(name) is Some(tool) {
    let stack = self.tool_stack(name)
    let options = call_options(ctx, "tools/call", name, Some(args))
    let slot : Ref[CallToolResult?] = { val: None }
    try {
      ignore(
        run_middleware_stack(stack[:], options, async fn() {
          let result = tool.run(args, ctx)
          slot.val = Some(result)
          empty_object()
        }),
      )
    } catch {
      Hidden => raise McpError::invalid_params("Tool '\{name}' not found")
      e => raise e
    }
    guard slot.val is Some(r) else {
      raise McpError::invalid_params("Tool '\{name}' not found")
    }
    return r
  }
  try {
    self.call_sourced_tool(name, args, ctx, self.global_middleware[:])
  } catch {
    Hidden => raise McpError::invalid_params("Tool '\{name}' not found")
    e => raise e
  }
}
