/// - **Overlay**: higher-order — Declarative HttpApiBuilder compiling typed endpoint/group handlers into @Http.HttpRouter and @Layer.Layer.

///|
/// Validated, decoded request handed to a typed `HttpApiBuilder` endpoint handler.
pub(all) struct EndpointRequest[Path, Query, Headers, Payload] {
  path : Path
  url_params : Query
  headers : Headers
  payload : Payload
  request : @Http.HttpServerRequest
  context : @Layer.Context
}

///|
priv struct RouteRuntimeConfig {
  resolved_path : String
  parse_options : SlotParseOptions
  on_decode_error : ((HttpApiDecodeError) -> @Http.HttpServerResponse)?
  fallback_error_codecs : Array[ErasedErrorCodec]
}

///|
priv struct CompiledRoute {
  group_id : String?
  endpoint_name : String
  http_method : @Http.HttpMethod
  fallback_path : String
  endpoint_middlewares : Array[HttpApiMiddleware]
  group_builder_middlewares : Array[HttpApiMiddleware]
  endpoint_parse_options : SlotParseOptions?
  build_core : (RouteRuntimeConfig) -> ApiHandler
}

///|
/// Builder for registering typed handlers belonging to a single `HttpApiGroup`.
pub struct HttpApiGroupBuilder {
  priv group_id : String
  priv routes : Array[CompiledRoute]
  priv middlewares : Array[HttpApiMiddleware]
}

///|
/// Create a new `HttpApiGroupBuilder` targeting `group_id`.
pub fn HttpApiGroupBuilder::make(group_id : String) -> HttpApiGroupBuilder {
  { group_id, routes: [], middlewares: [], }
}

///|
/// Group identifier targeted by this group builder.
pub fn HttpApiGroupBuilder::group_id(self : HttpApiGroupBuilder) -> String {
  self.group_id
}

///|
/// Attach an extra `HttpApiMiddleware` to all handlers registered in this group builder.
pub fn HttpApiGroupBuilder::middleware(
  self : HttpApiGroupBuilder,
  mw : HttpApiMiddleware,
) -> HttpApiGroupBuilder {
  let mws = self.middlewares.copy()
  mws.push(mw)
  { ..self, middlewares: mws, }
}

///|
fn render_decode_error(
  ctx : @Layer.Context,
  override_fn : ((HttpApiDecodeError) -> @Http.HttpServerResponse)?,
  err : HttpApiDecodeError,
) -> @Http.HttpServerResponse {
  match override_fn {
    Some(f) => f(err)
    None =>
      match ctx.get(HttpApiMiddleware::schema_error_transform_tag()) {
        Some(transform) => transform.apply(err)
        // Like Effect's HttpApiSchemaError: an empty response with the status.
        None => @Http.HttpServerResponse::empty(status=err.status())
      }
  }
}

///|
priv enum DecodedRequestResult[Path, Query, Headers, Payload] {
  Ready(EndpointRequest[Path, Query, Headers, Payload])
  Respond(@Http.HttpServerResponse)
  Halt(@Http.HttpServerOutcome)
}

