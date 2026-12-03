/// - **Overlay**: higher-order — Server and client RPC middleware for headers, authentication, service injection, and distributed tracing.

///|
/// Metadata about an incoming RPC request made available to server middleware
/// and handlers.
pub(all) struct RpcRequestInfo {
  client_id : Int32
  request_id : RequestId
  rpc_tag : String
  payload : Json
  headers : @Http.Headers
  remote_parent_span : @Observe.ExternalSpan?
}

///|
/// Execution context passed to RPC server middleware and handlers, carrying
/// request metadata, headers, trace parent, and typed services injected by middleware.
pub struct RpcServerContext {
  info : RpcRequestInfo
  context : @Layer.Context
}

///|
/// Create an `RpcServerContext` from request info and optional base service context.
pub fn RpcServerContext::make(
  info : RpcRequestInfo,
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> RpcServerContext {
  { info, context, }
}

///|
/// Look up a request header by case-insensitive name.
pub fn RpcServerContext::header(
  self : RpcServerContext,
  name : String,
) -> String? {
  self.info.headers.get(name)
}

///|
/// Look up a typed service injected by upstream middleware.
pub fn[S] RpcServerContext::get_service(
  self : RpcServerContext,
  tag : @Layer.ServiceTag[S],
) -> S? {
  self.context.get(tag)
}

///|
/// Return a copy of this context with an added or replaced typed service.
pub fn[S] RpcServerContext::with_service(
  self : RpcServerContext,
  tag : @Layer.ServiceTag[S],
  service : S,
) -> RpcServerContext {
  { ..self, context: self.context.add(tag, service), }
}

///|
/// Return a copy of this context with merged services.
pub fn RpcServerContext::with_context(
  self : RpcServerContext,
  extra : @Layer.Context,
) -> RpcServerContext {
  { ..self, context: self.context.merge(extra), }
}

///|
/// Return a copy of this context with merged headers.
pub fn RpcServerContext::with_headers(
  self : RpcServerContext,
  extra : @Http.Headers,
) -> RpcServerContext {
  let info = { ..self.info, headers: self.info.headers.merge(extra), }
  { ..self, info, }
}

///|
/// Server-side RPC middleware wrapping unary and streaming handler execution
/// (Effect `RpcMiddleware`).
pub struct RpcMiddleware {
  name : String
  priv error_json_schema : (() -> @Schema.JsonSchemaDocument)?
  priv error_decoders : Array[(String, (Json) -> Result[Json, String])]
  priv wrap_unary : async (
    RpcServerContext,
    async (RpcServerContext) -> @Concurrent.Outcome[Json, Json] noraise,
  ) -> @Concurrent.Outcome[Json, Json] noraise
  priv wrap_stream : async (
    RpcServerContext,
    async (RpcServerContext) -> @Stream.Stream[Json, Json],
  ) -> @Stream.Stream[Json, Json]
}

///|
fn RpcMiddleware::try_decode_error(
  self : RpcMiddleware,
  raw : Json,
) -> (String, Json)? {
  for entry in self.error_decoders {
    let (mw_name, decode_fn) = entry
    if decode_fn(raw) is Ok(decoded) {
      return Some((mw_name, decoded))
    }
  }
  None
}

///|
/// Construct a custom server-side `RpcMiddleware` wrapping unary and optionally
/// streaming handlers.
pub fn RpcMiddleware::make(
  name~ : String,
  wrap~ : async (
    RpcServerContext,
    async (RpcServerContext) -> @Concurrent.Outcome[Json, Json] noraise,
  ) -> @Concurrent.Outcome[Json, Json] noraise,
  wrap_stream? : async (
    RpcServerContext,
    async (RpcServerContext) -> @Stream.Stream[Json, Json],
  ) -> @Stream.Stream[Json, Json],
  error_json_schema? : () -> @Schema.JsonSchemaDocument,
  error_decoder? : (Json) -> Result[Json, String],
) -> RpcMiddleware {
  let stream_fn = match wrap_stream {
    Some(f) => f
    None => async fn(ctx, next) { next(ctx) }
  }
  let error_decoders : Array[(String, (Json) -> Result[Json, String])] = match
    error_decoder {
    Some(dec) => [(name, dec)]
    None => []
  }
  {
    name,
    error_json_schema,
    error_decoders,
    wrap_unary: wrap,
    wrap_stream: stream_fn,
  }
}

///|
/// Construct a middleware that validates or enriches `RpcServerContext` before
/// invoking either a unary or streaming handler. Returning `Failure(json_err)`
/// short-circuits the request with that encoded error.
pub fn RpcMiddleware::before(
  name~ : String,
  on_request~ : async (RpcServerContext) -> @Concurrent.Outcome[
    RpcServerContext,
    Json,
  ],
  error_json_schema? : () -> @Schema.JsonSchemaDocument,
  error_decoder? : (Json) -> Result[Json, String],
) -> RpcMiddleware {
  let error_decoders : Array[(String, (Json) -> Result[Json, String])] = match
    error_decoder {
    Some(dec) => [(name, dec)]
    None => []
  }
  {
    name,
    error_json_schema,
    error_decoders,
    wrap_unary: (ctx, next) => {
      match
        run_guarded_outcome("RpcMiddleware::before", () => on_request(ctx)) {
        Success(next_ctx) => next(next_ctx)
        Failure(e) => Failure(e)
        FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
        Defect(d) => Defect(d)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      }
    },
    wrap_stream: (ctx, next) => {
      match
        run_guarded_outcome("RpcMiddleware::before", () => on_request(ctx)) {
        Success(next_ctx) => next(next_ctx)
        Failure(e) | FailureWithCleanup(e, _) => @Stream.Stream::fail(e)
        Defect(d) => @Stream.Stream::die(d.message, location=d.location)
        Interrupted(r) | InterruptedWithCleanup(r, _) =>
          @Stream.Stream::fail_cause(@Concurrent.Cause::interrupt(r))
      }
    },
  }
}

///|
/// Construct a typed service-providing middleware (e.g., authentication) that
/// extracts `S` from the request context and injects it under `tag`, or fails
/// with a schema-encoded error `E`.
pub fn[S, E] RpcMiddleware::provide_service(
  name~ : String,
  tag~ : @Layer.ServiceTag[S],
  error_schema~ : @Schema.Schema[E],
  extract~ : async (RpcServerContext) -> @Concurrent.Outcome[S, E],
) -> RpcMiddleware {
  RpcMiddleware::before(
    name~,
    error_json_schema=() => error_schema.to_json_schema_document(),
    error_decoder=raw => {
      match error_schema.decode_result(raw) {
        Ok(_) => Ok(raw)
        Err(issue) => Err(issue.format())
      }
    },
    on_request=async fn(ctx) {
      match extract(ctx) {
        Success(service) => Success(ctx.with_service(tag, service))
        Failure(err) | FailureWithCleanup(err, _) =>
          match error_schema.encode_result(err) {
            Ok(encoded) => Failure(encoded)
            Err(issue) =>
              Defect({
                message: "RpcMiddleware(\{name}) failed to encode error: \{issue.format()}",
                location: "RpcMiddleware::provide_service",
              })
          }
        Defect(d) => Defect(d)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      }
    },
  )
}

///|
/// Construct a header-checking middleware that requires `header_name` to be
/// present and optionally accepted by `validate`.
pub fn[E] RpcMiddleware::require_header(
  name~ : String,
  header_name~ : String,
  error_schema~ : @Schema.Schema[E],
  on_missing~ : () -> E,
  validate? : (String) -> Result[Unit, E],
) -> RpcMiddleware {
  RpcMiddleware::before(
    name~,
    error_json_schema=() => error_schema.to_json_schema_document(),
    error_decoder=raw => {
      match error_schema.decode_result(raw) {
        Ok(_) => Ok(raw)
        Err(issue) => Err(issue.format())
      }
    },
    on_request=ctx => {
      match ctx.header(header_name) {
        None =>
          match error_schema.encode_result(on_missing()) {
            Ok(encoded) => Failure(encoded)
            Err(issue) =>
              Defect({
                message: "RpcMiddleware(\{name}) failed to encode missing header error: \{issue.format()}",
                location: "RpcMiddleware::require_header",
              })
          }
        Some(value) =>
          match validate {
            Some(check) =>
              match check(value) {
                Ok(_) => Success(ctx)
                Err(err) =>
                  match error_schema.encode_result(err) {
                    Ok(encoded) => Failure(encoded)
                    Err(issue) =>
                      Defect({
                        message: "RpcMiddleware(\{name}) failed to encode header error: \{issue.format()}",
                        location: "RpcMiddleware::require_header",
                      })
                  }
              }
            None => Success(ctx)
          }
      }
    },
  )
}

///|
/// Construct a tracing middleware that creates a `Server` span for each RPC
/// request, linking to `remote_parent_span` when W3C `traceparent` was propagated.
pub fn RpcMiddleware::tracer(
  tracer : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  span_attributes? : ArrayView[(String, String)],
) -> RpcMiddleware {
  let extra_attrs = match span_attributes {
    Some(xs) => xs.to_owned()
    None => []
  }
  {
    name: "RpcMiddleware::tracer",
    error_json_schema: None,
    error_decoders: [],
    wrap_unary: (ctx, next) => {
      let span_name = "\{span_prefix}.\{ctx.info.rpc_tag}"
      let attrs : Array[(String, String)] = [
        ("rpc.system", "effect-rpc"),
        ("rpc.method", ctx.info.rpc_tag),
        ("rpc.request_id", ctx.info.request_id.to_string()),
      ]
      for kv in extra_attrs {
        attrs.push(kv)
      }
      let span = match ctx.info.remote_parent_span {
        Some(ext) =>
          tracer.start_span_with_external_parent(
            span_name,
            ext,
            attributes=attrs,
            kind=Server,
          )
        None => tracer.start_span(span_name, attributes=attrs, kind=Server)
      }
      let out = next(ctx)
      span.end(status=out.exit_status())
      out
    },
    wrap_stream: async fn(ctx, next) {
      let span_name = "\{span_prefix}.\{ctx.info.rpc_tag}"
      let attrs : Array[(String, String)] = [
        ("rpc.system", "effect-rpc"),
        ("rpc.method", ctx.info.rpc_tag),
        ("rpc.request_id", ctx.info.request_id.to_string()),
      ]
      for kv in extra_attrs {
        attrs.push(kv)
      }
      let span = match ctx.info.remote_parent_span {
        Some(ext) =>
          tracer.start_span_with_external_parent(
            span_name,
            ext,
            attributes=attrs,
            kind=Server,
          )
        None => tracer.start_span(span_name, attributes=attrs, kind=Server)
      }
      next(ctx).on_exit(status => {
        span.end(status~)
        Ok(())
      })
    },
  }
}

///|
/// Compose two server middlewares so `self` runs outside `inner`.
pub fn RpcMiddleware::compose(
  self : RpcMiddleware,
  inner : RpcMiddleware,
) -> RpcMiddleware {
  let error_decoders = self.error_decoders.copy()
  for dec in inner.error_decoders {
    error_decoders.push(dec)
  }
  {
    name: "\{self.name} -> \{inner.name}",
    error_json_schema: match self.error_json_schema {
      Some(s) => Some(s)
      None => inner.error_json_schema
    },
    error_decoders,
    wrap_unary: (ctx, next) => {
      (self.wrap_unary)(ctx, c2 => (inner.wrap_unary)(c2, next))
    },
    wrap_stream: (ctx, next) => {
      (self.wrap_stream)(ctx, c2 => (inner.wrap_stream)(c2, next))
    },
  }
}

///|
/// Apply this middleware around a unary handler.
pub async fn RpcMiddleware::apply_unary(
  self : RpcMiddleware,
  ctx : RpcServerContext,
  next : async (RpcServerContext) -> @Concurrent.Outcome[Json, Json] noraise,
) -> @Concurrent.Outcome[Json, Json] noraise {
  (self.wrap_unary)(ctx, next)
}

///|
/// Apply this middleware around a streaming handler.
pub async fn RpcMiddleware::apply_stream(
  self : RpcMiddleware,
  ctx : RpcServerContext,
  next : async (RpcServerContext) -> @Stream.Stream[Json, Json],
) -> @Stream.Stream[Json, Json] {
  (self.wrap_stream)(ctx, next)
}

///|
/// Client-side RPC middleware inspecting or transforming outgoing request
/// envelopes before transmission (Effect `RpcMiddleware.RpcMiddlewareClient`).
pub struct RpcMiddlewareClient {
  name : String
  priv transform_fn : async (RpcRequestEnvelope) -> @Concurrent.Outcome[
    RpcRequestEnvelope,
    RpcClientError,
  ] noraise
}

///|
/// Construct a client-side RPC middleware.
pub fn RpcMiddlewareClient::make(
  name~ : String,
  transform~ : async (RpcRequestEnvelope) -> @Concurrent.Outcome[
    RpcRequestEnvelope,
    RpcClientError,
  ],
) -> RpcMiddlewareClient {
  {
    name,
    transform_fn: env => {
      run_guarded_outcome("RpcMiddlewareClient::make", () => transform(env))
    },
  }
}

///|
/// Client middleware that merges static headers onto every outgoing RPC request.
pub fn RpcMiddlewareClient::with_headers(
  headers : @Http.Headers,
) -> RpcMiddlewareClient {
  {
    name: "RpcMiddlewareClient::with_headers",
    transform_fn: env => Success(env.with_headers(headers)),
  }
}

///|
/// Client middleware that attaches an `Authorization: Bearer <token>` header.
pub fn RpcMiddlewareClient::bearer_token(token : String) -> RpcMiddlewareClient {
  RpcMiddlewareClient::with_headers(
    @Http.Headers::from_input([("authorization", "Bearer \{token}")]),
  )
}

///|
/// Compose two client middlewares so `self` runs before `next`.
pub fn RpcMiddlewareClient::compose(
  self : RpcMiddlewareClient,
  next : RpcMiddlewareClient,
) -> RpcMiddlewareClient {
  {
    name: "\{self.name} -> \{next.name}",
    transform_fn: env => {
      match (self.transform_fn)(env) {
        Success(env2) => (next.transform_fn)(env2)
        other => other
      }
    },
  }
}

///|
/// Apply this client middleware to an outgoing request envelope.
pub async fn RpcMiddlewareClient::apply(
  self : RpcMiddlewareClient,
  envelope : RpcRequestEnvelope,
) -> @Concurrent.Outcome[RpcRequestEnvelope, RpcClientError] noraise {
  (self.transform_fn)(envelope)
}

///|
let rpc_middleware_client_tag : @Layer.ServiceTag[RpcMiddlewareClient] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/RpcMiddlewareClient",
)

///|
/// Service tag under which an `RpcMiddlewareClient` is provided in `@Layer.Context`.
pub fn RpcMiddlewareClient::tag() -> @Layer.ServiceTag[RpcMiddlewareClient] {
  rpc_middleware_client_tag
}

///|
/// Layer providing a client-side RPC middleware (Effect `RpcMiddleware.layerClient`).
pub fn[E] RpcMiddleware::layer_client(
  middleware : RpcMiddlewareClient,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(rpc_middleware_client_tag, middleware)
}

///|
async fn[A, E] run_guarded_outcome(
  location : String,
  f : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  if @async.is_being_cancelled() {
    return Interrupted(UserRequested("\{location} cancelled before start"))
  }
  match
    (@async.handle_cancellation(() => f()) catch {
      err =>
        Some(
          Defect({
            message: "\{location} raised: \{@debug.to_string(err)}",
            location,
          }),
        )
    }) {
    Some(out) => out
    None => Interrupted(UserRequested("\{location} cancelled"))
  }
}
