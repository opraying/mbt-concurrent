///|
priv struct ParityCaptured {
  url : String
  headers : @Http.Headers
  body : Bytes
}

///|
fn parity_capture_client(
  captured : Array[ParityCaptured],
  respond? : (Int32) -> (Int32, @Http.Headers),
) -> @Http.HttpClient {
  let attempts : Ref[Int32] = { val: 0, }
  @Http.HttpClient::make(async fn(req, _scope) {
    attempts.val = attempts.val + 1
    let body_bytes = match req.body.to_bytes() {
      Success(b) => b
      _ => b""
    }
    captured.push({ url: req.url, headers: req.headers, body: body_bytes, })
    let (status, resp_headers) = match respond {
      Some(f) => f(attempts.val)
      None => (200, @Http.Headers::empty())
    }
    @Concurrent.Outcome::Success(
      @Http.HttpClientResponse::make(req, status, headers=resp_headers),
    )
  })
}

///|
fn parity_bytes_to_ints(bs : Bytes) -> Array[Int32] {
  let out : Array[Int32] = []
  for b in bs {
    out.push(b.to_int())
  }
  out
}

///|
fn parity_find_req(
  captured : Array[ParityCaptured],
  suffix : String,
) -> ParityCaptured? {
  for r in captured {
    if r.url.has_suffix(suffix) {
      return Some(r)
    }
  }
  None
}

///|
async test "Otlp::layer_json and layer_protobuf export all signals with default and gzip compression" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let large_svc = "compression-service-repeated-payload-0123456789-compression-service"

  let cases : Array[(String, String)] = [
    ("json", "none"),
    ("json", "gzip"),
    ("protobuf", "gzip"),
  ]
  for pair in cases {
    let (fmt, comp) = pair
    let captured : Array[ParityCaptured] = []
    let client = parity_capture_client(captured)
    let layer : @Layer.Layer[String] = if fmt == "json" {
      @Otlp.Otlp::layer_json(
        base_url="http://localhost:4318",
        service_name=large_svc,
        compression=comp,
        logger_merge_with_existing=false,
        logger_export_interval=@Concurrent.Duration::hours(1L),
        metrics_export_interval=@Concurrent.Duration::hours(1L),
        tracer_export_interval=@Concurrent.Duration::hours(1L),
        clock~,
      ).provide(client.layer())
    } else {
      @Otlp.Otlp::layer_protobuf(
        base_url="http://localhost:4318",
        service_name=large_svc,
        compression=comp,
        logger_merge_with_existing=false,
        logger_export_interval=@Concurrent.Duration::hours(1L),
        metrics_export_interval=@Concurrent.Duration::hours(1L),
        tracer_export_interval=@Concurrent.Duration::hours(1L),
        clock~,
      ).provide(client.layer())
    }
    let (out, _) = @Layer.with_layer(layer, ctx => {
      ctx.get(@Otlp.OtlpLogger::tag()).unwrap().info("compression log")
      ctx.get(@Otlp.OtlpMetrics::tag()).unwrap().counter("comp_counter").inc()
      let s = ctx.get(@Otlp.OtlpTracer::tag()).unwrap().start_span("comp.span")
      s.end()
      ctx.get(@Otlp.OtlpFlusher::tag()).unwrap().flush()
      @Concurrent.Outcome::Success(())
    })
    assert_true(out is Success(_))
    let expected_ct = if fmt == "json" {
      "application/json"
    } else {
      "application/x-protobuf"
    }
    for sig in ["/v1/logs", "/v1/metrics", "/v1/traces"] {
      guard parity_find_req(captured, sig) is Some(req) else {
        fail("missing export for \{sig}")
      }
      assert_eq(req.headers.get("content-type"), Some(expected_ct))
      if comp == "gzip" {
        assert_eq(req.headers.get("content-encoding"), Some("gzip"))
        let decompressed = @gzip.decompress(req.body[:])
        assert_true(decompressed.length() > 0)
        if fmt == "json" {
          let txt = @utf8.decode(decompressed)
          assert_true(txt.contains(large_svc))
        }
      } else {
        assert_eq(req.headers.get("content-encoding"), None)
      }
    }
  }
}

