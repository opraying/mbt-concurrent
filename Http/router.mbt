/// - **Overlay**: higher-order — Immutable HTTP router with path params, wildcards, mounts, middleware, and in-process client adapter.

///|
priv struct RouteEntry {
  http_method : HttpMethod?
  pattern : String
  segments : Array[PathSegment]
  handler : HttpApp
}

///|
/// Immutable HTTP router supporting static paths, named parameters (":id"),
/// optional/regex/multi-param segments, trailing wildcards ("*" or "*rest"),
/// sub-router mounts, and middleware (Effect HttpRouter).
pub struct HttpRouter {
  priv routes : Array[RouteEntry]
  priv middlewares : Array[HttpMiddleware]
}

///|
fn http_router_config() -> RouterConfig {
  {
    ignore_trailing_slash: true,
    ignore_duplicate_slashes: true,
    case_sensitive: true,
    max_param_length: 1048576,
    use_semicolon_delimiter: false,
    decode_static_path: false,
  }
}

///|
fn normalize_route_path(path : String) -> String {
  let trimmed = trim_str(path)
  if trimmed == "" || trimmed == "/" {
    return "/"
  }
  let with_slash = if trimmed.has_prefix("/") { trimmed } else { "/\{trimmed}" }
  if with_slash.length() > 1 && with_slash.has_suffix("/") {
    sub(with_slash, 0, with_slash.length() - 1)
  } else {
    with_slash
  }
}

///|
fn join_route_paths(prefix : String, path : String) -> String {
  let p = normalize_route_path(prefix)
  let r = normalize_route_path(path)
  if p == "/" {
    r
  } else if r == "/" {
    p
  } else {
    p + r
  }
}

///|
fn parse_route_entries(
  http_method : HttpMethod?,
  path : String,
  handler : HttpApp,
) -> Array[RouteEntry] {
  let cfg = http_router_config()
  let norm = normalize_route_path(path)
  let expanded = fmw_expand_optional_paths(norm) catch { _ => [norm] }
  let out : Array[RouteEntry] = []
  for p in expanded {
    let pattern = normalize_route_path(p)
    let segments = match
      (Ok(fmw_parse_pattern(pattern, cfg)) catch { err => Err(err) }) {
      Ok((segs, _)) => segs
      Err(_) => [Static(pattern)]
    }
    out.push({ http_method, pattern, segments, handler, })
  }
  out
}

///|
fn split_request_segments(path : String) -> Array[String] {
  fmw_raw_segments(path, http_router_config())
}

///|
fn strip_mount_prefix(url : String, prefix : String) -> String? {
  let (path, query, _hash) = split_path(url)
  let norm_prefix = normalize_route_path(prefix)
  let norm_path = normalize_route_path(path)
  let stripped_path = if norm_prefix == "/" {
    norm_path
  } else if norm_path == norm_prefix {
    "/"
  } else if norm_path.has_prefix(norm_prefix + "/") {
    sub(norm_path, norm_prefix.length(), norm_path.length())
  } else {
    return None
  }
  if query == "" {
    Some(stripped_path)
  } else if query.has_prefix("?") {
    Some(stripped_path + query)
  } else {
    Some("\{stripped_path}?\{query}")
  }
}

///|
/// An empty router with no routes.
#alias(make)
pub fn HttpRouter::empty() -> HttpRouter {
  { routes: [], middlewares: [], }
}

///|
/// Add a route matching an explicit HTTP method and path pattern.
#alias(route)
pub fn HttpRouter::add(
  self : HttpRouter,
  http_method : HttpMethod,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  let routes = self.routes.copy()
  for entry in parse_route_entries(Some(http_method), path, handler) {
    routes.push(entry)
  }
  { ..self, routes, }
}

///|
/// Add a route matching any HTTP method at path.
pub fn HttpRouter::all(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  let routes = self.routes.copy()
  for entry in parse_route_entries(None, path, handler) {
    routes.push(entry)
  }
  { ..self, routes, }
}

///|
/// Add a GET route.
pub fn HttpRouter::get(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Get, path, handler)
}

///|
/// Add a POST route.
pub fn HttpRouter::post(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Post, path, handler)
}

