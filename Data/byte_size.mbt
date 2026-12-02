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
let byte_size_pib : Int64 = 1125899906842624L

///|
let byte_size_eib : Int64 = 1152921504606846976L

///|
let byte_size_kb : Int64 = 1_000L

///|
let byte_size_mb : Int64 = 1_000_000L

///|
let byte_size_gb : Int64 = 1_000_000_000L

///|
let byte_size_tb : Int64 = 1_000_000_000_000L

///|
let byte_size_pb : Int64 = 1_000_000_000_000_000L

///|
let byte_size_eb : Int64 = 1_000_000_000_000_000_000L

///|
/// Non-negative byte size represented as a 64-bit integer count of bytes.
#derive(Eq, Compare, @debug.Debug)
pub struct ByteSize(Int64)

///|
pub impl Hash for ByteSize with fn hash_combine(self, hasher) {
  hasher.combine_int64(self.0)
}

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
#alias(kibibytes)
pub fn ByteSize::kib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_kib)
}

///|
/// Construct a `ByteSize` from mebibytes (`1024^2` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(mebibytes)
pub fn ByteSize::mib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_mib)
}

///|
/// Construct a `ByteSize` from gibibytes (`1024^3` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(gibibytes)
pub fn ByteSize::gib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_gib)
}

///|
/// Construct a `ByteSize` from tebibytes (`1024^4` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(tebibytes)
pub fn ByteSize::tib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_tib)
}

///|
/// Construct a `ByteSize` from SI kilobytes (`1000` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(kilobytes)
pub fn ByteSize::kb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_kb)
}

///|
/// Construct a `ByteSize` from SI megabytes (`10^6` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(megabytes)
pub fn ByteSize::mb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_mb)
}

///|
/// Construct a `ByteSize` from SI gigabytes (`10^9` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(gigabytes)
pub fn ByteSize::gb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_gb)
}

///|
/// Construct a `ByteSize` from SI terabytes (`10^12` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(terabytes)
pub fn ByteSize::tb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_tb)
}

///|
/// Construct a `ByteSize` from SI petabytes (`10^15` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(petabytes)
pub fn ByteSize::pb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_pb)
}

///|
/// Construct a `ByteSize` from SI exabytes (`10^18` bytes each), clamping negatives to `0` and saturating on overflow
/// (an `Int64` byte count holds at most `9 EB`).
#alias(exabytes)
pub fn ByteSize::eb(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_eb)
}

///|
/// Construct a `ByteSize` from pebibytes (`1024^5` bytes each), clamping negatives to `0` and saturating on overflow.
#alias(pebibytes)
pub fn ByteSize::pib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_pib)
}

///|
/// Construct a `ByteSize` from exbibytes (`1024^6` bytes each), clamping negatives to `0` and saturating on overflow
/// (an `Int64` byte count holds at most `7 EiB`).
#alias(exbibytes)
pub fn ByteSize::eib(n : Int64) -> ByteSize {
  byte_size_saturating_mul(n, byte_size_eib)
}

///|
/// Saturating constructor helper for units whose unit size exceeds `Int64::max_value`.
fn byte_size_saturating_overflow_unit(n : Int64) -> ByteSize {
  if n <= 0L {
    ByteSize(0L)
  } else {
    ByteSize(byte_size_max)
  }
}

///|
/// Construct a `ByteSize` from SI zettabytes (`10^21` bytes each).
/// Clamps negatives to `0`; any positive count saturates at `Int64::max_value` bytes
/// because `1 ZB` exceeds the `Int64` byte-count range.
pub fn ByteSize::zettabytes(n : Int64) -> ByteSize {
  byte_size_saturating_overflow_unit(n)
}

///|
/// Construct a `ByteSize` from SI yottabytes (`10^24` bytes each).
/// Clamps negatives to `0`; any positive count saturates at `Int64::max_value` bytes
/// because `1 YB` exceeds the `Int64` byte-count range.
pub fn ByteSize::yottabytes(n : Int64) -> ByteSize {
  byte_size_saturating_overflow_unit(n)
}

///|
/// Construct a `ByteSize` from SI ronnabytes (`10^27` bytes each).
/// Clamps negatives to `0`; any positive count saturates at `Int64::max_value` bytes
/// because `1 RB` exceeds the `Int64` byte-count range.
pub fn ByteSize::ronnabytes(n : Int64) -> ByteSize {
  byte_size_saturating_overflow_unit(n)
}