///|
async fn[Path, Query, Headers, Payload, Success, Err] decode_endpoint_request(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  req : @Http.HttpServerRequest,
  ctx : @Layer.Context,
  config : RouteRuntimeConfig,
) -> DecodedRequestResult[Path, Query, Headers, Payload] noraise {
  let norm_params = match
    normalize_router_params(config.resolved_path, req.params) {
    Some(p) => p
    None =>
      return Respond(
        HttpApiError::not_found(message="Not Found").to_empty_response(),
      )
  }
  let effective_req = req.modify(params=norm_params)
  let path_val = match
    endpoint.decode_path_params(norm_params, config.parse_options) {
    Ok(v) => v
    Err(err) =>
      return Respond(render_decode_error(ctx, config.on_decode_error, err))
  }
  let query_val = match
    endpoint.decode_query_params(
      effective_req.url_params(),
      config.parse_options,
    ) {
    Ok(v) => v
    Err(err) =>
      return Respond(render_decode_error(ctx, config.on_decode_error, err))
  }
  let headers_val = match
    endpoint.decode_request_headers(effective_req.headers, config.parse_options) {
    Ok(v) => v
    Err(err) =>
      return Respond(render_decode_error(ctx, config.on_decode_error, err))
  }
  let ct_header = effective_req.headers.get("content-type")
  let payload_val = if endpoint.has_payload && !endpoint.http_method.has_body() {
    // A body-less method reads its payload from the URL parameters (Effect).
    match
      endpoint.payload_schema
      .schema()
      .decode_result(
        url_params_to_json(effective_req.url_params()),
        errors=config.parse_options.errors,
        on_excess_property=config.parse_options.on_excess_property,
      ) {
      Ok(v) => v
      Err(issue) =>
        return Respond(
          render_decode_error(
            ctx,
            config.on_decode_error,
            HttpApiDecodeError::from_issue(Payload, issue),
          ),
        )
    }
  } else if endpoint.has_payload {
    let raw_bytes = match effective_req.bytes() {
      Success(b) => b
      // a chunked body past the server's max_body_size: 413, not a decode error
      Failure(RequestParseError(body_too_large=true, ..))
      | FailureWithCleanup(RequestParseError(body_too_large=true, ..), _) =>
        return Respond(HttpApiError::payload_too_large().to_empty_response())
      Failure(http_err) | FailureWithCleanup(http_err, _) =>
        return Respond(
          render_decode_error(
            ctx,
            config.on_decode_error,
            HttpApiDecodeError::new(Payload, http_err.message()),
          ),
        )
      Defect(d) => return Halt(Defect(d))
      Interrupted(r) => return Halt(Interrupted(r))
      InterruptedWithCleanup(r, c) => return Halt(InterruptedWithCleanup(r, c))
    }
    match
      endpoint.payload_schema.decode_body_with_options(
        raw_bytes,
        content_type?=ct_header,
        options=config.parse_options,
      ) {
      Ok(v) => v
      Err(issue) =>
        return Respond(
          render_decode_error(
            ctx,
            config.on_decode_error,
            HttpApiDecodeError::from_issue(Payload, issue),
          ),
        )
    }
  } else {
    match
      endpoint.payload_schema.decode_body_with_options(
        b"",
        options=config.parse_options,
      ) {
      Ok(v) => v
      Err(issue) =>
        return Respond(
          render_decode_error(
            ctx,
            config.on_decode_error,
            HttpApiDecodeError::from_issue(Payload, issue),
          ),
        )
    }
  }
  Ready({
    path: path_val,
    url_params: query_val,
    headers: headers_val,
    payload: payload_val,
    request: effective_req,
    context: ctx,
  })
}