///|
/// Add a PUT route.
pub fn HttpRouter::put(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Put, path, handler)
}

///|
/// Add a PATCH route.
pub fn HttpRouter::patch(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Patch, path, handler)
}

///|
/// Add a DELETE route.
#alias(delete)
pub fn HttpRouter::del(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Delete, path, handler)
}

///|
/// Add a HEAD route.
pub fn HttpRouter::head(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Head, path, handler)
}

///|
/// Add an OPTIONS route.
pub fn HttpRouter::options(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Options, path, handler)
}

///|
/// Add a TRACE route.
pub fn HttpRouter::trace(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Trace, path, handler)
}

///|
/// Add a QUERY route.
pub fn HttpRouter::query(
  self : HttpRouter,
  path : String,
  handler : HttpApp,
) -> HttpRouter {
  self.add(Query, path, handler)
}

///|
/// Prefix every route in this router with prefix.
#alias(prefix_path)
pub fn HttpRouter::prefix_all(self : HttpRouter, prefix : String) -> HttpRouter {
  let routes : Array[RouteEntry] = []
  for r in self.routes {
    let pattern = join_route_paths(prefix, r.pattern)
    for entry in parse_route_entries(r.http_method, pattern, r.handler) {
      routes.push(entry)
    }
  }
  { ..self, routes, }
}

///|
/// Combine two routers, keeping all routes from self followed by other.
/// If other has middlewares, they apply only to other's routes.
#alias(add_all)
pub fn HttpRouter::concat(self : HttpRouter, other : HttpRouter) -> HttpRouter {
  let routes = self.routes.copy()
  if other.middlewares.is_empty() {
    for r in other.routes {
      routes.push(r)
    }
  } else {
    let mut wrap = HttpMiddleware::identity()
    for mw in other.middlewares {
      wrap = mw.compose(wrap)
    }
    for r in other.routes {
      routes.push({ ..r, handler: wrap.apply(r.handler), })
    }
  }
  { ..self, routes, }
}

///|
/// Mount an HttpApp at prefix. Matching requests have prefix stripped from
/// req.url while req.original_url retains the full path and query.
pub fn HttpRouter::mount_app(
  self : HttpRouter,
  prefix : String,
  app : HttpApp,
) -> HttpRouter {
  let norm_prefix = normalize_route_path(prefix)
  let handler : HttpApp = async fn(request) {
    match strip_mount_prefix(request.url, norm_prefix) {
      Some(stripped) => app(request.modify(url=stripped))
      None =>
        Failure(RouteNotFound(method_=request.http_method, url=request.url))
    }
  }
  if norm_prefix == "/" {
    self.all("/*", handler)
  } else {
    self.all(norm_prefix, handler).all("\{norm_prefix}/*", handler)
  }
}

///|
/// Mount a sub-router at prefix. Matching requests have prefix stripped from
/// req.url while req.original_url retains the full incoming path and query.
pub fn HttpRouter::mount(
  self : HttpRouter,
  prefix : String,
  router : HttpRouter,
) -> HttpRouter {
  self.mount_app(prefix, router.to_http_app())
}

///|
/// Join a route `prefix` and `path` into a single normalized route pattern
/// (Effect HttpRouter.prefixRoute).
pub fn HttpRouter::prefix_route(prefix : String, path : String) -> String {
  join_route_paths(prefix, path)
}

///|
/// Attach a middleware to this router (outermost middlewares wrap inner ones).
#alias(middleware)
#alias(use_)
pub fn HttpRouter::use_middleware(
  self : HttpRouter,
  middleware : HttpMiddleware,
) -> HttpRouter {
  let middlewares = self.middlewares.copy()
  middlewares.push(middleware)
  { ..self, middlewares, }
}

///|
/// Disable request logging for all routes handled by this router
/// (Effect HttpRouter.disableLogger).
pub fn HttpRouter::disable_logger(self : HttpRouter) -> HttpRouter {
  self.use_middleware(HttpMiddleware::with_logger_disabled())
}

///|
/// Attach CORS middleware to this router.
pub fn HttpRouter::cors(
  self : HttpRouter,
  options? : CorsOptions,
) -> HttpRouter {
  self.use_middleware(HttpMiddleware::cors(options?))
}

