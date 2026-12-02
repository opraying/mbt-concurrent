/// - **Overlay**: raii-async — Static file HTTP server with MIME detection, ETag/304, Range, SPA fallback, and path-traversal protection (Effect HttpStaticServer).

///|
/// Static file server capable of serving a directory over `@Platform.FileSystem`
/// with MIME type detection, ETag `If-None-Match` 304 revalidation, byte ranges,
/// `index.html`, SPA fallback, and strict path-traversal rejection
/// (Effect HttpStaticServer).
pub struct HttpStaticServer {
  priv app : HttpApp
  priv prefix : String?
}

///|
fn strip_query_and_hash(url : String) -> String {
  let chars = url.to_array()
  for i = 0; i < chars.length(); i = i + 1 {
    if chars[i] == '?' || chars[i] == '#' {
      return slice_chars(chars, 0, i)
    }
  }
  url
}

///|
fn collapse_leading_slashes(path : String) -> String {
  let chars = path.to_array()
  let mut start = 0
  while start < chars.length() && chars[start] == '/' {
    start = start + 1
  }
  if start <= 1 {
    path
  } else {
    "/" + slice_chars(chars, start, chars.length())
  }
}

///|
fn resolve_static_file_path(
  path_service : @Platform.Path,
  resolved_root : String,
  url : String,
) -> String? {
  let url_path = strip_query_and_hash(url)
  guard percent_decode(url_path) is Some(decoded) else { return None }
  // Reject NUL bytes and backslash traversal attempts outright.
  for c in decoded {
    if c == '\u{0000}' || c == '\\' {
      return None
    }
  }
  // Reject any explicit ".." path segment before normalization.
  for seg in split_str(decoded, "/") {
    if seg == ".." {
      return None
    }
  }
  // Strip all leading slashes so URL paths are always relative to root.
  let chars = decoded.to_array()
  let mut start = 0
  while start < chars.length() && chars[start] == '/' {
    start = start + 1
  }
  let relative = slice_chars(chars, start, chars.length())
  path_service.resolve_within(resolved_root, relative)
}

///|
fn strip_weak_prefix(tag : String) -> String {
  let trimmed = trim_str(tag)
  if trimmed.has_prefix("W/") || trimmed.has_prefix("w/") {
    sub(trimmed, 2, trimmed.length())
  } else {
    trimmed
  }
}

///|
fn parse_entity_tag_list(header : String) -> Array[String]? {
  let chars = header.to_array()
  let tags : Array[String] = []
  let mut i = 0
  while i < chars.length() {
    while i < chars.length() &&
          (chars[i] == ' ' || chars[i] == '\t' || chars[i] == ',') {
      i = i + 1
    }
    if i >= chars.length() {
      break
    }
    let start = i
    if i + 1 < chars.length() &&
      (chars[i] == 'W' || chars[i] == 'w') &&
      chars[i + 1] == '/' {
      i = i + 2
    }
    if i >= chars.length() || chars[i] != '"' {
      return None
    }
    i = i + 1
    while i < chars.length() && chars[i] != '"' {
      i = i + 1
    }
    if i >= chars.length() {
      return None
    }
    i = i + 1
    tags.push(slice_chars(chars, start, i))
    while i < chars.length() && (chars[i] == ' ' || chars[i] == '\t') {
      i = i + 1
    }
    if i < chars.length() && chars[i] != ',' {
      return None
    }
  }
  Some(tags)
}

///|
fn matches_if_match(header : String, etag : String?) -> Bool {
  if trim_str(header) == "*" {
    return etag is Some(_)
  }
  guard etag is Some(tag) else { return false }
  if !tag.has_prefix("\"") {
    return false
  }
  guard parse_entity_tag_list(header) is Some(list) else { return false }
  list.iter().any(candidate => candidate == tag)
}

///|
fn matches_if_none_match(header : String, etag : String?) -> Bool {
  if trim_str(header) == "*" {
    return true
  }
  guard etag is Some(tag) else { return false }
  guard parse_entity_tag_list(header) is Some(list) else { return false }
  let norm = strip_weak_prefix(tag)
  list.iter().any(candidate => strip_weak_prefix(candidate) == norm)
}

///|
fn is_modified_since(since : String, last_modified : String?) -> Bool? {
  guard last_modified is Some(lm) else { return None }
  let since_ms = Headers::parse_http_date(since) catch { _ => return None }
  let lm_ms = Headers::parse_http_date(lm) catch { _ => return None }
  Some(lm_ms > since_ms)
}