///|
async test "Otlp::layer_from_config uses global compression unless a signal overrides it" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ParityCaptured] = []
  let client = parity_capture_client(captured)
  let provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://localhost:4318"),
      ("OTEL_LOGS_EXPORTER", "otlp"),
      ("OTEL_METRICS_EXPORTER", "otlp"),
      ("OTEL_TRACES_EXPORTER", "otlp"),
      ("OTEL_EXPORTER_OTLP_COMPRESSION", "gzip"),
      ("OTEL_EXPORTER_OTLP_LOGS_COMPRESSION", "none"),
      ("OTEL_EXPORTER_OTLP_TRACES_COMPRESSION", "gzip"),
      ("OTEL_BLRP_SCHEDULE_DELAY", "3600000"),
      ("OTEL_BSP_SCHEDULE_DELAY", "3600000"),
      ("OTEL_METRIC_EXPORT_INTERVAL", "3600000"),
    ][:],
  )
  let layer : @Layer.Layer[String] = @Otlp.Otlp::layer_from_config(
      logger_merge_with_existing=false,
      service_name="global-comp-svc",
      provider~,
      clock~,
    )
    .provide(client.layer())
    .provide(@Otlp.OtlpSerialization::layer_json())
  let (out, _) = @Layer.with_layer(layer, ctx => {
    ctx.get(@Otlp.OtlpLogger::tag()).unwrap().info("log")
    ctx.get(@Otlp.OtlpMetrics::tag()).unwrap().counter("c").inc()
    let s = ctx.get(@Otlp.OtlpTracer::tag()).unwrap().start_span("sp")
    s.end()
    ctx.get(@Otlp.OtlpFlusher::tag()).unwrap().flush()
    @Concurrent.Outcome::Success(())
  })
  assert_true(out is Success(_))
  assert_eq(
    parity_find_req(captured, "/v1/logs").unwrap().headers.get(
      "content-encoding",
    ),
    None,
  )
  assert_eq(
    parity_find_req(captured, "/v1/metrics").unwrap().headers.get(
      "content-encoding",
    ),
    Some("gzip"),
  )
  assert_eq(
    parity_find_req(captured, "/v1/traces").unwrap().headers.get(
      "content-encoding",
    ),
    Some("gzip"),
  )
}

///|
async test "Otlp::layer_from_config rejects unknown compression codec like brotli" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ParityCaptured] = []
  let client = parity_capture_client(captured)
  let provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://localhost:4318"),
      ("OTEL_LOGS_EXPORTER", "otlp"),
      ("OTEL_METRICS_EXPORTER", "otlp"),
      ("OTEL_TRACES_EXPORTER", "otlp"),
      ("OTEL_EXPORTER_OTLP_COMPRESSION", "brotli"),
    ][:],
  )
  let layer : @Layer.Layer[String] = @Otlp.Otlp::layer_from_config(
      provider~,
      clock~,
    )
    .provide(client.layer())
    .provide(@Otlp.OtlpSerialization::layer_json())
  let (out, _) = @Layer.with_layer(layer, _ctx => {
    @Concurrent.Outcome::Success(())
  })
  match out {
    Defect(d) =>
      assert_true(d.message.contains("OTEL_EXPORTER_OTLP_COMPRESSION"))
    other => fail("expected Defect for brotli, got \{@debug.to_string(other)}")
  }
}

