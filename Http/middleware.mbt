/// - **Overlay**: higher-order — Composable HTTP server middleware: logging, CORS, tracing, and X-Forwarded headers.

///|
/// A composable transformation on an HttpApp (Effect HttpMiddleware).
pub struct HttpMiddleware {
  priv transform : (HttpApp) -> HttpApp
}

///|
/// Construct an HttpMiddleware from a function transforming an HttpApp.
pub fn HttpMiddleware::make(f : (HttpApp) -> HttpApp) -> HttpMiddleware {
  { transform: f, }
}

///|
/// Identity middleware that leaves an HttpApp unchanged.
pub fn HttpMiddleware::identity() -> HttpMiddleware {
  { transform: app => app, }
}

///|
/// Apply this middleware to an HttpApp.
pub fn HttpMiddleware::apply(self : HttpMiddleware, app : HttpApp) -> HttpApp {
  (self.transform)(app)
}

///|
/// Compose two middlewares so that self runs outside other.
pub fn HttpMiddleware::compose(
  self : HttpMiddleware,
  other : HttpMiddleware,
) -> HttpMiddleware {
  { transform: app => (self.transform)((other.transform)(app)), }
}

///|
let logger_disabled_header : String = "x-mbt-http-logger-disabled"

///|
/// Request/response logging middleware (Effect HttpMiddleware.logger).
/// Logs each handled request with method, redacted URL, status code, and
/// duration in milliseconds; failures and defects are logged at Error level.
pub fn HttpMiddleware::logger(
  logger : @Observe.Logger,
  clock? : @Concurrent.Clock,
  disabled_when? : (HttpServerRequest) -> Bool,
) -> HttpMiddleware {
  let clock = clock.unwrap_or(@Async.AsyncClock::live().as_clock())
  HttpMiddleware::make(app => {
    async fn(request) {
      if request.headers.has(logger_disabled_header) ||
        (disabled_when is Some(pred) && pred(request)) {
        return match run_app(app, request) {
          Success(resp) if resp.headers.has(logger_disabled_header) =>
            Success(resp.remove_header(logger_disabled_header))
          other => other
        }
      }
      let start_ms = clock.now_ms()
      let out = run_app(app, request)
      if out is Success(resp) && resp.headers.has(logger_disabled_header) {
        return Success(resp.remove_header(logger_disabled_header))
      }
      let elapsed_ms = clock.now_ms() - start_ms
      let url = UrlParams::redact_url(request.url)
      let meth = HttpMethod::to_string(request.http_method)
      match out {
        Success(response) => {
          let level : @Observe.LogLevel = if response.status >= 500 {
            Error
          } else if response.status >= 400 {
            Warn
          } else {
            Info
          }
          logger.log(level, "Sent HTTP response", annotations=[
            ("http.method", meth),
            ("http.url", url),
            ("http.status", response.status.to_string()),
            ("http.duration_ms", elapsed_ms.to_string()),
          ])
        }
        Failure(err) | FailureWithCleanup(err, _) =>
          logger.error("HTTP handler failed: \{err.message()}", annotations=[
            ("http.method", meth),
            ("http.url", url),
            ("http.status", err.to_response().status.to_string()),
            ("http.duration_ms", elapsed_ms.to_string()),
          ])
        Defect(defect) =>
          logger.error("HTTP handler defect: \{defect.message}", annotations=[
            ("http.method", meth),
            ("http.url", url),
            ("http.status", "500"),
            ("http.duration_ms", elapsed_ms.to_string()),
          ])
        Interrupted(reason) | InterruptedWithCleanup(reason, _) =>
          logger.warn("HTTP handler interrupted: \{@debug.to_string(reason)}", annotations=[
            ("http.method", meth),
            ("http.url", url),
            ("http.status", "503"),
            ("http.duration_ms", elapsed_ms.to_string()),
          ])
      }
      out
    }
  })
}

