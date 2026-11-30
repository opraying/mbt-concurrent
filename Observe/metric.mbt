/// - **Overlay**: builder-values — `Counter`, `Gauge`, `Histogram`, cardinality-bounded `Frequency`, and Prometheus-compatible `MetricRegistry`.

///|
/// Monotonic counter metric supporting non-negative increments.
pub struct Counter {
  priv name_val : String
  priv description_val : String
  priv mut count : Double
}

///|
/// Return the metric name of this `Counter`.
pub fn Counter::name(self : Counter) -> String {
  self.name_val
}

///|
/// Return the help description of this `Counter`.
pub fn Counter::description(self : Counter) -> String {
  self.description_val
}

///|
/// Increment this `Counter` by `delta` (ignores negative deltas to preserve monotonicity).
pub fn Counter::inc(self : Counter, delta~ : Double = 1.0) -> Unit {
  if delta > 0.0 {
    self.count = self.count + delta
  }
}

///|
/// Return the current cumulative value of this `Counter`.
pub fn Counter::value(self : Counter) -> Double {
  self.count
}

///|
/// Point-in-time gauge metric supporting arbitrary `set`, `inc`, and `dec` updates.
pub struct Gauge {
  priv name_val : String
  priv description_val : String
  priv mut current : Double
}

///|
/// Return the metric name of this `Gauge`.
pub fn Gauge::name(self : Gauge) -> String {
  self.name_val
}

///|
/// Return the help description of this `Gauge`.
pub fn Gauge::description(self : Gauge) -> String {
  self.description_val
}

///|
/// Set this `Gauge` to `value`.
pub fn Gauge::set(self : Gauge, value : Double) -> Unit {
  self.current = value
}

///|
/// Increase this `Gauge` by `delta`.
pub fn Gauge::inc(self : Gauge, delta~ : Double = 1.0) -> Unit {
  self.current = self.current + delta
}

///|
/// Decrease this `Gauge` by `delta`.
pub fn Gauge::dec(self : Gauge, delta~ : Double = 1.0) -> Unit {
  self.current = self.current - delta
}

///|
/// Return the current value of this `Gauge`.
pub fn Gauge::value(self : Gauge) -> Double {
  self.current
}

///|
/// Distribution histogram with explicit sorted bucket upper bounds and exact
/// `count`, `sum`, `min`, and `max` tracking.
pub struct Histogram {
  priv name_val : String
  priv description_val : String
  priv bounds : Array[Double]
  priv bucket_hits : Array[Int64]
  priv mut count_val : Int64
  priv mut sum_val : Double
  priv mut min_val : Double?
  priv mut max_val : Double?
}

///|
fn normalize_buckets(raw : ArrayView[Double]) -> Array[Double] {
  let sorted : Array[Double] = []
  for b in raw {
    sorted.push(b)
  }
  sorted.sort()
  let dedup : Array[Double] = []
  for b in sorted {
    if dedup.is_empty() || dedup[dedup.length() - 1] != b {
      dedup.push(b)
    }
  }
  dedup
}

///|
/// Return the metric name of this `Histogram`.
pub fn Histogram::name(self : Histogram) -> String {
  self.name_val
}

///|
/// Return the help description of this `Histogram`.
pub fn Histogram::description(self : Histogram) -> String {
  self.description_val
}

///|
/// Return a copy of the sorted bucket upper bounds.
pub fn Histogram::boundaries(self : Histogram) -> Array[Double] {
  self.bounds.copy()
}

///|
/// Record a single observation `value` into this `Histogram`.
pub fn Histogram::observe(self : Histogram, value : Double) -> Unit {
  self.count_val = self.count_val + 1L
  self.sum_val = self.sum_val + value
  match self.min_val {
    Some(cur) => if value < cur { self.min_val = Some(value) }
    None => self.min_val = Some(value)
  }
  match self.max_val {
    Some(cur) => if value > cur { self.max_val = Some(value) }
    None => self.max_val = Some(value)
  }
  let mut lo = 0
  let mut hi = self.bounds.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if value <= self.bounds[mid] {
      hi = mid
    } else {
      lo = mid + 1
    }
  }
  if lo < self.bucket_hits.length() {
    self.bucket_hits[lo] = self.bucket_hits[lo] + 1L
  }
}

///|
/// Return the total number of recorded observations.
pub fn Histogram::count(self : Histogram) -> Int64 {
  self.count_val
}

