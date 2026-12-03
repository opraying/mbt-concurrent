/// - **Overlay**: builder-values — Security scheme declarations, credential extraction, client injection, and OpenAPI securitySchemes export.

///|
/// Location where an API key credential is transmitted.
#derive(Eq, @debug.Debug)
pub(all) enum ApiKeyLocation {
  Header
  Query
  Cookie
}

///|
/// OpenAPI `in` keyword for an `ApiKeyLocation`.
pub fn ApiKeyLocation::to_string(self : ApiKeyLocation) -> String {
  match self {
    Header => "header"
    Query => "query"
    Cookie => "cookie"
  }
}

///|
pub impl Show for ApiKeyLocation with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Decoded HTTP Basic authentication credentials.
#derive(Eq, @debug.Debug)
pub(all) struct BasicCredentials {
  username : String
  password : @Config.Redacted[String]
}

///|
/// Decoded credential produced by `HttpApiSecurity::decode_security` and
/// consumed by `HttpApiSecurity::encode_security`.
#derive(Eq, @debug.Debug)
pub(all) enum SecurityCredential {
  Token(@Config.Redacted[String])
  Basic(BasicCredentials)
}

///|
/// Construct a redacted token credential (for Bearer, Http, ApiKey, or Cookie schemes).
pub fn SecurityCredential::token(value : String) -> SecurityCredential {
  Token(@Config.Redacted::make(value))
}

///|
/// Construct a Basic authentication credential with a redacted password.
pub fn SecurityCredential::basic(
  username : String,
  password : String,
) -> SecurityCredential {
  Basic({ username, password: @Config.Redacted::make(password), })
}

///|
/// Extract the redacted token when this credential is `Token`.
pub fn SecurityCredential::as_token(
  self : SecurityCredential,
) -> @Config.Redacted[String]? {
  match self {
    Token(t) => Some(t)
    Basic(_) => None
  }
}

///|
/// Extract `BasicCredentials` when this credential is `Basic`.
pub fn SecurityCredential::as_basic(
  self : SecurityCredential,
) -> BasicCredentials? {
  match self {
    Basic(creds) => Some(creds)
    Token(_) => None
  }
}

///|
/// OpenAPI annotations attached to an `HttpApiSecurity` scheme.
#derive(Eq, @debug.Debug)
pub(all) struct SecurityAnnotations {
  description : String?
  bearer_format : String?
  name : String?
}

///|
/// Construct empty `SecurityAnnotations`.
pub fn SecurityAnnotations::empty() -> SecurityAnnotations {
  { description: None, bearer_format: None, name: None, }
}

///|
/// Construct `SecurityAnnotations` with optional OpenAPI fields.
pub fn SecurityAnnotations::new(
  description? : String,
  bearer_format? : String,
  name? : String,
) -> SecurityAnnotations {
  { description, bearer_format, name, }
}

///|
/// Kind of HTTP API security scheme (Effect `HttpApiSecurity`).
#derive(Eq, @debug.Debug)
pub(all) enum SecurityKind {
  Http(scheme~ : String)
  ApiKey(key~ : String, location~ : ApiKeyLocation)
  Basic
}

///|
/// Declarative security scheme for endpoints, groups, middleware, clients, and
/// OpenAPI 3.1 `components.securitySchemes` (Effect `HttpApiSecurity`).
#derive(Eq, @debug.Debug)
pub struct HttpApiSecurity {
  priv id : String
  priv kind : SecurityKind
  priv annotations : SecurityAnnotations
}

///|
/// Declare a generic HTTP `Authorization: <scheme> <token>` security scheme.
pub fn HttpApiSecurity::http(
  scheme~ : String,
  name? : String,
  description? : String,
  bearer_format? : String,
) -> HttpApiSecurity {
  let id = name.unwrap_or(to_lower_ascii(scheme))
  {
    id,
    kind: Http(scheme~),
    annotations: { description, bearer_format, name, },
  }
}

///|
/// Declare an HTTP Bearer token security scheme (`Authorization: Bearer <token>`).
pub fn HttpApiSecurity::bearer(
  name~ : String = "bearer",
  description? : String,
  bearer_format? : String,
) -> HttpApiSecurity {
  {
    id: name,
    kind: Http(scheme="Bearer"),
    annotations: { description, bearer_format, name: Some(name), },
  }
}

///|
/// Declare an HTTP Basic authentication security scheme (`Authorization: Basic <base64>`).
pub fn HttpApiSecurity::basic(
  name~ : String = "basic",
  description? : String,
) -> HttpApiSecurity {
  {
    id: name,
    kind: Basic,
    annotations: { description, bearer_format: None, name: Some(name), },
  }
}

