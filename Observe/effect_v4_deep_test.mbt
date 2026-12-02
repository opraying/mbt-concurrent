///|
test "Effect v4 Logger: batched periodic TestClock timer and Scope finalizer flush" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let scope = @Concurrent.Scope::new()
  let batches : Array[Array[String]] = []
  let (logger, _flush_now) = @Observe.Logger::batched(
    entries => {
      let msgs : Array[String] = []
      for e in entries {
        msgs.push(e.message)
      }
      batches.push(msgs)
    },
    max_batch_size=10,
    flush_interval_ms=100L,
    test_clock=tc,
    scope~,
  )

  assert_eq(tc.pending_count(), 1)
  logger.info("a")
  logger.info("b")
  assert_eq(batches, [])

  // Periodic timer fires at +100ms without needing another log call!
  ignore(tc.adjust(100L))
  assert_eq(batches, [["a", "b"]])
  assert_eq(tc.pending_count(), 1)

  // Quiet interval produces no empty batch
  ignore(tc.adjust(100L))
  assert_eq(batches, [["a", "b"]])

  // Buffer another entry, then close scope -> finalizer drains remainder and cancels timer
  logger.info("final-entry")
  assert_eq(batches, [["a", "b"]])
  let cfs = scope.close_sequential(
    Succeeded,
    @Concurrent.CancelToken::new(),
    tc.as_clock(),
    1000L,
  )
  assert_true(cfs.is_empty())
  assert_eq(batches, [["a", "b"], ["final-entry"]])
  assert_eq(tc.pending_count(), 0)
}

///|
async test "Effect v4 Logger: batched periodic TaskGroup timer and Scope finalizer flush" {
  let scope = @Concurrent.Scope::new()
  let batches : Array[Array[String]] = []
  @async.with_task_group(group => {
    let (logger, _flush_now) = @Observe.Logger::batched(
      entries => {
        let msgs : Array[String] = []
        for e in entries {
          msgs.push(e.message)
        }
        batches.push(msgs)
      },
      max_batch_size=10,
      flush_interval_ms=15L,
      scope~,
      group~,
    )
    logger.info("t1")
    // wait for the 15ms periodic flush; poll so a loaded machine cannot race it
    let mut waited = 0
    while batches.is_empty() && waited < 2000 {
      @async.sleep(5)
      waited = waited + 5
    }
    assert_eq(batches, [["t1"]])
    logger.info("t2")
    let cfs = scope.close_sequential(
      Succeeded,
      @Concurrent.CancelToken::new(),
      @Concurrent.Clock::fake(),
      1000L,
    )
    assert_true(cfs.is_empty())
  })
  assert_eq(batches, [["t1"], ["t2"]])
}

///|
test "Effect v4 Logger: combine isolates sibling base_annotations without leaking across children" {
  let (log_a, buf_a) = @Observe.Logger::in_memory()
  let (log_b, buf_b) = @Observe.Logger::in_memory()

  let child_a = log_a.with_annotations([("sink", "a"), ("secret_a", "1")][:])
  let child_b = log_b.with_annotations([("sink", "b"), ("secret_b", "2")][:])
  let combined = child_a
    .combine(child_b)
    .with_annotations([("shared", "yes")][:])

  combined.info("hello", annotations=[("req", "42")][:])

  let entries_a = buf_a.entries()
  let entries_b = buf_b.entries()
  assert_eq(entries_a.length(), 1)
  assert_eq(entries_b.length(), 1)
  assert_eq(entries_a[0].annotations, [
    ("sink", "a"),
    ("secret_a", "1"),
    ("shared", "yes"),
    ("req", "42"),
  ])
  assert_eq(entries_b[0].annotations, [
    ("sink", "b"),
    ("secret_b", "2"),
    ("shared", "yes"),
    ("req", "42"),
  ])
}

///|
test "Effect v4 Logger: nested combine with filter_min_level keeps sibling annotations isolated" {
  let (log_a, buf_a) = @Observe.Logger::in_memory()
  let (log_b, buf_b) = @Observe.Logger::in_memory()

  let a = log_a
    .with_annotations([("lane", "warn-only")][:])
    .filter_min_level(Warn)
  let b = log_b.with_annotations([("lane", "all")][:])
  let combined = a.combine(b)

  combined.info("info-msg")
  combined.warn("warn-msg")

  assert_eq(buf_a.entries().length(), 1)
  assert_eq(buf_a.entries()[0].annotations, [("lane", "warn-only")])
  assert_eq(buf_b.entries().length(), 2)
  assert_eq(buf_b.entries()[0].annotations, [("lane", "all")])
  assert_eq(buf_b.entries()[1].annotations, [("lane", "all")])
}

