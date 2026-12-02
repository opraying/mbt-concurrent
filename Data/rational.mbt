/// - **Overlay**: builder-values — Exact `Rational` numbers (reduced `BigInt` numerator / positive denominator) with Effect-v4 parsing, arithmetic, powers, exact roots, and rounded `BigDecimal` / `Double` conversions.

///|
/// Errors raised by checked `Rational` operations.
#derive(Eq, @debug.Debug)
pub(all) suberror RationalError {
  /// `make` was called with a zero denominator.
  ZeroDenominator
  /// Division by zero (`divide` by zero, or zero raised to a negative power).
  DivisionByZero
  /// `nth_root` was called with a degree below `1`.
  InvalidDegree(Int32)
  /// The value has no rational root of the given degree.
  NoRationalRoot(Int32)
}

///|
pub impl Show for RationalError with fn output(self, logger) {
  match self {
    ZeroDenominator =>
      logger.write_string("RationalError: Denominator must be non-zero")
    DivisionByZero => logger.write_string("RationalError: Division by zero")
    InvalidDegree(degree) =>
      logger.write_string(
        "RationalError: Degree must be a positive integer, got \{degree}",
      )
    NoRationalRoot(degree) =>
      logger.write_string(
        "RationalError: Cannot take a rational root of degree \{degree}",
      )
  }
}

///|
pub extend RationalError with Show::{output, to_string}

///|
/// Exact rational number kept in canonical form: numerator and denominator share no
/// common factor, the denominator is positive, and zero is `0/1`. Two rationals are
/// equal exactly when their fields are equal.
#derive(Eq, Hash, @debug.Debug)
pub struct Rational {
  /// Numerator (carries the sign).
  numerator : BigInt
  /// Denominator (always positive).
  denominator : BigInt
}

///|
fn rational_gcd(a : BigInt, b : BigInt) -> BigInt {
  let mut x = a
  let mut y = b
  while y != 0N {
    let t = y
    y = x % y
    x = t
  }
  if x < 0N {
    -x
  } else {
    x
  }
}

///|
/// `denominator` must be non-zero.
fn rational_reduce(numerator : BigInt, denominator : BigInt) -> Rational {
  let (n, d) = if denominator < 0N {
    (-numerator, -denominator)
  } else {
    (numerator, denominator)
  }
  let divisor = rational_gcd(n, d)
  { numerator: n / divisor, denominator: d / divisor, }
}

///|
/// Both pairs must already be coprime with positive denominators (Knuth, TAOCP vol. 2, 4.5.1).
fn rational_sum_coprime(
  n1 : BigInt,
  d1 : BigInt,
  n2 : BigInt,
  d2 : BigInt,
) -> Rational {
  let g = rational_gcd(d1, d2)
  if g == 1N {
    return { numerator: n1 * d2 + n2 * d1, denominator: d1 * d2, }
  }
  let t = n1 * (d2 / g) + n2 * (d1 / g)
  let e = rational_gcd(t, g)
  { numerator: t / e, denominator: d1 / g * (d2 / e), }
}

///|
/// Both pairs must already be coprime with positive denominators (Knuth, TAOCP vol. 2, 4.5.1).
fn rational_multiply_coprime(
  n1 : BigInt,
  d1 : BigInt,
  n2 : BigInt,
  d2 : BigInt,
) -> Rational {
  let g1 = rational_gcd(n1, d2)
  let g2 = rational_gcd(n2, d1)
  { numerator: n1 / g1 * (n2 / g2), denominator: d1 / g2 * (d2 / g1), }
}

///|
/// Create a `Rational` reduced to lowest terms with a positive denominator
/// (`make(6N, -4N)` is `-3/2`), raising `RationalError::ZeroDenominator` for a zero denominator.
#alias(new)
pub fn Rational::make(
  numerator : BigInt,
  denominator : BigInt,
) -> Rational raise RationalError {
  if denominator == 0N {
    raise ZeroDenominator
  }
  rational_reduce(numerator, denominator)
}

