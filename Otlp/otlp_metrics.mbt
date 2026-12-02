/// - **Overlay**: raii-async — OTLP/HTTP metrics exporter supporting cumulative and delta temporality over `/v1/metrics`.

///|
/// Determines how metric values relate to the time interval over which they are
/// aggregated (Effect `OtlpMetrics.AggregationTemporality`).
#derive(Eq, @debug.Debug)
pub(all) enum AggregationTemporality {
  /// Reports cumulative totals since exporter start time (default).
  Cumulative
  /// Reports changes since the last successful export.
  Delta
}

///|
/// Format an `AggregationTemporality` for debugging/display.
pub fn AggregationTemporality::output(
  self : AggregationTemporality,
  logger : &Logger,
) -> Unit {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl Show for AggregationTemporality with fn output(self, logger) {
  AggregationTemporality::output(self, logger)
}

///|
priv struct PrevHistogramState {
  count : Int64
  sum : Double
  bucket_counts : Array[Int64]
}

///|
/// OTLP/HTTP metrics exporter wrapping an `@Observe.MetricRegistry` and its
/// periodic snapshot `OtlpExporter[Unit]` (Effect `OtlpMetrics`).
pub struct OtlpMetrics {
  priv registry_ : @Observe.MetricRegistry
  priv exporter_ : OtlpExporter[Unit]
  priv temporality_ : AggregationTemporality
}

///|
let otlp_metrics_tag : @Layer.ServiceTag[@Observe.MetricRegistry] = @Layer.ServiceTag::new(
  "opraying/concurrent/Otlp/MetricRegistry",
)

///|
/// Service tag under which `@Observe.MetricRegistry` is registered in a `@Layer.Context`.
pub fn OtlpMetrics::tag() -> @Layer.ServiceTag[@Observe.MetricRegistry] {
  otlp_metrics_tag
}

///|
fn metric_series_key(
  name : String,
  labels : ArrayView[(String, String)],
) -> String {
  if labels.is_empty() {
    return name
  }
  let sorted = labels.to_owned()
  sorted.sort_by((a, b) => a.0.compare(b.0))
  let sb = StringBuilder()
  sb.write_string(name)
  sb.write_char('{')
  // Length-prefix names and values so that label text containing ',' or '='
  // cannot make two different series share a key.
  for i in 0..<sorted.length() {
    if i > 0 {
      sb.write_char(',')
    }
    let (k, v) = sorted[i]
    sb.write_string("\{k.length()}:\{k}=\{v.length()}:\{v}")
  }
  sb.write_char('}')
  sb.to_string()
}

///|
fn build_otlp_metrics_snapshot(
  registry : @Observe.MetricRegistry,
  resource : OtlpResource,
  scope_name : String,
  temporality : AggregationTemporality,
  start_time_nanos : Int64,
  now_nanos : Int64,
  prev_export_nanos : Int64,
  prev_counters : Map[String, Double],
  prev_histograms : Map[String, PrevHistogramState],
  prev_frequencies : Map[String, Map[String, Int64]],
) -> (
  @json.Json,
  Map[String, Double],
  Map[String, PrevHistogramState],
  Map[String, Map[String, Int64]],
) {
  let is_delta = temporality is Delta
  let temp_code : Double = if is_delta { 1.0 } else { 2.0 }
  let start_str = start_time_nanos.to_string()
  let interval_start_str = if is_delta {
    prev_export_nanos.to_string()
  } else {
    start_str
  }
  let now_str = now_nanos.to_string()
  let next_counters : Map[String, Double] = Map([])
  let next_histograms : Map[String, PrevHistogramState] = Map([])
  let next_frequencies : Map[String, Map[String, Int64]] = Map([])
  let metrics_json : Array[@json.Json] = []
  for snap in registry.snapshot() {
    match snap {
      CounterSnapshot(name~, description~, labels~, value~) => {
        let key = metric_series_key(name, labels[:])
        // Like Effect: only incremental counters are monotonic, and only they
        // treat a decrease as a reset. Custom producers count as monotonic.
        let monotonic = registry
          .counter_is_incremental(name, labels=labels[:])
          .unwrap_or(true)
        let report_val = if is_delta {
          next_counters[key] = value
          match prev_counters.get(key) {
            Some(prev) => {
              let diff = value - prev
              if monotonic && diff < 0.0 {
                value
              } else {
                diff
              }
            }
            None => value
          }
        } else {
          value
        }
        metrics_json.push(
          @json.Json::object(
            Map([
              ("name", @json.Json::string(name)),
              ("description", @json.Json::string(description)),
              (
                "sum",
                @json.Json::object(
                  Map([
                    ("isMonotonic", @json.Json::boolean(monotonic)),
                    ("aggregationTemporality", @json.Json::number(temp_code)),
                    (
                      "dataPoints",
                      @json.Json::array([
                        @json.Json::object(
                          Map([
                            (
                              "attributes",
                              string_entries_to_otlp_json_array(labels[:]),
                            ),
                            (
                              "startTimeUnixNano",
                              @json.Json::string(interval_start_str),
                            ),
                            ("timeUnixNano", @json.Json::string(now_str)),
                            ("asDouble", otlp_double_json(report_val)),
                          ]),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
            ]),
          ),
        )
      }
      GaugeSnapshot(name~, description~, labels~, value~) =>
        metrics_json.push(
          @json.Json::object(
            Map([
              ("name", @json.Json::string(name)),
              ("description", @json.Json::string(description)),
              (
                "gauge",
                @json.Json::object(
                  Map([
                    (
                      "dataPoints",
                      @json.Json::array([
                        @json.Json::object(
                          Map([
                            (
                              "attributes",
                              string_entries_to_otlp_json_array(labels[:]),
                            ),
                            ("startTimeUnixNano", @json.Json::string(start_str)),
                            ("timeUnixNano", @json.Json::string(now_str)),
                            ("asDouble", otlp_double_json(value)),
                          ]),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
            ]),
          ),
        )
      HistogramSnapshot(
        name~,
        description~,
        labels~,
        buckets~,
        count~,
        sum~,
        min~,
        max~,
      ) => {
        let key = metric_series_key(name, labels[:])
        let explicit_bounds : Array[@json.Json] = []
        let current_bucket_counts : Array[Int64] = []
        let mut prev_cum = 0L
        let mut saw_pos_inf = false
        for pair in buckets {
          let (le, cum) = pair
          if le.is_pos_inf() {
            let final_cum = if count > cum { count } else { cum }
            let b_cnt = if final_cum >= prev_cum {
              final_cum - prev_cum
            } else {
              0L
            }
            current_bucket_counts.push(b_cnt)
            prev_cum = final_cum
            saw_pos_inf = true
            break
          }
          explicit_bounds.push(otlp_double_json(le))
          let b_cnt = if cum >= prev_cum { cum - prev_cum } else { 0L }
          current_bucket_counts.push(b_cnt)
          prev_cum = cum
        }
        if !saw_pos_inf {
          let overflow = if count >= prev_cum { count - prev_cum } else { 0L }
          current_bucket_counts.push(overflow)
        }
        let mut report_count = count
        let mut report_sum = sum
        let mut report_buckets = current_bucket_counts
        let mut report_extrema = true
        if is_delta {
          next_histograms[key] = {
            count,
            sum,
            bucket_counts: current_bucket_counts.copy(),
          }
          if prev_histograms.get(key) is Some(prev) {
            report_count = if count >= prev.count {
              count - prev.count
            } else {
              0L
            }
            report_sum = sum - prev.sum
            let delta_buckets : Array[Int64] = []
            for i in 0..<current_bucket_counts.length() {
              let prev_b = if i < prev.bucket_counts.length() {
                prev.bucket_counts[i]
              } else {
                0L
              }
              let diff = current_bucket_counts[i] - prev_b
              delta_buckets.push(if diff >= 0L { diff } else { 0L })
            }
            report_buckets = delta_buckets
            report_extrema = false
          }
        }
        let bucket_counts_json : Array[@json.Json] = []
        for bc in report_buckets {
          bucket_counts_json.push(@json.Json::string(bc.to_string()))
        }
        let dp : Map[String, @json.Json] = Map([
          ("attributes", string_entries_to_otlp_json_array(labels[:])),
          ("startTimeUnixNano", @json.Json::string(interval_start_str)),
          ("timeUnixNano", @json.Json::string(now_str)),
          ("count", @json.Json::string(report_count.to_string())),
          ("sum", otlp_double_json(report_sum)),
          ("explicitBounds", @json.Json::array(explicit_bounds)),
          ("bucketCounts", @json.Json::array(bucket_counts_json)),
        ])
        if report_extrema {
          if min is Some(mn) {
            dp["min"] = otlp_double_json(mn)
          }
          if max is Some(mx) {
            dp["max"] = otlp_double_json(mx)
          }
        }
        metrics_json.push(
          @json.Json::object(
            Map([
              ("name", @json.Json::string(name)),
              ("description", @json.Json::string(description)),
              (
                "histogram",
                @json.Json::object(
                  Map([
                    ("aggregationTemporality", @json.Json::number(temp_code)),
                    ("dataPoints", @json.Json::array([@json.Json::object(dp)])),
                  ]),
                ),
              ),
            ]),
          ),
        )
      }
      SummarySnapshot(
        name~,
        description~,
        labels~,
        quantiles~,
        count~,
        sum~,
        ..
      ) => {
        let q_json : Array[@json.Json] = []
        for pair in quantiles {
          let (q, v) = pair
          q_json.push(
            @json.Json::object(
              Map([
                ("quantile", otlp_double_json(q)),
                ("value", otlp_double_json(v)),
              ]),
            ),
          )
        }
        metrics_json.push(
          @json.Json::object(
            Map([
              ("name", @json.Json::string(name)),
              ("description", @json.Json::string(description)),
              (
                "summary",
                @json.Json::object(
                  Map([
                    (
                      "dataPoints",
                      @json.Json::array([
                        @json.Json::object(
                          Map([
                            (
                              "attributes",
                              string_entries_to_otlp_json_array(labels[:]),
                            ),
                            ("startTimeUnixNano", @json.Json::string(start_str)),
                            ("timeUnixNano", @json.Json::string(now_str)),
                            ("count", @json.Json::string(count.to_string())),
                            ("sum", otlp_double_json(sum)),
                            ("quantileValues", @json.Json::array(q_json)),
                          ]),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
            ]),
          ),
        )
      }
      FrequencySnapshot(name~, description~, labels~, counts~, ..) => {
        let key = metric_series_key(name, labels[:])
        let current_occ : Map[String, Int64] = Map([])
        let prev_occ = prev_frequencies.get(key)
        let dps : Array[@json.Json] = []
        for pair in counts {
          let (fk, c) = pair
          current_occ[fk] = c
          let report_c = if is_delta {
            match prev_occ {
              Some(pm) => {
                let diff = c - pm.get(fk).unwrap_or(0L)
                if diff >= 0L {
                  diff
                } else {
                  0L
                }
              }
              None => c
            }
          } else {
            c
          }
          let attrs = labels.copy()
          attrs.push(("key", fk))
          dps.push(
            @json.Json::object(
              Map([
                ("attributes", string_entries_to_otlp_json_array(attrs[:])),
                ("startTimeUnixNano", @json.Json::string(interval_start_str)),
                ("timeUnixNano", @json.Json::string(now_str)),
                ("asInt", @json.Json::string(report_c.to_string())),
              ]),
            ),
          )
        }
        if is_delta {
          next_frequencies[key] = current_occ
        }
        metrics_json.push(
          @json.Json::object(
            Map([
              ("name", @json.Json::string(name)),
              ("description", @json.Json::string(description)),
              (
                "sum",
                @json.Json::object(
                  Map([
                    ("isMonotonic", @json.Json::boolean(true)),
                    ("aggregationTemporality", @json.Json::number(temp_code)),
                    ("dataPoints", @json.Json::array(dps)),
                  ]),
                ),
              ),
            ]),
          ),
        )
      }
    }
  }
  let payload = @json.Json::object(
    Map([
      (
        "resourceMetrics",
        @json.Json::array([
          @json.Json::object(
            Map([
              ("resource", resource.to_otlp_json()),
              (
                "scopeMetrics",
                @json.Json::array([
                  @json.Json::object(
                    Map([
                      (
                        "scope",
                        @json.Json::object(
                          Map([
                            ("name", @json.Json::string(scope_name)),
                            (
                              "version",
                              @json.Json::string(@Concurrent.version()),
                            ),
                          ]),
                        ),
                      ),
                      ("metrics", @json.Json::array(metrics_json)),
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
  (payload, next_counters, next_histograms, next_frequencies)
}

///|
/// Start a scoped OTLP metrics exporter that periodically snapshots `registry`
/// and posts OTLP `resourceMetrics` JSON payloads to `/v1/metrics`
/// (Effect `OtlpMetrics.make`).
pub fn OtlpMetrics::make(
  url~ : String,
  client~ : @Http.HttpClient,
  registry? : @Observe.MetricRegistry,
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  serialization? : OtlpSerialization,
  headers? : @Http.Headers,
  compression~ : String = "none",
  export_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(10L),
  shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(3L),
  temporality~ : AggregationTemporality = Cumulative,
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  request_timeout? : @Concurrent.Duration,
  clock? : @Async.AsyncClock,
  scope? : @Async.AsyncScope,
  group? : @async.TaskGroup,
  flusher? : OtlpFlusher,
) -> OtlpMetrics {
  let effective_clock = match clock {
    Some(c) => c
    None => @Async.AsyncClock::live()
  }
  let resolved_registry = match registry {
    Some(r) => r
    None => @Observe.MetricRegistry::new()
  }
  let resolved_resource = match resource {
    Some(r) => r
    None => OtlpResource::make(service_name?, service_version?, attributes~)
  }
  let scope_name = resolved_resource
    .service_name()
    .unwrap_or("opraying/concurrent")
  let serializer = match serialization {
    Some(s) => s
    None => OtlpSerialization::json()
  }
  let start_time_nanos = effective_clock.current_time_nanos()
  let prev_export_nanos : Ref[Int64] = { val: start_time_nanos, }
  let prev_counters : Ref[Map[String, Double]] = { val: Map([]), }
  let prev_histograms : Ref[Map[String, PrevHistogramState]] = { val: Map([]), }
  let prev_frequencies : Ref[Map[String, Map[String, Int64]]] = {
    val: Map([]),
  }
  let snapshot_seq : Ref[Int64] = { val: 0L, }
  let committed_seq : Ref[Int64] = { val: -1L, }
  let exporter : OtlpExporter[Unit] = OtlpExporter::make(
    url~,
    label="OtlpMetrics",
    client~,
    headers?,
    compression~,
    export_interval~,
    max_batch_size=0,
    concurrency=1,
    export_empty=true,
    shutdown_timeout~,
    retry_schedule?,
    retry_times~,
    request_timeout?,
    clock=effective_clock,
    scope?,
    group?,
    flusher?,
    body=_ => {
      let cur_seq = snapshot_seq.val
      snapshot_seq.val = cur_seq + 1L
      let now_nanos = effective_clock.current_time_nanos()
      let (payload, next_c, next_h, next_f) = build_otlp_metrics_snapshot(
        resolved_registry,
        resolved_resource,
        scope_name,
        temporality,
        start_time_nanos,
        now_nanos,
        prev_export_nanos.val,
        prev_counters.val,
        prev_histograms.val,
        prev_frequencies.val,
      )
      let http_body = serializer.metrics(payload)
      let on_success = () => {
        if temporality is Delta && cur_seq >= committed_seq.val {
          prev_counters.val = next_c
          prev_histograms.val = next_h
          prev_frequencies.val = next_f
          prev_export_nanos.val = now_nanos
          committed_seq.val = cur_seq
        }
      }
      (http_body, on_success)
    },
  )
  {
    registry_: resolved_registry,
    exporter_: exporter,
    temporality_: temporality,
  }
}

///|
/// Return the `@Observe.MetricRegistry` snapshotted by this exporter.
pub fn OtlpMetrics::registry(self : OtlpMetrics) -> @Observe.MetricRegistry {
  self.registry_
}

///|
/// Return the configured `AggregationTemporality` (`Cumulative` or `Delta`).
pub fn OtlpMetrics::temporality(self : OtlpMetrics) -> AggregationTemporality {
  self.temporality_
}

///|
/// Return the underlying `OtlpExporter[Unit]` for diagnostics and inspection.
pub fn OtlpMetrics::exporter(self : OtlpMetrics) -> OtlpExporter[Unit] {
  self.exporter_
}

///|
/// Trigger an immediate metrics snapshot and export it to `/v1/metrics`.
pub async fn OtlpMetrics::flush(self : OtlpMetrics) -> Unit noraise {
  self.exporter_.flush()
}

///|
/// Stop periodic snapshots and perform a cancellation-protected final flush.
pub async fn OtlpMetrics::shutdown(self : OtlpMetrics) -> Unit noraise {
  self.exporter_.shutdown()
}

///|
/// Layer that starts the OTLP metrics exporter created by `OtlpMetrics::make`,
/// providing `@Observe.MetricRegistry` under `OtlpMetrics::tag()` and the shared
/// `OtlpFlusher` under `OtlpFlusher::tag()` (Effect `OtlpMetrics.layer`).
pub fn[E] OtlpMetrics::layer(
  url~ : String,
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  headers? : @Http.Headers,
  compression~ : String = "none",
  export_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(10L),
  shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(3L),
  temporality~ : AggregationTemporality = Cumulative,
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  request_timeout? : @Concurrent.Duration,
  client? : @Http.HttpClient,
  serialization? : OtlpSerialization,
  registry? : @Observe.MetricRegistry,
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
              message: "OtlpMetrics::layer requires HttpClient in Context",
              location: "OtlpMetrics::layer",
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
              message: "OtlpMetrics::layer requires OtlpSerialization in Context",
              location: "OtlpMetrics::layer",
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
          message: "OtlpMetrics::layer failed to load OtlpResource: \{err.pretty()}",
          location: "OtlpMetrics::layer",
        })
    }
    let resolved_registry = match registry {
      Some(r) => r
      None =>
        match input.get(otlp_metrics_tag) {
          Some(r) => r
          None => @Observe.MetricRegistry::new()
        }
    }
    let flusher = input.get(OtlpFlusher::tag())
    let otlp_metrics = OtlpMetrics::make(
      url~,
      client=resolved_client,
      registry=resolved_registry,
      resource=resolved_resource,
      serialization=resolved_ser,
      headers?,
      compression~,
      export_interval~,
      shutdown_timeout~,
      temporality~,
      retry_schedule?,
      retry_times~,
      request_timeout?,
      clock?,
      scope~,
      group?,
      flusher?,
    )
    @Concurrent.Outcome::Success(
      @Layer.Context::make(otlp_metrics_tag, otlp_metrics.registry()),
    )
  })
  inner.provide_merge(OtlpExporter::layer_flusher())
}

///|
/// Create an OTLP metrics layer from OpenTelemetry environment configuration
/// (`OTEL_SDK_DISABLED`, `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT` / `OTEL_EXPORTER_OTLP_ENDPOINT`,
/// `OTEL_METRICS_EXPORTER`, `OTEL_EXPORTER_OTLP_METRICS_HEADERS` / `OTEL_EXPORTER_OTLP_HEADERS`,
/// `OTEL_EXPORTER_OTLP_METRICS_TIMEOUT` / `OTEL_EXPORTER_OTLP_TIMEOUT` / `OTEL_METRIC_EXPORT_TIMEOUT`,
/// `OTEL_METRIC_EXPORT_INTERVAL`, `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE`).
/// When disabled or unconfigured, provides only `OtlpFlusher` (Effect `OtlpMetrics.layerFromConfig`).
pub fn[E] OtlpMetrics::layer_from_config(
  resource? : OtlpResource,
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  headers? : @Http.Headers,
  compression? : String,
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  client? : @Http.HttpClient,
  serialization? : OtlpSerialization,
  registry? : @Observe.MetricRegistry,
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
          message: "OtlpMetrics::layer_from_config invalid OTEL_SDK_DISABLED: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    let endpoint = match otlp_env_endpoint(cfg, "METRICS") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpMetrics::layer_from_config invalid endpoint: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    let exporters = match otlp_env_exporters(cfg, "METRICS") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpMetrics::layer_from_config invalid OTEL_METRICS_EXPORTER: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    if disabled || !otlp_contains_exporter(exporters[:], "otlp") {
      return @Concurrent.Outcome::Success(OtlpExporter::layer_flusher())
    }
    guard endpoint is Some(url) else {
      return @Concurrent.Outcome::Success(OtlpExporter::layer_flusher())
    }
    let parsed_env_headers = match otlp_env_headers(cfg, "METRICS") {
      Ok(h) => h
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpMetrics::layer_from_config invalid headers: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    let env_headers = otlp_merge_headers(parsed_env_headers, headers)
    let effective_compression = match compression {
      Some(c) =>
        match otlp_parse_compression_value("compression", c) {
          Ok(v) => v
          Err(err) =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpMetrics::layer_from_config invalid compression: \{err.pretty()}",
              location: "OtlpMetrics::layer_from_config",
            })
        }
      None =>
        match otlp_env_compression(cfg, "METRICS") {
          Ok(Some(v)) => v
          Ok(None) => "none"
          Err(err) =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpMetrics::layer_from_config invalid compression: \{err.pretty()}",
              location: "OtlpMetrics::layer_from_config",
            })
        }
    }
    let metrics_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_EXPORTER_OTLP_METRICS_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpMetrics::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    let base_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_EXPORTER_OTLP_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpMetrics::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    let export_timeout = match
      otlp_cfg_int_opt(cfg, "OTEL_METRIC_EXPORT_TIMEOUT") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpMetrics::layer_from_config invalid timeout: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    let interval_opt = match
      otlp_cfg_int_opt(cfg, "OTEL_METRIC_EXPORT_INTERVAL") {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpMetrics::layer_from_config invalid interval: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    let temp_str = match
      otlp_cfg_string_opt(
        cfg, "OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE",
      ) {
      Ok(v) => v
      Err(err) =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpMetrics::layer_from_config invalid temporality: \{err.pretty()}",
          location: "OtlpMetrics::layer_from_config",
        })
    }
    let temporality : AggregationTemporality = match temp_str {
      None => Cumulative
      Some(s) =>
        match otlp_trim(s).to_lower() {
          "delta" => Delta
          "cumulative" | "" => Cumulative
          other =>
            return @Concurrent.Outcome::Defect({
              message: "OtlpMetrics::layer_from_config invalid OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE: '\{other}'",
              location: "OtlpMetrics::layer_from_config",
            })
        }
    }
    let shutdown_timeout = match metrics_timeout {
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
    let export_interval = match interval_opt {
      Some(ms) => @Concurrent.Duration::millis(ms.to_int64())
      None => @Concurrent.Duration::seconds(10L)
    }
    @Concurrent.Outcome::Success(
      OtlpMetrics::layer(
        url~,
        resource?,
        service_name?,
        service_version?,
        attributes=attrs_copy[:],
        headers?=env_headers,
        compression=effective_compression,
        export_interval~,
        shutdown_timeout~,
        temporality~,
        retry_schedule?,
        retry_times~,
        request_timeout?=otlp_request_timeout(metrics_timeout, base_timeout),
        client?,
        serialization?,
        registry?,
        clock?,
        group?,
        provider=cfg,
      ),
    )
  })
}
