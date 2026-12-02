///|
/// Oracle (effect@4.1.7, `Metric.counter("x")` and `Metric.gauge("x")` in one
/// registry, updated with 3, 7, then 2 on the counter):
/// `[{"count":5,"incremental":false},{"value":7},2,["Counter:x","Gauge:x"]]`.
test "MetricRegistry: a different metric kind under the same name and labels never replaces a metric" {
  let reg = @Observe.MetricRegistry::new()
  let c = reg.counter("x")
  c.inc(delta=3.0)
  let g = reg.gauge("x")
  g.set(7.0)
  c.inc(delta=2.0)
  // regression: registering the gauge silently replaced the counter
  assert_eq(c.value(), 5.0)
  assert_eq(reg.counter("x").value(), 5.0)
  assert_eq(reg.gauge("x").value(), 7.0)
  assert_eq(reg.snapshot().length(), 2)
  // the same holds with labels and for every other kind
  let labels = [("route", "/a")]
  let lc = reg.counter("y", labels=labels[:])
  lc.inc()
  ignore(reg.histogram("y", [1.0, 2.0][:], labels=labels[:]))
  ignore(reg.summary("y", labels=labels[:]))
  ignore(reg.frequency("y", labels=labels[:]))
  ignore(reg.gauge("y", labels=labels[:]))
  assert_eq(reg.counter("y", labels=labels[:]).value(), 1.0)
  assert_eq(reg.counter_is_incremental("y", labels=labels[:]), Some(false))
  assert_eq(reg.snapshot().length(), 7)
  // remove drops every kind registered under the name and labels
  assert_true(reg.remove("y", labels=labels[:]))
  assert_false(reg.remove("y", labels=labels[:]))
  assert_eq(reg.snapshot().length(), 2)
  assert_eq(reg.counter_is_incremental("y", labels=labels[:]), None)
}