///|
/// Create a `Rational` reduced to lowest terms, returning `None` for a zero denominator (Effect's `make`).
pub fn Rational::make_option(
  numerator : BigInt,
  denominator : BigInt,
) -> Rational? {
  if denominator == 0N {
    None
  } else {
    Some(rational_reduce(numerator, denominator))
  }
}

///|
/// The rational `0/1`.
pub fn Rational::zero() -> Rational {
  { numerator: 0N, denominator: 1N, }
}

///|
/// The rational `1/1`.
pub fn Rational::one() -> Rational {
  { numerator: 1N, denominator: 1N, }
}

///|
/// Create an integer `Rational` (`n/1`) from a `BigInt`.
pub fn Rational::from_big_int(n : BigInt) -> Rational {
  { numerator: n, denominator: 1N, }
}

///|
/// Create an integer `Rational` (`n/1`) from an `Int`.
pub fn Rational::from_int(n : Int32) -> Rational {
  { numerator: BigInt::from_int(n), denominator: 1N, }
}

///|
/// Create an integer `Rational` (`n/1`) from an `Int64`.
pub fn Rational::from_int64(n : Int64) -> Rational {
  { numerator: BigInt::from_int64(n), denominator: 1N, }
}

///|
/// Convert a `BigDecimal` to the exact `Rational` it denotes (`-12.50` is `-25/2`).
pub fn Rational::from_big_decimal(n : BigDecimal) -> Rational {
  let normalized = n.normalize()
  if normalized.scale >= 0 {
    rational_reduce(
      normalized.value,
      10N.pow(BigInt::from_int(normalized.scale)),
    )
  } else {
    {
      numerator: normalized.value * 10N.pow(BigInt::from_int(-normalized.scale)),
      denominator: 1N,
    }
  }
}

///|
/// Create a `Rational` holding the exact binary value of a finite `Double`; `None` for NaN
/// and infinities. Note `0.1` is `3602879701896397/36028797018963968`, not one tenth:
/// go through `BigDecimal::from_string` + `from_big_decimal` for the decimal reading.
#alias(from_number)
pub fn Rational::from_double(n : Double) -> Rational? {
  let bits = n.reinterpret_as_uint64()
  let exponent_bits = ((bits >> 52) & 0x7FFUL).to_int()
  let mantissa_bits = bits & 0xFFFFFFFFFFFFFUL
  if exponent_bits == 0x7FF {
    return None
  }
  if exponent_bits == 0 && mantissa_bits == 0UL {
    return Some(Rational::zero())
  }
  let (mantissa, exponent) = if exponent_bits == 0 {
    (mantissa_bits, -1074)
  } else {
    (mantissa_bits | 0x10000000000000UL, exponent_bits - 1075)
  }
  let magnitude = BigInt::from_uint64(mantissa)
  let signed = if bits >> 63 == 1UL { -magnitude } else { magnitude }
  if exponent >= 0 {
    Some({ numerator: signed << exponent, denominator: 1N, })
  } else {
    Some(rational_reduce(signed, 1N << -exponent))
  }
}

///|
/// Parse `chars[start:end)` as `[+-]digits`.
fn rational_parse_int(
  chars : ArrayView[Char],
  start : Int32,
  end : Int32,
) -> BigInt? {
  let mut pos = start
  let mut negative = false
  if pos < end && (chars[pos] == '+' || chars[pos] == '-') {
    negative = chars[pos] == '-'
    pos += 1
  }
  if pos >= end {
    return None
  }
  for i in pos..<end {
    guard chars[i] >= '0' && chars[i] <= '9' else { return None }
  }
  let magnitude = big_decimal_parse_digits(chars, pos, end)
  Some(if negative { -magnitude } else { magnitude })
}

