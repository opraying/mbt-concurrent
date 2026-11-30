/// - **Overlay**: builder-values — `Counter`, `Gauge`, `Histogram`, `Summary`, cardinality-bounded `Frequency`, multi-dimensional labels, and Prometheus/OTLP-compatible `MetricRegistry`.

///|
fn lexical_compare_str(a : String, b : String) -> Int32 {
  let len_a = a.length()
  let len_b = b.length()
  let min_len = if len_a < len_b { len_a } else { len_b }
  for i in 0..<min_len {
    let ca = a.code_unit_at(i)
    let cb = b.code_unit_at(i)
    if ca < cb {
      return -1
    } else if ca > cb {
      return 1
    }
  }
  if len_a < len_b {
    -1
  } else if len_a > len_b {
    1
  } else {
    0
  }
}

///|
fn canonicalize_labels(
  raw : ArrayView[(String, String)],
) -> Array[(String, String)] {
  if raw.is_empty() {
    return []
  }
  let map : Map[String, String] = Map([])
  for pair in raw {
    map[pair.0] = pair.1
  }
  let keys : Array[String] = []
  map.each((k, _v) => keys.push(k))
  keys.sort_by(lexical_compare_str)
  let out : Array[(String, String)] = []
  for k in keys {
    if map.get(k) is Some(v) {
      out.push((k, v))
    }
  }
  out
}

///|
fn merge_labels(
  base : Array[(String, String)],
  extra : ArrayView[(String, String)],
) -> Array[(String, String)] {
  let combined : Array[(String, String)] = []
  for pair in base {
    combined.push(pair)
  }
  for pair in extra {
    combined.push(pair)
  }
  canonicalize_labels(combined[:])
}

///|
fn metric_registry_key(
  name : String,
  labels : Array[(String, String)],
) -> String {
  if labels.is_empty() {
    return name
  }
  let sb = StringBuilder()
  sb.write_string(name)
  sb.write_char('{')
  for i in 0..<labels.length() {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(escape_prom_label(labels[i].0))
    sb.write_char('=')
    sb.write_char('"')
    sb.write_string(escape_prom_label(labels[i].1))
    sb.write_char('"')
  }
  sb.write_char('}')
  sb.to_string()
}

