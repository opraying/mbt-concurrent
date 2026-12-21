///|
struct ProxyCaptured {
  url : String
  headers : @Http.Headers
  body : Bytes
}

///|
fn make_proxy_recording_client(
  captured : Array[ProxyCaptured],
  status~ : Int32 = 200,
  response_headers~ : @Http.Headers = @Http.Headers::empty(),
  response_body~ : @Http.HttpBody = @Http.HttpBody::empty(),
) -> @Http.HttpClient {
  @Http.HttpClient::make(async fn(req, _scope) {
    let body = match req.body.to_bytes() {
      Success(b) => b
      _ => b""
    }
    captured.push({ url: req.url_string(), headers: req.headers, body, })
    Success(
      @Http.HttpClientResponse::make(
        req,
        status,
        headers=response_headers,
        body=response_body,
      ),
    )
  })
}

///|
test "OtlpSignal as_str, Show, Eq, and Hash" {
  assert_eq(@Otlp.OtlpSignal::Traces.as_str(), "traces")
  assert_eq(@Otlp.OtlpSignal::Logs.as_str(), "logs")
  assert_eq(@Otlp.OtlpSignal::Metrics.as_str(), "metrics")
  assert_eq(Show::to_string(@Otlp.OtlpSignal::Traces), "traces")
  assert_eq(Show::to_string(@Otlp.OtlpSignal::Logs), "logs")
  assert_eq(Show::to_string(@Otlp.OtlpSignal::Metrics), "metrics")
  let m : Map[@Otlp.OtlpSignal, Int32] = Map([])
  m[Traces] = 1
  m[Logs] = 2
  m[Metrics] = 3
  assert_eq(m.get(Traces), Some(1))
  assert_eq(m.get(Logs), Some(2))
  assert_eq(m.get(Metrics), Some(3))
}

///|
async test "OtlpProxy rejects missing or unsupported content-type with 415" {
  let captured : Array[ProxyCaptured] = []
  let client = make_proxy_recording_client(captured)
  let router = @Otlp.OtlpProxy::make(client, url="https://otlp.vendor.example")

  // Missing content-type
  let req_missing = @Http.HttpServerRequest::make(Post, "/v1/traces")
  let resp_missing = expect_success(router.handle(req_missing))
  assert_eq(resp_missing.status, 415)
  assert_eq(expect_success(resp_missing.body.to_bytes()), b"")

  // text/plain
  let req_text = @Http.HttpServerRequest::make(
    Post,
    "/v1/logs",
    body=@Http.HttpBody::text("hello", content_type="text/plain"),
  )
  let resp_text = expect_success(router.handle(req_text))
  assert_eq(resp_text.status, 415)

  // application/octet-stream
  let req_bin = @Http.HttpServerRequest::make(
    Post,
    "/v1/metrics",
    body=@Http.HttpBody::uint8_array(
      b"abc",
      content_type="application/octet-stream",
    ),
  )
  let resp_bin = expect_success(router.handle(req_bin))
  assert_eq(resp_bin.status, 415)

  // Unsupported subtype with application/json prefix
  let req_sub = @Http.HttpServerRequest::make(
    Post,
    "/v1/traces",
    body=@Http.HttpBody::text("{}", content_type="application/json+extra"),
  )
  let resp_sub = expect_success(router.handle(req_sub))
  assert_eq(resp_sub.status, 415)

  assert_eq(captured.length(), 0)
}