///|
/// Return the sum of all recorded observations.
pub fn Histogram::sum(self : Histogram) -> Double {
  self.sum_val
}

///|
/// Return the minimum recorded observation, or `None` if empty.
pub fn Histogram::min(self : Histogram) -> Double? {
  self.min_val
}

///|
/// Return the maximum recorded observation, or `None` if empty.
pub fn Histogram::max(self : Histogram) -> Double? {
  self.max_val
}

///|
/// Return cumulative `(upper_bound, count)` pairs for all configured buckets.
pub fn Histogram::cumulative_buckets(
  self : Histogram,
) -> Array[(Double, Int64)] {
  let out : Array[(Double, Int64)] = []
  let mut running = 0L
  for i in 0..<self.bounds.length() {
    running = running + self.bucket_hits[i]
    out.push((self.bounds[i], running))
  }
  out
}

///|
/// Cardinality-bounded categorical frequency counter.
/// Once `max_distinct_keys` distinct keys have been observed, all additional unseen
/// keys are aggregated into the `"__other__"` overflow bucket to prevent cardinality OOM.
pub struct Frequency {
  priv name_val : String
  priv description_val : String
  priv max_distinct_keys_val : Int32
  priv counts : Map[String, Int64]
  priv key_order : Array[String]
  priv mut other_val : Int64
}

///|
/// Overflow bucket label used by `Frequency` when `max_distinct_keys` is exceeded.
pub let frequency_overflow_bucket : String = "__other__"

///|
/// Return the metric name of this `Frequency` counter.
pub fn Frequency::name(self : Frequency) -> String {
  self.name_val
}

///|
/// Return the help description of this `Frequency` counter.
pub fn Frequency::description(self : Frequency) -> String {
  self.description_val
}

///|
/// Return the maximum number of distinct keys retained before overflowing into `"__other__"`.
pub fn Frequency::max_distinct_keys(self : Frequency) -> Int32 {
  self.max_distinct_keys_val
}

///|
/// Record `count` occurrences of `key` (ignores non-positive counts).
pub fn Frequency::record(
  self : Frequency,
  key : String,
  count~ : Int64 = 1L,
) -> Unit {
  if count <= 0L {
    return
  }
  if key == frequency_overflow_bucket {
    self.other_val = self.other_val + count
    return
  }
  match self.counts.get(key) {
    Some(cur) => self.counts[key] = cur + count
    None =>
      if self.counts.length() < self.max_distinct_keys_val {
        self.counts[key] = count
        self.key_order.push(key)
      } else {
        self.other_val = self.other_val + count
      }
  }
}

///|
/// Return the observed count for `key` (or the overflow count for `"__other__"`).
pub fn Frequency::count_of(self : Frequency, key : String) -> Int64 {
  if key == frequency_overflow_bucket {
    return self.other_val
  }
  match self.counts.get(key) {
    Some(c) => c
    None => 0L
  }
}

///|
/// Return the number of distinct non-overflow keys currently stored (bounded by `max_distinct_keys`).
pub fn Frequency::distinct_count(self : Frequency) -> Int32 {
  self.counts.length()
}

///|
/// Return the cumulative count aggregated in the `"__other__"` overflow bucket.
pub fn Frequency::other_count(self : Frequency) -> Int64 {
  self.other_val
}

///|
/// Return all `(key, count)` entries including `"__other__"` when non-zero.
pub fn Frequency::entries(self : Frequency) -> Array[(String, Int64)] {
  let out : Array[(String, Int64)] = []
  for k in self.key_order {
    if self.counts.get(k) is Some(c) {
      out.push((k, c))
    }
  }
  if self.other_val > 0L {
    out.push((frequency_overflow_bucket, self.other_val))
  }
  out
}

///|
/// Immutable point-in-time snapshot of a registered metric.
#derive(Eq, @debug.Debug)
pub(all) enum MetricSnapshot {
  CounterSnapshot(name~ : String, description~ : String, value~ : Double)
  GaugeSnapshot(name~ : String, description~ : String, value~ : Double)
  HistogramSnapshot(
    name~ : String,
    description~ : String,
    buckets~ : Array[(Double, Int64)],
    count~ : Int64,
    sum~ : Double,
    min~ : Double?,
    max~ : Double?,
  )
  FrequencySnapshot(
    name~ : String,
    description~ : String,
    counts~ : Array[(String, Int64)],
    max_distinct_keys~ : Int32,
  )
}