///|
async test "OtlpExporter retries reuse identical gzip-compressed body bytes" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ParityCaptured] = []
  let first_attempt : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let client = parity_capture_client(captured, respond=attempt => {
    if attempt == 1 {
      ignore(first_attempt.succeed(()))
      (429, @Http.Headers::from_input([("retry-after", "1")][:]))
    } else {
      (200, @Http.Headers::empty())
    }
  })
  let payload_text = "retry-gzip-body-repeated-payload-0123456789-retry-gzip"
  @async.with_task_group(tg => {
    let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
      url="http://localhost:4318/v1/logs",
      label="CompressionRetryTest",
      client~,
      // Only the Retry-After backoff may be pending on the TestClock.
      request_timeout=@Concurrent.Duration::infinity(),
      compression="gzip",
      export_interval=@Concurrent.Duration::hours(1L),
      max_batch_size=100,
      shutdown_timeout=@Concurrent.Duration::seconds(1L),
      clock~,
      body=_ => {
        (
          @Http.HttpBody::text(payload_text, content_type="application/json"),
          () => (),
        )
      },
    )
    exporter.push(1)
    let f : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork(tg, async fn() {
      exporter.flush()
      @Concurrent.Exit::succeed(())
    })
    ignore(first_attempt.wait())
    while tc.pending_count() == 0 {
      @async.pause()
    }
    ignore(tc.adjust(1_000L))
    ignore(f.join())
    assert_eq(captured.length(), 2)
    assert_eq(captured[0].headers.get("content-encoding"), Some("gzip"))
    assert_eq(captured[1].headers.get("content-encoding"), Some("gzip"))
    assert_eq(captured[0].body, captured[1].body)
    let plain = @utf8.decode(@gzip.decompress(captured[0].body[:]))
    assert_eq(plain, payload_text)
    exporter.shutdown()
  })
}

///|
test "OtlpSerialization::protobuf preserves int64 boundaries and -1 ten-byte varint" {
  let pb = @Otlp.OtlpSerialization::protobuf()
  assert_eq(pb.content_type(), "application/x-protobuf")

  let make_log_int = fn(val_json : @json.Json) -> @json.Json {
    @json.Json::object(
      Map([
        (
          "resourceLogs",
          @json.Json::array([
            @json.Json::object(
              Map([
                (
                  "resource",
                  @json.Json::object(
                    Map([
                      (
                        "attributes",
                        @json.Json::array([
                          @json.Json::object(
                            Map([
                              ("key", @json.Json::string("v")),
                              (
                                "value",
                                @json.Json::object(
                                  Map([("intValue", val_json)]),
                                ),
                              ),
                            ]),
                          ),
                        ]),
                      ),
                      ("droppedAttributesCount", @json.Json::number(0.0)),
                    ]),
                  ),
                ),
                ("scopeLogs", @json.Json::array([])),
              ]),
            ),
          ]),
        ),
      ]),
    )
  }

  let check_varint = fn(val_json : @json.Json, varint : Array[Int32]) raise {
    let body = pb.logs(make_log_int(val_json))
    guard body is BytesBody(bs, content_type="application/x-protobuf") else {
      fail("expected protobuf BytesBody")
    }
    let expected : Array[Int32] = [
      0x0a,
      varint.length() + 10,
      0x0a,
      varint.length() + 8,
      0x0a,
      varint.length() + 6,
      0x0a,
      0x01,
      0x76,
      0x12,
      varint.length() + 1,
      0x18,
    ]
    for b in varint {
      expected.push(b)
    }
    assert_eq(parity_bytes_to_ints(bs), expected)
  }

  // -9223372036854775808 (Int64 min)
  check_varint(@json.Json::string("-9223372036854775808"), [
    0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01,
  ])
  // 9223372036854775807 (Int64 max)
  check_varint(@json.Json::string("9223372036854775807"), [
    0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f,
  ])
  // -1 -> 10-byte two's-complement varint
  check_varint(@json.Json::string("-1"), [
    0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01,
  ])
}

