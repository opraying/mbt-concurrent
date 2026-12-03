///|
test "Http 4.2.0: HttpTraceContext baggage_from_header and baggage_to_header W3C parity" {
  let parsed = @Http.HttpTraceContext::baggage_from_header(
    "tenant=acme%20corp;ttl=30, user=ada, bad key=1, noequals, tenant=beta%20inc;k=v",
  )
  assert_eq(
    parsed.get("tenant"),
    Some({ value: "beta inc", properties: Some("k=v"), }),
  )
  assert_eq(parsed.get("user"), Some({ value: "ada", properties: None, }))
  assert_eq(parsed.get("bad key"), None)
  // Invalid percent-escape UTF-8 yields replacement char; stray % preserved
  let lossy = @Http.HttpTraceContext::baggage_from_header("a=100%25%FF%zz")
  assert_true(lossy.get("a").unwrap().value.has_prefix("100%"))
  assert_true(lossy.get("a").unwrap().value.has_suffix("%zz"))
  // Encoding drops invalid properties (comma / control char) and invalid keys
  let bag : @Http.Baggage = Map([
    ("tenant", { value: "acme corp", properties: Some("ttl=30"), }),
    ("safe", { value: "ok", properties: Some("bad,prop"), }),
    ("bad key", { value: "skip", properties: None, }),
  ])
  let encoded = @Http.HttpTraceContext::baggage_to_header(bag)
  let roundtrip = @Http.HttpTraceContext::baggage_from_header(encoded[:])
  assert_eq(
    roundtrip.get("tenant"),
    Some({ value: "acme corp", properties: Some("ttl=30"), }),
  )
  assert_eq(roundtrip.get("safe"), Some({ value: "ok", properties: None, }))
  assert_eq(roundtrip.get("bad key"), None)
}

///|
async test "Http 4.2.0: HttpMiddleware::baggage, HttpClient::with_baggage, and cross-origin redirect strip" {
  let app = @Http.HttpMiddleware::baggage().apply(req => {
    let tenant = match req.baggage().get("tenant") {
      Some(entry) => entry.value
      None => "none"
    }
    Success(@Http.HttpServerResponse::text(tenant))
  })
  let req = @Http.HttpServerRequest::make(
    Get,
    "/",
    headers=@Http.Headers::from_input([("baggage", "tenant=acme%20co")]),
  )
  match app(req) {
    Success(resp) => {
      let body_text = match resp.body {
        BytesBody(b, ..) => @utf8.decode_lossy(b[:])
        _ => ""
      }
      assert_eq(body_text, "acme co")
    }
    _ => fail("expected success")
  }
  // HttpClient::with_baggage forwards baggage and respects existing header
  let seen : Array[String?] = []
  let bag : @Http.Baggage = Map([
    ("tenant", { value: "acme", properties: None, }),
  ])
  let client = @Http.HttpClient::make((r, _scope) => {
    seen.push(r.headers.get("baggage"))
    Success(
      @Http.HttpClientResponse::make(r, 200, body=@Http.HttpBody::text("ok")),
    )
  }).with_baggage(() => bag)
  ignore(client.get("http://svc.internal/a"))
  ignore(
    client.execute(
      @Http.HttpClientRequest::get("http://svc.internal/b").set_header(
        "baggage", "custom=1",
      ),
    ),
  )
  assert_eq(seen, [Some("tenant=acme"), Some("custom=1")])
  // Cross-origin redirect strips baggage header
  let redirect_seen : Array[String?] = []
  let redir_client = @Http.HttpClient::make((r, _scope) => {
      redirect_seen.push(r.headers.get("baggage"))
      if r.url == "http://a.test/start" {
        Success(
          @Http.HttpClientResponse::make(
            r,
            302,
            headers=@Http.Headers::from_input([
              ("location", "http://b.test/end"),
            ]),
          ),
        )
      } else {
        Success(
          @Http.HttpClientResponse::make(
            r,
            200,
            body=@Http.HttpBody::text("done"),
          ),
        )
      }
    })
    .with_baggage(() => bag)
    .follow_redirects()
  ignore(redir_client.get("http://a.test/start"))
  assert_eq(redirect_seen, [Some("tenant=acme"), None])
}

///|
async test "Http 4.2.0: HttpMiddleware::rate_limit enforces quota and emits RateLimit headers" {
  let clock = @Concurrent.TestClock::new(start_ms=10_000L)
  let store = @Resilience.RateLimiter::make_memory_store(clock=clock.as_clock())
  let mw = @Http.HttpMiddleware::rate_limit(
    limiter=store,
    limit=2,
    window=@Concurrent.Duration::seconds(60L),
    key=req => "ip:" + req.remote_address.unwrap_or("unknown"),
  )
  let app = mw.apply(_req => Success(@Http.HttpServerResponse::text("ok")))
  let req = @Http.HttpServerRequest::make(
    Get,
    "/login",
    remote_address="1.2.3.4",
  )
  let r1 = match app(req) {
    Success(r) => r
    _ => fail("expected r1")
  }
  assert_eq(r1.status, 200)
  assert_eq(r1.headers.get("ratelimit-limit"), Some("2"))
  assert_eq(r1.headers.get("ratelimit-remaining"), Some("1"))
  assert_eq(r1.headers.get("retry-after"), None)
  let r2 = match app(req) {
    Success(r) => r
    _ => fail("expected r2")
  }
  assert_eq(r2.status, 200)
  assert_eq(r2.headers.get("ratelimit-remaining"), Some("0"))
  let r3 = match app(req) {
    Success(r) => r
    _ => fail("expected r3")
  }
  assert_eq(r3.status, 429)
  assert_eq(r3.headers.get("ratelimit-limit"), Some("2"))
  assert_eq(r3.headers.get("ratelimit-remaining"), Some("0"))
  assert_true(r3.headers.get("retry-after") is Some(_))
}

///|
async test "Http 4.2.0: HttpClient::retry_after_at_most stops retries on long Retry-After" {
  let harness = @Testing.TestHarness::make(start_ms=1_000L)
  let attempts = Ref(0)
  let client = @Http.HttpClient::make((req, _scope) => {
    attempts.val += 1
    if attempts.val == 1 {
      Success(
        @Http.HttpClientResponse::make(
          req,
          429,
          headers=@Http.Headers::from_input([("retry-after", "5")]),
        ),
      )
    } else {
      Success(
        @Http.HttpClientResponse::make(
          req,
          429,
          headers=@Http.Headers::from_input([("retry-after", "120")]),
        ),
      )
    }
  }).retry_transient(
    @Schedule.StepSchedule::spaced(@Concurrent.Duration::millis(10L)).while_(
      @Http.HttpClient::retry_after_at_most(@Concurrent.Duration::seconds(30L)),
    ),
    times=5,
    clock=harness.clock(),
  )
  let mut result : @Http.HttpClientOutcome = Failure(
    TransportError(method_=Get, url="http://t", description="unset"),
  )
  @async.with_task_group(tg => {
    let task = tg.spawn(() => client.get("http://t"))
    @async.pause()
    ignore(harness.advance(5_000L))
    result = task.wait()
  })
  // Attempt 1 had Retry-After: 5 (<= 30s) so retried once; attempt 2 had 120 (> 30s) so stopped without sleeping!
  assert_eq(attempts.val, 2)
  match result {
    Success(resp) => assert_eq(resp.status, 429)
    _ => fail("expected 429 response")
  }
}