///|
fn[Path, Query, Headers, Payload, Success, Err] compile_typed_handler(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    Success,
    Err,
  ],
  config : RouteRuntimeConfig,
) -> ApiHandler {
  async fn(req, ctx) {
    let ep_req = match decode_endpoint_request(endpoint, req, ctx, config) {
      Ready(r) => r
      Respond(resp) => return Success(resp)
      Halt(outcome) => return outcome
    }
    match
      guarded_async("HttpApiBuilder(\{endpoint.name})", () => handler(ep_req)) {
      Success(val) =>
        match endpoint.encode_success_response(val) {
          Ok(resp) => Success(resp)
          Err(err) =>
            Success(render_decode_error(ctx, config.on_decode_error, err))
        }
      Failure(api_err) | FailureWithCleanup(api_err, _) =>
        match
          endpoint.encode_error_response(
            api_err,
            fallback_codecs=config.fallback_error_codecs[:],
          ) {
          Ok(resp) => Success(resp)
          Err(err) =>
            Success(render_decode_error(ctx, config.on_decode_error, err))
        }
      Defect(d) =>
        Failure(
          @Http.HttpServerError::InternalError(
            method_=req.http_method,
            url=req.url,
            description=d.message,
          ),
        )
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
}

///|
fn[Path, Query, Headers, Payload, Success, Err] compile_raw_handler(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    @Http.HttpServerResponse,
    Err,
  ],
  config : RouteRuntimeConfig,
) -> ApiHandler {
  async fn(req, ctx) {
    let ep_req = match decode_endpoint_request(endpoint, req, ctx, config) {
      Ready(r) => r
      Respond(resp) => return Success(resp)
      Halt(outcome) => return outcome
    }
    match
      guarded_async("HttpApiBuilder::raw(\{endpoint.name})", () => {
        handler(ep_req)
      }) {
      Success(resp) => {
        if resp.status >= 200 && resp.status < 300 {
          if endpoint.success_schema.headers_schema() is Some(hs) {
            match
              hs.decode_result(
                headers_to_json(resp.headers),
                errors=config.parse_options.errors,
                on_excess_property=config.parse_options.on_excess_property,
              ) {
              Ok(_) => ()
              Err(issue) =>
                return Success(
                  render_decode_error(
                    ctx,
                    config.on_decode_error,
                    HttpApiDecodeError::from_issue(ResponseHeaders, issue),
                  ),
                )
            }
          }
        }
        Success(resp)
      }
      Failure(api_err) | FailureWithCleanup(api_err, _) =>
        match
          endpoint.encode_error_response(
            api_err,
            fallback_codecs=config.fallback_error_codecs[:],
          ) {
          Ok(resp) => Success(resp)
          Err(err) =>
            Success(render_decode_error(ctx, config.on_decode_error, err))
        }
      Defect(d) =>
        Failure(
          @Http.HttpServerError::InternalError(
            method_=req.http_method,
            url=req.url,
            description=d.message,
          ),
        )
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
}

///|
fn[A, E] encode_generic_item_stream(
  api_schema : HttpApiSchema[A],
  stream : @Stream.Stream[A, E],
) -> @Stream.Stream[Bytes, @Http.HttpBodyError] {
  @Stream.Stream::from_pull((scope, group) => {
    let up = stream.to_pull(scope, group)
    @Stream.Pull::new(() => {
      match up.next() {
        Emit(items) => {
          let out : Array[Bytes] = []
          for item in items {
            match api_schema.encode_body(item) {
              Ok(BytesBody(b, ..)) => out.push(b)
              Ok(Empty) => ()
              Ok(StreamBody(inner, ..)) =>
                match inner.run_collect() {
                  Success(chunks) =>
                    for c in chunks {
                      out.push(c)
                    }
                  Interrupted(reason) | InterruptedWithCleanup(reason, _) =>
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::interrupt(reason),
                    )
                  _ =>
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(
                        @Http.HttpBodyError::StreamError(
                          "nested stream encode failed",
                        ),
                      ),
                    )
                }
              Err(issue) =>
                return @Stream.PullStep::Halt(
                  @Concurrent.Cause::fail(
                    @Http.HttpBodyError::JsonError(issue.format_flat()),
                  ),
                )
            }
          }
          @Stream.PullStep::Emit(out)
        }
        End => @Stream.PullStep::End
        Halt(cause) =>
          if cause.is_interrupted_only() {
            @Stream.PullStep::Halt(
              cause.map_error(_ => {
                @Http.HttpBodyError::StreamError("response stream interrupted")
              }),
            )
          } else {
            @Stream.PullStep::Halt(
              @Concurrent.Cause::fail(
                @Http.HttpBodyError::StreamError("response stream failed"),
              ),
            )
          }
      }
    })
  })
}

///|
fn[Path, Query, Headers, Payload, Success, Err] compile_stream_handler(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    @Stream.Stream[Success, Err],
    Err,
  ],
  config : RouteRuntimeConfig,
) -> ApiHandler {
  async fn(req, ctx) {
    let ep_req = match decode_endpoint_request(endpoint, req, ctx, config) {
      Ready(r) => r
      Respond(resp) => return Success(resp)
      Halt(outcome) => return outcome
    }
    match
      guarded_async("HttpApiBuilder::stream(\{endpoint.name})", () => {
        handler(ep_req)
      }) {
      Success(item_stream) => {
        let status = endpoint.success_schema.get_status_success()
        let resp = match endpoint.success_schema.get_response_encoding() {
          StreamSse(content_type~) => {
            let byte_stream = endpoint.success_schema.encode_sse_stream(
              item_stream,
              error_schema=endpoint.error_schema.schema(),
            )
            @Http.HttpServerResponse::stream(
              byte_stream,
              status~,
              content_type~,
            )
          }
          StreamNdjson(content_type~) => {
            let byte_stream = endpoint.success_schema.encode_ndjson_stream(
              item_stream,
            )
            @Http.HttpServerResponse::stream(
              byte_stream,
              status~,
              content_type~,
            )
          }
          StreamUint8Array(content_type~) => {
            let byte_stream = encode_generic_item_stream(
              endpoint.success_schema,
              item_stream,
            )
            @Http.HttpServerResponse::stream(
              byte_stream,
              status~,
              content_type~,
            )
          }
          other => {
            let ct = other.content_type().unwrap_or("application/octet-stream")
            let byte_stream = encode_generic_item_stream(
              endpoint.success_schema,
              item_stream,
            )
            @Http.HttpServerResponse::stream(
              byte_stream,
              status~,
              content_type=ct,
            )
          }
        }
        Success(resp)
      }
      Failure(api_err) | FailureWithCleanup(api_err, _) =>
        match
          endpoint.encode_error_response(
            api_err,
            fallback_codecs=config.fallback_error_codecs[:],
          ) {
          Ok(resp) => Success(resp)
          Err(err) =>
            Success(render_decode_error(ctx, config.on_decode_error, err))
        }
      Defect(d) =>
        Failure(
          @Http.HttpServerError::InternalError(
            method_=req.http_method,
            url=req.url,
            description=d.message,
          ),
        )
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
}

///|
fn[Path, Query, Headers, Payload, Success, Err] compile_payload_stream_handler(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (
    EndpointRequest[
      Path,
      Query,
      Headers,
      @Stream.Stream[Payload, HttpApiDecodeError],
    ],
  ) -> @Concurrent.Outcome[Success, Err],
  config : RouteRuntimeConfig,
) -> ApiHandler {
  async fn(req, ctx) {
    let norm_params = match
      normalize_router_params(config.resolved_path, req.params) {
      Some(p) => p
      None =>
        return Success(
          HttpApiError::not_found(message="Not Found").to_empty_response(),
        )
    }
    let effective_req = req.modify(params=norm_params)
    let path_val = match
      endpoint.decode_path_params(norm_params, config.parse_options) {
      Ok(v) => v
      Err(err) =>
        return Success(render_decode_error(ctx, config.on_decode_error, err))
    }
    let query_val = match
      endpoint.decode_query_params(
        effective_req.url_params(),
        config.parse_options,
      ) {
      Ok(v) => v
      Err(err) =>
        return Success(render_decode_error(ctx, config.on_decode_error, err))
    }
    let headers_val = match
      endpoint.decode_request_headers(
        effective_req.headers,
        config.parse_options,
      ) {
      Ok(v) => v
      Err(err) =>
        return Success(render_decode_error(ctx, config.on_decode_error, err))
    }
    // set when the body outgrows the server's max_body_size mid-stream
    let too_large : Ref[Bool] = { val: false, }
    let payload_stream = endpoint.decode_payload_stream_tracked(
      effective_req,
      config.parse_options,
      too_large,
    )
    let ep_req : EndpointRequest[
      Path,
      Query,
      Headers,
      @Stream.Stream[Payload, HttpApiDecodeError],
    ] = {
      path: path_val,
      url_params: query_val,
      headers: headers_val,
      payload: payload_stream,
      request: effective_req,
      context: ctx,
    }
    let outcome = guarded_async(
      "HttpApiBuilder::payload_stream(\{endpoint.name})",
      () => handler(ep_req),
    )
    // like the buffered path: a body past max_body_size is a 413, whatever
    // the handler made of the failed payload stream
    if too_large.val &&
      !(outcome is Interrupted(_) || outcome is InterruptedWithCleanup(_, _)) {
      return Success(HttpApiError::payload_too_large().to_empty_response())
    }
    match outcome {
      Success(val) =>
        match endpoint.encode_success_response(val) {
          Ok(resp) => Success(resp)
          Err(err) =>
            Success(render_decode_error(ctx, config.on_decode_error, err))
        }
      Failure(api_err) | FailureWithCleanup(api_err, _) =>
        match
          endpoint.encode_error_response(
            api_err,
            fallback_codecs=config.fallback_error_codecs[:],
          ) {
          Ok(resp) => Success(resp)
          Err(err) =>
            Success(render_decode_error(ctx, config.on_decode_error, err))
        }
      Defect(d) =>
        Failure(
          @Http.HttpServerError::InternalError(
            method_=req.http_method,
            url=req.url,
            description=d.message,
          ),
        )
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
}

///|
/// Register a typed handler for `endpoint` inside this group builder.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiGroupBuilder::handle(
  self : HttpApiGroupBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    Success,
    Err,
  ],
) -> HttpApiGroupBuilder {
  let routes = self.routes.copy()
  routes.push({
    group_id: Some(self.group_id),
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => compile_typed_handler(endpoint, handler, config),
  })
  { ..self, routes, }
}

///|
/// Register a raw-response handler for `endpoint` inside this group builder
/// (request parts are still schema-validated, while the handler constructs the
/// `@Http.HttpServerResponse` directly).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiGroupBuilder::handle_raw(
  self : HttpApiGroupBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    @Http.HttpServerResponse,
    Err,
  ],
) -> HttpApiGroupBuilder {
  let routes = self.routes.copy()
  routes.push({
    group_id: Some(self.group_id),
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => compile_raw_handler(endpoint, handler, config),
  })
  { ..self, routes, }
}

