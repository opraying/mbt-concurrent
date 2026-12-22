/// - **Overlay**: sum-view — Built-in HTTP API errors, structured decode errors, and RFC 9457 Problem Details.

///|
/// Request or response slot where schema decoding or encoding failed.
#derive(Eq, @debug.Debug)
pub(all) enum HttpApiDecodeLocation {
  Path
  Query
  Headers
  Payload
  Body
  ResponseHeaders
}

///|
/// Wire string representation of a decode failure location.
pub fn HttpApiDecodeLocation::to_string(self : HttpApiDecodeLocation) -> String {
  match self {
    Path => "Path"
    Query => "Query"
    Headers => "Headers"
    Payload => "Payload"
    Body => "Body"
    ResponseHeaders => "ResponseHeaders"
  }
}

///|
/// Parse a decode failure location from its wire string.
pub fn HttpApiDecodeLocation::from_string(s : String) -> HttpApiDecodeLocation? {
  match s {
    "Path" | "Params" => Some(Path)
    "Query" => Some(Query)
    "Headers" => Some(Headers)
    "Payload" => Some(Payload)
    "Body" => Some(Body)
    "ResponseHeaders" => Some(ResponseHeaders)
    _ => None
  }
}

///|
pub impl Show for HttpApiDecodeLocation with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Structured error returned when request decoding or response encoding fails
/// schema validation (Effect `HttpApiSchemaError` / `HttpApiDecodeError`).
#derive(Eq, @debug.Debug)
pub(all) struct HttpApiDecodeError {
  location : HttpApiDecodeLocation
  message : String
  issues : Array[@Schema.FlatIssue]
}

///|
/// Construct an `HttpApiDecodeError` with optional flattened schema issues.
pub fn HttpApiDecodeError::new(
  location : HttpApiDecodeLocation,
  message : String,
  issues~ : ArrayView[@Schema.FlatIssue] = [],
) -> HttpApiDecodeError {
  let copied : Array[@Schema.FlatIssue] = []
  for item in issues {
    copied.push(item)
  }
  { location, message, issues: copied, }
}

///|
/// Build an `HttpApiDecodeError` directly from a `@Schema.Issue`.
pub fn HttpApiDecodeError::from_issue(
  location : HttpApiDecodeLocation,
  issue : @Schema.Issue,
) -> HttpApiDecodeError {
  { location, message: issue.format_flat(), issues: issue.flatten(), }
}

///|
/// HTTP status code associated with this decode error: 400 for request decoding
/// errors (`Path`, `Query`, `Headers`, `Payload`) and 500 for response encoding
/// errors (`Body`, `ResponseHeaders`).
pub fn HttpApiDecodeError::status(self : HttpApiDecodeError) -> Int32 {
  match self.location {
    Body | ResponseHeaders => 500
    Path | Query | Headers | Payload => 400
  }
}

///|
fn flat_issue_to_json(issue : @Schema.FlatIssue) -> @json.Json {
  let path_arr : Array[@json.Json] = []
  for seg in issue.path {
    match seg {
      Key(k) => path_arr.push(@json.Json::string(k))
      Index(i) => path_arr.push(@json.Json::number(i.to_double()))
    }
  }
  let obj : Map[String, @json.Json] = Map([])
  obj["path"] = @json.Json::array(path_arr)
  obj["message"] = @json.Json::string(issue.message)
  @json.Json::object(obj)
}

///|
fn flat_issue_from_json(value : @json.Json) -> @Schema.FlatIssue? {
  match value {
    Object(obj) => {
      let msg = match obj.get("message") {
        Some(String(s)) => s
        _ => return None
      }
      let segs : Array[@Schema.PathSegment] = []
      if obj.get("path") is Some(Array(arr)) {
        for item in arr {
          match item {
            String(k) => segs.push(@Schema.PathSegment::Key(k))
            Number(n, ..) => segs.push(@Schema.PathSegment::Index(n.to_int()))
            _ => ()
          }
        }
      }
      Some(@Schema.FlatIssue::{ path: segs, message: msg, })
    }
    _ => None
  }
}