///|
/// Configuration for CORS response headers (Effect HttpMiddleware.cors).
#derive(Eq, @debug.Debug)
pub(all) struct CorsOptions {
  allowed_origins : Array[String]
  allowed_methods : Array[HttpMethod]
  allowed_headers : Array[String]
  exposed_headers : Array[String]
  max_age : Int32?
  credentials : Bool
}

///|
/// Build CorsOptions with Effect-compatible defaults: wildcard origin,
/// standard methods (GET, HEAD, PUT, PATCH, POST, DELETE), and credentials off.
pub fn CorsOptions::new(
  allowed_origins? : ArrayView[String],
  allowed_methods? : ArrayView[HttpMethod],
  allowed_headers? : ArrayView[String],
  exposed_headers? : ArrayView[String],
  max_age? : Int32,
  credentials~ : Bool = false,
) -> CorsOptions {
  let origins = match allowed_origins {
    Some(xs) => xs.to_owned()
    None => ["*"]
  }
  let methods = match allowed_methods {
    Some(xs) => xs.to_owned()
    None => [Get, Head, Put, Patch, Post, Delete]
  }
  let headers = match allowed_headers {
    Some(xs) => xs.to_owned()
    None => []
  }
  let exposed = match exposed_headers {
    Some(xs) => xs.to_owned()
    None => []
  }
  {
    allowed_origins: origins,
    allowed_methods: methods,
    allowed_headers: headers,
    exposed_headers: exposed,
    max_age,
    credentials,
  }
}

///|
fn append_vary(headers : Headers, token : String) -> Headers {
  match headers.get("vary") {
    None => headers.set("vary", token)
    Some(existing) => {
      let target = token.to_lower()
      for part in split_str(existing, ",") {
        let entry = trim_str(part).to_lower()
        if entry == target || entry == "*" {
          return headers
        }
      }
      headers.set("vary", "\{existing}, \{token}")
    }
  }
}

///|
fn resolve_cors_origin(
  options : CorsOptions,
  request_origin : String?,
) -> (String?, Bool) {
  if options.allowed_origins.is_empty() {
    return (None, false)
  }
  let has_wildcard = options.allowed_origins.iter().any(o => o == "*")
  if has_wildcard {
    if options.credentials {
      match request_origin {
        Some(origin) => (Some(origin), true)
        None => (None, false)
      }
    } else {
      (Some("*"), false)
    }
  } else {
    match request_origin {
      Some(origin) =>
        if options.allowed_origins.iter().any(o => o == origin) {
          (Some(origin), true)
        } else {
          (None, true)
        }
      None => (None, true)
    }
  }
}

///|
/// Cross-Origin Resource Sharing middleware (Effect HttpMiddleware.cors).
/// Responds directly to CORS preflight OPTIONS requests and attaches CORS
/// headers (and Vary: Origin when appropriate) to normal responses.
pub fn HttpMiddleware::cors(options? : CorsOptions) -> HttpMiddleware {
  let opts = options.unwrap_or(CorsOptions::new())
  let methods_header = opts.allowed_methods
    .map(m => HttpMethod::to_string(m))
    .join(", ")
  let allowed_headers_str = opts.allowed_headers.join(", ")
  let exposed_headers_str = opts.exposed_headers.join(", ")
  HttpMiddleware::make(app => {
    async fn(request) {
      let origin = request.headers.get("origin")
      let (allow_origin, vary_origin) = resolve_cors_origin(opts, origin)
      let is_preflight = request.http_method is Options &&
        origin is Some(_) &&
        request.headers.has("access-control-request-method")
      if is_preflight {
        let mut headers = Headers::empty()
        if allow_origin is Some(o) {
          headers = headers.set("access-control-allow-origin", o)
        }
        if vary_origin {
          headers = append_vary(headers, "Origin")
        }
        if opts.credentials && allow_origin is Some(_) {
          headers = headers.set("access-control-allow-credentials", "true")
        }
        if methods_header != "" {
          headers = headers.set("access-control-allow-methods", methods_header)
        }
        if allowed_headers_str != "" {
          headers = headers.set(
            "access-control-allow-headers", allowed_headers_str,
          )
        } else if request.headers.get("access-control-request-headers")
          is Some(req_hdrs) {
          headers = headers.set("access-control-allow-headers", req_hdrs)
          headers = append_vary(headers, "Access-Control-Request-Headers")
        }
        if opts.max_age is Some(secs) {
          headers = headers.set("access-control-max-age", secs.to_string())
        }
        return Success(HttpServerResponse::empty(status=204, headers~))
      }
      let out = run_app(app, request)
      match out {
        Success(response) => {
          let mut headers = response.headers
          if allow_origin is Some(o) {
            headers = headers.set("access-control-allow-origin", o)
          }
          if vary_origin {
            headers = append_vary(headers, "Origin")
          }
          if opts.credentials && allow_origin is Some(_) {
            headers = headers.set("access-control-allow-credentials", "true")
          }
          if exposed_headers_str != "" && allow_origin is Some(_) {
            headers = headers.set(
              "access-control-expose-headers", exposed_headers_str,
            )
          }
          Success({ ..response, headers, })
        }
        other => other
      }
    }
  })
}