///|
/// Wrap every route on this router with a per-request transformation or
/// request-scoped dependency setup function `provide`
/// (Effect `HttpRouter.provideRequest`). Failures short-circuit before the
/// route handler executes.
pub fn HttpRouter::provide_request(
  self : HttpRouter,
  provide : async (HttpServerRequest) -> @Concurrent.Outcome[
    HttpServerRequest,
    HttpServerError,
  ],
) -> HttpRouter {
  self.use_middleware(
    HttpMiddleware::make(app => {
      async fn(request) {
        match guarded("HttpRouter.provide_request", () => provide(request)) {
          Success(enriched) => app(enriched)
          Failure(err) => Failure(err)
          FailureWithCleanup(err, c) => FailureWithCleanup(err, c)
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
      }
    }),
  )
}

///|
fn router_request_envelope_no_body(
  request : HttpServerRequest,
) -> Map[String, Json] {
  let obj : Map[String, Json] = Map([])
  obj["method"] = Json::string(request.http_method.to_string())
  obj["url"] = Json::string(request.url)
  obj["headers"] = headers_to_json(request.headers)
  obj["cookies"] = string_map_to_json(request.cookies())
  obj["pathParams"] = string_map_to_json(request.params)
  obj["searchParams"] = url_params_to_json(request.url_params())
  obj
}

///|
/// Decode `request`'s `{ method, url, headers, cookies, pathParams, searchParams, body }`
/// envelope using `schema` after parsing the JSON body (Effect `HttpRouter.schemaJson`).
pub async fn[A] HttpRouter::schema_json(
  request : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  match request.json() {
    Success(body) => {
      let envelope = router_request_envelope_no_body(request)
      envelope["body"] = body
      match
        schema.decode_result(
          Json::object(envelope),
          errors~,
          on_excess_property~,
        ) {
        Ok(val) => Success(val)
        Err(issue) =>
          Failure(
            RequestParseError(
              method_=request.http_method,
              url=request.url,
              description=issue.format(),
              body_too_large=false,
            ),
          )
      }
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Decode `request`'s `{ method, url, headers, cookies, pathParams, searchParams }`
/// envelope with `schema` without reading the request body
/// (Effect `HttpRouter.schemaNoBody`).
pub fn[A] HttpRouter::schema_no_body(
  request : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> A raise HttpServerError {
  let envelope = router_request_envelope_no_body(request)
  match
    schema.decode_result(Json::object(envelope), errors~, on_excess_property~) {
    Ok(val) => val
    Err(issue) =>
      raise RequestParseError(
        method_=request.http_method,
        url=request.url,
        description=issue.format(),
        body_too_large=false,
      )
  }
}

///|
/// Decode merged search parameters and route path parameters with `schema`; when
/// a key appears in both, the path parameter wins (Effect `HttpRouter.schemaParams`).
pub fn[A] HttpRouter::schema_params(
  request : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> A raise HttpServerError {
  let obj : Map[String, Json] = Map([])
  for k, values in request.url_params().to_record() {
    if values.length() == 1 {
      obj[k] = Json::string(values[0])
    } else {
      obj[k] = Json::array(values.map(v => Json::string(v)))
    }
  }
  for k, v in request.params {
    obj[k] = Json::string(v)
  }
  match schema.decode_result(Json::object(obj), errors~, on_excess_property~) {
    Ok(val) => val
    Err(issue) =>
      raise RequestParseError(
        method_=request.http_method,
        url=request.url,
        description=issue.format(),
        body_too_large=false,
      )
  }
}

///|
/// Decode the matched route path parameters of `request` with `schema`
/// (Effect `HttpRouter.schemaPathParams`).
pub fn[A] HttpRouter::schema_path_params(
  request : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> A raise HttpServerError {
  match
    schema.decode_result(
      string_map_to_json(request.params),
      errors~,
      on_excess_property~,
    ) {
    Ok(val) => val
    Err(issue) =>
      raise RequestParseError(
        method_=request.http_method,
        url=request.url,
        description=issue.format(),
        body_too_large=false,
      )
  }
}

///|
/// Number of registered routes.
pub fn HttpRouter::route_count(self : HttpRouter) -> Int32 {
  self.routes.length()
}

///|
/// Compile this router into an HttpApp. Static routes take precedence over
/// parameterized routes, which take precedence over wildcards; ties preserve
/// registration order. A HEAD request that matches no route falls back to the
/// GET routes (Effect HttpRouter); servers omit the body of HEAD responses.
/// Unmatched requests fail with RouteNotFound (404).
#alias(to_http_effect)
pub fn HttpRouter::to_http_app(self : HttpRouter) -> HttpApp {
  let routes = self.routes.copy()
  let cfg = http_router_config()
  let find_route = (http_method : HttpMethod, actual : Array[String]) => {
    let mut best_entry : RouteEntry? = None
    let mut best_params : Map[String, String]? = None
    for entry in routes {
      let method_ok = match entry.http_method {
        Some(m) => m == http_method
        None => true
      }
      if !method_ok {
        continue
      }
      if fmw_match_segments(entry.segments, actual, cfg) is Some(extracted) {
        let better = match best_entry {
          None => true
          Some(best) =>
            fmw_compare_priority(
              entry.segments,
              entry.http_method is Some(_),
              best.segments,
              best.http_method is Some(_),
            ) >
            0
        }
        if better {
          best_entry = Some(entry)
          best_params = Some(extracted)
        }
      }
    }
    match (best_entry, best_params) {
      (Some(entry), Some(extracted)) => Some((entry, extracted))
      _ => None
    }
  }
  let base_app : HttpApp = async fn(request) {
    let actual = split_request_segments(request.path())
    let found = match find_route(request.http_method, actual) {
      None if request.http_method is Head => find_route(Get, actual)
      other => other
    }
    match found {
      Some((entry, extracted)) => {
        let merged : Map[String, String] = Map([])
        for k, v in request.params {
          merged[k] = v
        }
        for k, v in extracted {
          merged[k] = v
        }
        run_app(entry.handler, request.modify(params=merged))
      }
      None =>
        Failure(RouteNotFound(method_=request.http_method, url=request.url))
    }
  }
  let mut app = base_app
  for mw in self.middlewares {
    app = mw.apply(app)
  }
  app
}

///|
/// Dispatch a single request through this router.
pub async fn HttpRouter::handle(
  self : HttpRouter,
  request : HttpServerRequest,
) -> HttpServerOutcome noraise {
  run_app(self.to_http_app(), request)
}

///|
/// Turn this router into an in-process HttpClient suitable for testing without
/// opening a network socket (works identically on native, wasm, and js).
pub fn HttpRouter::to_client(self : HttpRouter) -> HttpClient {
  let app = self.to_http_app()
  HttpClient::make(async fn(request, _scope) {
    let server_req = HttpServerRequest::from_client_request(request) catch {
      err =>
        return Failure(
          InvalidUrlError(
            method_=request.http_method,
            url=request.url_string(),
            description=@debug.to_string(err),
          ),
        )
    }
    let response = match run_app(app, server_req) {
      Success(response) => response
      Failure(err) | FailureWithCleanup(err, _) => err.to_response()
      Defect(_) => HttpServerResponse::empty(status=500)
      Interrupted(reason) => return Interrupted(reason)
      InterruptedWithCleanup(reason, cleanup) =>
        return InterruptedWithCleanup(reason, cleanup)
    }
    let response = match server_req.run_pre_response_handlers(response) {
      Success(resp) => resp
      Failure(err) | FailureWithCleanup(err, _) => err.to_response()
      Defect(_) => HttpServerResponse::empty(status=500)
      Interrupted(reason) => return Interrupted(reason)
      InterruptedWithCleanup(reason, cleanup) =>
        return InterruptedWithCleanup(reason, cleanup)
    }
    Success(response.to_client_response(request))
  })
}

///|
let http_router_tag : @Layer.ServiceTag[HttpRouter] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/HttpRouter",
)

///|
/// Service tag under which an HttpRouter is registered in a @Layer.Context.
pub fn HttpRouter::tag() -> @Layer.ServiceTag[HttpRouter] {
  http_router_tag
}

///|
/// Layer that provides router under HttpRouter::tag().
pub fn[E] HttpRouter::layer(router : HttpRouter) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(http_router_tag, router)
}