///|
/// Serialize an `HttpApiDecodeError` to a structured JSON object.
pub fn HttpApiDecodeError::to_json(self : HttpApiDecodeError) -> @json.Json {
  let issues_json : Array[@json.Json] = []
  for issue in self.issues {
    issues_json.push(flat_issue_to_json(issue))
  }
  let obj : Map[String, @json.Json] = Map([])
  obj["error"] = @json.Json::string("HttpApiDecodeError")
  obj["status"] = @json.Json::number(self.status().to_double())
  obj["location"] = @json.Json::string(self.location.to_string())
  obj["message"] = @json.Json::string(self.message)
  obj["issues"] = @json.Json::array(issues_json)
  @json.Json::object(obj)
}

///|
/// Decode an `HttpApiDecodeError` from a structured JSON value.
pub fn HttpApiDecodeError::from_json(value : @json.Json) -> HttpApiDecodeError? {
  match value {
    Object(obj) => {
      let tag = match obj.get("error") {
        Some(String(s)) => s
        _ => return None
      }
      if tag != "HttpApiDecodeError" && tag != "DecodeError" {
        return None
      }
      let loc = match obj.get("location") {
        Some(String(s)) =>
          HttpApiDecodeLocation::from_string(s).unwrap_or(Payload)
        _ => Payload
      }
      let message = match obj.get("message") {
        Some(String(s)) => s
        _ => "decode error"
      }
      let issues : Array[@Schema.FlatIssue] = []
      if obj.get("issues") is Some(Array(arr)) {
        for item in arr {
          if flat_issue_from_json(item) is Some(fi) {
            issues.push(fi)
          }
        }
      }
      Some({ location: loc, message, issues, })
    }
    _ => None
  }
}

///|
/// Convert an `HttpApiDecodeError` into a structured JSON `@Http.HttpServerResponse`.
pub fn HttpApiDecodeError::to_response(
  self : HttpApiDecodeError,
) -> @Http.HttpServerResponse {
  @Http.HttpServerResponse::json(self.to_json(), status=self.status())
}