///|
test "OtlpSerialization::protobuf encodes Summary metrics byte-for-byte matching Effect spec" {
  let pb = @Otlp.OtlpSerialization::protobuf()
  let payload = @json.Json::object(
    Map([
      (
        "resourceMetrics",
        @json.Json::array([
          @json.Json::object(
            Map([
              (
                "resource",
                @json.Json::object(
                  Map([
                    ("attributes", @json.Json::array([])),
                    ("droppedAttributesCount", @json.Json::number(0.0)),
                  ]),
                ),
              ),
              (
                "scopeMetrics",
                @json.Json::array([
                  @json.Json::object(
                    Map([
                      (
                        "scope",
                        @json.Json::object(
                          Map([("name", @json.Json::string("s"))]),
                        ),
                      ),
                      (
                        "metrics",
                        @json.Json::array([
                          @json.Json::object(
                            Map([
                              ("name", @json.Json::string("s")),
                              (
                                "summary",
                                @json.Json::object(
                                  Map([
                                    (
                                      "dataPoints",
                                      @json.Json::array([
                                        @json.Json::object(
                                          Map([
                                            (
                                              "attributes",
                                              @json.Json::array([]),
                                            ),
                                            (
                                              "startTimeUnixNano",
                                              @json.Json::string("1"),
                                            ),
                                            (
                                              "timeUnixNano",
                                              @json.Json::string("2"),
                                            ),
                                            ("count", @json.Json::number(3.0)),
                                            ("sum", @json.Json::number(6.0)),
                                            (
                                              "quantileValues",
                                              @json.Json::array([
                                                @json.Json::object(
                                                  Map([
                                                    (
                                                      "quantile",
                                                      @json.Json::number(0.5),
                                                    ),
                                                    (
                                                      "value",
                                                      @json.Json::number(2.0),
                                                    ),
                                                  ]),
                                                ),
                                              ]),
                                            ),
                                          ]),
                                        ),
                                      ]),
                                    ),
                                  ]),
                                ),
                              ),
                            ]),
                          ),
                        ]),
                      ),
                    ]),
                  ),
                ]),
              ),
            ]),
          ),
        ]),
      ),
    ]),
  )
  let body = pb.metrics(payload)
  guard body is BytesBody(bs, content_type="application/x-protobuf") else {
    fail("expected protobuf BytesBody")
  }
  let expected : Array[Int32] = [
    0x0a, 0x4a, // resource_metrics
     0x0a, 0x00, // resource
     0x12, 0x46, // scope_metrics
     0x0a, 0x03, 0x0a, 0x01, 0x73, // scope { name: "s" }
     0x12, 0x3f, // metrics
     0x0a, 0x01, 0x73, // name: "s"
     0x5a, 0x3a, // summary (field 11)
     0x0a, 0x38, // data_points
     0x11, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // start_time_unix_nano: 1
     0x19, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // time_unix_nano: 2
     0x21, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // count: 3
     0x29, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x18, 0x40, // sum: 6.0
     0x32, 0x12, // quantile_values
     0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xe0, 0x3f, // quantile: 0.5
     0x11, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, // value: 2.0
  ]
  assert_eq(parity_bytes_to_ints(bs), expected)
}

///|
test "OtlpSerialization::protobuf encodes traces and OtlpSerialization::json handles non-finite doubles" {
  let pb = @Otlp.OtlpSerialization::protobuf()
  let trace_payload = @json.Json::object(
    Map([
      (
        "resourceSpans",
        @json.Json::array([
          @json.Json::object(
            Map([
              (
                "resource",
                @Otlp.OtlpResource::make(service_name="pb-trace").to_otlp_json(),
              ),
              (
                "scopeSpans",
                @json.Json::array([
                  @json.Json::object(
                    Map([
                      (
                        "scope",
                        @json.Json::object(
                          Map([("name", @json.Json::string("pb"))]),
                        ),
                      ),
                      (
                        "spans",
                        @json.Json::array([
                          @json.Json::object(
                            Map([
                              (
                                "traceId",
                                @json.Json::string(
                                  "0102030405060708090a0b0c0d0e0f10",
                                ),
                              ),
                              ("spanId", @json.Json::string("0102030405060708")),
                              ("name", @json.Json::string("op")),
                              ("kind", @json.Json::number(1.0)),
                              ("startTimeUnixNano", @json.Json::string("100")),
                              ("endTimeUnixNano", @json.Json::string("200")),
                              ("attributes", @json.Json::array([])),
                              (
                                "droppedAttributesCount",
                                @json.Json::number(0.0),
                              ),
                              ("events", @json.Json::array([])),
                              ("droppedEventsCount", @json.Json::number(0.0)),
                              ("links", @json.Json::array([])),
                              ("droppedLinksCount", @json.Json::number(0.0)),
                              (
                                "status",
                                @json.Json::object(
                                  Map([("code", @json.Json::number(1.0))]),
                                ),
                              ),
                            ]),
                          ),
                        ]),
                      ),
                    ]),
                  ),
                ]),
              ),
            ]),
          ),
        ]),
      ),
    ]),
  )
  guard pb.traces(trace_payload)
    is BytesBody(tbs, content_type="application/x-protobuf") else {
    fail("expected protobuf traces BytesBody")
  }
  assert_true(tbs.length() > 30)

  // Non-finite doubles in OtlpAttributeValue::to_json
  assert_eq(
    @Otlp.OtlpAttributeValue::DoubleValue(0.0 / 0.0).to_json(),
    @json.Json::object(Map([("doubleValue", @json.Json::string("NaN"))])),
  )
  assert_eq(
    @Otlp.OtlpAttributeValue::DoubleValue(1.0 / 0.0).to_json(),
    @json.Json::object(Map([("doubleValue", @json.Json::string("Infinity"))])),
  )
  assert_eq(
    @Otlp.OtlpAttributeValue::DoubleValue(-1.0 / 0.0).to_json(),
    @json.Json::object(Map([("doubleValue", @json.Json::string("-Infinity"))])),
  )
}

