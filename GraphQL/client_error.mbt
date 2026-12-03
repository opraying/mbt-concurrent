/// - **Overlay**: sum-view — `GraphQLClientError` (Effect `GraphQLClientError`): the operation name plus a reason (response, transport, encode, decode, pagination) with retry classification.

///|
/// GraphQL errors returned by the server (Effect `ResponseError`).
#derive(Eq, @debug.Debug)
pub(all) struct ResponseError {
  /// The non-empty `errors` of the response.
  errors : Array[GraphQLError]
  /// The (partial) `data` of the response, if any.
  data : Json?
  /// The response `extensions`.
  extensions : Map[String, Json]?
  /// The HTTP status, when the transport has one.
  status : Int32?
  /// The response headers, when the transport has them.
  headers : Array[(String, String)]
  /// The delay asked for by a `retry-after` header.
  retry_after : @Concurrent.Duration?
}

///|
/// The request did not produce a GraphQL response (Effect `TransportError`).
#derive(Eq, @debug.Debug)
pub(all) struct TransportError {
  /// What went wrong.
  description : String
  /// The HTTP status, when there was a response.
  status : Int32?
  /// The response headers, when there was a response.
  headers : Array[(String, String)]
  /// The delay asked for by a `retry-after` header or SSE `retry` field.
  retry_after : @Concurrent.Duration?
  /// The WebSocket close code, when the connection closed.
  close_code : Int32?
  /// Whether retrying cannot help.
  fatal : Bool
}

///|
/// A transport error.
pub fn TransportError::make(
  description : String,
  status? : Int32,
  headers~ : ArrayView[(String, String)] = [],
  retry_after? : @Concurrent.Duration,
  close_code? : Int32,
  fatal~ : Bool = false,
) -> TransportError {
  {
    description,
    status,
    headers: headers.to_owned(),
    retry_after,
    close_code,
    fatal,
  }
}

///|
/// Why a GraphQL client call failed.
#derive(Eq, @debug.Debug)
pub(all) enum GraphQLClientErrorReason {
  /// The server answered with GraphQL errors.
  ResponseError(ResponseError)
  /// No GraphQL response was received.
  TransportError(TransportError)
  /// The variables did not encode with the operation's variables schema.
  EncodeError(String)
  /// The response did not decode with the operation's result schema, or
  /// was not a GraphQL response.
  DecodeError(String)
  /// A paginated query returned an inconsistent page.
  PaginationError(description~ : String, cursor~ : String?)
}

///|
/// A failed GraphQL client call: the operation name and the reason.
#derive(Eq, @debug.Debug)
pub(all) suberror GraphQLClientError {
  GraphQLClientError(operation~ : String, reason~ : GraphQLClientErrorReason)
}

///|
/// Whether a WebSocket close code means retrying cannot help: standard
/// codes other than 1000, 1001, 1005, 1006, 1012, 1013, 1014, and the
/// graphql-transport-ws codes 4400, 4401, 4403, 4406, 4409, 4429, 4500.
pub fn is_fatal_close_code(code : Int32) -> Bool {
  if code >= 1000 && code < 2000 {
    !(code is (1000 | 1001 | 1005 | 1006 | 1012 | 1013 | 1014))
  } else {
    code is (4400 | 4401 | 4403 | 4406 | 4409 | 4429 | 4500)
  }
}

///|
fn is_retryable_status(status : Int32) -> Bool {
  status == 429 || (status >= 500 && status < 600)
}

///|
/// The delay of a `retry-after` header value at `now_ms`, if it parses.
pub fn parse_retry_after(
  value : String?,
  now_ms : Int64,
) -> @Concurrent.Duration? {
  guard value is Some(v) else { return None }
  let parsed = @Http.Headers::parse_retry_after(v) catch { _ => return None }
  Some(@Http.Headers::retry_after_delay(parsed, now_ms))
}

///|
fn header_of(headers : ArrayView[(String, String)], name : String) -> String? {
  for h in headers {
    if h.0.to_lower() == name {
      return Some(h.1)
    }
  }
  None
}

