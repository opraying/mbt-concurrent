/// - **Overlay**: builder-values — Arbitrary-precision decimal `BigDecimal` (unscaled `BigInt` value + decimal scale) with Effect-v4 parsing, formatting, arithmetic, rounding modes, and numeric-equality trait impls.

///|
let big_decimal_default_precision : Int32 = 100

///|
let big_decimal_max_scale : Int64 = 10000L

///|
let big_decimal_max_scale_alignment : Int64 = 20000L

///|
let big_decimal_max_comparison_alignment : Int64 = 100L

///|
/// Errors raised by checked `BigDecimal` operations.
#derive(Eq, @debug.Debug)
pub(all) suberror BigDecimalError {
  /// The divisor of `divide` / `remainder` was zero.
  DivisionByZero
}

///|
pub impl Show for BigDecimalError with fn output(self, logger) {
  match self {
    DivisionByZero => logger.write_string("BigDecimalError: Division by zero")
  }
}

///|
pub extend BigDecimalError with Show::{output, to_string}

///|
/// Rounding behaviour used by `BigDecimal::round` and `Rational::to_big_decimal` (Effect's `RoundingMode` set).
#derive(Eq, @debug.Debug)
pub(all) enum BigDecimalRoundingMode {
  /// Round towards positive infinity.
  Ceil
  /// Round towards negative infinity.
  Floor
  /// Round towards zero (truncate).
  ToZero
  /// Round away from zero.
  FromZero
  /// Round to nearest, ties towards positive infinity.
  HalfCeil
  /// Round to nearest, ties towards negative infinity.
  HalfFloor
  /// Round to nearest, ties towards zero.
  HalfToZero
  /// Round to nearest, ties away from zero (the default).
  HalfFromZero
  /// Round to nearest, ties to the even neighbour (banker's rounding).
  HalfEven
  /// Round to nearest, ties to the odd neighbour.
  HalfOdd
}

///|
pub impl Show for BigDecimalRoundingMode with fn output(self, logger) {
  logger.write_string(
    match self {
      Ceil => "ceil"
      Floor => "floor"
      ToZero => "to-zero"
      FromZero => "from-zero"
      HalfCeil => "half-ceil"
      HalfFloor => "half-floor"
      HalfToZero => "half-to-zero"
      HalfFromZero => "half-from-zero"
      HalfEven => "half-even"
      HalfOdd => "half-odd"
    },
  )
}

///|
pub extend BigDecimalRoundingMode with Show::{output, to_string}

///|
/// Arbitrary-precision decimal number: the denoted value is `value * 10^(-scale)`.
///
/// Equality, ordering and hashing are numeric (`1.0 == 1.00`); use `value` /
/// `scale` fields to inspect the exact representation.
#derive(@debug.Debug)
pub struct BigDecimal {
  /// Unscaled integer digits.
  value : BigInt
  /// Number of decimal digits to the right of the decimal point (may be negative).
  scale : Int32
}

///|
fn big_decimal_sign_of(n : BigInt) -> Int32 {
  if n == 0N {
    0
  } else if n < 0N {
    -1
  } else {
    1
  }
}

///|
fn big_decimal_cmp(a : BigInt, b : BigInt) -> Int32 {
  if a == b {
    0
  } else if a < b {
    -1
  } else {
    1
  }
}

///|
/// `10^exponent` for a non-negative exponent, without the alignment guard.
fn big_decimal_pow10(exponent : Int32) -> BigInt {
  10N.pow(BigInt::from_int(exponent))
}

///|
/// `10^exponent` used to align two scales; aborts when the alignment exceeds 20,000 digits.
fn big_decimal_power_of_ten(exponent : Int64) -> BigInt {
  if exponent > big_decimal_max_scale_alignment {
    abort(
      "BigDecimal: scale alignment must not exceed 20000 digits, got \{exponent}",
    )
  }
  big_decimal_pow10(exponent.to_int())
}

///|
fn big_decimal_trailing_zeros(digits : String) -> Int32 {
  let mut end = digits.length()
  while end > 0 && digits.unsafe_get(end - 1) == '0' {
    end -= 1
  }
  digits.length() - end
}

