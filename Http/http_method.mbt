/// - **Overlay**: builder-values — HTTP request methods and status code helpers (Effect HttpMethod / HttpStatus).

///|
/// HTTP request method (Effect HttpMethod).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum HttpMethod {
  Get
  Post
  Put
  Delete
  Patch
  Head
  Options
  Trace
  /// The safe, idempotent QUERY method (request with a body).
  Query
}

///|
/// Upper-case wire name ("GET").
pub fn HttpMethod::to_string(self : HttpMethod) -> String {
  match self {
    Get => "GET"
    Post => "POST"
    Put => "PUT"
    Delete => "DELETE"
    Patch => "PATCH"
    Head => "HEAD"
    Options => "OPTIONS"
    Trace => "TRACE"
    Query => "QUERY"
  }
}

///|
pub impl Show for HttpMethod with fn output(self, logger) {
  logger.write_string(HttpMethod::to_string(self))
}

///|
/// Parse a method name, ignoring ASCII case.
pub fn HttpMethod::parse(name : String) -> HttpMethod? {
  match name.to_upper() {
    "GET" => Some(Get)
    "POST" => Some(Post)
    "PUT" => Some(Put)
    "DELETE" => Some(Delete)
    "PATCH" => Some(Patch)
    "HEAD" => Some(Head)
    "OPTIONS" => Some(Options)
    "TRACE" => Some(Trace)
    "QUERY" => Some(Query)
    _ => None
  }
}

///|
/// Whether `name` is a known method name, compared case-sensitively against the
/// upper-case wire names (Effect `HttpMethod.isHttpMethod`).
pub fn HttpMethod::is_http_method(name : String) -> Bool {
  match name {
    "GET"
    | "POST"
    | "PUT"
    | "DELETE"
    | "PATCH"
    | "HEAD"
    | "OPTIONS"
    | "TRACE"
    | "QUERY" => true
    _ => false
  }
}

///|
/// Whether requests of this method carry a body (everything but GET, HEAD,
/// OPTIONS and TRACE).
pub fn HttpMethod::has_body(self : HttpMethod) -> Bool {
  !(self is (Get | Head | Options | Trace))
}

///|
/// Whether repeating a request of this method has the same effect as sending
/// it once (RFC 9110 9.2.2): GET, HEAD, OPTIONS, TRACE, PUT, DELETE and QUERY.
/// POST and PATCH are not idempotent.
pub fn HttpMethod::is_idempotent(self : HttpMethod) -> Bool {
  !(self is (Post | Patch))
}

///|
/// Every method.
pub fn HttpMethod::all() -> Array[HttpMethod] {
  [Get, Post, Put, Delete, Patch, Head, Options, Trace, Query]
}

///|
/// Every method paired with the short lower-case name used for client and
/// router helpers ("del" for DELETE).
pub fn HttpMethod::all_short() -> Array[(HttpMethod, String)] {
  [
    (Get, "get"),
    (Post, "post"),
    (Put, "put"),
    (Delete, "del"),
    (Patch, "patch"),
    (Head, "head"),
    (Options, "options"),
    (Trace, "trace"),
    (Query, "query"),
  ]
}

///|
/// Namespace for HTTP status code helpers (Effect HttpStatus is a type-level
/// literal table; these are the runtime counterparts).
pub(all) struct HttpStatus(Int32)

