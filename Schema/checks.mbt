/// - **Overlay**: builder-values — `Check[A]` constructors: `make_filter`, groups and the built-in `is_*` checks.

///|
fn[A] meta_check(
  predicate : (A) -> Bool,
  expected : String,
  metas : Array[CheckMeta],
) -> Check[A] {
  {
    run: (a, actual) => {
      if predicate(a) {
        []
      } else {
        let actual = actual()
        [Filter(actual~, expected~, issue=InvalidValue(actual~, message=""))]
      }
    },
    expected,
    metas,
    aborts: false,
  }
}

///|
/// Build a check from a predicate (Effect `makeFilter`). `expected` describes valid values and is
/// used in the default message `Expected <expected>, got <input>`; `message` replaces that message;
/// `abort` stops the remaining checks of the schema when this one fails.
pub fn[A] make_filter(
  predicate : (A) -> Bool,
  expected~ : String = "<filter>",
  message? : String,
  abort~ : Bool = false,
) -> Check[A] {
  let message = message.unwrap_or("")
  {
    run: (a, actual) => {
      if predicate(a) {
        []
      } else {
        let actual = actual()
        [Filter(actual~, expected~, issue=InvalidValue(actual~, message~))]
      }
    },
    expected,
    metas: [],
    aborts: abort,
  }
}

///|
/// Build a check that reports its own issues, for example `Pointer` issues that blame specific
/// fields in a cross-field rule (Effect `makeFilter` returning issues with a `path`). An empty
/// array means the value is valid.
pub fn[A] make_filter_issues(
  find : (A) -> Array[Issue],
  expected~ : String = "<filter>",
  abort~ : Bool = false,
) -> Check[A] {
  {
    run: (a, actual) => {
      let found = find(a)
      if found.length() == 0 {
        []
      } else {
        let actual = actual()
        found.map(issue => Filter(actual~, expected~, issue~))
      }
    },
    expected,
    metas: [],
    aborts: abort,
  }
}

///|
/// Combine several checks into one that reports each failing member (Effect `makeFilterGroup`).
/// A failing member marked with `abort` stops the members after it.
pub fn[A] make_filter_group(
  checks : ArrayView[Check[A]],
  expected? : String,
) -> Check[A] {
  let checks = checks.to_owned()
  let metas : Array[CheckMeta] = [Group(checks.map(c => c.metas))]
  {
    run: (a, actual) => {
      let out : Array[Issue] = []
      for c in checks {
        let found = (c.run)(a, actual)
        out.append(found)
        if found.length() > 0 && c.aborts {
          break
        }
      }
      out
    },
    expected: match expected {
      Some(e) => e
      None => checks.map(c => c.expected).join(" & ")
    },
    metas,
    aborts: false,
  }
}

///|
/// Mark this check as aborting: when it fails, later checks of the same schema are skipped.
pub fn[A] Check::abort(self : Check[A]) -> Check[A] {
  { ..self, aborts: true, }
}

///|
/// Replace the description of valid values and/or the whole failure message of this check.
pub fn[A] Check::annotate(
  self : Check[A],
  expected? : String,
  message? : String,
) -> Check[A] {
  let expected = expected.unwrap_or(self.expected)
  let message = message.unwrap_or("")
  {
    ..self,
    expected,
    run: (a, actual) => {
      if (self.run)(a, actual).length() == 0 {
        []
      } else {
        let actual = actual()
        [Filter(actual~, expected~, issue=InvalidValue(actual~, message~))]
      }
    },
  }
}

///|
/// The description of valid values used in this check's default message.
pub fn[A] Check::expected(self : Check[A]) -> String {
  self.expected
}

///|
/// Run this check on a value: `None` when it passes, otherwise the issue it reports.
pub fn[A] Check::run(self : Check[A], value : A) -> Issue? {
  let found = (self.run)(value, () => None)
  match found.length() {
    0 => None
    1 => Some(found[0])
    _ => Some(Composite(expected=self.expected, actual=None, issues=found))
  }
}

// ---------------------------------------------------------------- length

///|
/// Types that have a length: strings (UTF-16 code units, as in JavaScript), arrays, bytes and maps.
pub(open) trait HasLength {
  fn length(Self) -> Int32
}

///|
pub impl HasLength for String with fn length(self) {
  self.length()
}

///|
pub impl[T] HasLength for Array[T] with fn length(self) {
  self.length()
}

///|
pub impl HasLength for Bytes with fn length(self) {
  self.length()
}

///|
pub impl[K, V] HasLength for Map[K, V] with fn length(self) {
  self.length()
}

///|
/// Require a length of at least `min_length` (Effect `isMinLength`; also `isMinSize` and
/// `isMinProperties`, since maps have a length here).
#alias(is_min_size)
#alias(is_min_properties)
pub fn[A : HasLength] is_min_length(min_length : Int32) -> Check[A] {
  meta_check(
    a => HasLength::length(a) >= min_length,
    "a value with a length of at least \{min_length}",
    [MinLength(min_length)],
  )
}

///|
/// Require a length of at most `max_length` (Effect `isMaxLength` / `isMaxSize` /
/// `isMaxProperties`).
#alias(is_max_size)
#alias(is_max_properties)
pub fn[A : HasLength] is_max_length(max_length : Int32) -> Check[A] {
  meta_check(
    a => HasLength::length(a) <= max_length,
    "a value with a length of at most \{max_length}",
    [MaxLength(max_length)],
  )
}

