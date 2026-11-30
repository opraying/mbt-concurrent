/// - **Overlay**: builder-values — Value-type nanosecond-precision `Duration` with `Infinity`, saturating arithmetic, ordering, and `ToDuration` conversions.

///|
let duration_max_nanos : Int64 = 9223372036854775807L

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
/// Non-negative value-type duration with nanosecond `Int64` precision and `Infinity`.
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
  if value <= 0L {
    return Finite(0L)
  }
  if value > duration_max_nanos / unit_nanos {
    Infinity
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
/// Construct a `Duration` from nanoseconds (clamping negative values to `zero`).
pub fn Duration::nanos(n : Int64) -> Duration {
  Finite(if n <= 0L { 0L } else { n })
}

///|
/// Construct a `Duration` from nanoseconds (clamping negative values to `zero`).
/// Alias for `Duration::nanos`.
pub fn Duration::from_nanos(n : Int64) -> Duration {
  Duration::nanos(n)
}

///|
/// Construct a `Duration` from microseconds (clamping negatives to `zero`, saturating overflow to `Infinity`).
pub fn Duration::micros(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_micro)
}

///|
/// Construct a `Duration` from milliseconds (clamping negatives to `zero`, saturating overflow to `Infinity`).
pub fn Duration::millis(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_milli)
}

///|
/// Construct a `Duration` from seconds (clamping negatives to `zero`, saturating overflow to `Infinity`).
pub fn Duration::seconds(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_second)
}

///|
/// Construct a `Duration` from minutes (clamping negatives to `zero`, saturating overflow to `Infinity`).
pub fn Duration::minutes(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_minute)
}

///|
/// Construct a `Duration` from hours (clamping negatives to `zero`, saturating overflow to `Infinity`).
pub fn Duration::hours(n : Int64) -> Duration {
  saturating_mul_nanos(n, duration_nanos_per_hour)
}

///|
/// Construct a `Duration` from days (clamping negatives to `zero`, saturating overflow to `Infinity`).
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
/// Convert a finite `Duration` to whole nanoseconds, returning `None` for `Infinity`.
pub fn Duration::to_nanos(self : Duration) -> Int64? {
  match self {
    Finite(n) => Some(n)
    Infinity => None
  }
}

///|
/// Convert a finite `Duration` to whole microseconds (truncating toward zero), returning `None` for `Infinity`.
pub fn Duration::to_micros(self : Duration) -> Int64? {
  match self {
    Finite(n) => Some(n / duration_nanos_per_micro)
    Infinity => None
  }
}

///|
/// Convert a finite `Duration` to whole milliseconds (truncating toward zero), returning `None` for `Infinity`.
pub fn Duration::to_millis(self : Duration) -> Int64? {
  match self {
    Finite(n) => Some(n / duration_nanos_per_milli)
    Infinity => None
  }
}

///|
/// Convert this `Duration` to floating-point seconds (`+Infinity` for `Duration::Infinity`).
pub fn Duration::to_seconds_f64(self : Duration) -> Double {
  match self {
    Finite(n) => n.to_double() / 1_000_000_000.0
    Infinity => duration_pos_inf_f64
  }
}

///|
/// Return `true` when this duration is exactly zero (`0ns`).
pub fn Duration::is_zero(self : Duration) -> Bool {
  self is Finite(0L)
}

///|
/// Return `true` when this duration is finite (not `Infinity`).
pub fn Duration::is_finite(self : Duration) -> Bool {
  self is Finite(_)
}

///|
/// Add two durations, saturating to `Infinity` on overflow.
pub fn Duration::add(self : Duration, other : Duration) -> Duration {
  match (self, other) {
    (Infinity, _) | (_, Infinity) => Infinity
    (Finite(a), Finite(b)) =>
      if a > duration_max_nanos - b {
        Infinity
      } else {
        Finite(a + b)
      }
  }
}

///|
/// Subtract `other` from `self`, clamping at `Duration::zero()` on underflow.
pub fn Duration::sub(self : Duration, other : Duration) -> Duration {
  match (self, other) {
    (Infinity, Infinity) => Finite(0L)
    (Infinity, Finite(_)) => Infinity
    (Finite(_), Infinity) => Finite(0L)
    (Finite(a), Finite(b)) => if a > b { Finite(a - b) } else { Finite(0L) }
  }
}

///|
/// Scale this duration by `factor`. Non-positive or `NaN` factors yield `Duration::zero()`.
pub fn Duration::scale(self : Duration, factor : Double) -> Duration {
  if factor != factor || factor <= 0.0 {
    return Finite(0L)
  }
  match self {
    Infinity => Infinity
    Finite(0L) => Finite(0L)
    Finite(n) =>
      if factor == duration_pos_inf_f64 {
        Infinity
      } else {
        let scaled = n.to_double() * factor
        if scaled != scaled || scaled <= 0.0 {
          Finite(0L)
        } else if scaled >= duration_max_nanos_f64 {
          Infinity
        } else {
          Finite(scaled.to_int64())
        }
      }
  }
}