///|
async test "OtlpProxy enforces max_body_size on declared content-length and actual body (413)" {
  let captured : Array[ProxyCaptured] = []
  let client = make_proxy_recording_client(captured)
  let router = @Otlp.OtlpProxy::make(
    client,
    url="https://otlp.vendor.example",
    max_body_size=8L,
  )

  // Declared content-length > 8 rejected even with small body
  let req_declared = @Http.HttpServerRequest::make(
    Post,
    "/v1/traces",
    headers=@Http.Headers::from_input(
      [("content-type", "application/json"), ("content-length", "100")][:],
    ),
    body=@Http.HttpBody::text("{}", content_type="application/json"),
  )
  let resp_declared = expect_success(router.handle(req_declared))
  assert_eq(resp_declared.status, 413)
  assert_eq(expect_success(resp_declared.body.to_bytes()), b"")

  // Overflowing declared content-length rejected as 413
  let req_overflow = @Http.HttpServerRequest::make(
    Post,
    "/v1/traces",
    headers=@Http.Headers::from_input(
      [
        ("content-type", "application/json"),
        ("content-length", "99999999999999999999999999"),
      ][:],
    ),
    body=@Http.HttpBody::text("{}", content_type="application/json"),
  )
  assert_eq(expect_success(router.handle(req_overflow)).status, 413)

  // Actual body > 8 bytes without content-length header rejected as 413
  let req_actual = @Http.HttpServerRequest::make(
    Post,
    "/v1/logs",
    body=@Http.HttpBody::text("123456789", content_type="application/json"),
  )
  let resp_actual = expect_success(router.handle(req_actual))
  assert_eq(resp_actual.status, 413)
  assert_eq(captured.length(), 0)

  // Exact limit (8 bytes) succeeds
  let req_exact = @Http.HttpServerRequest::make(
    Post,
    "/v1/metrics",
    body=@Http.HttpBody::text("12345678", content_type="application/json"),
  )
  let resp_exact = expect_success(router.handle(req_exact))
  assert_eq(resp_exact.status, 200)
  assert_eq(captured.length(), 1)
  assert_eq(captured[0].body, b"12345678")
}

///|
async test "OtlpProxy returns 502 on upstream HttpClientError or defect" {
  let err_client = @Http.HttpClient::make((req, _scope) => {
    Failure(
      TransportError(
        method_=req.http_method,
        url=req.url_string(),
        description="connection refused",
      ),
    )
  })
  let router_err = @Otlp.OtlpProxy::make(
    err_client,
    url="https://otlp.vendor.example",
  )
  let req = @Http.HttpServerRequest::make(
    Post,
    "/v1/traces",
    body=@Http.HttpBody::text("{}", content_type="application/json"),
  )
  let resp_err = expect_success(router_err.handle(req))
  assert_eq(resp_err.status, 502)
  assert_eq(expect_success(resp_err.body.to_bytes()), b"")

  let defect_client = @Http.HttpClient::make((_req, _scope) => {
    Defect({ message: "boom", location: "test", })
  })
  let router_defect = @Otlp.OtlpProxy::make(
    defect_client,
    url="https://otlp.vendor.example",
  )
  let resp_defect = expect_success(router_defect.handle(req))
  assert_eq(resp_defect.status, 502)
}

///|
async test "OtlpProxy returns 504 on timeout using deterministic TestClock" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let started = @Async.Latch::new()
  let slow_client = @Http.HttpClient::make(async fn(req, _scope) {
    started.release()
    ignore(clock.sleep(@Concurrent.Duration::seconds(30L)))
    Success(@Http.HttpClientResponse::make(req, 200))
  })
  let router = @Otlp.OtlpProxy::make(
    slow_client,
    url="https://otlp.vendor.example",
    timeout=@Concurrent.Duration::seconds(5L),
    clock~,
  )
  let req = @Http.HttpServerRequest::make(
    Post,
    "/v1/traces",
    body=@Http.HttpBody::text("{}", content_type="application/json"),
  )
  let result_ref : Ref[@Http.HttpServerResponse?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      result_ref.val = Some(expect_success(router.handle(req)))
    })
    ignore(started.wait())
    while tc.pending_count() < 2 {
      @async.pause()
    }
    ignore(tc.adjust(5_000L))
  })
  let resp = result_ref.val.unwrap()
  assert_eq(resp.status, 504)
  assert_eq(expect_success(resp.body.to_bytes()), b"")
}

