/// - **Overlay**: higher-order — Middleware-composable HTTP client with retry, timeout, redirects, cookies, and tracing.

///|
/// An HTTP client as a value (Effect HttpClient): a function from request to
/// response that is extended by wrapping it with transformers such as
/// map_request, filter_status_ok, retry or follow_redirects.
///
/// Response lifetime: without a scope the response body is fully buffered
/// before execute returns and the connection is already released. With a
/// scope the body is streamed and the connection is released once the body
/// was read to the end, or when the scope closes.
pub struct HttpClient {
  priv preprocess : async (HttpClientRequest) -> @Concurrent.Outcome[
    HttpClientRequest,
    HttpClientError,
  ] noraise
  priv postprocess : async (HttpClientRequest, @Async.AsyncScope?) -> @Concurrent.Outcome[
    HttpClientResponse,
    HttpClientError,
  ] noraise
}

///|
/// Result of an HTTP client call.
pub type HttpClientOutcome = @Concurrent.Outcome[
  HttpClientResponse,
  HttpClientError,
]

///|
/// Build a client from a transport function. f receives the request and the
/// optional scope the response is bound to; errors raised by f become
/// defects and cancellation becomes an Interrupted outcome.
pub fn HttpClient::make(
  f : async (HttpClientRequest, @Async.AsyncScope?) -> HttpClientOutcome,
) -> HttpClient {
  {
    preprocess: request => Success(request),
    postprocess: (request, scope) => {
      guarded("HttpClient::execute", () => f(request, scope))
    },
  }
}

///|
/// Send a request. See HttpClient for the meaning of scope.
pub async fn HttpClient::execute(
  self : HttpClient,
  request : HttpClientRequest,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  match (self.preprocess)(request) {
    Success(request) => (self.postprocess)(request, scope)
    other => other.flat_map(_r => Interrupted(UserRequested("unreachable")))
  }
}

///|
/// Send a GET request.
pub async fn HttpClient::get(
  self : HttpClient,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  accept? : String,
  accept_json~ : Bool = false,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  self.execute(
    HttpClientRequest::get(url, headers?, url_params?, accept?, accept_json~),
    scope?,
  )
}

///|
/// Send a HEAD request.
pub async fn HttpClient::head(
  self : HttpClient,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  self.execute(HttpClientRequest::head(url, headers?, url_params?), scope?)
}

///|
/// Send an OPTIONS request.
pub async fn HttpClient::options(
  self : HttpClient,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  self.execute(HttpClientRequest::options(url, headers?, url_params?), scope?)
}

///|
/// Send a POST request.
pub async fn HttpClient::post(
  self : HttpClient,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  self.execute(
    HttpClientRequest::post(
      url,
      headers?,
      url_params?,
      body?,
      accept?,
      accept_json~,
    ),
    scope?,
  )
}

///|
/// Send a PUT request.
pub async fn HttpClient::put(
  self : HttpClient,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  self.execute(
    HttpClientRequest::put(
      url,
      headers?,
      url_params?,
      body?,
      accept?,
      accept_json~,
    ),
    scope?,
  )
}

///|
/// Send a PATCH request.
pub async fn HttpClient::patch(
  self : HttpClient,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  self.execute(
    HttpClientRequest::patch(
      url,
      headers?,
      url_params?,
      body?,
      accept?,
      accept_json~,
    ),
    scope?,
  )
}

///|
/// Send a DELETE request.
#alias(delete)
pub async fn HttpClient::del(
  self : HttpClient,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  self.execute(
    HttpClientRequest::del(
      url,
      headers?,
      url_params?,
      body?,
      accept?,
      accept_json~,
    ),
    scope?,
  )
}

///|
/// Send a QUERY request.
pub async fn HttpClient::query(
  self : HttpClient,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
  scope? : @Async.AsyncScope,
) -> HttpClientOutcome noraise {
  self.execute(
    HttpClientRequest::query(
      url,
      headers?,
      url_params?,
      body?,
      accept?,
      accept_json~,
    ),
    scope?,
  )
}