///|
fn not_modified_response(response : HttpServerResponse) -> HttpServerResponse {
  let keep = [
    "cache-control", "content-location", "date", "etag", "expires", "last-modified",
    "vary",
  ]
  let mut hdrs = Headers::empty()
  for name in keep {
    if response.headers.get(name) is Some(v) {
      hdrs = hdrs.set(name, v)
    }
  }
  HttpServerResponse::empty(status=304, headers=hdrs)
}

///|
fn evaluate_conditionals(
  request : HttpServerRequest,
  response : HttpServerResponse,
) -> HttpServerResponse? {
  let etag = response.headers.get("etag")
  let last_modified = response.headers.get("last-modified")
  if request.headers.get("if-match") is Some(im) {
    if !matches_if_match(im, etag) {
      return Some(HttpServerResponse::empty(status=412))
    }
  } else if request.headers.get("if-unmodified-since") is Some(ius) {
    if is_modified_since(ius, last_modified) is Some(true) {
      return Some(HttpServerResponse::empty(status=412))
    }
  }
  if request.headers.get("if-none-match") is Some(inm) {
    if matches_if_none_match(inm, etag) {
      return Some(not_modified_response(response))
    }
    return None
  }
  if request.headers.get("if-modified-since") is Some(ims) {
    if is_modified_since(ims, last_modified) is Some(false) {
      return Some(not_modified_response(response))
    }
  }
  None
}

///|
priv enum ParsedByteRange {
  Valid(Int64, Int64)
  Unsatisfiable
  Invalid
}

///|
fn parse_byte_range(header : String, file_size : Int64) -> ParsedByteRange {
  let value = trim_str(header)
  if !value.to_lower().has_prefix("bytes=") {
    return Invalid
  }
  let range_value = trim_str(sub(value, 6, value.length()))
  if range_value == "" || range_value.contains(",") {
    return Invalid
  }
  guard range_value.split_once("-") is Some((raw_start, raw_end)) else {
    return Invalid
  }
  let start_part = trim_str(raw_start.to_owned())
  let end_part = trim_str(raw_end.to_owned())
  if start_part == "" && end_part == "" {
    return Invalid
  }
  if start_part == "" {
    guard parse_digits(end_part) is Some(suffix_len) else { return Invalid }
    if suffix_len == 0L || file_size == 0L {
      return Unsatisfiable
    }
    let start = if file_size > suffix_len { file_size - suffix_len } else { 0L }
    return Valid(start, file_size - 1L)
  }
  guard parse_digits(start_part) is Some(start) else { return Invalid }
  if end_part == "" {
    if start >= file_size {
      return Unsatisfiable
    }
    return Valid(start, file_size - 1L)
  }
  guard parse_digits(end_part) is Some(end) else { return Invalid }
  if start > end || start >= file_size {
    return Unsatisfiable
  }
  Valid(start, if end < file_size { end } else { file_size - 1L })
}

///|
fn resolve_static_mime(
  path_service : @Platform.Path,
  file_path : String,
  custom_mimes : Map[String, String],
) -> String {
  let ext = path_service.extname(file_path).to_lower()
  if ext.length() > 1 {
    let bare = sub(ext, 1, ext.length())
    if custom_mimes.get(bare) is Some(ct) {
      return ct
    }
  }
  Mime::get_type(file_path).unwrap_or("application/octet-stream")
}

///|
fn accepts_html(headers : Headers) -> Bool {
  match headers.get("accept") {
    Some(v) => v.to_lower().contains("text/html")
    None => false
  }
}