///|
async test "OtlpProxy forwards JSON and Protobuf payloads, headers, gzip encoding, and retry-after" {
  // 1. JSON with charset parameter + configured headers + client header isolation + 202 response
  let captured : Array[ProxyCaptured] = []
  let upstream_headers = @Http.Headers::from_input(
    [
      ("content-type", "application/json"),
      ("set-cookie", "session=secret"),
      ("x-upstream-secret", "nope"),
    ][:],
  )
  let client = make_proxy_recording_client(
    captured,
    status=202,
    response_headers=upstream_headers,
    response_body=@Http.HttpBody::text(
      "{\"partialSuccess\":{}}",
      content_type="application/json",
    ),
  )
  let router = @Otlp.OtlpProxy::make(
    client,
    url="https://otlp.vendor.example/",
    headers=[("authorization", "Bearer server-key"), ("x-tenant", "acme")][:],
  )
  let json_req = @Http.HttpServerRequest::make(
    Post,
    "/v1/traces?ignored=1",
    headers=@Http.Headers::from_input(
      [
        ("content-type", "APPLICATION/JSON; charset=utf-8"),
        ("authorization", "Bearer spoofed"),
        ("accept-encoding", "br, gzip"),
        ("cookie", "client=1"),
      ][:],
    ),
    body=@Http.HttpBody::text(
      "{\"resourceSpans\":[]}",
      content_type="APPLICATION/JSON; charset=utf-8",
    ),
  )
  let json_resp = expect_success(router.handle(json_req))
  assert_eq(json_resp.status, 202)
  assert_eq(json_resp.headers.get("content-type"), Some("application/json"))
  assert_eq(json_resp.headers.get("set-cookie"), None)
  assert_eq(json_resp.headers.get("x-upstream-secret"), None)
  assert_eq(
    expect_success(json_resp.body.to_bytes()),
    b"{\"partialSuccess\":{}}",
  )

  assert_eq(captured.length(), 1)
  assert_eq(captured[0].url, "https://otlp.vendor.example/v1/traces")
  assert_eq(
    captured[0].headers.get("content-type"),
    Some("APPLICATION/JSON; charset=utf-8"),
  )
  assert_eq(captured[0].headers.get("authorization"), Some("Bearer server-key"))
  assert_eq(captured[0].headers.get("x-tenant"), Some("acme"))
  assert_eq(captured[0].headers.get("accept-encoding"), Some("identity"))
  assert_eq(captured[0].headers.get("cookie"), None)
  assert_eq(captured[0].body, b"{\"resourceSpans\":[]}")

  // 2. Protobuf + content-encoding: gzip passthrough + empty 200 response
  let proto_captured : Array[ProxyCaptured] = []
  let proto_client = make_proxy_recording_client(proto_captured, status=200)
  let proto_router = @Otlp.OtlpProxy::make(
    proto_client,
    url="https://otlp.vendor.example",
  )
  let raw_proto = b"\x0a\x04\x08\x01\x10\x02"
  let proto_req = @Http.HttpServerRequest::make(
    Post,
    "/v1/metrics",
    headers=@Http.Headers::from_input(
      [("content-type", "application/x-protobuf"), ("content-encoding", "gzip")][:],
    ),
    body=@Http.HttpBody::uint8_array(
      raw_proto,
      content_type="application/x-protobuf",
    ),
  )
  let proto_resp = expect_success(proto_router.handle(proto_req))
  assert_eq(proto_resp.status, 200)
  assert_eq(expect_success(proto_resp.body.to_bytes()), b"")
  assert_eq(proto_captured.length(), 1)
  assert_eq(proto_captured[0].url, "https://otlp.vendor.example/v1/metrics")
  assert_eq(
    proto_captured[0].headers.get("content-type"),
    Some("application/x-protobuf"),
  )
  assert_eq(proto_captured[0].headers.get("content-encoding"), Some("gzip"))
  assert_eq(proto_captured[0].body, raw_proto)

  // 3. retry-after passthrough (429 empty body + 503 with body)
  let ra_captured : Array[ProxyCaptured] = []
  let ra_client = make_proxy_recording_client(
    ra_captured,
    status=429,
    response_headers=@Http.Headers::from_input([("retry-after", "42")][:]),
  )
  let ra_router = @Otlp.OtlpProxy::make(
    ra_client,
    url="https://otlp.vendor.example",
  )
  let ra_req = @Http.HttpServerRequest::make(
    Post,
    "/v1/logs",
    body=@Http.HttpBody::text("{}", content_type="application/json"),
  )
  let ra_resp = expect_success(ra_router.handle(ra_req))
  assert_eq(ra_resp.status, 429)
  assert_eq(ra_resp.headers.get("retry-after"), Some("42"))
  assert_eq(expect_success(ra_resp.body.to_bytes()), b"")
}