///|
fn big_decimal_is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
/// Parse `chars[start:end)` (ASCII digits only, already validated) into a non-negative `BigInt`.
fn big_decimal_parse_digits(
  chars : ArrayView[Char],
  start : Int32,
  end : Int32,
) -> BigInt {
  let chunk_base = 1000000000000000000N
  let mut acc = 0N
  let mut i = start
  while i < end {
    let stop = if i + 18 < end { i + 18 } else { end }
    let mut chunk = 0L
    let mut mult = 1L
    while i < stop {
      chunk = chunk * 10L + (chars[i].to_int() - '0'.to_int()).to_int64()
      mult = mult * 10L
      i += 1
    }
    acc = if mult == 1000000000000000000L {
      acc * chunk_base + BigInt::from_int64(chunk)
    } else {
      acc * BigInt::from_int64(mult) + BigInt::from_int64(chunk)
    }
  }
  acc
}

///|
/// Create a `BigDecimal` from an unscaled `BigInt` value and a decimal scale
/// (`make(12345N, 2)` is `123.45`; `make(123N, -2)` is `12300`).
#alias(new)
pub fn BigDecimal::make(value : BigInt, scale : Int32) -> BigDecimal {
  { value, scale, }
}

///|
/// Construct a pre-normalized `BigDecimal`, aborting if `value` is non-zero and
/// divisible by `10` (i.e. has trailing decimal zeros).
pub fn BigDecimal::make_normalized_unsafe(
  value : BigInt,
  scale : Int32,
) -> BigDecimal {
  if value != 0N && value % 10N == 0N {
    abort("BigDecimal::make_normalized_unsafe: value must be normalized")
  }
  { value, scale: if value == 0N { 0 } else { scale }, }
}

///|
/// Rounding helper returning `1N` when the most significant decimal digit of `|n|`
/// is at least `5`, and `0N` otherwise.
pub fn BigDecimal::round_terminal(n : BigInt) -> BigInt {
  let abs_val = if n < 0N { -n } else { n }
  let digits = abs_val.to_string()
  if digits.length() > 0 && digits.unsafe_get(0) >= '5' {
    1N
  } else {
    0N
  }
}

///|
/// The decimal `0` (value `0`, scale `0`).
pub fn BigDecimal::zero() -> BigDecimal {
  { value: 0N, scale: 0, }
}

///|
/// The decimal `1` (value `1`, scale `0`).
pub fn BigDecimal::one() -> BigDecimal {
  { value: 1N, scale: 0, }
}

///|
/// Create an integer `BigDecimal` (scale `0`) from a `BigInt`.
pub fn BigDecimal::from_big_int(n : BigInt) -> BigDecimal {
  { value: n, scale: 0, }
}

///|
/// Create an integer `BigDecimal` (scale `0`) from an `Int`.
pub fn BigDecimal::from_int(n : Int32) -> BigDecimal {
  { value: BigInt::from_int(n), scale: 0, }
}

///|
/// Create an integer `BigDecimal` (scale `0`) from an `Int64`.
pub fn BigDecimal::from_int64(n : Int64) -> BigDecimal {
  { value: BigInt::from_int64(n), scale: 0, }
}

///|
/// Create a `BigDecimal` from a finite `Double` using its shortest round-trip decimal
/// representation (`0.1` becomes exactly `0.1`); returns `None` for NaN and infinities.
#alias(from_number)
pub fn BigDecimal::from_double(n : Double) -> BigDecimal? {
  // inf - inf and NaN - NaN are both NaN, finite - finite is 0.
  if n - n != 0.0 {
    return None
  }
  BigDecimal::from_string(n.to_string())
}