///|
/// Register a streaming-response handler for `endpoint` inside this group builder
/// supporting `as_stream_sse`, `as_stream_ndjson`, and `as_stream_uint8_array`.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiGroupBuilder::handle_stream(
  self : HttpApiGroupBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    @Stream.Stream[Success, Err],
    Err,
  ],
) -> HttpApiGroupBuilder {
  let routes = self.routes.copy()
  routes.push({
    group_id: Some(self.group_id),
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => compile_stream_handler(endpoint, handler, config),
  })
  { ..self, routes, }
}

///|
/// Register a streaming-payload handler for `endpoint` inside this group builder
/// receiving the decoded request payload as `@Stream.Stream[Payload, HttpApiDecodeError]`.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiGroupBuilder::handle_payload_stream(
  self : HttpApiGroupBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (
    EndpointRequest[
      Path,
      Query,
      Headers,
      @Stream.Stream[Payload, HttpApiDecodeError],
    ],
  ) -> @Concurrent.Outcome[Success, Err],
) -> HttpApiGroupBuilder {
  let routes = self.routes.copy()
  routes.push({
    group_id: Some(self.group_id),
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => {
      compile_payload_stream_handler(endpoint, handler, config)
    },
  })
  { ..self, routes, }
}

///|
/// Server implementation builder that binds typed endpoint and group handlers
/// to an `HttpApi` and compiles them into an `@Http.HttpRouter` or
/// `@Layer.Layer` (Effect `HttpApiBuilder`).
pub struct HttpApiBuilder {
  priv api : HttpApi
  priv routes : Array[CompiledRoute]
  priv extra_routers : Array[@Http.HttpRouter]
  priv http_middlewares : Array[@Http.HttpMiddleware]
  priv api_middlewares : Array[HttpApiMiddleware]
  priv base_context : @Layer.Context
  priv on_decode_error : ((HttpApiDecodeError) -> @Http.HttpServerResponse)?
}