///|
/// Create a static file server serving files under `root` from `fs`
/// (Effect HttpStaticServer.make). Rejects any `..` or out-of-root traversal
/// attempts with `RouteNotFound` (404).
pub fn HttpStaticServer::make(
  root~ : String,
  fs : @Platform.FileSystem,
  path_service? : @Platform.Path,
  platform? : HttpPlatform,
  index~ : String? = Some("index.html"),
  spa~ : Bool = false,
  cache_control? : String,
  mime_types? : ArrayView[(String, String)],
  prefix? : String,
) -> HttpStaticServer {
  let path_svc = path_service.unwrap_or(@Platform.Path::posix())
  let http_platform = platform.unwrap_or(HttpPlatform::make(fs))
  let resolved_root = path_svc.resolve([root])
  let custom_mimes : Map[String, String] = Map([])
  if mime_types is Some(pairs) {
    for p in pairs {
      let key = match p.0.strip_prefix(".") {
        Some(rest) => rest.to_owned().to_lower()
        None => p.0.to_lower()
      }
      custom_mimes[key] = p.1
    }
  }
  let decorate = (resp : HttpServerResponse, file_path : String) => {
    let ct = resolve_static_mime(path_svc, file_path, custom_mimes)
    let mut out = resp.set_headers([
      ("content-type", ct),
      ("accept-ranges", "bytes"),
    ])
    if cache_control is Some(cc) {
      out = out.set_header("cache-control", cc)
    }
    out
  }
  let serve_file = async fn(
    request : HttpServerRequest,
    file_path : String,
    file_size : Int64?,
  ) -> HttpServerOutcome {
    let range_header = if request.http_method is Get {
      request.headers.get("range")
    } else {
      None
    }
    let has_conditionals = request.headers.has("if-match") ||
      request.headers.has("if-unmodified-since") ||
      request.headers.has("if-none-match") ||
      request.headers.has("if-modified-since")
    let mut cached_full : HttpServerResponse? = None
    let load_full = async fn() -> HttpServerOutcome {
      if cached_full is Some(r) {
        return Success(r)
      }
      match http_platform.file_response(file_path) {
        Success(resp) => {
          let decorated = decorate(resp, file_path)
          cached_full = Some(decorated)
          Success(decorated)
        }
        Failure(err) =>
          if err.is_not_found() {
            Failure(RouteNotFound(method_=request.http_method, url=request.url))
          } else {
            Failure(
              InternalError(
                method_=request.http_method,
                url=request.url,
                description=err.to_string(),
              ),
            )
          }
        FailureWithCleanup(err, c) =>
          FailureWithCleanup(
            InternalError(
              method_=request.http_method,
              url=request.url,
              description=err.to_string(),
            ),
            c,
          )
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    }
    if has_conditionals {
      let full = match load_full() {
        Success(r) => r
        other => return other
      }
      if evaluate_conditionals(request, full) is Some(cond_resp) {
        return Success(cond_resp)
      }
    }
    guard range_header is Some(range_str) else { return load_full() }
    if request.headers.get("if-range") is Some(if_range) {
      let full = match load_full() {
        Success(r) => r
        other => return other
      }
      let trimmed_ir = trim_str(if_range)
      let matches = trimmed_ir.has_prefix("\"") &&
        full.headers.get("etag") == Some(trimmed_ir)
      if !matches {
        return Success(full)
      }
    }
    let resolved_size = match file_size {
      Some(s) => s
      None =>
        match fs.stat(file_path) {
          Success(info) => info.size
          Failure(err) =>
            if err.is_not_found() {
              return Failure(
                RouteNotFound(method_=request.http_method, url=request.url),
              )
            } else {
              return Failure(
                InternalError(
                  method_=request.http_method,
                  url=request.url,
                  description=err.to_string(),
                ),
              )
            }
          FailureWithCleanup(err, c) =>
            return FailureWithCleanup(
              InternalError(
                method_=request.http_method,
                url=request.url,
                description=err.to_string(),
              ),
              c,
            )
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
          Defect(d) => return Defect(d)
        }
    }
    match parse_byte_range(range_str, resolved_size) {
      Invalid => load_full()
      Unsatisfiable =>
        Success(
          HttpServerResponse::empty(
            status=416,
            headers=Headers::from_input([
              ("content-range", "bytes */\{resolved_size}"),
            ]),
          ),
        )
      Valid(start, end) =>
        match
          http_platform.file_response(
            file_path,
            status=206,
            offset=start,
            bytes_to_read=end - start + 1L,
          ) {
          Success(resp) => {
            let decorated = decorate(resp, file_path).set_header(
              "content-range",
              "bytes \{start}-\{end}/\{resolved_size}",
            )
            Success(decorated)
          }
          Failure(err) =>
            if err.is_not_found() {
              Failure(
                RouteNotFound(method_=request.http_method, url=request.url),
              )
            } else {
              Failure(
                InternalError(
                  method_=request.http_method,
                  url=request.url,
                  description=err.to_string(),
                ),
              )
            }
          FailureWithCleanup(err, c) =>
            FailureWithCleanup(
              InternalError(
                method_=request.http_method,
                url=request.url,
                description=err.to_string(),
              ),
              c,
            )
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
    }
  }
  let app : HttpApp = async fn(request) {
    if !(request.http_method is (Get | Head)) {
      return Failure(
        RouteNotFound(method_=request.http_method, url=request.url),
      )
    }
    guard resolve_static_file_path(path_svc, resolved_root, request.url)
      is Some(resolved) else {
      return Failure(
        RouteNotFound(method_=request.http_method, url=request.url),
      )
    }
    match fs.stat(resolved) {
      Success(info) =>
        match info.file_type {
          File => serve_file(request, resolved, Some(info.size))
          Directory =>
            match index {
              Some(idx) => {
                let pathname = strip_query_and_hash(request.url)
                if pathname != "/" && !pathname.has_suffix("/") {
                  let suffix = sub(
                    request.original_url,
                    strip_query_and_hash(request.original_url).length(),
                    request.original_url.length(),
                  )
                  // Collapse leading slashes so "//evil.example/dir" cannot
                  // become a protocol-relative open redirect.
                  let orig_path = collapse_leading_slashes(
                    strip_query_and_hash(request.original_url),
                  )
                  Success(
                    HttpServerResponse::redirect(
                      "\{orig_path}/\{suffix}",
                      status=301,
                    ),
                  )
                } else {
                  serve_file(request, path_svc.join([resolved, idx]), None)
                }
              }
              None =>
                Failure(
                  RouteNotFound(method_=request.http_method, url=request.url),
                )
            }
          _ =>
            Failure(RouteNotFound(method_=request.http_method, url=request.url))
        }
      Failure(err) =>
        if err.is_not_found() {
          if spa &&
            index is Some(idx) &&
            path_svc.extname(resolved) == "" &&
            accepts_html(request.headers) {
            serve_file(request, path_svc.join([resolved_root, idx]), None)
          } else {
            Failure(RouteNotFound(method_=request.http_method, url=request.url))
          }
        } else {
          Failure(
            InternalError(
              method_=request.http_method,
              url=request.url,
              description=err.to_string(),
            ),
          )
        }
      FailureWithCleanup(err, c) =>
        FailureWithCleanup(
          InternalError(
            method_=request.http_method,
            url=request.url,
            description=err.to_string(),
          ),
          c,
        )
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  }
  { app, prefix, }
}

///|
/// Return the underlying `HttpApp` for this static server.
pub fn HttpStaticServer::to_http_app(self : HttpStaticServer) -> HttpApp {
  self.app
}

///|
/// Mount this static server onto an `HttpRouter` (at `prefix`, or the prefix
/// configured on `make`, or `"/"`).
pub fn HttpStaticServer::to_router(
  self : HttpStaticServer,
  prefix? : String,
) -> HttpRouter {
  let mount_at = match prefix {
    Some(p) => p
    None => self.prefix.unwrap_or("/")
  }
  HttpRouter::empty().mount_app(mount_at, self.app)
}

///|
let http_static_server_tag : @Layer.ServiceTag[HttpStaticServer] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/HttpStaticServer",
)

///|
/// Service tag under which `HttpStaticServer` is registered in a `@Layer.Context`.
pub fn HttpStaticServer::tag() -> @Layer.ServiceTag[HttpStaticServer] {
  http_static_server_tag
}

///|
/// Layer providing `HttpStaticServer`, resolving `FileSystem`, `Path`, and
/// `HttpPlatform` from the build context when not explicitly supplied
/// (Effect HttpStaticServer.layer).
pub fn[E] HttpStaticServer::layer(
  root~ : String,
  fs? : @Platform.FileSystem,
  path_service? : @Platform.Path,
  platform? : HttpPlatform,
  index~ : String? = Some("index.html"),
  spa~ : Bool = false,
  cache_control? : String,
  mime_types? : ArrayView[(String, String)],
  prefix? : String,
) -> @Layer.Layer[E] {
  let owned_mimes : Array[(String, String)]? = match mime_types {
    Some(xs) => Some(xs.to_owned())
    None => None
  }
  @Layer.Layer::sync_outcome(http_static_server_tag, ctx => {
    let resolved_fs = match fs {
      Some(f) => f
      None =>
        ctx
        .get(@Platform.FileSystem::tag())
        .unwrap_or(@Platform.FileSystem::live())
    }
    let resolved_path = match path_service {
      Some(p) => p
      None => ctx.get(@Platform.Path::tag()).unwrap_or(@Platform.Path::posix())
    }
    let resolved_platform = match platform {
      Some(p) => p
      None =>
        ctx.get(HttpPlatform::tag()).unwrap_or(HttpPlatform::make(resolved_fs))
    }
    let mimes_view : ArrayView[(String, String)]? = match owned_mimes {
      Some(arr) => Some(arr[:])
      None => None
    }
    Success(
      HttpStaticServer::make(
        root~,
        resolved_fs,
        path_service=resolved_path,
        platform=resolved_platform,
        index~,
        spa~,
        cache_control?,
        mime_types?=mimes_view,
        prefix?,
      ),
    )
  })
}
