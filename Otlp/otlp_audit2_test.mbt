// Second audit pass over Otlp: flusher registration and scope cleanup,
// layer_flusher reuse, an explicitly driven run_loop, exporter accessors,
// OtlpMetrics accessors and unknown_to_attribute_value.

///|
fn audit2_counting_client(posts : Ref[Int32]) -> @Http.HttpClient {
  @Http.HttpClient::make((req, _scope) => {
    posts.val = posts.val + 1
    @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 200))
  })
}

///|
async test "OtlpFlusher.register: flush runs every entry and scope close unregisters" {
  let flusher = @Otlp.OtlpFlusher::new()
  let calls : Array[String] = []
  let scope = @Async.AsyncScope::new()
  assert_eq(flusher.register(() => calls.push("scoped"), scope~), Ok(()))
  assert_eq(flusher.register(() => calls.push("global")), Ok(()))
  assert_eq(flusher.size(), 2)
  flusher.flush()
  calls.sort()
  assert_eq(calls, ["global", "scoped"])
  // Closing the scope removes only the scoped entry.
  let failures = scope.close_sequential(Succeeded, 1000)
  assert_eq(failures.length(), 0)
  assert_eq(flusher.size(), 1)
  calls.clear()
  flusher.flush()
  assert_eq(calls, ["global"])
  // Registering against a closed scope fails and leaves nothing behind.
  match flusher.register(() => calls.push("late"), scope~) {
    Err(_) => ()
    Ok(_) => fail("register on a closed scope must fail")
  }
  assert_eq(flusher.size(), 1)
  // Flushing an empty flusher is a no-op.
  @Otlp.OtlpFlusher::new().flush()
}

///|
async test "OtlpExporter.layer_flusher: reuses an upstream flusher or creates a fresh one" {
  let upstream = @Otlp.OtlpFlusher::new()
  ignore(upstream.register(() => ()))
  let reuse : @Layer.Layer[String] = @Otlp.OtlpExporter::layer_flusher().provide(
    @Layer.Layer::succeed(@Otlp.OtlpFlusher::tag(), upstream),
  )
  let (out, _) = @Layer.with_layer(reuse, ctx => {
    match ctx.get(@Otlp.OtlpFlusher::tag()) {
      Some(f) => Success(physical_equal(f, upstream))
      None => Failure("missing flusher")
    }
  })
  assert_eq(out, Success(true))
  let fresh : @Layer.Layer[String] = @Otlp.OtlpExporter::layer_flusher()
  let (out2, _) = @Layer.with_layer(fresh, ctx => {
    match ctx.get(@Otlp.OtlpFlusher::tag()) {
      Some(f) => Success(f.size())
      None => Failure("missing flusher")
    }
  })
  assert_eq(out2, Success(0))
}

///|
async test "OtlpExporter.run_loop: exports on the TestClock interval and stops on shutdown" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let posts : Ref[Int32] = { val: 0, }
  let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
    url="http://collector.local/v1/custom",
    label="Audit",
    client=audit2_counting_client(posts),
    export_interval=@Concurrent.Duration::seconds(5L),
    max_batch_size=10,
    clock~,
    body=items => (@Http.HttpBody::text(items.length().to_string()), () => ()),
  )
  assert_eq(exporter.label(), "Audit")
  assert_eq(exporter.url(), "http://collector.local/v1/custom")
  @async.with_task_group(group => {
    let loop_task = group.spawn(() => exporter.run_loop())
    exporter.push(1)
    exporter.push(2)
    for _ in 0..<200 {
      if tc.pending_count() > 0 {
        break
      }
      ignore(@Async.yield_now())
    }
    // Nothing is exported before the interval elapses.
    assert_eq(posts.val, 0)
    assert_eq(exporter.pending_count(), 2)
    ignore(tc.adjust(5000L))
    for _ in 0..<200 {
      if exporter.exported_batches() == 1L {
        break
      }
      ignore(@Async.yield_now())
    }
    assert_eq(posts.val, 1)
    assert_eq(exporter.exported_items(), 2L)
    assert_eq(exporter.exported_batches(), 1L)
    exporter.shutdown()
    loop_task.wait()
  })
  assert_true(exporter.is_closed())
  // Pushing after shutdown is dropped, not exported.
  exporter.push(3)
  assert_eq(exporter.pending_count(), 0)
  assert_eq(posts.val, 1)
}

///|
async test "OtlpMetrics: registry and temporality accessors" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let posts : Ref[Int32] = { val: 0, }
  let registry = @Observe.MetricRegistry::new()
  let delta = @Otlp.OtlpMetrics::make(
    url="http://localhost:4318/v1/metrics",
    client=audit2_counting_client(posts),
    registry~,
    temporality=Delta,
    export_interval=@Concurrent.Duration::hours(1L),
    clock~,
  )
  assert_true(physical_equal(delta.registry(), registry))
  assert_eq(delta.temporality(), Delta)
  delta.shutdown()
  let default = @Otlp.OtlpMetrics::make(
    url="http://localhost:4318/v1/metrics",
    client=audit2_counting_client(posts),
    export_interval=@Concurrent.Duration::hours(1L),
    clock~,
  )
  assert_eq(default.temporality(), Cumulative)
  assert_false(physical_equal(default.registry(), registry))
  default.shutdown()
}

///|
test "OtlpResource.unknown_to_attribute_value mirrors Effect's conversion" {
  let conv = @Otlp.OtlpResource::unknown_to_attribute_value
  assert_eq(conv(Json::string("s")), StringValue("s"))
  assert_eq(conv(Json::boolean(true)), BoolValue(true))
  assert_eq(conv(Json::boolean(false)), BoolValue(false))
  assert_eq(conv(Json::null()), StringValue("null"))
  assert_eq(conv(Json::number(42.0)), IntValue(42L))
  assert_eq(conv(Json::number(-0.5)), DoubleValue(-0.5))
  // Integers outside the signed 64-bit range fall back to doubleValue.
  assert_eq(
    conv(Json::number(9223372036854775808.0)),
    DoubleValue(9223372036854775808.0),
  )
  assert_eq(
    conv(Json::number(-9223372036854775808.0)),
    IntValue(-9223372036854775808L),
  )
  assert_eq(conv(Json::number(1.0 / 0.0)), DoubleValue(1.0 / 0.0))
  assert_eq(
    conv([1, "a", [true]]),
    ArrayValue([IntValue(1L), StringValue("a"), ArrayValue([BoolValue(true)])]),
  )
  match conv({ "k": 1 }) {
    KvListValue(kvs) => assert_eq(kvs.map(kv => kv.key), ["k"])
    other => fail("expected kvlist, got \{other}")
  }
}