///|
/// Parse decimal or exponent notation (`"123.45"`, `"-.5"`, `"1.5e-3"`, `"2E+10"`).
///
/// Follows Effect's `BigDecimal.fromString`: no whitespace is accepted, the empty
/// string parses as zero, and `None` is returned for malformed input or when the
/// scale (before or after removing trailing zeros) is outside ±10,000.
#alias(parse)
pub fn BigDecimal::from_string(input : StringView) -> BigDecimal? {
  let chars : Array[Char] = []
  for c in input {
    chars.push(c)
  }
  let len = chars.length()
  if len == 0 {
    return Some(BigDecimal::zero())
  }
  // Split off the exponent at the first 'e' / 'E'.
  let mut base_end = len
  for i in 0..<len {
    if chars[i] == 'e' || chars[i] == 'E' {
      base_end = i
      break
    }
  }
  let mut exp = 0L
  if base_end < len {
    if base_end == 0 {
      return None
    }
    let mut i = base_end + 1
    let mut exp_negative = false
    if i < len && (chars[i] == '+' || chars[i] == '-') {
      exp_negative = chars[i] == '-'
      i += 1
    }
    if i >= len {
      return None
    }
    while i < len {
      guard big_decimal_is_digit(chars[i]) else { return None }
      // Saturate: anything this large is rejected by the scale bounds below.
      if exp < 1000000000000000L {
        exp = exp * 10L + (chars[i].to_int() - '0'.to_int()).to_int64()
      }
      i += 1
    }
    if exp_negative {
      exp = -exp
    }
  }
  // Optional sign, digits, optional single '.' (first dot splits lead / trail).
  let mut pos = 0
  let mut negative = false
  if pos < base_end && (chars[pos] == '+' || chars[pos] == '-') {
    negative = chars[pos] == '-'
    pos += 1
  }
  let digits : Array[Char] = []
  let mut offset = 0
  let mut seen_dot = false
  while pos < base_end {
    let c = chars[pos]
    if c == '.' && !seen_dot {
      seen_dot = true
    } else if big_decimal_is_digit(c) {
      digits.push(c)
      if seen_dot {
        offset += 1
      }
    } else {
      return None
    }
    pos += 1
  }
  let digit_count = digits.length()
  if digit_count == 0 {
    return None
  }
  let scale = offset.to_int64() - exp
  let magnitude = big_decimal_parse_digits(digits, 0, digit_count)
  let mut zeros = 0
  while zeros < digit_count && digits[digit_count - 1 - zeros] == '0' {
    zeros += 1
  }
  // Keeps the format output parseable.
  let normalized_scale = if magnitude == 0N {
    scale
  } else {
    scale - zeros.to_int64()
  }
  if scale > big_decimal_max_scale || normalized_scale < -big_decimal_max_scale {
    return None
  }
  Some({
    value: if negative {
      -magnitude
    } else {
      magnitude
    },
    scale: scale.to_int(),
  })
}

///|
/// Normalize by removing trailing zeros from the unscaled value (`123.000` becomes
/// value `123`, scale `0`; `12300000` becomes value `123`, scale `-5`; zero becomes `0` at scale `0`).
pub fn BigDecimal::normalize(self : BigDecimal) -> BigDecimal {
  if self.value == 0N {
    return BigDecimal::zero()
  }
  if self.value % 10N != 0N {
    return self
  }
  let zeros = big_decimal_trailing_zeros(self.value.to_string())
  { value: self.value / big_decimal_pow10(zeros), scale: self.scale - zeros, }
}

///|
/// Change the scale: increasing it appends decimal zeros, decreasing it discards digits
/// (truncating towards zero). Aborts if the scale changes by more than 20,000 digits.
pub fn BigDecimal::scale(self : BigDecimal, scale : Int32) -> BigDecimal {
  if scale > self.scale {
    let diff = scale.to_int64() - self.scale.to_int64()
    return { value: self.value * big_decimal_power_of_ten(diff), scale, }
  }
  if scale < self.scale {
    let diff = self.scale.to_int64() - scale.to_int64()
    return { value: self.value / big_decimal_power_of_ten(diff), scale, }
  }
  self
}

