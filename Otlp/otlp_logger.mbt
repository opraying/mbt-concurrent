/// - **Overlay**: raii-async — OTLP/HTTP logs exporter bridging `@Observe.Logger::from_sink` to `/v1/logs` JSON batches.

///|
/// OTLP/HTTP log exporter wrapping an `@Observe.Logger` and its underlying
/// `OtlpExporter[@json.Json]` batcher (Effect `OtlpLogger`).
pub struct OtlpLogger {
  priv logger_ : @Observe.Logger
  priv exporter_ : OtlpExporter[@json.Json]
}

///|
let otlp_logger_tag : @Layer.ServiceTag[@Observe.Logger] = @Layer.ServiceTag::new(
  "opraying/concurrent/Otlp/OtlpLogger",
)

///|
/// Service tag under which the OTLP `@Observe.Logger` is registered in a `@Layer.Context`.
pub fn OtlpLogger::tag() -> @Layer.ServiceTag[@Observe.Logger] {
  otlp_logger_tag
}

///|
fn log_level_to_otlp_severity(level : @Observe.LogLevel) -> Int32 {
  match level {
    Trace => 1
    Debug => 5
    Info => 9
    Warn => 13
    Error => 17
    Fatal => 21
    All | Off => 0
  }
}

///|

///|
/// Effect's `LogLevel` literal, written as the OTLP `severityText`.
fn log_level_effect_name(level : @Observe.LogLevel) -> String {
  match level {
    All => "All"
    Trace => "Trace"
    Debug => "Debug"
    Info => "Info"
    Warn => "Warn"
    Error => "Error"
    Fatal => "Fatal"
    Off => "None"
  }
}

///|
/// A log record as Effect's `OtlpLogger` writes it: annotations, then
/// `effect.fiberId` (when the entry has one), the `effect.log_span.*`
/// durations and the `exception.*` attributes of the cause, in that order.
fn log_entry_to_otlp_json(
  entry : @Observe.LogEntry,
  observed_time_nanos : Int64,
  exclude_log_spans~ : Bool,
) -> @json.Json {
  let time_unix_nano = (entry.timestamp_ms * 1_000_000L).to_string()
  let observed_unix_nano = observed_time_nanos.to_string()
  // Object semantics: a later key overwrites the value but keeps its place.
  let attrs : Map[String, OtlpAttributeValue] = Map([])
  for pair in entry.annotations {
    let (k, v) = pair
    if exclude_log_spans && k.has_prefix("effect.log_span.") {
      continue
    }
    attrs[k] = StringValue(v)
  }
  if entry.fiber_id is Some(id) {
    attrs["effect.fiberId"] = IntValue(id.to_int64())
  }
  if !exclude_log_spans {
    // Innermost first, as in Effect, so outermost spans win duplicate labels.
    for span in entry.log_spans {
      let (label, start_ms) = span
      attrs["effect.log_span.\{label}"] = IntValue(
        entry.timestamp_ms - start_ms,
      )
    }
  }
  if entry.cause is Some(message) {
    for kv in otlp_exception_attributes(message) {
      attrs[kv.0] = StringValue(kv.1)
    }
  }
  let attrs_json : Array[@json.Json] = []
  for k, v in attrs {
    attrs_json.push(({ key: k, value: v, } : OtlpKeyValue).to_json())
  }
  let obj : Map[String, @json.Json] = Map([
    (
      "severityNumber",
      @json.Json::number(log_level_to_otlp_severity(entry.level).to_double()),
    ),
    ("severityText", @json.Json::string(log_level_effect_name(entry.level))),
    ("timeUnixNano", @json.Json::string(time_unix_nano)),
    ("observedTimeUnixNano", @json.Json::string(observed_unix_nano)),
    ("attributes", @json.Json::array(attrs_json)),
    ("body", OtlpAttributeValue::StringValue(entry.message).to_json()),
    ("droppedAttributesCount", @json.Json::number(0.0)),
  ])
  if entry.trace_id is Some(tid) && !tid.is_empty() {
    obj["traceId"] = @json.Json::string(otlp_pad_hex(tid, 32))
  }
  if entry.span_id is Some(sid) && !sid.is_empty() {
    obj["spanId"] = @json.Json::string(sid)
  }
  @json.Json::object(obj)
}

