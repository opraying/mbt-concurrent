// Effect 4.2.0 additions: W3C baggage, rate-limit middleware, retryAfterAtMost.

///|
async test "HttpMiddleware::baggage installs the baggage header on the request" {
  let seen : Ref[Map[String, @Http.BaggageEntry]] = Ref(Map([]))
  let app = @Http.HttpMiddleware::baggage().apply(fn(request) {
    seen.val = request.baggage()
    Success(@Http.HttpServerResponse::text("ok"))
  })
  let request = @Http.HttpServerRequest::make(
    Get,
    "/",
    headers=@Http.Headers::from_input([("baggage", "tenant=acme%20corp;ttl=30")]),
  )
  guard app(request) is Success(_) else { fail("expected success") }
  assert_eq(
    seen.val.get("tenant"),
    Some(@Http.BaggageEntry::new("acme corp", properties="ttl=30")),
  )
  // Without the header the current baggage is kept
  let preset = @Http.HttpServerRequest::make(Get, "/").with_baggage(
    Map::from_array([("k", @Http.BaggageEntry::new("v"))]),
  )
  guard app(preset) is Success(_) else { fail("expected success") }
  assert_eq(seen.val.get("k"), Some(@Http.BaggageEntry::new("v")))
  // Without the middleware, baggage is empty (opt-in)
  let plain = @Http.HttpServerRequest::make(
    Get,
    "/",
    headers=@Http.Headers::from_input([("baggage", "a=1")]),
  )
  assert_true(plain.baggage().is_empty())
}

///|
async test "HttpClient::with_baggage forwards baggage unless a header is set" {
  let sent : Array[String?] = []
  let base = @Http.HttpClient::make(fn(request, _scope) {
    sent.push(request.headers.get("baggage"))
    Success(@Http.HttpClientResponse::make(request, 200))
  })
  let baggage = Map::from_array([
    ("tenant", @Http.BaggageEntry::new("acme corp")),
    ("ttl", @Http.BaggageEntry::new("30", properties="p=1")),
  ])
  let client = base.with_baggage(baggage)
  guard client.get("http://svc.internal/a") is Success(_) else { fail("get") }
  guard client.execute(
      @Http.HttpClientRequest::get(
        "http://svc.internal/b",
        headers=@Http.Headers::from_input([("baggage", "own=1")]),
      ),
    )
    is Success(_) else {
    fail("execute")
  }
  guard base.with_baggage(Map([])).get("http://svc.internal/c") is Success(_) else {
    fail("empty")
  }
  assert_eq(sent, [Some("tenant=acme%20corp,ttl=30;p=1"), Some("own=1"), None])
}

///|
async test "HttpClient::follow_redirects drops baggage on a cross-origin redirect" {
  let sent : Array[(String, String?)] = []
  let client = @Http.HttpClient::make(fn(request, _scope) {
    let url = request.url_string()
    sent.push((url, request.headers.get("baggage")))
    if url == "http://a.test/start" {
      Success(
        @Http.HttpClientResponse::make(
          request,
          302,
          headers=@Http.Headers::from_input([("location", "http://a.test/same")]),
        ),
      )
    } else if url == "http://a.test/same" {
      Success(
        @Http.HttpClientResponse::make(
          request,
          302,
          headers=@Http.Headers::from_input([
            ("location", "http://b.test/other"),
          ]),
        ),
      )
    } else {
      Success(@Http.HttpClientResponse::make(request, 200))
    }
  }).follow_redirects()
  let request = @Http.HttpClientRequest::get(
    "http://a.test/start",
    headers=@Http.Headers::from_input([("baggage", "k=v")]),
  )
  guard client.execute(request) is Success(_) else { fail("execute") }
  assert_eq(sent, [
    ("http://a.test/start", Some("k=v")),
    ("http://a.test/same", Some("k=v")),
    ("http://b.test/other", None),
  ])
}