///|
/// Whether retrying the call may succeed: a `retry-after`, a 429 or 5xx
/// status, or a non-fatal transport failure without a status.
pub fn GraphQLClientErrorReason::is_retryable(
  self : GraphQLClientErrorReason,
) -> Bool {
  match self {
    ResponseError(r) =>
      r.retry_after is Some(_) ||
      (r.status is Some(s) && is_retryable_status(s))
    TransportError(t) =>
      if t.fatal {
        false
      } else if t.close_code is Some(c) && is_fatal_close_code(c) {
        false
      } else if t.retry_after is Some(_) {
        true
      } else {
        match t.status {
          None => true
          Some(s) => is_retryable_status(s)
        }
      }
    EncodeError(_) | DecodeError(_) | PaginationError(..) => false
  }
}

///|
/// The reason's tag, as in Effect (`"ResponseError"`, ...).
pub fn GraphQLClientErrorReason::tag(self : GraphQLClientErrorReason) -> String {
  match self {
    ResponseError(_) => "ResponseError"
    TransportError(_) => "TransportError"
    EncodeError(_) => "EncodeError"
    DecodeError(_) => "DecodeError"
    PaginationError(..) => "PaginationError"
  }
}

///|
/// The reason's message: the GraphQL error messages joined by "; ", or the
/// description.
pub fn GraphQLClientErrorReason::message(
  self : GraphQLClientErrorReason,
) -> String {
  match self {
    ResponseError(r) => r.errors.map(e => e.message).join("; ")
    TransportError(t) => t.description
    EncodeError(d) | DecodeError(d) => d
    PaginationError(description~, ..) => description
  }
}

///|
/// The failed operation's name.
pub fn GraphQLClientError::operation(self : GraphQLClientError) -> String {
  match self {
    GraphQLClientError(operation~, ..) => operation
  }
}

///|
/// Why the call failed.
pub fn GraphQLClientError::reason(
  self : GraphQLClientError,
) -> GraphQLClientErrorReason {
  match self {
    GraphQLClientError(reason~, ..) => reason
  }
}

///|
/// Whether retrying the call may succeed.
pub fn GraphQLClientError::is_retryable(self : GraphQLClientError) -> Bool {
  self.reason().is_retryable()
}

///|
/// The delay the server asked for before a retry.
pub fn GraphQLClientError::retry_after(
  self : GraphQLClientError,
) -> @Concurrent.Duration? {
  match self.reason() {
    ResponseError(r) => r.retry_after
    TransportError(t) => t.retry_after
    _ => None
  }
}

///|
/// The HTTP status of a response or transport failure.
pub fn GraphQLClientError::status(self : GraphQLClientError) -> Int32? {
  match self.reason() {
    ResponseError(r) => r.status
    TransportError(t) => t.status
    _ => None
  }
}

///|
/// The HTTP headers of a response or transport failure.
pub fn GraphQLClientError::headers(
  self : GraphQLClientError,
) -> Array[(String, String)]? {
  match self.reason() {
    ResponseError(r) => Some(r.headers)
    TransportError(t) => Some(t.headers)
    _ => None
  }
}

///|
/// `"<operation>: <Tag>: <message>"`, as in Effect.
pub fn GraphQLClientError::message(self : GraphQLClientError) -> String {
  let reason = self.reason()
  "\{self.operation()}: \{reason.tag()}: \{reason.message()}"
}

///|
pub impl Show for GraphQLClientError with fn output(self, logger) {
  logger.write_string("GraphQLClientError(\{self.message()})")
}

///|
/// The `ResponseError` of a result with errors; `now_ms` dates its
/// `retry-after` header.
pub fn ResponseError::of_result(
  result : ExecutionResult,
  errors~ : ArrayView[GraphQLError] = result.errors,
  now_ms~ : Int64 = 0L,
) -> ResponseError {
  {
    errors: errors.to_owned(),
    data: result.data,
    extensions: result.extensions,
    status: result.status,
    headers: result.headers,
    retry_after: parse_retry_after(
      header_of(result.headers, "retry-after"),
      now_ms,
    ),
  }
}