///|
/// Add two decimals exactly; the result has the larger of the two scales.
/// Aborts if the operands' scales differ by more than 20,000 digits.
pub fn BigDecimal::sum(self : BigDecimal, that : BigDecimal) -> BigDecimal {
  if that.value == 0N {
    return self
  }
  if self.value == 0N {
    return that
  }
  if self.scale > that.scale {
    return {
      value: that.scale(self.scale).value + self.value,
      scale: self.scale,
    }
  }
  if self.scale < that.scale {
    return {
      value: self.scale(that.scale).value + that.value,
      scale: that.scale,
    }
  }
  { value: self.value + that.value, scale: self.scale, }
}

///|
/// Sum a sequence of decimals (zero for an empty sequence).
pub fn BigDecimal::sum_all(collection : ArrayView[BigDecimal]) -> BigDecimal {
  let mut out = BigDecimal::zero()
  for n in collection {
    out = out.sum(n)
  }
  out
}

///|
/// Subtract `that` from `self` exactly; the result has the larger of the two scales.
/// Aborts if the operands' scales differ by more than 20,000 digits.
pub fn BigDecimal::subtract(self : BigDecimal, that : BigDecimal) -> BigDecimal {
  if that.value == 0N {
    return self
  }
  if self.value == 0N {
    return { value: -that.value, scale: that.scale, }
  }
  if self.scale > that.scale {
    return {
      value: self.value - that.scale(self.scale).value,
      scale: self.scale,
    }
  }
  if self.scale < that.scale {
    return {
      value: self.scale(that.scale).value - that.value,
      scale: that.scale,
    }
  }
  { value: self.value - that.value, scale: self.scale, }
}

///|
/// Multiply two decimals exactly; the result scale is the sum of the operand scales.
pub fn BigDecimal::multiply(self : BigDecimal, that : BigDecimal) -> BigDecimal {
  if that.value == 0N || self.value == 0N {
    return BigDecimal::zero()
  }
  { value: self.value * that.value, scale: self.scale + that.scale, }
}

///|
/// Multiply a sequence of decimals (one for an empty sequence).
pub fn BigDecimal::multiply_all(
  collection : ArrayView[BigDecimal],
) -> BigDecimal {
  let mut out = BigDecimal::one()
  for n in collection {
    if n.value == 0N {
      return BigDecimal::zero()
    }
    out = out.multiply(n)
  }
  out
}

///|
fn big_decimal_round_terminal(n : BigInt) -> BigInt {
  // Leading decimal digit of |n| is >= 5.
  let digits = n.to_string()
  let pos = if n >= 0N { 0 } else { 1 }
  if digits.unsafe_get(pos) < '5' {
    0N
  } else {
    1N
  }
}

///|
fn big_decimal_divide_with_precision(
  num0 : BigInt,
  den0 : BigInt,
  scale0 : Int32,
  precision : Int32,
) -> BigDecimal {
  let num_negative = num0 < 0N
  let den_negative = den0 < 0N
  let negate_result = num_negative != den_negative
  let mut num = if num_negative { -num0 } else { num0 }
  let den = if den_negative { -den0 } else { den0 }
  let mut scale = scale0
  // Shift digits until the numerator is at least the denominator.
  while num < den {
    num = num * 10N
    scale += 1
  }
  let mut quotient = num / den
  let mut remainder = num % den
  if remainder == 0N {
    return { value: if negate_result { -quotient } else { quotient }, scale, }
  }
  let mut count = quotient.to_string().length()
  remainder = remainder * 10N
  while remainder != 0N && count < precision {
    let q = remainder / den
    let r = remainder % den
    quotient = quotient * 10N + q
    remainder = r * 10N
    count += 1
    scale += 1
  }
  if remainder != 0N {
    quotient = quotient + big_decimal_round_terminal(remainder / den)
  }
  { value: if negate_result { -quotient } else { quotient }, scale, }
}

///|
/// Divide `self` by `that`, raising `BigDecimalError::DivisionByZero` for a zero divisor.
///
/// Exact quotients are returned exactly; non-terminating quotients are computed to
/// 100 significant digits with the last digit rounded half-up (Effect's `divideUnsafe`).
pub fn BigDecimal::divide(
  self : BigDecimal,
  that : BigDecimal,
) -> BigDecimal raise BigDecimalError {
  match self.divide_option(that) {
    Some(result) => result
    None => raise DivisionByZero
  }
}