///|
async test "OtlpProxy supports prefix routing and per-signal URL overrides" {
  let captured : Array[ProxyCaptured] = []
  let client = make_proxy_recording_client(captured, status=200)
  let router = @Otlp.OtlpProxy::make(
    client,
    url="https://otlp.default.example",
    traces_url="https://traces.custom.example/ingest",
    prefix="/otlp",
  )

  // Unprefixed route does not match
  let unprefixed = @Http.HttpServerRequest::make(
    Post,
    "/v1/traces",
    body=@Http.HttpBody::text("{}", content_type="application/json"),
  )
  assert_true(router.handle(unprefixed) is Failure(RouteNotFound(..)))

  // Prefixed traces uses override URL
  let r1 = expect_success(
    router.handle(
      @Http.HttpServerRequest::make(
        Post,
        "/otlp/v1/traces",
        body=@Http.HttpBody::text("{}", content_type="application/json"),
      ),
    ),
  )
  assert_eq(r1.status, 200)

  // Prefixed logs uses base url + /v1/logs
  let r2 = expect_success(
    router.handle(
      @Http.HttpServerRequest::make(
        Post,
        "/otlp/v1/logs",
        body=@Http.HttpBody::text("{}", content_type="application/json"),
      ),
    ),
  )
  assert_eq(r2.status, 200)

  assert_eq(captured.length(), 2)
  assert_eq(captured[0].url, "https://traces.custom.example/ingest")
  assert_eq(captured[1].url, "https://otlp.default.example/v1/logs")

  // Single-signal mount without base url
  let logs_only = @Otlp.OtlpProxy::make(
    client,
    logs_url="https://logs-only.example/push",
  )
  assert_true(
    logs_only.handle(
      @Http.HttpServerRequest::make(
        Post,
        "/v1/traces",
        body=@Http.HttpBody::text("{}", content_type="application/json"),
      ),
    )
    is Failure(RouteNotFound(..)),
  )
  assert_eq(
    expect_success(
      logs_only.handle(
        @Http.HttpServerRequest::make(
          Post,
          "/v1/logs",
          body=@Http.HttpBody::text("{}", content_type="application/json"),
        ),
      ),
    ).status,
    200,
  )
  assert_eq(captured[2].url, "https://logs-only.example/push")
}

