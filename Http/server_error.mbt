/// - **Overlay**: builder-values — Typed HTTP server errors and Cause-to-Response mapping (Effect HttpServerError).

///|
/// Failure of an HTTP server handler (Effect HttpServerError). Each variant
/// maps to a response status, see to_response.
#derive(Eq, @debug.Debug)
pub(all) suberror HttpServerError {
  /// The request could not be parsed (400, or 413 when body_too_large).
  RequestParseError(
    method_~ : HttpMethod,
    url~ : String,
    description~ : String,
    body_too_large~ : Bool,
  )
  /// No route matched the request (404).
  RouteNotFound(method_~ : HttpMethod, url~ : String)
  /// The handler failed (500).
  InternalError(method_~ : HttpMethod, url~ : String, description~ : String)
  /// The response could not be produced or sent (500).
  ResponseError(
    method_~ : HttpMethod,
    url~ : String,
    status~ : Int32,
    description~ : String,
  )
  /// The server could not be started.
  ServeError(String)
}

///|
/// Human readable message, e.g. "RouteNotFound (GET /missing)".
pub fn HttpServerError::message(self : HttpServerError) -> String {
  match self {
    RequestParseError(method_~, url~, description~, ..) =>
      "RequestParseError (\{method_} \{url}): \{description}"
    RouteNotFound(method_~, url~) => "RouteNotFound (\{method_} \{url})"
    InternalError(method_~, url~, description~) =>
      "InternalError (\{method_} \{url}): \{description}"
    ResponseError(method_~, url~, status~, description~) =>
      "ResponseError (\{status} \{method_} \{url}): \{description}"
    ServeError(description) => "ServeError: \{description}"
  }
}

///|
pub impl Show for HttpServerError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
/// The empty response that represents this error: 400/413 for
/// RequestParseError, 404 for RouteNotFound, 500 otherwise.
pub fn HttpServerError::to_response(
  self : HttpServerError,
) -> HttpServerResponse {
  let status = match self {
    RequestParseError(body_too_large~, ..) =>
      if body_too_large {
        413
      } else {
        400
      }
    RouteNotFound(..) => 404
    _ => 500
  }
  HttpServerResponse::empty(status~)
}

///|
/// Response for a failed handler: the response of the first typed failure,
/// 500 for defects, and for pure interruption 499 when the client went away
/// (client_abort) or 503 when the server is shutting down. The returned
/// cause keeps what should still be reported: failures and defects, or the
/// interrupts when there is nothing else.
pub fn HttpServerError::cause_response(
  cause : @Concurrent.Cause[HttpServerError],
  client_abort~ : Bool = false,
) -> (HttpServerResponse, @Concurrent.Cause[HttpServerError]) {
  let failures = cause.filter_reasons(r => r is (Fail(_) | Die(_)))
  if failures.is_empty() && cause.has_interrupt() {
    return (
      HttpServerResponse::empty(status=if client_abort { 499 } else { 503 }),
      cause.filter_reasons(r => r is Interrupt(_)),
    )
  }
  let response = match cause.first_failure() {
    Some(err) => err.to_response()
    None => HttpServerResponse::empty(status=500)
  }
  (response, failures)
}

///|
/// Like cause_response without looking at interruption: the response of the
/// first typed failure, else 500, plus the cause when it is not empty.
pub fn HttpServerError::cause_response_stripped(
  cause : @Concurrent.Cause[HttpServerError],
) -> (HttpServerResponse, @Concurrent.Cause[HttpServerError]?) {
  let response = match cause.first_failure() {
    Some(err) => err.to_response()
    None => HttpServerResponse::empty(status=500)
  }
  (response, if cause.is_empty() { None } else { Some(cause) })
}

///|
/// The response of a finished handler: its value, or the error response.
pub fn HttpServerError::exit_response(
  exit : @Concurrent.Exit[HttpServerResponse, HttpServerError],
) -> HttpServerResponse {
  match exit {
    ExitSuccess(response) => response
    ExitFailure(cause) => HttpServerError::cause_response_stripped(cause).0
  }
}
