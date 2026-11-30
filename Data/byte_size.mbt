/// - **Overlay**: builder-values — Non-negative `ByteSize` value type with binary/SI units, parsing, saturating arithmetic, and human formatting.

///|
let byte_size_max : Int64 = 9223372036854775807L

///|
let byte_size_max_f64 : Double = 9223372036854775807.0

///|
let byte_size_kib : Int64 = 1024L

///|
let byte_size_mib : Int64 = 1048576L

///|
let byte_size_gib : Int64 = 1073741824L

///|
let byte_size_tib : Int64 = 1099511627776L

///|
let byte_size_kb : Int64 = 1_000L

///|
let byte_size_mb : Int64 = 1_000_000L

///|
let byte_size_gb : Int64 = 1_000_000_000L

///|
let byte_size_tb : Int64 = 1_000_000_000_000L

///|
/// Non-negative byte size represented as a 64-bit integer count of bytes.
#derive(Eq, Compare, @debug.Debug)
pub struct ByteSize(Int64)

///|
pub impl Show for ByteSize with fn output(self, logger) {
  logger.write_string(self.format())
}

///|
pub extend ByteSize with Show::{output}

///|
fn byte_size_saturating_mul(value : Int64, unit : Int64) -> ByteSize {
  if value <= 0L {
    return ByteSize(0L)
  }
  if value > byte_size_max / unit {
    ByteSize(byte_size_max)
  } else {
    ByteSize(value * unit)
  }
}

///|
/// Zero bytes (`0 B`).
pub fn ByteSize::zero() -> ByteSize {
  ByteSize(0L)
}

///|
/// Construct a `ByteSize` from a byte count (clamping negative values to `0`).
pub fn ByteSize::bytes(n : Int64) -> ByteSize {
  ByteSize(if n <= 0L { 0L } else { n })
}

///|
/// Construct a `ByteSize` from kibibytes (`1024` bytes each), clamping negatives to `0` and saturating on overflow.
pub fn ByteSize::kib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_kib)
}

///|
/// Construct a `ByteSize` from mebibytes (`1024^2` bytes each), clamping negatives to `0` and saturating on overflow.
pub fn ByteSize::mib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_mib)
}

///|
/// Construct a `ByteSize` from gibibytes (`1024^3` bytes each), clamping negatives to `0` and saturating on overflow.
pub fn ByteSize::gib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_gib)
}

///|
/// Construct a `ByteSize` from tebibytes (`1024^4` bytes each), clamping negatives to `0` and saturating on overflow.
pub fn ByteSize::tib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_tib)
}

///|
/// Construct a `ByteSize` from SI kilobytes (`1000` bytes each), clamping negatives to `0` and saturating on overflow.
pub fn ByteSize::kb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_kb)
}

///|
/// Construct a `ByteSize` from SI megabytes (`10^6` bytes each), clamping negatives to `0` and saturating on overflow.
pub fn ByteSize::mb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_mb)
}

///|
/// Construct a `ByteSize` from SI gigabytes (`10^9` bytes each), clamping negatives to `0` and saturating on overflow.
pub fn ByteSize::gb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_gb)
}

///|
/// Construct a `ByteSize` from SI terabytes (`10^12` bytes each), clamping negatives to `0` and saturating on overflow.
pub fn ByteSize::tb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_tb)
}

///|
fn bs_is_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