///|
/// Wrap the exchange: f receives the (already preprocessed) request and a
/// function that performs it, and decides what to return. This is the
/// primitive most other transformers are built from.
pub fn HttpClient::transform(
  self : HttpClient,
  f : async (
    HttpClientRequest,
    async (HttpClientRequest) -> HttpClientOutcome noraise,
  ) -> HttpClientOutcome,
) -> HttpClient {
  let inner = self.postprocess
  {
    preprocess: self.preprocess,
    postprocess: (request, scope) => {
      guarded("HttpClient::transform", () => f(request, r => inner(r, scope)))
    },
  }
}

///|
/// Post-process the outcome of every exchange.
pub fn HttpClient::transform_response(
  self : HttpClient,
  f : async (HttpClientOutcome) -> HttpClientOutcome,
) -> HttpClient {
  self.transform((request, next) => f(next(request)))
}

///|
/// Rewrite every request. Runs after the request mappings added before it.
pub fn HttpClient::map_request(
  self : HttpClient,
  f : (HttpClientRequest) -> HttpClientRequest,
) -> HttpClient {
  let pre = self.preprocess
  { preprocess: request => pre(request).map(f), postprocess: self.postprocess, }
}

///|
/// Rewrite every request with an async, fallible function. Runs after the
/// request mappings added before it.
#alias(map_request_effect)
pub fn HttpClient::map_request_async(
  self : HttpClient,
  f : async (HttpClientRequest) -> @Concurrent.Outcome[
    HttpClientRequest,
    HttpClientError,
  ],
) -> HttpClient {
  let pre = self.preprocess
  {
    preprocess: request => {
      match pre(request) {
        Success(r) => guarded("HttpClient::map_request_async", () => f(r))
        other => other
      }
    },
    postprocess: self.postprocess,
  }
}

///|
/// Rewrite every request before the request mappings added earlier see it.
pub fn HttpClient::map_request_input(
  self : HttpClient,
  f : (HttpClientRequest) -> HttpClientRequest,
) -> HttpClient {
  let pre = self.preprocess
  { preprocess: request => pre(f(request)), postprocess: self.postprocess, }
}

///|
/// Async, fallible variant of map_request_input.
#alias(map_request_input_effect)
pub fn HttpClient::map_request_input_async(
  self : HttpClient,
  f : async (HttpClientRequest) -> @Concurrent.Outcome[
    HttpClientRequest,
    HttpClientError,
  ],
) -> HttpClient {
  let pre = self.preprocess
  {
    preprocess: request => {
      match guarded("HttpClient::map_request_input_async", () => f(request)) {
        Success(r) => pre(r)
        other => other
      }
    },
    postprocess: self.postprocess,
  }
}

///|
/// Observe every request after preprocessing, just before it is sent.
pub fn HttpClient::tap_request(
  self : HttpClient,
  f : async (HttpClientRequest) -> Unit,
) -> HttpClient {
  self.transform((request, next) => {
    f(request)
    next(request)
  })
}

///|
/// Observe every successful response.
pub fn HttpClient::tap(
  self : HttpClient,
  f : async (HttpClientResponse) -> Unit,
) -> HttpClient {
  self.transform_response(out => {
    if out is Success(response) {
      f(response)
    }
    out
  })
}

///|
/// Observe every typed failure.
pub fn HttpClient::tap_error(
  self : HttpClient,
  f : async (HttpClientError) -> Unit,
) -> HttpClient {
  self.transform_response(out => {
    if out.primary_error() is Some(err) {
      f(err)
    }
    out
  })
}

///|
/// Recover from typed failures.
#alias(catch_)
pub fn HttpClient::catch_all(
  self : HttpClient,
  f : async (HttpClientError) -> HttpClientOutcome,
) -> HttpClient {
  self.transform_response(out => {
    match out.primary_error() {
      Some(err) => f(err)
      None => out
    }
  })
}

