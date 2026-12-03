/// - **Overlay**: builder-values — Value-type nanosecond-precision `Duration` with `Infinity`, saturating arithmetic, ordering, and `ToDuration` conversions.

///|
let duration_max_nanos : Int64 = 9223372036854775807L

///|
let duration_neg_inf_nanos : Int64 = -9223372036854775807L - 1L

///|
let duration_nanos_per_micro : Int64 = 1_000L

///|
let duration_nanos_per_milli : Int64 = 1_000_000L

///|
let duration_nanos_per_second : Int64 = 1_000_000_000L

///|
let duration_nanos_per_minute : Int64 = 60_000_000_000L

///|
let duration_nanos_per_hour : Int64 = 3_600_000_000_000L

///|
let duration_nanos_per_day : Int64 = 86_400_000_000_000L

///|
let duration_max_nanos_f64 : Double = 9223372036854775807.0

///|
let duration_pos_inf_f64 : Double = 1.0 / 0.0

///|
/// Signed value-type duration with nanosecond `Int64` precision, `Infinity` and
/// `-Infinity` (the `Int64` minimum), like Effect's `Duration`.
#derive(Eq, @debug.Debug)
pub(all) enum Duration {
  Finite(Int64)
  Infinity
}

///|
pub impl Show for Duration with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Duration with Show::{output, to_string}

///|
pub impl Compare for Duration with fn compare(self, other) {
  match (self, other) {
    (Infinity, Infinity) => 0
    (Infinity, Finite(_)) => 1
    (Finite(_), Infinity) => -1
    (Finite(a), Finite(b)) => a.compare(b)
  }
}

///|
fn saturating_mul_nanos(value : Int64, unit_nanos : Int64) -> Duration {
  if value >= 0L {
    if value > duration_max_nanos / unit_nanos {
      Infinity
    } else {
      Finite(value * unit_nanos)
    }
  } else if value < duration_neg_inf_nanos / unit_nanos {
    Finite(duration_neg_inf_nanos)
  } else {
    Finite(value * unit_nanos)
  }
}

///|
/// Zero duration (`0ns`).
pub fn Duration::zero() -> Duration {
  Finite(0L)
}

///|
/// Infinite duration.
pub fn Duration::infinity() -> Duration {
  Infinity
}

///|
/// Construct a `Duration` from nanoseconds. Negative values stay negative, as
/// in Effect (`Int64` minimum is `-Infinity`).
pub fn Duration::nanos(n : Int64) -> Duration {
  Finite(n)
}

///|
/// Construct a `Duration` from nanoseconds. Alias for `Duration::nanos`.
pub fn Duration::from_nanos(n : Int64) -> Duration {
  Duration::nanos(n)
}

///|
/// Construct a `Duration` from microseconds (negative values stay negative as in Effect; overflow saturates to `Infinity` / `-Infinity`).
pub fn Duration::micros(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_micro)
}

///|
/// Construct a `Duration` from milliseconds (negative values stay negative as in Effect; overflow saturates to `Infinity` / `-Infinity`).
pub fn Duration::millis(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_milli)
}

///|
/// Construct a `Duration` from seconds (negative values stay negative as in Effect; overflow saturates to `Infinity` / `-Infinity`).
pub fn Duration::seconds(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_second)
}

///|
/// Construct a `Duration` from minutes (negative values stay negative as in Effect; overflow saturates to `Infinity` / `-Infinity`).
pub fn Duration::minutes(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_minute)
}

///|
/// Construct a `Duration` from hours (negative values stay negative as in Effect; overflow saturates to `Infinity` / `-Infinity`).
pub fn Duration::hours(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_hour)
}

///|
/// Construct a `Duration` from days (negative values stay negative as in Effect; overflow saturates to `Infinity` / `-Infinity`).
pub fn Duration::days(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_day)
}

///|
/// Construct a `Duration` by summing optional calendar/time components with overflow saturation.
pub fn Duration::from_parts(
  days~ : Int64 = 0L,
  hours~ : Int64 = 0L,
  minutes~ : Int64 = 0L,
  seconds~ : Int64 = 0L,
  millis~ : Int64 = 0L,
  micros~ : Int64 = 0L,
  nanos~ : Int64 = 0L,
) -> Duration {
  Duration::days(days)
  .add(Duration::hours(hours))
  .add(Duration::minutes(minutes))
  .add(Duration::seconds(seconds))
  .add(Duration::millis(millis))
  .add(Duration::micros(micros))
  .add(Duration::nanos(nanos))
}

///|
/// Convert a finite `Duration` to whole nanoseconds, returning `None` for infinite durations.
pub fn Duration::to_nanos(self : Duration) -> Int64? {
  match self {
    Finite(n) => if n == duration_neg_inf_nanos { None } else { Some(n) }
    Infinity => None
  }
}

///|
/// Convert a finite `Duration` to whole microseconds (truncating toward zero), returning `None` for infinite durations.
pub fn Duration::to_micros(self : Duration) -> Int64? {
  match self {
    Finite(n) =>
      if n == duration_neg_inf_nanos {
        None
      } else {
        Some(n / duration_nanos_per_micro)
      }
    Infinity => None
  }
}

///|
/// Convert a finite `Duration` to whole milliseconds (truncating toward zero), returning `None` for infinite durations.
/// Effect's fractional `Duration.toMillis` is `Duration::to_millis_f64`.
pub fn Duration::to_millis(self : Duration) -> Int64? {
  match self {
    Finite(n) =>
      if n == duration_neg_inf_nanos {
        None
      } else {
        Some(n / duration_nanos_per_milli)
      }
    Infinity => None
  }
}

///|
/// Convert this `Duration` to floating-point seconds (`+Infinity` for `Duration::Infinity`,
/// `-Infinity` for `Duration::negative_infinity()`).
#alias(to_seconds)
pub fn Duration::to_seconds_f64(self : Duration) -> Double {
  match self {
    Finite(n) =>
      if n == duration_neg_inf_nanos {
        -duration_pos_inf_f64
      } else {
        self.to_unit_f64(duration_nanos_per_second)
      }
    Infinity => duration_pos_inf_f64
  }
}

