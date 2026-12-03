/// - **Overlay**: raii-async — OTLP/HTTP traces exporter bridging completed `@Observe.Span` records to `/v1/traces` JSON batches.

///|
/// OTLP/HTTP trace exporter wrapping an `@Observe.Tracer` and its underlying
/// `OtlpExporter[@Observe.SpanSnapshot]` batcher (Effect `OtlpTracer`).
pub struct OtlpTracer {
  priv tracer_ : @Observe.Tracer
  priv exporter_ : OtlpExporter[@Observe.SpanSnapshot]
}

///|
let otlp_tracer_tag : @Layer.ServiceTag[@Observe.Tracer] = @Layer.ServiceTag::new(
  "opraying/concurrent/Otlp/OtlpTracer",
)

///|
/// Service tag under which the OTLP `@Observe.Tracer` is registered in a `@Layer.Context`.
pub fn OtlpTracer::tag() -> @Layer.ServiceTag[@Observe.Tracer] {
  otlp_tracer_tag
}

///|
fn otlp_span_kind_code(kind : @Observe.SpanKind) -> Int32 {
  match kind {
    Internal => 1
    Server => 2
    Client => 3
    Producer => 4
    Consumer => 5
  }
}

///|
/// The instrumentation scope of exported spans and logs. Effect writes
/// `{"name":"effect","version":"4.2.0"}`; this library names itself.
fn otlp_instrumentation_scope() -> @json.Json {
  @json.Json::object(
    Map([
      ("name", @json.Json::string("opraying/concurrent")),
      ("version", @json.Json::string(@Concurrent.version())),
    ]),
  )
}

///|
/// The `exception.*` attributes Effect derives from a failure's first pretty
/// error: an `Error` named "Error" whose stack starts with `Error: <message>`.
fn otlp_exception_attributes(message : String) -> Array[(String, String)] {
  [
    ("exception.type", "Error"),
    ("exception.message", message),
    ("exception.stacktrace", "Error: \{message}"),
  ]
}

///|
/// The span event Effect records for a failure (note its key order).
fn otlp_exception_event(
  end_ns : Int64,
  message : String,
  stack : String,
) -> @json.Json {
  @json.Json::object(
    Map([
      ("name", @json.Json::string("exception")),
      ("timeUnixNano", @json.Json::string(end_ns.to_string())),
      ("droppedAttributesCount", @json.Json::number(0.0)),
      (
        "attributes",
        string_entries_to_otlp_json_array(
          [
            ("exception.type", "Error"),
            ("exception.message", message),
            ("exception.stacktrace", stack),
          ][:],
        ),
      ),
    ]),
  )
}

