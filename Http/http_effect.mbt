/// - **Overlay**: raii-async — Request scope transfer, pre-response handlers, and handled HTTP app execution (Effect HttpEffect).

///|
/// Hook executed with the request and response just before the response is sent
/// (Effect HttpEffect.PreResponseHandler).
pub type PreResponseHandler = async (HttpServerRequest, HttpServerResponse) -> HttpServerOutcome

///|
/// Per-request lifecycle state holding the request's `@Async.AsyncScope`,
/// auto-close flag, and registered pre-response handlers.
pub struct RequestScope {
  scope : @Async.AsyncScope
  priv mut close_disabled : Bool
  priv pre_response_handlers : Array[PreResponseHandler]
}

///|
/// Create a new `RequestScope` (with a fresh `@Async.AsyncScope` if omitted).
pub fn RequestScope::new(scope? : @Async.AsyncScope) -> RequestScope {
  {
    scope: scope.unwrap_or(@Async.AsyncScope::new()),
    close_disabled: false,
    pre_response_handlers: [],
  }
}

///|
/// Whether automatic closing at the end of `to_handled` has been disabled.
pub fn RequestScope::is_close_disabled(self : RequestScope) -> Bool {
  self.close_disabled
}

///|
let request_scope_tag : @Layer.ServiceTag[RequestScope] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/RequestScope",
)

///|
/// Service tag under which `RequestScope` is registered in a `@Layer.Context`.
pub fn RequestScope::tag() -> @Layer.ServiceTag[RequestScope] {
  request_scope_tag
}

///|
/// Namespace for running HTTP server applications at platform boundaries
/// (Effect HttpEffect).
pub(all) struct HttpEffect {}

///|
/// Disable automatic closing of `request_scope` when `to_handled` finishes
/// (Effect HttpEffect.scopeDisableClose).
pub fn HttpEffect::scope_disable_close(request_scope : RequestScope) -> Unit {
  request_scope.close_disabled = true
}

///|
/// Transfer ownership of `request_scope` to a streaming response body so the
/// scope closes when the body stream exits instead of when the handler returns
/// (Effect HttpEffect.scopeTransferToStream). Non-stream responses are returned
/// unchanged.
pub fn HttpEffect::scope_transfer_to_stream(
  response : HttpServerResponse,
  request_scope : RequestScope,
) -> HttpServerResponse {
  match response.body {
    StreamBody(stream, content_type~, content_length~) => {
      request_scope.close_disabled = true
      let scope = request_scope.scope
      let wrapped = stream.on_exit(
        async fn(exit_status) {
          ignore(scope.close_sequential(exit_status, 5000))
          Ok(())
        },
        resource="HttpEffect::scope_transfer_to_stream",
      )
      response.set_body_keep_headers(
        HttpBody::stream(wrapped, content_type~, content_length?),
      )
    }
    _ => response
  }
}

///|
/// Register a pre-response handler on `request_scope`
/// (Effect HttpEffect.appendPreResponseHandler).
pub fn HttpEffect::append_pre_response_handler(
  request_scope : RequestScope,
  handler : PreResponseHandler,
) -> Unit {
  request_scope.pre_response_handlers.push(handler)
}

///|
/// Register a pre-response handler on the `RequestScope` stored in `ctx`.
/// Does nothing when no `RequestScope` is present
/// (Effect HttpEffect.appendPreResponseHandlerUnsafe).
pub fn HttpEffect::append_pre_response_handler_unsafe(
  ctx : @Layer.Context,
  handler : PreResponseHandler,
) -> Unit {
  if ctx.get(request_scope_tag) is Some(req_scope) {
    req_scope.pre_response_handlers.push(handler)
  }
}

///|
/// Wrap an `HttpApp` so `handler` transforms the produced response before it is
/// returned (Effect HttpEffect.withPreResponseHandler).
pub fn HttpEffect::with_pre_response_handler(
  app : HttpApp,
  handler : PreResponseHandler,
) -> HttpApp {
  async fn(request) {
    match run_app(app, request) {
      Success(response) =>
        guarded("HttpEffect::with_pre_response_handler", () => {
          handler(request, response)
        })
      other => other
    }
  }
}

///|
async fn apply_pre_response_handlers(
  handlers : Array[PreResponseHandler],
  request : HttpServerRequest,
  initial : HttpServerResponse,
) -> HttpServerOutcome noraise {
  let mut current = initial
  for handler in handlers {
    match
      guarded("HttpEffect::pre_response_handler", () => {
        handler(request, current)
      }) {
      Success(next) => current = next
      other => return other
    }
  }
  Success(current)
}

///|
/// Run `app` on `request`, apply optional `middleware`, execute any registered
/// pre-response handlers (those of `request_scope`, then those of the request,
/// also on a response rendered from a failure or returned by middleware), convert failures into HTTP responses, deliver the
/// final response via `handle_response`, and close `request_scope` unless
/// auto-close was disabled or transferred to a stream
/// (Effect HttpEffect.toHandled).
pub async fn HttpEffect::to_handled(
  app : HttpApp,
  request : HttpServerRequest,
  handle_response : async (HttpServerRequest, HttpServerResponse) -> HttpServerOutcome,
  middleware? : HttpMiddleware,
  request_scope? : RequestScope,
) -> HttpServerOutcome noraise {
  let req_scope = request_scope.unwrap_or(RequestScope::new())
  let wrapped = match middleware {
    Some(mw) => mw.apply(app)
    None => app
  }
  let app_out = run_app(wrapped, request)
  let response = match app_out {
    Success(resp) => resp
    Failure(err) | FailureWithCleanup(err, _) => err.to_response()
    Defect(_) => HttpServerResponse::empty(status=500)
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      HttpServerResponse::empty(status=503)
  }
  let pre_out = match
    apply_pre_response_handlers(
      req_scope.pre_response_handlers,
      request,
      response,
    ) {
    Success(resp) => request.run_pre_response_handlers(resp)
    other => other
  }
  let send_resp = match pre_out {
    Success(resp) => resp
    Failure(err) | FailureWithCleanup(err, _) => err.to_response()
    Defect(_) => HttpServerResponse::empty(status=500)
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      HttpServerResponse::empty(status=503)
  }
  let final_out = guarded("HttpEffect::handle_response", () => {
    handle_response(request, send_resp)
  })
  if !req_scope.close_disabled {
    let status = final_out.exit_status_with(e => e.message())
    @async.protect_from_cancel(() => {
      ignore(req_scope.scope.close_sequential(status, 5000))
    }) catch {
      _ => ()
    }
  }
  final_out
}