///|
/// Declare an API key security scheme read from a header, query parameter, or cookie.
pub fn HttpApiSecurity::api_key(
  key~ : String,
  location~ : ApiKeyLocation = Header,
  name? : String,
  description? : String,
) -> HttpApiSecurity {
  let id = name.unwrap_or(key)
  {
    id,
    kind: ApiKey(key~, location~),
    annotations: { description, bearer_format: None, name, },
  }
}

///|
/// Declare a cookie-based API key security scheme (`in: "cookie"`).
pub fn HttpApiSecurity::cookie(
  key~ : String,
  name? : String,
  description? : String,
) -> HttpApiSecurity {
  HttpApiSecurity::api_key(key~, location=Cookie, name?, description?)
}

///|
/// Attach or override OpenAPI annotations on this security scheme.
pub fn HttpApiSecurity::annotate(
  self : HttpApiSecurity,
  description? : String,
  bearer_format? : String,
  name? : String,
) -> HttpApiSecurity {
  let next_id = name.unwrap_or(self.id)
  {
    ..self,
    id: next_id,
    annotations: {
      description: match description {
        Some(_) => description
        None => self.annotations.description
      },
      bearer_format: match bearer_format {
        Some(_) => bearer_format
        None => self.annotations.bearer_format
      },
      name: match name {
        Some(_) => name
        None => self.annotations.name
      },
    },
  }
}

///|
/// Merge a `SecurityAnnotations` record onto this security scheme.
pub fn HttpApiSecurity::annotate_merge(
  self : HttpApiSecurity,
  other : SecurityAnnotations,
) -> HttpApiSecurity {
  self.annotate(
    description?=other.description,
    bearer_format?=other.bearer_format,
    name?=other.name,
  )
}

///|
/// OpenAPI security scheme identifier (key under `components.securitySchemes`).
pub fn HttpApiSecurity::name(self : HttpApiSecurity) -> String {
  self.id
}

///|
/// Structural `SecurityKind` of this scheme.
pub fn HttpApiSecurity::kind(self : HttpApiSecurity) -> SecurityKind {
  self.kind
}

///|
/// OpenAPI annotations on this scheme.
pub fn HttpApiSecurity::annotations(
  self : HttpApiSecurity,
) -> SecurityAnnotations {
  self.annotations
}

///|
fn extract_auth_scheme_value(header : String, scheme : String) -> String? {
  let trimmed = trim_whitespace(header)
  let prefix = "\{to_lower_ascii(scheme)} "
  if trimmed.length() <= prefix.length() {
    return None
  }
  let head = to_lower_ascii(slice_str(trimmed, 0, prefix.length()))
  if head != prefix {
    return None
  }
  let rest = trim_whitespace(
    slice_str(trimmed, prefix.length(), trimmed.length()),
  )
  if rest.is_empty() {
    None
  } else {
    Some(rest)
  }
}

///|
/// Extract credentials matching this security scheme from an incoming
/// `@Http.HttpServerRequest`.
pub fn HttpApiSecurity::decode_security(
  self : HttpApiSecurity,
  request : @Http.HttpServerRequest,
) -> SecurityCredential? {
  match self.kind {
    Http(scheme~) =>
      match request.headers.get("authorization") {
        Some(raw) =>
          match extract_auth_scheme_value(raw, scheme) {
            Some(tok) => Some(Token(@Config.Redacted::make(tok)))
            None => None
          }
        None => None
      }
    Basic =>
      match request.headers.get("authorization") {
        Some(raw) =>
          match extract_auth_scheme_value(raw, "basic") {
            Some(encoded) => {
              let bytes = @base64.decode(encoded) catch { _ => return None }
              let decoded = @utf8.decode(bytes) catch { _ => return None }
              let chars = decoded.to_array()
              let mut sep = -1
              for i = 0; i < chars.length(); i = i + 1 {
                if chars[i] == ':' {
                  sep = i
                  break
                }
              }
              if sep < 0 {
                return None
              }
              let username = slice_str(decoded, 0, sep)
              let password = slice_str(decoded, sep + 1, chars.length())
              Some(
                Basic({ username, password: @Config.Redacted::make(password), }),
              )
            }
            None => None
          }
        None => None
      }
    ApiKey(key~, location~) =>
      match location {
        Header =>
          match request.headers.get(key) {
            Some(v) if !v.is_empty() => Some(Token(@Config.Redacted::make(v)))
            _ => None
          }
        Query =>
          match request.url_params().get_first(key) {
            Some(v) if !v.is_empty() => Some(Token(@Config.Redacted::make(v)))
            _ => None
          }
        Cookie =>
          match request.cookies().get(key) {
            Some(v) if !v.is_empty() => Some(Token(@Config.Redacted::make(v)))
            _ => None
          }
      }
  }
}

