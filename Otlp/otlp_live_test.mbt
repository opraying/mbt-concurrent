///|
struct LiveCollectorRecord {
  path : String
  content_type : String?
  content_encoding : String?
  body : Bytes
}

///|
fn[A, E] otlp_live_expect_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome in otlp_live_test")
  }
}

///|
async test "Otlp/live loopback: Exporter (Protobuf+gzip & JSON) -> OtlpProxy -> Mock Collector + 413/415/504" {
  let received : Array[LiveCollectorRecord] = []
  let stall_collector : Ref[Bool] = { val: false, }

  let record_handler : async (@Http.HttpServerRequest) -> @Concurrent.Outcome[
    @Http.HttpServerResponse,
    @Http.HttpServerError,
  ] = async fn(req) {
    if stall_collector.val {
      let _ = @async.handle_cancellation(() => @async.sleep(30_000))
      return Success(@Http.HttpServerResponse::empty(status=200))
    }
    let body = match req.bytes() {
      Success(b) => b
      Failure(err) => return Failure(err)
      FailureWithCleanup(err, c) => return FailureWithCleanup(err, c)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
    received.push({
      path: req.url,
      content_type: req.headers.get("content-type"),
      content_encoding: req.headers.get("content-encoding"),
      body,
    })
    Success(
      @Http.HttpServerResponse::json({ "partialSuccess": {} }, status=200),
    )
  }

  let collector_router = @Http.HttpRouter::empty()
    .post("/v1/traces", record_handler)
    .post("/v1/metrics", record_handler)
    .post("/v1/logs", record_handler)

  let outer_outcome = @Http.HttpServer::with_live(
    collector_router.to_http_app(),
    host="127.0.0.1",
    port=0,
    async fn(collector_addr) {
      let collector_url = collector_addr.url()
      let proxy_router = @Otlp.OtlpProxy::make(
        @Http.HttpClient::live(),
        url=collector_url,
        max_body_size=64L * 1024L,
        timeout=@Concurrent.Duration::millis(2000L),
      )

      let inner_outcome = @Http.HttpServer::with_live(
        proxy_router.to_http_app(),
        host="127.0.0.1",
        port=0,
        async fn(proxy_addr) {
          let proxy_url = proxy_addr.url()
          let live_client = @Http.HttpClient::live()
          let long_service = "wave6-live-otlp-service-with-plenty-of-compressible-entropy-payload-0123456789"

          // 1. Protobuf + gzip export of real Tracer spans, MetricRegistry metrics, and Logger logs
          let pb_tracer_obs = @Observe.Tracer::new()
          let pb_registry = @Observe.MetricRegistry::new()
          let pb_tracer = @Otlp.OtlpTracer::make(
            url="\{proxy_url}/v1/traces",
            client=live_client,
            tracer=pb_tracer_obs,
            service_name=long_service,
            serialization=@Otlp.OtlpSerialization::protobuf(),
            compression="gzip",
            export_interval=@Concurrent.Duration::hours(1L),
          )
          let pb_metrics = @Otlp.OtlpMetrics::make(
            url="\{proxy_url}/v1/metrics",
            client=live_client,
            registry=pb_registry,
            service_name=long_service,
            serialization=@Otlp.OtlpSerialization::protobuf(),
            compression="gzip",
            export_interval=@Concurrent.Duration::hours(1L),
          )
          let pb_logger = @Otlp.OtlpLogger::make(
            url="\{proxy_url}/v1/logs",
            client=live_client,
            service_name=long_service,
            serialization=@Otlp.OtlpSerialization::protobuf(),
            compression="gzip",
            export_interval=@Concurrent.Duration::hours(1L),
          )

          let span = pb_tracer_obs.start_span("live.checkout")
          span.set_attribute("order.id", "ord-1001")
          span.end()
          pb_registry.counter("live_requests_total").inc(delta=3.0)
          pb_logger.logger().info("live checkout completed")

          pb_tracer.flush()
          pb_metrics.flush()
          pb_logger.flush()

          assert_eq(received.length(), 3)
          assert_eq(received[0].path, "/v1/traces")
          assert_eq(received[0].content_type, Some("application/x-protobuf"))
          assert_eq(received[0].content_encoding, Some("gzip"))
          let pb_trace_raw = @gzip.decompress(received[0].body[:])
          assert_true(pb_trace_raw.length() > 0)

          assert_eq(received[1].path, "/v1/metrics")
          assert_eq(received[1].content_type, Some("application/x-protobuf"))
          assert_eq(received[1].content_encoding, Some("gzip"))
          let pb_metrics_raw = @gzip.decompress(received[1].body[:])
          assert_true(pb_metrics_raw.length() > 0)

          assert_eq(received[2].path, "/v1/logs")
          assert_eq(received[2].content_type, Some("application/x-protobuf"))
          assert_eq(received[2].content_encoding, Some("gzip"))
          let pb_logs_raw = @gzip.decompress(received[2].body[:])
          assert_true(pb_logs_raw.length() > 0)

          // 2. JSON export (uncompressed) of real Tracer, Metrics, and Logs
          let json_tracer_obs = @Observe.Tracer::new()
          let json_registry = @Observe.MetricRegistry::new()
          let json_tracer = @Otlp.OtlpTracer::make(
            url="\{proxy_url}/v1/traces",
            client=live_client,
            tracer=json_tracer_obs,
            service_name="wave6-json-svc",
            serialization=@Otlp.OtlpSerialization::json(),
            export_interval=@Concurrent.Duration::hours(1L),
          )
          let json_metrics = @Otlp.OtlpMetrics::make(
            url="\{proxy_url}/v1/metrics",
            client=live_client,
            registry=json_registry,
            service_name="wave6-json-svc",
            serialization=@Otlp.OtlpSerialization::json(),
            export_interval=@Concurrent.Duration::hours(1L),
          )
          let json_logger = @Otlp.OtlpLogger::make(
            url="\{proxy_url}/v1/logs",
            client=live_client,
            service_name="wave6-json-svc",
            serialization=@Otlp.OtlpSerialization::json(),
            export_interval=@Concurrent.Duration::hours(1L),
          )

          let jspan = json_tracer_obs.start_span("json.op")
          jspan.end()
          json_registry.counter("json_counter").inc()
          json_logger.logger().warn("json log line")

          json_tracer.flush()
          json_metrics.flush()
          json_logger.flush()

          assert_eq(received.length(), 6)
          assert_eq(received[3].path, "/v1/traces")
          assert_eq(received[3].content_type, Some("application/json"))
          assert_eq(received[3].content_encoding, None)
          assert_true(@utf8.decode(received[3].body).contains("json.op"))

          assert_eq(received[4].path, "/v1/metrics")
          assert_eq(received[4].content_type, Some("application/json"))
          assert_true(@utf8.decode(received[4].body).contains("json_counter"))

          assert_eq(received[5].path, "/v1/logs")
          assert_eq(received[5].content_type, Some("application/json"))
          assert_true(@utf8.decode(received[5].body).contains("json log line"))

          // 3. Live OtlpProxy fault injection: 413 on >64 KiB body
          let oversize = Bytes::from_array(Array::make(65 * 1024, b'x')[:])
          let r413 = otlp_live_expect_ok(
            live_client.execute(
              @Http.HttpClientRequest::post("\{proxy_url}/v1/traces").body_uint8_array(
                oversize,
                content_type="application/x-protobuf",
              ),
            ),
          )
          assert_eq(r413.status, 413)

          // 4. Live OtlpProxy fault injection: 415 on text/plain
          let r415 = otlp_live_expect_ok(
            live_client.execute(
              @Http.HttpClientRequest::post("\{proxy_url}/v1/logs").body_text(
                "plain text",
                content_type="text/plain",
              ),
            ),
          )
          assert_eq(r415.status, 415)

          // 5. Live OtlpProxy fault injection: 504 when upstream collector stalls past the 2s timeout
          stall_collector.val = true
          let r504 = otlp_live_expect_ok(
            live_client.execute(
              @Http.HttpClientRequest::post("\{proxy_url}/v1/traces").body_text(
                "{}",
                content_type="application/json",
              ),
            ),
          )
          stall_collector.val = false
          assert_eq(r504.status, 504)

          Success(())
        },
      )
      assert_true(inner_outcome is Success(_))
      Success(())
    },
  )
  assert_true(outer_outcome is Success(_))
}
