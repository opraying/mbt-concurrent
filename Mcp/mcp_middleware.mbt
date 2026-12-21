/// - **Overlay**: higher-order — Request middleware and visibility filters (Effect `McpServer.middleware` / `visibility`).

///|
/// Raised by a visibility gate (and by a tool source that does not know a
/// tool). Dispatch replaces it with the request's not-found error.
priv suberror McpHidden {
  Hidden
}

///|
/// Options passed to MCP middleware (Effect `McpServer.MiddlewareOptions`).
/// `method_name` is the JSON-RPC method; `target` is the tool name, resource
/// URI or prompt name (`""` for a tool source `list`). `payload` holds the
/// request parameters. `headers` are the HTTP headers (empty on stdio and
/// in-memory transports). `session_id` is the `Mcp-Session-Id` header, if any.
pub(all) struct McpMiddlewareOptions {
  method_name : String
  target : String
  payload : Json?
  request_context : McpServerContext
  headers : @Http.Headers
  session_id : String?
}

///|
priv struct McpMiddlewarePart {
  handle : async (async () -> Json, McpMiddlewareOptions) -> Json
  is_gate : Bool
}

///|
/// Composable MCP middleware (Effect `McpServer.Middleware`).
pub struct McpMiddleware {
  priv parts : Array[McpMiddlewarePart]
  priv has_gate : Bool
  priv global : Bool
}

///|
/// Create middleware that runs around feature requests (Effect
/// `McpServer.middleware`). Provide `layer` to a registration layer, or
/// `layer_global` to run it for every request on the server. When `global`
/// is `true`, `layer()` installs the middleware globally.
///
/// The inner callback is opaque: middleware can wrap execution and fail with
/// an `McpError`, but should return the inner result unchanged. Failures are
/// sent as JSON-RPC errors, never as tool results.
pub fn McpServer::middleware(
  handle : async (async () -> Json, McpMiddlewareOptions) -> Json,
  global~ : Bool = false,
) -> McpMiddleware {
  { parts: [{ handle, is_gate: false, }], has_gate: false, global, }
}

///|
/// Create middleware that hides registrations per request (Effect
/// `McpServer.visibility`). When the check returns `false`, the registration
/// is left out of list results and requests for it fail as if it was not
/// registered.
pub fn McpServer::visibility(
  check : async (McpMiddlewareOptions) -> Bool,
  global~ : Bool = false,
) -> McpMiddleware {
  {
    parts: [
      {
        handle: async fn(inner, options) {
          if check(options) {
            inner()
          } else {
            raise Hidden
          }
        },
        is_gate: true,
      },
    ],
    has_gate: true,
    global,
  }
}

///|
/// Run `other` outside `self` (Effect `Middleware.combine`: `a.combine(b)`
/// runs `b` outside `a`).
pub fn McpMiddleware::combine(
  self : McpMiddleware,
  other : McpMiddleware,
) -> McpMiddleware {
  let parts = self.parts.copy()
  for part in other.parts {
    parts.push(part)
  }
  {
    parts,
    has_gate: self.has_gate || other.has_gate,
    global: self.global || other.global,
  }
}

///|
/// Local middleware first (innermost); global middleware is outside, matching
/// Effect: local runs inside global.
fn middleware_for(
  global : ArrayView[McpMiddleware],
  local_mw : ArrayView[McpMiddleware],
) -> Array[McpMiddleware] {
  let out = local_mw.to_owned()
  for mw in global {
    out.push(mw)
  }
  out
}

///|
fn list_options(
  ctx : McpServerContext,
  method_name : String,
  target : String,
) -> McpMiddlewareOptions {
  {
    method_name,
    target,
    payload: None,
    request_context: ctx,
    headers: ctx.headers(),
    session_id: ctx.session_id(),
  }
}

///|
fn call_options(
  ctx : McpServerContext,
  method_name : String,
  target : String,
  payload : Json?,
) -> McpMiddlewareOptions {
  {
    method_name,
    target,
    payload,
    request_context: ctx,
    headers: ctx.headers(),
    session_id: ctx.session_id(),
  }
}

///|
async fn run_middleware_parts(
  parts : ArrayView[McpMiddlewarePart],
  options : McpMiddlewareOptions,
  inner : async () -> Json,
) -> Json {
  let mut current = inner
  // Innermost first in the array; wrap from the inside out so the first
  // element runs closest to the handler, matching Effect.
  for part in parts {
    let next = current
    current = async fn() { (part.handle)(next, options) }
  }
  current()
}

///|
async fn run_middleware_stack(
  stack : ArrayView[McpMiddleware],
  options : McpMiddlewareOptions,
  inner : async () -> Json,
) -> Json {
  let parts : Array[McpMiddlewarePart] = []
  for mw in stack {
    for part in mw.parts {
      parts.push(part)
    }
  }
  run_middleware_parts(parts[:], options, inner)
}

///|
fn stack_has_gate(stack : ArrayView[McpMiddleware]) -> Bool {
  for mw in stack {
    if mw.has_gate {
      return true
    }
  }
  false
}

///|
/// Whether `target` is visible for a list request. Middleware strictly inside
/// the innermost visibility check does not run (Effect list-request rule).
async fn is_visible(
  stack : ArrayView[McpMiddleware],
  options : McpMiddlewareOptions,
) -> Bool raise McpError {
  guard stack_has_gate(stack) else { return true }
  let run : Array[McpMiddlewarePart] = []
  let mut started = false
  for mw in stack {
    for part in mw.parts {
      if part.is_gate {
        started = true
      }
      if started {
        run.push(part)
      }
    }
  }
  try {
    ignore(run_middleware_parts(run[:], options, fn() { empty_object() }))
    true
  } catch {
    Hidden => false
    e => raise feature_error(e)
  }
}