///|
/// Keep responses accepted by predicate; replace the others by or_else.
pub fn HttpClient::filter_or_else(
  self : HttpClient,
  predicate : (HttpClientResponse) -> Bool,
  or_else : async (HttpClientResponse) -> HttpClientOutcome,
) -> HttpClient {
  self.transform_response(out => {
    match out {
      Success(response) =>
        if predicate(response) {
          out
        } else {
          or_else(response)
        }
      _ => out
    }
  })
}

///|
/// Keep responses accepted by predicate; fail with or_fail_with for the others.
pub fn HttpClient::filter_or_fail(
  self : HttpClient,
  predicate : (HttpClientResponse) -> Bool,
  or_fail_with : (HttpClientResponse) -> HttpClientError,
) -> HttpClient {
  self.filter_or_else(predicate, response => Failure(or_fail_with(response)))
}

///|
/// Fail with StatusCodeError unless f accepts the response status.
pub fn HttpClient::filter_status(
  self : HttpClient,
  f : (Int32) -> Bool,
) -> HttpClient {
  self.transform_response(out => {
    match out {
      Success(response) =>
        try response.filter_status(f) catch {
          err => Failure(err)
        } noraise {
          ok => Success(ok)
        }
      _ => out
    }
  })
}

///|
/// Fail with StatusCodeError unless the response status is 2xx.
pub fn HttpClient::filter_status_ok(self : HttpClient) -> HttpClient {
  self.transform_response(out => {
    match out {
      Success(response) =>
        try response.filter_status_ok() catch {
          err => Failure(err)
        } noraise {
          ok => Success(ok)
        }
      _ => out
    }
  })
}

///|
/// Whether a response status usually goes away on retry: 408, 429, 500, 502,
/// 503 or 504.
pub fn HttpClient::is_transient_status(status : Int32) -> Bool {
  status == 408 ||
  status == 429 ||
  status == 500 ||
  status == 502 ||
  status == 503 ||
  status == 504
}

///|
/// Whether a response has a transient status (see is_transient_status).
pub fn HttpClient::is_transient_response(response : HttpClientResponse) -> Bool {
  HttpClient::is_transient_status(response.status)
}

///|
/// Whether an error is worth retrying: transport errors (including timeouts)
/// and StatusCodeError with a transient status.
pub fn HttpClient::is_transient_error(err : HttpClientError) -> Bool {
  match err {
    TransportError(..) => true
    StatusCodeError(status~, ..) => HttpClient::is_transient_status(status)
    _ => false
  }
}

///|
/// Retry failed exchanges according to schedule (see @Schedule.retry). The
/// schedule input is the HttpClientError of the failed attempt.
pub fn[Out] HttpClient::retry(
  self : HttpClient,
  schedule : @Schedule.StepSchedule[Out, HttpClientError],
  clock? : @Async.AsyncClock,
) -> HttpClient {
  self.transform((request, next) => {
    @Schedule.retry(schedule, () => next(request), clock?)
  })
}

///|
/// What retry_transient reacts to.
#derive(Eq, @debug.Debug)
pub(all) enum RetryOn {
  /// Only transient errors (transport errors, transient StatusCodeError).
  ErrorsOnly
  /// Only successful exchanges whose response status is transient.
  ResponseOnly
  /// Both (default).
  ErrorsAndResponses
}

///|
fn retry_after_ms(err : HttpClientError, now_ms : Int64) -> Int64 {
  guard err is StatusCodeError(headers~, ..) else { return 0L }
  guard headers.get("retry-after") is Some(value) else { return 0L }
  let parsed = Headers::parse_retry_after(value) catch { _ => return 0L }
  Headers::retry_after_delay(parsed, now_ms).to_millis().unwrap_or(0L)
}