///|
/// Parse `[+-]digits` or `[+-]digits/[+-]digits` (`"-4/-6"` is `2/3`). Whitespace, decimal
/// points, exponents, the empty string and a zero denominator give `None`. Inverse of `format`.
#alias(parse)
pub fn Rational::from_string(input : StringView) -> Rational? {
  let chars : Array[Char] = []
  for c in input {
    chars.push(c)
  }
  let len = chars.length()
  let mut slash = len
  for i in 0..<len {
    if chars[i] == '/' {
      slash = i
      break
    }
  }
  guard rational_parse_int(chars, 0, slash) is Some(numerator) else {
    return None
  }
  if slash == len {
    return Some({ numerator, denominator: 1N, })
  }
  guard rational_parse_int(chars, slash + 1, len) is Some(denominator) else {
    return None
  }
  Rational::make_option(numerator, denominator)
}

///|
/// Add two rationals exactly.
pub fn Rational::sum(self : Rational, that : Rational) -> Rational {
  rational_sum_coprime(
    self.numerator,
    self.denominator,
    that.numerator,
    that.denominator,
  )
}

///|
/// Sum a sequence of rationals (zero for an empty sequence).
pub fn Rational::sum_all(collection : ArrayView[Rational]) -> Rational {
  let mut out = Rational::zero()
  for n in collection {
    out = out.sum(n)
  }
  out
}

///|
/// Subtract `that` from `self` exactly.
pub fn Rational::subtract(self : Rational, that : Rational) -> Rational {
  rational_sum_coprime(
    self.numerator,
    self.denominator,
    -that.numerator,
    that.denominator,
  )
}

///|
/// Multiply two rationals exactly.
pub fn Rational::multiply(self : Rational, that : Rational) -> Rational {
  rational_multiply_coprime(
    self.numerator,
    self.denominator,
    that.numerator,
    that.denominator,
  )
}

///|
/// Multiply a sequence of rationals (one for an empty sequence).
pub fn Rational::multiply_all(collection : ArrayView[Rational]) -> Rational {
  let mut out = Rational::one()
  for n in collection {
    if n.numerator == 0N {
      return Rational::zero()
    }
    out = out.multiply(n)
  }
  out
}

///|
/// Divide `self` by `that` exactly, raising `RationalError::DivisionByZero` when `that` is zero.
pub fn Rational::divide(
  self : Rational,
  that : Rational,
) -> Rational raise RationalError {
  match self.divide_option(that) {
    Some(result) => result
    None => raise DivisionByZero
  }
}

///|
/// Divide `self` by `that` exactly, returning `None` when `that` is zero (Effect's `divide`).
pub fn Rational::divide_option(self : Rational, that : Rational) -> Rational? {
  if that.numerator == 0N {
    None
  } else if that.numerator < 0N {
    Some(
      rational_multiply_coprime(
        self.numerator,
        self.denominator,
        -that.denominator,
        -that.numerator,
      ),
    )
  } else {
    Some(
      rational_multiply_coprime(
        self.numerator,
        self.denominator,
        that.denominator,
        that.numerator,
      ),
    )
  }
}

///|
/// Raise to an integer power. A negative exponent inverts the fraction first; anything to
/// the power zero is one (including zero). Raises `RationalError::DivisionByZero` for zero
/// raised to a negative exponent.
pub fn Rational::pow(
  self : Rational,
  exponent : Int32,
) -> Rational raise RationalError {
  match self.pow_option(exponent) {
    Some(result) => result
    None => raise DivisionByZero
  }
}

///|
/// Raise to an integer power, returning `None` for zero raised to a negative exponent (Effect's `pow`).
pub fn Rational::pow_option(self : Rational, exponent : Int32) -> Rational? {
  if exponent == 0 {
    return Some(Rational::one())
  }
  if exponent > 0 {
    let e = BigInt::from_int(exponent)
    return Some({
      numerator: self.numerator.pow(e),
      denominator: self.denominator.pow(e),
    })
  }
  if self.numerator == 0N {
    return None
  }
  // Powers of coprime integers stay coprime, so only the sign needs fixing.
  let e = -BigInt::from_int(exponent)
  let numerator = self.numerator.pow(e)
  let denominator = self.denominator.pow(e)
  if numerator < 0N {
    Some({ numerator: -denominator, denominator: -numerator, })
  } else {
    Some({ numerator: denominator, denominator: numerator, })
  }
}