///|
/// Convert this `Duration` to fractional milliseconds (Effect `Duration.toMillis`):
/// `+Infinity` / `-Infinity` for the infinities, the exact count for a whole-millisecond
/// duration and the nanosecond count divided by `1e6` otherwise. See `Duration::to_millis`
/// for the truncated whole-millisecond count.
pub fn Duration::to_millis_f64(self : Duration) -> Double {
  self.to_unit_f64(duration_nanos_per_milli)
}

///|
/// Return `true` when this duration is exactly zero (`0ns`).
pub fn Duration::is_zero(self : Duration) -> Bool {
  self is Finite(0L)
}

///|
/// Return `true` when this duration is finite (neither `+Infinity` nor `-Infinity`).
pub fn Duration::is_finite(self : Duration) -> Bool {
  match self {
    Finite(n) => n != duration_neg_inf_nanos
    Infinity => false
  }
}

///|
/// Add two durations, saturating to `Infinity` on positive overflow and to
/// `Duration::negative_infinity()` on negative overflow. Like Effect's `Duration.sum`,
/// `Infinity + negative_infinity()` is `Duration::zero()`; any other sum involving an
/// infinity is that infinity.
#alias(sum)
pub fn Duration::add(self : Duration, other : Duration) -> Duration {
  match (self, other) {
    (Infinity, Finite(n)) | (Finite(n), Infinity) =>
      if n == duration_neg_inf_nanos {
        Finite(0L)
      } else {
        Infinity
      }
    (Infinity, Infinity) => Infinity
    (Finite(a), Finite(b)) =>
      if a == duration_neg_inf_nanos || b == duration_neg_inf_nanos {
        Finite(duration_neg_inf_nanos)
      } else if b > 0L && a > duration_max_nanos - b {
        Infinity
      } else if b < 0L && a <= duration_neg_inf_nanos - b {
        // `a + b` would reach or pass the `Int64` minimum reserved for `-Infinity`.
        Finite(duration_neg_inf_nanos)
      } else {
        Finite(a + b)
      }
  }
}

///|
/// Subtract `other` from `self` (Effect `Duration.subtract`). The result can be
/// negative. Infinities follow signed-infinity arithmetic: an infinity minus itself is
/// `Duration::zero()`, `Infinity` minus anything else is `Infinity`,
/// `negative_infinity()` minus anything else is `negative_infinity()`, and a finite
/// duration minus `Infinity` (resp. `negative_infinity()`) is `negative_infinity()`
/// (resp. `Infinity`). A finite result outside the `Int64` nanosecond range saturates
/// to the infinity of its sign.
#alias(subtract)
pub fn Duration::sub(self : Duration, other : Duration) -> Duration {
  let self_neg_inf = self is Finite(n) && n == duration_neg_inf_nanos
  let other_neg_inf = other is Finite(n) && n == duration_neg_inf_nanos
  match (self, other) {
    (Infinity, Infinity) => Finite(0L)
    (Infinity, _) => Infinity
    _ if self_neg_inf => if other_neg_inf { Finite(0L) } else { self }
    (_, Infinity) => Finite(duration_neg_inf_nanos)
    _ if other_neg_inf => Infinity
    (Finite(a), Finite(b)) =>
      if b < 0L && a > duration_max_nanos + b {
        Infinity
      } else if b > 0L && a <= duration_neg_inf_nanos + b {
        Finite(duration_neg_inf_nanos)
      } else {
        Finite(a - b)
      }
  }
}

///|
/// `true` when Effect would hold this finite duration in its `Millis` representation
/// (a whole number of milliseconds, what `Duration.millis`/`seconds`/... build) rather
/// than as `Nanos`; Effect's `times` and `divide` behave differently for the two.
fn duration_is_whole_millis(n : Int64) -> Bool {
  n % duration_nanos_per_milli == 0L
}

///|
/// JavaScript's `Math.sign(x) * Math.round(Math.abs(x))` for a finite `x`.
fn duration_round_ties_away(x : Double) -> Double {
  let a = x.abs()
  let f = a.floor()
  let r = if a - f >= 0.5 { f + 1.0 } else { f }
  if x < 0.0 {
    -r
  } else {
    r
  }
}

///|
/// A whole number of nanoseconds held in a `Double`, saturating to the infinity of its
/// sign outside the `Int64` range.
fn duration_from_whole_nanos_f64(x : Double) -> Duration {
  if x >= duration_max_nanos_f64 {
    Infinity
  } else if x <= -duration_max_nanos_f64 {
    Finite(duration_neg_inf_nanos)
  } else {
    Finite(x.to_int64())
  }
}

///|
/// Effect's `make(number)` for a millisecond count: `NaN` and zero are zero, infinities
/// map to the matching infinity, a whole count is exact and a fractional count is rounded
/// to the nearest nanosecond with ties away from zero (computed in `Double`, like Effect).
fn duration_from_millis_f64(x : Double) -> Duration {
  if x != x || x == 0.0 {
    Finite(0L)
  } else if x == duration_pos_inf_f64 {
    Infinity
  } else if x == -duration_pos_inf_f64 {
    Finite(duration_neg_inf_nanos)
  } else if x == x.floor() {
    if x.abs() > (duration_max_nanos / duration_nanos_per_milli).to_double() {
      if x > 0.0 {
        Infinity
      } else {
        Finite(duration_neg_inf_nanos)
      }
    } else {
      Finite(x.to_int64() * duration_nanos_per_milli)
    }
  } else {
    duration_from_whole_nanos_f64(duration_round_ties_away(x * 1_000_000.0))
  }
}

///|
/// Effect's `fromNanosNumber`: `NaN` is zero, infinities map to the matching infinity and
/// a finite value is rounded with ties away from zero.
fn duration_from_nanos_f64(x : Double) -> Duration {
  if x != x {
    Finite(0L)
  } else if x == duration_pos_inf_f64 {
    Infinity
  } else if x == -duration_pos_inf_f64 {
    Finite(duration_neg_inf_nanos)
  } else {
    duration_from_whole_nanos_f64(duration_round_ties_away(x))
  }
}

