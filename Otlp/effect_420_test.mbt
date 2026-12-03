///|
async test "Otlp 4.2.0: OtlpTracer honors sampled=false while propagating valid trace context (1741c944)" {
  let exported_batches : Array[String] = []
  let mock_client = @Http.HttpClient::make((req, _scope) => {
    match req.body {
      BytesBody(b, ..) => exported_batches.push(@utf8.decode_lossy(b[:]))
      _ => ()
    }
    Success(@Http.HttpClientResponse::make(req, 200))
  })
  let otlp = @Otlp.OtlpTracer::make(
    url="http://otlp.local/v1/traces",
    client=mock_client,
    service_name="svc",
  )
  let tr = otlp.tracer()
  let unsampled_root = tr.start_span("unsampled-root", sampled=false)
  assert_false(unsampled_root.sampled())
  assert_true(unsampled_root.to_traceparent().has_suffix("-00"))
  let unsampled_child = tr.start_span("unsampled-child", parent=unsampled_root)
  assert_false(unsampled_child.sampled())
  assert_eq(unsampled_child.trace_id(), unsampled_root.trace_id())
  assert_true(unsampled_child.span_id() != unsampled_root.span_id())
  unsampled_child.end()
  unsampled_root.end()
  let sampled = tr.start_span("default-sampled")
  assert_true(sampled.sampled())
  sampled.end()
  otlp.flush()
  assert_eq(exported_batches.length(), 1)
  assert_true(exported_batches[0].contains("default-sampled"))
  assert_false(exported_batches[0].contains("unsampled-root"))
  assert_false(exported_batches[0].contains("unsampled-child"))
}