///|
/// Distributed tracing middleware (Effect HttpMiddleware.tracer).
/// Extracts upstream W3C traceparent / B3 context from request headers,
/// records a Server span on tracer with standard HTTP semantic attributes,
/// and marks the span failed on 5xx responses or handler failures.
pub fn HttpMiddleware::tracer(
  tracer : @Observe.Tracer,
  span_name? : (HttpServerRequest) -> String,
  disabled_when? : (HttpServerRequest) -> Bool,
) -> HttpMiddleware {
  HttpMiddleware::make(app => {
    async fn(request) {
      if disabled_when is Some(pred) && pred(request) {
        return app(request)
      }
      let name = match span_name {
        Some(f) => f(request)
        None => "http.server \{request.http_method}"
      }
      let attrs : Array[(String, String)] = [
        ("http.request.method", HttpMethod::to_string(request.http_method)),
        ("url.path", request.path()),
        ("url.full", UrlParams::redact_url(request.original_url)),
      ]
      let links : Array[@Observe.SpanLink] = []
      if HttpTraceContext::from_headers(request.headers) is Some(remote) {
        attrs.push(("http.trace.parent_trace_id", remote.trace_id))
        attrs.push(("http.trace.parent_span_id", remote.span_id))
        links.push({
          trace_id: remote.trace_id,
          span_id: remote.span_id,
          attributes: [("http.trace.source", "incoming")],
        })
      }
      let span = tracer.start_span(
        name,
        kind=Server,
        attributes=attrs[:],
        links=links[:],
      )
      let out = run_app(app, request)
      match out {
        Success(response) => {
          span.set_attribute(
            "http.response.status_code",
            response.status.to_string(),
          )
          if response.status >= 500 {
            span.set_attribute("error.type", response.status.to_string())
            span.end(status=Failed("HTTP \{response.status}"))
          } else {
            span.end(status=Succeeded)
          }
        }
        Failure(err) | FailureWithCleanup(err, _) => {
          let status = err.to_response().status
          span.set_attribute("http.response.status_code", status.to_string())
          span.set_attribute("error.type", status.to_string())
          span.end(status=Failed(err.message()))
        }
        Defect(defect) => {
          span.set_attribute("http.response.status_code", "500")
          span.set_attribute("error.type", "defect")
          span.end(status=Failed(defect.message))
        }
        Interrupted(reason) | InterruptedWithCleanup(reason, _) => {
          span.set_attribute("http.response.status_code", "503")
          span.end(status=Interrupted(reason))
        }
      }
      out
    }
  })
}