///|
/// Create a new `HttpApiBuilder` for the given `HttpApi` specification.
pub fn HttpApiBuilder::make(
  api : HttpApi,
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> HttpApiBuilder {
  {
    api,
    routes: [],
    extra_routers: [],
    http_middlewares: [],
    api_middlewares: [],
    base_context: context,
    on_decode_error: None,
  }
}

///|
/// Inspect the underlying `HttpApi` specification.
pub fn HttpApiBuilder::api(self : HttpApiBuilder) -> HttpApi {
  self.api
}

///|
/// Type-inference helper mirroring Effect `HttpApiBuilder.handler`.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiBuilder::handler(
  _endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  f : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    Success,
    Err,
  ],
) -> async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
  Success,
  Err,
] {
  f
}

///|
/// Register a typed handler for a single endpoint on this builder.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiBuilder::handle(
  self : HttpApiBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    Success,
    Err,
  ],
  group_id? : String,
) -> HttpApiBuilder {
  let routes = self.routes.copy()
  routes.push({
    group_id,
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => compile_typed_handler(endpoint, handler, config),
  })
  { ..self, routes, }
}

///|
/// Register a raw-response handler for a single endpoint on this builder.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiBuilder::handle_raw(
  self : HttpApiBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    @Http.HttpServerResponse,
    Err,
  ],
  group_id? : String,
) -> HttpApiBuilder {
  let routes = self.routes.copy()
  routes.push({
    group_id,
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => compile_raw_handler(endpoint, handler, config),
  })
  { ..self, routes, }
}

///|
/// Register a streaming-response handler for a single endpoint on this builder
/// supporting `as_stream_sse`, `as_stream_ndjson`, and `as_stream_uint8_array`.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiBuilder::handle_stream(
  self : HttpApiBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    @Stream.Stream[Success, Err],
    Err,
  ],
  group_id? : String,
) -> HttpApiBuilder {
  let routes = self.routes.copy()
  routes.push({
    group_id,
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => compile_stream_handler(endpoint, handler, config),
  })
  { ..self, routes, }
}

///|
/// Register a streaming-payload handler for a single endpoint on this builder
/// receiving the decoded request payload as `@Stream.Stream[Payload, HttpApiDecodeError]`.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiBuilder::handle_payload_stream(
  self : HttpApiBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (
    EndpointRequest[
      Path,
      Query,
      Headers,
      @Stream.Stream[Payload, HttpApiDecodeError],
    ],
  ) -> @Concurrent.Outcome[Success, Err],
  group_id? : String,
) -> HttpApiBuilder {
  let routes = self.routes.copy()
  routes.push({
    group_id,
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => {
      compile_payload_stream_handler(endpoint, handler, config)
    },
  })
  { ..self, routes, }
}