///|
/// Construct a `ByteSize` from SI quettabytes (`10^30` bytes each).
/// Clamps negatives to `0`; any positive count saturates at `Int64::max_value` bytes
/// because `1 QB` exceeds the `Int64` byte-count range.
pub fn ByteSize::quettabytes(n : Int64) -> ByteSize {
  byte_size_saturating_overflow_unit(n)
}

///|
/// Construct a `ByteSize` from IEC zebibytes (`1024^7` bytes each).
/// Clamps negatives to `0`; any positive count saturates at `Int64::max_value` bytes
/// because `1 ZiB` exceeds the `Int64` byte-count range.
pub fn ByteSize::zebibytes(n : Int64) -> ByteSize {
  byte_size_saturating_overflow_unit(n)
}

///|
/// Construct a `ByteSize` from IEC yobibytes (`1024^8` bytes each).
/// Clamps negatives to `0`; any positive count saturates at `Int64::max_value` bytes
/// because `1 YiB` exceeds the `Int64` byte-count range.
pub fn ByteSize::yobibytes(n : Int64) -> ByteSize {
  byte_size_saturating_overflow_unit(n)
}

///|
/// Canonical byte unit symbols: SI decimal units (powers of `1000`: `B`, `kB` .. `QB`)
/// and IEC binary units (powers of `1024`: `KiB` .. `YiB`).
///
/// Units from `ZB`/`ZiB` upwards exceed the `Int64` byte count of `ByteSize`; they are
/// usable with `ByteSize::to_unit`, `ByteSize::format` and (for a zero quantity) parsing.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum ByteSizeUnit {
  B
  KB
  MB
  GB
  TB
  PB
  EB
  ZB
  YB
  RB
  QB
  KiB
  MiB
  GiB
  TiB
  PiB
  EiB
  ZiB
  YiB
}

///|
/// Unit system used by `ByteSize::format` when no explicit unit is given.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum ByteSizeSystem {
  Decimal
  Binary
}

///|
pub impl Show for ByteSizeSystem with fn output(self, logger) {
  logger.write_string(
    match self {
      Decimal => "decimal"
      Binary => "binary"
    },
  )
}

///|
pub extend ByteSizeSystem with Show::{output, to_string}

///|
/// Error raised by `ByteSize::from_string` for unsupported syntax or units, quantities that are
/// not an integral number of bytes, and byte counts beyond the `Int64` range.
#derive(Eq, @debug.Debug)
pub(all) suberror ByteSizeError {
  InvalidByteSize(String)
}

///|
pub impl Show for ByteSizeError with fn output(self, logger) {
  match self {
    InvalidByteSize(message) =>
      logger.write_string("Invalid ByteSize: " + message)
  }
}

///|
pub extend ByteSizeError with Show::{output, to_string}

///|
let byte_size_all_units : Array[ByteSizeUnit] = [
  B,
  KB,
  MB,
  GB,
  TB,
  PB,
  EB,
  ZB,
  YB,
  RB,
  QB,
  KiB,
  MiB,
  GiB,
  TiB,
  PiB,
  EiB,
  ZiB,
  YiB,
]

///|
let byte_size_decimal_units : Array[ByteSizeUnit] = [
  B,
  KB,
  MB,
  GB,
  TB,
  PB,
  EB,
  ZB,
  YB,
  RB,
  QB,
]

///|
let byte_size_binary_units : Array[ByteSizeUnit] = [
  B,
  KiB,
  MiB,
  GiB,
  TiB,
  PiB,
  EiB,
  ZiB,
  YiB,
]

///|
/// Return the canonical symbol of this unit (`"B"`, `"kB"`, `"MB"`, ..., `"KiB"`, `"MiB"`, ...).
pub fn ByteSizeUnit::symbol(self : ByteSizeUnit) -> String {
  match self {
    B => "B"
    KB => "kB"
    MB => "MB"
    GB => "GB"
    TB => "TB"
    PB => "PB"
    EB => "EB"
    ZB => "ZB"
    YB => "YB"
    RB => "RB"
    QB => "QB"
    KiB => "KiB"
    MiB => "MiB"
    GiB => "GiB"
    TiB => "TiB"
    PiB => "PiB"
    EiB => "EiB"
    ZiB => "ZiB"
    YiB => "YiB"
  }
}