///|
pub impl Show for MetricSnapshot with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend MetricSnapshot with Show::{output}

///|
priv enum RegisteredMetric {
  RegCounter(Counter)
  RegGauge(Gauge)
  RegHistogram(Histogram)
  RegFrequency(Frequency)
}

///|
/// Central metric registry providing idempotent registration, point-in-time snapshots,
/// and Prometheus text exposition formatting.
pub struct MetricRegistry {
  priv metrics : Map[String, RegisteredMetric]
  priv order : Array[String]
}

///|
/// Create an empty `MetricRegistry`.
pub fn MetricRegistry::new() -> MetricRegistry {
  { metrics: Map([]), order: [], }
}

///|
/// Register or retrieve a `Counter` named `name`.
pub fn MetricRegistry::counter(
  self : MetricRegistry,
  name : String,
  description~ : String = "",
) -> Counter {
  match self.metrics.get(name) {
    Some(RegCounter(c)) => c
    _ => {
      let c : Counter = {
        name_val: name,
        description_val: description,
        count: 0.0,
      }
      if !self.metrics.contains(name) {
        self.order.push(name)
      }
      self.metrics[name] = RegCounter(c)
      c
    }
  }
}

///|
/// Register or retrieve a `Gauge` named `name`.
pub fn MetricRegistry::gauge(
  self : MetricRegistry,
  name : String,
  description~ : String = "",
) -> Gauge {
  match self.metrics.get(name) {
    Some(RegGauge(g)) => g
    _ => {
      let g : Gauge = {
        name_val: name,
        description_val: description,
        current: 0.0,
      }
      if !self.metrics.contains(name) {
        self.order.push(name)
      }
      self.metrics[name] = RegGauge(g)
      g
    }
  }
}

///|
/// Register or retrieve a `Histogram` named `name` with explicit upper-bound `buckets`.
pub fn MetricRegistry::histogram(
  self : MetricRegistry,
  name : String,
  buckets : ArrayView[Double],
  description~ : String = "",
) -> Histogram {
  match self.metrics.get(name) {
    Some(RegHistogram(h)) => h
    _ => {
      let bounds = normalize_buckets(buckets)
      let hits = Array::make(bounds.length() + 1, 0L)
      let h : Histogram = {
        name_val: name,
        description_val: description,
        bounds,
        bucket_hits: hits,
        count_val: 0L,
        sum_val: 0.0,
        min_val: None,
        max_val: None,
      }
      if !self.metrics.contains(name) {
        self.order.push(name)
      }
      self.metrics[name] = RegHistogram(h)
      h
    }
  }
}

///|
/// Register or retrieve a cardinality-bounded `Frequency` counter named `name`.
pub fn MetricRegistry::frequency(
  self : MetricRegistry,
  name : String,
  max_distinct_keys~ : Int32 = 256,
  description~ : String = "",
) -> Frequency {
  match self.metrics.get(name) {
    Some(RegFrequency(f)) => f
    _ => {
      let cap = if max_distinct_keys < 0 { 0 } else { max_distinct_keys }
      let f : Frequency = {
        name_val: name,
        description_val: description,
        max_distinct_keys_val: cap,
        counts: Map([]),
        key_order: [],
        other_val: 0L,
      }
      if !self.metrics.contains(name) {
        self.order.push(name)
      }
      self.metrics[name] = RegFrequency(f)
      f
    }
  }
}

///|
/// Capture an ordered snapshot of every registered metric.
pub fn MetricRegistry::snapshot(self : MetricRegistry) -> Array[MetricSnapshot] {
  let out : Array[MetricSnapshot] = []
  for name in self.order {
    match self.metrics.get(name) {
      Some(RegCounter(c)) =>
        out.push(
          CounterSnapshot(
            name=c.name_val,
            description=c.description_val,
            value=c.count,
          ),
        )
      Some(RegGauge(g)) =>
        out.push(
          GaugeSnapshot(
            name=g.name_val,
            description=g.description_val,
            value=g.current,
          ),
        )
      Some(RegHistogram(h)) =>
        out.push(
          HistogramSnapshot(
            name=h.name_val,
            description=h.description_val,
            buckets=h.cumulative_buckets(),
            count=h.count_val,
            sum=h.sum_val,
            min=h.min_val,
            max=h.max_val,
          ),
        )
      Some(RegFrequency(f)) =>
        out.push(
          FrequencySnapshot(
            name=f.name_val,
            description=f.description_val,
            counts=f.entries(),
            max_distinct_keys=f.max_distinct_keys_val,
          ),
        )
      None => ()
    }
  }
  out
}