///|
/// Apply X-Forwarded-Host and X-Forwarded-For headers onto incoming requests
/// (Effect HttpMiddleware.xForwardedHeaders). When trusted_proxies is supplied,
/// headers are applied only if the request remote_address matches one of them.
pub fn HttpMiddleware::x_forwarded_headers(
  trusted_proxies? : ArrayView[String],
) -> HttpMiddleware {
  let trusted : Array[String]? = match trusted_proxies {
    Some(xs) => Some(xs.to_owned())
    None => None
  }
  HttpMiddleware::make(app => {
    async fn(request) {
      let allowed = match trusted {
        None => true
        Some(list) =>
          match request.remote_address {
            Some(addr) => list.iter().any(p => p == addr || addr.has_prefix(p))
            None => false
          }
      }
      if !allowed {
        return app(request)
      }
      let mut headers = request.headers
      let mut remote_address = request.remote_address
      if headers.get("x-forwarded-host") is Some(host) {
        let first = trim_str(split_str(host, ",")[0])
        if first != "" {
          headers = headers.set("host", first)
        }
      }
      if headers.get("x-forwarded-for") is Some(xff) {
        let first = trim_str(split_str(xff, ",")[0])
        if first != "" {
          remote_address = Some(first)
        }
      }
      app(request.modify(headers~, remote_address?))
    }
  })
}

///|
/// Middleware that suppresses `HttpMiddleware::logger` output for the wrapped
/// application (Effect HttpMiddleware.withLoggerDisabled).
pub fn HttpMiddleware::with_logger_disabled() -> HttpMiddleware {
  HttpMiddleware::make(app => {
    async fn(request) {
      let marked_req = request.modify(
        headers=request.headers.set(logger_disabled_header, "1"),
      )
      match run_app(app, marked_req) {
        Success(resp) => Success(resp.set_header(logger_disabled_header, "1"))
        other => other
      }
    }
  })
}

///|
/// Configuration holding URL patterns for which HTTP server tracing is disabled.
#derive(Eq, @debug.Debug)
pub struct TracerDisabledUrls {
  patterns : Array[String]
}

///|
let tracer_disabled_urls_tag : @Layer.ServiceTag[TracerDisabledUrls] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/TracerDisabledUrls",
)

///|
/// Service tag under which `TracerDisabledUrls` is registered in a `@Layer.Context`.
pub fn TracerDisabledUrls::tag() -> @Layer.ServiceTag[TracerDisabledUrls] {
  tracer_disabled_urls_tag
}

///|
/// Layer disabling HTTP tracing for requests whose path or URL matches any of
/// `patterns` (supports exact match or `*` glob wildcards)
/// (Effect HttpMiddleware.layerTracerDisabledForUrls).
pub fn[E] HttpMiddleware::layer_tracer_disabled_for_urls(
  patterns : ArrayView[String],
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(tracer_disabled_urls_tag, {
    patterns: patterns.to_owned(),
  })
}

///|
fn wildcard_match(pattern : String, text : String) -> Bool {
  let p = pattern.to_array()
  let t = text.to_array()
  let mut pi = 0
  let mut ti = 0
  let mut star_pi = -1
  let mut star_ti = 0
  while ti < t.length() {
    if pi < p.length() && (p[pi] == t[ti] || p[pi] == '?') {
      pi = pi + 1
      ti = ti + 1
    } else if pi < p.length() && p[pi] == '*' {
      star_pi = pi
      star_ti = ti
      pi = pi + 1
    } else if star_pi >= 0 {
      pi = star_pi + 1
      star_ti = star_ti + 1
      ti = star_ti
    } else {
      return false
    }
  }
  while pi < p.length() && p[pi] == '*' {
    pi = pi + 1
  }
  pi == p.length()
}