///|
fn build_otlp_logs_payload(
  resource : OtlpResource,
  records : ArrayView[@json.Json],
) -> @json.Json {
  let copied : Array[@json.Json] = []
  for rec in records {
    copied.push(rec)
  }
  let scope_obj = otlp_instrumentation_scope()
  @json.Json::object(
    Map([
      (
        "resourceLogs",
        @json.Json::array([
          @json.Json::object(
            Map([
              ("resource", resource.to_otlp_json()),
              (
                "scopeLogs",
                @json.Json::array([
                  @json.Json::object(
                    Map([
                      ("scope", scope_obj),
                      ("logRecords", @json.Json::array(copied)),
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
/// Create an `OtlpLogger` bridging `@Observe.Logger::from_sink` to OTLP `/v1/logs`
/// JSON batches (Effect `OtlpLogger.make`).
pub fn OtlpLogger::make(
  url~ : String,
  client~ : @Http.HttpClient,
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  serialization? : OtlpSerialization,
  headers? : @Http.Headers,
  compression~ : String = "none",
  export_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(1L),
  max_batch_size~ : Int32 = 1000,
  max_queue_size? : Int32,
  concurrency~ : Int32 = 4,
  on_drop? : (Int32) -> Unit,
  shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(3L),
  exclude_log_spans~ : Bool = false,
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  request_timeout? : @Concurrent.Duration,
  clock? : @Async.AsyncClock,
  scope? : @Async.AsyncScope,
  group? : @async.TaskGroup,
  flusher? : OtlpFlusher,
) -> OtlpLogger {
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
  let exporter = OtlpExporter::make(
    url~,
    label="OtlpLogger",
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
    body=records => {
      let payload = build_otlp_logs_payload(resolved_resource, records)
      (serializer.logs(payload), () => ())
    },
  )
  let logger = @Observe.Logger::from_sink(
    raw => {
      let record_json = @json.parse(raw) catch { _ => @json.Json::string(raw) }
      exporter.push(record_json)
    },
    format=entry => {
      log_entry_to_otlp_json(
        entry,
        effective_clock.current_time_nanos(),
        exclude_log_spans~,
      ).stringify()
    },
    clock=effective_clock.as_clock(),
  )
  { logger_: logger, exporter_: exporter, }
}

///|
/// Return the underlying `@Observe.Logger` wired to this OTLP logs exporter.
pub fn OtlpLogger::logger(self : OtlpLogger) -> @Observe.Logger {
  self.logger_
}

///|
/// Return the underlying `OtlpExporter[@json.Json]` for metrics and inspection.
pub fn OtlpLogger::exporter(self : OtlpLogger) -> OtlpExporter[@json.Json] {
  self.exporter_
}

///|
/// Drain all currently buffered log records to the OTLP `/v1/logs` endpoint.
pub async fn OtlpLogger::flush(self : OtlpLogger) -> Unit noraise {
  self.exporter_.flush()
}

///|
/// Stop periodic exporting and flush buffered log records under cancellation protection.
pub async fn OtlpLogger::shutdown(self : OtlpLogger) -> Unit noraise {
  self.exporter_.shutdown()
}

///|
/// Layer that installs the OTLP logger created by `OtlpLogger::make` under
/// `OtlpLogger::tag()` and provides a shared `OtlpFlusher` under `OtlpFlusher::tag()`.
/// Resolves `@Http.HttpClient` and `OtlpSerialization` from the input `@Layer.Context`
/// unless explicitly supplied; by default merges with any existing logger in context
/// (Effect `OtlpLogger.layer`).
pub fn[E] OtlpLogger::layer(
  url~ : String,
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  headers? : @Http.Headers,
  compression~ : String = "none",
  export_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(1L),
  max_batch_size~ : Int32 = 1000,
  max_queue_size? : Int32,
  concurrency~ : Int32 = 4,
  on_drop? : (Int32) -> Unit,
  shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(3L),
  exclude_log_spans~ : Bool = false,
  merge_with_existing~ : Bool = true,
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  request_timeout? : @Concurrent.Duration,
  client? : @Http.HttpClient,
  serialization? : OtlpSerialization,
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
              message: "OtlpLogger::layer requires HttpClient in Context",
              location: "OtlpLogger::layer",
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
              message: "OtlpLogger::layer requires OtlpSerialization in Context",
              location: "OtlpLogger::layer",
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
          message: "OtlpLogger::layer failed to load OtlpResource: \{err.pretty()}",
          location: "OtlpLogger::layer",
        })
    }
    let flusher = input.get(OtlpFlusher::tag())
    let otlp_logger = OtlpLogger::make(
      url~,
      client=resolved_client,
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
      exclude_log_spans~,
      retry_schedule?,
      retry_times~,
      request_timeout?,
      clock?,
      scope~,
      group?,
      flusher?,
    )
    let installed_logger = if merge_with_existing {
      match input.get(otlp_logger_tag) {
        Some(existing) => existing.combine(otlp_logger.logger())
        None => otlp_logger.logger()
      }
    } else {
      otlp_logger.logger()
    }
    @Concurrent.Outcome::Success(
      @Layer.Context::make(otlp_logger_tag, installed_logger),
    )
  })
  inner.provide_merge(OtlpExporter::layer_flusher())
}

///|
/// Create an OTLP logs layer from OpenTelemetry environment configuration
/// (`OTEL_SDK_DISABLED`, `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT` / `OTEL_EXPORTER_OTLP_ENDPOINT`,
/// `OTEL_LOGS_EXPORTER`, `OTEL_EXPORTER_OTLP_LOGS_HEADERS` / `OTEL_EXPORTER_OTLP_HEADERS`,
/// `OTEL_EXPORTER_OTLP_LOGS_TIMEOUT` / `OTEL_EXPORTER_OTLP_TIMEOUT` / `OTEL_BLRP_EXPORT_TIMEOUT`,
/// `OTEL_BLRP_SCHEDULE_DELAY`, `OTEL_BLRP_MAX_EXPORT_BATCH_SIZE`, `OTEL_BLRP_MAX_QUEUE_SIZE`).
/// When disabled or unconfigured, provides only `OtlpFlusher` (Effect `OtlpLogger.layerFromConfig`).
pub fn[E] OtlpLogger::layer_from_config(
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  headers? : @Http.Headers,
  compression? : String,
  concurrency~ : Int32 = 4,
  on_drop? : (Int32) -> Unit,
  exclude_log_spans~ : Bool = false,
  merge_with_existing~ : Bool = true,
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  client? : @Http.HttpClient,
  serialization? : OtlpSerialization,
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
          message: "OtlpLogger::layer_from_config invalid OTEL_SDK_DISABLED: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let endpoint = match otlp_env_endpoint(cfg, "LOGS") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid endpoint: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let exporters = match otlp_env_exporters(cfg, "LOGS") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid OTEL_LOGS_EXPORTER: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    if disabled || !otlp_contains_exporter(exporters[:], "otlp") {
      return @Concurrent.Outcome::Success(OtlpExporter::layer_flusher())
    }
    guard endpoint is Some(url) else {
      return @Concurrent.Outcome::Success(OtlpExporter::layer_flusher())
    }
    let parsed_env_headers = match otlp_env_headers(cfg, "LOGS") {
      Ok(h) => h
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid headers: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let env_headers = otlp_merge_headers(parsed_env_headers, headers)
    let effective_compression = match compression {
      Some(c) =>
        match otlp_parse_compression_value("compression", c) {
          Ok(v) => v
          Err(err) =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpLogger::layer_from_config invalid compression: \{err.pretty()}",
              location: "OtlpLogger::layer_from_config",
            })
        }
      None =>
        match otlp_env_compression(cfg, "LOGS") {
          Ok(Some(v)) => v
          Ok(None) => "none"
          Err(err) =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpLogger::layer_from_config invalid compression: \{err.pretty()}",
              location: "OtlpLogger::layer_from_config",
            })
        }
    }
    let logs_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let base_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_EXPORTER_OTLP_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let export_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_BLRP_EXPORT_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let schedule_delay = match
      otlp_cfg_int_opt(cfg, "OTEL_BLRP_SCHEDULE_DELAY") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid schedule delay: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let max_batch = match
      otlp_cfg_int_opt(cfg, "OTEL_BLRP_MAX_EXPORT_BATCH_SIZE") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid max batch size: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let max_queue = match otlp_cfg_int_opt(cfg, "OTEL_BLRP_MAX_QUEUE_SIZE") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpLogger::layer_from_config invalid max queue size: \{err.pretty()}",
          location: "OtlpLogger::layer_from_config",
        })
    }
    let shutdown_timeout = match logs_timeout {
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
      None => @Concurrent.Duration::seconds(1L)
    }
    let max_batch_size = max_batch.unwrap_or(1000)
    @Concurrent.Outcome::Success(
      OtlpLogger::layer(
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
        exclude_log_spans~,
        merge_with_existing~,
        retry_schedule?,
        retry_times~,
        request_timeout?=otlp_request_timeout(logs_timeout, base_timeout),
        client?,
        serialization?,
        clock?,
        group?,
        provider=cfg,
      ),
    )
  })
}
