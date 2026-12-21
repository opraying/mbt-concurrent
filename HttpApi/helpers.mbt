/// - **Overlay**: builder-values — Internal path normalization, encoding, HTML escaping, and JSON conversion helpers.

///|
let hex_digits : String = "0123456789ABCDEF"

///|
fn trim_whitespace(s : String) -> String {
  let chars = s.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && is_ascii_space(chars[start]) {
    start += 1
  }
  while end > start && is_ascii_space(chars[end - 1]) {
    end -= 1
  }
  let sb = StringBuilder()
  for i = start; i < end; i = i + 1 {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn is_ascii_space(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

///|
fn slice_str(s : String, start : Int32, end : Int32) -> String {
  let chars = s.to_array()
  let lo = if start < 0 { 0 } else { start }
  let hi = if end > chars.length() { chars.length() } else { end }
  let sb = StringBuilder()
  for i = lo; i < hi; i = i + 1 {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn to_lower_ascii(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      sb.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn normalize_api_path(path : String) -> String {
  let trimmed = trim_whitespace(path)
  if trimmed.is_empty() || trimmed == "/" {
    return "/"
  }
  let with_slash = if trimmed.has_prefix("/") { trimmed } else { "/\{trimmed}" }
  if with_slash.length() > 1 && with_slash.has_suffix("/") {
    slice_str(with_slash, 0, with_slash.length() - 1)
  } else {
    with_slash
  }
}

///|
/// Effect's `HttpRouter.prefixPath`: one trailing slash is removed from
/// `prefix`; the path `/` becomes the prefix itself, `*` a wildcard under it,
/// and any other path is appended as written.
fn join_api_paths(prefix : String, path : String) -> String {
  let p = if prefix.has_suffix("/") {
    slice_str(prefix, 0, prefix.length() - 1)
  } else {
    prefix
  }
  if path == "*" {
    "\{p}/*"
  } else if path == "/" {
    p
  } else {
    "\{p}\{path}"
  }
}

///|
fn encode_uri_segment(s : String) -> String {
  let keep = "-_.!~*'()"
  let hex_arr = hex_digits.to_array()
  let sb = StringBuilder()
  for c in s {
    if c.is_ascii_alphabetic() || c.is_ascii_digit() || keep.contains_char(c) {
      sb.write_char(c)
    } else {
      let bytes = @utf8.encode(c.to_string())
      for b in bytes {
        let v = b.to_int()
        sb.write_char('%')
        sb.write_char(hex_arr[v / 16])
        sb.write_char(hex_arr[v % 16])
      }
    }
  }
  sb.to_string()
}

///|
fn hex_nibble(c : Char) -> Int32? {
  if c >= '0' && c <= '9' {
    Some(c.to_int() - '0'.to_int())
  } else if c >= 'a' && c <= 'f' {
    Some(c.to_int() - 'a'.to_int() + 10)
  } else if c >= 'A' && c <= 'F' {
    Some(c.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn percent_decode_path_segment(s : String) -> String? {
  if !s.contains_char('%') {
    return Some(s)
  }
  let chars = s.to_array()
  let out : Array[Byte] = []
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '%' {
      if i + 2 >= chars.length() {
        return None
      }
      match (hex_nibble(chars[i + 1]), hex_nibble(chars[i + 2])) {
        (Some(h), Some(l)) => out.push((h * 16 + l).to_byte())
        _ => return None
      }
      i += 3
    } else {
      for b in @utf8.encode(c.to_string()) {
        out.push(b)
      }
      i += 1
    }
  }
  Some(@utf8.decode(Bytes::from_array(out[:])) catch { _ => return None })
}

///|
fn colon_suffix_specificity(path : String) -> (Int32, Int32) {
  let norm = normalize_api_path(path)
  if norm == "/" {
    return (0, 0)
  }
  let mut count = 0
  let mut total_len = 0
  for part in norm.split("/") {
    let seg = part.to_owned()
    if split_param_segment(seg) is Some((_name, suffix)) && !suffix.is_empty() {
      count += 1
      total_len += suffix.length()
    }
  }
  (count, total_len)
}

///|
fn is_param_ident_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_'
}

///|
fn split_param_segment(seg : String) -> (String, String)? {
  if !seg.has_prefix(":") || seg.length() <= 1 {
    return None
  }
  let chars = seg.to_array()
  let mut end = 1
  while end < chars.length() && is_param_ident_char(chars[end]) {
    end += 1
  }
  if end <= 1 {
    return None
  }
  let name = slice_str(seg, 1, end)
  let suffix = slice_str(seg, end, chars.length())
  Some((name, suffix))
}

///|
fn extract_path_param_names(path : String) -> Array[String] {
  let names : Array[String] = []
  let norm = normalize_api_path(path)
  if norm == "/" {
    return names
  }
  for part in norm.split("/") {
    let seg = part.to_owned()
    if split_param_segment(seg) is Some((name, _suffix)) {
      names.push(name)
    }
  }
  names
}

///|
/// A route path split into literal text and `:name` parameters.
priv enum PathToken {
  Lit(String)
  Param(String, Bool)
}

///|
/// Index of the `)` closing the `(` at `open` (find-my-way's
/// getClosingParenthensePosition), or the last index when unbalanced.
fn closing_paren_index(chars : Array[Char], open : Int32) -> Int32 {
  let mut depth = 1
  let mut k = open + 1
  while k < chars.length() {
    match chars[k] {
      '\\' => k += 1
      '(' => depth += 1
      ')' => {
        depth -= 1
        if depth == 0 {
          return k
        }
      }
      _ => ()
    }
    k += 1
  }
  chars.length() - 1
}

///|
/// Tokenize a route path like Effect's internal `replaceParams`: `::` is a
/// literal; `:name` is a parameter when `names` is `None` (an open params
/// schema) or contains it, otherwise literal text. A `(regex)` constraint after
/// the name is dropped and a trailing `?` marks the parameter optional.
fn tokenize_route_path(
  path : String,
  names : Map[String, Bool]?,
) -> Array[PathToken] {
  let chars = path.to_array()
  let n = chars.length()
  let tokens : Array[PathToken] = []
  let lit = StringBuilder()
  let mut i = 0
  while i < n {
    let c = chars[i]
    if c != ':' {
      lit.write_char(c)
      i += 1
      continue
    }
    if i + 1 < n && chars[i + 1] == ':' {
      lit.write_string("::")
      i += 2
      continue
    }
    let mut j = i + 1
    while j < n && is_param_ident_char(chars[j]) {
      j += 1
    }
    if j == i + 1 {
      lit.write_char(':')
      i += 1
      continue
    }
    let name = String::from_array(chars[i + 1:j])
    if names is Some(declared) && !declared.contains(name) {
      lit.write_string(String::from_array(chars[i:j]))
      i = j
      continue
    }
    let mut end = j
    if end < n && chars[end] == '(' {
      end = closing_paren_index(chars, end) + 1
    }
    let optional = end < n && chars[end] == '?'
    if optional {
      end += 1
    }
    if lit.to_string() != "" {
      tokens.push(Lit(lit.to_string()))
      lit.reset()
    }
    tokens.push(Param(name, optional))
    i = end
  }
  if lit.to_string() != "" {
    tokens.push(Lit(lit.to_string()))
  }
  tokens
}

///|
/// Parameter names a path schema declares: `Some(empty)` without a schema (no
/// parameter is replaced), `None` for an open schema (every one is).
fn path_schema_param_names(
  doc : @Schema.JsonSchemaDocument?,
) -> Map[String, Bool]? {
  match doc {
    None => Some(Map([]))
    Some(d) => closed_object_property_names(d)
  }
}

///|
/// OpenAPI path template of a route path: declared `:name` parameters (with
/// any regex constraint or `?`) become `{name}` (Effect `OpenApi.fromApi`).
fn path_to_openapi_template(
  path : String,
  path_schema : @Schema.JsonSchemaDocument?,
) -> String {
  let sb = StringBuilder()
  for token in tokenize_route_path(path, path_schema_param_names(path_schema)) {
    match token {
      Lit(s) => sb.write_string(s)
      Param(name, _) => sb.write_string("{\{name}}")
    }
  }
  sb.to_string()
}

///|
fn route_has_param_suffixes(path : String) -> Bool {
  let norm = normalize_api_path(path)
  if norm == "/" {
    return false
  }
  for part in norm.split("/") {
    let seg = part.to_owned()
    if split_param_segment(seg) is Some((_name, suffix)) && !suffix.is_empty() {
      return true
    }
  }
  false
}

///|
fn route_router_shape(path : String) -> String {
  let norm = normalize_api_path(path)
  if norm == "/" {
    return "/"
  }
  let sb = StringBuilder()
  for part in norm.split("/") {
    let seg = part.to_owned()
    if seg.is_empty() {
      continue
    }
    sb.write_char('/')
    if seg.has_prefix(":") && seg.length() > 1 {
      sb.write_string(":param")
    } else {
      sb.write_string(seg)
    }
  }
  let out = sb.to_string()
  if out.is_empty() {
    "/"
  } else {
    out
  }
}

///|
fn normalize_router_params(
  route_path : String,
  raw_params : Map[String, String],
) -> Map[String, String]? {
  let norm = normalize_api_path(route_path)
  if !route_has_param_suffixes(norm) {
    return Some(raw_params)
  }
  let out : Map[String, String] = Map([])
  let handled_raw : Map[String, Bool] = Map([])
  for part in norm.split("/") {
    let seg = part.to_owned()
    if split_param_segment(seg) is Some((name, suffix)) && !suffix.is_empty() {
      let raw_key = "\{name}\{suffix}"
      handled_raw[raw_key] = true
      match raw_params.get(raw_key) {
        Some(raw_val) => {
          if !raw_val.has_suffix(suffix) {
            return None
          }
          let clean = slice_str(raw_val, 0, raw_val.length() - suffix.length())
          out[name] = clean
        }
        None =>
          match raw_params.get(name) {
            Some(v) => out[name] = v
            None => return None
          }
      }
    }
  }
  for k, v in raw_params {
    if !handled_raw.contains(k) && !out.contains(k) {
      out[k] = v
    }
  }
  Some(out)
}

///|
fn json_scalar_to_string(value : @json.Json) -> String? {
  match value {
    String(s) => Some(s)
    Number(n, repr~) =>
      match repr {
        Some(r) => Some(r)
        None => {
          let i = n.to_int()
          if i.to_double() == n {
            Some(i.to_string())
          } else {
            Some(n.to_string())
          }
        }
      }
    True => Some("true")
    False => Some("false")
    Null => None
    _ => Some(value.stringify())
  }
}

///|
/// Fill the parameters of `path` from the encoded path value (Effect
/// HttpApiClient's `compilePath`): values are percent-encoded like
/// `encodeURIComponent`, an absent optional parameter is dropped with its
/// leading `/`, and a missing required one, `.` or `..` is an error.
fn substitute_path_params(
  path : String,
  encoded : @json.Json,
  names? : Map[String, Bool],
) -> Result[String, HttpApiDecodeError] {
  let norm = normalize_api_path(path)
  let tokens = tokenize_route_path(norm, names)
  let params = tokens.filter_map(t => {
    if t is Param(name, _) {
      Some(name)
    } else {
      None
    }
  })
  let param_map : Map[String, String] = Map([])
  match encoded {
    Object(obj) =>
      for k, v in obj {
        if json_scalar_to_string(v) is Some(s) {
          param_map[k] = s
        }
      }
    other =>
      if params.length() == 1 && json_scalar_to_string(other) is Some(s) {
        param_map[params[0]] = s
      }
  }
  let fail_with = fn(name : String, message : String) {
    Err(
      HttpApiDecodeError::new(Path, "\{message}: \{name}", issues=[
        @Schema.FlatIssue::{ path: [@Schema.PathSegment::Key(name)], message, },
      ]),
    )
  }
  let mut out = ""
  for token in tokens {
    match token {
      Lit(s) => out = out + s
      Param(name, optional) =>
        match param_map.get(name) {
          Some("." | "..") =>
            // dot segments survive encoding and would be resolved by URL
            // normalization
            return fail_with(name, "invalid path parameter")
          Some(val) => out = out + encode_uri_segment(val)
          None if optional =>
            if out.has_suffix("/") {
              out = out[:out.length() - 1].to_owned()
            }
          None => return fail_with(name, "missing required path parameter")
        }
    }
  }
  Ok(if out.is_empty() { "/" } else { out })
}

///|
fn json_object_to_headers(
  value : @json.Json,
) -> Result[@Http.Headers, @Schema.Issue] {
  match value {
    Object(obj) => {
      let pairs : Array[(String, String)] = []
      for k, v in obj {
        if json_scalar_to_string(v) is Some(s) {
          pairs.push((k, s))
        }
      }
      Ok(@Http.Headers::from_input(pairs[:]))
    }
    Null => Ok(@Http.Headers::empty())
    other =>
      Err(
        @Schema.Issue::InvalidType(
          expected="object for response headers",
          actual=Some(other),
        ),
      )
  }
}

///|
fn string_map_to_json(m : Map[String, String]) -> @json.Json {
  let obj : Map[String, @json.Json] = Map([])
  for k, v in m {
    obj[k] = @json.Json::string(v)
  }
  @json.Json::object(obj)
}

///|
fn url_params_to_json(params : @Http.UrlParams) -> @json.Json {
  let record = params.to_record()
  let obj : Map[String, @json.Json] = Map([])
  for k, values in record {
    if values.length() == 1 {
      obj[k] = @json.Json::string(values[0])
    } else if values.length() > 1 {
      let arr : Array[@json.Json] = []
      for v in values {
        arr.push(@json.Json::string(v))
      }
      obj[k] = @json.Json::array(arr)
    }
  }
  @json.Json::object(obj)
}

///|
fn headers_to_json(headers : @Http.Headers) -> @json.Json {
  let obj : Map[String, @json.Json] = Map([])
  for entry in headers.to_array() {
    let (k, v) = entry
    obj[to_lower_ascii(k)] = @json.Json::string(v)
  }
  @json.Json::object(obj)
}

///|
/// Escape text for HTML content (Effect `HttpApi` internal `Html.escape`):
/// `&`, `<` and `>` become entities; quotes are left as they are.
fn escape_html(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    match c {
      '&' => sb.write_string("&amp;")
      '<' => sb.write_string("&lt;")
      '>' => sb.write_string("&gt;")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Escape text for an HTML attribute value (Effect `Html.escapeAttribute`):
/// like `escape_html`, and also `"` -> `&quot;` and `'` -> `&#39;`.
fn escape_html_attribute(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    match c {
      '&' => sb.write_string("&amp;")
      '<' => sb.write_string("&lt;")
      '>' => sb.write_string("&gt;")
      '"' => sb.write_string("&quot;")
      '\'' => sb.write_string("&#39;")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Escape JSON embedded in an inline `<script>` (Effect `Html.escapeJson`):
/// only `<` (-> `\u003c`), U+2028 (-> `\u2028`) and U+2029 (-> `\u2029`).
fn escape_html_json(value : @json.Json) -> String {
  let raw = value.stringify()
  let sb = StringBuilder()
  for c in raw {
    match c {
      '<' => sb.write_string("\\u003c")
      '\u{2028}' => sb.write_string("\\u2028")
      '\u{2029}' => sb.write_string("\\u2029")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn unit_api_schema() -> @Schema.Schema[Unit] {
  @Schema.Schema::declare_(
    decode=_j => (),
    encode=_u => @json.Json::object(Map([])),
    expected="empty",
    json_schema=@json.Json::object(Map([])),
  )
}

///|
async fn[A, E] guarded_async(
  location : String,
  f : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  let out = @async.handle_cancellation(f) catch {
    err =>
      return @Concurrent.Outcome::Defect({
        message: "\{location} raised: \{@debug.to_string(err)}",
        location,
      })
  }
  match out {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(UserRequested("\{location} cancelled"))
  }
}

///|
/// The property names of a closed object schema (no index signatures), or
/// `None` when the schema is not one (Effect's internal `getParamNames`).
fn closed_object_property_names(
  doc : @Schema.JsonSchemaDocument,
) -> Map[String, Bool]? {
  let schema = match doc.schema {
    Object(obj) if obj.get("$ref") is Some(String(target)) => {
      let name = match target.rev_find("/") {
        Some(i) => target[i + 1:].to_owned()
        None => return None
      }
      match doc.definitions.get(name) {
        Some(def) => def
        None => return None
      }
    }
    other => other
  }
  guard schema is Object(obj) && obj.get("properties") is Some(Object(props)) else {
    return None
  }
  // Index signatures (records) show up as a schema for extra properties.
  if obj.get("patternProperties") is Some(_) ||
    obj.get("additionalProperties") is Some(Object(_)) {
    return None
  }
  let names : Map[String, Bool] = Map([])
  for name, _ in props {
    names[name] = true
  }
  Some(names)
}

///|
/// Abort when the closed path schema `doc` of endpoint `name` lacks a
/// `:param` of `path` (Effect's internal `assertPathParams`, run when an
/// endpoint is declared or prefixed).
fn assert_path_params(
  name : String,
  http_method : @Http.HttpMethod,
  path : String,
  doc : @Schema.JsonSchemaDocument,
) -> Unit {
  guard path.contains(":") else { return }
  guard closed_object_property_names(doc) is Some(declared) else { return }
  let missing = extract_path_param_names(path).filter(p => !declared.contains(p))
  if missing.is_empty() {
    return
  }
  let label = if missing.length() == 1 { "parameter" } else { "parameters" }
  let names = missing.map(p => "\":\{p}\"").join(", ")
  abort(
    "HttpApiEndpoint \"\{name}\" (\{http_method} \{path}): missing path \{label} \{names} in params schema",
  )
}