///|
/// Floor of the `degree`-th root of a non-negative integer (integer Newton iteration
/// started from a power of two at or above the root).
fn rational_root_floor(n : BigInt, degree : Int32) -> BigInt {
  if n < 2N || degree == 1 {
    return n
  }
  let bits = n.bit_length()
  // n < 2^bits <= 2^degree
  if degree >= bits {
    return 1N
  }
  let k = BigInt::from_int(degree)
  let k1 = k - 1N
  let mut x = 1N << ((bits + degree - 1) / degree)
  while true {
    let y = (k1 * x + n / x.pow(k1)) / k
    if y >= x {
      break
    }
    x = y
  }
  x
}

///|
/// Exact integer root: `Some(r)` only when `r^degree == n`. `degree` must be at least 1.
fn rational_exact_root(n : BigInt, degree : Int32) -> BigInt? {
  let root = if n >= 0N {
    rational_root_floor(n, degree)
  } else if degree % 2 == 0 {
    return None
  } else {
    -rational_root_floor(-n, degree)
  }
  // A root of magnitude at most one is exact only when it equals n.
  let exact = if root >= -1N && root <= 1N {
    root == n
  } else {
    root.pow(BigInt::from_int(degree)) == n
  }
  if exact {
    Some(root)
  } else {
    None
  }
}

///|
/// Exact n-th root. Raises `RationalError::InvalidDegree` when `degree < 1` and
/// `RationalError::NoRationalRoot` when the root is irrational or the degree is even
/// and the value negative. Odd degrees take roots of negative rationals.
pub fn Rational::nth_root(
  self : Rational,
  degree : Int32,
) -> Rational raise RationalError {
  if degree < 1 {
    raise InvalidDegree(degree)
  }
  match self.nth_root_option(degree) {
    Some(result) => result
    None => raise NoRationalRoot(degree)
  }
}

///|
/// Exact n-th root, or `None` when the root is not rational (Effect's `nthRoot`); a degree
/// below `1` also gives `None`.
pub fn Rational::nth_root_option(self : Rational, degree : Int32) -> Rational? {
  if degree < 1 {
    return None
  }
  guard rational_exact_root(self.numerator, degree) is Some(numerator) else {
    return None
  }
  // Roots of coprime integers stay coprime, and the denominator stays positive.
  guard rational_exact_root(self.denominator, degree) is Some(denominator) else {
    return None
  }
  Some({ numerator, denominator, })
}

///|
/// Negation.
pub fn Rational::negate(self : Rational) -> Rational {
  { numerator: -self.numerator, denominator: self.denominator, }
}

///|
/// Absolute value.
pub fn Rational::abs(self : Rational) -> Rational {
  if self.numerator < 0N {
    self.negate()
  } else {
    self
  }
}

///|
/// Sign of the rational: `-1`, `0` or `1`.
pub fn Rational::sign(self : Rational) -> Int32 {
  big_decimal_sign_of(self.numerator)
}

///|
pub impl Compare for Rational with fn compare(self, other) {
  // Denominators are positive, so cross-multiplying preserves the ordering.
  big_decimal_cmp(
    self.numerator * other.denominator,
    other.numerator * self.denominator,
  )
}

///|
pub impl Show for Rational with fn output(self, logger) {
  logger.write_string(self.format())
}

///|
pub extend Rational with Show::{output, to_string}

///|
pub extend Rational with Compare::{compare}

///|
pub extend Rational with ToJson::{to_json}

///|
pub impl ToJson for Rational with fn to_json(self) {
  {
    "_id": "Rational",
    "numerator": Json::string(self.numerator.to_string()),
    "denominator": Json::string(self.denominator.to_string()),
  }
}