///|
/// Exact `n * k` for finite nanoseconds and an integral `Double` factor, saturating
/// to the infinity of the product's sign.
fn duration_mul_exact(n : Int64, k : Double) -> Duration {
  if n == 0L || k == 0.0 {
    return Finite(0L)
  }
  let negative = (n < 0L) != (k < 0.0)
  let saturated = if negative {
    Finite(duration_neg_inf_nanos)
  } else {
    Infinity
  }
  if k.abs() >= duration_max_nanos_f64 {
    return saturated
  }
  let f = k.to_int64()
  let abs_n = if n < 0L { -n } else { n }
  let abs_f = if f < 0L { -f } else { f }
  if abs_n > duration_max_nanos / abs_f {
    saturated
  } else {
    Finite(n * f)
  }
}

///|
/// Largest integer a `Double` holds exactly together with all smaller ones (2^53 - 1).
let duration_max_safe_integer : Double = 9007199254740991.0

///|
fn mul_u64_u64(a : UInt64, b : UInt64) -> (UInt64, UInt64) {
  let mask32 : UInt64 = 0xFFFF_FFFFUL
  let a_lo = a & mask32
  let a_hi = a >> 32
  let b_lo = b & mask32
  let b_hi = b >> 32
  let p0 = a_lo * b_lo
  let p1 = a_lo * b_hi
  let p2 = a_hi * b_lo
  let p3 = a_hi * b_hi
  let mid = (p0 >> 32) + (p1 & mask32) + (p2 & mask32)
  let lo = (p0 & mask32) | (mid << 32)
  let hi = p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32)
  (hi, lo)
}

///|
fn decompose_pos_finite_f64(x : Double) -> (UInt64, Int32) {
  let bits = x.reinterpret_as_uint64()
  let exp_bits = ((bits >> 52) & 0x7FFUL).to_int()
  let frac_bits = bits & 0x000F_FFFF_FFFF_FFFFUL
  let mut m : UInt64 = if exp_bits == 0 {
    frac_bits
  } else {
    (1UL << 52) | frac_bits
  }
  let mut e : Int32 = if exp_bits == 0 { -1074 } else { exp_bits - 1075 }
  while m != 0UL && (m & 1UL) == 0UL {
    m = m >> 1
    e = e + 1
  }
  (m, e)
}

///|
/// Exact `|n| * factor` for a positive finite nanosecond count and a positive finite
/// factor, rounded half up (ties away from zero) and saturating to `Infinity`.
fn duration_scale_exact_pos(d : Duration, factor : Double) -> Duration {
  if factor != factor || factor <= 0.0 {
    return Finite(0L)
  }
  match d {
    Infinity => Infinity
    Finite(0L) => Finite(0L)
    Finite(n) if n == duration_neg_inf_nanos => Finite(0L)
    Finite(n) if n < 0L => Finite(0L)
    Finite(n) =>
      if factor == duration_pos_inf_f64 {
        Infinity
      } else {
        let max_u = duration_max_nanos.reinterpret_as_uint64()
        let n_u = n.reinterpret_as_uint64()
        let (m, e) = decompose_pos_finite_f64(factor)
        if m == 0UL {
          return Finite(0L)
        }
        let (hi, lo) = mul_u64_u64(n_u, m)
        if e >= 0 {
          if hi != 0UL || e >= 64 {
            return Infinity
          }
          if e > 0 && lo > max_u >> e {
            return Infinity
          }
          let res = lo << e
          if res > max_u {
            Infinity
          } else {
            Finite(res.reinterpret_as_int64())
          }
        } else {
          let shift = -e
          if shift >= 129 {
            Finite(0L)
          } else if shift == 128 {
            if hi >> 63 != 0UL {
              Finite(1L)
            } else {
              Finite(0L)
            }
          } else if shift >= 64 {
            let s = shift - 64
            let q = hi >> s
            let half = if s == 0 {
              lo >> 63 != 0UL
            } else {
              ((hi >> (s - 1)) & 1UL) != 0UL
            }
            if q > max_u || (q == max_u && half) {
              Infinity
            } else {
              let res = q + (if half { 1UL } else { 0UL })
              Finite(res.reinterpret_as_int64())
            }
          } else {
            if hi >> shift != 0UL {
              return Infinity
            }
            let q = (hi << (64 - shift)) | (lo >> shift)
            let half = ((lo >> (shift - 1)) & 1UL) != 0UL
            if q > max_u || (q == max_u && half) {
              Infinity
            } else {
              let res = q + (if half { 1UL } else { 0UL })
              Finite(res.reinterpret_as_int64())
            }
          }
        }
      }
  }
}

///|
/// Multiply this duration by a `Double` `factor` (Effect `Duration.times` with a
/// fractional or signed factor). The result can be negative. Infinities keep (positive
/// factor), flip (negative factor) or collapse to `Duration::zero()` (zero or `NaN`).
/// Like Effect, a whole-millisecond duration is scaled as a `Double` millisecond count;
/// any other duration is scaled exactly by an integral factor, in `Double` nanoseconds when
/// both the count and the product are safe integers, and exactly otherwise; fractional
/// nanoseconds round to the nearest with ties away from zero. Results beyond the `Int64`
/// nanosecond range saturate to the infinity of their sign.
pub fn Duration::scale(self : Duration, factor : Double) -> Duration {
  match self {
    Infinity =>
      if factor > 0.0 {
        Infinity
      } else if factor < 0.0 {
        Finite(duration_neg_inf_nanos)
      } else {
        Finite(0L)
      }
    Finite(n) if n == duration_neg_inf_nanos =>
      if factor > 0.0 {
        Finite(duration_neg_inf_nanos)
      } else if factor < 0.0 {
        Infinity
      } else {
        Finite(0L)
      }
    Finite(n) if duration_is_whole_millis(n) =>
      duration_from_millis_f64(
        (n / duration_nanos_per_milli).to_double() * factor,
      )
    Finite(n) => {
      let finite = factor == factor && factor.abs() != duration_pos_inf_f64
      if finite && factor == factor.floor() {
        return duration_mul_exact(n, factor)
      }
      let nanos_number = n.to_double()
      let scaled = nanos_number * factor
      if !finite ||
        (
          nanos_number.abs() <= duration_max_safe_integer &&
          scaled.abs() <= duration_max_safe_integer
        ) {
        return duration_from_nanos_f64(scaled)
      }
      let magnitude = duration_scale_exact_pos(
        Finite(if n < 0L { -n } else { n }),
        factor.abs(),
      )
      if (n < 0L) != (factor < 0.0) {
        magnitude.negate()
      } else {
        magnitude
      }
    }
  }
}