///|
/// Check whether HTTP tracing is disabled for `request` according to
/// `TracerDisabledUrls` stored in `ctx`
/// (Effect HttpMiddleware.isTracerDisabledUnsafe).
pub fn HttpMiddleware::is_tracer_disabled_unsafe(
  ctx : @Layer.Context,
  request : HttpServerRequest,
) -> Bool {
  guard ctx.get(tracer_disabled_urls_tag) is Some(cfg) else { return false }
  let req_path = request.path()
  for pat in cfg.patterns {
    if wildcard_match(pat, req_path) ||
      wildcard_match(pat, request.url) ||
      wildcard_match(pat, request.original_url) {
      return true
    }
  }
  false
}

///|
/// Middleware that parses and normalizes URL search parameters on incoming
/// requests (Effect HttpMiddleware.searchParamsParser).
pub fn HttpMiddleware::search_params_parser() -> HttpMiddleware {
  HttpMiddleware::make(app => {
    async fn(request) {
      let (path, raw_query, _) = split_path(request.url)
      let parsed = UrlParams::from_string(raw_query)
      let normalized_url = if parsed.is_empty() {
        path
      } else {
        "\{path}?\{parsed.to_string()}"
      }
      app(request.modify(url=normalized_url))
    }
  })
}

///|
fn default_compressible(content_type : String) -> Bool {
  let norm = normalize_media_type(content_type)
  norm.has_prefix("text/") ||
  norm == "application/json" ||
  norm == "application/javascript" ||
  norm == "application/xml" ||
  norm == "application/xhtml+xml" ||
  norm == "image/svg+xml" ||
  norm == "application/wasm" ||
  norm.has_suffix("+json") ||
  norm.has_suffix("+xml")
}

///|
fn parse_quality_strict(raw : String) -> Double? {
  if raw == "0" {
    return Some(0.0)
  }
  if raw == "1" {
    return Some(1.0)
  }
  if raw.has_prefix("0.") {
    let frac = sub(raw, 2, raw.length())
    if frac.length() > 3 {
      return None
    }
    let mut denom = 1.0
    let mut num = 0.0
    for c in frac {
      if !c.is_ascii_digit() {
        return None
      }
      denom = denom * 10.0
      num = num * 10.0 + (c.to_int() - 48).to_double()
    }
    return Some(if denom == 1.0 { 0.0 } else { num / denom })
  }
  if raw.has_prefix("1.") {
    let frac = sub(raw, 2, raw.length())
    if frac.length() > 3 {
      return None
    }
    for c in frac {
      if c != '0' {
        return None
      }
    }
    return Some(1.0)
  }
  None
}

///|
fn parse_accept_encoding(header : String) -> Map[String, Double]? {
  let accepted : Map[String, Double] = Map([])
  for part in split_str(header, ",") {
    let trimmed = trim_str(part).to_lower()
    if trimmed == "" {
      continue
    }
    let segs = split_str(trimmed, ";")
    if segs.length() > 2 {
      return None
    }
    let coding = trim_str(segs[0])
    if coding == "" || !coding.iter().all(is_cookie_name_char) {
      return None
    }
    let q = if segs.length() == 1 {
      1.0
    } else {
      let param = trim_str(segs[1])
      guard param.has_prefix("q=") else { return None }
      match parse_quality_strict(sub(param, 2, param.length())) {
        Some(v) => v
        None => return None
      }
    }
    let norm = if coding == "x-gzip" { "gzip" } else { coding }
    accepted[norm] = q
  }
  Some(accepted)
}

///|
fn negotiate_encoding(
  accept_encoding : String?,
  preferred : Array[CompressionAlgorithm],
) -> CompressionAlgorithm? {
  guard accept_encoding is Some(header) else { return None }
  guard parse_accept_encoding(header) is Some(accepted) else { return None }
  for alg in preferred {
    let q : Double? = match accepted.get(alg.as_str()) {
      Some(v) => Some(v)
      None => accepted.get("*")
    }
    if q is Some(v) && v > 0.0 {
      return Some(alg)
    }
  }
  None
}

///|
fn has_no_transform(cache_control : String) -> Bool {
  for part in split_str(cache_control, ",") {
    if trim_str(part).to_lower() == "no-transform" {
      return true
    }
  }
  false
}