///|
/// Register a group of handlers using a callback receiving an `HttpApiGroupBuilder`
/// (Effect `HttpApiBuilder.group`).
pub fn HttpApiBuilder::group(
  self : HttpApiBuilder,
  group_id : String,
  build : (HttpApiGroupBuilder) -> HttpApiGroupBuilder,
) -> HttpApiBuilder {
  self.add_group(build(HttpApiGroupBuilder::make(group_id)))
}

///|
/// Attach a pre-constructed `HttpApiGroupBuilder` to this builder.
pub fn HttpApiBuilder::add_group(
  self : HttpApiBuilder,
  group_builder : HttpApiGroupBuilder,
) -> HttpApiBuilder {
  let routes = self.routes.copy()
  for r in group_builder.routes {
    let gb_mws = group_builder.middlewares.copy()
    for m in r.group_builder_middlewares {
      gb_mws.push(m)
    }
    routes.push({ ..r, group_builder_middlewares: gb_mws, })
  }
  { ..self, routes, }
}

///|
/// Attach an extra API-level `HttpApiMiddleware` to this builder.
pub fn HttpApiBuilder::middleware(
  self : HttpApiBuilder,
  mw : HttpApiMiddleware,
) -> HttpApiBuilder {
  let mws = self.api_middlewares.copy()
  mws.push(mw)
  { ..self, api_middlewares: mws, }
}

///|
/// Attach a low-level `@Http.HttpMiddleware` (such as CORS, logger, or tracer)
/// to the compiled router.
pub fn HttpApiBuilder::use_http_middleware(
  self : HttpApiBuilder,
  mw : @Http.HttpMiddleware,
) -> HttpApiBuilder {
  let mws = self.http_middlewares.copy()
  mws.push(mw)
  { ..self, http_middlewares: mws, }
}

///|
/// Merge additional services into the base `@Layer.Context` supplied to handlers
/// and middlewares.
pub fn HttpApiBuilder::with_context(
  self : HttpApiBuilder,
  context : @Layer.Context,
) -> HttpApiBuilder {
  { ..self, base_context: self.base_context.merge(context), }
}

///|
/// Override how `HttpApiDecodeError` is rendered into an `@Http.HttpServerResponse`.
pub fn HttpApiBuilder::with_decode_error_handler(
  self : HttpApiBuilder,
  render : (HttpApiDecodeError) -> @Http.HttpServerResponse,
) -> HttpApiBuilder {
  { ..self, on_decode_error: Some(render), }
}

///|
/// Mount an auxiliary `@Http.HttpRouter` (for example, Swagger or Scalar docs)
/// alongside the API routes.
pub fn HttpApiBuilder::mount_router(
  self : HttpApiBuilder,
  router : @Http.HttpRouter,
) -> HttpApiBuilder {
  let extras = self.extra_routers.copy()
  extras.push(router)
  { ..self, extra_routers: extras, }
}

///|
/// Mount Swagger UI + `/openapi.json` routes derived from this builder's `HttpApi`.
pub fn HttpApiBuilder::with_swagger(
  self : HttpApiBuilder,
  path~ : String = "/docs",
  openapi_path~ : String = "/openapi.json",
) -> HttpApiBuilder {
  self.mount_router(HttpApiSwagger::make_router(self.api, path~, openapi_path~))
}

///|
/// Mount Scalar API Reference UI + `/openapi.json` routes derived from this builder's `HttpApi`.
pub fn HttpApiBuilder::with_scalar(
  self : HttpApiBuilder,
  path~ : String = "/docs",
  openapi_path~ : String = "/openapi.json",
  config? : ScalarConfig,
) -> HttpApiBuilder {
  self.mount_router(
    HttpApiScalar::make_router(self.api, path~, openapi_path~, config?),
  )
}

///|
fn wrap_middleware_chain(
  mws : Array[HttpApiMiddleware],
  handler : ApiHandler,
) -> ApiHandler {
  let mut wrapped = handler
  let mut i = mws.length() - 1
  while i >= 0 {
    wrapped = mws[i].apply(wrapped)
    i -= 1
  }
  wrapped
}