///|
/// Inject credentials for this security scheme onto an outgoing
/// `@Http.HttpClientRequest` (Effect `HttpApiClient.securityEncode`, also
/// available as `HttpApiClient::security_encode`).
///
/// Basic sets `Authorization: Basic ...`, Http/Bearer set
/// `Authorization: <scheme> <token>`, ApiKey sets the declared header, query
/// parameter or cookie. Cookie values are URI-encoded and replace any cookie
/// of the same name, keeping the other cookies' order and encoded values. A
/// credential of the wrong shape for the scheme leaves the request unchanged.
pub fn HttpApiSecurity::encode_security(
  self : HttpApiSecurity,
  request : @Http.HttpClientRequest,
  credential : SecurityCredential,
) -> @Http.HttpClientRequest {
  match (self.kind, credential) {
    (Http(scheme~), Token(tok)) =>
      request.set_header("authorization", "\{scheme} \{tok.value()}")
    (Basic, Basic(creds)) =>
      request.basic_auth(creds.username, creds.password.value())
    (ApiKey(key~, location=Header), Token(tok)) =>
      request.set_header(key, tok.value())
    (ApiKey(key~, location=Query), Token(tok)) =>
      request.set_url_param(key, tok.value())
    (ApiKey(key~, location=Cookie), Token(tok)) =>
      request.set_header(
        "cookie",
        replace_cookie(
          request.headers.get("cookie"),
          key,
          encode_uri_segment(tok.value()),
        ),
      )
    _ => request
  }
}

///|
/// `header` with the cookie `name` set to `value`: cookies of the same name
/// are dropped, the others keep their order and encoded values.
fn replace_cookie(header : String?, name : String, value : String) -> String {
  let pairs : Array[String] = []
  for part in header.unwrap_or("").split(";") {
    let pair = part.trim(chars=" \t").to_owned()
    if pair.is_empty() {
      continue
    }
    let pair_name = match pair.find("=") {
      Some(i) => pair.clamped_view(start=0, end=i).trim(chars=" \t").to_owned()
      None => pair
    }
    if pair_name != name {
      pairs.push(pair)
    }
  }
  pairs.push("\{name}=\{value}")
  pairs.join("; ")
}

///|
/// Set a cookie carrying a redacted secret on an `@Http.HttpServerResponse`
/// when this scheme is a Cookie `ApiKey` (Effect `HttpApiBuilder.securitySetCookie`).
pub fn HttpApiSecurity::set_cookie_response(
  self : HttpApiSecurity,
  response : @Http.HttpServerResponse,
  value : @Config.Redacted[String],
  options? : @Http.CookieOptions,
) -> @Http.HttpServerResponse raise @Http.CookiesError {
  match self.kind {
    ApiKey(key~, location=Cookie) =>
      response.set_cookie(key, value.value(), options?)
    _ => response
  }
}

///|
/// Serialize this security scheme to an OpenAPI 3.1 Security Scheme Object.
pub fn HttpApiSecurity::to_openapi_scheme(self : HttpApiSecurity) -> @json.Json {
  let obj : Map[String, @json.Json] = Map([])
  match self.kind {
    Http(scheme~) => {
      obj["type"] = @json.Json::string("http")
      obj["scheme"] = @json.Json::string(to_lower_ascii(scheme))
      if self.annotations.bearer_format is Some(bf) {
        obj["bearerFormat"] = @json.Json::string(bf)
      }
    }
    Basic => {
      obj["type"] = @json.Json::string("http")
      obj["scheme"] = @json.Json::string("basic")
    }
    ApiKey(key~, location~) => {
      obj["type"] = @json.Json::string("apiKey")
      obj["name"] = @json.Json::string(key)
      obj["in"] = @json.Json::string(location.to_string())
    }
  }
  if self.annotations.description is Some(desc) {
    obj["description"] = @json.Json::string(desc)
  }
  @json.Json::object(obj)
}

///|
/// Header names that carry sensitive credentials for this scheme (for redaction).
pub fn HttpApiSecurity::redacted_header_names(
  self : HttpApiSecurity,
) -> Array[String] {
  match self.kind {
    Http(_) | Basic => ["authorization"]
    ApiKey(key~, location=Header) => [to_lower_ascii(key)]
    ApiKey(location=Cookie, ..) => ["cookie"]
    ApiKey(location=Query, ..) => []
  }
}

///|
/// Query parameter names that carry sensitive credentials for this scheme.
pub fn HttpApiSecurity::redacted_query_names(
  self : HttpApiSecurity,
) -> Array[String] {
  match self.kind {
    ApiKey(key~, location=Query) => [key]
    _ => []
  }
}