///|
fn apply_compressed_headers(
  headers : Headers,
  alg : CompressionAlgorithm,
  media : String,
  preserve_ct : Bool,
) -> Headers {
  let mut h = headers
    .set("content-encoding", alg.as_str())
    .remove("content-length")
  if preserve_ct && !h.has("content-type") {
    h = h.set("content-type", media)
  }
  if h.get("etag") is Some(etag) && !etag.has_prefix("W/") {
    h = h.set("etag", "W/\{etag}")
  }
  h
}

///|
/// Response compression middleware supporting `gzip` and `deflate` with
/// `Accept-Encoding` content negotiation (server preference order, strict
/// RFC 9110 q-values, `*` / `*;q=0`), `Vary: Accept-Encoding`, `min_size`
/// threshold, `HEAD` header mirroring, strong `ETag` weakening, incremental
/// `StreamBody` compression, and `Cache-Control: no-transform` respect
/// (Effect HttpMiddleware.compression).
pub fn HttpMiddleware::compression(
  algorithms? : ArrayView[CompressionAlgorithm],
  min_size~ : Int32 = 1024,
  compressible? : (String) -> Bool,
) -> HttpMiddleware {
  let preferred = match algorithms {
    Some(xs) => xs.to_owned()
    None => [Gzip, Deflate]
  }
  let is_compressible = compressible.unwrap_or(default_compressible)
  HttpMiddleware::make(app => {
    async fn(request) {
      let out = run_app(app, request)
      guard out is Success(response) else { return out }
      if response.status < 200 ||
        response.status == 204 ||
        response.status == 206 ||
        response.status == 304 {
        return Success(response)
      }
      if response.headers.get("content-encoding") is Some(existing) {
        if trim_str(existing).to_lower() == "identity" {
          return Success(response.remove_header("content-encoding"))
        }
        return Success(response)
      }
      let is_head = request.http_method is Head
      if response.body.is_empty() && !is_head {
        return Success(response)
      }
      if response.headers.get("cache-control") is Some(cc) &&
        has_no_transform(cc) {
        return Success(response)
      }
      let ct = match response.headers.get("content-type") {
        Some(c) => Some(c)
        None => response.body.content_type()
      }
      guard ct is Some(media) && is_compressible(media) else {
        return Success(response)
      }
      let headers_with_vary = append_vary(response.headers, "Accept-Encoding")
      guard negotiate_encoding(
          request.headers.get("accept-encoding"),
          preferred,
        )
        is Some(alg) else {
        if is_head {
          let h = if !headers_with_vary.has("content-type") {
            headers_with_vary.set("content-type", media)
          } else {
            headers_with_vary
          }
          return Success({ ..response, headers: h, body: Empty, })
        }
        return Success({ ..response, headers: headers_with_vary, })
      }
      let known_len : Int64? = match response.body.content_length() {
        Some(n) => Some(n)
        None =>
          match response.headers.get("content-length") {
            Some(s) => parse_digits(trim_str(s))
            None => None
          }
      }
      if known_len is Some(len) && len < min_size.to_int64() {
        if is_head {
          let h = if !headers_with_vary.has("content-type") {
            headers_with_vary.set("content-type", media)
          } else {
            headers_with_vary
          }
          return Success({ ..response, headers: h, body: Empty, })
        }
        return Success({ ..response, headers: headers_with_vary, })
      }
      if is_head {
        let headers = apply_compressed_headers(
          headers_with_vary, alg, media, true,
        )
        return Success({ ..response, headers, body: Empty, })
      }
      match response.body {
        BytesBody(raw, ..) => {
          let compressed = compress_bytes(raw, alg)
          let headers = apply_compressed_headers(
            headers_with_vary, alg, media, false,
          )
          Success({
            ..response,
            headers,
            body: BytesBody(compressed, content_type=media),
          })
        }
        StreamBody(stream, ..) => {
          let compressed_stream = match alg {
            Gzip => stream.compress_gzip()
            Deflate => stream.compress_zlib()
          }
          let headers = apply_compressed_headers(
            headers_with_vary, alg, media, false,
          )
          Success({
            ..response,
            headers,
            body: StreamBody(
              compressed_stream,
              content_type=media,
              content_length=None,
            ),
          })
        }
        Empty => Success(response)
      }
    }
  })
}