///|
/// Divide this duration by `divisor` (Effect `Duration.divide`), returning `None` for a
/// zero, `NaN` or infinite divisor. The result can be negative and infinities divide to
/// the infinity of the quotient's sign. Like Effect, a whole-millisecond duration is
/// divided as a `Double` millisecond count (fractional nanoseconds round to the nearest,
/// ties away from zero); any other duration is divided exactly with truncation toward
/// zero and only by an integral divisor (`None` otherwise, as Effect's `BigInt` division
/// rejects it).
#alias(divide)
pub fn Duration::divided_by(self : Duration, divisor : Double) -> Duration? {
  if divisor != divisor ||
    divisor.abs() == duration_pos_inf_f64 ||
    divisor == 0.0 {
    return None
  }
  match self {
    Infinity =>
      Some(
        if divisor > 0.0 {
          Infinity
        } else {
          Finite(duration_neg_inf_nanos)
        },
      )
    Finite(n) if n == duration_neg_inf_nanos =>
      Some(
        if divisor > 0.0 {
          Finite(duration_neg_inf_nanos)
        } else {
          Infinity
        },
      )
    Finite(n) if duration_is_whole_millis(n) =>
      Some(
        duration_from_millis_f64(
          (n / duration_nanos_per_milli).to_double() / divisor,
        ),
      )
    Finite(n) => duration_div_trunc(n, divisor)
  }
}

///|
/// Effect's `nanos / BigInt(by)`: `None` for a fractional divisor, otherwise the
/// quotient truncated toward zero.
fn duration_div_trunc(n : Int64, divisor : Double) -> Duration? {
  if divisor != divisor.floor() {
    None
  } else if divisor.abs() >= duration_max_nanos_f64 {
    Some(Finite(0L))
  } else {
    Some(Finite(n / divisor.to_int64()))
  }
}

///|
/// Return the shorter of `self` and `other`.
pub fn Duration::min(self : Duration, other : Duration) -> Duration {
  if self <= other {
    self
  } else {
    other
  }
}

///|
/// Return the longer of `self` and `other`.
pub fn Duration::max(self : Duration, other : Duration) -> Duration {
  if self >= other {
    self
  } else {
    other
  }
}

///|
/// Clamp `self` into the inclusive range `[minimum, maximum]`.
pub fn Duration::clamp(
  self : Duration,
  minimum~ : Duration,
  maximum~ : Duration,
) -> Duration {
  let lo = minimum.min(maximum)
  let hi = minimum.max(maximum)
  if self < lo {
    lo
  } else if self > hi {
    hi
  } else {
    self
  }
}

///|
/// Return `true` when `self` lies within the inclusive range bounded by `minimum` and `maximum`
/// (normalizing `[lo, hi]` when `minimum > maximum`, consistent with `Duration::clamp`).
pub fn Duration::between(
  self : Duration,
  minimum~ : Duration,
  maximum~ : Duration,
) -> Bool {
  let lo = minimum.min(maximum)
  let hi = minimum.max(maximum)
  self >= lo && self <= hi
}

///|
/// Return the absolute difference `|self - other|` between two durations.
/// Two `Infinity` values have zero difference; `Infinity` vs `Finite` yields `Infinity`.
pub fn Duration::abs_diff(self : Duration, other : Duration) -> Duration {
  match (self, other) {
    (Infinity, Infinity) => Finite(0L)
    (Infinity, Finite(_)) | (Finite(_), Infinity) => Infinity
    (Finite(a), Finite(b)) => {
      let neg_a = a == duration_neg_inf_nanos
      let neg_b = b == duration_neg_inf_nanos
      if neg_a && neg_b {
        Finite(0L)
      } else if neg_a || neg_b {
        Infinity
      } else {
        let (hi, lo) = if a >= b { (a, b) } else { (b, a) }
        // `hi - lo` overflows only when `lo` is negative and the gap exceeds `Int64::MAX`.
        if lo < 0L && hi > duration_max_nanos + lo {
          Infinity
        } else {
          Finite(hi - lo)
        }
      }
    }
  }
}

///|
/// Multiply a duration by an integer `factor` (Effect `Duration.times`). The result can be
/// negative; infinities keep (positive factor), flip (negative factor) or collapse to
/// `Duration::zero()` (zero factor). A whole-millisecond duration is multiplied as a
/// `Double` millisecond count like Effect; any other duration exactly. Results beyond the
/// `Int64` nanosecond range saturate to the infinity of their sign.
pub fn Duration::times(self : Duration, factor : Int64) -> Duration {
  self.scale(factor.to_double())
}

///|
/// Split a finite duration into `(whole_seconds, remaining_nanos)`.
/// Returns `None` for `Infinity` and `negative_infinity()`.
#alias(to_hr_time)
pub fn Duration::to_hrtime(self : Duration) -> (Int64, Int64)? {
  match self {
    Infinity => None
    Finite(n) if n == duration_neg_inf_nanos => None
    Finite(n) =>
      Some((n / duration_nanos_per_second, n % duration_nanos_per_second))
  }
}

///|
fn duration_is_ascii_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

///|
fn duration_ascii_digit(c : Char) -> Int64? {
  match c {
    '0' => Some(0L)
    '1' => Some(1L)
    '2' => Some(2L)
    '3' => Some(3L)
    '4' => Some(4L)
    '5' => Some(5L)
    '6' => Some(6L)
    '7' => Some(7L)
    '8' => Some(8L)
    '9' => Some(9L)
    _ => None
  }
}