///|
fn sanitize_prom_name(prefix : String, name : String) -> String {
  let raw = if prefix.is_empty() { name } else { "\{prefix}_\{name}" }
  let sb = StringBuilder()
  let mut idx = 0
  for ch in raw {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      ch == '_' ||
      ch == ':' ||
      (idx > 0 && ch >= '0' && ch <= '9')
    if ok {
      sb.write_char(ch)
    } else {
      sb.write_char('_')
    }
    idx = idx + 1
  }
  sb.to_string()
}

///|
fn escape_prom_help(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    match ch {
      '\\' => sb.write_string("\\\\")
      '\n' => sb.write_string("\\n")
      _ => sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn escape_prom_label(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    match ch {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      _ => sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Render all registered metrics in Prometheus text exposition format (version 0.0.4).
pub fn MetricRegistry::to_prometheus_text(
  self : MetricRegistry,
  prefix~ : String = "",
) -> String {
  let sb = StringBuilder()
  let snaps = self.snapshot()
  for snap in snaps {
    match snap {
      CounterSnapshot(name~, description~, value~) => {
        let pname = sanitize_prom_name(prefix, name)
        if !description.is_empty() {
          sb.write_string("# HELP ")
          sb.write_string(pname)
          sb.write_char(' ')
          sb.write_string(escape_prom_help(description))
          sb.write_char('\n')
        }
        sb.write_string("# TYPE ")
        sb.write_string(pname)
        sb.write_string(" counter\n")
        sb.write_string(pname)
        sb.write_char(' ')
        sb.write_string(value.to_string())
        sb.write_char('\n')
      }
      GaugeSnapshot(name~, description~, value~) => {
        let pname = sanitize_prom_name(prefix, name)
        if !description.is_empty() {
          sb.write_string("# HELP ")
          sb.write_string(pname)
          sb.write_char(' ')
          sb.write_string(escape_prom_help(description))
          sb.write_char('\n')
        }
        sb.write_string("# TYPE ")
        sb.write_string(pname)
        sb.write_string(" gauge\n")
        sb.write_string(pname)
        sb.write_char(' ')
        sb.write_string(value.to_string())
        sb.write_char('\n')
      }
      HistogramSnapshot(name~, description~, buckets~, count~, sum~, ..) => {
        let pname = sanitize_prom_name(prefix, name)
        if !description.is_empty() {
          sb.write_string("# HELP ")
          sb.write_string(pname)
          sb.write_char(' ')
          sb.write_string(escape_prom_help(description))
          sb.write_char('\n')
        }
        sb.write_string("# TYPE ")
        sb.write_string(pname)
        sb.write_string(" histogram\n")
        for b in buckets {
          let (le, c) = b
          sb.write_string(pname)
          sb.write_string("_bucket{le=\"")
          sb.write_string(le.to_string())
          sb.write_string("\"} ")
          sb.write_string(c.to_string())
          sb.write_char('\n')
        }
        sb.write_string(pname)
        sb.write_string("_bucket{le=\"+Inf\"} ")
        sb.write_string(count.to_string())
        sb.write_char('\n')
        sb.write_string(pname)
        sb.write_string("_sum ")
        sb.write_string(sum.to_string())
        sb.write_char('\n')
        sb.write_string(pname)
        sb.write_string("_count ")
        sb.write_string(count.to_string())
        sb.write_char('\n')
      }
      FrequencySnapshot(name~, description~, counts~, ..) => {
        let pname = sanitize_prom_name(prefix, name)
        if !description.is_empty() {
          sb.write_string("# HELP ")
          sb.write_string(pname)
          sb.write_char(' ')
          sb.write_string(escape_prom_help(description))
          sb.write_char('\n')
        }
        sb.write_string("# TYPE ")
        sb.write_string(pname)
        sb.write_string(" counter\n")
        for pair in counts {
          let (k, c) = pair
          sb.write_string(pname)
          sb.write_string("{value=\"")
          sb.write_string(escape_prom_label(k))
          sb.write_string("\"} ")
          sb.write_string(c.to_string())
          sb.write_char('\n')
        }
      }
    }
  }
  sb.to_string()
}