///|
/// Require a length between `minimum` and `maximum`, both inclusive (Effect `isBetweenLength` /
/// `isBetweenSize` / `isBetweenProperties`).
#alias(is_between_size)
#alias(is_between_properties)
pub fn[A : HasLength] is_between_length(
  minimum : Int32,
  maximum : Int32,
) -> Check[A] {
  meta_check(
    a => {
      let n = HasLength::length(a)
      n >= minimum && n <= maximum
    },
    if minimum == maximum {
      "a value with a length of \{minimum}"
    } else {
      "a value with a length between \{minimum} and \{maximum}"
    },
    [MinLength(minimum), MaxLength(maximum)],
  )
}

///|
/// Require at least one element or character (Effect `isNonEmpty`).
pub fn[A : HasLength] is_non_empty() -> Check[A] {
  meta_check(
    a => HasLength::length(a) >= 1,
    "a value with a length of at least 1",
    [MinLength(1)],
  )
}

///|
fn code_points(s : String) -> Int32 {
  let mut n = 0
  for _ in s {
    n += 1
  }
  n
}

///|
/// Require at least `min` Unicode code points (Effect `isMinCodePoints`).
pub fn is_min_code_points(min : Int32) -> Check[String] {
  meta_check(
    s => code_points(s) >= min,
    "a string with at least \{min} code points",
    [MinCodePoints(min)],
  )
}

///|
/// Require at most `max` Unicode code points (Effect `isMaxCodePoints`).
pub fn is_max_code_points(max : Int32) -> Check[String] {
  meta_check(
    s => code_points(s) <= max,
    "a string with at most \{max} code points",
    [MaxCodePoints(max)],
  )
}

///|
/// Require between `minimum` and `maximum` Unicode code points (Effect `isBetweenCodePoints`).
pub fn is_between_code_points(
  minimum : Int32,
  maximum : Int32,
) -> Check[String] {
  meta_check(
    s => {
      let n = code_points(s)
      n >= minimum && n <= maximum
    },
    if minimum == maximum {
      "a string with exactly \{minimum} code points"
    } else {
      "a string with between \{minimum} and \{maximum} code points"
    },
    [MinCodePoints(minimum), MaxCodePoints(maximum)],
  )
}

///|
/// Require all elements to be pairwise different (Effect `isUnique`).
pub fn[A : Eq] is_unique() -> Check[Array[A]] {
  meta_check(
    xs => {
      for i in 0..<xs.length() {
        for j in 0..<i {
          if xs[i] == xs[j] {
            return false
          }
        }
      }
      true
    },
    "an array with unique items",
    [Unique],
  )
}

// ---------------------------------------------------------------- strings

///|
fn is_space(c : Char) -> Bool {
  c == ' ' ||
  c == '\t' ||
  c == '\n' ||
  c == '\r' ||
  c == '\u000B' ||
  c == '\u000C' ||
  c == '\u00A0' ||
  c == '\uFEFF' ||
  c == '\u2028' ||
  c == '\u2029'
}

///|
fn trim_string(s : String) -> String {
  let chars = s.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && is_space(chars[start]) {
    start += 1
  }
  while end > start && is_space(chars[end - 1]) {
    end -= 1
  }
  if start == 0 && end == chars.length() {
    s
  } else {
    String::from_array(chars[start:end])
  }
}

///|
fn map_first(s : String, f : (Char) -> Char) -> String {
  let chars = s.to_array()
  if chars.length() == 0 {
    return s
  }
  chars[0] = f(chars[0])
  String::from_array(chars)
}

///|
fn upper_char(c : Char) -> Char {
  if c >= 'a' && c <= 'z' {
    (c.to_int() - 32).unsafe_to_char()
  } else {
    c
  }
}

///|
fn lower_char(c : Char) -> Char {
  if c >= 'A' && c <= 'Z' {
    (c.to_int() + 32).unsafe_to_char()
  } else {
    c
  }
}

///|
fn upper_string(s : String) -> String {
  String::from_array(s.to_array().map(upper_char))
}

///|
fn lower_string(s : String) -> String {
  String::from_array(s.to_array().map(lower_char))
}

///|
/// Require no leading or trailing whitespace (Effect `isTrimmed`).
pub fn is_trimmed() -> Check[String] {
  meta_check(
    s => trim_string(s) == s,
    "a string with no leading or trailing whitespace",
    [Trimmed],
  )
}

///|
/// Require the string to start with `prefix` (Effect `isStartingWith`).
pub fn is_starting_with(prefix : String) -> Check[String] {
  meta_check(
    s => s.has_prefix(prefix),
    "a string starting with \{Json::string(prefix).stringify()}",
    [StartsWith(prefix)],
  )
}

///|
/// Require the string to end with `suffix` (Effect `isEndingWith`).
pub fn is_ending_with(suffix : String) -> Check[String] {
  meta_check(
    s => s.has_suffix(suffix),
    "a string ending with \{Json::string(suffix).stringify()}",
    [EndsWith(suffix)],
  )
}

///|
/// Require the string to contain `part` (Effect `isIncluding`).
pub fn is_including(part : String) -> Check[String] {
  meta_check(
    s => s.contains(part),
    "a string including \{Json::string(part).stringify()}",
    [Includes(part)],
  )
}

///|
/// Require no ASCII lowercase letters (Effect `isUppercased`; case mapping here is ASCII-only).
pub fn is_uppercased() -> Check[String] {
  meta_check(
    s => upper_string(s) == s,
    "a string with all characters in uppercase",
    [Uppercased],
  )
}