///|
/// Parse a human-readable duration string (trimmed) supporting integer and decimal values
/// with units `"ns"`, `"us"`, `"ms"`, `"s"`, `"m"`, `"h"`, `"d"`, `"w"`, the Effect unit words
/// (`"nano(s)"`, `"micro(s)"`, `"milli(s)"`, `"second(s)"`, `"minute(s)"`, `"hour(s)"`, `"day(s)"`,
/// `"week(s)"`, optionally separated from the number by whitespace, e.g. `"10 seconds"`), as well as
/// `"infinity"` / `"inf"`. This lenient grammar is a MoonBit extension; Effect's strict
/// `Duration.fromInput` grammar is `Duration::from_input`.
/// Returns `None` for empty, negative, or malformed inputs.
pub fn Duration::parse(input : StringView) -> Duration? {
  let chars : Array[Char] = []
  for ch in input {
    chars.push(ch)
  }
  let mut start = 0
  let mut end = chars.length()
  while start < end && duration_is_ascii_ws(chars[start]) {
    start = start + 1
  }
  while end > start && duration_is_ascii_ws(chars[end - 1]) {
    end = end - 1
  }
  if start == end {
    return None
  }
  if chars[start] == 'i' || chars[start] == 'I' {
    let sb = StringBuilder()
    for i in start..<end {
      let ch = chars[i]
      sb.write_char(
        match ch {
          'I' => 'i'
          'N' => 'n'
          'F' => 'f'
          'T' => 't'
          'Y' => 'y'
          _ => ch
        },
      )
    }
    let word = sb.to_string()
    if word == "infinity" || word == "inf" {
      return Some(Infinity)
    }
    return None
  }
  let mut idx = start
  let mut has_int_digit = false
  let mut int_val : Int64 = 0L
  let mut int_overflow = false
  while idx < end {
    match duration_ascii_digit(chars[idx]) {
      Some(d) => {
        has_int_digit = true
        if !int_overflow {
          if int_val > (duration_max_nanos - d) / 10L {
            int_overflow = true
          } else {
            int_val = int_val * 10L + d
          }
        }
        idx = idx + 1
      }
      None => break
    }
  }
  if !has_int_digit {
    return None
  }
  let frac_digits : Array[Int64] = []
  if idx < end && chars[idx] == '.' {
    idx = idx + 1
    while idx < end {
      match duration_ascii_digit(chars[idx]) {
        Some(d) => {
          frac_digits.push(d)
          idx = idx + 1
        }
        None => break
      }
    }
    if frac_digits.is_empty() {
      return None
    }
  }
  if idx >= end {
    return None
  }
  while idx < end && duration_is_ascii_ws(chars[idx]) {
    idx = idx + 1
  }
  if idx >= end {
    return None
  }
  let unit_sb = StringBuilder()
  for i in idx..<end {
    unit_sb.write_char(chars[i])
  }
  let unit = unit_sb.to_string()
  let unit_nanos : Int64 = match unit {
    "ns" | "nano" | "nanos" => 1L
    "us" | "micro" | "micros" => duration_nanos_per_micro
    "ms" | "milli" | "millis" => duration_nanos_per_milli
    "s" | "second" | "seconds" => duration_nanos_per_second
    "m" | "minute" | "minutes" => duration_nanos_per_minute
    "h" | "hour" | "hours" => duration_nanos_per_hour
    "d" | "day" | "days" => duration_nanos_per_day
    "w" | "week" | "weeks" => duration_nanos_per_week
    _ => return None
  }
  if int_overflow {
    return Some(Infinity)
  }
  let base = saturating_mul_nanos(int_val, unit_nanos)
  Some(
    base.add(Duration::nanos(duration_fraction_nanos(frac_digits, unit_nanos))),
  )
}

///|
/// Exact `0.d1d2...dk * unit_nanos` rounded to the nearest nanosecond with ties
/// away from zero (Effect's `Duration.fromInput` rounding): the product
/// `F * unit_nanos` is formed in base 10 and the first discarded digit decides.
fn duration_fraction_nanos(digits : Array[Int64], unit_nanos : Int64) -> Int64 {
  let k = digits.length()
  if k == 0 {
    return 0L
  }
  // Little-endian base-10 product of the fraction digits and the unit.
  let prod : Array[Int64] = Array::make(k + 20, 0L)
  for i in 0..<k {
    prod[k - 1 - i] = digits[i] * unit_nanos
  }
  let mut carry = 0L
  for p in 0..<prod.length() {
    let v = prod[p] + carry
    prod[p] = v % 10L
    carry = v / 10L
  }
  let mut whole = 0L
  for p = prod.length() - 1; p >= k; p = p - 1 {
    whole = whole * 10L + prod[p]
  }
  if prod[k - 1] >= 5L {
    whole + 1L
  } else {
    whole
  }
}

///|
/// Format this `Duration` as a compact human-readable string (e.g. `"0ns"`, `"500ms"`, `"2s"`, `"5m"`, `"infinity"`, `"-infinity"`).
pub fn Duration::format(self : Duration) -> String {
  match self {
    Infinity => "infinity"
    Finite(0L) => "0ns"
    Finite(n) =>
      if n == duration_neg_inf_nanos {
        "-infinity"
      } else if n < 0L {
        "-" + Finite(-n).format()
      } else if n % duration_nanos_per_day == 0L {
        "\{n / duration_nanos_per_day}d"
      } else if n % duration_nanos_per_hour == 0L {
        "\{n / duration_nanos_per_hour}h"
      } else if n % duration_nanos_per_minute == 0L {
        "\{n / duration_nanos_per_minute}m"
      } else if n % duration_nanos_per_second == 0L {
        "\{n / duration_nanos_per_second}s"
      } else if n % duration_nanos_per_milli == 0L {
        "\{n / duration_nanos_per_milli}ms"
      } else if n % duration_nanos_per_micro == 0L {
        "\{n / duration_nanos_per_micro}us"
      } else {
        "\{n}ns"
      }
  }
}

///|
/// Polymorphic conversion into a `Duration` value.
/// Numeric implementations (`Int`, `Int64`, `Double`) interpret values as milliseconds.
pub(open) trait ToDuration {
  fn to_duration(Self) -> Duration
}

///|
pub impl ToDuration for Duration with fn to_duration(self) {
  self
}

///|
pub impl ToDuration for Int32 with fn to_duration(self) {
  Duration::millis(self.to_int64())
}

///|
pub impl ToDuration for Int64 with fn to_duration(self) {
  Duration::millis(self)
}

///|
pub impl ToDuration for Double with fn to_duration(self) {
  if self != self || self <= 0.0 {
    Duration::zero()
  } else if self == duration_pos_inf_f64 {
    Duration::infinity()
  } else {
    let ns = self * 1_000_000.0
    if ns >= duration_max_nanos_f64 {
      Duration::infinity()
    } else {
      Duration::nanos(ns.to_int64())
    }
  }
}

///|
let duration_nanos_per_week : Int64 = 604_800_000_000_000L