///|
/// Divide `self` by `that`, returning `None` for a zero divisor (Effect's `divide`);
/// see `divide` for the precision rules.
pub fn BigDecimal::divide_option(
  self : BigDecimal,
  that : BigDecimal,
) -> BigDecimal? {
  if that.value == 0N {
    return None
  }
  if self.value == 0N {
    return Some(BigDecimal::zero())
  }
  let scale = self.scale - that.scale
  if self.value == that.value {
    return Some({ value: 1N, scale, })
  }
  Some(
    big_decimal_divide_with_precision(
      self.value,
      that.value,
      scale,
      big_decimal_default_precision,
    ),
  )
}

///|
/// Remainder of truncating division (sign follows `self`), raising
/// `BigDecimalError::DivisionByZero` for a zero divisor. Aborts if the scales differ by more than 20,000 digits.
pub fn BigDecimal::remainder(
  self : BigDecimal,
  divisor : BigDecimal,
) -> BigDecimal raise BigDecimalError {
  match self.remainder_option(divisor) {
    Some(result) => result
    None => raise DivisionByZero
  }
}

///|
/// Remainder of truncating division (sign follows `self`), returning `None` for a zero divisor.
pub fn BigDecimal::remainder_option(
  self : BigDecimal,
  divisor : BigDecimal,
) -> BigDecimal? {
  if divisor.value == 0N {
    return None
  }
  let max = if self.scale > divisor.scale { self.scale } else { divisor.scale }
  Some({ value: self.scale(max).value % divisor.scale(max).value, scale: max, })
}

///|
fn big_decimal_compare_magnitude(a : BigDecimal, b : BigDecimal) -> Int32 {
  let a_digits = (if a.value < 0N { -a.value } else { a.value }).to_string()
  let b_digits = (if b.value < 0N { -b.value } else { b.value }).to_string()
  let exponent_difference = (a_digits.length() - b_digits.length()).to_int64() -
    a.scale.to_int64() +
    b.scale.to_int64()
  if exponent_difference != 0L {
    return if exponent_difference < 0L { -1 } else { 1 }
  }
  let length = if a_digits.length() > b_digits.length() {
    a_digits.length()
  } else {
    b_digits.length()
  }
  for i in 0..<length {
    let ca = if i < a_digits.length() { a_digits.unsafe_get(i) } else { '0' }
    let cb = if i < b_digits.length() { b_digits.unsafe_get(i) } else { '0' }
    if ca != cb {
      return if ca < cb { -1 } else { 1 }
    }
  }
  0
}

///|
fn big_decimal_compare(a : BigDecimal, b : BigDecimal) -> Int32 {
  if a.scale == b.scale {
    return big_decimal_cmp(a.value, b.value)
  }
  let a_sign = big_decimal_sign_of(a.value)
  let b_sign = big_decimal_sign_of(b.value)
  if a_sign != b_sign {
    return if a_sign < b_sign { -1 } else { 1 }
  }
  if a_sign == 0 {
    return 0
  }
  let scale_difference = a.scale.to_int64() - b.scale.to_int64()
  let absolute = if scale_difference < 0L {
    -scale_difference
  } else {
    scale_difference
  }
  if absolute > big_decimal_max_comparison_alignment {
    return if a_sign == -1 {
      big_decimal_compare_magnitude(b, a)
    } else {
      big_decimal_compare_magnitude(a, b)
    }
  }
  let power = big_decimal_pow10(absolute.to_int())
  if scale_difference > 0L {
    big_decimal_cmp(a.value, b.value * power)
  } else {
    big_decimal_cmp(a.value * power, b.value)
  }
}

///|
pub impl Eq for BigDecimal with fn equal(self, other) {
  big_decimal_compare(self, other) == 0
}

///|
pub impl Compare for BigDecimal with fn compare(self, other) {
  big_decimal_compare(self, other)
}