///|
fn bs_to_lower_ascii(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      sb.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn bs_unit_multiplier(unit_lower : String) -> Int64? {
  match unit_lower {
    "" | "b" => Some(1L)
    "kb" => Some(byte_size_kb)
    "mb" => Some(byte_size_mb)
    "gb" => Some(byte_size_gb)
    "tb" => Some(byte_size_tb)
    "kib" => Some(byte_size_kib)
    "mib" => Some(byte_size_mib)
    "gib" => Some(byte_size_gib)
    "tib" => Some(byte_size_tib)
    _ => None
  }
}

///|
/// Parse a human-readable byte size such as `"512B"`, `"10 KB"`, `"1.5 MiB"`, or `"2gib"`
/// (supports `B`, `KB`, `MB`, `GB`, `TB`, `KiB`, `MiB`, `GiB`, `TiB`, case-insensitive).
pub fn ByteSize::parse(input : StringView) -> ByteSize? {
  let chars : Array[Char] = []
  for c in input {
    chars.push(c)
  }
  let mut start = 0
  let mut end = chars.length()
  while start < end && bs_is_ws(chars[start]) {
    start += 1
  }
  while end > start && bs_is_ws(chars[end - 1]) {
    end -= 1
  }
  if start >= end {
    return None
  }
  // Parse numeric prefix: digits with optional single decimal point.
  let mut idx = start
  let mut int_part = 0L
  let mut int_overflow = false
  let mut int_digits = 0
  while idx < end && chars[idx] >= '0' && chars[idx] <= '9' {
    let digit = (chars[idx].to_int() - '0'.to_int()).to_int64()
    if !int_overflow {
      if int_part > (byte_size_max - digit) / 10L {
        int_overflow = true
        int_part = byte_size_max
      } else {
        int_part = int_part * 10L + digit
      }
    }
    int_digits += 1
    idx += 1
  }
  let mut has_dot = false
  let mut frac_num = 0.0
  let mut frac_den = 1.0
  let mut frac_digits = 0
  if idx < end && chars[idx] == '.' {
    has_dot = true
    idx += 1
    while idx < end && chars[idx] >= '0' && chars[idx] <= '9' {
      let digit = (chars[idx].to_int() - '0'.to_int()).to_double()
      if frac_digits < 15 {
        frac_num = frac_num * 10.0 + digit
        frac_den = frac_den * 10.0
      }
      frac_digits += 1
      idx += 1
    }
  }
  if int_digits == 0 && frac_digits == 0 {
    return None
  }
  if has_dot && frac_digits == 0 {
    return None
  }
  // Skip whitespace between number and unit.
  while idx < end && bs_is_ws(chars[idx]) {
    idx += 1
  }
  let unit_sb = StringBuilder()
  while idx < end {
    unit_sb.write_char(chars[idx])
    idx += 1
  }
  let unit_lower = bs_to_lower_ascii(unit_sb.to_string())
  match bs_unit_multiplier(unit_lower) {
    None => None
    Some(mult) =>
      if !has_dot {
        if int_overflow {
          Some(ByteSize(byte_size_max))
        } else {
          Some(byte_size_saturating_mul(int_part, mult))
        }
      } else if int_overflow {
        Some(ByteSize(byte_size_max))
      } else {
        let base = byte_size_saturating_mul(int_part, mult).0
        let extra_f = frac_num * mult.to_double() / frac_den
        let extra = if extra_f >= byte_size_max_f64 {
          byte_size_max
        } else {
          (extra_f + 0.5).to_int64()
        }
        if base > byte_size_max - extra {
          Some(ByteSize(byte_size_max))
        } else {
          Some(ByteSize(base + extra))
        }
      }
  }
}

///|
/// Return the underlying non-negative byte count as `Int64`.
pub fn ByteSize::to_bytes(self : ByteSize) -> Int64 {
  self.0
}

///|
/// Return `true` when this `ByteSize` is zero bytes.
pub fn ByteSize::is_zero(self : ByteSize) -> Bool {
  self.0 == 0L
}

///|
/// Add two `ByteSize` values, saturating at `Int64` maximum on overflow.
pub fn ByteSize::add(self : ByteSize, other : ByteSize) -> ByteSize {
  if self.0 > byte_size_max - other.0 {
    ByteSize(byte_size_max)
  } else {
    ByteSize(self.0 + other.0)
  }
}

///|
/// Subtract `other` from `self`, clamping at `0` bytes.
pub fn ByteSize::sub(self : ByteSize, other : ByteSize) -> ByteSize {
  if self.0 <= other.0 {
    ByteSize(0L)
  } else {
    ByteSize(self.0 - other.0)
  }
}

///|
/// Scale this `ByteSize` by a non-negative floating-point factor (clamping negative/NaN to `0` and saturating on overflow).
pub fn ByteSize::scale(self : ByteSize, factor : Double) -> ByteSize {
  if factor != factor || factor <= 0.0 || self.0 == 0L {
    return ByteSize(0L)
  }
  let scaled = self.0.to_double() * factor
  if scaled != scaled || scaled <= 0.0 {
    ByteSize(0L)
  } else if scaled >= byte_size_max_f64 {
    ByteSize(byte_size_max)
  } else {
    ByteSize((scaled + 0.5).to_int64())
  }
}

///|
/// Return the smaller of two `ByteSize` values.
pub fn ByteSize::min(self : ByteSize, other : ByteSize) -> ByteSize {
  if self.0 <= other.0 {
    self
  } else {
    other
  }
}

///|
/// Return the larger of two `ByteSize` values.
pub fn ByteSize::max(self : ByteSize, other : ByteSize) -> ByteSize {
  if self.0 >= other.0 {
    self
  } else {
    other
  }
}

///|
fn bs_format_unit(bytes : Int64, unit : Int64, label : String) -> String {
  if bytes % unit == 0L {
    let whole = bytes / unit
    "\{whole} \{label}"
  } else {
    // Round to 2 decimal places without trailing zeros.
    let scaled = (bytes.to_double() * 100.0 / unit.to_double() + 0.5).to_int64()
    let whole = scaled / 100L
    let frac = scaled % 100L
    if frac == 0L {
      "\{whole} \{label}"
    } else if frac % 10L == 0L {
      let tenths = frac / 10L
      "\{whole}.\{tenths} \{label}"
    } else if frac < 10L {
      "\{whole}.0\{frac} \{label}"
    } else {
      "\{whole}.\{frac} \{label}"
    }
  }
}

///|
/// Format this `ByteSize` into a human-readable binary unit string (`B`, `KiB`, `MiB`, `GiB`, `TiB`).
pub fn ByteSize::format(self : ByteSize) -> String {
  let n = self.0
  if n >= byte_size_tib {
    bs_format_unit(n, byte_size_tib, "TiB")
  } else if n >= byte_size_gib {
    bs_format_unit(n, byte_size_gib, "GiB")
  } else if n >= byte_size_mib {
    bs_format_unit(n, byte_size_mib, "MiB")
  } else if n >= byte_size_kib {
    bs_format_unit(n, byte_size_kib, "KiB")
  } else {
    "\{n} B"
  }
}