///|
/// Retry transient failures: transport errors, timeouts and responses with
/// status 408, 429, 500, 502, 503 or 504 (see RetryOn). while_ adds further
/// errors to retry. A Retry-After response header raises the delay computed
/// by schedule to at least the requested wait. times caps the number of
/// retries on top of schedule (use StepSchedule::forever() to retry
/// immediately, times only).
///
/// When the retries are exhausted on a transient response, that response is
/// returned as a success, exactly as it would be without this transformer.
///
/// Only idempotent requests (see `HttpMethod::is_idempotent`) are retried: a
/// POST or PATCH that failed part-way may already have taken effect, so
/// sending it again could duplicate it. Pass `retry_non_idempotent=true` when
/// the server deduplicates (e.g. idempotency keys). This is stricter than
/// Effect's `retryTransient`, which retries every method.
pub fn[Out] HttpClient::retry_transient(
  self : HttpClient,
  schedule : @Schedule.StepSchedule[Out, HttpClientError],
  times? : Int32,
  retry_on~ : RetryOn = ErrorsAndResponses,
  while_? : (HttpClientError) -> Bool,
  retry_non_idempotent~ : Bool = false,
  clock? : @Async.AsyncClock,
) -> HttpClient {
  let policy : @Schedule.StepSchedule[Out, HttpClientError] = @Schedule.StepSchedule::from_step(() => {
      let driver = schedule.to_driver()
      let mut attempts = 0
      (now, err) => {
        attempts = attempts + 1
        match driver.step(now, err) {
          Continue(out, delay) =>
            if times is Some(max) && attempts > max {
              Done(out)
            } else {
              let wait = retry_after_ms(err, now)
              Continue(out, if wait > delay { wait } else { delay })
            }
          done => done
        }
      }
    },
  )
  self.transform((request, next) => {
    if !retry_non_idempotent && !request.http_method.is_idempotent() {
      return next(request)
    }
    // last transient response, kept so it can be handed back when retries end
    let last : Ref[HttpClientResponse?] = { val: None, }
    let retryable = (err : HttpClientError) => {
      if last.val is Some(_) {
        return true
      }
      if retry_on is ResponseOnly {
        return false
      }
      HttpClient::is_transient_error(err) ||
      (match while_ {
        Some(p) => p(err)
        None => false
      })
    }
    let attempt : async () -> HttpClientOutcome = () => {
      last.val = None
      match next(request) {
        Success(response) =>
          if !(retry_on is ErrorsOnly) &&
            HttpClient::is_transient_response(response) {
            last.val = Some(response)
            Failure(
              StatusCodeError(
                method_=request.http_method,
                url=request.url_string(),
                status=response.status,
                headers=response.headers,
                description="transient response",
              ),
            )
          } else {
            Success(response)
          }
        other => other
      }
    }
    let out = @Schedule.retry_while(policy, retryable, attempt, clock?)
    match (out, last.val) {
      (Failure(_), Some(response))
      | (FailureWithCleanup(_, _), Some(response)) => Success(response)
      _ => out
    }
  })
}

///|
/// Fail with a TransportError when an exchange takes longer than duration.
/// The pending exchange is cancelled.
pub fn[D : @Concurrent.ToDuration] HttpClient::timeout(
  self : HttpClient,
  duration : D,
  clock? : @Async.AsyncClock,
) -> HttpClient {
  let d = duration.to_duration()
  self.transform((request, next) => {
    // Both sides "succeed" with a tag so the race settles on whichever ends
    // first: `race` keeps waiting after a failure, so racing the bare
    // exchange would hold an immediate failure until the timer fired.
    let raced : @Concurrent.Outcome[HttpClientOutcome?, HttpClientError] = @Async.race(
      () => Success(Some(next(request))),
      () => {
        let clock = clock.unwrap_or(@Async.AsyncClock::live())
        if clock.sleep(d) {
          Success(None)
        } else {
          Interrupted(UserRequested("HttpClient::timeout cancelled"))
        }
      },
    )
    match raced {
      Success(Some(out)) => out
      Success(None) =>
        Failure(
          TransportError(
            method_=request.http_method,
            url=request.url_string(),
            description="timed out after \{d.format()}",
          ),
        )
      other => other.flat_map(_r => Interrupted(UserRequested("unreachable")))
    }
  })
}