///|
/// Construct a `Duration` from weeks (negative values stay negative as in Effect; overflow saturates to `Infinity` / `-Infinity`).
pub fn Duration::weeks(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_week)
}

///|
/// Return `true` when this duration is strictly greater than zero (including `+Infinity`).
pub fn Duration::is_positive(self : Duration) -> Bool {
  match self {
    Infinity => true
    Finite(n) => n > 0L
  }
}

///|
/// Like Effect, a whole-millisecond duration divides its millisecond count and any other
/// duration its nanosecond count, each as a `Double`.
fn Duration::to_unit_f64(self : Duration, unit_nanos : Int64) -> Double {
  match self {
    Finite(n) =>
      if n == duration_neg_inf_nanos {
        -duration_pos_inf_f64
      } else if duration_is_whole_millis(n) {
        (n / duration_nanos_per_milli).to_double() /
        (unit_nanos / duration_nanos_per_milli).to_double()
      } else {
        n.to_double() / unit_nanos.to_double()
      }
    Infinity => duration_pos_inf_f64
  }
}

///|
/// Convert this `Duration` to fractional minutes (`+Infinity` for `Duration::Infinity`).
pub fn Duration::to_minutes(self : Duration) -> Double {
  self.to_unit_f64(duration_nanos_per_minute)
}

///|
/// Convert this `Duration` to fractional hours (`+Infinity` for `Duration::Infinity`).
pub fn Duration::to_hours(self : Duration) -> Double {
  self.to_unit_f64(duration_nanos_per_hour)
}

///|
/// Convert this `Duration` to fractional days (`+Infinity` for `Duration::Infinity`).
pub fn Duration::to_days(self : Duration) -> Double {
  self.to_unit_f64(duration_nanos_per_day)
}

///|
/// Convert this `Duration` to fractional weeks (`+Infinity` for `Duration::Infinity`).
pub fn Duration::to_weeks(self : Duration) -> Double {
  self.to_unit_f64(duration_nanos_per_week)
}

///|
/// Divide this duration by `divisor` with Effect's `Duration.divideUnsafe` fallback rules
/// instead of an `Option`: a `NaN` or infinite divisor yields `Duration::zero()`; a
/// non-zero finite duration divided by `0.0` or `-0.0` yields the infinity of the
/// quotient's sign (zero divided by zero is zero); an infinite duration divided by zero is
/// zero. A whole-millisecond duration is divided as a `Double` millisecond count; any
/// other duration is divided exactly with truncation toward zero, and a fractional divisor
/// yields `Duration::zero()` (Effect's `BigInt` division rejects it).
pub fn Duration::divide_unsafe(self : Duration, divisor : Double) -> Duration {
  if divisor != divisor || divisor.abs() == duration_pos_inf_f64 {
    return Finite(0L)
  }
  match self {
    Infinity =>
      if divisor > 0.0 {
        Infinity
      } else if divisor < 0.0 {
        Finite(duration_neg_inf_nanos)
      } else {
        Finite(0L)
      }
    Finite(n) if n == duration_neg_inf_nanos =>
      if divisor > 0.0 {
        Finite(duration_neg_inf_nanos)
      } else if divisor < 0.0 {
        Infinity
      } else {
        Finite(0L)
      }
    Finite(n) if duration_is_whole_millis(n) =>
      duration_from_millis_f64(
        (n / duration_nanos_per_milli).to_double() / divisor,
      )
    Finite(n) =>
      if divisor == 0.0 {
        // `1.0 / -0.0` is negative: the sign of the zero picks the infinity.
        if (n > 0L) == (1.0 / divisor > 0.0) {
          Infinity
        } else {
          Finite(duration_neg_inf_nanos)
        }
      } else {
        match duration_div_trunc(n, divisor) {
          Some(d) => d
          None => Finite(0L)
        }
      }
  }
}

///|
/// Calendar-style decomposition of a finite `Duration` (see `Duration::parts`).
#derive(Eq, @debug.Debug)
pub(all) struct DurationParts {
  days : Int64
  hours : Int64
  minutes : Int64
  seconds : Int64
  millis : Int64
  nanos : Int64
}

///|
pub impl Show for DurationParts with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Decompose a finite duration into days, hours (0-23), minutes (0-59), seconds (0-59),
/// milliseconds (0-999) and the remaining nanoseconds (0-999_999). Returns `None` for `Infinity`
/// and `negative_infinity()`; a negative finite duration yields all-non-positive fields.
pub fn Duration::parts(self : Duration) -> DurationParts? {
  guard self is Finite(n) && n != duration_neg_inf_nanos else { return None }
  let ms = n / duration_nanos_per_milli
  let sec = ms / 1000L
  let min = sec / 60L
  let hr = min / 60L
  Some({
    days: hr / 24L,
    hours: hr % 24L,
    minutes: min % 60L,
    seconds: sec % 60L,
    millis: ms % 1000L,
    nanos: n % duration_nanos_per_milli,
  })
}

///|
/// Format this `Duration` as Effect-style space-separated non-zero calendar parts
/// (e.g. `"Infinity"`, `"0"`, `"5m 19s 500ms"`, `"2d 6h"`, `"42ns"`).
pub fn Duration::format_parts(self : Duration) -> String {
  if self.is_finite() && self.is_negative() {
    // Effect formats the magnitude and prefixes a single sign ("-1ms 500000ns").
    return "-" + self.abs().format_parts()
  }
  match self.parts() {
    None => if self is Infinity { "Infinity" } else { "-Infinity" }
    Some(p) => {
      if self.is_zero() {
        return "0"
      }
      let pieces : Array[String] = []
      if p.days != 0L {
        pieces.push("\{p.days}d")
      }
      if p.hours != 0L {
        pieces.push("\{p.hours}h")
      }
      if p.minutes != 0L {
        pieces.push("\{p.minutes}m")
      }
      if p.seconds != 0L {
        pieces.push("\{p.seconds}s")
      }
      if p.millis != 0L {
        pieces.push("\{p.millis}ms")
      }
      if p.nanos != 0L {
        pieces.push("\{p.nanos}ns")
      }
      let sb = StringBuilder()
      for i in 0..<pieces.length() {
        if i > 0 {
          sb.write_char(' ')
        }
        sb.write_string(pieces[i])
      }
      sb.to_string()
    }
  }
}