///|
async test "OtlpProxy::layer merges into existing HttpRouter and errors cleanly if HttpClient missing" {
  let captured : Array[ProxyCaptured] = []
  let client = make_proxy_recording_client(captured, status=200)
  let base_router = @Http.HttpRouter::empty().get("/health", _req => {
    Success(@Http.HttpServerResponse::text("ok", status=200))
  })
  let proxy_layer = @Otlp.OtlpProxy::layer(
    router_tag=@Http.HttpRouter::tag(),
    client_tag=@Http.HttpClient::tag(),
    url="https://collector.example",
    prefix="/telemetry",
    headers=[("x-api-key", "secret")][:],
  ).provide(
    @Layer.Layer::merge(@Http.HttpRouter::layer(base_router), client.layer()),
  )

  let (out, _) = @Layer.with_layer(proxy_layer, ctx => {
    let router = ctx.get(@Http.HttpRouter::tag()).unwrap()
    let health = expect_success(
      router.handle(@Http.HttpServerRequest::make(Get, "/health")),
    )
    assert_eq(health.status, 200)
    let otlp = expect_success(
      router.handle(
        @Http.HttpServerRequest::make(
          Post,
          "/telemetry/v1/traces",
          body=@Http.HttpBody::text("{}", content_type="application/json"),
        ),
      ),
    )
    assert_eq(otlp.status, 200)
    @Concurrent.Outcome::Success(())
  })
  assert_true(out is Success(_))
  assert_eq(captured.length(), 1)
  assert_eq(captured[0].url, "https://collector.example/v1/traces")
  assert_eq(captured[0].headers.get("x-api-key"), Some("secret"))

  // Missing HttpClient returns typed HttpClientError failure
  let missing_client_layer = @Otlp.OtlpProxy::layer(
    router_tag=@Http.HttpRouter::tag(),
    client_tag=@Http.HttpClient::tag(),
    url="https://collector.example",
  )
  let (missing_out, _) = @Layer.with_layer(missing_client_layer, _ctx => {
    @Concurrent.Outcome::Success(())
  })
  assert_true(missing_out is Failure(@Http.HttpClientError::TransportError(..)))
}

///|
async test "OtlpProxy::layer_from_config reads endpoints, headers, and timeout from ConfigProvider" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ProxyCaptured] = []
  let slow_metrics_started = @Async.Latch::new()
  let client = @Http.HttpClient::make(async fn(req, _scope) {
    let body = match req.body.to_bytes() {
      Success(b) => b
      _ => b""
    }
    captured.push({ url: req.url_string(), headers: req.headers, body, })
    if req.url_string().contains("/v1/metrics") {
      slow_metrics_started.release()
      ignore(clock.sleep(@Concurrent.Duration::seconds(10L)))
    }
    Success(@Http.HttpClientResponse::make(req, 200))
  })
  let provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://otel.example"),
      (
        "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "https://traces.override.example/custom",
      ),
      ("OTEL_EXPORTER_OTLP_HEADERS", "authorization=Bearer%20tok,x-env=prod"),
      ("OTEL_EXPORTER_OTLP_TIMEOUT", "2500"),
    ][:],
  )
  let layer = @Otlp.OtlpProxy::layer_from_config(
    provider,
    router_tag=@Http.HttpRouter::tag(),
    client_tag=@Http.HttpClient::tag(),
    prefix="/otlp",
    clock~,
  ).provide(client.layer())

  let (out, _) = @Layer.with_layer(layer, ctx => {
    let router = ctx.get(@Http.HttpRouter::tag()).unwrap()
    let r_traces = expect_success(
      router.handle(
        @Http.HttpServerRequest::make(
          Post,
          "/otlp/v1/traces",
          body=@Http.HttpBody::text("{}", content_type="application/json"),
        ),
      ),
    )
    assert_eq(r_traces.status, 200)
    let r_logs = expect_success(
      router.handle(
        @Http.HttpServerRequest::make(
          Post,
          "/otlp/v1/logs",
          body=@Http.HttpBody::text("{}", content_type="application/json"),
        ),
      ),
    )
    assert_eq(r_logs.status, 200)

    // Verify OTEL_EXPORTER_OTLP_TIMEOUT (2500ms) triggers 504 on slow metrics
    let metrics_resp : Ref[@Http.HttpServerResponse?] = { val: None, }
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        metrics_resp.val = Some(
          expect_success(
            router.handle(
              @Http.HttpServerRequest::make(
                Post,
                "/otlp/v1/metrics",
                body=@Http.HttpBody::text("{}", content_type="application/json"),
              ),
            ),
          ),
        )
      })
      ignore(slow_metrics_started.wait())
      while tc.pending_count() < 2 {
        @async.pause()
      }
      ignore(tc.adjust(2_500L))
    })
    assert_eq(metrics_resp.val.unwrap().status, 504)
    @Concurrent.Outcome::Success(())
  })
  assert_true(out is Success(_))
  assert_eq(captured.length(), 3)
  assert_eq(captured[0].url, "https://traces.override.example/custom")
  assert_eq(captured[0].headers.get("authorization"), Some("Bearer tok"))
  assert_eq(captured[0].headers.get("x-env"), Some("prod"))
  assert_eq(captured[1].url, "https://otel.example/v1/logs")
  assert_eq(captured[2].url, "https://otel.example/v1/metrics")

  // Invalid config fails with typed ConfigError
  let bad_provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://otel.example"),
      ("OTEL_EXPORTER_OTLP_TIMEOUT", "not-a-number"),
    ][:],
  )
  let bad_layer = @Otlp.OtlpProxy::layer_from_config(
    bad_provider,
    router_tag=@Http.HttpRouter::tag(),
    client_tag=@Http.HttpClient::tag(),
  ).provide(client.layer())
  let (bad_out, _) = @Layer.with_layer(bad_layer, _ctx => {
    @Concurrent.Outcome::Success(())
  })
  assert_true(bad_out is Failure(_))
}