///|
pub impl Hash for BigDecimal with fn hash_combine(self, hasher) {
  let normalized = self.normalize()
  hasher.combine(normalized.value)
  hasher.combine(normalized.scale)
}

///|
pub impl Show for BigDecimal with fn output(self, logger) {
  logger.write_string(self.format())
}

///|
pub extend BigDecimal with Show::{output, to_string}

///|
pub extend BigDecimal with Compare::{compare}

///|
pub extend BigDecimal with Hash::{hash}

///|
pub extend BigDecimal with ToJson::{to_json}

///|
pub impl ToJson for BigDecimal with fn to_json(self) {
  {
    "_id": "BigDecimal",
    "value": Json::string(self.value.to_string()),
    "scale": Json::number(self.scale.to_double()),
  }
}

///|
pub impl Add for BigDecimal with fn add(self, other) {
  self.sum(other)
}

///|
pub impl Sub for BigDecimal with fn sub(self, other) {
  self.subtract(other)
}

///|
pub impl Mul for BigDecimal with fn mul(self, other) {
  self.multiply(other)
}

///|
pub impl Neg for BigDecimal with fn neg(self) {
  self.negate()
}

///|
/// Return the smaller of two decimals (`self` when they are numerically equal).
pub fn BigDecimal::min(self : BigDecimal, that : BigDecimal) -> BigDecimal {
  if big_decimal_compare(self, that) < 1 {
    self
  } else {
    that
  }
}

///|
/// Return the larger of two decimals (`self` when they are numerically equal).
pub fn BigDecimal::max(self : BigDecimal, that : BigDecimal) -> BigDecimal {
  if big_decimal_compare(self, that) > -1 {
    self
  } else {
    that
  }
}

///|
/// Restrict `self` to the inclusive range `[minimum, maximum]`.
pub fn BigDecimal::clamp(
  self : BigDecimal,
  minimum~ : BigDecimal,
  maximum~ : BigDecimal,
) -> BigDecimal {
  self.max(minimum).min(maximum)
}

///|
/// Return `true` when `minimum <= self <= maximum` (both bounds inclusive).
pub fn BigDecimal::between(
  self : BigDecimal,
  minimum~ : BigDecimal,
  maximum~ : BigDecimal,
) -> Bool {
  big_decimal_compare(self, minimum) >= 0 &&
  big_decimal_compare(self, maximum) <= 0
}

///|
/// Sign of the decimal: `-1`, `0` or `1`.
pub fn BigDecimal::sign(self : BigDecimal) -> Int32 {
  big_decimal_sign_of(self.value)
}

///|
/// Absolute value (scale preserved).
pub fn BigDecimal::abs(self : BigDecimal) -> BigDecimal {
  if self.value < 0N {
    { value: -self.value, scale: self.scale, }
  } else {
    self
  }
}

///|
/// Negation (scale preserved).
pub fn BigDecimal::negate(self : BigDecimal) -> BigDecimal {
  { value: -self.value, scale: self.scale, }
}

///|
/// Return `true` when the decimal is zero (at any scale).
pub fn BigDecimal::is_zero(self : BigDecimal) -> Bool {
  self.value == 0N
}

///|
/// Return `true` when the decimal is strictly negative.
pub fn BigDecimal::is_negative(self : BigDecimal) -> Bool {
  self.value < 0N
}

///|
/// Return `true` when the decimal is strictly positive.
pub fn BigDecimal::is_positive(self : BigDecimal) -> Bool {
  self.value > 0N
}

///|
/// Return `true` when the decimal has no fractional part (`1.00` is an integer).
pub fn BigDecimal::is_integer(self : BigDecimal) -> Bool {
  self.normalize().scale <= 0
}

///|
fn big_decimal_repeat_zero(sb : StringBuilder, count : Int32) -> Unit {
  for _ in 0..<count {
    sb.write_char('0')
  }
}

