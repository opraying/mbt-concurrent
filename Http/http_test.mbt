///|
fn[A, E] expect_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
test "Http/Headers case-insensitive operations, redaction, dates, and links" {
  let h = @Http.Headers::from_input([
    ("Content-Type", "application/json"),
    ("X-Multi", "a"),
    ("x-multi", "b"),
    ("Authorization", "Bearer secret-token"),
  ])
  assert_eq(h.get("content-type"), Some("application/json"))
  assert_eq(h.get("X-MULTI"), Some("a, b"))
  assert_true(h.has("authorization"))
  let h2 = h.set("x-multi", "only").remove("content-type")
  assert_eq(h2.get("x-multi"), Some("only"))
  assert_false(h2.has("content-type"))
  let red = h.redact()
  assert_eq(red.get("authorization"), Some("<redacted>"))
  assert_eq(red.get("x-multi"), Some("a, b"))
  let formatted = @Http.Headers::format_http_date(0L)
  assert_eq(formatted, "Thu, 01 Jan 1970 00:00:00 GMT")
  let parsed_ms = @Http.Headers::parse_http_date(formatted)
  assert_eq(parsed_ms, 0L)
  let links = @Http.Headers::parse_link(
    "<https://api.example.com/items?page=2>; rel=\"next\", <https://api.example.com/items?page=5>; rel=\"last\"",
  )
  assert_eq(links.length(), 2)
  assert_eq(links[0].target, "https://api.example.com/items?page=2")
  assert_eq(links[0].rel, ["next"])
}

///|
test "Http/UrlParams and Url parsing, resolution, and redaction" {
  let params = @Http.UrlParams::from_string("a=1&b=hello+world&a=2&token=xyz")
  assert_eq(params.get_all("a"), ["1", "2"])
  assert_eq(params.get_first("b"), Some("hello world"))
  assert_eq(params.get_last("a"), Some("2"))
  let redacted = @Http.UrlParams::redact_url(
    "https://user:pass@example.com/api?sig=secret&page=1",
  )
  assert_false(redacted.contains("secret"))
  assert_false(redacted.contains("pass"))
  assert_true(redacted.contains("page=1"))
  let base = @Http.Url::from_string("https://example.com/a/b/c?x=1#top")
  assert_eq(base.origin(), "https://example.com")
  assert_eq(base.pathname, "/a/b/c")
  let resolved = @Http.Url::from_string("../d?y=2", base~)
  assert_eq(resolved.to_string(), "https://example.com/a/d?y=2")
}

///|
test "Http/Cookies parse, serialize, and expire" {
  let opts = @Http.CookieOptions::new(
    path="/",
    http_only=true,
    secure=true,
    same_site=Lax,
    max_age=@Concurrent.Duration::seconds(3600L),
  )
  let cookies = @Http.Cookies::empty()
    .set("session", "abc 123", options=opts)
    .set("theme", "dark")
  assert_eq(cookies.get_value("session"), Some("abc 123"))
  let headers = cookies.to_set_cookie_headers()
  assert_eq(headers.length(), 2)
  let reparsed = @Http.Cookies::from_set_cookie(headers[:])
  assert_eq(reparsed.get_value("session"), Some("abc 123"))
  assert_eq(reparsed.get_value("theme"), Some("dark"))
  let req_map = @Http.Cookies::parse_header(cookies.to_cookie_header())
  assert_eq(req_map.get("session"), Some("abc 123"))
  assert_eq(req_map.get("theme"), Some("dark"))
  let expired = cookies.expire_cookie("session")
  let exp_hdr = expired.get("session").unwrap().serialize()
  assert_true(exp_hdr.contains("Max-Age=0"))
}

///|
test "Http/HttpMethod, HttpStatus, and HttpTraceContext round-trip" {
  assert_eq(@Http.HttpMethod::parse("post"), Some(Post))
  assert_eq(@Http.HttpMethod::parse("QUERY"), Some(Query))
  assert_false(@Http.HttpMethod::Get.has_body())
  assert_true(@Http.HttpMethod::Post.has_body())
  assert_eq(@Http.HttpStatus::reason_phrase(200), "OK")
  assert_true(@Http.HttpStatus::is_success(204))
  assert_true(@Http.HttpStatus::is_redirect(307))
  assert_true(@Http.HttpStatus::omits_body(204))
  let tracer = @Observe.Tracer::new()
  let span = tracer.start_span("root", kind=Client)
  let ctx = @Http.HttpTraceContext::from_span(span)
  let hdrs = ctx.to_headers()
  let from_w3c = @Http.HttpTraceContext::w3c(hdrs)
  let from_b3 = @Http.HttpTraceContext::b3(hdrs)
  assert_true(from_w3c is Some(_))
  assert_true(from_b3 is Some(_))
  assert_eq(from_w3c.unwrap().span_id, span.span_id())
  span.end()
}