///|
/// Return the lowercase singular unit name (`"byte"`, `"kilobyte"`, ..., `"kibibyte"`, ...).
pub fn ByteSizeUnit::name(self : ByteSizeUnit) -> String {
  match self {
    B => "byte"
    KB => "kilobyte"
    MB => "megabyte"
    GB => "gigabyte"
    TB => "terabyte"
    PB => "petabyte"
    EB => "exabyte"
    ZB => "zettabyte"
    YB => "yottabyte"
    RB => "ronnabyte"
    QB => "quettabyte"
    KiB => "kibibyte"
    MiB => "mebibyte"
    GiB => "gibibyte"
    TiB => "tebibyte"
    PiB => "pebibyte"
    EiB => "exbibyte"
    ZiB => "zebibyte"
    YiB => "yobibyte"
  }
}

///|
/// Return `true` for IEC binary units (`KiB` .. `YiB`); `B` and the SI units return `false`.
pub fn ByteSizeUnit::is_binary(self : ByteSizeUnit) -> Bool {
  match self {
    KiB | MiB | GiB | TiB | PiB | EiB | ZiB | YiB => true
    _ => false
  }
}

///|
/// Parse a canonical unit symbol (`"kB"`, `"MiB"`, case-sensitive) or a lowercase unit name
/// in singular or plural form (`"kilobyte"`, `"mebibytes"`).
pub fn ByteSizeUnit::from_string(input : StringView) -> ByteSizeUnit? {
  byte_size_unit_lookup(input.to_owned(), false)
}

///|
pub impl Show for ByteSizeUnit with fn output(self, logger) {
  logger.write_string(self.symbol())
}

///|
pub extend ByteSizeUnit with Show::{output, to_string}

///|
fn byte_size_unit_exponent(unit : ByteSizeUnit) -> Int32 {
  match unit {
    B => 0
    KB | KiB => 1
    MB | MiB => 2
    GB | GiB => 3
    TB | TiB => 4
    PB | PiB => 5
    EB | EiB => 6
    ZB | ZiB => 7
    YB | YiB => 8
    RB => 9
    QB => 10
  }
}

///|
fn byte_size_unit_factor(unit : ByteSizeUnit) -> @bigint.BigInt {
  let base : @bigint.BigInt = if unit.is_binary() { 1024N } else { 1000N }
  let mut out : @bigint.BigInt = 1N
  for _ in 0..<byte_size_unit_exponent(unit) {
    out = out * base
  }
  out
}

///|
fn byte_size_unit_factor_i64(unit : ByteSizeUnit) -> Int64? {
  let factor = byte_size_unit_factor(unit)
  if factor > @bigint.BigInt::from_int64(byte_size_max) {
    None
  } else {
    Some(factor.to_int64())
  }
}

///|
fn byte_size_unit_lookup(name : String, ignore_case : Bool) -> ByteSizeUnit? {
  let wanted = if ignore_case { bs_to_lower_ascii(name) } else { name }
  for unit in byte_size_all_units {
    let symbol = if ignore_case {
      bs_to_lower_ascii(unit.symbol())
    } else {
      unit.symbol()
    }
    let long = unit.name()
    if wanted == symbol || wanted == long || wanted == long + "s" {
      return Some(unit)
    }
  }
  None
}

///|
fn byte_size_pow10(n : Int32) -> @bigint.BigInt {
  let mut out : @bigint.BigInt = 1N
  for _ in 0..<n {
    out = out * 10N
  }
  out
}