///|
async test "Otlp::layer_from_config falls back to OTEL_EXPORTER_OTLP_HEADERS when signal headers is empty" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ParityCaptured] = []
  let client = parity_capture_client(captured)
  let provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_SERVICE_NAME", "hdr-fallback-svc"),
      ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://collector.example"),
      (
        "OTEL_EXPORTER_OTLP_HEADERS", "authorization=Bearer%20base-tok,x-comma=a%2Cb",
      ),
      ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", ""),
      ("OTEL_EXPORTER_OTLP_LOGS_HEADERS", "x-logs=only"),
      ("OTEL_LOGS_EXPORTER", "otlp"),
      ("OTEL_TRACES_EXPORTER", "otlp"),
    ][:],
  )
  let layer : @Layer.Layer[String] = @Otlp.Otlp::layer_from_config(
      logger_merge_with_existing=false,
      provider~,
      clock~,
    )
    .provide(client.layer())
    .provide(@Otlp.OtlpSerialization::layer_json())
  let (out, _) = @Layer.with_layer(layer, ctx => {
    ctx.get(@Otlp.OtlpLogger::tag()).unwrap().info("hi")
    let s = ctx.get(@Otlp.OtlpTracer::tag()).unwrap().start_span("t")
    s.end()
    ctx.get(@Otlp.OtlpFlusher::tag()).unwrap().flush()
    @Concurrent.Outcome::Success(())
  })
  assert_true(out is Success(_))
  let trace_req = parity_find_req(captured, "/v1/traces").unwrap()
  assert_eq(trace_req.headers.get("authorization"), Some("Bearer base-tok"))
  assert_eq(trace_req.headers.get("x-comma"), Some("a,b"))
  let log_req = parity_find_req(captured, "/v1/logs").unwrap()
  assert_eq(log_req.headers.get("x-logs"), Some("only"))
  assert_eq(log_req.headers.get("authorization"), None)
}

///|
async test "Otlp::layer_from_config merges explicit headers over env headers" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ParityCaptured] = []
  let client = parity_capture_client(captured)
  let provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_SERVICE_NAME", "hdr-merge-svc"),
      ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://collector.example"),
      ("OTEL_EXPORTER_OTLP_HEADERS", "x-shared=from-env,x-override=from-env"),
      ("OTEL_LOGS_EXPORTER", "otlp"),
    ][:],
  )
  let explicit = @Http.Headers::from_input(
    [("x-override", "from-explicit"), ("x-extra", "added")][:],
  )
  let layer : @Layer.Layer[String] = @Otlp.Otlp::layer_from_config(
      headers=explicit,
      logger_merge_with_existing=false,
      provider~,
      clock~,
    )
    .provide(client.layer())
    .provide(@Otlp.OtlpSerialization::layer_json())
  let (out, _) = @Layer.with_layer(layer, ctx => {
    ctx.get(@Otlp.OtlpLogger::tag()).unwrap().info("merged-hdr")
    ctx.get(@Otlp.OtlpFlusher::tag()).unwrap().flush()
    @Concurrent.Outcome::Success(())
  })
  assert_true(out is Success(_))
  let log_req = parity_find_req(captured, "/v1/logs").unwrap()
  assert_eq(log_req.headers.get("x-shared"), Some("from-env"))
  assert_eq(log_req.headers.get("x-override"), Some("from-explicit"))
  assert_eq(log_req.headers.get("x-extra"), Some("added"))
}