///|
/// Format as text. The value is normalized first; plain decimal notation is used unless
/// the absolute normalized scale is at least 16, in which case scientific notation is used
/// (see `to_exponential`). The output always parses back with `from_string`.
pub fn BigDecimal::format(self : BigDecimal) -> String {
  let normalized = self.normalize()
  if normalized.scale >= 16 || normalized.scale <= -16 {
    return normalized.to_exponential()
  }
  let negative = normalized.value < 0N
  let absolute = (if negative { -normalized.value } else { normalized.value }).to_string()
  let sb = StringBuilder()
  if negative {
    sb.write_char('-')
  }
  if normalized.scale > 0 {
    // Left-pad to at least scale + 1 digits so there is a leading integer digit.
    let pad = normalized.scale + 1 - absolute.length()
    let total = if pad > 0 {
      absolute.length() + pad
    } else {
      absolute.length()
    }
    let point = total - normalized.scale
    let mut index = 0
    if pad > 0 {
      for _ in 0..<pad {
        if index == point {
          sb.write_char('.')
        }
        sb.write_char('0')
        index += 1
      }
    }
    for c in absolute {
      if index == point {
        sb.write_char('.')
      }
      sb.write_char(c)
      index += 1
    }
  } else {
    sb.write_string(absolute)
    big_decimal_repeat_zero(sb, -normalized.scale)
  }
  sb.to_string()
}

///|
/// Format in scientific notation with a normalized mantissa (`make(123456N, -5)` is
/// `"1.23456e+10"`; zero is `"0e+0"`).
pub fn BigDecimal::to_exponential(self : BigDecimal) -> String {
  if self.value == 0N {
    return "0e+0"
  }
  let normalized = self.normalize()
  let digits = normalized.value.to_string()
  let point = if normalized.value < 0N { 2 } else { 1 }
  let sb = StringBuilder()
  let mut index = 0
  for c in digits {
    if index == point {
      sb.write_char('.')
    }
    sb.write_char(c)
    index += 1
  }
  let exp = (digits.length() - point).to_int64() - normalized.scale.to_int64()
  sb.write_char('e')
  if exp >= 0L {
    sb.write_char('+')
  }
  sb.write_string(exp.to_string())
  sb.to_string()
}

///|
/// Convert to the nearest `Double` (ties to even). Lossy: most decimals are not
/// representable, and very large magnitudes become infinity.
#alias(to_number)
pub fn BigDecimal::to_double(self : BigDecimal) -> Double {
  Rational::from_big_decimal(self).to_double()
}

///|
/// Convert to a `BigInt` when the decimal is an integer; `None` when it has a fractional part
/// (use `truncate` / `round` first to drop it).
pub fn BigDecimal::to_big_int(self : BigDecimal) -> BigInt? {
  let normalized = self.normalize()
  if normalized.scale > 0 {
    None
  } else {
    Some(normalized.value * big_decimal_pow10(-normalized.scale))
  }
}

///|
/// Convert to an `Int64` when the decimal is an integer within the `Int64` range; `None` otherwise.
pub fn BigDecimal::to_int64(self : BigDecimal) -> Int64? {
  let normalized = self.normalize()
  // Int64 has at most 19 digits; avoid materializing huge powers of ten.
  if normalized.scale > 0 || normalized.scale < -19 {
    return None
  }
  let n = normalized.value * big_decimal_pow10(-normalized.scale)
  if n < -9223372036854775808N || n > 9223372036854775807N {
    None
  } else {
    Some(n.to_int64())
  }
}

///|
/// Truncate (round towards zero) at the given scale (default `0`); values whose scale is
/// already at most `scale` are returned unchanged.
/// Aborts if the value's scale exceeds the target scale by more than 20,000 digits.
pub fn BigDecimal::truncate(
  self : BigDecimal,
  scale~ : Int32 = 0,
) -> BigDecimal {
  if self.scale <= scale {
    return self
  }
  let diff = self.scale.to_int64() - scale.to_int64()
  { value: self.value / big_decimal_power_of_ten(diff), scale, }
}

///|
/// Round towards positive infinity at the given scale (default `0`; negative scales round
/// tens, hundreds, ...).
pub fn BigDecimal::ceil(self : BigDecimal, scale~ : Int32 = 0) -> BigDecimal {
  let truncated = self.truncate(scale~)
  if self.value > 0N && big_decimal_compare(truncated, self) < 0 {
    return truncated.sum({ value: 1N, scale, })
  }
  truncated
}