///|
async test "OtlpProxy: streaming request cap rejects chunked/spoofed oversized body without buffering full stream" {
  let upstream_called : Ref[Bool] = { val: false, }
  let client = @Http.HttpClient::make((req, _scope) => {
    upstream_called.val = true
    Success(@Http.HttpClientResponse::make(req, 200))
  })
  let router = @Otlp.OtlpProxy::make(
    client,
    url="https://collector.example",
    max_body_size=100L,
  )
  // No content-length header (chunked-style) with many 64-byte chunks
  let pulled : Ref[Int32] = { val: 0, }
  let stream_body : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::unfold_async(
    0,
    i => {
      pulled.val += 1
      if i >= 100 {
        @Concurrent.Outcome::Success(None)
      } else {
        @Concurrent.Outcome::Success(Some((Bytes::make(64, b'x'), i + 1)))
      }
    },
  )
  let resp = expect_success(
    router.handle(
      @Http.HttpServerRequest::make(
        Post,
        "/v1/traces",
        headers=@Http.Headers::from_input([
          ("content-type", "application/json"),
          ("content-length", "10"), // spoofed small content-length
        ]),
        body=@Http.HttpBody::stream(
          stream_body,
          content_type="application/json",
        ),
      ),
    ),
  )
  assert_eq(resp.status, 413)
  assert_false(upstream_called.val)
  assert_true(pulled.val < 10)
}

///|
async test "OtlpProxy: streaming upstream response cap returns 502 without buffering full stream" {
  let resp_pulled : Ref[Int32] = { val: 0, }
  let client = @Http.HttpClient::make((req, _scope) => {
    let s : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::unfold_async(
      0,
      (i : Int32) => {
        resp_pulled.val += 1
        if i >= 100 {
          @Concurrent.Outcome::Success(None)
        } else {
          @Concurrent.Outcome::Success(Some((Bytes::make(64, b'y'), i + 1)))
        }
      },
    )
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        body=@Http.HttpBody::stream(s, content_type="application/json"),
      ),
    )
  })
  let router = @Otlp.OtlpProxy::make(
    client,
    url="https://collector.example",
    max_response_body_size=100L,
  )
  let resp = expect_success(
    router.handle(
      @Http.HttpServerRequest::make(
        Post,
        "/v1/traces",
        body=@Http.HttpBody::text("{}", content_type="application/json"),
      ),
    ),
  )
  assert_eq(resp.status, 502)
  assert_true(resp_pulled.val < 10)
}