///|
/// Follow 301, 302, 303, 307 and 308 responses that carry a Location header,
/// at most max_redirects times (default 10). POST becomes GET on 301/302,
/// every method but GET/HEAD becomes GET on 303 (the body is dropped);
/// the authorization, proxy-authorization, cookie and baggage headers are
/// removed when the redirect changes origin. A
/// redirect that would have to resend a streamed body (307/308) is not
/// followed, because the stream was consumed by the first attempt: the 3xx
/// response is returned instead (as fetch does).
pub fn HttpClient::follow_redirects(
  self : HttpClient,
  max_redirects~ : Int32 = 10,
) -> HttpClient {
  self.transform((request, next) => {
    let mut current = request
    let mut redirects = 0
    while true {
      let out = next(current)
      guard out is Success(response) else { return out }
      if !HttpStatus::is_redirect(response.status) || redirects >= max_redirects {
        return out
      }
      guard response.headers.get("location") is Some(location) else {
        return out
      }
      let base : Url? = try current.to_url() catch {
        _ => None
      } noraise {
        u => Some(u)
      }
      let target = Url::from_string(location, base?) catch { _ => return out }
      let mut next_request = current
      if (
          (response.status == 301 || response.status == 302) &&
          current.http_method is Post
        ) ||
        (response.status == 303 && !(current.http_method is (Get | Head))) {
        next_request = next_request
          .set_method(Get)
          .set_body(Empty)
          .remove_header("content-encoding")
          .remove_header("content-language")
          .remove_header("content-location")
      }
      if next_request.body is StreamBody(_, ..) {
        return out
      }
      if base is Some(b) && b.origin() != target.origin() {
        next_request = next_request
          .remove_header("authorization")
          .remove_header("proxy-authorization")
          .remove_header("cookie")
          .remove_header("baggage")
      }
      current = {
        ..next_request.without_url_template(),
        url: Url::to_string(target),
        url_params: UrlParams::empty(),
        hash: None,
      }
      redirects = redirects + 1
    }
    Interrupted(UserRequested("unreachable"))
  })
}

///|
/// Keep a cookie jar in a Ref: cookies of the jar are sent with every request
/// (merged with an existing Cookie header) and cookies set by responses are
/// stored back. The jar is not scoped by domain or path.
#alias(with_cookies)
pub fn HttpClient::with_cookies_ref(
  self : HttpClient,
  jar : @State.Ref[Cookies],
) -> HttpClient {
  self.transform((request, next) => {
    let cookies = jar.get()
    let request = if cookies.is_empty() {
      request
    } else {
      let header = match request.headers.get("cookie") {
        Some(existing) => "\{existing}; \{cookies.to_cookie_header()}"
        None => cookies.to_cookie_header()
      }
      request.set_header("cookie", header)
    }
    let out = next(request)
    if out is Success(response) && !response.cookies.is_empty() {
      jar.update(current => current.merge(response.cookies))
    }
    out
  })
}

///|
/// Bind every response to scope: bodies are streamed and connections are
/// released when scope closes, unless a call passes its own scope.
pub fn HttpClient::with_scope(
  self : HttpClient,
  scope : @Async.AsyncScope,
) -> HttpClient {
  let inner = self.postprocess
  {
    preprocess: self.preprocess,
    postprocess: (request, own) => {
      inner(
        request,
        match own {
          Some(s) => Some(s)
          None => Some(scope)
        },
      )
    },
  }
}

