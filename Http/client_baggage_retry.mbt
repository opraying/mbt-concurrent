/// - **Overlay**: higher-order — Effect 4.2.0 `HttpClient::with_baggage` and `HttpClient::retry_after_at_most`.

///|
/// Add W3C `baggage` header from `baggage()` to outgoing requests
/// (Effect `HttpClient.withBaggage` parity).
///
/// Keeps any existing `baggage` header on the request and adds no header when
/// the encoded baggage is empty. `follow_redirects` strips `baggage` on
/// cross-origin redirects.
pub fn HttpClient::with_baggage(
  self : HttpClient,
  baggage : () -> Baggage,
) -> HttpClient {
  self.map_request(req => {
    if req.headers.has("baggage") {
      req
    } else {
      let encoded = HttpTraceContext::baggage_to_header(baggage())
      if encoded == "" {
        req
      } else {
        req.set_header("baggage", encoded)
      }
    }
  })
}

///|
fn retry_after_delay_opt(
  err : HttpClientError,
  now_ms : Int64,
) -> @Concurrent.Duration? {
  guard err is StatusCodeError(headers~, ..) else { return None }
  guard headers.get("retry-after") is Some(value) else { return None }
  let parsed = Headers::parse_retry_after(value) catch { _ => return None }
  Some(Headers::retry_after_delay(parsed, now_ms))
}

///|
/// Create a predicate for `StepSchedule::while_` that returns `false` when the
/// server requests a `Retry-After` delay strictly greater than `max`
/// (Effect `HttpClient.retryAfterAtMost` parity).
///
/// Reads `Retry-After` from `StatusCodeError` headers (which `retry_transient`
/// also synthesizes for transient responses). Returns `true` when the header is
/// absent or invalid, or when the parsed delay is `<= max`. HTTP dates are
/// compared against `meta.now_ms`.
pub fn[Out, D : @Concurrent.ToDuration] HttpClient::retry_after_at_most(
  max : D,
) -> (HttpClientError, Out, @Schedule.StepMetadata) -> Bool {
  let limit = max.to_duration()
  (err, _out, meta) => {
    match retry_after_delay_opt(err, meta.now_ms) {
      Some(delay) => delay <= limit
      None => true
    }
  }
}