///|
/// Require no ASCII uppercase letters (Effect `isLowercased`; case mapping here is ASCII-only).
pub fn is_lowercased() -> Check[String] {
  meta_check(
    s => lower_string(s) == s,
    "a string with all characters in lowercase",
    [Lowercased],
  )
}

///|
/// Require the first character not to be an ASCII lowercase letter (Effect `isCapitalized`).
pub fn is_capitalized() -> Check[String] {
  meta_check(
    s => map_first(s, upper_char) == s,
    "a string with the first character in uppercase",
    [Capitalized],
  )
}

///|
/// Require the first character not to be an ASCII uppercase letter (Effect `isUncapitalized`).
pub fn is_uncapitalized() -> Check[String] {
  meta_check(
    s => map_first(s, lower_char) == s,
    "a string with the first character in lowercase",
    [Uncapitalized],
  )
}

///|
/// Require only ASCII characters (Effect `isAscii`).
pub fn is_ascii() -> Check[String] {
  meta_check(
    s => {
      for c in s {
        if c.to_int() > 127 {
          return false
        }
      }
      true
    },
    "an ASCII string",
    [Ascii],
  )
}

///|
fn is_hex_char(c : Char) -> Bool {
  (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

///|
fn has_guid_shape(chars : Array[Char]) -> Bool {
  if chars.length() != 36 {
    return false
  }
  for i, c in chars {
    if i == 8 || i == 13 || i == 18 || i == 23 {
      if c != '-' {
        return false
      }
    } else if !is_hex_char(c) {
      return false
    }
  }
  true
}

///|
fn check_uuid(s : String, version : Int32?) -> Bool {
  let chars = s.to_array()
  if !has_guid_shape(chars) {
    return false
  }
  let lower = lower_string(s)
  if version is None &&
    (
      lower == "00000000-0000-0000-0000-000000000000" ||
      lower == "ffffffff-ffff-ffff-ffff-ffffffffffff"
    ) {
    return true
  }
  let v = chars[14].to_int() - '0'.to_int()
  let version_ok = match version {
    Some(n) => v == n
    None => v >= 1 && v <= 8
  }
  let variant = lower_char(chars[19])
  version_ok &&
  (variant == '8' || variant == '9' || variant == 'a' || variant == 'b')
}

///|
/// Require an RFC 9562 UUID, optionally of one `version` (1 to 8); without a version the nil and
/// max UUIDs are accepted too (Effect `isUUID`).
pub fn is_uuid(version? : Int32) -> Check[String] {
  meta_check(
    s => check_uuid(s, version),
    match version {
      Some(v) => "a UUID v\{v}"
      None => "a UUID"
    },
    [
      // The pattern Effect exports (and checks) for isUUID.
      Pattern(
        match version {
          Some(v) =>
            "^([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-\{v}[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12})$"
          None =>
            "^([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}|00000000-0000-0000-0000-000000000000|[fF]{8}-[fF]{4}-[fF]{4}-[fF]{4}-[fF]{12})$"
        },
      ),
      Format(
        match version {
          Some(v) => "uuid:\{v}"
          None => "uuid"
        },
      ),
    ],
  )
}

///|
/// Require the `8-4-4-4-12` hexadecimal GUID shape without version or variant rules
/// (Effect `isGUID`).
pub fn is_guid() -> Check[String] {
  meta_check(s => has_guid_shape(s.to_array()), "a GUID", [Format("guid")])
}

///|
let crockford : String = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

///|
/// Require a 26-character Crockford base32 ULID (Effect `isULID`).
pub fn is_ulid() -> Check[String] {
  meta_check(
    s => {
      let chars = s.to_array()
      if chars.length() != 26 || chars[0] > '7' {
        return false
      }
      for c in chars {
        if !crockford.contains_char(upper_char(c)) {
          return false
        }
      }
      true
    },
    "a ULID",
    [Format("ulid")],
  )
}

///|
fn check_base64(s : String, url : Bool) -> Bool {
  let chars = s.to_array()
  let mut n = chars.length()
  let mut padding = 0
  while n > 0 && chars[n - 1] == '=' && padding < 2 {
    n -= 1
    padding += 1
  }
  for i in 0..<n {
    let c = chars[i]
    let alnum = (c >= '0' && c <= '9') ||
      (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z')
    let extra = if url { c == '-' || c == '_' } else { c == '+' || c == '/' }
    if !(alnum || extra) {
      return false
    }
  }
  let rem = n % 4
  if url && padding == 0 {
    rem != 1
  } else {
    match rem {
      0 => padding == 0
      2 => padding == 2
      3 => padding == 1
      _ => false
    }
  }
}

///|
/// Require standard padded base64 text (Effect `isBase64`).
pub fn is_base64() -> Check[String] {
  meta_check(s => check_base64(s, false), "a base64 encoded string", [
    Format("base64"),
  ])
}

///|
/// Require base64url text, padded or not (Effect `isBase64Url`).
pub fn is_base64_url() -> Check[String] {
  meta_check(s => check_base64(s, true), "a base64url encoded string", [
    Format("base64url"),
  ])
}

///|
fn all_digits(chars : ArrayView[Char]) -> Bool {
  for c in chars {
    if c < '0' || c > '9' {
      return false
    }
  }
  true
}

///|
/// Matches `^[+-]?\d*\.?\d+(?:[Ee][+-]?\d+)?$`.
fn is_number_text(s : String) -> Bool {
  let chars = s.to_array()
  let mut i = 0
  let n = chars.length()
  if i < n && (chars[i] == '+' || chars[i] == '-') {
    i += 1
  }
  let mut int_digits = 0
  while i < n && chars[i] >= '0' && chars[i] <= '9' {
    i += 1
    int_digits += 1
  }
  let mut frac_digits = 0
  let mut dot = false
  if i < n && chars[i] == '.' {
    dot = true
    i += 1
    while i < n && chars[i] >= '0' && chars[i] <= '9' {
      i += 1
      frac_digits += 1
    }
  }
  if dot && frac_digits == 0 {
    return false
  }
  if int_digits + frac_digits == 0 {
    return false
  }
  if i < n && (chars[i] == 'e' || chars[i] == 'E') {
    i += 1
    if i < n && (chars[i] == '+' || chars[i] == '-') {
      i += 1
    }
    if i >= n || !all_digits(chars[i:]) {
      return false
    }
    i = n
  }
  i == n
}

///|
fn parse_finite(s : String) -> Double? {
  if !is_number_text(s) {
    return None
  }
  let text = if s.has_prefix("+") {
    s.to_array()[1:] |> String::from_array
  } else {
    s
  }
  let d = @string.parse_double(text) catch { _ => return None }
  if is_finite_double(d) {
    Some(d)
  } else {
    None
  }
}

///|
/// Require text that parses as a finite decimal number (Effect `isStringFinite`).
pub fn is_string_finite() -> Check[String] {
  meta_check(
    s => parse_finite(s) is Some(_),
    "a string representing a finite number",
    [Format("number")],
  )
}

///|
/// Require text made of an optional `-` and decimal digits (Effect `isStringBigInt`).
#alias(is_string_bigint)
pub fn is_string_big_int() -> Check[String] {
  meta_check(is_integer_text, "a string representing a bigint", [
    Format("bigint"),
  ])
}

///|
fn is_symbol_text(s : String) -> Bool {
  s.has_prefix("Symbol(") &&
  s.has_suffix(")") &&
  s.length() >= "Symbol()".length()
}

///|
/// Require the `Symbol(description)` form used by Effect's symbol string
/// encoding (Effect `isStringSymbol`). The check is `^Symbol\(([\s\S]*)\)$`.
pub fn is_string_symbol() -> Check[String] {
  meta_check(is_symbol_text, "a string representing a symbol", [
    Pattern("^Symbol\\(([\\s\\S]*)\\)$"),
  ])
}

///|
fn digits_value(chars : ArrayView[Char]) -> Int32? {
  if chars.length() == 0 || !all_digits(chars) {
    return None
  }
  let mut v = 0
  for c in chars {
    v = v * 10 + (c.to_int() - '0'.to_int())
  }
  Some(v)
}

///|
fn check_date(chars : ArrayView[Char]) -> Bool {
  if chars.length() != 10 || chars[4] != '-' || chars[7] != '-' {
    return false
  }
  guard digits_value(chars[0:4]) is Some(y) else { return false }
  guard digits_value(chars[5:7]) is Some(m) else { return false }
  guard digits_value(chars[8:10]) is Some(d) else { return false }
  if m < 1 || m > 12 || d < 1 {
    return false
  }
  let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
  let days = match m {
    2 => if leap { 29 } else { 28 }
    4 | 6 | 9 | 11 => 30
    _ => 31
  }
  d <= days
}

///|
fn check_time(chars : ArrayView[Char]) -> Bool {
  if chars.length() < 8 || chars[2] != ':' || chars[5] != ':' {
    return false
  }
  guard digits_value(chars[0:2]) is Some(h) else { return false }
  guard digits_value(chars[3:5]) is Some(m) else { return false }
  guard digits_value(chars[6:8]) is Some(s) else { return false }
  if h > 23 || m > 59 || s > 59 {
    return false
  }
  if chars.length() == 8 {
    return true
  }
  chars[8] == '.' && chars.length() > 9 && all_digits(chars[9:])
}

///|
fn check_offset(chars : ArrayView[Char]) -> Bool {
  if chars.length() == 1 {
    return chars[0] == 'Z' || chars[0] == 'z'
  }
  if chars.length() != 6 ||
    (chars[0] != '+' && chars[0] != '-') ||
    chars[3] != ':' {
    return false
  }
  guard digits_value(chars[1:3]) is Some(h) else { return false }
  guard digits_value(chars[4:6]) is Some(m) else { return false }
  h <= 23 && m <= 59
}

///|
fn check_date_time(s : String) -> Bool {
  let chars = s.to_array()
  if chars.length() < 20 || (chars[10] != 'T' && chars[10] != 't') {
    return false
  }
  if !check_date(chars[0:10]) {
    return false
  }
  let mut split = chars.length() - 1
  if chars[split] != 'Z' && chars[split] != 'z' {
    split = chars.length() - 6
    if split < 19 {
      return false
    }
  }
  check_time(chars[11:split]) && check_offset(chars[split:])
}

///|
/// Require an RFC 3339 date-time such as `2024-03-07T12:30:00Z` or
/// `2024-03-07T12:30:00.250+02:00` (JSON Schema `format: date-time`). Calendar ranges are checked.
pub fn is_date_time() -> Check[String] {
  meta_check(check_date_time, "an RFC 3339 date-time string", [
    Format("date-time"),
  ])
}

///|
/// Require a calendar date `YYYY-MM-DD` (JSON Schema `format: date`).
pub fn is_date() -> Check[String] {
  meta_check(s => check_date(s.to_array()), "a date string (YYYY-MM-DD)", [
    Format("date"),
  ])
}

///|
/// Require a time of day `HH:MM:SS` with optional fractional seconds.
pub fn is_time() -> Check[String] {
  meta_check(s => check_time(s.to_array()), "a time string (HH:MM:SS)", [
    Format("partial-time"),
  ])
}

///|
fn check_email(s : String) -> Bool {
  let chars = s.to_array()
  let n = chars.length()
  if n < 3 || n > 254 {
    return false
  }
  let mut at = -1
  for i, c in chars {
    if is_space(c) || c.to_int() < 0x21 || c.to_int() > 0x7e {
      return false
    }
    if c == '@' {
      if at >= 0 {
        return false
      }
      at = i
    }
  }
  if at <= 0 || at >= n - 3 {
    return false
  }
  if chars[0] == '.' ||
    chars[at - 1] == '.' ||
    chars[at + 1] == '.' ||
    chars[n - 1] == '.' {
    return false
  }
  let mut has_dot = false
  let mut prev_dot = false
  for i in (at + 1)..<n {
    let c = chars[i]
    if c == '.' {
      if prev_dot {
        return false
      }
      has_dot = true
      prev_dot = true
    } else {
      let ok = (c >= 'a' && c <= 'z') ||
        (c >= 'A' && c <= 'Z') ||
        (c >= '0' && c <= '9') ||
        c == '-'
      if !ok {
        return false
      }
      prev_dot = false
    }
  }
  has_dot
}

///|
/// Require an email-shaped ASCII address (`local@domain.tld`) and emit JSON Schema `format: "email"`.
pub fn is_email() -> Check[String] {
  meta_check(check_email, "an email address", [Format("email")])
}

///|
/// Require an even-length hexadecimal string (JSON Schema `format: "hex"`).
pub fn is_hex() -> Check[String] {
  meta_check(is_hex_text, "a hexadecimal string", [Format("hex")])
}

///|
fn is_hex_text(s : String) -> Bool {
  let chars = s.to_array()
  if chars.length() % 2 != 0 {
    return false
  }
  for c in chars {
    if !is_hex_char(c) {
      return false
    }
  }
  true
}

// ---------------------------------------------------------------- numbers

///|
fn[A : Show] meta_number(x : A) -> Double? {
  let parsed : Double? = Some(@string.parse_double(x.to_string())) catch {
    _ => None
  }
  match parsed {
    Some(d) if is_finite_double(d) => Some(d)
    _ => None
  }
}

///|
fn[A : Show] bound_meta(
  x : A,
  lower : Bool,
  exclusive : Bool,
) -> Array[CheckMeta] {
  match meta_number(x) {
    Some(d) =>
      if lower {
        [Minimum(d, exclusive)]
      } else {
        [Maximum(d, exclusive)]
      }
    None => []
  }
}

///|
/// Require a value greater than `exclusive_minimum` (Effect `isGreaterThan`, and the `BigInt`
/// variant, since this works for every ordered type).
pub fn[A : Compare + Show] is_greater_than(exclusive_minimum : A) -> Check[A] {
  meta_check(
    a => {
      a == a && exclusive_minimum == exclusive_minimum && a > exclusive_minimum
    },
    "a value greater than \{exclusive_minimum}",
    bound_meta(exclusive_minimum, true, true),
  )
}

///|
/// Require a value greater than or equal to `minimum` (Effect `isGreaterThanOrEqualTo`).
pub fn[A : Compare + Show] is_greater_than_or_equal_to(minimum : A) -> Check[A] {
  meta_check(
    a => a == a && minimum == minimum && a >= minimum,
    "a value greater than or equal to \{minimum}",
    bound_meta(minimum, true, false),
  )
}

///|
/// Require a value less than `exclusive_maximum` (Effect `isLessThan`).
pub fn[A : Compare + Show] is_less_than(exclusive_maximum : A) -> Check[A] {
  meta_check(
    a => {
      a == a && exclusive_maximum == exclusive_maximum && a < exclusive_maximum
    },
    "a value less than \{exclusive_maximum}",
    bound_meta(exclusive_maximum, false, true),
  )
}

///|
/// Require a value less than or equal to `maximum` (Effect `isLessThanOrEqualTo`).
pub fn[A : Compare + Show] is_less_than_or_equal_to(maximum : A) -> Check[A] {
  meta_check(
    a => a == a && maximum == maximum && a <= maximum,
    "a value less than or equal to \{maximum}",
    bound_meta(maximum, false, false),
  )
}

///|
/// Require a value between `minimum` and `maximum`; each bound is inclusive unless its
/// `exclusive_*` flag is set (Effect `isBetween`).
pub fn[A : Compare + Show] is_between(
  minimum~ : A,
  maximum~ : A,
  exclusive_minimum~ : Bool = false,
  exclusive_maximum~ : Bool = false,
) -> Check[A] {
  let lo = if exclusive_minimum { " (excluded)" } else { "" }
  let hi = if exclusive_maximum { " (excluded)" } else { "" }
  meta_check(
    a => {
      a == a &&
      minimum == minimum &&
      maximum == maximum &&
      (if exclusive_minimum { a > minimum } else { a >= minimum }) &&
      (if exclusive_maximum { a < maximum } else { a <= maximum })
    },
    "a value between \{minimum}\{lo} and \{maximum}\{hi}",
    [
      ..bound_meta(minimum, true, exclusive_minimum),
      ..bound_meta(maximum, false, exclusive_maximum),
    ],
  )
}

///|
/// Require a value greater than the type's zero (`Default::default()`).
pub fn[A : Compare + Show + Default] is_positive() -> Check[A] {
  let zero : A = Default::default()
  meta_check(
    a => a == a && a > zero,
    "a positive value",
    bound_meta(zero, true, true),
  )
}

///|
/// Require a value greater than or equal to the type's zero.
pub fn[A : Compare + Show + Default] is_non_negative() -> Check[A] {
  let zero : A = Default::default()
  meta_check(
    a => a == a && a >= zero,
    "a non-negative value",
    bound_meta(zero, true, false),
  )
}

///|
/// Require a value less than the type's zero.
pub fn[A : Compare + Show + Default] is_negative() -> Check[A] {
  let zero : A = Default::default()
  meta_check(
    a => a == a && a < zero,
    "a negative value",
    bound_meta(zero, false, true),
  )
}

///|
/// Require a value less than or equal to the type's zero.
pub fn[A : Compare + Show + Default] is_non_positive() -> Check[A] {
  let zero : A = Default::default()
  meta_check(
    a => a == a && a <= zero,
    "a non-positive value",
    bound_meta(zero, false, false),
  )
}

///|
/// Require `remainder(value, divisor) == zero` for a caller-supplied remainder
/// (Effect `makeIsMultipleOf`).
pub fn[A : Eq + Show] make_is_multiple_of(
  divisor : A,
  remainder~ : (A, A) -> A,
  zero~ : A,
) -> Check[A] {
  meta_check(
    a => remainder(a, divisor) == zero,
    "a value that is a multiple of \{divisor}",
    match meta_number(divisor) {
      Some(d) => [MultipleOf(d)]
      None => []
    },
  )
}

///|
/// Require an integer multiple of `divisor` (Effect `isMultipleOf`) for types with `%`.
pub fn[A : Mod + Eq + Show + Default] is_multiple_of(divisor : A) -> Check[A] {
  make_is_multiple_of(
    divisor,
    remainder=(a, b) => a % b,
    zero=Default::default(),
  )
}

///|
/// Require a safe integer: no fractional part and at most 2^53 - 1 in magnitude, so
/// every value is exact (Effect `isInt`, `Number.isSafeInteger`).
pub fn is_int() -> Check[Double] {
  meta_check(
    d => is_finite_double(d) && d == d.floor() && d.abs() <= 9007199254740991.0,
    "an integer",
    // Effect's isInt exports the safe-integer bounds.
    [
      Integral,
      Minimum(-9007199254740991.0, false),
      Maximum(9007199254740991.0, false),
    ],
  )
}

///|
/// Require a `Double` that is neither `NaN` nor infinite (Effect `isFinite`).
pub fn is_finite() -> Check[Double] {
  meta_check(is_finite_double, "a finite number", [Finite])
}

///|
/// Require a `Double` holding a signed 32-bit integer (Effect `isInt32`): the group of
/// `is_int` and the range check, each reporting its own issue.
pub fn is_int32() -> Check[Double] {
  make_filter_group(
    [is_int(), is_between(minimum=-2147483648.0, maximum=2147483647.0)],
    expected="a 32-bit integer",
  )
}

///|
/// Require a `Double` holding an unsigned 32-bit integer (Effect `isUint32`): the group
/// of `is_int` and the range check, each reporting its own issue.
pub fn is_uint32() -> Check[Double] {
  make_filter_group(
    [is_int(), is_between(minimum=0.0, maximum=4294967295.0)],
    expected="a 32-bit unsigned integer",
  )
}

// ---------------------------------------------------------------- DateTime & BigDecimal bounds

///|
/// Require a `@Data.DateTime` strictly greater than `exclusive_minimum`
/// (Effect `Schema.isGreaterThanDate`).
pub fn is_greater_than_date(
  exclusive_minimum : @Data.DateTime,
) -> Check[@Data.DateTime] {
  meta_check(
    d => d > exclusive_minimum,
    "a value greater than \{exclusive_minimum.format_iso()}",
    [],
  )
}

///|
/// Require a `@Data.DateTime` greater than or equal to `minimum`
/// (Effect `Schema.isGreaterThanOrEqualToDate`).
pub fn is_greater_than_or_equal_to_date(
  minimum : @Data.DateTime,
) -> Check[@Data.DateTime] {
  meta_check(
    d => d >= minimum,
    "a value greater than or equal to \{minimum.format_iso()}",
    [],
  )
}

///|
/// Require a `@Data.DateTime` strictly less than `exclusive_maximum`
/// (Effect `Schema.isLessThanDate`).
pub fn is_less_than_date(
  exclusive_maximum : @Data.DateTime,
) -> Check[@Data.DateTime] {
  meta_check(
    d => d < exclusive_maximum,
    "a value less than \{exclusive_maximum.format_iso()}",
    [],
  )
}

///|
/// Require a `@Data.DateTime` less than or equal to `maximum`
/// (Effect `Schema.isLessThanOrEqualToDate`).
pub fn is_less_than_or_equal_to_date(
  maximum : @Data.DateTime,
) -> Check[@Data.DateTime] {
  meta_check(
    d => d <= maximum,
    "a value less than or equal to \{maximum.format_iso()}",
    [],
  )
}

///|
/// Require a `@Data.DateTime` within `[minimum, maximum]`; each bound is inclusive
/// unless its `exclusive_*` flag is set (Effect `Schema.isBetweenDate`).
pub fn is_between_date(
  minimum~ : @Data.DateTime,
  maximum~ : @Data.DateTime,
  exclusive_minimum~ : Bool = false,
  exclusive_maximum~ : Bool = false,
) -> Check[@Data.DateTime] {
  let lo = if exclusive_minimum { " (excluded)" } else { "" }
  let hi = if exclusive_maximum { " (excluded)" } else { "" }
  meta_check(
    d => {
      (if exclusive_minimum { d > minimum } else { d >= minimum }) &&
      (if exclusive_maximum { d < maximum } else { d <= maximum })
    },
    "a value between \{minimum.format_iso()}\{lo} and \{maximum.format_iso()}\{hi}",
    [],
  )
}

///|
/// Require a `@Data.BigDecimal` strictly greater than `exclusive_minimum`
/// (Effect `Schema.isGreaterThanBigDecimal`).
pub fn is_greater_than_big_decimal(
  exclusive_minimum : @Data.BigDecimal,
) -> Check[@Data.BigDecimal] {
  meta_check(
    bd => bd > exclusive_minimum,
    "a value greater than \{exclusive_minimum.format()}",
    [],
  )
}

///|
/// Require a `@Data.BigDecimal` greater than or equal to `minimum`
/// (Effect `Schema.isGreaterThanOrEqualToBigDecimal`).
pub fn is_greater_than_or_equal_to_big_decimal(
  minimum : @Data.BigDecimal,
) -> Check[@Data.BigDecimal] {
  meta_check(
    bd => bd >= minimum,
    "a value greater than or equal to \{minimum.format()}",
    [],
  )
}

///|
/// Require a `@Data.BigDecimal` strictly less than `exclusive_maximum`
/// (Effect `Schema.isLessThanBigDecimal`).
pub fn is_less_than_big_decimal(
  exclusive_maximum : @Data.BigDecimal,
) -> Check[@Data.BigDecimal] {
  meta_check(
    bd => bd < exclusive_maximum,
    "a value less than \{exclusive_maximum.format()}",
    [],
  )
}

///|
/// Require a `@Data.BigDecimal` less than or equal to `maximum`
/// (Effect `Schema.isLessThanOrEqualToBigDecimal`).
pub fn is_less_than_or_equal_to_big_decimal(
  maximum : @Data.BigDecimal,
) -> Check[@Data.BigDecimal] {
  meta_check(
    bd => bd <= maximum,
    "a value less than or equal to \{maximum.format()}",
    [],
  )
}

///|
/// Require a `@Data.BigDecimal` within `[minimum, maximum]`; each bound is inclusive
/// unless its `exclusive_*` flag is set (Effect `Schema.isBetweenBigDecimal`).
pub fn is_between_big_decimal(
  minimum~ : @Data.BigDecimal,
  maximum~ : @Data.BigDecimal,
  exclusive_minimum~ : Bool = false,
  exclusive_maximum~ : Bool = false,
) -> Check[@Data.BigDecimal] {
  let lo = if exclusive_minimum { " (excluded)" } else { "" }
  let hi = if exclusive_maximum { " (excluded)" } else { "" }
  meta_check(
    bd => {
      (if exclusive_minimum { bd > minimum } else { bd >= minimum }) &&
      (if exclusive_maximum { bd < maximum } else { bd <= maximum })
    },
    "a value between \{minimum.format()}\{lo} and \{maximum.format()}\{hi}",
    [],
  )
}

// ---------------------------------------------------------------- BigInt & generic order bounds

///|
/// Require a `@bigint.BigInt` strictly greater than `exclusive_minimum`
/// (Effect `Schema.isGreaterThanBigInt`).
pub fn is_greater_than_big_int(
  exclusive_minimum : @bigint.BigInt,
) -> Check[@bigint.BigInt] {
  meta_check(
    n => n > exclusive_minimum,
    "a value greater than \{exclusive_minimum}",
    [],
  )
}

///|
/// Require a `@bigint.BigInt` greater than or equal to `minimum`
/// (Effect `Schema.isGreaterThanOrEqualToBigInt`).
pub fn is_greater_than_or_equal_to_big_int(
  minimum : @bigint.BigInt,
) -> Check[@bigint.BigInt] {
  meta_check(n => n >= minimum, "a value greater than or equal to \{minimum}", [])
}

///|
/// Require a `@bigint.BigInt` strictly less than `exclusive_maximum`
/// (Effect `Schema.isLessThanBigInt`).
pub fn is_less_than_big_int(
  exclusive_maximum : @bigint.BigInt,
) -> Check[@bigint.BigInt] {
  meta_check(
    n => n < exclusive_maximum,
    "a value less than \{exclusive_maximum}",
    [],
  )
}

///|
/// Require a `@bigint.BigInt` less than or equal to `maximum`
/// (Effect `Schema.isLessThanOrEqualToBigInt`).
pub fn is_less_than_or_equal_to_big_int(
  maximum : @bigint.BigInt,
) -> Check[@bigint.BigInt] {
  meta_check(n => n <= maximum, "a value less than or equal to \{maximum}", [])
}

///|
/// Require a `@bigint.BigInt` within `[minimum, maximum]`; each bound is inclusive
/// unless its `exclusive_*` flag is set (Effect `Schema.isBetweenBigInt`).
pub fn is_between_big_int(
  minimum~ : @bigint.BigInt,
  maximum~ : @bigint.BigInt,
  exclusive_minimum~ : Bool = false,
  exclusive_maximum~ : Bool = false,
) -> Check[@bigint.BigInt] {
  let lo = if exclusive_minimum { " (excluded)" } else { "" }
  let hi = if exclusive_maximum { " (excluded)" } else { "" }
  meta_check(
    n => {
      (if exclusive_minimum { n > minimum } else { n >= minimum }) &&
      (if exclusive_maximum { n < maximum } else { n <= maximum })
    },
    "a value between \{minimum}\{lo} and \{maximum}\{hi}",
    [],
  )
}

///|
/// Construct a strict lower-bound check `value > exclusive_minimum`, optionally using a
/// custom `@Data.Order[A]` and formatter (Effect `Schema.makeIsGreaterThan`).
pub fn[A : Compare + Show] make_is_greater_than(
  exclusive_minimum : A,
  order? : @Data.Order[A],
  format? : (A) -> String,
) -> Check[A] {
  let ord = order.unwrap_or(@Data.Order::from_compare())
  let label = match format {
    Some(f) => f(exclusive_minimum)
    None => Show::to_string(exclusive_minimum)
  }
  meta_check(
    a => {
      a == a &&
      exclusive_minimum == exclusive_minimum &&
      ord.is_greater_than(a, exclusive_minimum)
    },
    "a value greater than \{label}",
    bound_meta(exclusive_minimum, true, true),
  )
}

///|
/// Construct an inclusive lower-bound check `value >= minimum`, optionally using a
/// custom `@Data.Order[A]` and formatter (Effect `Schema.makeIsGreaterThanOrEqualTo`).
pub fn[A : Compare + Show] make_is_greater_than_or_equal_to(
  minimum : A,
  order? : @Data.Order[A],
  format? : (A) -> String,
) -> Check[A] {
  let ord = order.unwrap_or(@Data.Order::from_compare())
  let label = match format {
    Some(f) => f(minimum)
    None => Show::to_string(minimum)
  }
  meta_check(
    a => {
      a == a &&
      minimum == minimum &&
      ord.is_greater_than_or_equal_to(a, minimum)
    },
    "a value greater than or equal to \{label}",
    bound_meta(minimum, true, false),
  )
}

///|
/// Construct a strict upper-bound check `value < exclusive_maximum`, optionally using a
/// custom `@Data.Order[A]` and formatter (Effect `Schema.makeIsLessThan`).
pub fn[A : Compare + Show] make_is_less_than(
  exclusive_maximum : A,
  order? : @Data.Order[A],
  format? : (A) -> String,
) -> Check[A] {
  let ord = order.unwrap_or(@Data.Order::from_compare())
  let label = match format {
    Some(f) => f(exclusive_maximum)
    None => Show::to_string(exclusive_maximum)
  }
  meta_check(
    a => {
      a == a &&
      exclusive_maximum == exclusive_maximum &&
      ord.is_less_than(a, exclusive_maximum)
    },
    "a value less than \{label}",
    bound_meta(exclusive_maximum, false, true),
  )
}

///|
/// Construct an inclusive upper-bound check `value <= maximum`, optionally using a
/// custom `@Data.Order[A]` and formatter (Effect `Schema.makeIsLessThanOrEqualTo`).
pub fn[A : Compare + Show] make_is_less_than_or_equal_to(
  maximum : A,
  order? : @Data.Order[A],
  format? : (A) -> String,
) -> Check[A] {
  let ord = order.unwrap_or(@Data.Order::from_compare())
  let label = match format {
    Some(f) => f(maximum)
    None => Show::to_string(maximum)
  }
  meta_check(
    a => {
      a == a && maximum == maximum && ord.is_less_than_or_equal_to(a, maximum)
    },
    "a value less than or equal to \{label}",
    bound_meta(maximum, false, false),
  )
}

///|
/// Construct a range check between `minimum` and `maximum` with optional exclusivity,
/// custom `@Data.Order[A]`, and formatter (Effect `Schema.makeIsBetween`).
pub fn[A : Compare + Show] make_is_between(
  minimum~ : A,
  maximum~ : A,
  exclusive_minimum~ : Bool = false,
  exclusive_maximum~ : Bool = false,
  order? : @Data.Order[A],
  format? : (A) -> String,
) -> Check[A] {
  let ord = order.unwrap_or(@Data.Order::from_compare())
  let lo_label = match format {
    Some(f) => f(minimum)
    None => Show::to_string(minimum)
  }
  let hi_label = match format {
    Some(f) => f(maximum)
    None => Show::to_string(maximum)
  }
  let lo = if exclusive_minimum { " (excluded)" } else { "" }
  let hi = if exclusive_maximum { " (excluded)" } else { "" }
  meta_check(
    a => {
      a == a &&
      minimum == minimum &&
      maximum == maximum &&
      (if exclusive_minimum {
        ord.is_greater_than(a, minimum)
      } else {
        ord.is_greater_than_or_equal_to(a, minimum)
      }) &&
      (if exclusive_maximum {
        ord.is_less_than(a, maximum)
      } else {
        ord.is_less_than_or_equal_to(a, maximum)
      })
    },
    "a value between \{lo_label}\{lo} and \{hi_label}\{hi}",
    [
      ..bound_meta(minimum, true, exclusive_minimum),
      ..bound_meta(maximum, false, exclusive_maximum),
    ],
  )
}
