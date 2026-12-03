/// - **Overlay**: higher-order — Effect 4.2.0 `HttpMiddleware::baggage` and `HttpMiddleware::rate_limit` plus request baggage accessors.

///|
/// Return the W3C baggage map attached to this request by `HttpMiddleware::baggage`
/// (empty map if none was parsed or attached).
pub fn HttpServerRequest::baggage(self : HttpServerRequest) -> Baggage {
  match self.baggage {
    Some(b) => b
    None => Map([])
  }
}

///|
/// Return a copy of this request with `baggage` attached.
pub fn HttpServerRequest::with_baggage(
  self : HttpServerRequest,
  baggage : Baggage,
) -> HttpServerRequest {
  { ..self, baggage: Some(baggage), }
}

///|
/// Middleware that parses the incoming W3C `baggage` header via
/// `HttpTraceContext::baggage_from_header` and attaches it to the request
/// (accessible via `request.baggage()`, Effect `HttpMiddleware.baggage` parity).
///
/// Preserves any baggage already attached to the request when the `baggage`
/// header is absent. When `on_baggage` is supplied, invokes it with the active
/// baggage map for each request carrying a `baggage` header.
#alias(with_baggage_propagation)
pub fn HttpMiddleware::baggage(
  on_baggage? : (Baggage) -> Unit,
) -> HttpMiddleware {
  HttpMiddleware::make(app => {
    async fn(request) {
      match request.headers.get("baggage") {
        None => app(request)
        Some(header) => {
          let parsed = HttpTraceContext::baggage_from_header(header[:])
          if on_baggage is Some(cb) {
            cb(parsed)
          }
          app(request.with_baggage(parsed))
        }
      }
    }
  })
}

///|
fn duration_ceil_seconds(d : @Concurrent.Duration) -> Int64? {
  match d.to_millis() {
    None => None
    Some(ms) => if ms <= 0L { Some(0L) } else { Some((ms + 999L) / 1000L) }
  }
}

///|
fn apply_rate_limit_headers(
  response : HttpServerResponse,
  limit : Int32,
  remaining : Int32,
  reset : @Concurrent.Duration,
  exceeded : Bool,
) -> HttpServerResponse {
  let clamped_remaining = if remaining < 0 { 0 } else { remaining }
  if response.headers.get("ratelimit-remaining") is Some(cur_str) {
    if parse_digits(trim_str(cur_str)) is Some(cur) &&
      cur < clamped_remaining.to_int64() {
      return response
    }
  }
  let mut headers = response.headers
    .set("ratelimit-limit", limit.to_string())
    .set("ratelimit-remaining", clamped_remaining.to_string())
  match duration_ceil_seconds(reset) {
    None =>
      // Remove a previous rule's reset time; preserve the app's or custom response's Retry-After.
      headers = headers.remove("ratelimit-reset")
    Some(secs) => {
      let s = secs.to_string()
      headers = headers.set("ratelimit-reset", s)
      if exceeded {
        headers = headers.set("retry-after", s)
      }
    }
  }
  { ..response, headers, }
}

///|
/// Middleware that consumes tokens from `limiter` before running the HTTP app
/// (Effect `HttpMiddleware.rateLimit` parity).
///
/// Requests over quota receive an empty `429 Too Many Requests` response (or
/// `exceeded_response(err, request)` when supplied). Both allowed and rejected
/// responses include `RateLimit-Limit`, `RateLimit-Remaining`, and
/// `RateLimit-Reset` (in ceiling seconds); rejected responses also include
/// `Retry-After`. When several `rate_limit` middlewares compose, the rule with
/// the lowest remaining count supplies the quota headers.
pub fn[D : @Concurrent.ToDuration] HttpMiddleware::rate_limit(
  limiter~ : @Resilience.RateLimiterMemoryStore,
  limit~ : Int32,
  window~ : D,
  key~ : (HttpServerRequest) -> String,
  algorithm~ : @Resilience.RateLimitAlgorithm = FixedWindow,
  tokens~ : Int32 = 1,
  exceeded_response? : (@Resilience.RateLimitExceededError, HttpServerRequest) -> HttpServerResponse,
) -> HttpMiddleware {
  let window_dur = window.to_duration()
  HttpMiddleware::make(app => {
    async fn(request) {
      let k = key(request)
      match
        limiter.consume(
          key=k,
          limit~,
          window=window_dur,
          tokens~,
          algorithm~,
          on_exceeded=Fail,
        ) {
        Err(exceeded) => {
          let base = match exceeded_response {
            Some(build) => build(exceeded, request)
            None => HttpServerResponse::empty(status=429)
          }
          Success(
            apply_rate_limit_headers(
              base,
              exceeded.limit,
              0,
              exceeded.retry_after,
              true,
            ),
          )
        }
        Ok(result) =>
          match run_app(app, request) {
            Success(resp) =>
              Success(
                apply_rate_limit_headers(
                  resp,
                  result.limit,
                  result.remaining,
                  result.reset_after,
                  false,
                ),
              )
            other => other
          }
      }
    }
  })
}