///|
/// Look up the numeric HTTP status code for an Effect `HttpStatus` literal name
/// (such as `"OK"`, `"Created"`, `"NotFound"`, `"Conflict"`, `"InternalServerError"`),
/// returning `None` for unknown names (Effect `HttpStatus.fromLiteral`).
pub fn HttpStatus::from_literal(literal : StringView) -> Int32? {
  match literal {
    "Continue" => Some(100)
    "SwitchingProtocols" => Some(101)
    "Processing" => Some(102)
    "EarlyHints" => Some(103)
    "OK" | "Ok" => Some(200)
    "Created" => Some(201)
    "Accepted" => Some(202)
    "NonAuthoritativeInformation" => Some(203)
    "NoContent" => Some(204)
    "ResetContent" => Some(205)
    "PartialContent" => Some(206)
    "MultiStatus" => Some(207)
    "AlreadyReported" => Some(208)
    "ImUsed" => Some(226)
    "MultipleChoices" => Some(300)
    "MovedPermanently" => Some(301)
    "Found" => Some(302)
    "SeeOther" => Some(303)
    "NotModified" => Some(304)
    "TemporaryRedirect" => Some(307)
    "PermanentRedirect" => Some(308)
    "BadRequest" => Some(400)
    "Unauthorized" => Some(401)
    "PaymentRequired" => Some(402)
    "Forbidden" => Some(403)
    "NotFound" => Some(404)
    "MethodNotAllowed" => Some(405)
    "NotAcceptable" => Some(406)
    "ProxyAuthenticationRequired" => Some(407)
    "RequestTimeout" => Some(408)
    "Conflict" => Some(409)
    "Gone" => Some(410)
    "LengthRequired" => Some(411)
    "PreconditionFailed" => Some(412)
    "PayloadTooLarge" => Some(413)
    "UriTooLong" => Some(414)
    "UnsupportedMediaType" => Some(415)
    "RangeNotSatisfiable" => Some(416)
    "ExpectationFailed" => Some(417)
    "ImATeapot" => Some(418)
    "MisdirectedRequest" => Some(421)
    "UnprocessableEntity" => Some(422)
    "Locked" => Some(423)
    "FailedDependency" => Some(424)
    "TooEarly" => Some(425)
    "UpgradeRequired" => Some(426)
    "PreconditionRequired" => Some(428)
    "TooManyRequests" => Some(429)
    "RequestHeaderFieldsTooLarge" => Some(431)
    "UnavailableForLegalReasons" => Some(451)
    "InternalServerError" => Some(500)
    "NotImplemented" => Some(501)
    "BadGateway" => Some(502)
    "ServiceUnavailable" => Some(503)
    "GatewayTimeout" => Some(504)
    "HttpVersionNotSupported" => Some(505)
    "VariantAlsoNegotiates" => Some(506)
    "InsufficientStorage" => Some(507)
    "LoopDetected" => Some(508)
    "NotExtended" => Some(510)
    "NetworkAuthenticationRequired" => Some(511)
    _ => None
  }
}

///|
/// Standard reason phrase of a status code ("" when unknown).
pub fn HttpStatus::reason_phrase(code : Int32) -> String {
  match code {
    100 => "Continue"
    101 => "Switching Protocols"
    200 => "OK"
    201 => "Created"
    202 => "Accepted"
    204 => "No Content"
    206 => "Partial Content"
    301 => "Moved Permanently"
    302 => "Found"
    303 => "See Other"
    304 => "Not Modified"
    307 => "Temporary Redirect"
    308 => "Permanent Redirect"
    400 => "Bad Request"
    401 => "Unauthorized"
    403 => "Forbidden"
    404 => "Not Found"
    405 => "Method Not Allowed"
    406 => "Not Acceptable"
    408 => "Request Timeout"
    409 => "Conflict"
    410 => "Gone"
    413 => "Content Too Large"
    415 => "Unsupported Media Type"
    422 => "Unprocessable Content"
    429 => "Too Many Requests"
    499 => "Client Closed Request"
    500 => "Internal Server Error"
    501 => "Not Implemented"
    502 => "Bad Gateway"
    503 => "Service Unavailable"
    504 => "Gateway Timeout"
    _ => ""
  }
}

///|
/// Whether code is in the 2xx range.
pub fn HttpStatus::is_success(code : Int32) -> Bool {
  code >= 200 && code < 300
}

///|
/// Whether code is a redirect that carries a Location (301, 302, 303, 307, 308).
pub fn HttpStatus::is_redirect(code : Int32) -> Bool {
  code == 301 || code == 302 || code == 303 || code == 307 || code == 308
}

///|
/// Whether a response with this status never has a body (1xx, 204, 205, 304).
pub fn HttpStatus::omits_body(code : Int32) -> Bool {
  (code >= 100 && code < 200) || code == 204 || code == 205 || code == 304
}
