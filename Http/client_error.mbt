/// - **Overlay**: raii-async — Typed HTTP client error variants and cancellation-safe guard helper.

///|
/// Failure of an HTTP client exchange (Effect HttpClientError). The first
/// three variants are request errors (nothing was received), the next three
/// are response errors. `RateLimiterError` is a request refused by
/// `HttpClient::with_rate_limiter` (Effect `RateLimiterError`, a separate error
/// type there).
#derive(Eq, @debug.Debug)
pub(all) suberror HttpClientError {
  /// The request could not be sent or the connection failed (also timeouts).
  TransportError(method_~ : HttpMethod, url~ : String, description~ : String)
  /// The request body could not be encoded.
  EncodeError(method_~ : HttpMethod, url~ : String, description~ : String)
  /// The request URL is not a valid absolute URL.
  InvalidUrlError(method_~ : HttpMethod, url~ : String, description~ : String)
  /// The response status was rejected by a status filter.
  StatusCodeError(
    method_~ : HttpMethod,
    url~ : String,
    status~ : Int32,
    headers~ : Headers,
    description~ : String,
  )
  /// The response body could not be decoded.
  DecodeError(
    method_~ : HttpMethod,
    url~ : String,
    status~ : Int32,
    description~ : String,
  )
  /// A body was required but the response had none.
  EmptyBodyError(method_~ : HttpMethod, url~ : String, status~ : Int32)
  /// The request was refused by `HttpClient::with_rate_limiter` before it was
  /// sent (Effect `RateLimiterError`); `error` says when to retry.
  RateLimiterError(
    method_~ : HttpMethod,
    url~ : String,
    error~ : @Resilience.RateLimitExceededError,
  )
}

///|
/// Method of the request that failed.
pub fn HttpClientError::http_method(self : HttpClientError) -> HttpMethod {
  match self {
    TransportError(method_~, ..) => method_
    EncodeError(method_~, ..) => method_
    InvalidUrlError(method_~, ..) => method_
    StatusCodeError(method_~, ..) => method_
    DecodeError(method_~, ..) => method_
    EmptyBodyError(method_~, ..) => method_
    RateLimiterError(method_~, ..) => method_
  }
}

///|
/// URL of the request that failed.
pub fn HttpClientError::url(self : HttpClientError) -> String {
  match self {
    TransportError(url~, ..) => url
    EncodeError(url~, ..) => url
    InvalidUrlError(url~, ..) => url
    StatusCodeError(url~, ..) => url
    DecodeError(url~, ..) => url
    EmptyBodyError(url~, ..) => url
    RateLimiterError(url~, ..) => url
  }
}

///|
/// Status of the response, for response errors.
pub fn HttpClientError::status(self : HttpClientError) -> Int32? {
  match self {
    StatusCodeError(status~, ..) => Some(status)
    DecodeError(status~, ..) => Some(status)
    EmptyBodyError(status~, ..) => Some(status)
    _ => None
  }
}

///|
/// Whether the failure happened before any response was received.
pub fn HttpClientError::is_request_error(self : HttpClientError) -> Bool {
  self.status() is None
}

///|
fn format_client_error_message(
  reason : String,
  description : String,
  info : String,
) -> String {
  if description != "" {
    "\{reason}: \{description} (\{info})"
  } else {
    "\{reason} error (\{info})"
  }
}

///|
/// Human readable message, e.g. "StatusCode: not ok (404 GET /users)".
/// Query parameters with sensitive default names are redacted from the URL.
pub fn HttpClientError::message(self : HttpClientError) -> String {
  let url = UrlParams::redact_url(self.url())
  let m = self.http_method()
  match self {
    TransportError(description~, ..) =>
      format_client_error_message("Transport", description, "\{m} \{url}")
    EncodeError(description~, ..) =>
      format_client_error_message("Encode", description, "\{m} \{url}")
    InvalidUrlError(description~, ..) =>
      format_client_error_message("InvalidUrl", description, "\{m} \{url}")
    StatusCodeError(status~, description~, ..) =>
      format_client_error_message(
        "StatusCode",
        description,
        "\{status} \{m} \{url}",
      )
    DecodeError(status~, description~, ..) =>
      format_client_error_message(
        "Decode",
        description,
        "\{status} \{m} \{url}",
      )
    EmptyBodyError(status~, ..) => "EmptyBody error (\{status} \{m} \{url})"
    RateLimiterError(error~, ..) =>
      "RateLimiterError (\{m} \{url}): rate limit exceeded (retry after \{error.retry_after})"
  }
}

///|
pub impl Show for HttpClientError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
/// Return a copy of `response` whose request query parameters and headers have
/// `names` redacted so downstream errors never leak those secrets
/// (Effect HttpClientError.addResponseRedactedNames).
pub fn HttpClientError::add_response_redacted_names(
  response : HttpClientResponse,
  names : ArrayView[String],
) -> HttpClientResponse {
  let req = response.request
  let redacted_req : HttpClientRequest = {
    ..req,
    url: UrlParams::redact_url(req.url, names~),
    url_params: req.url_params.redact(names),
    headers: req.headers.redact(names~),
  }
  {
    ..response,
    request: redacted_req,
    headers: response.headers.redact(names~),
  }
}

///|
/// Return a copy of `err` with `names` redacted from its URL query parameters
/// and (for `StatusCodeError`) headers
/// (Effect HttpClientError.addFailureRedactedNames).
pub fn HttpClientError::add_failure_redacted_names(
  err : HttpClientError,
  names : ArrayView[String],
) -> HttpClientError {
  match err {
    TransportError(method_~, url~, description~) =>
      TransportError(
        method_~,
        url=UrlParams::redact_url(url, names~),
        description~,
      )
    EncodeError(method_~, url~, description~) =>
      EncodeError(
        method_~,
        url=UrlParams::redact_url(url, names~),
        description~,
      )
    InvalidUrlError(method_~, url~, description~) =>
      InvalidUrlError(
        method_~,
        url=UrlParams::redact_url(url, names~),
        description~,
      )
    StatusCodeError(method_~, url~, status~, headers~, description~) =>
      StatusCodeError(
        method_~,
        url=UrlParams::redact_url(url, names~),
        status~,
        headers=headers.redact(names~),
        description~,
      )
    DecodeError(method_~, url~, status~, description~) =>
      DecodeError(
        method_~,
        url=UrlParams::redact_url(url, names~),
        status~,
        description~,
      )
    EmptyBodyError(method_~, url~, status~) =>
      EmptyBodyError(method_~, url=UrlParams::redact_url(url, names~), status~)
    RateLimiterError(method_~, url~, error~) =>
      RateLimiterError(method_~, url=UrlParams::redact_url(url, names~), error~)
  }
}

///|
/// Run a user supplied async step, turning a raised error into a Defect and a
/// cancellation into an Interrupted outcome.
async fn[A, E] guarded(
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