///|
/// Format a finite duration as an ISO-8601 duration (`"P1DT2H3M4.5S"`, `"PT0S"` for zero).
/// Returns `None` for `Infinity` and `negative_infinity()`. Like Effect's `Duration.formatIso`,
/// a negative finite duration is rendered with a leading `-` (`"-PT1S"`).
pub fn Duration::format_iso(self : Duration) -> String? {
  guard self is Finite(n) && n != duration_neg_inf_nanos else { return None }
  if n < 0L {
    return Finite(-n).format_iso().map(s => "-" + s)
  }
  let days = n / duration_nanos_per_day
  let hours = n % duration_nanos_per_day / duration_nanos_per_hour
  let minutes = n % duration_nanos_per_hour / duration_nanos_per_minute
  let seconds = n % duration_nanos_per_minute / duration_nanos_per_second
  let fraction = n % duration_nanos_per_second
  let time = StringBuilder()
  if hours != 0L {
    time.write_string("\{hours}H")
  }
  if minutes != 0L {
    time.write_string("\{minutes}M")
  }
  if fraction != 0L {
    let digits = fraction.to_string()
    let padded = StringBuilder()
    for _ in digits.length()..<9 {
      padded.write_char('0')
    }
    padded.write_string(digits)
    let chars = padded.to_string().to_array()
    let mut end = chars.length()
    while end > 0 && chars[end - 1] == '0' {
      end = end - 1
    }
    time.write_string("\{seconds}.")
    for i in 0..<end {
      time.write_char(chars[i])
    }
    time.write_char('S')
  } else if seconds != 0L {
    time.write_string("\{seconds}S")
  }
  let out = StringBuilder()
  out.write_char('P')
  if days != 0L {
    out.write_string("\{days}D")
  }
  let time_text = time.to_string()
  if !time_text.is_empty() {
    out.write_char('T')
    out.write_string(time_text)
  }
  let text = out.to_string()
  Some(if text == "P" { "PT0S" } else { text })
}

///|
/// Read `digits [(. | ,) digits{1,9}]` starting at `start`; returns
/// `(whole, fraction_in_billionths, has_fraction, next_index)`.
fn duration_iso_number(
  chars : Array[Char],
  start : Int32,
) -> (Int64, Int64, Bool, Int32)? {
  let mut i = start
  let mut whole = 0L
  let mut digits = 0
  while i < chars.length() && duration_ascii_digit(chars[i]) is Some(d) {
    if whole > (duration_max_nanos - d) / 10L {
      return None
    }
    whole = whole * 10L + d
    digits = digits + 1
    i = i + 1
  }
  if digits == 0 {
    return None
  }
  if i < chars.length() && (chars[i] == '.' || chars[i] == ',') {
    i = i + 1
    let mut frac = 0L
    let mut frac_digits = 0
    while i < chars.length() && duration_ascii_digit(chars[i]) is Some(d) {
      if frac_digits >= 9 {
        return None
      }
      frac = frac * 10L + d
      frac_digits = frac_digits + 1
      i = i + 1
    }
    if frac_digits == 0 {
      return None
    }
    while frac_digits < 9 {
      frac = frac * 10L
      frac_digits = frac_digits + 1
    }
    return Some((whole, frac, true, i))
  }
  Some((whole, 0L, false, i))
}

///|
/// Parse an ISO-8601 duration (`P[nW][nD][T[nH][nM][nS]]`, an optional fraction of up to
/// nine digits on the last time component; weeks and days must be whole). Years and months
/// are not supported. A leading `-` negates the result and a leading `+` is ignored.
pub fn Duration::from_iso(input : StringView) -> Duration? {
  let chars : Array[Char] = []
  for ch in input {
    chars.push(ch)
  }
  let n = chars.length()
  let mut i = 0
  let mut negative = false
  if i < n && (chars[i] == '+' || chars[i] == '-') {
    negative = chars[i] == '-'
    i = i + 1
  }
  guard i < n && chars[i] == 'P' else { return None }
  i = i + 1
  guard i < n else { return None }
  let mut total : Duration = Finite(0L)
  let mut rank = 0
  let mut in_time = false
  let mut seen_fraction = false
  while i < n {
    if chars[i] == 'T' {
      guard !in_time else { return None }
      in_time = true
      i = i + 1
      guard i < n else { return None }
      continue
    }
    guard !seen_fraction else { return None }
    guard duration_iso_number(chars, i) is Some((whole, frac, has_frac, next)) else {
      return None
    }
    guard next < n else { return None }
    let (unit_rank, unit_nanos) : (Int32, Int64) = match
      (in_time, chars[next]) {
      (false, 'W') => (1, duration_nanos_per_week)
      (false, 'D') => (2, duration_nanos_per_day)
      (true, 'H') => (3, duration_nanos_per_hour)
      (true, 'M') => (4, duration_nanos_per_minute)
      (true, 'S') => (5, duration_nanos_per_second)
      _ => return None
    }
    guard unit_rank > rank else { return None }
    guard !(has_frac && unit_rank <= 2) else { return None }
    rank = unit_rank
    seen_fraction = has_frac
    total = total
      .add(
        if whole == 0L {
          Finite(0L)
        } else {
          saturating_mul_nanos(whole, unit_nanos)
        },
      )
      .add(Finite(frac * (unit_nanos / duration_nanos_per_second)))
    i = next + 1
  }
  Some(if negative { total.negate() } else { total })
}

///|
/// Negative infinite duration (Effect `Duration.negativeInfinity` parity).
pub fn Duration::negative_infinity() -> Duration {
  Finite(duration_neg_inf_nanos)
}

///|
/// Return `true` when this duration is strictly less than zero (including `-Infinity`).
pub fn Duration::is_negative(self : Duration) -> Bool {
  match self {
    Finite(n) => n < 0L
    Infinity => false
  }
}

///|
/// Return the absolute value of this `Duration` (mapping `-Infinity` to `+Infinity`).
pub fn Duration::abs(self : Duration) -> Duration {
  match self {
    Infinity => Infinity
    Finite(n) =>
      if n == duration_neg_inf_nanos {
        Infinity
      } else if n < 0L {
        Finite(-n)
      } else {
        self
      }
  }
}