///|
async test "HttpMiddleware::rate_limit sets quota headers and rejects over quota" {
  let clock = @Concurrent.Clock::fake(start_ms=1_000_000L)
  let store = @Resilience.RateLimiter::make_memory_store(clock~)
  let calls = Ref(0)
  let app = @Http.HttpMiddleware::rate_limit(
    store,
    limit=2,
    window=@Concurrent.Duration::seconds(60L),
    key=request => "login:" + request.remote_address.unwrap_or("unknown"),
  ).apply(fn(_request) {
    calls.val += 1
    Success(@Http.HttpServerResponse::text("ok"))
  })
  let request = @Http.HttpServerRequest::make(
    Get,
    "/login",
    remote_address="1.2.3.4",
  )
  let statuses : Array[(Int32, String?, String?, String?, String?)] = []
  for _ in 0..<3 {
    guard app(request) is Success(response) else { fail("expected success") }
    statuses.push(
      (
        response.status,
        response.headers.get("ratelimit-limit"),
        response.headers.get("ratelimit-remaining"),
        response.headers.get("ratelimit-reset"),
        response.headers.get("retry-after"),
      ),
    )
  }
  assert_eq(calls.val, 2)
  assert_eq(statuses, [
    // the fixed window opens on the first request and resets after 60 s
    (200, Some("2"), Some("1"), Some("60"), None),
    (200, Some("2"), Some("0"), Some("60"), None),
    (429, Some("2"), Some("0"), Some("60"), Some("60")),
  ])
  // Another key has its own counter; a custom exceeded response is decorated too
  let custom = @Http.HttpMiddleware::rate_limit(
    store,
    limit=1,
    window=@Concurrent.Duration::seconds(10L),
    key=_ => "custom",
    exceeded_response=(exceeded, _) => {
      @Http.HttpServerResponse::text(
        "slow down after \{exceeded.limit}",
        status=429,
      )
    },
  ).apply(fn(_request) { Success(@Http.HttpServerResponse::text("ok")) })
  guard custom(request) is Success(first) else { fail("first") }
  assert_eq(first.status, 200)
  clock.advance_ms(2500L)
  guard custom(request) is Success(second) else { fail("second") }
  assert_eq(second.status, 429)
  assert_eq(second.headers.get("retry-after"), Some("8"))
  assert_eq(second.headers.get("ratelimit-reset"), Some("8"))
}

///|
test "HttpClient::retry_after_at_most compares the requested delay with max" {
  let predicate : (@Http.HttpClientError, Int32, @Schedule.StepMetadata) -> Bool = @Http.HttpClient::retry_after_at_most(
    @Concurrent.Duration::seconds(30L),
  )
  let meta : @Schedule.StepMetadata = {
    attempt: 1,
    elapsed_ms: 0L,
    previous_delay_ms: 0L,
    start_ms: 0L,
    now_ms: 784111777000L,
    elapsed_since_previous_ms: 0L,
    delay_ms: 0L,
  }
  let err = (retry_after : String?) => {
    let headers = match retry_after {
      Some(v) => @Http.Headers::from_input([("retry-after", v)])
      None => @Http.Headers::empty()
    }
    @Http.HttpClientError::StatusCodeError(
      method_=Get,
      url="http://a.test/",
      status=503,
      headers~,
      description="transient response",
    )
  }
  assert_true(predicate(err(Some("30")), 0, meta))
  assert_false(predicate(err(Some("31")), 0, meta))
  assert_true(predicate(err(None), 0, meta))
  assert_true(predicate(err(Some("soon")), 0, meta))
  // HTTP dates are compared with the schedule's now: 08:49:37 + 60 s
  assert_false(predicate(err(Some("Sun, 06 Nov 1994 08:50:37 GMT")), 0, meta))
  assert_true(predicate(err(Some("Sun, 06 Nov 1994 08:49:50 GMT")), 0, meta))
  let transport = @Http.HttpClientError::TransportError(
    method_=Get,
    url="http://a.test/",
    description="reset",
  )
  assert_true(predicate(transport, 0, meta))
}