///|
async test "OtlpExporter appends versioned User-Agent to user-supplied User-Agent" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ParityCaptured] = []
  let client = parity_capture_client(captured)
  let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
    url="http://localhost:4318/v1/logs",
    label="UaTest",
    client~,
    headers=@Http.Headers::from_input([("UsEr-AgEnT", "my-app/1.0")][:]),
    clock~,
    body=_ => (@Http.HttpBody::empty(), () => ()),
  )
  exporter.push(1)
  exporter.flush()
  assert_eq(captured.length(), 1)
  assert_eq(
    captured[0].headers.get("user-agent"),
    Some(
      "my-app/1.0 OTel-OTLP-Exporter-MoonBit-UaTest/\{@Concurrent.version()}",
    ),
  )
  exporter.shutdown()
}

///|
async test "OtlpExporter allows an in-flight export to finish during shutdown within timeout" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let client = @Http.HttpClient::make(async fn(req, _scope) {
    ignore(started.succeed(()))
    ignore(release.wait())
    @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 200))
  })
  @async.with_task_group(tg => {
    let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
      url="http://localhost:4318/v1/logs",
      label="InFlightShutdown",
      client~,
      export_interval=@Concurrent.Duration::seconds(1L),
      max_batch_size=10,
      shutdown_timeout=@Concurrent.Duration::seconds(5L),
      clock~,
      group=tg,
      body=_ => (@Http.HttpBody::empty(), () => ()),
    )
    exporter.push(1)
    while tc.pending_count() == 0 {
      @async.pause()
    }
    ignore(tc.adjust(1_000L))
    ignore(started.wait())

    let shutdown_fiber : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork(tg, async fn() {
      exporter.shutdown()
      @Concurrent.Exit::succeed(())
    })
    @async.pause()
    assert_false(shutdown_fiber.is_done())
    ignore(release.succeed(()))
    ignore(shutdown_fiber.join())
    assert_eq(exporter.exported_batches(), 1L)
  })
}

///|
async test "OtlpExporter bounds shutdown waiting and interrupts hung in-flight HTTP requests" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let never_release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let interrupted_count : Ref[Int32] = { val: 0, }
  let client = @Http.HttpClient::make(async fn(req, _scope) {
    ignore(started.succeed(()))
    match never_release.wait() {
      ExitFailure(cause) if cause.has_interrupts() => {
        interrupted_count.val = interrupted_count.val + 1
        @Concurrent.Outcome::Interrupted(UserRequested("hung-cancelled"))
      }
      _ =>
        @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 200))
    }
  })
  @async.with_task_group(tg => {
    let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
      url="http://localhost:4318/v1/logs",
      label="HungShutdown",
      client~,
      // Only the shutdown timeout may be pending on the TestClock.
      request_timeout=@Concurrent.Duration::infinity(),
      export_interval=@Concurrent.Duration::hours(1L),
      max_batch_size=1,
      shutdown_timeout=@Concurrent.Duration::seconds(1L),
      clock~,
      group=tg,
      body=_ => (@Http.HttpBody::empty(), () => ()),
    )
    exporter.push(1)
    ignore(started.wait())
    let shutdown_fiber : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork(tg, async fn() {
      exporter.shutdown()
      @Concurrent.Exit::succeed(())
    })
    while tc.pending_count() == 0 {
      @async.pause()
    }
    assert_false(shutdown_fiber.is_done())
    ignore(tc.adjust(1_000L))
    ignore(shutdown_fiber.join())
    assert_eq(interrupted_count.val, 1)
    assert_true(exporter.is_closed())
  })
}