///|
async test "Http/HttpBody buffered and streamed decoders" {
  let text_body = @Http.HttpBody::text("hello world")
  assert_eq(text_body.content_type(), Some("text/plain"))
  assert_eq(text_body.content_length(), Some(11L))
  assert_eq(expect_ok(text_body.to_bytes()), b"hello world")
  let json_body = @Http.HttpBody::json({ "ok": true, "n": 42 })
  assert_eq(json_body.content_type(), Some("application/json"))
  let chunks : Array[Bytes] = [b"chunk1-", b"chunk2"]
  let stream_body = @Http.HttpBody::stream(
    @Stream.Stream::from_view(chunks[:]),
    content_type="text/plain",
  )
  assert_eq(expect_ok(stream_body.to_bytes()), b"chunk1-chunk2")
}

///|
async test "Http/HttpClient retry, timeout, redirects, cookies, and tracer via mock" {
  let harness = @Testing.TestHarness::new()
  let attempts : Ref[Int32] = { val: 0, }
  let mock_flaky = @Http.HttpClient::make((req, _scope) => {
    attempts.val = attempts.val + 1
    if attempts.val < 3 {
      Success(
        @Http.HttpClientResponse::make(
          req,
          503,
          body=@Http.HttpBody::text("busy"),
        ),
      )
    } else {
      Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          body=@Http.HttpBody::text("ok"),
        ),
      )
    }
  })
  let retrying = mock_flaky.retry_transient(
    @Schedule.StepSchedule::forever(),
    times=3,
    clock=harness.clock(),
  )
  let r = expect_ok(retrying.get("http://example.test/ping"))
  assert_eq(attempts.val, 3)
  assert_eq(r.status, 200)
  assert_eq(expect_ok(r.text()), "ok")

  // Timeout cancels slow request and produces TransportError
  let slow_client = @Http.HttpClient::make((req, _scope) => {
    let _ = @Async.sleep(@Concurrent.Duration::millis(500L))
    Success(@Http.HttpClientResponse::make(req, 200))
  }).timeout(@Concurrent.Duration::millis(15L))
  let timed = slow_client.get("http://example.test/slow")
  assert_true(timed is Failure(TransportError(..)))

  // Redirects: 302 POST -> GET, cross-origin strips Authorization & Cookie
  let seen_auth : Ref[String?] = { val: None, }
  let seen_method : Ref[@Http.HttpMethod?] = { val: None, }
  let redirect_client = @Http.HttpClient::make((req, _scope) => {
    if req.url_string().has_prefix("http://origin-a.test") {
      Success(
        @Http.HttpClientResponse::make(
          req,
          302,
          headers=@Http.Headers::from_input([
            ("location", "http://origin-b.test/final"),
          ]),
        ),
      )
    } else {
      seen_auth.val = req.headers.get("authorization")
      seen_method.val = Some(req.http_method)
      Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          body=@Http.HttpBody::text("landed"),
        ),
      )
    }
  }).follow_redirects()
  let redir_req = @Http.HttpClientRequest::post("http://origin-a.test/start")
    .set_header("authorization", "Bearer secret")
    .body_text("payload")
  let redir_res = expect_ok(redirect_client.execute(redir_req))
  assert_eq(redir_res.status, 200)
  assert_eq(seen_auth.val, None)
  assert_eq(seen_method.val, Some(Get))

  // Cookie jar round-trip
  let jar : @State.Ref[@Http.Cookies] = @State.Ref::new(@Http.Cookies::empty())
  let seen_cookie : Ref[String?] = { val: None, }
  let cookie_client = @Http.HttpClient::make((req, _scope) => {
    seen_cookie.val = req.headers.get("cookie")
    if req.url_string().contains("/login") {
      let c = @Http.Cookies::empty().set("sid", "s42")
      Success(@Http.HttpClientResponse::make(req, 200, cookies=c))
    } else {
      Success(@Http.HttpClientResponse::make(req, 200))
    }
  }).with_cookies_ref(jar)
  let _ = cookie_client.get("http://example.test/login")
  let _ = cookie_client.get("http://example.test/me")
  assert_eq(seen_cookie.val, Some("sid=s42"))

  // Tracer propagation records Client span and attaches traceparent
  let tracer = @Observe.Tracer::new()
  let seen_tp : Ref[String?] = { val: None, }
  let traced_client = @Http.HttpClient::make((req, _scope) => {
    seen_tp.val = req.headers.get("traceparent")
    Success(@Http.HttpClientResponse::make(req, 200))
  }).with_tracer_propagation(tracer)
  let _ = traced_client.get("http://example.test/traced")
  assert_true(seen_tp.val is Some(_))
  assert_eq(tracer.completed_spans().length(), 1)
  assert_eq(tracer.completed_spans()[0].name, "http.client GET")
}