///|
async test "HttpMiddleware::rate_limit decorates a response rendered from a failure" {
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let store = @Resilience.RateLimiter::make_memory_store(clock~)
  let router = @Http.HttpRouter::empty()
    .get("/boom", _ => {
      Failure(@Http.HttpServerError::RouteNotFound(method_=Get, url="/boom"))
    })
    .use_middleware(
      @Http.HttpMiddleware::rate_limit(
        store,
        limit=2,
        window=@Concurrent.Duration::seconds(60L),
        key=_ => "boom",
      ),
    )
  let client = router.to_client()
  guard client.get("http://localhost/boom") is Success(first) else {
    fail("first")
  }
  clock.advance_ms(10_000L)
  guard client.get("http://localhost/boom") is Success(second) else {
    fail("second")
  }
  assert_eq(
    (
      first.status,
      first.headers.get("ratelimit-remaining"),
      first.headers.get("ratelimit-reset"),
    ),
    (404, Some("1"), Some("60")),
  )
  assert_eq(
    (
      second.status,
      second.headers.get("ratelimit-remaining"),
      second.headers.get("ratelimit-reset"),
    ),
    (404, Some("0"), Some("50")),
  )
}

///|
async test "pre-response handlers run once on middleware and failure responses" {
  let calls = Ref(0)
  let short_circuit = @Http.HttpMiddleware::make(_app => {
    fn(request) {
      request.append_pre_response_handler(fn(_, response) {
        calls.val += 1
        Success(response.set_header("x-pre", "yes"))
      })
      Success(@Http.HttpServerResponse::text("from middleware", status=418))
    }
  })
  let app = short_circuit.apply(_ => {
    Success(@Http.HttpServerResponse::text("app"))
  })
  let request = @Http.HttpServerRequest::make(Get, "/")
  let sent : Ref[@Http.HttpServerResponse?] = Ref(None)
  let out = @Http.HttpEffect::to_handled(app, request, (_, response) => {
    sent.val = Some(response)
    Success(response)
  })
  guard out is Success(_) else { fail("to_handled") }
  guard sent.val is Some(response) else { fail("not sent") }
  assert_eq(
    (response.status, response.headers.get("x-pre")),
    (418, Some("yes")),
  )
  // the handlers were consumed: running them again is a no-op
  guard request.run_pre_response_handlers(response) is Success(_) else {
    fail("rerun")
  }
  assert_eq(calls.val, 1)
}

///|
test "HttpClientRequest::url_template survives a base URL and drops on a rewrite" {
  let request = @Http.HttpClientRequest::make(
    Get,
    "http://api.test/v1/users/7?x=1",
  ).with_url_template("/users/:id", path="/users/7")
  assert_eq(request.url_template(), Some("/users/:id"))
  let rewritten = request.modify(url="http://api.test/v1/users/7/extra")
  assert_eq(rewritten.url_template(), None)
  assert_eq(request.without_url_template().url_template(), None)
}

///|
async test "HttpClient::with_tracer_propagation names the span after the url template" {
  let tracer = @Observe.Tracer::new()
  let base = @Http.HttpClient::make((req, _scope) => {
    Success(@Http.HttpClientResponse::make(req, 200))
  })
  let client = base.with_tracer_propagation(tracer)
  ignore(
    client.execute(
      @Http.HttpClientRequest::make(Get, "http://api.test/users/7").with_url_template(
        "/users/:id",
        path="/users/7",
      ),
    ),
  )
  ignore(client.get("http://api.test/plain"))
  let named = base.with_tracer_propagation(tracer, span_name=(r, _) => {
    "custom \{r.http_method}"
  })
  ignore(named.get("http://api.test/plain"))
  let spans = tracer.completed_spans()
  assert_eq(spans.map(s => s.name), ["GET /users/:id", "GET", "custom GET"])
  let template_of = (i : Int32) => {
    spans[i].attributes
    .iter()
    .find_first(a => a.0 == "url.template")
    .map(a => a.1)
  }
  assert_eq(template_of(0), Some("/users/:id"))
  assert_eq(template_of(1), None)
}