///|
/// Round towards negative infinity at the given scale (default `0`; negative scales round
/// tens, hundreds, ...).
pub fn BigDecimal::floor(self : BigDecimal, scale~ : Int32 = 0) -> BigDecimal {
  let truncated = self.truncate(scale~)
  if self.value < 0N && big_decimal_compare(truncated, self) > 0 {
    return truncated.sum({ value: -1N, scale, })
  }
  truncated
}

///|
/// Digit at the position of `scale` (sign follows the value).
fn big_decimal_digit_at(n : BigDecimal, scale : Int32) -> BigInt {
  if n.scale < scale {
    return 0N
  }
  let diff = n.scale.to_int64() - scale.to_int64()
  n.value / big_decimal_power_of_ten(diff) % 10N
}

///|
/// Return the decimal digit at the given `scale` position within `self`
/// (with sign matching `self.value`, or `0N` when `self.scale < scale`).
pub fn BigDecimal::digit_at(self : BigDecimal, scale : Int32) -> BigInt {
  big_decimal_digit_at(self, scale)
}

///|
/// Round at the given scale (default `0`) with the given rounding mode (default
/// `HalfFromZero`); values whose scale is already at most `scale` are returned unchanged.
pub fn BigDecimal::round(
  self : BigDecimal,
  scale~ : Int32 = 0,
  mode~ : BigDecimalRoundingMode = HalfFromZero,
) -> BigDecimal {
  if self.scale <= scale {
    return self
  }
  let plus_half = self.sum({ value: 5N, scale: scale + 1, })
  let minus_half = self.sum({ value: -5N, scale: scale + 1, })
  match mode {
    Ceil => self.ceil(scale~)
    Floor => self.floor(scale~)
    ToZero => self.truncate(scale~)
    FromZero =>
      if self.value > 0N {
        self.ceil(scale~)
      } else {
        self.floor(scale~)
      }
    HalfCeil => plus_half.floor(scale~)
    HalfFloor => minus_half.ceil(scale~)
    HalfToZero =>
      if self.value < 0N {
        plus_half.floor(scale~)
      } else {
        minus_half.ceil(scale~)
      }
    HalfFromZero =>
      if self.value < 0N {
        minus_half.ceil(scale~)
      } else {
        plus_half.floor(scale~)
      }
    HalfEven | HalfOdd => {
      let half_ceil = plus_half.floor(scale~)
      let half_floor = minus_half.ceil(scale~)
      if half_ceil == half_floor {
        return half_ceil
      }
      let even = big_decimal_digit_at(half_ceil, scale) % 2N == 0N
      if even == (mode is HalfEven) {
        half_ceil
      } else {
        half_floor
      }
    }
  }
}

///|
/// Return `true` when `self` and `other` are numerically equal (same as `==`).
pub fn BigDecimal::equals(self : BigDecimal, other : BigDecimal) -> Bool {
  self == other
}

///|
/// Return `true` when `self` is strictly less than `other` (same as `<`).
pub fn BigDecimal::is_less_than(self : BigDecimal, other : BigDecimal) -> Bool {
  self.compare(other) < 0
}

///|
/// Return `true` when `self` is less than or equal to `other` (same as `<=`).
pub fn BigDecimal::is_less_than_or_equal_to(
  self : BigDecimal,
  other : BigDecimal,
) -> Bool {
  self.compare(other) <= 0
}

///|
/// Return `true` when `self` is strictly greater than `other` (same as `>`).
pub fn BigDecimal::is_greater_than(
  self : BigDecimal,
  other : BigDecimal,
) -> Bool {
  self.compare(other) > 0
}

///|
/// Return `true` when `self` is greater than or equal to `other` (same as `>=`).
pub fn BigDecimal::is_greater_than_or_equal_to(
  self : BigDecimal,
  other : BigDecimal,
) -> Bool {
  self.compare(other) >= 0
}
