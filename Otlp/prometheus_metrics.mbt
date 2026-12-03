/// - **Overlay**: higher-order — Prometheus 0.0.4 text exposition formatter and HTTP `/metrics` router/layer.

///|
/// Prometheus text exposition format `Content-Type` header value (`text/plain; version=0.0.4; charset=utf-8`).
pub let prometheus_content_type : String = "text/plain; version=0.0.4; charset=utf-8"

///|
/// Prometheus text exposition formatter and HTTP `/metrics` scraping endpoint
/// (Effect `PrometheusMetrics`).
pub(all) struct PrometheusMetrics {}

///|
fn prom_is_ascii_letter(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn prom_is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn prom_sanitize_metric_name(name : String) -> String {
  let sb = StringBuilder()
  let mut first = true
  let mut last_underscore = false
  for ch in name {
    let valid = prom_is_ascii_letter(ch) ||
      prom_is_ascii_digit(ch) ||
      ch == '_' ||
      ch == ':'
    let mapped = if valid { ch } else { '_' }
    if first {
      first = false
      if prom_is_ascii_digit(mapped) || mapped == ':' {
        sb.write_char('_')
        sb.write_char(mapped)
        last_underscore = false
      } else if mapped == '_' {
        sb.write_char('_')
        last_underscore = true
      } else {
        sb.write_char(mapped)
        last_underscore = false
      }
    } else if mapped == '_' {
      if !last_underscore {
        sb.write_char('_')
        last_underscore = true
      }
    } else {
      sb.write_char(mapped)
      last_underscore = false
    }
  }
  let s = sb.to_string()
  if s.length() > 1 && s.has_suffix("_") {
    let trimmed = StringBuilder()
    let mut idx = 0
    let stop = s.length() - 1
    for ch in s {
      if idx < stop {
        trimmed.write_char(ch)
      }
      idx = idx + 1
    }
    trimmed.to_string()
  } else {
    s
  }
}

///|
fn prom_sanitize_label_name(name : String) -> String {
  let sb = StringBuilder()
  let mut first = true
  let mut last_underscore = false
  for ch in name {
    let valid = prom_is_ascii_letter(ch) || prom_is_ascii_digit(ch) || ch == '_'
    let mapped = if valid { ch } else { '_' }
    if first {
      first = false
      if prom_is_ascii_digit(mapped) {
        sb.write_char('_')
        sb.write_char(mapped)
        last_underscore = false
      } else if mapped == '_' {
        sb.write_char('_')
        last_underscore = true
      } else {
        sb.write_char(mapped)
        last_underscore = false
      }
    } else if mapped == '_' {
      if !last_underscore {
        sb.write_char('_')
        last_underscore = true
      }
    } else {
      sb.write_char(mapped)
      last_underscore = false
    }
  }
  sb.to_string()
}

///|
fn prom_escape_help(text : String) -> String {
  let sb = StringBuilder()
  for ch in text {
    if ch == '\\' {
      sb.write_string("\\\\")
    } else if ch == '\n' {
      sb.write_string("\\n")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn prom_escape_label_value(value : String) -> String {
  let sb = StringBuilder()
  for ch in value {
    if ch == '\\' {
      sb.write_string("\\\\")
    } else if ch == '"' {
      sb.write_string("\\\"")
    } else if ch == '\n' {
      sb.write_string("\\n")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn prom_format_double(value : Double) -> String {
  if value.is_nan() {
    "NaN"
  } else if value.is_pos_inf() {
    "+Inf"
  } else if value.is_neg_inf() {
    "-Inf"
  } else {
    value.to_string()
  }
}

///|
fn prom_write_labels(
  sb : StringBuilder,
  labels : ArrayView[(String, String)],
  extra? : (String, String),
) -> Unit {
  let mut count = 0
  let write_pair = (k : String, v : String) => {
    if count == 0 {
      sb.write_char('{')
    } else {
      sb.write_char(',')
    }
    sb.write_string(prom_sanitize_label_name(k))
    sb.write_string("=\"")
    sb.write_string(prom_escape_label_value(v))
    sb.write_char('"')
    count = count + 1
  }
  for pair in labels {
    let (k, v) = pair
    if k == "unit" || k == "time_unit" {
      continue
    }
    write_pair(k, v)
  }
  if extra is Some((ek, ev)) {
    write_pair(ek, ev)
  }
  if count > 0 {
    sb.write_char('}')
  }
}

///|
fn prom_snapshot_meta(
  prefix_str : String,
  mapper : (String) -> String,
  snap : @Observe.MetricSnapshot,
) -> (String, String, String) {
  match snap {
    CounterSnapshot(name~, description~, ..) =>
      (
        "\{prefix_str}\{prom_sanitize_metric_name(mapper(name))}",
        description,
        "counter",
      )
    GaugeSnapshot(name~, description~, ..) =>
      (
        "\{prefix_str}\{prom_sanitize_metric_name(mapper(name))}",
        description,
        "gauge",
      )
    HistogramSnapshot(name~, description~, ..) =>
      (
        "\{prefix_str}\{prom_sanitize_metric_name(mapper(name))}",
        description,
        "histogram",
      )
    SummarySnapshot(name~, description~, ..) =>
      (
        "\{prefix_str}\{prom_sanitize_metric_name(mapper(name))}",
        description,
        "summary",
      )
    FrequencySnapshot(name~, description~, ..) =>
      (
        "\{prefix_str}\{prom_sanitize_metric_name(mapper(name))}",
        description,
        "counter",
      )
  }
}

///|
/// Format all metrics in `registry` into Prometheus text exposition format
/// (version 0.0.4), grouping series into families with one `# HELP`/`# TYPE`
/// header each. Metric names go through `metric_name_mapper` (identity when
/// omitted) and are then sanitized; label values and HELP text are escaped
/// (Effect `PrometheusMetrics.formatUnsafe`).
pub fn PrometheusMetrics::format_unsafe(
  registry : @Observe.MetricRegistry,
  prefix~ : String = "",
  metric_name_mapper? : (String) -> String,
) -> String {
  let mapper : (String) -> String = match metric_name_mapper {
    Some(f) => f
    None => name => name
  }
  let prefix_str = if prefix.is_empty() {
    ""
  } else {
    "\{prom_sanitize_metric_name(prefix)}_"
  }
  let sb = StringBuilder()
  let snaps = registry.snapshot()
  let family_order : Array[String] = []
  let family_groups : Map[String, Array[@Observe.MetricSnapshot]] = Map([])
  for snap in snaps {
    let (pname, _, _) = prom_snapshot_meta(prefix_str, mapper, snap)
    match family_groups.get(pname) {
      Some(group) => group.push(snap)
      None => {
        family_order.push(pname)
        family_groups[pname] = [snap]
      }
    }
  }
  for pname in family_order {
    if family_groups.get(pname) is Some(group) {
      let (_, description, prom_type) = prom_snapshot_meta(
        prefix_str,
        mapper,
        group[0],
      )
      if !description.is_empty() {
        sb.write_string("# HELP ")
        sb.write_string(pname)
        sb.write_char(' ')
        sb.write_string(prom_escape_help(description))
        sb.write_char('\n')
      }
      sb.write_string("# TYPE ")
      sb.write_string(pname)
      sb.write_char(' ')
      sb.write_string(prom_type)
      sb.write_char('\n')
      for snap in group {
        match snap {
          CounterSnapshot(labels~, value~, ..) => {
            sb.write_string(pname)
            prom_write_labels(sb, labels[:])
            sb.write_char(' ')
            sb.write_string(prom_format_double(value))
            sb.write_char('\n')
          }
          GaugeSnapshot(labels~, value~, ..) => {
            sb.write_string(pname)
            prom_write_labels(sb, labels[:])
            sb.write_char(' ')
            sb.write_string(prom_format_double(value))
            sb.write_char('\n')
          }
          HistogramSnapshot(labels~, buckets~, count~, sum~, ..) => {
            for b in buckets {
              let (le, c) = b
              if le.is_pos_inf() {
                continue
              }
              sb.write_string(pname)
              sb.write_string("_bucket")
              prom_write_labels(
                sb,
                labels[:],
                extra=("le", prom_format_double(le)),
              )
              sb.write_char(' ')
              sb.write_string(c.to_string())
              sb.write_char('\n')
            }
            sb.write_string(pname)
            sb.write_string("_bucket")
            prom_write_labels(sb, labels[:], extra=("le", "+Inf"))
            sb.write_char(' ')
            sb.write_string(count.to_string())
            sb.write_char('\n')
            sb.write_string(pname)
            sb.write_string("_sum")
            prom_write_labels(sb, labels[:])
            sb.write_char(' ')
            sb.write_string(prom_format_double(sum))
            sb.write_char('\n')
            sb.write_string(pname)
            sb.write_string("_count")
            prom_write_labels(sb, labels[:])
            sb.write_char(' ')
            sb.write_string(count.to_string())
            sb.write_char('\n')
          }
          SummarySnapshot(labels~, quantiles~, count~, sum~, ..) => {
            // Like Effect, only quantiles with a value are written.
            for pair in quantiles {
              guard pair is (q, Some(v)) else { continue }
              sb.write_string(pname)
              prom_write_labels(
                sb,
                labels[:],
                extra=("quantile", prom_format_double(q)),
              )
              sb.write_char(' ')
              sb.write_string(prom_format_double(v))
              sb.write_char('\n')
            }
            sb.write_string(pname)
            sb.write_string("_sum")
            prom_write_labels(sb, labels[:])
            sb.write_char(' ')
            sb.write_string(prom_format_double(sum))
            sb.write_char('\n')
            sb.write_string(pname)
            sb.write_string("_count")
            prom_write_labels(sb, labels[:])
            sb.write_char(' ')
            sb.write_string(count.to_string())
            sb.write_char('\n')
          }
          FrequencySnapshot(labels~, counts~, ..) =>
            for pair in counts {
              let (k, c) = pair
              sb.write_string(pname)
              prom_write_labels(sb, labels[:], extra=("key", k))
              sb.write_char(' ')
              sb.write_string(c.to_string())
              sb.write_char('\n')
            }
        }
      }
    }
  }
  sb.to_string()
}

///|
/// Format all metrics from the `@Observe.MetricRegistry` stored in `context`
/// (under `OtlpMetrics::tag()`) to Prometheus 0.0.4 text format. Returns `""`
/// if no registry is registered in `context` (Effect `PrometheusMetrics.format`).
pub fn PrometheusMetrics::format(
  context : @Layer.Context,
  prefix~ : String = "",
  metric_name_mapper? : (String) -> String,
) -> String {
  match context.get(OtlpMetrics::tag()) {
    Some(registry) =>
      PrometheusMetrics::format_unsafe(registry, prefix~, metric_name_mapper?)
    None => ""
  }
}

///|
/// Build an `@Http.HttpRouter` serving Prometheus text exposition format
/// (`text/plain; version=0.0.4; charset=utf-8`) on `GET <path>` (default `"/metrics"`).
pub fn PrometheusMetrics::to_router(
  registry : @Observe.MetricRegistry,
  path~ : String = "/metrics",
  prefix~ : String = "",
  metric_name_mapper? : (String) -> String,
) -> @Http.HttpRouter {
  @Http.HttpRouter::empty().get(path, _req => {
    let body = PrometheusMetrics::format_unsafe(
      registry,
      prefix~,
      metric_name_mapper?,
    )
    @Concurrent.Outcome::Success(
      @Http.HttpServerResponse::text(body, content_type=prometheus_content_type),
    )
  })
}

///|
/// Layer that mounts a Prometheus `GET <path>` scraping route (default `"/metrics"`,
/// `Content-Type: text/plain; version=0.0.4; charset=utf-8`) onto any existing
/// `@Http.HttpRouter` in the input `@Layer.Context` (or a new router if absent)
/// and provides the resulting `@Http.HttpRouter` under `@Http.HttpRouter::tag()`
/// (Effect `PrometheusMetrics.layerHttp`).
pub fn[E] PrometheusMetrics::layer_http(
  registry? : @Observe.MetricRegistry,
  path~ : String = "/metrics",
  prefix~ : String = "",
  metric_name_mapper? : (String) -> String,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((input, _scope) => {
    let resolved_registry = match registry {
      Some(r) => r
      None =>
        match input.get(OtlpMetrics::tag()) {
          Some(r) => r
          None => @Observe.MetricRegistry::new()
        }
    }
    let base_router = input
      .get(@Http.HttpRouter::tag())
      .unwrap_or(@Http.HttpRouter::empty())
    let prom_router = PrometheusMetrics::to_router(
      resolved_registry,
      path~,
      prefix~,
      metric_name_mapper?,
    )
    @Concurrent.Outcome::Success(
      @Layer.Context::make(
        @Http.HttpRouter::tag(),
        base_router.concat(prom_router),
      ),
    )
  })
}