///|
/// Divide this duration by `divisor`, returning `None` for non-positive, `NaN`, or `Infinity / Infinity`.
pub fn Duration::divided_by(self : Duration, divisor : Double) -> Duration? {
  if divisor != divisor || divisor <= 0.0 {
    return None
  }
  match self {
    Infinity =>
      if divisor == duration_pos_inf_f64 {
        None
      } else {
        Some(Infinity)
      }
    Finite(n) =>
      if divisor == duration_pos_inf_f64 {
        Some(Finite(0L))
      } else {
        let quotient = n.to_double() / divisor
        if quotient != quotient || quotient <= 0.0 {
          Some(Finite(0L))
        } else if quotient >= duration_max_nanos_f64 {
          Some(Infinity)
        } else {
          Some(Finite(quotient.to_int64()))
        }
      }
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
/// Return `true` when `self` lies within `[minimum, maximum]` inclusive.
pub fn Duration::between(
  self : Duration,
  minimum~ : Duration,
  maximum~ : Duration,
) -> Bool {
  self >= minimum && self <= maximum
}

///|
/// Return the absolute difference `|self - other|` between two durations.
/// Two `Infinity` values have zero difference; `Infinity` vs `Finite` yields `Infinity`.
pub fn Duration::abs_diff(self : Duration, other : Duration) -> Duration {
  match (self, other) {
    (Infinity, Infinity) => Finite(0L)
    (Infinity, Finite(_)) | (Finite(_), Infinity) => Infinity
    (Finite(a), Finite(b)) => if a >= b { Finite(a - b) } else { Finite(b - a) }
  }
}

///|
/// Multiply a duration by a non-negative integer `factor`, saturating to `Infinity`.
/// Non-positive factors return `Duration::zero()`.
pub fn Duration::times(self : Duration, factor : Int64) -> Duration {
  if factor <= 0L {
    return Finite(0L)
  }
  match self {
    Infinity => Infinity
    Finite(0L) => Finite(0L)
    Finite(n) =>
      if n > duration_max_nanos / factor {
        Infinity
      } else {
        Finite(n * factor)
      }
  }
}

///|
/// Split a finite duration into `(whole_seconds, remaining_nanos)`.
/// Returns `None` for `Infinity`.
pub fn Duration::to_hrtime(self : Duration) -> (Int64, Int64)? {
  match self {
    Infinity => None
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
/// with units `"ns"`, `"us"`, `"ms"`, `"s"`, `"m"`, `"h"`, `"d"`, as well as `"infinity"` / `"inf"`.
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
  let mut frac_12 : Int64 = 0L
  let mut frac_digits = 0
  if idx < end && chars[idx] == '.' {
    idx = idx + 1
    let mut has_frac_digit = false
    while idx < end {
      match duration_ascii_digit(chars[idx]) {
        Some(d) => {
          has_frac_digit = true
          if frac_digits < 12 {
            frac_12 = frac_12 * 10L + d
            frac_digits = frac_digits + 1
          }
          idx = idx + 1
        }
        None => break
      }
    }
    if !has_frac_digit {
      return None
    }
  }
  while frac_digits < 12 {
    frac_12 = frac_12 * 10L
    frac_digits = frac_digits + 1
  }
  if idx >= end {
    return None
  }
  let unit_sb = StringBuilder()
  for i in idx..<end {
    unit_sb.write_char(chars[i])
  }
  let unit = unit_sb.to_string()
  let (unit_nanos, frac_mult, frac_div) : (Int64, Int64, Int64) = match unit {
    "ns" => (1L, 1L, 1_000_000_000_000L)
    "us" => (duration_nanos_per_micro, 1L, 1_000_000_000L)
    "ms" => (duration_nanos_per_milli, 1L, 1_000_000L)
    "s" => (duration_nanos_per_second, 1L, 1_000L)
    "m" => (duration_nanos_per_minute, 60L, 1_000L)
    "h" => (duration_nanos_per_hour, 3_600L, 1_000L)
    "d" => (duration_nanos_per_day, 86_400L, 1_000L)
    _ => return None
  }
  if int_overflow {
    return Some(Infinity)
  }
  let base = saturating_mul_nanos(int_val, unit_nanos)
  let frac_ns = frac_12 * frac_mult / frac_div
  Some(base.add(Duration::nanos(frac_ns)))
}

///|
/// Format this `Duration` as a compact human-readable string (e.g. `"0ns"`, `"500ms"`, `"2s"`, `"5m"`, `"infinity"`).
pub fn Duration::format(self : Duration) -> String {
  match self {
    Infinity => "infinity"
    Finite(0L) => "0ns"
    Finite(n) =>
      if n % duration_nanos_per_day == 0L {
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