///|
/// Monotonic counter metric supporting non-negative increments and multi-dimensional labels.
pub struct Counter {
  priv name_val : String
  priv description_val : String
  priv labels_val : Array[(String, String)]
  priv registry : MetricRegistry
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
/// Return a copy of the canonicalized `(key, value)` labels attached to this `Counter`.
pub fn Counter::labels(self : Counter) -> Array[(String, String)] {
  self.labels_val.copy()
}

///|
/// Return a labeled child `Counter` registered in the same `MetricRegistry`,
/// merging `labels` onto this counter's existing labels.
pub fn Counter::tagged(
  self : Counter,
  labels : ArrayView[(String, String)],
) -> Counter {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.counter_with_labels(
    self.name_val,
    merged[:],
    description=self.description_val,
  )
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
/// Point-in-time gauge metric supporting arbitrary `set`, `inc`, and `dec` updates
/// and multi-dimensional labels.
pub struct Gauge {
  priv name_val : String
  priv description_val : String
  priv labels_val : Array[(String, String)]
  priv registry : MetricRegistry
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
/// Return a copy of the canonicalized `(key, value)` labels attached to this `Gauge`.
pub fn Gauge::labels(self : Gauge) -> Array[(String, String)] {
  self.labels_val.copy()
}

///|
/// Return a labeled child `Gauge` registered in the same `MetricRegistry`,
/// merging `labels` onto this gauge's existing labels.
pub fn Gauge::tagged(
  self : Gauge,
  labels : ArrayView[(String, String)],
) -> Gauge {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.gauge_with_labels(
    self.name_val,
    merged[:],
    description=self.description_val,
  )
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
/// Distribution histogram with explicit sorted bucket upper bounds, multi-dimensional
/// labels, and exact `count`, `sum`, `min`, and `max` tracking.
pub struct Histogram {
  priv name_val : String
  priv description_val : String
  priv labels_val : Array[(String, String)]
  priv registry : MetricRegistry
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
fn normalize_quantiles(raw : ArrayView[Double]) -> Array[Double] {
  let clamped : Array[Double] = []
  for q in raw {
    let v = if q < 0.0 { 0.0 } else if q > 1.0 { 1.0 } else { q }
    clamped.push(v)
  }
  clamped.sort()
  let dedup : Array[Double] = []
  for q in clamped {
    if dedup.is_empty() || dedup[dedup.length() - 1] != q {
      dedup.push(q)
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
/// Return a copy of the canonicalized `(key, value)` labels attached to this `Histogram`.
pub fn Histogram::labels(self : Histogram) -> Array[(String, String)] {
  self.labels_val.copy()
}

///|
/// Return a labeled child `Histogram` registered in the same `MetricRegistry`,
/// preserving bucket boundaries and merging `labels`.
pub fn Histogram::tagged(
  self : Histogram,
  labels : ArrayView[(String, String)],
) -> Histogram {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.histogram_with_labels(
    self.name_val,
    self.bounds[:],
    merged[:],
    description=self.description_val,
  )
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
/// Streaming quantile summary backed by a bounded O(1) ring-buffer sample reservoir
/// with exact `count`, `sum`, `min`, `max`, and linear-interpolated quantile estimation.
pub struct Summary {
  priv name_val : String
  priv description_val : String
  priv labels_val : Array[(String, String)]
  priv registry : MetricRegistry
  priv quantiles_val : Array[Double]
  priv max_samples_val : Int32
  priv samples : Array[Double]
  priv mut write_idx : Int32
  priv mut count_val : Int64
  priv mut sum_val : Double
  priv mut min_val : Double?
  priv mut max_val : Double?
}

///|
fn compute_sorted_quantile(sorted : Array[Double], q : Double) -> Double? {
  let n = sorted.length()
  if n == 0 {
    return None
  }
  if n == 1 {
    return Some(sorted[0])
  }
  let clamped = if q < 0.0 { 0.0 } else if q > 1.0 { 1.0 } else { q }
  let pos = clamped * (n - 1).to_double()
  let lo = pos.to_int()
  let hi = if lo + 1 < n { lo + 1 } else { n - 1 }
  let frac = pos - lo.to_double()
  Some(sorted[lo] + (sorted[hi] - sorted[lo]) * frac)
}

///|
/// Return the metric name of this `Summary`.
pub fn Summary::name(self : Summary) -> String {
  self.name_val
}

///|
/// Return the help description of this `Summary`.
pub fn Summary::description(self : Summary) -> String {
  self.description_val
}

///|
/// Return a copy of the canonicalized `(key, value)` labels attached to this `Summary`.
pub fn Summary::labels(self : Summary) -> Array[(String, String)] {
  self.labels_val.copy()
}

///|
/// Return a labeled child `Summary` registered in the same `MetricRegistry`,
/// preserving configured quantiles and reservoir size while merging `labels`.
pub fn Summary::tagged(
  self : Summary,
  labels : ArrayView[(String, String)],
) -> Summary {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.summary_with_labels(
    self.name_val,
    merged[:],
    quantiles=self.quantiles_val[:],
    max_samples=self.max_samples_val,
    description=self.description_val,
  )
}

///|
/// Record a single observation `value` into this `Summary` reservoir in O(1) time.
pub fn Summary::observe(self : Summary, value : Double) -> Unit {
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
  if self.max_samples_val > 0 {
    if self.samples.length() < self.max_samples_val {
      self.samples.push(value)
    } else {
      self.samples[self.write_idx] = value
      self.write_idx = (self.write_idx + 1) % self.max_samples_val
    }
  }
}

///|
/// Return the total number of recorded observations.
pub fn Summary::count(self : Summary) -> Int64 {
  self.count_val
}

///|
/// Return the sum of all recorded observations.
pub fn Summary::sum(self : Summary) -> Double {
  self.sum_val
}

///|
/// Return the minimum recorded observation, or `None` if empty.
pub fn Summary::min(self : Summary) -> Double? {
  self.min_val
}

///|
/// Return the maximum recorded observation, or `None` if empty.
pub fn Summary::max(self : Summary) -> Double? {
  self.max_val
}

///|
/// Estimate the `q`-th quantile (`0.0 <= q <= 1.0`) over the bounded sample reservoir
/// using linear interpolation, returning `None` if no samples are stored.
pub fn Summary::quantile(self : Summary, q : Double) -> Double? {
  if self.samples.is_empty() {
    return None
  }
  let sorted = self.samples.copy()
  sorted.sort()
  compute_sorted_quantile(sorted, q)
}

///|
/// Compute `(quantile, estimated_value)` pairs for all configured quantiles of this `Summary`.
pub fn Summary::quantiles_snapshot(self : Summary) -> Array[(Double, Double)] {
  if self.samples.is_empty() || self.quantiles_val.is_empty() {
    return []
  }
  let sorted = self.samples.copy()
  sorted.sort()
  let out : Array[(Double, Double)] = []
  for q in self.quantiles_val {
    if compute_sorted_quantile(sorted, q) is Some(v) {
      out.push((q, v))
    }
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
  priv labels_val : Array[(String, String)]
  priv registry : MetricRegistry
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
/// Return a copy of the canonicalized `(key, value)` labels attached to this `Frequency`.
pub fn Frequency::labels(self : Frequency) -> Array[(String, String)] {
  self.labels_val.copy()
}

///|
/// Return a labeled child `Frequency` registered in the same `MetricRegistry`,
/// preserving `max_distinct_keys` and merging `labels`.
pub fn Frequency::tagged(
  self : Frequency,
  labels : ArrayView[(String, String)],
) -> Frequency {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.frequency_with_labels(
    self.name_val,
    merged[:],
    max_distinct_keys=self.max_distinct_keys_val,
    description=self.description_val,
  )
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
  CounterSnapshot(
    name~ : String,
    description~ : String,
    labels~ : Array[(String, String)],
    value~ : Double,
  )
  GaugeSnapshot(
    name~ : String,
    description~ : String,
    labels~ : Array[(String, String)],
    value~ : Double,
  )
  HistogramSnapshot(
    name~ : String,
    description~ : String,
    labels~ : Array[(String, String)],
    buckets~ : Array[(Double, Int64)],
    count~ : Int64,
    sum~ : Double,
    min~ : Double?,
    max~ : Double?,
  )
  SummarySnapshot(
    name~ : String,
    description~ : String,
    labels~ : Array[(String, String)],
    quantiles~ : Array[(Double, Double)],
    count~ : Int64,
    sum~ : Double,
    min~ : Double?,
    max~ : Double?,
  )
  FrequencySnapshot(
    name~ : String,
    description~ : String,
    labels~ : Array[(String, String)],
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
  RegSummary(Summary)
  RegFrequency(Frequency)
}

///|
/// Central metric registry providing idempotent registration, multi-dimensional labels,
/// point-in-time snapshots, Prometheus text exposition, and OTLP JSON export.
pub struct MetricRegistry {
  priv metrics : Map[String, RegisteredMetric]
  priv order : Array[String]
}

///|
/// Create an empty `MetricRegistry`.
#alias(make)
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
  self.counter_with_labels(name, [][:], description~)
}

///|
/// Register or retrieve a labeled `Counter` identified by `name` and canonicalized `labels`.
pub fn MetricRegistry::counter_with_labels(
  self : MetricRegistry,
  name : String,
  labels : ArrayView[(String, String)],
  description~ : String = "",
) -> Counter {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key(name, canon)
  match self.metrics.get(key) {
    Some(RegCounter(c)) => c
    _ => {
      let c : Counter = {
        name_val: name,
        description_val: description,
        labels_val: canon,
        registry: self,
        count: 0.0,
      }
      if !self.metrics.contains(key) {
        self.order.push(key)
      }
      self.metrics[key] = RegCounter(c)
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
  self.gauge_with_labels(name, [][:], description~)
}

///|
/// Register or retrieve a labeled `Gauge` identified by `name` and canonicalized `labels`.
pub fn MetricRegistry::gauge_with_labels(
  self : MetricRegistry,
  name : String,
  labels : ArrayView[(String, String)],
  description~ : String = "",
) -> Gauge {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key(name, canon)
  match self.metrics.get(key) {
    Some(RegGauge(g)) => g
    _ => {
      let g : Gauge = {
        name_val: name,
        description_val: description,
        labels_val: canon,
        registry: self,
        current: 0.0,
      }
      if !self.metrics.contains(key) {
        self.order.push(key)
      }
      self.metrics[key] = RegGauge(g)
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
  self.histogram_with_labels(name, buckets, [][:], description~)
}

///|
/// Register or retrieve a labeled `Histogram` identified by `name` and canonicalized `labels`.
pub fn MetricRegistry::histogram_with_labels(
  self : MetricRegistry,
  name : String,
  buckets : ArrayView[Double],
  labels : ArrayView[(String, String)],
  description~ : String = "",
) -> Histogram {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key(name, canon)
  match self.metrics.get(key) {
    Some(RegHistogram(h)) => h
    _ => {
      let bounds = normalize_buckets(buckets)
      let hits = Array::make(bounds.length() + 1, 0L)
      let h : Histogram = {
        name_val: name,
        description_val: description,
        labels_val: canon,
        registry: self,
        bounds,
        bucket_hits: hits,
        count_val: 0L,
        sum_val: 0.0,
        min_val: None,
        max_val: None,
      }
      if !self.metrics.contains(key) {
        self.order.push(key)
      }
      self.metrics[key] = RegHistogram(h)
      h
    }
  }
}

///|
/// Register or retrieve a bounded-reservoir `Summary` named `name`.
pub fn MetricRegistry::summary(
  self : MetricRegistry,
  name : String,
  quantiles~ : ArrayView[Double] = [0.5, 0.9, 0.95, 0.99][:],
  max_samples~ : Int32 = 1024,
  description~ : String = "",
) -> Summary {
  self.summary_with_labels(name, [][:], quantiles~, max_samples~, description~)
}

///|
/// Register or retrieve a labeled bounded-reservoir `Summary` identified by `name` and canonicalized `labels`.
pub fn MetricRegistry::summary_with_labels(
  self : MetricRegistry,
  name : String,
  labels : ArrayView[(String, String)],
  quantiles~ : ArrayView[Double] = [0.5, 0.9, 0.95, 0.99][:],
  max_samples~ : Int32 = 1024,
  description~ : String = "",
) -> Summary {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key(name, canon)
  match self.metrics.get(key) {
    Some(RegSummary(s)) => s
    _ => {
      let cap = if max_samples < 0 { 0 } else { max_samples }
      let s : Summary = {
        name_val: name,
        description_val: description,
        labels_val: canon,
        registry: self,
        quantiles_val: normalize_quantiles(quantiles),
        max_samples_val: cap,
        samples: [],
        write_idx: 0,
        count_val: 0L,
        sum_val: 0.0,
        min_val: None,
        max_val: None,
      }
      if !self.metrics.contains(key) {
        self.order.push(key)
      }
      self.metrics[key] = RegSummary(s)
      s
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
  self.frequency_with_labels(name, [][:], max_distinct_keys~, description~)
}

///|
/// Register or retrieve a labeled cardinality-bounded `Frequency` counter identified by `name` and canonicalized `labels`.
pub fn MetricRegistry::frequency_with_labels(
  self : MetricRegistry,
  name : String,
  labels : ArrayView[(String, String)],
  max_distinct_keys~ : Int32 = 256,
  description~ : String = "",
) -> Frequency {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key(name, canon)
  match self.metrics.get(key) {
    Some(RegFrequency(f)) => f
    _ => {
      let cap = if max_distinct_keys < 0 { 0 } else { max_distinct_keys }
      let f : Frequency = {
        name_val: name,
        description_val: description,
        labels_val: canon,
        registry: self,
        max_distinct_keys_val: cap,
        counts: Map([]),
        key_order: [],
        other_val: 0L,
      }
      if !self.metrics.contains(key) {
        self.order.push(key)
      }
      self.metrics[key] = RegFrequency(f)
      f
    }
  }
}

///|
/// Capture an ordered snapshot of every registered metric.
pub fn MetricRegistry::snapshot(self : MetricRegistry) -> Array[MetricSnapshot] {
  let out : Array[MetricSnapshot] = []
  for key in self.order {
    match self.metrics.get(key) {
      Some(RegCounter(c)) =>
        out.push(
          CounterSnapshot(
            name=c.name_val,
            description=c.description_val,
            labels=c.labels_val.copy(),
            value=c.count,
          ),
        )
      Some(RegGauge(g)) =>
        out.push(
          GaugeSnapshot(
            name=g.name_val,
            description=g.description_val,
            labels=g.labels_val.copy(),
            value=g.current,
          ),
        )
      Some(RegHistogram(h)) =>
        out.push(
          HistogramSnapshot(
            name=h.name_val,
            description=h.description_val,
            labels=h.labels_val.copy(),
            buckets=h.cumulative_buckets(),
            count=h.count_val,
            sum=h.sum_val,
            min=h.min_val,
            max=h.max_val,
          ),
        )
      Some(RegSummary(s)) =>
        out.push(
          SummarySnapshot(
            name=s.name_val,
            description=s.description_val,
            labels=s.labels_val.copy(),
            quantiles=s.quantiles_snapshot(),
            count=s.count_val,
            sum=s.sum_val,
            min=s.min_val,
            max=s.max_val,
          ),
        )
      Some(RegFrequency(f)) =>
        out.push(
          FrequencySnapshot(
            name=f.name_val,
            description=f.description_val,
            labels=f.labels_val.copy(),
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
fn sanitize_prom_label_name(name : String) -> String {
  let sb = StringBuilder()
  let mut idx = 0
  for ch in name {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      ch == '_' ||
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
fn write_prom_labels(
  sb : StringBuilder,
  base : Array[(String, String)],
  extra? : (String, String),
) -> Unit {
  let has_extra = extra is Some(_)
  if base.is_empty() && !has_extra {
    return
  }
  sb.write_char('{')
  let mut first = true
  if extra is Some((ek, ev)) {
    sb.write_string(sanitize_prom_label_name(ek))
    sb.write_string("=\"")
    sb.write_string(escape_prom_label(ev))
    sb.write_char('"')
    first = false
  }
  for pair in base {
    if !first {
      sb.write_char(',')
    }
    sb.write_string(sanitize_prom_label_name(pair.0))
    sb.write_string("=\"")
    sb.write_string(escape_prom_label(pair.1))
    sb.write_char('"')
    first = false
  }
  sb.write_char('}')
}

///|
fn snapshot_prom_meta(
  prefix : String,
  snap : MetricSnapshot,
) -> (String, String, String) {
  match snap {
    CounterSnapshot(name~, description~, ..) =>
      (sanitize_prom_name(prefix, name), description, "counter")
    GaugeSnapshot(name~, description~, ..) =>
      (sanitize_prom_name(prefix, name), description, "gauge")
    HistogramSnapshot(name~, description~, ..) =>
      (sanitize_prom_name(prefix, name), description, "histogram")
    SummarySnapshot(name~, description~, ..) =>
      (sanitize_prom_name(prefix, name), description, "summary")
    FrequencySnapshot(name~, description~, ..) =>
      (sanitize_prom_name(prefix, name), description, "counter")
  }
}

///|
/// Render all registered metrics in Prometheus text exposition format (version 0.0.4),
/// grouping labeled series by metric family and escaping all label values.
pub fn MetricRegistry::to_prometheus_text(
  self : MetricRegistry,
  prefix~ : String = "",
) -> String {
  let sb = StringBuilder()
  let snaps = self.snapshot()
  let family_order : Array[String] = []
  let family_groups : Map[String, Array[MetricSnapshot]] = Map([])
  for snap in snaps {
    let (pname, _, _) = snapshot_prom_meta(prefix, snap)
    match family_groups.get(pname) {
      Some(group) => group.push(snap)
      None => {
        family_order.push(pname)
        family_groups[pname] = [snap]
      }
    }
  }
  for pname in family_order {
    match family_groups.get(pname) {
      None => ()
      Some(group) => {
        let (_, description, prom_type) = snapshot_prom_meta(prefix, group[0])
        if !description.is_empty() {
          sb.write_string("# HELP ")
          sb.write_string(pname)
          sb.write_char(' ')
          sb.write_string(escape_prom_help(description))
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
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(value.to_string())
              sb.write_char('\n')
            }
            GaugeSnapshot(labels~, value~, ..) => {
              sb.write_string(pname)
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(value.to_string())
              sb.write_char('\n')
            }
            HistogramSnapshot(labels~, buckets~, count~, sum~, ..) => {
              for b in buckets {
                let (le, c) = b
                sb.write_string(pname)
                sb.write_string("_bucket")
                write_prom_labels(sb, labels, extra=("le", le.to_string()))
                sb.write_char(' ')
                sb.write_string(c.to_string())
                sb.write_char('\n')
              }
              sb.write_string(pname)
              sb.write_string("_bucket")
              write_prom_labels(sb, labels, extra=("le", "+Inf"))
              sb.write_char(' ')
              sb.write_string(count.to_string())
              sb.write_char('\n')
              sb.write_string(pname)
              sb.write_string("_sum")
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(sum.to_string())
              sb.write_char('\n')
              sb.write_string(pname)
              sb.write_string("_count")
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(count.to_string())
              sb.write_char('\n')
            }
            SummarySnapshot(labels~, quantiles~, count~, sum~, ..) => {
              for pair in quantiles {
                let (q, v) = pair
                sb.write_string(pname)
                write_prom_labels(sb, labels, extra=("quantile", q.to_string()))
                sb.write_char(' ')
                sb.write_string(v.to_string())
                sb.write_char('\n')
              }
              sb.write_string(pname)
              sb.write_string("_sum")
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(sum.to_string())
              sb.write_char('\n')
              sb.write_string(pname)
              sb.write_string("_count")
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(count.to_string())
              sb.write_char('\n')
            }
            FrequencySnapshot(labels~, counts~, ..) =>
              for pair in counts {
                let (k, c) = pair
                sb.write_string(pname)
                write_prom_labels(sb, labels, extra=("value", k))
                sb.write_char(' ')
                sb.write_string(c.to_string())
                sb.write_char('\n')
              }
          }
        }
      }
    }
  }
  sb.to_string()
}

///|
/// Serialize all registered metrics as an OpenTelemetry OTLP JSON (`resourceMetrics`) payload.
pub fn MetricRegistry::to_otlp_json(
  self : MetricRegistry,
  service_name~ : String = "mbt-concurrent",
) -> String {
  let metrics_json : Array[@json.Json] = []
  for snap in self.snapshot() {
    match snap {
      CounterSnapshot(name~, description~, labels~, value~) =>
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
                    ("aggregationTemporality", @json.Json::number(2.0)),
                    (
                      "dataPoints",
                      @json.Json::array([
                        @json.Json::object(
                          Map([
                            ("attributes", otlp_string_attributes(labels)),
                            ("asDouble", @json.Json::number(value)),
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
                            ("attributes", otlp_string_attributes(labels)),
                            ("asDouble", @json.Json::number(value)),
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
        let explicit_bounds : Array[@json.Json] = []
        let bucket_counts : Array[@json.Json] = []
        let mut prev_cum = 0L
        for b in buckets {
          let (le, cum) = b
          explicit_bounds.push(@json.Json::number(le))
          let delta = if cum >= prev_cum { cum - prev_cum } else { 0L }
          bucket_counts.push(@json.Json::string(delta.to_string()))
          prev_cum = cum
        }
        let overflow = if count >= prev_cum { count - prev_cum } else { 0L }
        bucket_counts.push(@json.Json::string(overflow.to_string()))
        let dp : Map[String, @json.Json] = Map([
          ("attributes", otlp_string_attributes(labels)),
          ("count", @json.Json::string(count.to_string())),
          ("sum", @json.Json::number(sum)),
          ("explicitBounds", @json.Json::array(explicit_bounds)),
          ("bucketCounts", @json.Json::array(bucket_counts)),
        ])
        if min is Some(mn) {
          dp["min"] = @json.Json::number(mn)
        }
        if max is Some(mx) {
          dp["max"] = @json.Json::number(mx)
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
                    ("aggregationTemporality", @json.Json::number(2.0)),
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
                ("quantile", @json.Json::number(q)),
                ("value", @json.Json::number(v)),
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
                            ("attributes", otlp_string_attributes(labels)),
                            ("count", @json.Json::string(count.to_string())),
                            ("sum", @json.Json::number(sum)),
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
        let dps : Array[@json.Json] = []
        for pair in counts {
          let (k, c) = pair
          let attrs = labels.copy()
          attrs.push(("value", k))
          dps.push(
            @json.Json::object(
              Map([
                ("attributes", otlp_string_attributes(attrs)),
                ("asInt", @json.Json::string(c.to_string())),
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
                "sum",
                @json.Json::object(
                  Map([
                    ("isMonotonic", @json.Json::boolean(true)),
                    ("aggregationTemporality", @json.Json::number(2.0)),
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
  let root = @json.Json::object(
    Map([
      (
        "resourceMetrics",
        @json.Json::array([
          @json.Json::object(
            Map([
              (
                "resource",
                @json.Json::object(
                  Map([
                    (
                      "attributes",
                      otlp_string_attributes([("service.name", service_name)]),
                    ),
                  ]),
                ),
              ),
              (
                "scopeMetrics",
                @json.Json::array([
                  @json.Json::object(
                    Map([
                      (
                        "scope",
                        @json.Json::object(
                          Map([
                            (
                              "name",
                              @json.Json::string("opraying/concurrent/Observe"),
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
  root.stringify()
}
