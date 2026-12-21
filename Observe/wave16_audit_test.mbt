///|
test "wave16 MetricRegistry::to_otlp_json skips +Inf in explicitBounds and matches bucketCounts length" {
  let reg = @Observe.MetricRegistry::new()
  let h = reg.histogram("lat_ms", [10.0, 50.0, 1.0 / 0.0][:])
  h.observe(5.0)
  h.observe(25.0)
  h.observe(100.0)
  let raw = reg.to_otlp_json(service_name="wave16")
  assert_false(raw.contains("Infinity"))
  let parsed = @json.parse(raw) catch {
    err => fail("OTLP JSON must be valid JSON: \{err}")
  }
  match parsed {
    Object(root) =>
      match root.get("resourceMetrics") {
        Some(Array([Object(rm)])) =>
          match rm.get("scopeMetrics") {
            Some(Array([Object(sm)])) =>
              match sm.get("metrics") {
                Some(Array([Object(m)])) =>
                  match m.get("histogram") {
                    Some(Object(hist)) =>
                      match hist.get("dataPoints") {
                        Some(Array([Object(dp)])) => {
                          let bounds = match dp.get("explicitBounds") {
                            Some(Array(a)) => a
                            _ => fail("missing explicitBounds")
                          }
                          let counts = match dp.get("bucketCounts") {
                            Some(Array(a)) => a
                            _ => fail("missing bucketCounts")
                          }
                          assert_eq(bounds.length(), 2)
                          assert_eq(counts.length(), bounds.length() + 1)
                          assert_eq(counts, [
                            @json.Json::string("1"),
                            @json.Json::string("1"),
                            @json.Json::string("1"),
                          ])
                        }
                        _ => fail("missing dataPoints")
                      }
                    _ => fail("missing histogram")
                  }
                _ => fail("missing metrics")
              }
            _ => fail("missing scopeMetrics")
          }
        _ => fail("missing resourceMetrics")
      }
    _ => fail("expected JSON object")
  }
}