///|
fn span_snapshot_to_otlp_json(snap : @Observe.SpanSnapshot) -> @json.Json {
  let start_ns = snap.start_ms * 1_000_000L
  let end_ns = match snap.end_ms {
    Some(e) => e * 1_000_000L
    None => start_ns
  }
  let attrs_json : Array[@json.Json] = []
  for pair in snap.attributes {
    let (k, v) = pair
    let kv : OtlpKeyValue = { key: k, value: StringValue(v), }
    attrs_json.push(kv.to_json())
  }
  let events_json : Array[@json.Json] = []
  for ev in snap.events {
    events_json.push(
      @json.Json::object(
        Map([
          ("name", @json.Json::string(ev.name)),
          (
            "timeUnixNano",
            @json.Json::string((ev.timestamp_ms * 1_000_000L).to_string()),
          ),
          ("attributes", string_entries_to_otlp_json_array(ev.attributes[:])),
          ("droppedAttributesCount", @json.Json::number(0.0)),
        ]),
      ),
    )
  }
  let status_obj : Map[String, @json.Json] = match snap.status {
    Some(Succeeded) => Map([("code", @json.Json::number(0.0))])
    Some(Interrupted(_)) => {
      let interrupted_kv : OtlpKeyValue = {
        key: "effect.fiber.interrupted",
        value: BoolValue(true),
      }
      attrs_json.push(interrupted_kv.to_json())
      Map([("code", @json.Json::number(0.0))])
    }
    Some(Failed(msg)) => {
      events_json.push(otlp_exception_event(end_ns, msg, "Error: \{msg}"))
      Map([
        ("code", @json.Json::number(2.0)),
        ("message", @json.Json::string(msg)),
      ])
    }
    Some(Defected(defect)) => {
      let stack = if defect.location.is_empty() {
        "Error: \{defect.message}"
      } else {
        "Error: \{defect.message}\n    at \{defect.location}"
      }
      events_json.push(otlp_exception_event(end_ns, defect.message, stack))
      Map([
        ("code", @json.Json::number(2.0)),
        ("message", @json.Json::string(defect.message)),
      ])
    }
    None => Map([("code", @json.Json::number(0.0))])
  }
  let links_json : Array[@json.Json] = []
  for lk in snap.links {
    links_json.push(
      @json.Json::object(
        Map([
          ("traceId", @json.Json::string(otlp_pad_hex(lk.trace_id, 32))),
          ("spanId", @json.Json::string(lk.span_id)),
          ("attributes", string_entries_to_otlp_json_array(lk.attributes[:])),
          ("droppedAttributesCount", @json.Json::number(0.0)),
        ]),
      ),
    )
  }
  // Effect's key order; `parentSpanId` is left out of root spans.
  let obj : Map[String, @json.Json] = Map([
    ("traceId", @json.Json::string(otlp_pad_hex(snap.trace_id, 32))),
    ("spanId", @json.Json::string(snap.span_id)),
  ])
  if snap.parent_span_id is Some(pid) && !pid.is_empty() {
    obj["parentSpanId"] = @json.Json::string(pid)
  }
  for
    field in [
      ("name", @json.Json::string(snap.name)),
      ("kind", @json.Json::number(otlp_span_kind_code(snap.kind).to_double())),
      ("startTimeUnixNano", @json.Json::string(start_ns.to_string())),
      ("endTimeUnixNano", @json.Json::string(end_ns.to_string())),
      ("attributes", @json.Json::array(attrs_json)),
      ("droppedAttributesCount", @json.Json::number(0.0)),
      ("events", @json.Json::array(events_json)),
      ("droppedEventsCount", @json.Json::number(0.0)),
      ("status", @json.Json::object(status_obj)),
      ("links", @json.Json::array(links_json)),
      ("droppedLinksCount", @json.Json::number(0.0)),
    ] {
    obj[field.0] = field.1
  }
  @json.Json::object(obj)
}

