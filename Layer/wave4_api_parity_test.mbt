///|
async test "Wave4 Layer: parent_span and span lifecycle with scope teardown" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let tracer = @Observe.Tracer::new(clock=tc.as_clock())
  let root = tracer.start_span("root-op")

  // parent_span provides existing span without ending it
  let ps_scope = @Async.AsyncScope::new()
  let ps_layer : @Layer.Layer[String] = @Layer.Layer::parent_span(root)
  let ps_ctx = ps_layer.build_scoped(ps_scope).value_option().unwrap()
  let got_root = ps_ctx.get(@Layer.parent_span_tag).unwrap()
  assert_eq(got_root.span_id(), root.span_id())
  ignore(ps_scope.close(Succeeded, 5000))
  assert_false(root.is_ended())

  // Layer::span creates child of parent_span_tag and ends it on scope close
  let ended_names : Array[String] = []
  let child_scope = @Async.AsyncScope::new()
  let child_layer : @Layer.Layer[String] = @Layer.Layer::span(
    "db-init",
    tracer~,
    attributes=[("db", "pg")][:],
    on_end=(sp, _st) => ended_names.push(sp.name()),
  )
  let child_ctx = child_layer
    .build_scoped(
      child_scope,
      input=@Layer.Context::make(@Layer.parent_span_tag, root),
    )
    .value_option()
    .unwrap()
  let child_sp = child_ctx.get(@Layer.parent_span_tag).unwrap()
  assert_eq(child_sp.parent_span_id(), Some(root.span_id()))
  assert_false(child_sp.is_ended())

  ignore(tc.adjust(50L))
  ignore(child_scope.close(Succeeded, 5000))
  assert_true(child_sp.is_ended())
  assert_eq(ended_names, ["db-init"])
  assert_eq(tracer.completed_spans().length(), 1)
  assert_eq(tracer.completed_spans()[0].duration_ms, Some(50L))
  root.end()
}

///|
async test "Wave4 Layer: with_parent_span attaches child layer to existing parent" {
  let tracer = @Observe.Tracer::new()
  let parent = tracer.start_span("startup")
  let seen_parent_id : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "seen_parent",
  )
  let base : @Layer.Layer[String] = @Layer.Layer::from_async(seen_parent_id, ctx => {
    match ctx.get(@Layer.parent_span_tag) {
      Some(sp) => @Concurrent.Outcome::Success(sp.span_id())
      None => @Concurrent.Outcome::Failure("missing parent span")
    }
  })
  let wrapped = base.with_parent_span(parent)
  let scope = @Async.AsyncScope::new()
  let ctx = wrapped.build_scoped(scope).value_option().unwrap()
  assert_eq(ctx.get(seen_parent_id), Some(parent.span_id()))
  ignore(scope.close(Succeeded, 5000))
  assert_false(parent.is_ended())
  parent.end()
}

///|
async test "Wave4 Layer: with_span wraps build and records failure status on error" {
  let tracer = @Observe.Tracer::new()
  let svc_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("svc")
  let ok_layer : @Layer.Layer[String] = @Layer.Layer::from_async(svc_tag, ctx => {
    let sp = ctx.get(@Layer.parent_span_tag).unwrap()
    @Concurrent.Outcome::Success(sp.name())
  }).with_span("build-svc", tracer~, attributes=[("tier", "core")][:])

  let scope = @Async.AsyncScope::new()
  let ctx = ok_layer.build_scoped(scope).value_option().unwrap()
  assert_eq(ctx.get(svc_tag), Some("build-svc"))
  ignore(scope.close(Succeeded, 5000))
  assert_eq(tracer.completed_spans().length(), 1)
  assert_eq(tracer.completed_spans()[0].name, "build-svc")

  // Failing layer ends its span immediately with Failed status and fires on_end once
  let fail_statuses : Array[@Concurrent.ExitStatus] = []
  let bad_layer : @Layer.Layer[String] = @Layer.Layer::fail("connect refused").with_span(
    "build-bad",
    tracer~,
    on_end=(_sp, st) => fail_statuses.push(st),
  )
  let scope2 = @Async.AsyncScope::new()
  let exit2 = bad_layer.build_scoped(scope2)
  assert_true(exit2.is_failure())
  assert_eq(fail_statuses.length(), 1)
  assert_true(fail_statuses[0] is Failed(_))
  ignore(scope2.close(Succeeded, 5000))
  // on_end must not fire twice on scope close
  assert_eq(fail_statuses.length(), 1)
}

///|
test "Wave4 Observe: Logger::console_pretty_tty defaults to ANSI colors" {
  let tc = @Concurrent.TestClock::new(start_ms=42L)
  let lines_colored : Array[String] = []
  let tty = @Observe.Logger::console_pretty_tty(
    sink=line => lines_colored.push(line),
    clock=tc.as_clock(),
  )
  tty.info("ready")
  assert_eq(lines_colored.length(), 1)
  assert_true(lines_colored[0].contains("\u001b[32mINFO\u001b[0m"))
  assert_true(lines_colored[0].contains("ready"))

  let lines_plain : Array[String] = []
  let plain = @Observe.Logger::console_pretty_tty(
    sink=line => lines_plain.push(line),
    colors=false,
    clock=tc.as_clock(),
  )
  plain.warn("plain")
  assert_eq(lines_plain.length(), 1)
  assert_false(lines_plain[0].contains("\u001b["))
  assert_true(lines_plain[0].contains("WARN: plain"))
}

///|
test "Wave4 Observe: MetricRegistry::register_unsafe dynamic snapshot and unregister" {
  let reg = @Observe.MetricRegistry::new()
  let live_val : Ref[Double] = { val: 3.5, }
  let registration = reg.register_unsafe(
    "custom_queue_depth",
    () => {
      @Observe.MetricSnapshot::GaugeSnapshot(
        name="custom_queue_depth",
        description="Dynamic depth",
        labels=[("pool", "io")],
        value=live_val.val,
      )
    },
    labels=[("pool", "io")][:],
  )
  assert_eq(reg.snapshot().length(), 1)
  assert_true(
    reg.to_prometheus_text().contains("custom_queue_depth{pool=\"io\"} 3.5"),
  )

  live_val.val = 9.0
  assert_true(
    reg.to_prometheus_text().contains("custom_queue_depth{pool=\"io\"} 9"),
  )
  assert_true(reg.to_otlp_json().contains("custom_queue_depth"))

  assert_true(registration.unregister())
  assert_false(registration.unregister())
  assert_eq(reg.snapshot().length(), 0)
}