///|
/// Return the negated `Duration` (swapping `+Infinity` and `-Infinity`, leaving `zero` unchanged).
pub fn Duration::negate(self : Duration) -> Duration {
  match self {
    Infinity => Finite(duration_neg_inf_nanos)
    Finite(n) =>
      if n == duration_neg_inf_nanos {
        Infinity
      } else if n == 0L {
        Finite(0L)
      } else {
        Finite(-n)
      }
  }
}

///|
/// Pattern-match on a `Duration`'s representation: finite nanoseconds, positive infinity,
/// or optional negative infinity (falling back to `on_infinity` when omitted).
pub fn[A] Duration::match_(
  self : Duration,
  on_finite~ : (Int64) -> A,
  on_infinity~ : () -> A,
  on_negative_infinity? : () -> A,
) -> A {
  match self {
    Infinity => on_infinity()
    Finite(n) =>
      if n == duration_neg_inf_nanos {
        match on_negative_infinity {
          Some(f) => f()
          None => on_infinity()
        }
      } else {
        on_finite(n)
      }
  }
}

///|
/// Pattern-match on two `Duration` values: invokes `on_finite(a_ns, b_ns)` when both are
/// finite, or `on_infinity(self, other)` when either is infinite.
pub fn[A] Duration::match_pair(
  self : Duration,
  other : Duration,
  on_finite~ : (Int64, Int64) -> A,
  on_infinity~ : (Duration, Duration) -> A,
) -> A {
  match (self, other) {
    (Finite(a), Finite(b)) if a != duration_neg_inf_nanos &&
      b != duration_neg_inf_nanos => on_finite(a, b)
    _ => on_infinity(self, other)
  }
}

///|
/// Return `true` when `self < other`.
pub fn Duration::is_less_than(self : Duration, other : Duration) -> Bool {
  self < other
}

///|
/// Return `true` when `self <= other`.
pub fn Duration::is_less_than_or_equal_to(
  self : Duration,
  other : Duration,
) -> Bool {
  self <= other
}

///|
/// Return `true` when `self > other`.
pub fn Duration::is_greater_than(self : Duration, other : Duration) -> Bool {
  self > other
}

///|
/// Return `true` when `self >= other`.
pub fn Duration::is_greater_than_or_equal_to(
  self : Duration,
  other : Duration,
) -> Bool {
  self >= other
}

///|
/// Return `true` when `self == other`.
pub fn Duration::equals(self : Duration, other : Duration) -> Bool {
  self == other
}

///|
/// JavaScript's `\s` (ECMAScript `WhiteSpace` and `LineTerminator`).
fn duration_is_js_ws(c : Char) -> Bool {
  match c {
    ' ' | '\t' | '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{A0}' | '\u{1680}' =>
      true
    '\u{2028}'
    | '\u{2029}'
    | '\u{202F}'
    | '\u{205F}'
    | '\u{3000}'
    | '\u{FEFF}' => true
    _ => c >= '\u{2000}' && c <= '\u{200A}'
  }
}

///|
/// Parse a duration string exactly like Effect's `Duration.fromInput`: `"Infinity"`,
/// `"-Infinity"`, or `^-?\d+(\.\d+)?\s+<unit>$` where `<unit>` is one of `nano(s)`,
/// `micro(s)`, `milli(s)`, `second(s)`, `minute(s)`, `hour(s)`, `day(s)`, `week(s)`
/// (case-sensitive; `\s` is JavaScript whitespace). There is no surrounding whitespace,
/// `+` sign, short unit (`"10s"`) or exponent. The value is rounded to the nearest
/// nanosecond with ties away from zero; a magnitude beyond the `Int64` nanosecond range
/// saturates to the infinity of its sign. Returns `None` for anything else; see
/// `Duration::parse` for a lenient human-oriented parser.
pub fn Duration::from_input(input : StringView) -> Duration? {
  let chars : Array[Char] = []
  for ch in input {
    chars.push(ch)
  }
  let n = chars.length()
  let text = input.to_owned()
  if text == "Infinity" {
    return Some(Infinity)
  }
  if text == "-Infinity" {
    return Some(Finite(duration_neg_inf_nanos))
  }
  let mut i = 0
  let negative = n > 0 && chars[0] == '-'
  if negative {
    i = 1
  }
  let mut int_val = 0L
  let mut int_overflow = false
  let int_start = i
  while i < n && duration_ascii_digit(chars[i]) is Some(d) {
    if int_val > (duration_max_nanos - d) / 10L {
      int_overflow = true
    } else {
      int_val = int_val * 10L + d
    }
    i = i + 1
  }
  guard i > int_start else { return None }
  let frac_digits : Array[Int64] = []
  if i < n && chars[i] == '.' {
    i = i + 1
    while i < n && duration_ascii_digit(chars[i]) is Some(d) {
      frac_digits.push(d)
      i = i + 1
    }
    guard !frac_digits.is_empty() else { return None }
  }
  let ws_start = i
  while i < n && duration_is_js_ws(chars[i]) {
    i = i + 1
  }
  guard i > ws_start else { return None }
  let unit = StringBuilder()
  for j in i..<n {
    unit.write_char(chars[j])
  }
  let unit_nanos : Int64 = match unit.to_string() {
    "nano" | "nanos" => 1L
    "micro" | "micros" => duration_nanos_per_micro
    "milli" | "millis" => duration_nanos_per_milli
    "second" | "seconds" => duration_nanos_per_second
    "minute" | "minutes" => duration_nanos_per_minute
    "hour" | "hours" => duration_nanos_per_hour
    "day" | "days" => duration_nanos_per_day
    "week" | "weeks" => duration_nanos_per_week
    _ => return None
  }
  let magnitude = if int_overflow {
    Infinity
  } else {
    saturating_mul_nanos(int_val, unit_nanos).add(
      Finite(duration_fraction_nanos(frac_digits, unit_nanos)),
    )
  }
  Some(if negative { magnitude.negate() } else { magnitude })
}

///|
/// Parse a duration string like `Duration::from_input` (Effect's strict grammar),
/// aborting if `input` is invalid. For fallible parsing use `Duration::from_input` or the
/// lenient `Duration::parse`.
pub fn Duration::from_input_unsafe(input : StringView) -> Duration {
  match Duration::from_input(input) {
    Some(d) => d
    None => abort("Duration::from_input_unsafe: invalid duration input")
  }
}