///|
fn parse_content_encoding(raw : String) -> Array[CompressionAlgorithm]? {
  let out : Array[CompressionAlgorithm] = []
  for part in split_str(raw, ",") {
    let token = trim_str(part).to_lower()
    if token == "" || token == "identity" {
      continue
    }
    match CompressionAlgorithm::parse(token) {
      Some(alg) => out.push(alg)
      None => return None
    }
  }
  Some(out)
}

///|
/// Request body decompression middleware supporting `gzip` and `deflate`
/// (including stacked encodings in reverse order)
/// (Effect HttpMiddleware.decompression). Unsupported encodings receive
/// `415 Unsupported Media Type` with `Accept-Encoding: gzip, deflate`; corrupt
/// payloads or payloads exceeding `max_decompressed_size` fail with
/// `RequestParseError`.
pub fn HttpMiddleware::decompression(
  max_decompressed_size~ : Int32 = 10485760,
) -> HttpMiddleware {
  HttpMiddleware::make(app => {
    async fn(request) {
      guard request.headers.get("content-encoding") is Some(ce) &&
        request.http_method.has_body() else {
        return app(request)
      }
      guard parse_content_encoding(ce) is Some(codings) else {
        return Success(
          HttpServerResponse::empty(
            status=415,
            headers=Headers::from_input([("accept-encoding", "gzip, deflate")]),
          ),
        )
      }
      if codings.is_empty() {
        return app(request)
      }
      let compressed = match request.bytes() {
        Success(b) => b
        Failure(e) => return Failure(e)
        FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
        Defect(d) => return Defect(d)
      }
      let mut data = compressed
      for i = codings.length() - 1; i >= 0; i = i - 1 {
        match decompress_bytes(data, codings[i], max_decompressed_size) {
          Ok(next) => data = next
          Err((too_large, msg)) =>
            return Failure(
              RequestParseError(
                method_=request.http_method,
                url=request.url,
                description=msg,
                body_too_large=too_large,
              ),
            )
        }
      }
      let stripped_headers = request.headers
        .remove("content-encoding")
        .remove("content-length")
      let ct = stripped_headers
        .get("content-type")
        .unwrap_or("application/octet-stream")
      let decompressed_req : HttpServerRequest = {
        ..request,
        headers: stripped_headers,
        body: BodyCell::from_body(BytesBody(data, content_type=ct)),
      }
      app(decompressed_req)
    }
  })
}

///|
/// Middleware that installs the request's W3C `baggage` header as the request
/// baggage (Effect `HttpMiddleware.baggage`), read with
/// `HttpServerRequest::baggage`. Parsing follows
/// `HttpTraceContext::baggage_from_header`; without the header the current
/// baggage is kept. Forward it with `HttpClient::with_baggage`.
///
/// Baggage is untrusted caller input: validate it before using it for
/// authorization.
pub fn HttpMiddleware::baggage() -> HttpMiddleware {
  HttpMiddleware::make(app => {
    async fn(request) {
      match request.headers.get("baggage") {
        Some(header) =>
          run_app(
            app,
            request.with_baggage(HttpTraceContext::baggage_from_header(header)),
          )
        None => run_app(app, request)
      }
    }
  })
}

///|
/// Whole seconds of `d`, rounded up (`None` when infinite).
fn rate_limit_ceil_seconds(d : @Concurrent.Duration) -> Int64? {
  guard d.is_finite() && d.to_nanos() is Some(n) else { return None }
  let n = if n < 0L { 0L } else { n }
  Some((n + 999_999_999L) / 1_000_000_000L)
}

