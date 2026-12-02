///|
async test "RequestResolver::with_span traces flushed batches with batch_size and custom attributes" {
  let tracer = @Observe.Tracer::new()
  let base : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::from_function_batched(fn(
      keys,
    ) {
      let out : Array[Int32] = []
      for k in keys {
        out.push(k * 10)
      }
      out
    },
  )
  let traced = base.with_span(
    tracer,
    "users.fetch_batch",
    attributes=[("service", "users")][:],
  )
  let exits = traced.request_all([1, 2, 3][:])
  assert_eq(exits.length(), 3)
  assert_eq(exits[0], @Concurrent.Exit::succeed(10))
  assert_eq(exits[1], @Concurrent.Exit::succeed(20))
  assert_eq(exits[2], @Concurrent.Exit::succeed(30))
  assert_eq(tracer.active_span_count(), 0)

  let spans = tracer.completed_spans()
  assert_eq(spans.length(), 1)
  assert_eq(spans[0].name, "users.fetch_batch")
  assert_eq(spans[0].kind, @Observe.SpanKind::Client)
  assert_true(spans[0].attributes.contains(("service", "users")))
  assert_true(spans[0].attributes.contains(("request.batch_size", "3")))
}
