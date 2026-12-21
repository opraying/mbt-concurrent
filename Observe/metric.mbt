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
/// Registry key of one series: the metric kind, `name` and canonical `labels`. The
/// kind is part of the identity (Effect `Metric` keys series by type, id, and
/// attributes), so a counter and a gauge with the same name and labels are distinct
/// series and registering one never replaces the other.
fn metric_registry_key(
  kind : String,
  name : String,
  labels : Array[(String, String)],
) -> String {
  let sb = StringBuilder()
  sb.write_string(kind)
  sb.write_char(' ')
  sb.write_string(name)
  if labels.is_empty() {
    return sb.to_string()
  }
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
/// Immutable sorted histogram bucket boundaries (excluding the implicit `+Inf` overflow bucket).
#derive(Eq, @debug.Debug)
pub struct MetricBoundaries {
  priv values_val : Array[Double]
}

///|
pub impl Show for MetricBoundaries with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend MetricBoundaries with Show::{output}

///|
fn normalize_positive_boundaries(raw : ArrayView[Double]) -> Array[Double] {
  let valid : Array[Double] = []
  for b in raw {
    if b == b && b > 0.0 && !b.is_inf() {
      valid.push(b)
    }
  }
  valid.sort()
  let dedup : Array[Double] = []
  for b in valid {
    if dedup.is_empty() || dedup[dedup.length() - 1] != b {
      dedup.push(b)
    }
  }
  dedup
}

///|
/// Build normalized histogram bucket boundaries from `values`, retaining finite positive
/// bounds in ascending deduplicated order (`+Inf` is automatically tracked by `Histogram`).
pub fn MetricBoundaries::from_array(
  values : ArrayView[Double],
) -> MetricBoundaries {
  { values_val: normalize_positive_boundaries(values), }
}

///|
/// Build linearly spaced histogram bucket boundaries starting at `start` with step `width`.
/// Produces `count - 1` finite bounds (`start + i * width`), matching Effect's `count`
/// total buckets including the implicit `+Inf` bucket.
pub fn MetricBoundaries::linear(
  start~ : Double,
  width~ : Double,
  count~ : Int32,
) -> MetricBoundaries {
  let raw : Array[Double] = []
  if count > 1 {
    for i in 0..<(count - 1) {
      raw.push(start + i.to_double() * width)
    }
  }
  { values_val: normalize_positive_boundaries(raw[:]), }
}

///|
/// Build exponentially spaced histogram bucket boundaries starting at `start` and
/// multiplying by `factor` each step (`start * factor^i`). Produces `count - 1` finite
/// bounds, matching Effect's `count` total buckets including the implicit `+Inf` bucket.
pub fn MetricBoundaries::exponential(
  start~ : Double,
  factor~ : Double,
  count~ : Int32,
) -> MetricBoundaries {
  let raw : Array[Double] = []
  if count > 1 && start == start && factor == factor && factor > 0.0 {
    let mut cur = start
    for _ in 0..<(count - 1) {
      if cur.is_inf() || cur != cur {
        break
      }
      raw.push(cur)
      cur = cur * factor
    }
  }
  { values_val: normalize_positive_boundaries(raw[:]), }
}

///|
/// Return a copy of the sorted finite boundary upper bounds.
pub fn MetricBoundaries::values(self : MetricBoundaries) -> Array[Double] {
  self.values_val.copy()
}

///|
/// Contravariant metric input adapter returned by `map_input` on `Counter`, `Gauge`,
/// `Histogram`, `Summary`, and `Frequency`.
pub struct MetricRecorder[In] {
  priv record_fn : (In) -> Unit
}

///|
/// Record an input value into the underlying metric.
#alias(update)
pub fn[In] MetricRecorder::record(
  self : MetricRecorder[In],
  input : In,
) -> Unit {
  (self.record_fn)(input)
}

///|
/// Contravariantly adapt this `MetricRecorder[In]` to accept `In2` inputs via `f`.
pub fn[In, In2] MetricRecorder::map_input(
  self : MetricRecorder[In],
  f : (In2) -> In,
) -> MetricRecorder[In2] {
  let inner = self.record_fn
  { record_fn: input => inner(f(input)), }
}

///|
/// Bind a constant `value` so every invocation of the returned thunk records `value`.
pub fn[In] MetricRecorder::with_constant_input(
  self : MetricRecorder[In],
  value : In,
) -> () -> Unit {
  let inner = self.record_fn
  () => inner(value)
}

///|
/// Monotonic counter metric supporting non-negative increments and multi-dimensional labels.
pub struct Counter {
  priv name_val : String
  priv description_val : String
  priv labels_val : Array[(String, String)]
  priv registry : MetricRegistry
  priv incremental_val : Bool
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
/// Return `true` if this `Counter` enforces monotonic non-negative updates (`incremental=true`).
pub fn Counter::is_incremental(self : Counter) -> Bool {
  self.incremental_val
}

///|
/// Return a labeled child `Counter` registered in the same `MetricRegistry`,
/// merging `labels` onto this counter's existing labels and preserving `incremental`.
#alias(tagged_with_labels)
#alias(with_attributes)
pub fn Counter::tagged(
  self : Counter,
  labels : ArrayView[(String, String)],
) -> Counter {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.counter(
    self.name_val,
    labels=merged[:],
    description=self.description_val,
    incremental=self.incremental_val,
  )
}

///|
/// Update this `Counter` by adding `delta`. Allows negative deltas unless
/// `incremental=true`, and always ignores `NaN`.
pub fn Counter::inc(self : Counter, delta~ : Double = 1.0) -> Unit {
  if delta != delta {
    return
  }
  if self.incremental_val && delta < 0.0 {
    return
  }
  self.count = self.count + delta
}

///|
/// Update this `Counter` by adding `delta` (Effect `Metric.update` counterpart).
pub fn Counter::update(self : Counter, delta : Double) -> Unit {
  self.inc(delta~)
}

///|
/// Modify this `Counter` by adding `delta` (Effect `Metric.modify` counterpart).
pub fn Counter::modify(self : Counter, delta : Double) -> Unit {
  self.inc(delta~)
}

///|
/// Adapt this `Counter` to accept arbitrary input `In` values mapped to `Double` deltas via `f`.
pub fn[In] Counter::map_input(
  self : Counter,
  f : (In) -> Double,
) -> MetricRecorder[In] {
  { record_fn: input => self.inc(delta=f(input)), }
}

///|
/// Bind a constant `delta` increment, returning a zero-argument recorder thunk.
pub fn Counter::with_constant_input(
  self : Counter,
  delta : Double,
) -> () -> Unit {
  () => self.inc(delta~)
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
#alias(tagged_with_labels)
#alias(with_attributes)
pub fn Gauge::tagged(
  self : Gauge,
  labels : ArrayView[(String, String)],
) -> Gauge {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.gauge(
    self.name_val,
    labels=merged[:],
    description=self.description_val,
  )
}

///|
/// Set this `Gauge` to `value`.
pub fn Gauge::set(self : Gauge, value : Double) -> Unit {
  self.current = value
}

///|
/// Update this `Gauge` by setting it to `value` (Effect `Metric.update` counterpart).
pub fn Gauge::update(self : Gauge, value : Double) -> Unit {
  self.set(value)
}

///|
/// Modify this `Gauge` by adding signed `delta` (Effect `Metric.modify` counterpart).
pub fn Gauge::modify(self : Gauge, delta : Double) -> Unit {
  self.inc(delta~)
}

///|
/// Adapt this `Gauge` to accept arbitrary input `In` values mapped to `Double` values via `f`.
pub fn[In] Gauge::map_input(
  self : Gauge,
  f : (In) -> Double,
) -> MetricRecorder[In] {
  { record_fn: input => self.set(f(input)), }
}

///|
/// Bind a constant `value` update, returning a zero-argument recorder thunk.
pub fn Gauge::with_constant_input(self : Gauge, value : Double) -> () -> Unit {
  () => self.set(value)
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
    // NaN is not a usable bucket bound (and would break the sort order).
    if b == b {
      sorted.push(b)
    }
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
    // A NaN quantile has no meaning and would break the sort order.
    if q != q {
      continue
    }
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
#alias(tagged_with_labels)
#alias(with_attributes)
pub fn Histogram::tagged(
  self : Histogram,
  labels : ArrayView[(String, String)],
) -> Histogram {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.histogram(
    self.name_val,
    self.bounds[:],
    labels=merged[:],
    description=self.description_val,
  )
}

///|
/// Return a copy of the sorted bucket upper bounds.
pub fn Histogram::boundaries(self : Histogram) -> Array[Double] {
  self.bounds.copy()
}

///|
/// Record a single observation `value` into this `Histogram` (ignores `NaN`).
pub fn Histogram::observe(self : Histogram, value : Double) -> Unit {
  if value != value {
    return
  }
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
/// Update this `Histogram` by observing `value` (Effect `Metric.update` counterpart).
pub fn Histogram::update(self : Histogram, value : Double) -> Unit {
  self.observe(value)
}

///|
/// Modify this `Histogram` by observing `value` (Effect `Metric.modify` counterpart).
pub fn Histogram::modify(self : Histogram, value : Double) -> Unit {
  self.observe(value)
}

///|
/// Record a finite `@Concurrent.Duration` into this `Histogram` in milliseconds.
pub fn Histogram::observe_duration(
  self : Histogram,
  duration : @Concurrent.Duration,
) -> Unit {
  if duration.to_nanos() is Some(ns) {
    self.observe(ns.to_double() / 1_000_000.0)
  }
}

///|
/// Measure elapsed time of a synchronous `body` using `clock` (guaranteed via `defer`
/// even if `body` raises) and record the elapsed milliseconds into this `Histogram`.
pub fn[A] Histogram::time_sync(
  self : Histogram,
  clock : @Concurrent.Clock,
  body : () -> A raise?,
) -> A raise? {
  let start = clock.now_ms()
  defer {
    let now = clock.now_ms()
    let elapsed = if now >= start { now - start } else { 0L }
    self.observe(elapsed.to_double())
  }
  body()
}

///|
/// Measure elapsed time of an async `body` using `clock` (guaranteed via `defer`
/// even under cancellation) and record the elapsed milliseconds into this `Histogram`.
pub async fn[A, E] Histogram::time_async(
  self : Histogram,
  clock : @Concurrent.Clock,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  let start = clock.now_ms()
  defer {
    let now = clock.now_ms()
    let elapsed = if now >= start { now - start } else { 0L }
    self.observe(elapsed.to_double())
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("histogram timer cancelled before start"),
    )
  }
  match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "histogram timer body raised: \{@debug.to_string(err)}",
            location: "Histogram::time_async",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("histogram timer cancelled"),
      )
  }
}

///|
/// Adapt this `Histogram` to accept arbitrary input `In` values mapped to `Double` via `f`.
pub fn[In] Histogram::map_input(
  self : Histogram,
  f : (In) -> Double,
) -> MetricRecorder[In] {
  { record_fn: input => self.observe(f(input)), }
}

///|
/// Bind a constant `value` observation, returning a zero-argument recorder thunk.
pub fn Histogram::with_constant_input(
  self : Histogram,
  value : Double,
) -> () -> Unit {
  () => self.observe(value)
}

///|
/// Return a point-in-time `MetricSnapshot::HistogramSnapshot` of this `Histogram`.
pub fn Histogram::value(self : Histogram) -> MetricSnapshot {
  HistogramSnapshot(
    name=self.name_val,
    description=self.description_val,
    labels=self.labels_val.copy(),
    buckets=self.cumulative_buckets(),
    count=self.count_val,
    sum=self.sum_val,
    min=self.min_val,
    max=self.max_val,
  )
}

///|
/// Streaming quantile summary backed by a bounded O(1) ring-buffer sample reservoir
/// with exact lifetime `count`, `sum`, `min`, `max`, an optional sliding `max_age_ms`
/// window for the quantile samples, and nearest-rank quantiles (Effect `Metric.summary`).
pub struct Summary {
  priv name_val : String
  priv description_val : String
  priv labels_val : Array[(String, String)]
  priv registry : MetricRegistry
  priv quantiles_val : Array[Double]
  priv max_samples_val : Int32
  priv samples : Array[Double]
  priv sample_timestamps : Array[Int64]
  priv max_age_ms_val : Int64?
  priv clock : @Concurrent.Clock?
  priv mut write_idx : Int32
  priv mut count_val : Int64
  priv mut sum_val : Double
  priv mut min_val : Double?
  priv mut max_val : Double?
}

///|
/// Nearest-rank quantile (Effect's `Metric.summary`): the largest sample `v` such
/// that at most `q * n` samples are `<= v`, i.e. `sorted[ceil(q * n) - 1]`; `q <= 0`
/// is the minimum and `q >= 1` the maximum.
fn compute_sorted_quantile(sorted : Array[Double], q : Double) -> Double? {
  let n = sorted.length()
  if n == 0 {
    return None
  }
  if q <= 0.0 {
    return Some(sorted[0])
  }
  if q >= 1.0 {
    return Some(sorted[n - 1])
  }
  let rank = (q * n.to_double()).ceil().to_int() - 1
  let idx = if rank < 0 { 0 } else if rank >= n { n - 1 } else { rank }
  Some(sorted[idx])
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
/// preserving configured quantiles, reservoir size, and sliding window while merging `labels`.
#alias(tagged_with_labels)
#alias(with_attributes)
pub fn Summary::tagged(
  self : Summary,
  labels : ArrayView[(String, String)],
) -> Summary {
  let merged = merge_labels(self.labels_val, labels)
  match self.max_age_ms_val {
    Some(max_age_ms) =>
      self.registry.summary(
        self.name_val,
        max_age_ms~,
        quantiles=self.quantiles_val[:],
        max_samples=self.max_samples_val,
        clock?=self.clock,
        description=self.description_val,
        labels=merged[:],
      )
    None =>
      self.registry.summary(
        self.name_val,
        labels=merged[:],
        quantiles=self.quantiles_val[:],
        max_samples=self.max_samples_val,
        description=self.description_val,
      )
  }
}

///|
/// Record a single observation `value` at explicit `timestamp_ms` into this `Summary`
/// reservoir in O(1) time.
pub fn Summary::observe_at(
  self : Summary,
  value : Double,
  timestamp_ms : Int64,
) -> Unit {
  if value != value {
    return
  }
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
      self.sample_timestamps.push(timestamp_ms)
    } else {
      self.samples[self.write_idx] = value
      self.sample_timestamps[self.write_idx] = timestamp_ms
      self.write_idx = (self.write_idx + 1) % self.max_samples_val
    }
  }
}

///|
/// Record a single observation `value` into this `Summary` reservoir in O(1) time.
pub fn Summary::observe(self : Summary, value : Double) -> Unit {
  let ts = match self.clock {
    Some(clk) => clk.now_ms()
    None => 0L
  }
  self.observe_at(value, ts)
}

///|
/// Update this `Summary` by observing `value` (Effect `Metric.update` counterpart).
pub fn Summary::update(self : Summary, value : Double) -> Unit {
  self.observe(value)
}

///|
/// Modify this `Summary` by observing `value` (Effect `Metric.modify` counterpart).
pub fn Summary::modify(self : Summary, value : Double) -> Unit {
  self.observe(value)
}

///|
/// Adapt this `Summary` to accept arbitrary input `In` values mapped to `Double` via `f`.
pub fn[In] Summary::map_input(
  self : Summary,
  f : (In) -> Double,
) -> MetricRecorder[In] {
  { record_fn: input => self.observe(f(input)), }
}

///|
/// Bind a constant `value` observation, returning a zero-argument recorder thunk.
pub fn Summary::with_constant_input(
  self : Summary,
  value : Double,
) -> () -> Unit {
  () => self.observe(value)
}

///|
fn Summary::active_sorted_samples(self : Summary) -> Array[Double] {
  let out : Array[Double] = []
  match (self.max_age_ms_val, self.clock) {
    (Some(max_age), Some(clk)) => {
      let now = clk.now_ms()
      for i in 0..<self.samples.length() {
        let age = now - self.sample_timestamps[i]
        if age >= 0L && age <= max_age {
          out.push(self.samples[i])
        }
      }
    }
    _ =>
      for s in self.samples {
        out.push(s)
      }
  }
  out.sort()
  out
}

///|

///|
fn Summary::window_stats(self : Summary) -> (Int64, Double, Double?, Double?) {
  (self.count_val, self.sum_val, self.min_val, self.max_val)
}

///|
/// Return the number of recorded observations over the summary's lifetime.
pub fn Summary::count(self : Summary) -> Int64 {
  self.window_stats().0
}

///|
/// Return the sum of recorded observations over the summary's lifetime.
pub fn Summary::sum(self : Summary) -> Double {
  self.window_stats().1
}

///|
/// Return the minimum recorded observation over the summary's lifetime, or `None` if empty.
pub fn Summary::min(self : Summary) -> Double? {
  self.window_stats().2
}

///|
/// Return the maximum recorded observation over the summary's lifetime, or `None` if empty.
pub fn Summary::max(self : Summary) -> Double? {
  self.window_stats().3
}

///|
/// Return the nearest-rank `q`-th quantile (`0.0 <= q <= 1.0`) over the active bounded
/// sample reservoir (samples no older than `max_age_ms`), or `None` if none are active.
pub fn Summary::quantile(self : Summary, q : Double) -> Double? {
  let sorted = self.active_sorted_samples()
  if sorted.is_empty() {
    return None
  }
  compute_sorted_quantile(sorted, q)
}

///|
/// Compute a `(quantile, estimated_value)` pair for every configured quantile of
/// this `Summary`, like Effect's `SummaryState.quantiles`: the value is `None`
/// when the active window has no sample for it.
pub fn Summary::quantiles_snapshot(self : Summary) -> Array[(Double, Double?)] {
  if self.quantiles_val.is_empty() {
    return []
  }
  let sorted = self.active_sorted_samples()
  self.quantiles_val.map(q => (q, compute_sorted_quantile(sorted, q)))
}

///|
/// Return a point-in-time `MetricSnapshot::SummarySnapshot` of this `Summary`.
pub fn Summary::value(self : Summary) -> MetricSnapshot {
  let (count, sum, min, max) = self.window_stats()
  SummarySnapshot(
    name=self.name_val,
    description=self.description_val,
    labels=self.labels_val.copy(),
    quantiles=self.quantiles_snapshot(),
    count~,
    sum~,
    min~,
    max~,
  )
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
#alias(tagged_with_labels)
#alias(with_attributes)
pub fn Frequency::tagged(
  self : Frequency,
  labels : ArrayView[(String, String)],
) -> Frequency {
  let merged = merge_labels(self.labels_val, labels)
  self.registry.frequency(
    self.name_val,
    labels=merged[:],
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
/// Update this `Frequency` by recording one occurrence of `key` (Effect `Metric.update` counterpart).
pub fn Frequency::update(self : Frequency, key : String) -> Unit {
  self.record(key)
}

///|
/// Modify this `Frequency` by recording one occurrence of `key` (Effect `Metric.modify` counterpart).
pub fn Frequency::modify(self : Frequency, key : String) -> Unit {
  self.record(key)
}

///|
/// Adapt this `Frequency` to accept arbitrary input `In` values mapped to `String` keys via `f`.
pub fn[In] Frequency::map_input(
  self : Frequency,
  f : (In) -> String,
) -> MetricRecorder[In] {
  { record_fn: input => self.record(f(input)), }
}

///|
/// Bind a constant `key` occurrence, returning a zero-argument recorder thunk.
pub fn Frequency::with_constant_input(
  self : Frequency,
  key : String,
) -> () -> Unit {
  () => self.record(key)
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
/// Return a point-in-time `MetricSnapshot::FrequencySnapshot` of this `Frequency`.
pub fn Frequency::value(self : Frequency) -> MetricSnapshot {
  FrequencySnapshot(
    name=self.name_val,
    description=self.description_val,
    labels=self.labels_val.copy(),
    counts=self.entries(),
    max_distinct_keys=self.max_distinct_keys_val,
  )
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
    quantiles~ : Array[(Double, Double?)],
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
  RegCustom(() -> MetricSnapshot)
}

///|
/// Handle returned by `MetricRegistry::register_unsafe` allowing synchronous
/// unregistration of a dynamically registered metric producer.
pub struct MetricRegistration {
  priv unregister_fn : () -> Bool
}

///|
/// Unregister the associated metric entry from its `MetricRegistry`.
/// Returns `true` if the entry was still present and removed.
pub fn MetricRegistration::unregister(self : MetricRegistration) -> Bool {
  (self.unregister_fn)()
}

///|
/// Central metric registry providing idempotent registration, multi-dimensional labels,
/// point-in-time snapshots, Prometheus text exposition, and OTLP JSON export.
///
/// A series is identified by its kind, name and labels (Effect `Metric` parity):
/// asking for the same kind, name and labels again returns the existing metric, while a
/// different kind under the same name and labels (say a gauge next to a counter)
/// registers a separate series and never replaces the existing one. Exporters render
/// both; keep names unique per kind for a valid Prometheus exposition.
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
/// Register or retrieve the `Counter` identified by `name` and canonicalized `labels`
/// (default none). Pass `incremental=true` to enforce monotonic non-negative updates
/// (default `false`).
pub fn MetricRegistry::counter(
  self : MetricRegistry,
  name : String,
  labels~ : ArrayView[(String, String)] = [][:],
  description~ : String = "",
  incremental~ : Bool = false,
) -> Counter {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key("counter", name, canon)
  match self.metrics.get(key) {
    Some(RegCounter(c)) => c
    _ => {
      let c : Counter = {
        name_val: name,
        description_val: description,
        labels_val: canon,
        registry: self,
        incremental_val: incremental,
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
/// Register or retrieve the `Gauge` identified by `name` and canonicalized `labels`
/// (default none).
pub fn MetricRegistry::gauge(
  self : MetricRegistry,
  name : String,
  labels~ : ArrayView[(String, String)] = [][:],
  description~ : String = "",
) -> Gauge {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key("gauge", name, canon)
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
/// Register or retrieve the `Histogram` identified by `name` and canonicalized
/// `labels` (default none), with explicit upper-bound `buckets`.
pub fn MetricRegistry::histogram(
  self : MetricRegistry,
  name : String,
  buckets : ArrayView[Double],
  labels~ : ArrayView[(String, String)] = [][:],
  description~ : String = "",
) -> Histogram {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key("histogram", name, canon)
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
/// Histogram boundaries from `values` exactly like Effect's
/// `Metric.boundariesFromIterable`: the distinct values greater than `0`, in their
/// original order, followed by `+Infinity` (the overflow bucket).
#alias(boundaries_from_iterable)
pub fn MetricRegistry::boundaries_from_array(
  values : ArrayView[Double],
) -> Array[Double] {
  let out : Array[Double] = []
  for v in values {
    if v > 0.0 && !out.contains(v) {
      out.push(v)
    }
  }
  out.push(1.0 / 0.0)
  out
}

///|
/// The number of generated boundaries for a `count` (Effect's `Array.makeBy`
/// generates at least one element).
fn boundary_steps(count : Int32) -> Int32 {
  if count - 1 < 1 {
    1
  } else {
    count - 1
  }
}

///|
/// Linear histogram boundaries like Effect's `Metric.linearBoundaries`:
/// `start + i * width` for `i` in `0 ..< max(1, count - 1)`, passed through
/// `MetricRegistry::boundaries_from_array` (positive, distinct, then `+Infinity`).
pub fn MetricRegistry::linear_boundaries(
  start~ : Double,
  width~ : Double,
  count~ : Int32,
) -> Array[Double] {
  let raw : Array[Double] = []
  for i in 0..<boundary_steps(count) {
    raw.push(start + i.to_double() * width)
  }
  MetricRegistry::boundaries_from_array(raw[:])
}

///|
/// Exponential histogram boundaries like Effect's `Metric.exponentialBoundaries`:
/// `start * factor^i` for `i` in `0 ..< max(1, count - 1)`, passed through
/// `MetricRegistry::boundaries_from_array` (positive, distinct, then `+Infinity`).
pub fn MetricRegistry::exponential_boundaries(
  start~ : Double,
  factor~ : Double,
  count~ : Int32,
) -> Array[Double] {
  let raw : Array[Double] = []
  for i in 0..<boundary_steps(count) {
    raw.push(start * @math.pow(factor, i.to_double()))
  }
  MetricRegistry::boundaries_from_array(raw[:])
}

///|
/// Register or retrieve a millisecond timer `Histogram` (Effect `Metric.timer`) with
/// `boundaries` (default: `MetricRegistry::exponential_boundaries(start=0.5, factor=2.0,
/// count=35)`, ending in `+Infinity`) and a `("time_unit", "milliseconds")` label that
/// takes precedence over `labels`.
pub fn MetricRegistry::timer(
  self : MetricRegistry,
  name : String,
  boundaries? : ArrayView[Double],
  description~ : String = "",
  labels~ : ArrayView[(String, String)] = [][:],
) -> Histogram {
  let bounds = match boundaries {
    Some(b) => b.to_owned()
    None =>
      MetricRegistry::exponential_boundaries(start=0.5, factor=2.0, count=35)
  }
  let merged = merge_labels(labels.to_owned(), [("time_unit", "milliseconds")])
  self.histogram(name, bounds[:], labels=merged[:], description~)
}

///|
/// Register or retrieve the bounded-reservoir `Summary` identified by `name` and
/// canonicalized `labels` (default none), keeping at most `max_samples` observations.
///
/// With `max_age_ms`, the quantile samples are a sliding window: only observations
/// whose age relative to `clock` is between `0` and `max_age_ms` are used for
/// quantiles. Like Effect, `count`, `sum`, `min` and `max` cover the summary's whole
/// lifetime. Quantiles are nearest-rank (`sorted[ceil(q * n) - 1]`). `clock` is used
/// to timestamp observations and to evaluate the window.
pub fn MetricRegistry::summary(
  self : MetricRegistry,
  name : String,
  labels~ : ArrayView[(String, String)] = [][:],
  quantiles~ : ArrayView[Double] = [0.5, 0.9, 0.95, 0.99][:],
  max_samples~ : Int32 = 1024,
  max_age_ms? : Int64,
  clock? : @Concurrent.Clock,
  description~ : String = "",
) -> Summary {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key("summary", name, canon)
  match self.metrics.get(key) {
    Some(RegSummary(s)) => s
    _ => {
      let cap = if max_samples < 0 { 0 } else { max_samples }
      let (age, clk) : (Int64?, @Concurrent.Clock?) = match max_age_ms {
        Some(ms) =>
          (
            Some(if ms < 0L { 0L } else { ms }),
            Some(clock.unwrap_or(default_observe_clock())),
          )
        None => (None, None)
      }
      let s : Summary = {
        name_val: name,
        description_val: description,
        labels_val: canon,
        registry: self,
        quantiles_val: normalize_quantiles(quantiles),
        max_samples_val: cap,
        samples: [],
        sample_timestamps: [],
        max_age_ms_val: age,
        clock: clk,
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
/// Remove every registered metric (of any kind) identified by `name` and
/// canonicalized `labels` from this registry. Returns `true` if at least one entry
/// was removed, or `false` if none matched.
pub fn MetricRegistry::remove(
  self : MetricRegistry,
  name : String,
  labels~ : ArrayView[(String, String)] = [][:],
) -> Bool {
  let canon = canonicalize_labels(labels)
  let mut removed = false
  for
    kind in ["counter", "gauge", "histogram", "summary", "frequency", "custom"] {
    if self.remove_key(metric_registry_key(kind, name, canon)) {
      removed = true
    }
  }
  removed
}

///|
fn MetricRegistry::remove_key(self : MetricRegistry, key : String) -> Bool {
  if !self.metrics.contains(key) {
    return false
  }
  self.metrics.remove(key)
  let kept : Array[String] = []
  for k in self.order {
    if k != key {
      kept.push(k)
    }
  }
  self.order.clear()
  for k in kept {
    self.order.push(k)
  }
  true
}

///|
/// Return whether the counter registered under `name` and `labels` is
/// incremental (monotonic, rejecting negative deltas): `Some(flag)` for a
/// registered `Counter`, `None` when no counter is registered under that key.
/// Exporters use it to report OTLP `isMonotonic` like Effect.
pub fn MetricRegistry::counter_is_incremental(
  self : MetricRegistry,
  name : String,
  labels~ : ArrayView[(String, String)] = [][:],
) -> Bool? {
  let key = metric_registry_key("counter", name, canonicalize_labels(labels))
  match self.metrics.get(key) {
    Some(RegCounter(c)) => Some(c.is_incremental())
    _ => None
  }
}

///|
/// Synchronously register a custom metric snapshot producer under `name` and canonicalized
/// `labels` (Effect `Metric.registerUnsafe` parity), returning a `MetricRegistration`
/// handle that removes the entry when `unregister()` is called. Re-registering under
/// the same key replaces the producer; `unregister()` on the older handle is then a
/// no-op returning `false`.
pub fn MetricRegistry::register_unsafe(
  self : MetricRegistry,
  name : String,
  produce : () -> MetricSnapshot,
  labels~ : ArrayView[(String, String)] = [][:],
) -> MetricRegistration {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key("custom", name, canon)
  if !self.metrics.contains(key) {
    self.order.push(key)
  }
  self.metrics[key] = RegCustom(produce)
  // Only remove this registration: a stale handle must not unregister a
  // newer metric registered later under the same name and labels.
  {
    unregister_fn: () => {
      match self.metrics.get(key) {
        Some(RegCustom(current)) if physical_equal(current, produce) =>
          self.remove_key(key)
        _ => false
      }
    },
  }
}

///|
fn dump_pairs(pairs : Array[(String, String)]) -> String {
  pairs.map(p => "(\{p.0} -> \{p.1})").join(", ")
}

///|
fn dump_extreme(v : Double?, empty : Double) -> String {
  v.unwrap_or(empty).to_string()
}

///|
/// Effect's `Metric.dump` state column of one snapshot. `quantiles` lists every
/// configured quantile of a summary with its value (`0` when it has no samples).
fn dump_state(
  snap : MetricSnapshot,
  quantiles : Array[(Double, Double?)]?,
) -> (String, String, String, Array[(String, String)], String) {
  let max_finite = 1.7976931348623157e308
  match snap {
    CounterSnapshot(name~, description~, labels~, value~) =>
      (name, description, "Counter", labels, "state=[count: [\{value}]]")
    GaugeSnapshot(name~, description~, labels~, value~) =>
      (name, description, "Gauge", labels, "state=[value: [\{value}]]")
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
      let bs = dump_pairs(buckets.map(b => (b.0.to_string(), b.1.to_string())))
      let state = "state=[buckets: [\{bs}], count: [\{count}], min: [\{dump_extreme(min, max_finite)}], max: [\{dump_extreme(max, -max_finite)}], sum: [\{sum}]]"
      (name, description, "Histogram", labels, state)
    }
    SummarySnapshot(
      name~,
      description~,
      labels~,
      quantiles=qs,
      count~,
      sum~,
      min~,
      max~,
    ) => {
      let shown = match quantiles {
        Some(all) => all.map(q => (q.0, q.1.unwrap_or(0.0)))
        None => qs.map(q => (q.0, q.1.unwrap_or(0.0)))
      }
      let rendered = dump_pairs(
        shown.map(q => (q.0.to_string(), q.1.to_string())),
      )
      let state = "state=[quantiles: [\{rendered}], count: [\{count}], min: [\{dump_extreme(min, max_finite)}], max: [\{dump_extreme(max, -max_finite)}], sum: [\{sum}]]"
      (name, description, "Summary", labels, state)
    }
    FrequencySnapshot(name~, description~, labels~, counts~, ..) => {
      let rendered = dump_pairs(counts.map(c => (c.0, c.1.to_string())))
      (
        name,
        description,
        "Frequency",
        labels,
        "state=[occurrences: \{rendered}]",
      )
    }
  }
}

///|
fn max_int(a : Int32, b : Int32) -> Int32 {
  if a > b {
    a
  } else {
    b
  }
}

///|
fn pad_end(s : String, width : Int32) -> String {
  if s.length() >= width {
    s
  } else {
    s + " ".repeat(width - s.length())
  }
}

///|
/// Render every registered metric like Effect's `Metric.dump`: one line per series,
/// `name=<id> description=<text> type=<Kind> attributes=[k: v, ...] state=[...]`,
/// with the name, description, type and attributes columns padded to the widest
/// entry plus two spaces (a series without labels counts as having no attributes),
/// sorted by name and in registration order within a name. Empty histogram and
/// summary extremes render as `±1.7976931348623157e+308` and a summary quantile
/// without samples as `0`, like Effect. Returns `""` for an empty registry. Use
/// `MetricRegistry::to_prometheus_text` for the Prometheus exposition format.
pub fn MetricRegistry::dump(self : MetricRegistry) -> String {
  let rows : Array[(String, String, String, Array[(String, String)], String)] = []
  for key in self.order {
    match self.metrics.get(key) {
      Some(RegSummary(s)) =>
        rows.push(
          dump_state(
            s.value(),
            Some(s.quantiles_val.map(q => (q, s.quantile(q)))),
          ),
        )
      Some(RegCounter(c)) =>
        rows.push(
          dump_state(
            CounterSnapshot(
              name=c.name_val,
              description=c.description_val,
              labels=c.labels_val,
              value=c.count,
            ),
            None,
          ),
        )
      Some(RegGauge(g)) =>
        rows.push(
          dump_state(
            GaugeSnapshot(
              name=g.name_val,
              description=g.description_val,
              labels=g.labels_val,
              value=g.current,
            ),
            None,
          ),
        )
      Some(RegHistogram(h)) => rows.push(dump_state(h.value(), None))
      Some(RegFrequency(f)) => rows.push(dump_state(f.value(), None))
      Some(RegCustom(produce)) => rows.push(dump_state(produce(), None))
      None => ()
    }
  }
  if rows.is_empty() {
    return ""
  }
  let attrs_text = (labels : Array[(String, String)]) => {
    "attributes=[" + labels.map(l => "\{l.0}: \{l.1}").join(", ") + "]"
  }
  let mut name_w = 0
  let mut desc_w = 0
  let mut type_w = 0
  let mut attr_w = 0
  for row in rows {
    name_w = max_int(name_w, row.0.length())
    desc_w = max_int(desc_w, row.1.length())
    type_w = max_int(type_w, row.2.length())
    if !row.3.is_empty() {
      attr_w = max_int(attr_w, attrs_text(row.3).length())
    }
  }
  let sorted = rows.copy()
  // Stable insertion sort by name keeps registration order within a name.
  for i in 1..<sorted.length() {
    let row = sorted[i]
    let mut j = i
    while j > 0 && lexical_compare_str(sorted[j - 1].0, row.0) > 0 {
      sorted[j] = sorted[j - 1]
      j = j - 1
    }
    sorted[j] = row
  }
  sorted
  .map(row => {
    "name=" +
    pad_end(row.0, name_w + 2) +
    "description=" +
    pad_end(row.1, desc_w + 2) +
    "type=" +
    pad_end(row.2, type_w + 2) +
    pad_end(attrs_text(row.3), attr_w + 2) +
    row.4
  })
  .join("\n")
}

///|
/// Register or retrieve the cardinality-bounded `Frequency` counter identified by
/// `name` and canonicalized `labels` (default none). `preregistered_words` start at a
/// count of `0` (Effect's `preregisteredWords`), in order and within `max_distinct_keys`.
pub fn MetricRegistry::frequency(
  self : MetricRegistry,
  name : String,
  labels~ : ArrayView[(String, String)] = [][:],
  max_distinct_keys~ : Int32 = 256,
  description~ : String = "",
  preregistered_words? : ArrayView[String],
) -> Frequency {
  let canon = canonicalize_labels(labels)
  let key = metric_registry_key("frequency", name, canon)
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
      if preregistered_words is Some(words) {
        for word in words {
          if !f.counts.contains(word) && f.counts.length() < cap {
            f.counts[word] = 0L
            f.key_order.push(word)
          }
        }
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
      Some(RegSummary(s)) => out.push(s.value())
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
      Some(RegCustom(produce)) => out.push(produce())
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
/// Prometheus text-format rendering of a sample value or `le`/`quantile`
/// label: `+Inf`, `-Inf`, and `NaN` instead of `Infinity`-style spellings.
fn prom_double(d : Double) -> String {
  if d != d {
    "NaN"
  } else if d.is_pos_inf() {
    "+Inf"
  } else if d.is_neg_inf() {
    "-Inf"
  } else {
    d.to_string()
  }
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
              sb.write_string(prom_double(value))
              sb.write_char('\n')
            }
            GaugeSnapshot(labels~, value~, ..) => {
              sb.write_string(pname)
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(prom_double(value))
              sb.write_char('\n')
            }
            HistogramSnapshot(labels~, buckets~, count~, sum~, ..) => {
              for b in buckets {
                let (le, c) = b
                // The +Inf bucket is always written below (as the total count).
                if le.is_pos_inf() {
                  continue
                }
                sb.write_string(pname)
                sb.write_string("_bucket")
                write_prom_labels(sb, labels, extra=("le", prom_double(le)))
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
              sb.write_string(prom_double(sum))
              sb.write_char('\n')
              sb.write_string(pname)
              sb.write_string("_count")
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(count.to_string())
              sb.write_char('\n')
            }
            SummarySnapshot(labels~, quantiles~, count~, sum~, ..) => {
              // Like Effect, only quantiles with a value are written.
              for pair in quantiles {
                guard pair is (q, Some(v)) else { continue }
                sb.write_string(pname)
                write_prom_labels(
                  sb,
                  labels,
                  extra=("quantile", prom_double(q)),
                )
                sb.write_char(' ')
                sb.write_string(prom_double(v))
                sb.write_char('\n')
              }
              sb.write_string(pname)
              sb.write_string("_sum")
              write_prom_labels(sb, labels)
              sb.write_char(' ')
              sb.write_string(prom_double(sum))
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
                    (
                      "isMonotonic",
                      @json.Json::boolean(
                        self
                        .counter_is_incremental(name, labels=labels[:])
                        .unwrap_or(true),
                      ),
                    ),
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
          if le.is_pos_inf() {
            continue
          }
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
          guard pair is (q, Some(v)) else { continue }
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