///|
/// Add quota headers to `response`, unless a rule applied earlier already
/// reported fewer remaining tokens.
fn rate_limit_headers(
  response : HttpServerResponse,
  limit : Int32,
  remaining : Int32,
  reset : @Concurrent.Duration,
  exceeded : Bool,
) -> HttpServerResponse {
  if response.headers.get("ratelimit-remaining") is Some(current) &&
    parse_digits(current) is Some(c) &&
    c < remaining.to_int64() {
    return response
  }
  let headers = [
    ("ratelimit-limit", limit.to_string()),
    ("ratelimit-remaining", remaining.to_string()),
  ]
  match rate_limit_ceil_seconds(reset) {
    None =>
      // Drop a previous rule's reset; keep the app's Retry-After.
      response.remove_header("ratelimit-reset").set_headers(headers[:])
    Some(seconds) => {
      headers.push(("ratelimit-reset", seconds.to_string()))
      if exceeded {
        headers.push(("retry-after", seconds.to_string()))
      }
      response.set_headers(headers[:])
    }
  }
}

///|
/// Rate-limiting middleware (Effect `HttpMiddleware.rateLimit`): each request
/// consumes `tokens` (default 1) from `store` under `key(request)` with
/// `algorithm` (default fixed window) before the app runs.
///
/// Responses carry `RateLimit-Limit`, `RateLimit-Remaining` and
/// `RateLimit-Reset` (seconds until the fixed window resets, or until a token
/// bucket is full again, rounded up). Over quota, the app is skipped
/// and `exceeded_response` (default: an empty 429) is returned with
/// `Retry-After` and `RateLimit-Reset` set to the wait until the request
/// would be allowed (for a token bucket, the wait for enough tokens). With an
/// infinite reset the reset header is omitted and `Retry-After` left as is.
/// When several `rate_limit` middlewares apply, the headers of the rule with
/// the fewest remaining tokens win.
///
/// `key` is the full store key: prefix it per rule (`"login:" + ip`), since
/// rules sharing a key share a counter. A failed app outcome passes through;
/// the response rendered from it gets the headers through a pre-response
/// handler (`HttpServerRequest::append_pre_response_handler`), as in Effect.
pub fn[D : @Concurrent.ToDuration] HttpMiddleware::rate_limit(
  store : @Resilience.RateLimiterMemoryStore,
  limit~ : Int32,
  window~ : D,
  key~ : (HttpServerRequest) -> String,
  algorithm~ : @Resilience.RateLimitAlgorithm = FixedWindow,
  tokens~ : Int32 = 1,
  exceeded_response? : (@Resilience.RateLimitExceededError, HttpServerRequest) -> HttpServerResponse,
) -> HttpMiddleware {
  let window = window.to_duration()
  HttpMiddleware::make(app => {
    async fn(request) {
      match
        store.consume(
          key=key(request),
          limit~,
          window~,
          tokens~,
          algorithm~,
          on_exceeded=Fail,
        ) {
        Err(exceeded) => {
          let response = match exceeded_response {
            Some(f) => f(exceeded, request)
            None => HttpServerResponse::empty(status=429)
          }
          Success(
            rate_limit_headers(
              response,
              exceeded.limit,
              0,
              exceeded.retry_after,
              true,
            ),
          )
        }
        Ok(result) => {
          let remaining = if result.remaining < 0 {
            0
          } else {
            result.remaining
          }
          match run_app(app, request) {
            Success(response) =>
              Success(
                rate_limit_headers(
                  response,
                  result.limit,
                  remaining,
                  result.reset_after,
                  false,
                ),
              )
            other => {
              // The response rendered from the failure carries the quota too.
              request.append_pre_response_handler(fn(_, response) {
                Success(
                  rate_limit_headers(
                    response,
                    result.limit,
                    remaining,
                    result.reset_after,
                    false,
                  ),
                )
              })
              other
            }
          }
        }
      }
    }
  })
}