///|
fn match_colon_suffix_path(
  route_path : String,
  actual_path : String,
) -> Map[String, String]? {
  let norm_route = normalize_api_path(route_path)
  let norm_actual = normalize_api_path(actual_path)
  if norm_route == "/" {
    return if norm_actual == "/" { Some(Map([])) } else { None }
  }
  let r_segs : Array[String] = []
  for part in norm_route.split("/") {
    let s = part.to_owned()
    if !s.is_empty() {
      r_segs.push(s)
    }
  }
  let a_segs : Array[String] = []
  for part in norm_actual.split("/") {
    let s = part.to_owned()
    if !s.is_empty() {
      a_segs.push(s)
    }
  }
  if r_segs.length() != a_segs.length() {
    return None
  }
  let params : Map[String, String] = Map([])
  for i = 0; i < r_segs.length(); i = i + 1 {
    let rp = r_segs[i]
    guard percent_decode_path_segment(a_segs[i]) is Some(ap) else {
      return None
    }
    match split_param_segment(rp) {
      Some((name, suffix)) =>
        if suffix.is_empty() {
          params[name] = ap
        } else {
          if !ap.has_suffix(suffix) {
            return None
          }
          params[name] = slice_str(ap, 0, ap.length() - suffix.length())
        }
      None => if rp != ap { return None }
    }
  }
  Some(params)
}

///|
fn HttpApiBuilder::compile_route_app(
  self : HttpApiBuilder,
  route : CompiledRoute,
) -> (String, @Http.HttpApp) {
  let mws : Array[HttpApiMiddleware] = []
  for m in self.api.middlewares() {
    mws.push(m)
  }
  for m in self.api_middlewares {
    mws.push(m)
  }
  let fallback_error_codecs : Array[ErasedErrorCodec] = []
  for c in self.api.error_codecs() {
    fallback_error_codecs.push(c)
  }
  let mut resolved_path = route.fallback_path
  let mut resolved_parse_options = self.api.get_slot_parse_options()
  match self.api.resolve_endpoint_meta(route.endpoint_name, route.group_id) {
    Some((group, ep_spec)) => {
      resolved_path = ep_spec.path
      if group.get_parse_options() is Some(g_opts) {
        resolved_parse_options = g_opts
      }
      if ep_spec.parse_options is Some(e_opts) {
        resolved_parse_options = e_opts
      }
      for c in group.error_codecs() {
        fallback_error_codecs.push(c)
      }
      for m in group.middlewares() {
        mws.push(m)
      }
      for m in ep_spec.middlewares {
        mws.push(m)
      }
    }
    None =>
      for m in route.endpoint_middlewares {
        mws.push(m)
      }
  }
  if route.endpoint_parse_options is Some(ep_opts) {
    resolved_parse_options = ep_opts
  }
  let config : RouteRuntimeConfig = {
    resolved_path,
    parse_options: resolved_parse_options,
    on_decode_error: self.on_decode_error,
    fallback_error_codecs,
  }
  let core = (route.build_core)(config)
  let with_gb_mws = wrap_middleware_chain(route.group_builder_middlewares, core)
  let wrapped = wrap_middleware_chain(mws, with_gb_mws)
  let base_ctx = self.base_context
  let app : @Http.HttpApp = async fn(req) { wrapped(req, base_ctx) }
  (resolved_path, app)
}

///|
/// Compile a single endpoint handler into a standalone `@Http.HttpRouter`
/// (Effect `HttpApiBuilder.handlerToRoute`).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiBuilder::handler_to_route(
  self : HttpApiBuilder,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    Success,
    Err,
  ],
  group_id? : String,
) -> @Http.HttpRouter {
  let route : CompiledRoute = {
    group_id,
    endpoint_name: endpoint.name,
    http_method: endpoint.http_method,
    fallback_path: endpoint.path,
    endpoint_middlewares: endpoint.middlewares.copy(),
    group_builder_middlewares: [],
    endpoint_parse_options: endpoint.parse_options,
    build_core: config => compile_typed_handler(endpoint, handler, config),
  }
  let (resolved_path, app) = self.compile_route_app(route)
  @Http.HttpRouter::empty().add(route.http_method, resolved_path, app)
}

///|
/// Compile a single endpoint handler into a standalone `@Http.HttpApp`
/// (Effect `HttpApiBuilder.endpoint`).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiBuilder::endpoint(
  api : HttpApi,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  handler : async (EndpointRequest[Path, Query, Headers, Payload]) -> @Concurrent.Outcome[
    Success,
    Err,
  ],
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> @Http.HttpApp {
  HttpApiBuilder::make(api, context~)
  .handle(endpoint, handler)
  .to_router()
  .to_http_app()
}

///|
/// Extract credentials matching `scheme` from an incoming server request
/// (Effect `HttpApiBuilder.securityDecode`).
pub fn HttpApiBuilder::security_decode(
  scheme : HttpApiSecurity,
  request : @Http.HttpServerRequest,
) -> SecurityCredential? {
  scheme.decode_security(request)
}