///|
fn build_otlp_traces_payload(
  resource : OtlpResource,
  spans : ArrayView[@Observe.SpanSnapshot],
) -> @json.Json {
  let spans_json : Array[@json.Json] = []
  for snap in spans {
    spans_json.push(span_snapshot_to_otlp_json(snap))
  }
  let scope_obj = otlp_instrumentation_scope()
  @json.Json::object(
    Map([
      (
        "resourceSpans",
        @json.Json::array([
          @json.Json::object(
            Map([
              ("resource", resource.to_otlp_json()),
              (
                "scopeSpans",
                @json.Json::array([
                  @json.Json::object(
                    Map([
                      ("scope", scope_obj),
                      ("spans", @json.Json::array(spans_json)),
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
}

///|
/// Create an `OtlpTracer` that exports completed `@Observe.Span` records in
/// OTLP `/v1/traces` JSON batches (Effect `OtlpTracer.make`).
pub fn OtlpTracer::make(
  url~ : String,
  client~ : @Http.HttpClient,
  tracer? : @Observe.Tracer,
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  serialization? : OtlpSerialization,
  headers? : @Http.Headers,
  compression~ : String = "none",
  export_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(5L),
  max_batch_size~ : Int32 = 1000,
  max_queue_size? : Int32,
  concurrency~ : Int32 = 4,
  on_drop? : (Int32) -> Unit,
  shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(3L),
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  request_timeout? : @Concurrent.Duration,
  clock? : @Async.AsyncClock,
  scope? : @Async.AsyncScope,
  group? : @async.TaskGroup,
  flusher? : OtlpFlusher,
) -> OtlpTracer {
  let effective_clock = match clock {
    Some(c) => c
    None => @Async.AsyncClock::live()
  }
  let resolved_resource = match resource {
    Some(r) => r
    None => OtlpResource::make(service_name?, service_version?, attributes~)
  }
  let serializer = match serialization {
    Some(s) => s
    None => OtlpSerialization::json()
  }
  let exporter : OtlpExporter[@Observe.SpanSnapshot] = OtlpExporter::make(
    url~,
    label="OtlpTracer",
    client~,
    headers?,
    compression~,
    export_interval~,
    max_batch_size~,
    max_queue_size?,
    concurrency~,
    on_drop?,
    shutdown_timeout~,
    retry_schedule?,
    retry_times~,
    request_timeout?,
    clock=effective_clock,
    scope?,
    group?,
    flusher?,
    body=spans => {
      let payload = build_otlp_traces_payload(resolved_resource, spans)
      (serializer.traces(payload), () => ())
    },
  )
  let resolved_tracer = match tracer {
    Some(t) => t
    None => @Observe.Tracer::new(clock=effective_clock.as_clock())
  }
  resolved_tracer.on_span_end(snap => if snap.sampled { exporter.push(snap) })
  { tracer_: resolved_tracer, exporter_: exporter, }
}

///|
/// Return the `@Observe.Tracer` whose completed spans are exported by this `OtlpTracer`.
pub fn OtlpTracer::tracer(self : OtlpTracer) -> @Observe.Tracer {
  self.tracer_
}

///|
/// Return the underlying `OtlpExporter[@Observe.SpanSnapshot]` for inspection.
pub fn OtlpTracer::exporter(
  self : OtlpTracer,
) -> OtlpExporter[@Observe.SpanSnapshot] {
  self.exporter_
}

///|
/// Drain all currently buffered spans to the OTLP `/v1/traces` endpoint.
pub async fn OtlpTracer::flush(self : OtlpTracer) -> Unit noraise {
  self.exporter_.flush()
}

///|
/// Stop periodic exporting and perform a cancellation-protected final flush.
pub async fn OtlpTracer::shutdown(self : OtlpTracer) -> Unit noraise {
  self.exporter_.shutdown()
}

///|
/// Layer that provides `@Observe.Tracer` under `OtlpTracer::tag()` and the
/// shared `OtlpFlusher` under `OtlpFlusher::tag()` (Effect `OtlpTracer.layer`).
pub fn[E] OtlpTracer::layer(
  url~ : String,
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  headers? : @Http.Headers,
  compression~ : String = "none",
  export_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(5L),
  max_batch_size~ : Int32 = 1000,
  max_queue_size? : Int32,
  concurrency~ : Int32 = 4,
  on_drop? : (Int32) -> Unit,
  shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(3L),
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  request_timeout? : @Concurrent.Duration,
  client? : @Http.HttpClient,
  serialization? : OtlpSerialization,
  tracer? : @Observe.Tracer,
  clock? : @Async.AsyncClock,
  group? : @async.TaskGroup,
  provider? : @Config.ConfigProvider,
) -> @Layer.Layer[E] {
  let attrs_copy = attributes.to_owned()
  let inner : @Layer.Layer[E] = @Layer.Layer::from_context((input, scope) => {
    let resolved_client = match client {
      Some(c) => c
      None =>
        match input.get(@Http.HttpClient::tag()) {
          Some(c) => c
          None =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpTracer::layer requires HttpClient in Context",
              location: "OtlpTracer::layer",
            })
        }
    }
    let resolved_ser = match serialization {
      Some(s) => s
      None =>
        match input.get(OtlpSerialization::tag()) {
          Some(s) => s
          None =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpTracer::layer requires OtlpSerialization in Context",
              location: "OtlpTracer::layer",
            })
        }
    }
    let resolved_resource = match
      otlp_resolve_resource(
        resource,
        service_name,
        service_version,
        attrs_copy[:],
        provider,
      ) {
      Ok(r) => r
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer failed to load OtlpResource: \{err.pretty()}",
          location: "OtlpTracer::layer",
        })
    }
    let flusher = input.get(OtlpFlusher::tag())
    let otlp_tracer = OtlpTracer::make(
      url~,
      client=resolved_client,
      tracer?,
      resource=resolved_resource,
      serialization=resolved_ser,
      headers?,
      compression~,
      export_interval~,
      max_batch_size~,
      max_queue_size?,
      concurrency~,
      on_drop?,
      shutdown_timeout~,
      retry_schedule?,
      retry_times~,
      request_timeout?,
      clock?,
      scope~,
      group?,
      flusher?,
    )
    @Concurrent.Outcome::Success(
      @Layer.Context::make(otlp_tracer_tag, otlp_tracer.tracer()),
    )
  })
  inner.provide_merge(OtlpExporter::layer_flusher())
}

///|
/// Create an OTLP traces layer from OpenTelemetry environment configuration
/// (`OTEL_SDK_DISABLED`, `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` / `OTEL_EXPORTER_OTLP_ENDPOINT`,
/// `OTEL_TRACES_EXPORTER`, `OTEL_EXPORTER_OTLP_TRACES_HEADERS` / `OTEL_EXPORTER_OTLP_HEADERS`,
/// `OTEL_EXPORTER_OTLP_TRACES_TIMEOUT` / `OTEL_EXPORTER_OTLP_TIMEOUT` / `OTEL_BSP_EXPORT_TIMEOUT`,
/// `OTEL_BSP_SCHEDULE_DELAY`, `OTEL_BSP_MAX_EXPORT_BATCH_SIZE`, `OTEL_BSP_MAX_QUEUE_SIZE`).
/// When disabled or unconfigured, provides only `OtlpFlusher` (Effect `OtlpTracer.layerFromConfig`).
pub fn[E] OtlpTracer::layer_from_config(
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  headers? : @Http.Headers,
  compression? : String,
  concurrency~ : Int32 = 4,
  on_drop? : (Int32) -> Unit,
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  client? : @Http.HttpClient,
  serialization? : OtlpSerialization,
  tracer? : @Observe.Tracer,
  clock? : @Async.AsyncClock,
  group? : @async.TaskGroup,
  provider? : @Config.ConfigProvider,
) -> @Layer.Layer[E] {
  let attrs_copy = attributes.to_owned()
  @Layer.Layer::unwrap(_input => {
    let cfg = match provider {
      Some(p) => p
      None => @Config.ConfigProvider::from_env()
    }
    let disabled = match
      otlp_cfg_bool_default(cfg, "OTEL_SDK_DISABLED", false) {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid OTEL_SDK_DISABLED: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let endpoint = match otlp_env_endpoint(cfg, "TRACES") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid endpoint: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let exporters = match otlp_env_exporters(cfg, "TRACES") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid OTEL_TRACES_EXPORTER: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    if disabled || !otlp_contains_exporter(exporters[:], "otlp") {
      return @Concurrent.Outcome::Success(OtlpExporter::layer_flusher())
    }
    guard endpoint is Some(url) else {
      return @Concurrent.Outcome::Success(OtlpExporter::layer_flusher())
    }
    let parsed_env_headers = match otlp_env_headers(cfg, "TRACES") {
      Ok(h) => h
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid headers: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let env_headers = otlp_merge_headers(parsed_env_headers, headers)
    let effective_compression = match compression {
      Some(c) =>
        match otlp_parse_compression_value("compression", c) {
          Ok(v) => v
          Err(err) =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpTracer::layer_from_config invalid compression: \{err.pretty()}",
              location: "OtlpTracer::layer_from_config",
            })
        }
      None =>
        match otlp_env_compression(cfg, "TRACES") {
          Ok(Some(v)) => v
          Ok(None) => "none"
          Err(err) =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpTracer::layer_from_config invalid compression: \{err.pretty()}",
              location: "OtlpTracer::layer_from_config",
            })
        }
    }
    let traces_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_EXPORTER_OTLP_TRACES_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let base_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_EXPORTER_OTLP_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let export_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_BSP_EXPORT_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let schedule_delay = match
      otlp_cfg_int_opt(cfg, "OTEL_BSP_SCHEDULE_DELAY") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid schedule delay: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let max_batch = match
      otlp_cfg_int_opt(cfg, "OTEL_BSP_MAX_EXPORT_BATCH_SIZE") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid max batch size: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let max_queue = match otlp_cfg_int_opt(cfg, "OTEL_BSP_MAX_QUEUE_SIZE") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpTracer::layer_from_config invalid max queue size: \{err.pretty()}",
          location: "OtlpTracer::layer_from_config",
        })
    }
    let shutdown_timeout = match traces_timeout {
      Some(ms) => @Concurrent.Duration::millis(ms.to_int64())
      None =>
        match base_timeout {
          Some(ms) => @Concurrent.Duration::millis(ms.to_int64())
          None =>
            match export_timeout {
              Some(ms) => @Concurrent.Duration::millis(ms.to_int64())
              None => @Concurrent.Duration::seconds(3L)
            }
        }
    }
    let export_interval = match schedule_delay {
      Some(ms) => @Concurrent.Duration::millis(ms.to_int64())
      None => @Concurrent.Duration::seconds(5L)
    }
    let max_batch_size = max_batch.unwrap_or(1000)
    @Concurrent.Outcome::Success(
      OtlpTracer::layer(
        url~,
        resource?,
        service_name?,
        service_version?,
        attributes=attrs_copy[:],
        headers?=env_headers,
        compression=effective_compression,
        export_interval~,
        max_batch_size~,
        max_queue_size?=max_queue,
        concurrency~,
        on_drop?,
        shutdown_timeout~,
        retry_schedule?,
        retry_times~,
        request_timeout?=otlp_request_timeout(traces_timeout, base_timeout),
        client?,
        serialization?,
        tracer?,
        clock?,
        group?,
        provider=cfg,
      ),
    )
  })
}