///|
pub impl Add for Rational with fn add(self, other) {
  self.sum(other)
}

///|
pub impl Sub for Rational with fn sub(self, other) {
  self.subtract(other)
}

///|
pub impl Mul for Rational with fn mul(self, other) {
  self.multiply(other)
}

///|
pub impl Neg for Rational with fn neg(self) {
  self.negate()
}

///|
/// Return the smaller of two rationals.
pub fn Rational::min(self : Rational, that : Rational) -> Rational {
  if self <= that {
    self
  } else {
    that
  }
}

///|
/// Return the larger of two rationals.
pub fn Rational::max(self : Rational, that : Rational) -> Rational {
  if self >= that {
    self
  } else {
    that
  }
}

///|
/// Restrict `self` to the inclusive range `[minimum, maximum]`.
pub fn Rational::clamp(
  self : Rational,
  minimum~ : Rational,
  maximum~ : Rational,
) -> Rational {
  self.max(minimum).min(maximum)
}

///|
/// Return `true` when `minimum <= self <= maximum` (both bounds inclusive).
pub fn Rational::between(
  self : Rational,
  minimum~ : Rational,
  maximum~ : Rational,
) -> Bool {
  self >= minimum && self <= maximum
}

///|
/// Return `true` when the rational is zero.
pub fn Rational::is_zero(self : Rational) -> Bool {
  self.numerator == 0N
}

///|
/// Return `true` when the rational is strictly negative.
pub fn Rational::is_negative(self : Rational) -> Bool {
  self.numerator < 0N
}

///|
/// Return `true` when the rational is strictly positive.
pub fn Rational::is_positive(self : Rational) -> Bool {
  self.numerator > 0N
}

///|
/// Return `true` when the rational is an integer (denominator `1`).
pub fn Rational::is_integer(self : Rational) -> Bool {
  self.denominator == 1N
}

///|
/// Format as `numerator/denominator` in lowest terms (integers render as `3/1`, zero as `0/1`).
pub fn Rational::format(self : Rational) -> String {
  "\{self.numerator}/\{self.denominator}"
}

///|
/// Exact `2^exponent` as a `Double` for `exponent >= -1074`; infinity above `1023`.
fn rational_pow2_double(exponent : Int32) -> Double {
  let mut out = 1.0
  if exponent >= 0 {
    let steps = if exponent > 1100 { 1100 } else { exponent }
    for _ in 0..<steps {
      out = out * 2.0
    }
  } else {
    for _ in 0..<-exponent {
      out = out * 0.5
    }
  }
  out
}

///|
/// Convert to the nearest `Double` (ties to even). The ratio is rounded as a whole, so
/// huge numerators and denominators still give a finite result when the quotient is
/// finite; very large magnitudes become infinity. Every finite double round-trips
/// through `from_double`.
#alias(to_number)
pub fn Rational::to_double(self : Rational) -> Double {
  if self.numerator == 0N {
    return 0.0
  }
  let negative = self.numerator < 0N
  let mut numerator = if negative { -self.numerator } else { self.numerator }
  let mut denominator = self.denominator
  // Shift so the integer quotient carries more bits than a double mantissa.
  let shift = 64 + denominator.bit_length() - numerator.bit_length()
  if shift > 0 {
    numerator = numerator << shift
  } else if shift < 0 {
    denominator = denominator << -shift
  }
  let mut quotient = numerator / denominator
  if quotient * denominator != numerator {
    // A sticky bit keeps a truncated remainder from being mistaken for a tie.
    quotient = quotient | 1N
  }
  // Round once at the destination precision: 53 bits for normal results, or
  // units of the smallest subnormal otherwise.
  let natural = quotient.bit_length() - shift - 53
  let exponent = if natural > -1074 { natural } else { -1074 }
  let drop = exponent + shift
  let mut rounded = quotient >> drop
  let remainder = quotient & ((1N << drop) - 1N)
  let half = 1N << (drop - 1)
  if remainder > half || (remainder == half && (rounded & 1N) == 1N) {
    rounded = rounded + 1N
  }
  // rounded <= 2^53 and exponent >= -1074, so the conversion and the
  // power-of-two scaling are exact; overflow gives infinity.
  let magnitude = if exponent > 1023 {
    // 2^exponent itself overflows; rounded >= 1 so the product is infinite.
    rational_pow2_double(1100)
  } else if exponent < -1022 {
    // Split the scaling so a subnormal power of two never multiplies inexactly.
    rounded.to_uint64().to_double() *
    rational_pow2_double(exponent + 60) *
    rational_pow2_double(-60)
  } else {
    rounded.to_uint64().to_double() * rational_pow2_double(exponent)
  }
  if negative {
    -magnitude
  } else {
    magnitude
  }
}