///|
/// Schema for `HttpApiDecodeError`.
pub fn HttpApiDecodeError::schema() -> @Schema.Schema[HttpApiDecodeError] {
  let js_obj : Map[String, @json.Json] = Map([])
  js_obj["type"] = @json.Json::string("object")
  let props : Map[String, @json.Json] = Map([])
  props["error"] = @json.Json::object(
    Map([("type", @json.Json::string("string"))]),
  )
  props["status"] = @json.Json::object(
    Map([("type", @json.Json::string("integer"))]),
  )
  props["location"] = @json.Json::object(
    Map([("type", @json.Json::string("string"))]),
  )
  props["message"] = @json.Json::object(
    Map([("type", @json.Json::string("string"))]),
  )
  props["issues"] = @json.Json::object(
    Map([
      ("type", @json.Json::string("array")),
      (
        "items",
        @json.Json::object(
          Map([
            ("type", @json.Json::string("object")),
            (
              "properties",
              @json.Json::object(
                Map([
                  (
                    "path",
                    @json.Json::object(
                      Map([("type", @json.Json::string("array"))]),
                    ),
                  ),
                  (
                    "message",
                    @json.Json::object(
                      Map([("type", @json.Json::string("string"))]),
                    ),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
    ]),
  )
  js_obj["properties"] = @json.Json::object(props)
  js_obj["required"] = @json.Json::array([
    @json.Json::string("error"),
    @json.Json::string("location"),
    @json.Json::string("message"),
  ])
  @Schema.Schema::declare_(
    decode=j => {
      match HttpApiDecodeError::from_json(j) {
        Some(err) => err
        None => fail("expected HttpApiDecodeError JSON object")
      }
    },
    encode=err => err.to_json(),
    expected="HttpApiDecodeError",
    json_schema=@json.Json::object(js_obj),
  ).annotate(identifier="HttpApiDecodeError")
}

///|
pub impl Show for HttpApiDecodeError with fn output(self, logger) {
  logger.write_string("HttpApiDecodeError(\{self.location}: \{self.message})")
}

///|
/// RFC 9457 Problem Details payload (`application/problem+json`).
#derive(Eq, @debug.Debug)
pub(all) struct ProblemDetails {
  problem_type : String
  status : Int32
  title : String
  detail : String?
  instance : String?
  errors : Array[@Schema.FlatIssue]
}

///|
/// Construct a `ProblemDetails` value.
pub fn ProblemDetails::new(
  status~ : Int32,
  title~ : String,
  problem_type~ : String = "about:blank",
  detail? : String,
  instance? : String,
  errors~ : ArrayView[@Schema.FlatIssue] = [],
) -> ProblemDetails {
  let errs : Array[@Schema.FlatIssue] = []
  for item in errors {
    errs.push(item)
  }
  { problem_type, status, title, detail, instance, errors: errs, }
}

///|
/// Build an RFC 9457 `ProblemDetails` payload from an `HttpApiDecodeError`.
pub fn ProblemDetails::from_decode_error(
  error : HttpApiDecodeError,
) -> ProblemDetails {
  let st = error.status()
  let title = if st == 400 { "Bad Request" } else { "Internal Server Error" }
  {
    problem_type: "about:blank",
    status: st,
    title,
    detail: Some(error.message),
    instance: None,
    errors: error.issues.copy(),
  }
}

///|
/// Serialize `ProblemDetails` to JSON.
pub fn ProblemDetails::to_json(self : ProblemDetails) -> @json.Json {
  let obj : Map[String, @json.Json] = Map([])
  obj["type"] = @json.Json::string(self.problem_type)
  obj["status"] = @json.Json::number(self.status.to_double())
  obj["title"] = @json.Json::string(self.title)
  if self.detail is Some(d) {
    obj["detail"] = @json.Json::string(d)
  }
  if self.instance is Some(i) {
    obj["instance"] = @json.Json::string(i)
  }
  if self.errors.length() > 0 {
    let arr : Array[@json.Json] = []
    for item in self.errors {
      arr.push(flat_issue_to_json(item))
    }
    obj["errors"] = @json.Json::array(arr)
  }
  @json.Json::object(obj)
}

///|
/// Render `ProblemDetails` as an `application/problem+json` response.
pub fn ProblemDetails::to_response(
  self : ProblemDetails,
) -> @Http.HttpServerResponse {
  @Http.HttpServerResponse::empty(status=self.status).set_body(
    @Http.HttpBody::text(
      self.to_json().stringify(),
      content_type="application/problem+json",
    ),
  )
}

///|
/// Schema for RFC 9457 `ProblemDetails`.
pub fn ProblemDetails::schema() -> @Schema.Schema[ProblemDetails] {
  let props : Map[String, @json.Json] = Map([])
  props["type"] = @json.Json::object(
    Map([("type", @json.Json::string("string"))]),
  )
  props["status"] = @json.Json::object(
    Map([("type", @json.Json::string("integer"))]),
  )
  props["title"] = @json.Json::object(
    Map([("type", @json.Json::string("string"))]),
  )
  props["detail"] = @json.Json::object(
    Map([("type", @json.Json::string("string"))]),
  )
  props["instance"] = @json.Json::object(
    Map([("type", @json.Json::string("string"))]),
  )
  let js = @json.Json::object(
    Map([
      ("type", @json.Json::string("object")),
      ("properties", @json.Json::object(props)),
      (
        "required",
        @json.Json::array([
          @json.Json::string("type"),
          @json.Json::string("status"),
          @json.Json::string("title"),
        ]),
      ),
    ]),
  )
  @Schema.Schema::declare_(
    decode=j => {
      match j {
        Object(obj) => {
          let problem_type = match obj.get("type") {
            Some(String(s)) => s
            _ => "about:blank"
          }
          let status = match obj.get("status") {
            Some(Number(n, ..)) => n.to_int()
            _ => fail("missing problem status")
          }
          let title = match obj.get("title") {
            Some(String(s)) => s
            _ => fail("missing problem title")
          }
          let detail = match obj.get("detail") {
            Some(String(s)) => Some(s)
            _ => None
          }
          let instance = match obj.get("instance") {
            Some(String(s)) => Some(s)
            _ => None
          }
          let errors : Array[@Schema.FlatIssue] = []
          if obj.get("errors") is Some(Array(arr)) {
            for item in arr {
              if flat_issue_from_json(item) is Some(fi) {
                errors.push(fi)
              }
            }
          }
          { problem_type, status, title, detail, instance, errors, }
        }
        _ => fail("expected ProblemDetails JSON object")
      }
    },
    encode=p => p.to_json(),
    expected="ProblemDetails",
    json_schema=js,
  ).annotate(identifier="ProblemDetails")
}

///|
/// Standard HTTP API error variants with associated HTTP status codes
/// (Effect `HttpApiError`).
#derive(Eq, @debug.Debug)
pub(all) suberror HttpApiError {
  BadRequest(String)
  Unauthorized(String)
  Forbidden(String)
  NotFound(String)
  MethodNotAllowed(String)
  NotAcceptable(String)
  RequestTimeout(String)
  Conflict(String)
  Gone(String)
  PayloadTooLarge(String)
  UnprocessableEntity(String)
  TooManyRequests(String)
  InternalServerError(String)
  NotImplemented(String)
  ServiceUnavailable(String)
  DecodeError(HttpApiDecodeError)
  Custom(status~ : Int32, tag~ : String, message~ : String, body~ : @json.Json?)
}

///|
/// Construct a 400 Bad Request `HttpApiError`.
pub fn HttpApiError::bad_request(
  message~ : String = "Bad Request",
) -> HttpApiError {
  BadRequest(message)
}

///|
/// Construct a 401 Unauthorized `HttpApiError`.
pub fn HttpApiError::unauthorized(
  message~ : String = "Unauthorized",
) -> HttpApiError {
  Unauthorized(message)
}

///|
/// Construct a 403 Forbidden `HttpApiError`.
pub fn HttpApiError::forbidden(message~ : String = "Forbidden") -> HttpApiError {
  Forbidden(message)
}

///|
/// Construct a 404 Not Found `HttpApiError`.
pub fn HttpApiError::not_found(message~ : String = "Not Found") -> HttpApiError {
  NotFound(message)
}

///|
/// Construct a 405 Method Not Allowed `HttpApiError`.
pub fn HttpApiError::method_not_allowed(
  message~ : String = "Method Not Allowed",
) -> HttpApiError {
  MethodNotAllowed(message)
}

///|
/// Construct a 406 Not Acceptable `HttpApiError`.
pub fn HttpApiError::not_acceptable(
  message~ : String = "Not Acceptable",
) -> HttpApiError {
  NotAcceptable(message)
}

///|
/// Construct a 408 Request Timeout `HttpApiError`.
pub fn HttpApiError::request_timeout(
  message~ : String = "Request Timeout",
) -> HttpApiError {
  RequestTimeout(message)
}

///|
/// Construct a 409 Conflict `HttpApiError`.
pub fn HttpApiError::conflict(message~ : String = "Conflict") -> HttpApiError {
  Conflict(message)
}

///|
/// Construct a 410 Gone `HttpApiError`.
pub fn HttpApiError::gone(message~ : String = "Gone") -> HttpApiError {
  Gone(message)
}

///|
/// Construct a 413 Payload Too Large `HttpApiError`.
pub fn HttpApiError::payload_too_large(
  message~ : String = "Payload Too Large",
) -> HttpApiError {
  PayloadTooLarge(message)
}

///|
/// Construct a 422 Unprocessable Entity `HttpApiError`.
pub fn HttpApiError::unprocessable_entity(
  message~ : String = "Unprocessable Entity",
) -> HttpApiError {
  UnprocessableEntity(message)
}

///|
/// Construct a 429 Too Many Requests `HttpApiError`.
pub fn HttpApiError::too_many_requests(
  message~ : String = "Too Many Requests",
) -> HttpApiError {
  TooManyRequests(message)
}

///|
/// Construct a 500 Internal Server Error `HttpApiError`.
pub fn HttpApiError::internal_server_error(
  message~ : String = "Internal Server Error",
) -> HttpApiError {
  InternalServerError(message)
}

///|
/// Construct a 501 Not Implemented `HttpApiError`.
pub fn HttpApiError::not_implemented(
  message~ : String = "Not Implemented",
) -> HttpApiError {
  NotImplemented(message)
}

///|
/// Construct a 503 Service Unavailable `HttpApiError`.
pub fn HttpApiError::service_unavailable(
  message~ : String = "Service Unavailable",
) -> HttpApiError {
  ServiceUnavailable(message)
}

///|
/// Wrap an `HttpApiDecodeError` as an `HttpApiError`.
pub fn HttpApiError::decode_error(err : HttpApiDecodeError) -> HttpApiError {
  DecodeError(err)
}

///|
/// HTTP status code for this `HttpApiError`.
pub fn HttpApiError::status(self : HttpApiError) -> Int32 {
  match self {
    BadRequest(_) => 400
    Unauthorized(_) => 401
    Forbidden(_) => 403
    NotFound(_) => 404
    MethodNotAllowed(_) => 405
    NotAcceptable(_) => 406
    RequestTimeout(_) => 408
    Conflict(_) => 409
    Gone(_) => 410
    PayloadTooLarge(_) => 413
    UnprocessableEntity(_) => 422
    TooManyRequests(_) => 429
    InternalServerError(_) => 500
    NotImplemented(_) => 501
    ServiceUnavailable(_) => 503
    DecodeError(err) => err.status()
    Custom(status~, ..) => status
  }
}

///|
/// Canonical error tag name for this `HttpApiError`.
pub fn HttpApiError::tag(self : HttpApiError) -> String {
  match self {
    BadRequest(_) => "BadRequest"
    Unauthorized(_) => "Unauthorized"
    Forbidden(_) => "Forbidden"
    NotFound(_) => "NotFound"
    MethodNotAllowed(_) => "MethodNotAllowed"
    NotAcceptable(_) => "NotAcceptable"
    RequestTimeout(_) => "RequestTimeout"
    Conflict(_) => "Conflict"
    Gone(_) => "Gone"
    PayloadTooLarge(_) => "PayloadTooLarge"
    UnprocessableEntity(_) => "UnprocessableEntity"
    TooManyRequests(_) => "TooManyRequests"
    InternalServerError(_) => "InternalServerError"
    NotImplemented(_) => "NotImplemented"
    ServiceUnavailable(_) => "ServiceUnavailable"
    DecodeError(_) => "HttpApiDecodeError"
    Custom(tag~, ..) => tag
  }
}

///|
/// Human-readable error message for this `HttpApiError`.
pub fn HttpApiError::message(self : HttpApiError) -> String {
  match self {
    BadRequest(m)
    | Unauthorized(m)
    | Forbidden(m)
    | NotFound(m)
    | MethodNotAllowed(m)
    | NotAcceptable(m)
    | RequestTimeout(m)
    | Conflict(m)
    | Gone(m)
    | PayloadTooLarge(m)
    | UnprocessableEntity(m)
    | TooManyRequests(m)
    | InternalServerError(m)
    | NotImplemented(m)
    | ServiceUnavailable(m) => m
    DecodeError(err) => err.message
    Custom(message~, ..) => message
  }
}

///|
/// Serialize an `HttpApiError` to JSON. Built-in errors use Effect's wire form
/// `{"_tag": "<Tag>"}` (`HttpApiError.<Tag>` encoded by its schema); a
/// `DecodeError` uses `HttpApiDecodeError::to_json` and `Custom` errors a
/// structured `{error, status, message, body?}` object.
pub fn HttpApiError::to_json(self : HttpApiError) -> @json.Json {
  match self {
    DecodeError(err) => err.to_json()
    Custom(status~, tag~, message~, body~) => {
      let obj : Map[String, @json.Json] = Map([])
      obj["error"] = @json.Json::string(tag)
      obj["status"] = @json.Json::number(status.to_double())
      obj["message"] = @json.Json::string(message)
      if body is Some(b) {
        obj["body"] = b
      }
      @json.Json::object(obj)
    }
    _ => @json.Json::object(Map([("_tag", @json.Json::string(self.tag()))]))
  }
}

///|
/// The built-in error for an Effect `HttpApiError` tag, with its default message.
fn builtin_error_of_tag(tag : String, message? : String) -> HttpApiError? {
  match tag {
    "BadRequest" => Some(BadRequest(message.unwrap_or("Bad Request")))
    "Unauthorized" => Some(Unauthorized(message.unwrap_or("Unauthorized")))
    "Forbidden" => Some(Forbidden(message.unwrap_or("Forbidden")))
    "NotFound" => Some(NotFound(message.unwrap_or("Not Found")))
    "MethodNotAllowed" =>
      Some(MethodNotAllowed(message.unwrap_or("Method Not Allowed")))
    "NotAcceptable" => Some(NotAcceptable(message.unwrap_or("Not Acceptable")))
    "RequestTimeout" =>
      Some(RequestTimeout(message.unwrap_or("Request Timeout")))
    "Conflict" => Some(Conflict(message.unwrap_or("Conflict")))
    "Gone" => Some(Gone(message.unwrap_or("Gone")))
    "PayloadTooLarge" =>
      Some(PayloadTooLarge(message.unwrap_or("Payload Too Large")))
    "UnprocessableEntity" =>
      Some(UnprocessableEntity(message.unwrap_or("Unprocessable Entity")))
    "TooManyRequests" =>
      Some(TooManyRequests(message.unwrap_or("Too Many Requests")))
    "InternalServerError" =>
      Some(InternalServerError(message.unwrap_or("Internal Server Error")))
    "NotImplemented" =>
      Some(NotImplemented(message.unwrap_or("Not Implemented")))
    "ServiceUnavailable" =>
      Some(ServiceUnavailable(message.unwrap_or("Service Unavailable")))
    _ => None
  }
}

///|
/// Reconstruct an `HttpApiError` from a status code and optional message.
pub fn HttpApiError::from_status(
  status : Int32,
  message? : String,
) -> HttpApiError {
  let msg = match message {
    Some(m) if !m.is_empty() => m
    _ => @Http.HttpStatus::reason_phrase(status)
  }
  match status {
    400 => BadRequest(msg)
    401 => Unauthorized(msg)
    403 => Forbidden(msg)
    404 => NotFound(msg)
    405 => MethodNotAllowed(msg)
    406 => NotAcceptable(msg)
    408 => RequestTimeout(msg)
    409 => Conflict(msg)
    410 => Gone(msg)
    413 => PayloadTooLarge(msg)
    422 => UnprocessableEntity(msg)
    429 => TooManyRequests(msg)
    500 => InternalServerError(msg)
    501 => NotImplemented(msg)
    503 => ServiceUnavailable(msg)
    _ => Custom(status~, tag="HttpError", message=msg, body=None)
  }
}

///|
/// Decode an `HttpApiError` from JSON: Effect's `{"_tag": "<Tag>"}` form of a
/// built-in error, an `HttpApiDecodeError` object, or a structured
/// `{error, status?, message?, body?}` object.
pub fn HttpApiError::from_json(value : @json.Json) -> HttpApiError? {
  if HttpApiDecodeError::from_json(value) is Some(derr) {
    return Some(DecodeError(derr))
  }
  match value {
    Object(obj) if obj.get("_tag") is Some(String(t)) => builtin_error_of_tag(t)
    Object(obj) => {
      let tag = match obj.get("error") {
        Some(String(s)) => s
        _ => return None
      }
      let msg = match obj.get("message") {
        Some(String(s)) => s
        _ => tag
      }
      let status = match obj.get("status") {
        Some(Number(n, ..)) => Some(n.to_int())
        _ => None
      }
      match tag {
        "BadRequest" => Some(BadRequest(msg))
        "Unauthorized" => Some(Unauthorized(msg))
        "Forbidden" => Some(Forbidden(msg))
        "NotFound" => Some(NotFound(msg))
        "MethodNotAllowed" => Some(MethodNotAllowed(msg))
        "NotAcceptable" => Some(NotAcceptable(msg))
        "RequestTimeout" => Some(RequestTimeout(msg))
        "Conflict" => Some(Conflict(msg))
        "Gone" => Some(Gone(msg))
        "PayloadTooLarge" => Some(PayloadTooLarge(msg))
        "UnprocessableEntity" => Some(UnprocessableEntity(msg))
        "TooManyRequests" => Some(TooManyRequests(msg))
        "InternalServerError" => Some(InternalServerError(msg))
        "NotImplemented" => Some(NotImplemented(msg))
        "ServiceUnavailable" => Some(ServiceUnavailable(msg))
        _ =>
          Some(
            Custom(
              status=status.unwrap_or(500),
              tag~,
              message=msg,
              body=obj.get("body"),
            ),
          )
      }
    }
    _ => None
  }
}

///|
/// Render this `HttpApiError` as a JSON `@Http.HttpServerResponse` with its status code.
pub fn HttpApiError::to_response(
  self : HttpApiError,
) -> @Http.HttpServerResponse {
  @Http.HttpServerResponse::json(self.to_json(), status=self.status())
}

///|
/// Render this `HttpApiError` as an empty `@Http.HttpServerResponse` with its status code.
pub fn HttpApiError::to_empty_response(
  self : HttpApiError,
) -> @Http.HttpServerResponse {
  @Http.HttpServerResponse::empty(status=self.status())
}

///|
/// Effect's encoded JSON Schema of a built-in error: `{"_tag": <tags>}`.
fn error_json_schema(tags : Array[String]) -> @json.Json {
  let tag_schema : Map[String, @json.Json] = Map([
    ("type", @json.Json::string("string")),
  ])
  if !tags.is_empty() {
    tag_schema["enum"] = @json.Json::array(tags.map(t => @json.Json::string(t)))
  }
  @json.Json::object(
    Map([
      ("type", @json.Json::string("object")),
      (
        "properties",
        @json.Json::object(Map([("_tag", @json.Json::object(tag_schema))])),
      ),
      ("required", @json.Json::array([@json.Json::string("_tag")])),
      ("additionalProperties", @json.Json::boolean(false)),
    ]),
  )
}

///|
/// Bidirectional `@Schema.Schema` for any `HttpApiError`.
pub fn HttpApiError::schema() -> @Schema.Schema[HttpApiError] {
  @Schema.Schema::declare_(
    decode=j => {
      match HttpApiError::from_json(j) {
        Some(err) => err
        None => fail("expected HttpApiError JSON object")
      }
    },
    encode=err => err.to_json(),
    expected="HttpApiError",
    json_schema=error_json_schema([]),
  ).annotate(identifier="HttpApiError")
}

///|
/// Build a status-tagged `@Schema.Schema[HttpApiError]` for OpenAPI documentation.
/// For a built-in tag (`name` such as `"Unauthorized"`) it matches Effect's
/// `HttpApiError.<Tag>`: the body is `{"_tag": "<Tag>"}`, documented as the
/// component `effect_HttpApiError_<Tag>Encoded` with response description `<Tag>`.
pub fn HttpApiError::status_schema(
  status : Int32,
  name? : String,
) -> @Schema.Schema[HttpApiError] {
  let title = name.unwrap_or(@Http.HttpStatus::reason_phrase(status))
  // Effect's built-in errors are tagged structs {"_tag": "<Tag>"}, documented
  // as the component effect_HttpApiError_<Tag>Encoded.
  if builtin_error_of_tag(title) is Some(err_val) {
    return @Schema.Schema::object(
        @Schema.Fields::one(
          @Schema.Field::required("_tag", @Schema.Schema::literal(title)),
        ),
      )
      .transform(decode=_ => err_val, encode=_ => title)
      .annotate(
        identifier="effect_HttpApiError_\{title}Encoded",
        description=title,
      )
  }
  @Schema.Schema::declare_(
    decode=j => {
      match HttpApiError::from_json(j) {
        Some(err) => err
        None => fail("expected \{title} JSON object")
      }
    },
    encode=err => err.to_json(),
    expected=title,
    json_schema=error_json_schema([]),
  ).annotate(description=title)
}

///|
/// Schema for 400 Bad Request responses.
pub fn HttpApiError::bad_request_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(400, name="BadRequest")
}

///|
/// Schema for 401 Unauthorized responses.
pub fn HttpApiError::unauthorized_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(401, name="Unauthorized")
}

///|
/// Schema for 403 Forbidden responses.
pub fn HttpApiError::forbidden_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(403, name="Forbidden")
}

///|
/// Schema for 404 Not Found responses.
pub fn HttpApiError::not_found_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(404, name="NotFound")
}

///|
/// Schema for 405 Method Not Allowed responses.
pub fn HttpApiError::method_not_allowed_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(405, name="MethodNotAllowed")
}

///|
/// Schema for 406 Not Acceptable responses.
pub fn HttpApiError::not_acceptable_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(406, name="NotAcceptable")
}

///|
/// Schema for 408 Request Timeout responses.
pub fn HttpApiError::request_timeout_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(408, name="RequestTimeout")
}

///|
/// Schema for 410 Gone responses.
pub fn HttpApiError::gone_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(410, name="Gone")
}

///|
/// Schema for 501 Not Implemented responses.
pub fn HttpApiError::not_implemented_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(501, name="NotImplemented")
}

///|
/// Schema for 409 Conflict responses.
pub fn HttpApiError::conflict_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(409, name="Conflict")
}

///|
/// Schema for 422 Unprocessable Entity responses.
pub fn HttpApiError::unprocessable_entity_schema() -> @Schema.Schema[
  HttpApiError,
] {
  HttpApiError::status_schema(422, name="UnprocessableEntity")
}

///|
/// Schema for 429 Too Many Requests responses.
pub fn HttpApiError::too_many_requests_schema() -> @Schema.Schema[HttpApiError] {
  HttpApiError::status_schema(429, name="TooManyRequests")
}

///|
/// Schema for 500 Internal Server Error responses.
pub fn HttpApiError::internal_server_error_schema() -> @Schema.Schema[
  HttpApiError,
] {
  HttpApiError::status_schema(500, name="InternalServerError")
}

///|
/// Schema for 503 Service Unavailable responses.
pub fn HttpApiError::service_unavailable_schema() -> @Schema.Schema[
  HttpApiError,
] {
  HttpApiError::status_schema(503, name="ServiceUnavailable")
}

///|
pub impl Show for HttpApiError with fn output(self, logger) {
  logger.write_string("\{self.tag()}(\{self.status()}): \{self.message()}")
}