///|
async test "Http/HttpRouter params, wildcards, mount, middleware, and to_client" {
  let (logger, sink) = @Observe.Logger::in_memory()
  let server_tracer = @Observe.Tracer::new()
  let client_tracer = @Observe.Tracer::new()

  let sub = @Http.HttpRouter::empty().get("/info", req => {
    let orig = req.original_url
    let cur = req.url
    Success(@Http.HttpServerResponse::text("\{cur}|\{orig}"))
  })

  let router = @Http.HttpRouter::empty()
    .get("/users/me", _req => Success(@Http.HttpServerResponse::text("me")))
    .get("/users/:id", req => {
      let id = req.param("id").unwrap_or("")
      Success(@Http.HttpServerResponse::text("user:\{id}"))
    })
    .get("/files/*rest", req => {
      let rest = req.param("rest").unwrap_or("")
      let star = req.param("*").unwrap_or("")
      Success(@Http.HttpServerResponse::text("\{rest}:\{star}"))
    })
    .post("/echo", async fn(req) {
      match req.json() {
        Success(j) => Success(@Http.HttpServerResponse::json(j, status=201))
        other =>
          other.flat_map(_j => Failure(RouteNotFound(method_=Post, url="/echo")))
      }
    })
    .mount("/api/v1", sub)
    .use_middleware(@Http.HttpMiddleware::cors())
    .use_middleware(@Http.HttpMiddleware::logger(logger))
    .use_middleware(@Http.HttpMiddleware::tracer(server_tracer))

  let client = router.to_client().with_tracer_propagation(client_tracer)

  // Static route beats :id param route
  let r_me = expect_ok(client.get("http://localhost/users/me"))
  assert_eq(r_me.status, 200)
  assert_eq(expect_ok(r_me.text()), "me")

  // Param extraction with percent-decoding
  let r_param = expect_ok(client.get("http://localhost/users/alice%20smith"))
  assert_eq(expect_ok(r_param.text()), "user:alice smith")

  // Wildcard extraction
  let r_wild = expect_ok(client.get("http://localhost/files/a/b/c.txt"))
  assert_eq(expect_ok(r_wild.text()), "a/b/c.txt:a/b/c.txt")

  // Mount strips prefix from url while keeping original_url
  let r_mount = expect_ok(client.get("http://localhost/api/v1/info?q=1"))
  assert_eq(expect_ok(r_mount.text()), "/info?q=1|/api/v1/info?q=1")

  // POST JSON round-trip
  let post_resp = expect_ok(
    client.post(
      "http://localhost/echo",
      body=@Http.HttpBody::json({ "msg": "hi" }),
    ),
  )
  assert_eq(post_resp.status, 201)
  assert_eq(expect_ok(post_resp.json()), { "msg": "hi" })

  // CORS preflight OPTIONS
  let preflight = @Http.HttpClientRequest::options("http://localhost/users/me")
    .set_header("origin", "https://app.example.com")
    .set_header("access-control-request-method", "POST")
    .set_header("access-control-request-headers", "X-Custom")
  let r_opt = expect_ok(client.execute(preflight))
  assert_eq(r_opt.status, 204)
  assert_eq(r_opt.headers.get("access-control-allow-origin"), Some("*"))
  assert_eq(r_opt.headers.get("access-control-allow-headers"), Some("X-Custom"))

  // Unmatched route returns 404
  let r_404 = expect_ok(client.get("http://localhost/does-not-exist"))
  assert_eq(r_404.status, 404)

  // Logger and Tracer middleware recorded spans & logs with linked trace context
  assert_true(sink.len() >= 6)
  let server_spans = server_tracer.completed_spans()
  assert_true(server_spans.length() >= 6)
  assert_eq(server_spans[0].links.length(), 1)

  // X-Forwarded middleware respects trusted_proxies
  let xf_app = @Http.HttpMiddleware::x_forwarded_headers(trusted_proxies=[
    "10.0.0.1",
  ]).apply(req => {
    let host = req.headers.get("host").unwrap_or("")
    let ip = req.remote_address.unwrap_or("")
    Success(@Http.HttpServerResponse::text("\{host}|\{ip}"))
  })
  let trusted_req = @Http.HttpServerRequest::make(
    Get,
    "/",
    headers=@Http.Headers::from_input([
      ("x-forwarded-host", "public.example.com"),
      ("x-forwarded-for", "203.0.113.5, 10.0.0.1"),
    ]),
    remote_address="10.0.0.1",
  )
  let untrusted_req = trusted_req.modify(remote_address="192.168.1.9")
  let trusted_res = expect_ok(@Http.run_app(xf_app, trusted_req))
  let untrusted_res = expect_ok(@Http.run_app(xf_app, untrusted_req))
  assert_eq(
    expect_ok(trusted_res.body.to_bytes()),
    b"public.example.com|203.0.113.5",
  )
  assert_eq(expect_ok(untrusted_res.body.to_bytes()), b"|192.168.1.9")
}

///|
test "Http/ServiceTag and Layer registration" {
  let router = @Http.HttpRouter::empty().get("/ok", _req => {
    Success(@Http.HttpServerResponse::text("ok"))
  })
  let ctx = @Layer.Context::empty()
    .add(@Http.HttpRouter::tag(), router)
    .add(@Http.HttpClient::tag(), router.to_client())
  assert_true(ctx.has(@Http.HttpRouter::tag()))
  assert_true(ctx.has(@Http.HttpClient::tag()))
}