///|
/// `remainder` carries the sign of the value; returns the unit to add to the truncated quotient.
fn rational_rounding_adjustment(
  quotient : BigInt,
  remainder : BigInt,
  denominator : BigInt,
  mode : BigDecimalRoundingMode,
) -> BigInt {
  if remainder == 0N {
    return 0N
  }
  let negative = remainder < 0N
  let away_from_zero = if negative { -1N } else { 1N }
  match mode {
    ToZero => return 0N
    FromZero => return away_from_zero
    Ceil => return if negative { 0N } else { 1N }
    Floor => return if negative { -1N } else { 0N }
    _ => ()
  }
  let twice_remainder = (if negative { -remainder } else { remainder }) * 2N
  if twice_remainder < denominator {
    return 0N
  }
  if twice_remainder > denominator {
    return away_from_zero
  }
  let even = quotient % 2N == 0N
  match mode {
    HalfCeil => if negative { 0N } else { 1N }
    HalfFloor => if negative { -1N } else { 0N }
    HalfToZero => 0N
    HalfEven => if even { 0N } else { away_from_zero }
    HalfOdd => if even { away_from_zero } else { 0N }
    _ => away_from_zero
  }
}

///|
/// Convert to a `BigDecimal` rounded at `scale` decimal places (negative scales round to
/// tens, hundreds, ...) using `mode` (default `HalfFromZero`, matching `BigDecimal::round`).
/// The result always has exactly the requested scale.
pub fn Rational::to_big_decimal(
  self : Rational,
  scale~ : Int32,
  mode~ : BigDecimalRoundingMode = HalfFromZero,
) -> BigDecimal {
  let mut numerator = self.numerator
  let mut denominator = self.denominator
  if scale >= 0 {
    numerator = numerator * 10N.pow(BigInt::from_int(scale))
  } else {
    denominator = denominator * 10N.pow(-BigInt::from_int(scale))
  }
  let quotient = numerator / denominator
  let remainder = numerator - quotient * denominator
  BigDecimal::make(
    quotient +
    rational_rounding_adjustment(quotient, remainder, denominator, mode),
    scale,
  )
}

///|
/// Return `true` when `self` and `other` represent the same rational number (same as `==`).
pub fn Rational::equals(self : Rational, other : Rational) -> Bool {
  self == other
}

///|
/// Return `true` when `self` is strictly less than `other` (same as `<`).
pub fn Rational::is_less_than(self : Rational, other : Rational) -> Bool {
  self.compare(other) < 0
}

///|
/// Return `true` when `self` is less than or equal to `other` (same as `<=`).
pub fn Rational::is_less_than_or_equal_to(
  self : Rational,
  other : Rational,
) -> Bool {
  self.compare(other) <= 0
}

///|
/// Return `true` when `self` is strictly greater than `other` (same as `>`).
pub fn Rational::is_greater_than(self : Rational, other : Rational) -> Bool {
  self.compare(other) > 0
}

///|
/// Return `true` when `self` is greater than or equal to `other` (same as `>=`).
pub fn Rational::is_greater_than_or_equal_to(
  self : Rational,
  other : Rational,
) -> Bool {
  self.compare(other) >= 0
}