///|
/// Record a Client span per exchange on tracer and propagate it to the server
/// through W3C traceparent and b3 request headers. The span is named by
/// `span_name(request, template)`, by default `"GET /users/:id"` for an
/// endpoint request with a `url_template` and `"GET"` otherwise (Effect
/// `HttpClient.SpanNameGenerator`). It carries http.request.method,
/// url.template (when there is one), url.full (redacted) and
/// http.response.status_code, and ends as Failed for 4xx/5xx responses and
/// for failed exchanges.
#alias(with_tracer)
pub fn HttpClient::with_tracer_propagation(
  self : HttpClient,
  tracer : @Observe.Tracer,
  parent? : @Observe.Span,
  span_name? : (HttpClientRequest, String?) -> String,
) -> HttpClient {
  self.transform((request, next) => {
    let template = request.url_template()
    let name = match span_name {
      Some(f) => f(request, template)
      None =>
        match template {
          Some(t) => "\{request.http_method} \{t}"
          None => request.http_method.to_string()
        }
    }
    let attributes = [
      ("http.request.method", HttpMethod::to_string(request.http_method)),
    ]
    if template is Some(t) {
      attributes.push(("url.template", t))
    }
    attributes.push(("url.full", UrlParams::redact_url(request.url_string())))
    let span = tracer.start_span(name, parent?, kind=Client, attributes~)
    let propagation = HttpTraceContext::from_span(span).to_headers(
      parent_span_id?=span.parent_span_id(),
    )
    let out = next({ ..request, headers: request.headers.merge(propagation), })
    match out {
      Success(response) => {
        span.set_attribute(
          "http.response.status_code",
          response.status.to_string(),
        )
        if response.status >= 400 {
          span.set_attribute("error.type", response.status.to_string())
          span.end(status=Failed("HTTP \{response.status}"))
        } else {
          span.end(status=Succeeded)
        }
      }
      other => span.end(status=other.exit_status_with(e => e.message()))
    }
    out
  })
}

///|
let http_client_tag : @Layer.ServiceTag[HttpClient] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/HttpClient",
)

///|
/// Service tag under which an HttpClient is registered in a @Layer.Context.
pub fn HttpClient::tag() -> @Layer.ServiceTag[HttpClient] {
  http_client_tag
}

///|
/// Layer that provides client under HttpClient::tag().
pub fn[E] HttpClient::layer(client : HttpClient) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(http_client_tag, client)
}

///|
/// Layer that builds an `HttpClient` from the current `@Layer.Context`
/// (Effect HttpClient.layerMergedContext).
pub fn[E] HttpClient::layer_merged_context(
  make_client : async (@Layer.Context) -> @Concurrent.Outcome[HttpClient, E],
) -> @Layer.Layer[E] {
  @Layer.Layer::from_async(http_client_tag, make_client)
}

///|
/// Recover from typed failures matching `predicate` (MoonBit analogue of
/// Effect HttpClient.catchTag / catchTags).
pub fn HttpClient::catch_reason(
  self : HttpClient,
  predicate : (HttpClientError) -> Bool,
  handler : async (HttpClientError) -> HttpClientOutcome,
) -> HttpClient {
  self.transform_response(out => {
    match out.primary_error() {
      Some(err) if predicate(err) => handler(err)
      _ => out
    }
  })
}

///|
fn cb_status_outcome(status : Int32) -> Int32 {
  // 0 = ignored, 1 = success, 2 = failure
  if status == 429 {
    0
  } else if status == 408 ||
    status == 500 ||
    status == 502 ||
    status == 503 ||
    status == 504 {
    2
  } else {
    1
  }
}

///|
fn retry_after_from_headers(headers : Headers, now_ms : Int64) -> Int64? {
  guard headers.get("retry-after") is Some(raw) else { return None }
  let parsed = Headers::parse_retry_after(raw) catch { _ => return None }
  Headers::retry_after_delay(parsed, now_ms).to_millis()
}

///|
/// Default circuit breaker outcome classifier for HTTP client exchanges
/// (Effect HttpClient.circuitBreakerClassifier):
/// - Failure: status 408/500/502/503/504 (returned or in `StatusCodeError`) and
///   `TransportError`, preserving any `Retry-After` hint.
/// - Ignored: status 429 (left to rate limiters), `EncodeError`,
///   `InvalidUrlError`, `DecodeError`, `EmptyBodyError`, defects, and interrupts.
/// - Success: all other responses (including other 4xx statuses).
pub fn HttpClient::circuit_breaker_classifier(
  outcome : HttpClientOutcome,
  now_ms~ : Int64 = 0L,
) -> @Resilience.BreakerOutcome {
  match outcome {
    Success(response) =>
      match cb_status_outcome(response.status) {
        2 =>
          @Resilience.BreakerOutcome::RecordFailure(
            retry_after_ms=retry_after_from_headers(response.headers, now_ms),
          )
        0 => @Resilience.BreakerOutcome::RecordIgnored
        _ => @Resilience.BreakerOutcome::RecordSuccess
      }
    Failure(err) | FailureWithCleanup(err, _) =>
      match err {
        TransportError(..) =>
          @Resilience.BreakerOutcome::RecordFailure(retry_after_ms=None)
        StatusCodeError(status~, headers~, ..) =>
          match cb_status_outcome(status) {
            2 =>
              @Resilience.BreakerOutcome::RecordFailure(
                retry_after_ms=retry_after_from_headers(headers, now_ms),
              )
            0 => @Resilience.BreakerOutcome::RecordIgnored
            _ => @Resilience.BreakerOutcome::RecordSuccess
          }
        _ => @Resilience.BreakerOutcome::RecordIgnored
      }
    Defect(_) | Interrupted(_) | InterruptedWithCleanup(_, _) =>
      @Resilience.BreakerOutcome::RecordIgnored
  }
}