///|
async test "OtlpExporter exports remaining telemetry and waits for all concurrent requests on shutdown" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let started0 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let started1 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let rel0 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let rel1 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let idx : Ref[Int32] = { val: 0, }
  let batches : Array[Array[Int32]] = []
  let client = @Http.HttpClient::make(async fn(req, _scope) {
    let my_idx = idx.val
    idx.val = my_idx + 1
    if my_idx == 0 {
      ignore(started0.succeed(()))
      ignore(rel0.wait())
    } else {
      ignore(started1.succeed(()))
      ignore(rel1.wait())
    }
    @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 200))
  })
  @async.with_task_group(tg => {
    let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
      url="http://localhost:4318/v1/logs",
      label="ConcurrentShutdown",
      client~,
      export_interval=@Concurrent.Duration::hours(1L),
      max_batch_size=2,
      shutdown_timeout=@Concurrent.Duration::seconds(5L),
      clock~,
      group=tg,
      body=items => {
        batches.push(items.to_owned())
        (@Http.HttpBody::empty(), () => ())
      },
    )
    exporter.push(1)
    exporter.push(2)
    ignore(started0.wait())
    exporter.push(3)
    let shutdown_fiber : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork(tg, async fn() {
      exporter.shutdown()
      @Concurrent.Exit::succeed(())
    })
    ignore(started1.wait())
    assert_eq(batches, [[1, 2], [3]])
    ignore(rel0.succeed(()))
    @async.pause()
    assert_false(shutdown_fiber.is_done())
    ignore(rel1.succeed(()))
    ignore(shutdown_fiber.join())
    assert_eq(exporter.exported_batches(), 2L)
    assert_eq(exporter.exported_items(), 3L)
  })
}

///|
async test "OtlpMetrics strips trailing +Infinity from explicitBounds and computes exact bucketCounts" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ParityCaptured] = []
  let client = parity_capture_client(captured)
  let reg = @Observe.MetricRegistry::new()
  let hist = reg.histogram("inf_bounds_hist", [100.0, 200.0, 1.0 / 0.0][:])
  hist.observe(50.0)
  hist.observe(500.0)
  let om = @Otlp.OtlpMetrics::make(
    url="http://localhost:4318/v1/metrics",
    client~,
    registry=reg,
    service_name="bounds-svc",
    clock~,
  )
  om.flush()
  assert_eq(captured.length(), 1)
  om.shutdown()
  let parsed = @json.parse(@utf8.decode(captured[0].body))
  let txt = parsed.stringify()
  assert_true(txt.contains("\"explicitBounds\":[100,200]"))
  assert_false(txt.contains("\"Infinity\""))
  // counts are JSON numbers, as Effect writes them
  assert_true(txt.contains("\"bucketCounts\":[1,0,1]"))
}

///|
test "PrometheusMetrics writes a single +Inf bucket when boundaries end with Infinity" {
  let reg = @Observe.MetricRegistry::new()
  let hist = reg.histogram("linear_histogram", [100.0, 200.0, 1.0 / 0.0][:])
  hist.observe(50.0)
  hist.observe(500.0)
  let output = @Otlp.PrometheusMetrics::format_unsafe(reg)
  let bucket_lines : Array[String] = []
  for line in output.split("\n") {
    let s = line.to_owned()
    if s.has_prefix("linear_histogram_bucket") {
      bucket_lines.push(s)
    }
  }
  assert_eq(bucket_lines, [
    "linear_histogram_bucket{le=\"100\"} 1", "linear_histogram_bucket{le=\"200\"} 1",
    "linear_histogram_bucket{le=\"+Inf\"} 2",
  ])
}