///|
/// Set a security cookie carrying a redacted secret on an `@Http.HttpServerResponse`
/// (Effect `HttpApiBuilder.securitySetCookie`).
pub fn HttpApiBuilder::security_set_cookie(
  scheme : HttpApiSecurity,
  response : @Http.HttpServerResponse,
  value : @Config.Redacted[String],
  options? : @Http.CookieOptions,
) -> @Http.HttpServerResponse raise @Http.CookiesError {
  scheme.set_cookie_response(response, value, options?)
}

///|
/// Compile all registered endpoint handlers, middlewares, and mounted routers
/// into an immutable `@Http.HttpRouter`.
pub fn HttpApiBuilder::to_router(self : HttpApiBuilder) -> @Http.HttpRouter {
  let mut router = @Http.HttpRouter::empty()
  // Group routes that share the same HTTP method + router shape when colon
  // action suffixes (e.g. `/:id:wait` vs `/:id:cancel`) are present.
  let compiled : Array[(@Http.HttpMethod, String, @Http.HttpApp)] = []
  let shape_counts : Map[String, Int32] = Map([])
  let shape_has_suffix : Map[String, Bool] = Map([])
  for route in self.routes {
    let (resolved_path, app) = self.compile_route_app(route)
    compiled.push((route.http_method, resolved_path, app))
    let key = "\{route.http_method.to_string()} \{route_router_shape(resolved_path)}"
    shape_counts[key] = shape_counts.get(key).unwrap_or(0) + 1
    if route_has_param_suffixes(resolved_path) {
      shape_has_suffix[key] = true
    }
  }
  let emitted_shapes : Map[String, Bool] = Map([])
  for entry in compiled {
    let (meth, resolved_path, app) = entry
    let shape = route_router_shape(resolved_path)
    let key = "\{meth.to_string()} \{shape}"
    if shape_has_suffix.get(key).unwrap_or(false) &&
      shape_counts.get(key).unwrap_or(0) > 1 {
      if emitted_shapes.contains(key) {
        continue
      }
      emitted_shapes[key] = true
      let candidates : Array[(String, @Http.HttpApp)] = []
      for other in compiled {
        let (om, opath, oapp) = other
        if om == meth && route_router_shape(opath) == shape {
          candidates.push((opath, oapp))
        }
      }
      // Prioritize more specific colon-suffix routes ahead of plain :param
      // routes (preserving registration order on ties).
      for i = 1; i < candidates.length(); i = i + 1 {
        let cur = candidates[i]
        let (cur_cnt, cur_len) = colon_suffix_specificity(cur.0)
        let mut j = i
        while j > 0 {
          let (prev_cnt, prev_len) = colon_suffix_specificity(
            candidates[j - 1].0,
          )
          if cur_cnt > prev_cnt || (cur_cnt == prev_cnt && cur_len > prev_len) {
            candidates[j] = candidates[j - 1]
            j -= 1
          } else {
            break
          }
        }
        candidates[j] = cur
      }
      let dispatch_app : @Http.HttpApp = async fn(req) {
        let actual_path = req.path()
        for cand in candidates {
          let (cpath, capp) = cand
          if match_colon_suffix_path(cpath, actual_path) is Some(params) {
            return capp(req.modify(params~))
          }
        }
        Success(
          HttpApiError::not_found(message="Not Found").to_empty_response(),
        )
      }
      router = router.add(meth, shape, dispatch_app)
    } else {
      router = router.add(meth, resolved_path, app)
    }
  }
  for extra in self.extra_routers {
    router = router.concat(extra)
  }
  for mw in self.http_middlewares {
    router = router.use_middleware(mw)
  }
  router
}

///|
/// Build a `@Layer.Layer` that provides the compiled `@Http.HttpRouter` under
/// `@Http.HttpRouter::tag()` (Effect `HttpApiBuilder.layer`).
pub fn[E] HttpApiBuilder::layer(self : HttpApiBuilder) -> @Layer.Layer[E] {
  @Layer.Layer::sync_outcome(@Http.HttpRouter::tag(), fn(ctx) {
    let builder = if ctx.size() > 0 { self.with_context(ctx) } else { self }
    let router = builder.to_router()
    match ctx.get(@Http.HttpRouter::tag()) {
      Some(existing) => Success(existing.concat(router))
      None => Success(router)
    }
  })
}

///|
/// Serve this compiled API on an `@Http.HttpServer` inside `scope`.
pub async fn HttpApiBuilder::serve(
  self : HttpApiBuilder,
  server : @Http.HttpServer,
  scope : @Async.AsyncScope,
  middleware? : @Http.HttpMiddleware,
) -> @Concurrent.Outcome[Unit, @Http.HttpServerError] noraise {
  server.serve_router(self.to_router(), scope, middleware?)
}