///|
/// Protect every HTTP client exchange with a `@Resilience.CircuitBreaker`
/// (Effect HttpClient.withCircuitBreaker). Rejected calls (open or half-open
/// saturated breaker) fail with a `TransportError`.
pub fn HttpClient::with_circuit_breaker(
  self : HttpClient,
  breaker : @Resilience.CircuitBreaker,
  classify? : (HttpClientOutcome, Int64) -> @Resilience.BreakerOutcome,
  clock? : @Concurrent.Clock,
) -> HttpClient {
  let resolved_clock = clock.unwrap_or(@Async.AsyncClock::live().as_clock())
  let classifier = classify.unwrap_or((out, now_ms) => {
    HttpClient::circuit_breaker_classifier(out, now_ms~)
  })
  self.transform((request, next) => {
    let out = breaker.execute(() => next(request), classify=(
      outcome,
      _is_half_open,
    ) => classifier(outcome, resolved_clock.now_ms()))
    match out {
      Success(resp) => Success(resp)
      Failure(Inner(err)) => Failure(err)
      FailureWithCleanup(Inner(err), c) => FailureWithCleanup(err, c)
      Failure(CircuitOpen(retry_ms)) =>
        Failure(
          TransportError(
            method_=request.http_method,
            url=request.url_string(),
            description="circuit breaker open (retry after \{retry_ms}ms)",
          ),
        )
      FailureWithCleanup(CircuitOpen(retry_ms), c) =>
        FailureWithCleanup(
          TransportError(
            method_=request.http_method,
            url=request.url_string(),
            description="circuit breaker open (retry after \{retry_ms}ms)",
          ),
          c,
        )
      Failure(HalfOpenRejected) =>
        Failure(
          TransportError(
            method_=request.http_method,
            url=request.url_string(),
            description="circuit breaker half-open probe limit reached",
          ),
        )
      FailureWithCleanup(HalfOpenRejected, c) =>
        FailureWithCleanup(
          TransportError(
            method_=request.http_method,
            url=request.url_string(),
            description="circuit breaker half-open probe limit reached",
          ),
          c,
        )
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  })
}

///|
/// How `HttpClient::with_rate_limiter` reports a request the limiter refuses
/// (Effect `WithRateLimiter.Options.failsWith`).
#derive(Eq, @debug.Debug)
pub(all) enum RateLimiterFailsWith {
  /// `HttpClientError::RateLimiterError` carrying the limiter's error (the
  /// default, like Effect's `"RateLimiterError"`): `retry_transient` does not
  /// retry it and `circuit_breaker` does not count it.
  RateLimiterError
  /// A `TransportError` whose description carries the limiter's error (Effect
  /// `"HttpClientError"`): an outer `retry_transient` retries it and
  /// `circuit_breaker` counts it as a transport failure.
  HttpClientError
}

///|
/// Throttle outgoing HTTP client requests through a `@Resilience.RateLimiter`
/// (Effect HttpClient.withRateLimiter). In `Delay` mode requests sleep until a
/// permit is available; in `Fail` mode excess requests fail immediately.
/// `fails_with` decides how a refusal is reported: `RateLimiterError` (the
/// default) or a `TransportError` (see `RateLimiterFailsWith`). Optional
/// `max_429_retries` re-routes HTTP 429 responses back through the limiter.
pub fn HttpClient::with_rate_limiter(
  self : HttpClient,
  limiter : @Resilience.RateLimiter,
  permits~ : Int32 = 1,
  on_exceeded~ : @Resilience.RateLimitOnExceeded = Delay,
  max_429_retries~ : Int32 = 0,
  fails_with~ : RateLimiterFailsWith = RateLimiterError,
  async_clock? : @Async.AsyncClock,
) -> HttpClient {
  self.transform((request, next) => {
    let refused = (err : @Resilience.RateLimitExceededError) => {
      match fails_with {
        RateLimiterError =>
          HttpClientError::RateLimiterError(
            method_=request.http_method,
            url=request.url_string(),
            error=err,
          )
        HttpClientError =>
          TransportError(
            method_=request.http_method,
            url=request.url_string(),
            description="rate limit exceeded (retry after \{err.retry_after})",
          )
      }
    }
    let mut attempt = 0
    while true {
      match on_exceeded {
        Fail =>
          match limiter.consume(permits~, on_exceeded=Fail) {
            Ok(_) => ()
            Err(err) => return Failure(refused(err))
          }
        Delay =>
          match limiter.sleep(permits~, async_clock?) {
            Success(_) => ()
            Failure(err) => return Failure(refused(err))
            FailureWithCleanup(err, c) =>
              return FailureWithCleanup(refused(err), c)
            Interrupted(r) => return Interrupted(r)
            InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
            Defect(d) => return Defect(d)
          }
      }
      let out = next(request)
      let is_429 = match out {
        Success(resp) => resp.status == 429
        Failure(StatusCodeError(status=429, ..))
        | FailureWithCleanup(StatusCodeError(status=429, ..), _) => true
        _ => false
      }
      if is_429 && attempt < max_429_retries {
        attempt = attempt + 1
        continue
      }
      return out
    }
    Interrupted(UserRequested("unreachable"))
  })
}

///|
/// Send `baggage` as a W3C `baggage` header on outgoing requests (Effect
/// `HttpClient.withBaggage`, which forwards `HttpTraceContext.CurrentBaggage`).
/// Typically `client.with_baggage(request.baggage())` inside a handler behind
/// `HttpMiddleware::baggage`. A request that already has a `baggage` header
/// keeps it, and no header is added when the encoded baggage is empty.
///
/// Baggage can carry application data: apply this only within your trust
/// boundary. `follow_redirects` strips it on cross-origin redirects.
pub fn HttpClient::with_baggage(
  self : HttpClient,
  baggage : Map[String, BaggageEntry],
) -> HttpClient {
  let header = HttpTraceContext::baggage_to_header(baggage)
  self.map_request(request => {
    if header.is_empty() || request.headers.has("baggage") {
      request
    } else {
      request.set_header("baggage", header)
    }
  })
}

///|
/// A `StepSchedule::while_` predicate that stops retrying when the server asks
/// (with `Retry-After`) to wait longer than `max` (Effect
/// `HttpClient.retryAfterAtMost`): use
/// `schedule.while_(HttpClient::retry_after_at_most(max))` with
/// `retry_transient`.
///
/// The header is read from a `StatusCodeError` (including the transient
/// responses `retry_transient` turns into one). Delays at or below `max`, and
/// errors without a valid header, keep retrying; HTTP dates are compared with
/// the schedule's `now_ms`. `max` bounds the server-requested delay, not the
/// schedule's own delay or the total retry time.
pub fn[D : @Concurrent.ToDuration, Out] HttpClient::retry_after_at_most(
  max : D,
) -> (HttpClientError, Out, @Schedule.StepMetadata) -> Bool {
  let limit = max.to_duration()
  (err, _out, meta) => {
    guard err is StatusCodeError(headers~, ..) &&
      headers.get("retry-after") is Some(value) else {
      return true
    }
    let parsed = Headers::parse_retry_after(value) catch { _ => return true }
    !Headers::retry_after_delay(parsed, meta.now_ms).is_greater_than(limit)
  }
}