///|
test "PrometheusMetrics unified format without mapper formats +Inf, -Inf, NaN, Frequency key, and label ordering" {
  let reg = @Observe.MetricRegistry::new()
  reg.gauge("nan_gauge", description="NaN gauge").set(0.0 / 0.0)
  reg.gauge("inf_gauge", description="Pos inf").set(1.0 / 0.0)
  reg.gauge("neg_inf_gauge", description="Neg inf").set(-1.0 / 0.0)

  let hist = reg.histogram(
    "labeled_histogram",
    [100.0, 500.0][:],
    labels=[("service", "api")][:],
    description="Histogram with labels",
  )
  hist.observe(250.0)

  let sum = reg.summary(
    "labeled_summary",
    labels=[("service", "api")][:],
    quantiles=[0.5, 0.9][:],
    description="Summary with labels",
  )
  sum.observe(10.0)
  sum.observe(20.0)

  let freq = reg.frequency(
    "labeled_frequency",
    labels=[("service", "api")][:],
    description="Frequency with labels",
  )
  freq.record("200")
  freq.record("200")
  freq.record("404")

  let output = @Otlp.PrometheusMetrics::format_unsafe(reg)
  assert_true(output.contains("nan_gauge NaN"))
  assert_true(output.contains("inf_gauge +Inf"))
  assert_true(output.contains("neg_inf_gauge -Inf"))
  assert_true(
    output.contains("labeled_histogram_bucket{service=\"api\",le=\"100\"} 0"),
  )
  assert_true(
    output.contains("labeled_histogram_bucket{service=\"api\",le=\"500\"} 1"),
  )
  assert_true(
    output.contains("labeled_histogram_bucket{service=\"api\",le=\"+Inf\"} 1"),
  )
  assert_true(
    output.contains("labeled_summary{service=\"api\",quantile=\"0.5\"}"),
  )
  assert_true(
    output.contains("labeled_summary{service=\"api\",quantile=\"0.9\"}"),
  )
  assert_true(output.contains("# TYPE labeled_frequency counter"))
  assert_true(
    output.contains("labeled_frequency{service=\"api\",key=\"200\"} 2"),
  )
  assert_true(
    output.contains("labeled_frequency{service=\"api\",key=\"404\"} 1"),
  )
}

///|
test "PrometheusMetrics unified format without mapper sanitizes names and escapes HELP and label values" {
  let reg = @Observe.MetricRegistry::new()
  reg.counter("metric-with-dashes.and.dots", description="Special chars").inc()
  reg.counter("123_metric", description="Leading digit").inc()
  reg.counter("multi___under--scores", description="Collapse").inc()
  reg
  .counter(
    "escape_test",
    labels=[
        ("path", "/api/users\"quoted\""),
        ("message", "line1\nline2"),
        ("win", "C:\\Users\\test"),
      ][:],
    description="Line 1\nLine 2 with\\backslash",
  )
  .inc()

  let output = @Otlp.PrometheusMetrics::format_unsafe(reg)
  assert_true(output.contains("metric_with_dashes_and_dots 1"))
  assert_true(output.contains("_123_metric 1"))
  assert_true(output.contains("multi_under_scores 1"))
  assert_true(
    output.contains("# HELP escape_test Line 1\\nLine 2 with\\\\backslash"),
  )
  assert_true(output.contains("path=\"/api/users\\\"quoted\\\"\""))
  assert_true(output.contains("message=\"line1\\nline2\""))
  assert_true(output.contains("win=\"C:\\\\Users\\\\test\""))
  assert_true(output.has_suffix("\n"))
}

///|
test "PrometheusMetrics::format from Context without mapper uses unified formatter" {
  let reg = @Observe.MetricRegistry::new()
  reg.counter("123_ctx_metric", description="From ctx\nline2").inc()
  reg.gauge("ctx_inf").set(1.0 / 0.0)
  let ctx = @Layer.Context::make(@Otlp.OtlpMetrics::tag(), reg)
  let output = @Otlp.PrometheusMetrics::format(ctx)
  assert_true(output.contains("# HELP _123_ctx_metric From ctx\\nline2"))
  assert_true(output.contains("_123_ctx_metric 1"))
  assert_true(output.contains("ctx_inf +Inf"))
}