///|
test "Effect v4 Tracer: root=true overrides parent span and starts fresh sampled root trace" {
  let tracer = @Observe.Tracer::new()
  let parent = tracer.start_span("B")
  let child = tracer.start_span("A-child", parent~)
  let root_span = tracer.start_span("A-root", parent~, root=true)

  assert_eq(child.parent_span_id(), Some(parent.span_id()))
  assert_eq(child.trace_id(), parent.trace_id())

  assert_eq(root_span.parent_span_id(), None)
  assert_true(root_span.trace_id() != parent.trace_id())
  assert_true(root_span.sampled())

  child.end()
  root_span.end()
  parent.end()
  assert_eq(tracer.completed_spans().length(), 3)
}

///|
test "Effect v4 Tracer: honors external parent.sampled=false and propagates unsampled flag" {
  let tracer = @Observe.Tracer::new()
  let ended_snaps : Array[@Observe.SpanSnapshot] = []
  tracer.on_span_end(snap => ended_snaps.push(snap))

  let unsampled_ext = @Observe.ExternalSpan::from_traceparent(
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00",
  ).unwrap()
  assert_false(unsampled_ext.sampled)

  let span = tracer.start_span_with_external_parent("handler", unsampled_ext)
  assert_false(span.sampled())
  assert_eq(span.trace_id(), "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_eq(span.parent_span_id(), Some("00f067aa0ba902b7"))
  assert_true(span.to_traceparent().has_suffix("-00"))

  // Child of unsampled span inherits sampled=false
  let child = tracer.start_span("db.query", parent=span)
  assert_false(child.sampled())
  assert_true(child.to_traceparent().has_suffix("-00"))

  // Explicit root=true breaks away from unsampled parent and starts sampled root
  let detached_root = tracer.start_span("bg.job", parent=span, root=true)
  assert_true(detached_root.sampled())
  assert_eq(detached_root.parent_span_id(), None)
  assert_true(detached_root.trace_id() != span.trace_id())

  child.end()
  span.end()
  detached_root.end()

  assert_eq(tracer.active_span_count(), 0)
  // Unsampled spans are NOT recorded to completed_spans or listeners; sampled root IS recorded
  assert_eq(tracer.completed_spans().length(), 1)
  assert_eq(tracer.completed_spans()[0].name, "bg.job")
  assert_eq(ended_snaps.length(), 1)
  assert_false(span.snapshot().sampled)
}

///|
test "Effect v4 Tracer: start_span_with_external_parent honors root=true" {
  let tracer = @Observe.Tracer::new()
  let ext = @Observe.Tracer::external_span(
    trace_id="4bf92f3577b34da6a3ce929d0e0e4736",
    span_id="00f067aa0ba902b7",
    sampled=false,
  )
  let root_span = tracer.start_span_with_external_parent(
    "fresh-root",
    ext,
    root=true,
  )
  assert_eq(root_span.parent_span_id(), None)
  assert_true(root_span.trace_id() != ext.trace_id)
  assert_true(root_span.sampled())
  root_span.end()
  assert_eq(tracer.completed_spans().length(), 1)
}

///|
async test "Effect v4 Tracer: with_span_async and with_span_sync honor root=true and sampled" {
  let tracer = @Observe.Tracer::new()
  let outer = tracer.start_span("outer", sampled=false)
  assert_false(outer.sampled())

  let sync_res = tracer.with_span_sync("sync-child", parent=outer, s => {
    assert_false(s.sampled())
    "ok"
  })
  assert_eq(sync_res, "ok")

  let sync_root = tracer.with_span_sync("sync-root", parent=outer, root=true, s => {
    assert_true(s.sampled())
    assert_eq(s.parent_span_id(), None)
    99
  })
  assert_eq(sync_root, 99)

  let async_out : @Concurrent.Outcome[Int32, String] = tracer.with_span_async(
    "async-root",
    parent=outer,
    root=true,
    s => {
      assert_true(s.sampled())
      assert_eq(s.parent_span_id(), None)
      @Concurrent.Outcome::Success(7)
    },
  )
  assert_eq(async_out, @Concurrent.Outcome::Success(7))
  outer.end()

  assert_eq(tracer.active_span_count(), 0)
  // Only sync-root and async-root were sampled
  assert_eq(tracer.completed_spans().length(), 2)
  assert_eq(tracer.completed_spans()[0].name, "sync-root")
  assert_eq(tracer.completed_spans()[1].name, "async-root")
}

///|
test "Effect v4 Metric: Counter allows negative deltas unless incremental=true and ignores NaN" {
  let reg = @Observe.MetricRegistry::new()
  let nan = 0.0 / 0.0

  // Default counter (incremental=false) allows negative deltas
  let delta_counter = reg.counter("queue_delta")
  assert_false(delta_counter.is_incremental())
  delta_counter.inc(delta=10.0)
  delta_counter.inc(delta=-3.5)
  delta_counter.update(-1.5)
  delta_counter.inc(delta=nan)
  assert_eq(delta_counter.value(), 5.0)

  // Incremental counter (incremental=true) ignores negative deltas and preserves flag via tagged()
  let mono = reg.counter("requests_mono", incremental=true)
  assert_true(mono.is_incremental())
  mono.inc(delta=5.0)
  mono.inc(delta=-2.0)
  mono.update(-10.0)
  mono.inc(delta=nan)
  assert_eq(mono.value(), 5.0)

  let mono_tagged = mono.tagged([("route", "/api")][:])
  assert_true(mono_tagged.is_incremental())
  mono_tagged.inc(delta=4.0)
  mono_tagged.inc(delta=-9.0)
  assert_eq(mono_tagged.value(), 4.0)
}

///|
test "Effect v4 Metric: Histogram ignores NaN observations without corrupting stats" {
  let reg = @Observe.MetricRegistry::new()
  let h = reg.histogram("lat", [10.0, 50.0, 100.0][:])
  let nan = 0.0 / 0.0

  h.observe(nan)
  assert_eq(h.count(), 0L)
  assert_eq(h.sum(), 0.0)
  assert_eq(h.min(), None)
  assert_eq(h.max(), None)

  h.observe(5.0)
  h.observe(nan)
  h.observe(40.0)
  h.observe(nan)
  assert_eq(h.count(), 2L)
  assert_eq(h.sum(), 45.0)
  assert_eq(h.min(), Some(5.0))
  assert_eq(h.max(), Some(40.0))
  assert_eq(h.cumulative_buckets(), [(10.0, 1L), (50.0, 2L), (100.0, 2L)])
}

///|
test "Effect v4 Metric: Summary expires count, sum, min, max, and snapshot with sliding window" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let reg = @Observe.MetricRegistry::new()
  let s = reg.summary_with_timestamp(
    "rpc_ms",
    max_age_ms=100L,
    quantiles=[0.5, 0.9][:],
    clock~,
  )

  s.observe(10.0) // t=1000
  clock.advance_ms(40L) // t=1040
  s.observe(30.0)
  clock.advance_ms(40L) // t=1080
  s.observe(50.0)

  assert_eq(s.count(), 3L)
  assert_eq(s.sum(), 90.0)
  assert_eq(s.min(), Some(10.0))
  assert_eq(s.max(), Some(50.0))

  // Advance to t=1110: sample at t=1000 (age 110 > 100) expires!
  clock.advance_ms(30L)
  assert_eq(s.count(), 2L)
  assert_eq(s.sum(), 80.0)
  assert_eq(s.min(), Some(30.0))
  assert_eq(s.max(), Some(50.0))
  assert_eq(s.quantile(0.5), Some(40.0))

  // Registry snapshot reflects expired window too
  let snaps = reg.snapshot()
  assert_eq(snaps.length(), 1)
  match snaps[0] {
    @Observe.MetricSnapshot::SummarySnapshot(count~, sum~, min~, max~, ..) => {
      assert_eq(count, 2L)
      assert_eq(sum, 80.0)
      assert_eq(min, Some(30.0))
      assert_eq(max, Some(50.0))
    }
    _ => fail("expected SummarySnapshot")
  }

  // Advance past all samples (t=1250): count=0, sum=0, min=None, max=None, quantile=None
  clock.advance_ms(140L)
  assert_eq(s.count(), 0L)
  assert_eq(s.sum(), 0.0)
  assert_eq(s.min(), None)
  assert_eq(s.max(), None)
  assert_eq(s.quantile(0.5), None)
}

///|
test "Effect v4 Metric: Summary ignores NaN and preserves sliding window through tagged()" {
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let reg = @Observe.MetricRegistry::new()
  let base = reg.summary_with_timestamp(
    "db_ms",
    max_age_ms=50L,
    quantiles=[0.5][:],
    clock~,
  )
  let child = base.tagged([("op", "select")][:])
  let nan = 0.0 / 0.0

  child.observe(nan)
  child.observe(25.0)
  assert_eq(child.count(), 1L)
  assert_eq(child.sum(), 25.0)
  assert_eq(child.min(), Some(25.0))
  assert_eq(child.max(), Some(25.0))

  clock.advance_ms(60L)
  assert_eq(child.count(), 0L)
  assert_eq(child.sum(), 0.0)
  assert_eq(child.min(), None)
  assert_eq(child.max(), None)
}