///|
/// Parse a byte-size string strictly and exactly: a non-negative decimal quantity (digits with an
/// optional `.fraction`), optional whitespace, then a canonical unit symbol (`B`, `kB`, `MB`,
/// `KiB`, ...; case-sensitive) or a lowercase unit name (`byte(s)`, `kilobyte(s)`, `mebibyte(s)`, ...).
///
/// Raises `ByteSizeError` for unsupported syntax, an unknown unit, a quantity that is not an
/// integral number of bytes (`"0.5 B"`), or a byte count above `Int64` (`"1 ZB"`).
/// Unlike the lenient `ByteSize::parse`, nothing is rounded or saturated.
pub fn ByteSize::from_string(
  input : StringView,
) -> ByteSize raise ByteSizeError {
  let chars : Array[Char] = input.iter().collect()
  let mut end = chars.length()
  let mut idx = 0
  while idx < end && bs_is_ws(chars[idx]) {
    idx += 1
  }
  while end > idx && bs_is_ws(chars[end - 1]) {
    end -= 1
  }
  let digits = StringBuilder()
  let mut int_digits = 0
  while idx < end && chars[idx] >= '0' && chars[idx] <= '9' {
    digits.write_char(chars[idx])
    int_digits += 1
    idx += 1
  }
  let mut frac_digits = 0
  if int_digits > 0 && idx < end && chars[idx] == '.' {
    idx += 1
    while idx < end && chars[idx] >= '0' && chars[idx] <= '9' {
      digits.write_char(chars[idx])
      frac_digits += 1
      idx += 1
    }
    if frac_digits == 0 {
      raise InvalidByteSize("unsupported syntax \{input.to_owned().escape()}")
    }
  }
  while idx < end && bs_is_ws(chars[idx]) {
    idx += 1
  }
  let unit_sb = StringBuilder()
  while idx < end &&
        (
          (chars[idx] >= 'A' && chars[idx] <= 'Z') ||
          (chars[idx] >= 'a' && chars[idx] <= 'z')
        ) {
    unit_sb.write_char(chars[idx])
    idx += 1
  }
  let unit_name = unit_sb.to_string()
  if int_digits == 0 || unit_name.is_empty() || idx != end {
    raise InvalidByteSize("unsupported syntax \{input.to_owned().escape()}")
  }
  let unit = match byte_size_unit_lookup(unit_name, false) {
    Some(unit) => unit
    None => raise InvalidByteSize("unsupported unit \{unit_name.escape()}")
  }
  let mut quantity : @bigint.BigInt = 0N
  for c in digits.to_string() {
    quantity = quantity * 10N + @bigint.BigInt::from_int(c.to_int() - 48)
  }
  let numerator = quantity * byte_size_unit_factor(unit)
  let scale = byte_size_pow10(frac_digits)
  if numerator % scale != 0N {
    raise InvalidByteSize(
      "\{input.to_owned().escape()} does not represent an integral number of bytes",
    )
  }
  let value = numerator / scale
  if value > @bigint.BigInt::from_int64(byte_size_max) {
    raise InvalidByteSize(
      "\{input.to_owned().escape()} exceeds the Int64 byte range",
    )
  }
  ByteSize(value.to_int64())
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
/// Parse a human-readable byte size such as `"512B"`, `"10 KB"`, `"1.5 MiB"`, or `"2gib"`
/// (supports every `ByteSizeUnit` symbol and unit name such as `B`, `KB`, `MB`, `GB`, `TB`, `PB`, `EB`,
/// `KiB` .. `EiB`, `kilobytes`, `mebibyte`; case-insensitive; a missing unit means bytes).
/// Lenient: fractional bytes are rounded and values beyond `Int64` (including any non-zero
/// quantity of `ZB`/`ZiB` and larger units) saturate. Use `ByteSize::from_string` for exact parsing.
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
  let unit = if unit_lower.is_empty() {
    Some(ByteSizeUnit::B)
  } else {
    byte_size_unit_lookup(unit_lower, true)
  }
  guard unit is Some(unit) else { return None }
  match byte_size_unit_factor_i64(unit) {
    None =>
      // Units above the Int64 range: only a zero quantity is representable.
      if int_part == 0L && frac_num == 0.0 {
        Some(ByteSize(0L))
      } else {
        Some(ByteSize(byte_size_max))
      }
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
#alias(sum)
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
fn byte_size_format_with_unit(
  value : @bigint.BigInt,
  unit : ByteSizeUnit,
  precision : Int32,
  trailing_zeros : Bool,
) -> String {
  let factor = byte_size_unit_factor(unit)
  let scale = byte_size_pow10(precision)
  // Round half up, exactly.
  let rounded = (value * scale * 2N + factor) / (factor * 2N)
  let whole = rounded / scale
  let symbol = unit.symbol()
  if precision == 0 {
    return "\{whole} \{symbol}"
  }
  let raw = (rounded % scale).to_string()
  let chars : Array[Char] = []
  for _ in raw.length()..<precision {
    chars.push('0')
  }
  for c in raw {
    chars.push(c)
  }
  if !trailing_zeros {
    while chars.length() > 0 && chars[chars.length() - 1] == '0' {
      ignore(chars.pop())
    }
  }
  if chars.is_empty() {
    "\{whole} \{symbol}"
  } else {
    "\{whole}.\{String::from_array(chars)} \{symbol}"
  }
}

///|
/// Format this `ByteSize` with canonical unit symbols, rounding half up exactly.
///
/// Format the byte size as a human-readable string using binary units (`B`, `KiB`, `MiB`, ...)
/// with up to 2 fraction digits (dropping trailing zeros).
pub fn ByteSize::format(self : ByteSize) -> String {
  self.format_with()
}

///|
/// Format the byte size with configurable precision, trailing zeros, unit system, or explicit unit.
///
/// - `system`: `Binary` (default; `B`, `KiB`, `MiB`, ...) or `Decimal` (`B`, `kB`, `MB`, ...);
///   the largest unit not exceeding the value is chosen, moving up one unit when rounding
///   reaches the next unit (`1023.999 KiB` formats as `1 MiB`).
/// - `unit`: format in exactly this unit instead (overrides `system`).
/// - `precision`: maximum number of fraction digits (default `2`, clamped to `0..=20`).
/// - `trailing_zeros`: keep trailing fraction zeros (default `false`).
pub fn ByteSize::format_with(
  self : ByteSize,
  precision~ : Int32 = 2,
  trailing_zeros~ : Bool = false,
  system~ : ByteSizeSystem = Binary,
  unit? : ByteSizeUnit,
) -> String {
  let precision = if precision < 0 {
    0
  } else if precision > 20 {
    20
  } else {
    precision
  }
  let value = @bigint.BigInt::from_int64(self.0)
  if unit is Some(unit) {
    return byte_size_format_with_unit(value, unit, precision, trailing_zeros)
  }
  if self.0 == 0L {
    return "0 B"
  }
  let (units, base) : (Array[ByteSizeUnit], @bigint.BigInt) = match system {
    Decimal => (byte_size_decimal_units, 1000N)
    Binary => (byte_size_binary_units, 1024N)
  }
  let mut index = units.length() - 1
  while index > 0 && value < byte_size_unit_factor(units[index]) {
    index -= 1
  }
  if index < units.length() - 1 {
    let factor = byte_size_unit_factor(units[index])
    let scale = byte_size_pow10(precision)
    let rounded = (value * scale * 2N + factor) / (factor * 2N)
    if rounded >= base * scale {
      index += 1
    }
  }
  byte_size_format_with_unit(value, units[index], precision, trailing_zeros)
}

///|
/// Return the exact byte count as a `BigInt`.
pub fn ByteSize::to_big_int(self : ByteSize) -> @bigint.BigInt {
  @bigint.BigInt::from_int64(self.0)
}

///|
/// Return the byte count as a `Double` when it is exactly representable
/// (at most `2^53 - 1`), or `None` when it is too large.
pub fn ByteSize::to_number(self : ByteSize) -> Double? {
  if self.0 > 9007199254740991L {
    None
  } else {
    Some(self.0.to_double())
  }
}

///|
/// Convert this `ByteSize` to an approximate (floating-point) quantity of `unit`.
pub fn ByteSize::to_unit(self : ByteSize, unit : ByteSizeUnit) -> Double {
  self.0.to_double() / byte_size_unit_factor(unit).to_double()
}

///|
/// Return `true` when both byte sizes contain the same count (same as `==`).
pub fn ByteSize::equals(self : ByteSize, other : ByteSize) -> Bool {
  self.0 == other.0
}

///|
/// Return `true` when `self` is strictly smaller than `other` (same as `<`).
pub fn ByteSize::is_less_than(self : ByteSize, other : ByteSize) -> Bool {
  self.0 < other.0
}

///|
/// Return `true` when `self` is at most `other` (same as `<=`).
pub fn ByteSize::is_less_than_or_equal_to(
  self : ByteSize,
  other : ByteSize,
) -> Bool {
  self.0 <= other.0
}

///|
/// Return `true` when `self` is strictly larger than `other` (same as `>`).
pub fn ByteSize::is_greater_than(self : ByteSize, other : ByteSize) -> Bool {
  self.0 > other.0
}

///|
/// Return `true` when `self` is at least `other` (same as `>=`).
pub fn ByteSize::is_greater_than_or_equal_to(
  self : ByteSize,
  other : ByteSize,
) -> Bool {
  self.0 >= other.0
}

///|
/// Return `true` when `minimum <= self <= maximum` (inclusive on both ends).
pub fn ByteSize::between(
  self : ByteSize,
  minimum~ : ByteSize,
  maximum~ : ByteSize,
) -> Bool {
  self.0 >= minimum.0 && self.0 <= maximum.0
}

///|
/// Constrain this `ByteSize` to the inclusive range `[minimum, maximum]`
/// (`maximum` wins when `minimum > maximum`).
pub fn ByteSize::clamp(
  self : ByteSize,
  minimum~ : ByteSize,
  maximum~ : ByteSize,
) -> ByteSize {
  self.max(minimum).min(maximum)
}

///|
/// Checked subtraction: `Some(self - other)`, or `None` on underflow (`self < other`).
/// See `ByteSize::sub` for the variant clamping at zero.
pub fn ByteSize::subtract(self : ByteSize, other : ByteSize) -> ByteSize? {
  if self.0 < other.0 {
    None
  } else {
    Some(ByteSize(self.0 - other.0))
  }
}

///|
/// Checked multiplication by a non-negative integer: `None` for a negative `multiplier`
/// or when the product exceeds the `Int64` byte range.
/// See `ByteSize::scale` for the saturating floating-point variant.
pub fn ByteSize::times(self : ByteSize, multiplier : Int64) -> ByteSize? {
  if multiplier < 0L {
    None
  } else if multiplier == 0L || self.0 == 0L {
    Some(ByteSize(0L))
  } else if self.0 > byte_size_max / multiplier {
    None
  } else {
    Some(ByteSize(self.0 * multiplier))
  }
}

///|
/// Divide by a positive integer, discarding any remainder; `None` when `divisor <= 0`.
pub fn ByteSize::divide(self : ByteSize, divisor : Int64) -> ByteSize? {
  if divisor <= 0L {
    None
  } else {
    Some(ByteSize(self.0 / divisor))
  }
}

///|
/// Flexible input accepted by `ByteSize::from_input` and `ByteSize::from_input_unsafe`.
#derive(Eq, @debug.Debug)
pub(all) enum ByteSizeInput {
  Size(ByteSize)
  Bytes(Int64)
  BigInt(@bigint.BigInt)
  Number(Double)
  Text(String)
}

///|
/// Decode a `ByteSizeInput` into a `ByteSize`, raising `ByteSizeError` on
/// negative values, non-integral or unsafe numbers, overflow, or invalid syntax.
pub fn ByteSize::from_input_unsafe(
  input : ByteSizeInput,
) -> ByteSize raise ByteSizeError {
  match input {
    Size(size) => size
    Bytes(n) =>
      if n < 0L {
        raise InvalidByteSize("expected a non-negative byte count, got \{n}")
      } else {
        ByteSize(n)
      }
    BigInt(n) =>
      if n < 0N {
        raise InvalidByteSize("expected a non-negative bigint, got \{n}")
      } else if n > @bigint.BigInt::from_int64(byte_size_max) {
        raise InvalidByteSize("bigint \{n} exceeds the Int64 byte range")
      } else {
        ByteSize(n.to_int64())
      }
    Number(d) =>
      if d.is_nan() ||
        d.is_inf() ||
        d < 0.0 ||
        d.trunc() != d ||
        d > 9007199254740991.0 {
        raise InvalidByteSize(
          "expected a non-negative safe integer number, got \{d}",
        )
      } else {
        ByteSize(d.to_int64())
      }
    Text(text) => ByteSize::from_string(text)
  }
}

///|
/// Decode a `ByteSizeInput` into a `ByteSize`, returning `None` for invalid input.
pub fn ByteSize::from_input(input : ByteSizeInput) -> ByteSize? {
  Some(ByteSize::from_input_unsafe(input)) catch {
    _ => None
  }
}
