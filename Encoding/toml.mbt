/// - **Overlay**: builder-values — TOML v1.0 document parser returning `@json.Json`.

///|
/// Namespace for TOML v1.0 document parsing.
pub(all) struct Toml {}

///|
priv struct TomlParser {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  mut depth : Int32
  max_depth : Int32
}

///|
/// Table created implicitly as a super-table of a `[header]`.
const TOML_IMPLICIT : Int32 = 1

///|
/// Table defined explicitly by a `[header]` (or an array-of-tables element).
const TOML_EXPLICIT : Int32 = 2

///|
/// Table created and defined by a dotted key.
const TOML_DOTTED : Int32 = 3

///|
/// Value written inline (`key = value`): inline tables and static arrays are immutable.
const TOML_FROZEN : Int32 = 4

///|
/// Array created by `[[header]]`.
const TOML_ARRAY_OF_TABLES : Int32 = 5

///|
/// Stable identifier for the table or value at `parent`.`seg`, used to track how
/// each table was defined (TOML 1.0 forbids redefining or extending some of them).
fn toml_child_id(parent : String, seg : String) -> String {
  "\{parent}.\{seg.length()}:\{seg}"
}

///|
fn TomlParser::new(input : StringView, max_depth : Int32) -> TomlParser {
  let chars = input.to_array()
  let start = if !chars.is_empty() && chars[0] == '\u{feff}' { 1 } else { 0 }
  { chars, len: chars.length(), pos: start, depth: 0, max_depth, }
}

///|
fn TomlParser::err(self : TomlParser, msg : String) -> EncodingError {
  EncodingError::decode(module_name="Toml", msg, offset=self.pos)
}

///|
fn is_toml_bare_key_char(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '_' ||
  ch == '-'
}

///|
fn TomlParser::skip_inline_ws(self : TomlParser) -> Unit {
  while self.pos < self.len &&
        (self.chars[self.pos] == ' ' || self.chars[self.pos] == '\t') {
    self.pos += 1
  }
}

///|
fn TomlParser::skip_comment(self : TomlParser) -> Unit {
  if self.pos < self.len && self.chars[self.pos] == '#' {
    while self.pos < self.len &&
          self.chars[self.pos] != '\n' &&
          self.chars[self.pos] != '\r' {
      self.pos += 1
    }
  }
}

///|
fn TomlParser::skip_doc_ws(self : TomlParser) -> Unit {
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' {
      self.pos += 1
    } else if ch == '#' {
      self.skip_comment()
    } else {
      break
    }
  }
}

///|
fn TomlParser::finish_statement(self : TomlParser) -> Unit raise EncodingError {
  self.skip_inline_ws()
  self.skip_comment()
  if self.pos >= self.len {
    return
  }
  if self.chars[self.pos] == '\r' {
    self.pos += 1
    if self.pos < self.len && self.chars[self.pos] == '\n' {
      self.pos += 1
    }
  } else if self.chars[self.pos] == '\n' {
    self.pos += 1
  } else {
    raise self.err("Expected end of line after TOML statement")
  }
}

///|
fn TomlParser::read_hex(
  self : TomlParser,
  count : Int32,
) -> Char raise EncodingError {
  let mut code = 0
  for _ in 0..<count {
    if self.pos >= self.len {
      raise self.err("Truncated unicode escape in TOML string")
    }
    match hex_digit_val(self.chars[self.pos]) {
      Some(d) => {
        code = (code << 4) | d
        self.pos += 1
      }
      None => raise self.err("Invalid hex digit in TOML unicode escape")
    }
  }
  match Int32::to_char(code) {
    Some(c) => c
    None => raise self.err("Invalid unicode scalar value in TOML escape")
  }
}

///|
/// TOML strings may not contain raw control characters other than tab (and
/// newlines in multi-line strings).
fn toml_is_forbidden_control(ch : Char, multiline : Bool) -> Bool {
  let code = ch.to_int()
  if ch == '\t' || (multiline && (ch == '\n' || ch == '\r')) {
    return false
  }
  code < 0x20 || code == 0x7F
}

///|
fn TomlParser::parse_basic_string(
  self : TomlParser,
  allow_multiline : Bool,
) -> String raise EncodingError {
  let is_multi = allow_multiline &&
    self.pos + 2 < self.len &&
    self.chars[self.pos] == '"' &&
    self.chars[self.pos + 1] == '"' &&
    self.chars[self.pos + 2] == '"'
  if is_multi {
    self.pos += 3
    // Trim immediate newline after opening """.
    if self.pos < self.len && self.chars[self.pos] == '\r' {
      self.pos += 1
      if self.pos < self.len && self.chars[self.pos] == '\n' {
        self.pos += 1
      }
    } else if self.pos < self.len && self.chars[self.pos] == '\n' {
      self.pos += 1
    }
  } else {
    self.pos += 1
  }
  let buf = StringBuilder()
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    if is_multi &&
      ch == '"' &&
      self.pos + 2 < self.len &&
      self.chars[self.pos + 1] == '"' &&
      self.chars[self.pos + 2] == '"' {
      self.pos += 3
      // Up to 2 extra quotes are allowed as content before closing """.
      let mut extra = 0
      while self.pos < self.len && self.chars[self.pos] == '"' && extra < 2 {
        buf.write_char('"')
        self.pos += 1
        extra += 1
      }
      return buf.to_string()
    }
    if !is_multi && ch == '"' {
      self.pos += 1
      return buf.to_string()
    }
    if !is_multi && (ch == '\n' || ch == '\r') {
      raise self.err("Unescaped newline in basic TOML string")
    }
    if ch == '\\' {
      self.pos += 1
      if self.pos >= self.len {
        raise self.err("Unterminated escape in TOML string")
      }
      let esc = self.chars[self.pos]
      self.pos += 1
      match esc {
        'b' => buf.write_char('\u{08}')
        't' => buf.write_char('\t')
        'n' => buf.write_char('\n')
        'f' => buf.write_char('\u{0C}')
        'r' => buf.write_char('\r')
        '"' => buf.write_char('"')
        '\\' => buf.write_char('\\')
        'u' => buf.write_char(self.read_hex(4))
        'U' => buf.write_char(self.read_hex(8))
        ' ' | '\t' | '\r' | '\n' if is_multi => {
          // A line-ending backslash must be followed (after optional spaces
          // and tabs) by a newline; it then trims all whitespace and newlines.
          let mut j = self.pos - 1
          while j < self.len && (self.chars[j] == ' ' || self.chars[j] == '\t') {
            j += 1
          }
          if j >= self.len || (self.chars[j] != '\n' && self.chars[j] != '\r') {
            raise self.err(
              "Invalid escape: '\\' followed by whitespace must end the line",
            )
          }
          while self.pos < self.len &&
                (
                  self.chars[self.pos] == ' ' ||
                  self.chars[self.pos] == '\t' ||
                  self.chars[self.pos] == '\r' ||
                  self.chars[self.pos] == '\n'
                ) {
            self.pos += 1
          }
        }
        _ => raise self.err("Invalid escape sequence '\\\{esc}' in TOML string")
      }
    } else {
      if toml_is_forbidden_control(ch, is_multi) {
        raise self.err("Control characters must be escaped in TOML strings")
      }
      buf.write_char(ch)
      self.pos += 1
    }
  }
  raise self.err("Unterminated basic TOML string")
}

///|
fn TomlParser::parse_literal_string(
  self : TomlParser,
  allow_multiline : Bool,
) -> String raise EncodingError {
  let is_multi = allow_multiline &&
    self.pos + 2 < self.len &&
    self.chars[self.pos] == '\'' &&
    self.chars[self.pos + 1] == '\'' &&
    self.chars[self.pos + 2] == '\''
  if is_multi {
    self.pos += 3
    if self.pos < self.len && self.chars[self.pos] == '\r' {
      self.pos += 1
      if self.pos < self.len && self.chars[self.pos] == '\n' {
        self.pos += 1
      }
    } else if self.pos < self.len && self.chars[self.pos] == '\n' {
      self.pos += 1
    }
  } else {
    self.pos += 1
  }
  let buf = StringBuilder()
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    if is_multi &&
      ch == '\'' &&
      self.pos + 2 < self.len &&
      self.chars[self.pos + 1] == '\'' &&
      self.chars[self.pos + 2] == '\'' {
      self.pos += 3
      let mut extra = 0
      while self.pos < self.len && self.chars[self.pos] == '\'' && extra < 2 {
        buf.write_char('\'')
        self.pos += 1
        extra += 1
      }
      return buf.to_string()
    }
    if !is_multi && ch == '\'' {
      self.pos += 1
      return buf.to_string()
    }
    if !is_multi && (ch == '\n' || ch == '\r') {
      raise self.err("Unescaped newline in literal TOML string")
    }
    if toml_is_forbidden_control(ch, is_multi) {
      raise self.err(
        "Control characters are not allowed in TOML literal strings",
      )
    }
    buf.write_char(ch)
    self.pos += 1
  }
  raise self.err("Unterminated literal TOML string")
}

///|
fn TomlParser::parse_single_key(
  self : TomlParser,
) -> String raise EncodingError {
  self.skip_inline_ws()
  if self.pos >= self.len {
    raise self.err("Expected TOML key")
  }
  let ch = self.chars[self.pos]
  if ch == '"' {
    self.parse_basic_string(false)
  } else if ch == '\'' {
    self.parse_literal_string(false)
  } else if is_toml_bare_key_char(ch) {
    let buf = StringBuilder()
    while self.pos < self.len && is_toml_bare_key_char(self.chars[self.pos]) {
      buf.write_char(self.chars[self.pos])
      self.pos += 1
    }
    buf.to_string()
  } else {
    raise self.err("Invalid TOML key character '\{ch}'")
  }
}

///|
fn TomlParser::parse_key_path(
  self : TomlParser,
) -> Array[String] raise EncodingError {
  let path : Array[String] = [self.parse_single_key()]
  while true {
    self.skip_inline_ws()
    if self.pos < self.len && self.chars[self.pos] == '.' {
      self.pos += 1
      if path.length() >= self.max_depth {
        raise self.err(
          "Maximum TOML key nesting depth of \{self.max_depth} exceeded",
        )
      }
      path.push(self.parse_single_key())
    } else {
      break
    }
  }
  path
}

///|
fn toml_looks_like_datetime(token : String) -> Bool {
  let cs = token.to_array()
  let n = cs.length()
  // YYYY-MM-DD...
  if n >= 10 && cs[0] >= '0' && cs[0] <= '9' && cs[4] == '-' && cs[7] == '-' {
    return true
  }
  // HH:MM:SS...
  if n >= 8 && cs[0] >= '0' && cs[0] <= '9' && cs[2] == ':' && cs[5] == ':' {
    return true
  }
  false
}

///|
fn toml_digits(cs : Array[Char], start : Int32, count : Int32) -> Int32? {
  if start + count > cs.length() {
    return None
  }
  let mut v = 0
  for i in start..<(start + count) {
    let c = cs[i]
    if c < '0' || c > '9' {
      return None
    }
    v = v * 10 + (c.to_int() - '0'.to_int())
  }
  Some(v)
}

///|
/// Validate \`HH:MM:SS[.frac]\` starting at \`start\`; returns the index after it.
fn toml_partial_time(cs : Array[Char], start : Int32) -> Int32? {
  guard toml_digits(cs, start, 2) is Some(h) && h <= 23 else { return None }
  guard start + 2 < cs.length() && cs[start + 2] == ':' else { return None }
  guard toml_digits(cs, start + 3, 2) is Some(m) && m <= 59 else { return None }
  guard start + 5 < cs.length() && cs[start + 5] == ':' else { return None }
  guard toml_digits(cs, start + 6, 2) is Some(s) && s <= 60 else { return None }
  let mut i = start + 8
  if i < cs.length() && cs[i] == '.' {
    i += 1
    let frac_start = i
    while i < cs.length() && cs[i] >= '0' && cs[i] <= '9' {
      i += 1
    }
    if i == frac_start {
      return None
    }
  }
  Some(i)
}

///|
/// Validate a TOML 1.0 offset date-time, local date-time, local date, or local
/// time literal (RFC 3339 with TOML's relaxations).
fn toml_valid_datetime(token : String) -> Bool {
  let cs = token.to_array()
  let n = cs.length()
  if n >= 3 && cs[2] == ':' {
    return toml_partial_time(cs, 0) is Some(end) && end == n
  }
  guard toml_digits(cs, 0, 4) is Some(year) &&
    n >= 10 &&
    cs[4] == '-' &&
    cs[7] == '-' &&
    toml_digits(cs, 5, 2) is Some(month) &&
    toml_digits(cs, 8, 2) is Some(day) else {
    return false
  }
  if month < 1 || month > 12 || day < 1 {
    return false
  }
  let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
  let max_day = match month {
    2 => if leap { 29 } else { 28 }
    4 | 6 | 9 | 11 => 30
    _ => 31
  }
  if day > max_day {
    return false
  }
  if n == 10 {
    return true
  }
  let sep = cs[10]
  if sep != 'T' && sep != 't' && sep != ' ' {
    return false
  }
  guard toml_partial_time(cs, 11) is Some(i) else { return false }
  if i == n {
    return true
  }
  if cs[i] == 'Z' || cs[i] == 'z' {
    return i + 1 == n
  }
  if cs[i] == '+' || cs[i] == '-' {
    return i + 6 == n &&
      toml_digits(cs, i + 1, 2) is Some(oh) &&
      oh <= 23 &&
      cs[i + 3] == ':' &&
      toml_digits(cs, i + 4, 2) is Some(om) &&
      om <= 59
  }
  false
}

///|
/// Scan \`DIGIT *( DIGIT / "_" DIGIT )\` from \`start\`; returns the end index.
fn toml_scan_digits(cs : Array[Char], start : Int32) -> Int32? {
  let mut i = start
  guard i < cs.length() && cs[i] >= '0' && cs[i] <= '9' else { return None }
  i += 1
  while i < cs.length() {
    if cs[i] >= '0' && cs[i] <= '9' {
      i += 1
    } else if cs[i] == '_' {
      guard i + 1 < cs.length() && cs[i + 1] >= '0' && cs[i + 1] <= '9' else {
        return None
      }
      i += 1
    } else {
      break
    }
  }
  Some(i)
}

///|
/// Validate a TOML 1.0 decimal integer or float literal. Returns
/// \`Some(is_integer)\` when \`token\` is well-formed.
fn toml_valid_decimal(token : String) -> Bool? {
  let cs = token.to_array()
  let n = cs.length()
  let mut i = 0
  if i < n && (cs[i] == '+' || cs[i] == '-') {
    i += 1
  }
  let int_start = i
  guard toml_scan_digits(cs, i) is Some(end) else { return None }
  // No leading zeros (a lone 0 is fine).
  if cs[int_start] == '0' && end - int_start > 1 {
    return None
  }
  i = end
  let mut is_int = true
  if i < n && cs[i] == '.' {
    guard toml_scan_digits(cs, i + 1) is Some(frac_end) else { return None }
    i = frac_end
    is_int = false
  }
  if i < n && (cs[i] == 'e' || cs[i] == 'E') {
    i += 1
    if i < n && (cs[i] == '+' || cs[i] == '-') {
      i += 1
    }
    guard toml_scan_digits(cs, i) is Some(exp_end) else { return None }
    i = exp_end
    is_int = false
  }
  if i != n {
    return None
  }
  Some(is_int)
}

///|
fn toml_parse_radix_int(
  digits : String,
  base : Int32,
) -> Result[Double, String] {
  if digits.is_empty() {
    return Err("Empty integer literal")
  }
  let mut acc = 0.0
  let mut count = 0
  let mut prev_underscore = true
  for ch in digits {
    if ch == '_' {
      // Underscores must sit between two digits.
      if prev_underscore {
        return Err("Invalid underscore placement in base-\{base} integer")
      }
      prev_underscore = true
      continue
    }
    prev_underscore = false
    let val = match hex_digit_val(ch) {
      Some(d) => d
      None => return Err("Invalid digit '\{ch}' in base-\{base} integer")
    }
    if val >= base {
      return Err("Digit '\{ch}' out of range for base \{base}")
    }
    acc = acc * base.to_double() + val.to_double()
    count += 1
  }
  if count == 0 {
    return Err("No digits in integer literal")
  }
  if prev_underscore {
    return Err("Invalid underscore placement in base-\{base} integer")
  }
  Ok(acc)
}

///|
/// Parse a TOML integer body (digits and `_` separators, sign already
/// removed) in `base` exactly, failing outside the signed 64-bit range that
/// TOML 1.0 requires implementations to support.
fn toml_parse_i64(
  digits : String,
  base : Int32,
  negative : Bool,
) -> Result[Int64, String] {
  if digits.is_empty() {
    return Err("Empty integer literal")
  }
  // Accumulate towards the sign so Int64::min_value parses too.
  let limit = if negative {
    -9223372036854775807L - 1L
  } else {
    -9223372036854775807L
  }
  let base64 = base.to_int64()
  let mut acc = 0L
  let mut count = 0
  let mut prev_underscore = true
  for ch in digits {
    if ch == '_' {
      if prev_underscore {
        return Err("Invalid underscore placement in base-\{base} integer")
      }
      prev_underscore = true
      continue
    }
    prev_underscore = false
    let val = match hex_digit_val(ch) {
      Some(d) => d
      None => return Err("Invalid digit '\{ch}' in base-\{base} integer")
    }
    if val >= base {
      return Err("Digit '\{ch}' out of range for base \{base}")
    }
    let d = val.to_int64()
    if acc < (limit + d) / base64 {
      return Err("Integer out of range")
    }
    acc = acc * base64 - d
    count += 1
  }
  if count == 0 {
    return Err("No digits in integer literal")
  }
  if prev_underscore {
    return Err("Invalid underscore placement in base-\{base} integer")
  }
  Ok(if negative { acc } else { -acc })
}

///|
/// A TOML integer as a JSON number; beyond 2^53 the exact decimal text is
/// kept as the number's `repr`.
fn toml_int_json(n : Int64) -> @json.Json {
  if n >= 9007199254740992L || n <= -9007199254740992L {
    @json.Json::number(n.to_double(), repr=n.to_string())
  } else {
    @json.Json::number(n.to_double())
  }
}

///|
fn TomlParser::parse_scalar_token(
  self : TomlParser,
) -> @json.Json raise EncodingError {
  let buf = StringBuilder()
  let start = self.pos
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    if ch == ',' ||
      ch == ']' ||
      ch == '}' ||
      ch == '#' ||
      ch == '\r' ||
      ch == '\n' {
      break
    }
    // Allow single space inside RFC 3339 datetime between date and time (e.g. "2024-01-01 12:00:00Z").
    if ch == ' ' || ch == '\t' {
      let cur = buf.to_string()
      if ch == ' ' &&
        cur.length() == 10 &&
        toml_looks_like_datetime(cur) &&
        self.pos + 1 < self.len &&
        self.chars[self.pos + 1] >= '0' &&
        self.chars[self.pos + 1] <= '9' {
        buf.write_char(' ')
        self.pos += 1
        continue
      }
      break
    }
    buf.write_char(ch)
    self.pos += 1
  }
  let tok = buf.to_string()
  if tok.is_empty() {
    raise EncodingError::decode(
      module_name="Toml",
      "Expected TOML value",
      offset=start,
    )
  }
  if tok == "true" {
    return @json.Json::boolean(true)
  }
  if tok == "false" {
    return @json.Json::boolean(false)
  }
  if tok == "inf" || tok == "+inf" {
    return @json.Json::number(1.0 / 0.0)
  }
  if tok == "-inf" {
    return @json.Json::number(-1.0 / 0.0)
  }
  if tok == "nan" || tok == "+nan" || tok == "-nan" {
    return @json.Json::number(0.0 / 0.0)
  }
  if toml_looks_like_datetime(tok) {
    if !toml_valid_datetime(tok) {
      raise EncodingError::decode(
        module_name="Toml",
        "Invalid TOML date-time '\{tok}'",
        offset=start,
      )
    }
    return @json.Json::string(tok)
  }
  let radix = if tok.has_prefix("0x") {
    16
  } else if tok.has_prefix("0o") {
    8
  } else if tok.has_prefix("0b") {
    2
  } else {
    10
  }
  if radix != 10 {
    match toml_parse_i64(tok[2:].to_owned(), radix, false) {
      Ok(n) => return toml_int_json(n)
      Err(msg) =>
        raise EncodingError::decode(
          module_name="Toml",
          "\{msg} '\{tok}'",
          offset=start,
        )
    }
  }
  guard toml_valid_decimal(tok) is Some(is_int) else {
    raise EncodingError::decode(
      module_name="Toml",
      "Invalid TOML scalar '\{tok}'",
      offset=start,
    )
  }
  if is_int {
    let negative = tok.has_prefix("-")
    let body = if negative || tok.has_prefix("+") {
      tok[1:].to_owned()
    } else {
      tok
    }
    match toml_parse_i64(body, 10, negative) {
      Ok(n) => return toml_int_json(n)
      Err(_) =>
        raise EncodingError::decode(
          module_name="Toml",
          "Integer out of range '\{tok}' (TOML integers are 64-bit)",
          offset=start,
        )
    }
  }
  let clean = StringBuilder()
  for c in tok {
    if c != '_' && c != '+' {
      clean.write_char(c)
    }
  }
  let num_str = clean.to_string()
  let d = @string.parse_double(num_str) catch {
    _ =>
      raise EncodingError::decode(
        module_name="Toml",
        "Invalid TOML scalar '\{tok}'",
        offset=start,
      )
  }
  @json.Json::number(d)
}

///|
/// An open array or inline table on `TomlParser::parse_value`'s explicit
/// stack: the partially built container and, for an inline table, its
/// key-definition states and the dotted key whose value is being parsed.
priv enum TomlFrame {
  TomlArrayFrame(Array[@json.Json])
  TomlTableFrame(Map[String, @json.Json], Map[String, Int32], Array[String])
}

///|
/// Enter a `[` or `{` container: enforce `max_depth` and consume the opener.
fn TomlParser::open_container(self : TomlParser) -> Unit raise EncodingError {
  self.depth += 1
  if self.depth > self.max_depth {
    raise self.err("Maximum TOML nesting depth of \{self.max_depth} exceeded")
  }
  self.pos += 1
}

///|
/// Head of the array element loop: `true` when an element follows, `false`
/// once the closing `]` has been consumed.
fn TomlParser::array_next(self : TomlParser) -> Bool raise EncodingError {
  self.skip_doc_ws()
  if self.pos >= self.len {
    raise self.err("Unterminated TOML array")
  }
  if self.chars[self.pos] == ']' {
    self.pos += 1
    return false
  }
  true
}

///|
/// After an array element: `true` when another element follows, `false` once
/// the closing `]` has been consumed.
fn TomlParser::array_after_item(self : TomlParser) -> Bool raise EncodingError {
  self.skip_doc_ws()
  if self.pos >= self.len {
    raise self.err("Unterminated TOML array")
  }
  if self.chars[self.pos] == ',' {
    self.pos += 1
    self.array_next()
  } else if self.chars[self.pos] == ']' {
    self.pos += 1
    false
  } else {
    raise self.err("Expected ',' or ']' in TOML array")
  }
}

///|
/// Parse an inline-table member's `key =`, returning the dotted key path.
fn TomlParser::inline_table_key(
  self : TomlParser,
) -> Array[String] raise EncodingError {
  self.skip_inline_ws()
  if self.pos >= self.len {
    raise self.err("Unterminated TOML inline table")
  }
  let path = self.parse_key_path()
  self.skip_inline_ws()
  if self.pos >= self.len || self.chars[self.pos] != '=' {
    raise self.err("Expected '=' in TOML inline table")
  }
  self.pos += 1
  path
}

///|
/// After an inline-table member: `true` when another member follows, `false`
/// once the closing `}` has been consumed.
fn TomlParser::inline_table_after_member(
  self : TomlParser,
) -> Bool raise EncodingError {
  self.skip_inline_ws()
  if self.pos >= self.len {
    raise self.err("Unterminated TOML inline table")
  }
  if self.chars[self.pos] == ',' {
    self.pos += 1
    self.skip_inline_ws()
    // TOML 1.0 forbids a trailing comma in inline tables.
    if self.pos < self.len && self.chars[self.pos] == '}' {
      raise self.err("Trailing comma is not allowed in a TOML inline table")
    }
    true
  } else if self.chars[self.pos] == '}' {
    self.pos += 1
    false
  } else {
    raise self.err("Expected ',' or '}' in TOML inline table")
  }
}

///|
/// Parse one TOML value. Arrays and inline tables are parsed with an explicit
/// stack of open containers, so native stack use does not grow with the
/// nesting depth of the input.
fn TomlParser::parse_value(self : TomlParser) -> @json.Json raise EncodingError {
  let stack : Array[TomlFrame] = []
  while true {
    self.skip_inline_ws()
    if self.pos >= self.len {
      raise self.err("Unexpected end of TOML input")
    }
    let ch = self.chars[self.pos]
    let mut value = if ch == '"' {
      @json.Json::string(self.parse_basic_string(true))
    } else if ch == '\'' {
      @json.Json::string(self.parse_literal_string(true))
    } else if ch == '[' {
      self.open_container()
      let items : Array[@json.Json] = []
      if self.array_next() {
        stack.push(TomlArrayFrame(items))
        continue
      }
      self.depth -= 1
      @json.Json::array(items)
    } else if ch == '{' {
      self.open_container()
      let table : Map[String, @json.Json] = Map([])
      let states : Map[String, Int32] = Map([])
      self.skip_inline_ws()
      if self.pos < self.len && self.chars[self.pos] == '}' {
        self.pos += 1
        self.depth -= 1
        @json.Json::object(table)
      } else {
        stack.push(TomlTableFrame(table, states, self.inline_table_key()))
        continue
      }
    } else {
      self.parse_scalar_token()
    }
    // Attach the finished value to the innermost open container, closing
    // every container that ends right after it.
    while true {
      guard stack.last() is Some(top) else { return value }
      match top {
        TomlArrayFrame(items) => {
          items.push(value)
          if self.array_after_item() {
            break
          }
          stack.pop() |> ignore
          self.depth -= 1
          value = @json.Json::array(items)
        }
        TomlTableFrame(table, states, path) => {
          toml_assign_path(table, "", states, path, value, self.pos)
          if self.inline_table_after_member() {
            stack[stack.length() - 1] = TomlTableFrame(
              table,
              states,
              self.inline_table_key(),
            )
            break
          }
          stack.pop() |> ignore
          self.depth -= 1
          value = @json.Json::object(table)
        }
      }
    }
  }
  // Unreachable: the loop only ends by returning the top-level value.
  raise self.err("Internal TOML parser error")
}

///|
fn toml_err(msg : String, offset : Int32) -> EncodingError {
  EncodingError::decode(module_name="Toml", msg, offset~)
}

///|
/// Assign \`val\` at the dotted key \`path\` relative to the table \`root\` whose
/// identifier is \`base_id\`, enforcing the TOML 1.0 rules: dotted keys may not
/// extend inline tables, static arrays, or tables defined by a \`[header]\`, and
/// a key may only be defined once.
fn toml_assign_path(
  root : Map[String, @json.Json],
  base_id : String,
  states : Map[String, Int32],
  path : ArrayView[String],
  val : @json.Json,
  offset : Int32,
) -> Unit raise EncodingError {
  if path.is_empty() {
    return
  }
  let mut cur = root
  let mut id = base_id
  for i in 0..<(path.length() - 1) {
    let seg = path[i]
    id = toml_child_id(id, seg)
    match cur.get(seg) {
      None => {
        let next : Map[String, @json.Json] = Map([])
        cur.set(seg, @json.Json::object(next))
        states.set(id, TOML_DOTTED)
        cur = next
      }
      Some(Object(next)) =>
        match states.get(id) {
          Some(TOML_FROZEN) =>
            raise toml_err("Cannot extend inline table '\{seg}'", offset)
          Some(TOML_EXPLICIT) =>
            raise toml_err(
              "Cannot use dotted keys to extend table '\{seg}' defined by a header",
              offset,
            )
          _ => cur = next
        }
      Some(Array(_)) =>
        raise toml_err(
          "Cannot use dotted keys to extend array '\{seg}'",
          offset,
        )
      Some(_) =>
        raise toml_err(
          "Key '\{seg}' already assigned to a non-table value",
          offset,
        )
    }
  }
  let last = path[path.length() - 1]
  if cur.contains(last) {
    raise toml_err("Duplicate TOML key '\{last}'", offset)
  }
  cur.set(last, val)
  match val {
    Object(_) | Array(_) => states.set(toml_child_id(id, last), TOML_FROZEN)
    _ => ()
  }
}

///|
/// Resolve the table opened by a \`[path]\` (or \`[[path]]\`) header, returning it
/// together with its identifier.
fn toml_resolve_table(
  root : Map[String, @json.Json],
  states : Map[String, Int32],
  path : ArrayView[String],
  is_array_table : Bool,
  offset : Int32,
) -> (Map[String, @json.Json], String) raise EncodingError {
  let mut cur = root
  let mut id = ""
  for i in 0..<(path.length() - 1) {
    let seg = path[i]
    id = toml_child_id(id, seg)
    match cur.get(seg) {
      None => {
        let next : Map[String, @json.Json] = Map([])
        cur.set(seg, @json.Json::object(next))
        states.set(id, TOML_IMPLICIT)
        cur = next
      }
      Some(Object(next)) => {
        if states.get(id) is Some(TOML_FROZEN) {
          raise toml_err("Cannot extend inline table '\{seg}'", offset)
        }
        cur = next
      }
      Some(Array(arr)) => {
        if !(states.get(id) is Some(TOML_ARRAY_OF_TABLES)) {
          raise toml_err("Cannot extend static array '\{seg}'", offset)
        }
        guard arr.last() is Some(Object(next)) else {
          raise toml_err("Expected table element in array '\{seg}'", offset)
        }
        id = "\{id}[\{arr.length() - 1}]"
        cur = next
      }
      Some(_) =>
        raise toml_err("Cannot open table under scalar key '\{seg}'", offset)
    }
  }
  let last = path[path.length() - 1]
  id = toml_child_id(id, last)
  if is_array_table {
    let item : Map[String, @json.Json] = Map([])
    match cur.get(last) {
      None => {
        cur.set(last, @json.Json::array([@json.Json::object(item)]))
        states.set(id, TOML_ARRAY_OF_TABLES)
        let item_id = "\{id}[0]"
        states.set(item_id, TOML_EXPLICIT)
        (item, item_id)
      }
      Some(Array(arr)) if states.get(id) is Some(TOML_ARRAY_OF_TABLES) => {
        arr.push(@json.Json::object(item))
        let item_id = "\{id}[\{arr.length() - 1}]"
        states.set(item_id, TOML_EXPLICIT)
        (item, item_id)
      }
      Some(_) =>
        raise toml_err(
          "Cannot redefine key '\{last}' as an array of tables",
          offset,
        )
    }
  } else {
    match cur.get(last) {
      None => {
        let next : Map[String, @json.Json] = Map([])
        cur.set(last, @json.Json::object(next))
        states.set(id, TOML_EXPLICIT)
        (next, id)
      }
      Some(Object(next)) if states.get(id) is Some(TOML_IMPLICIT) => {
        states.set(id, TOML_EXPLICIT)
        (next, id)
      }
      Some(_) =>
        raise toml_err("Cannot redefine key '\{last}' as table", offset)
    }
  }
}

///|
/// Parse a TOML v1.0 document into \`@json.Json\`.
///
/// Integers and floats become JSON numbers (integers beyond 2^53 keep their
/// exact decimal text as the number's \`repr\`), and offset/local date-times,
/// local dates, and local times are validated and returned as their original
/// RFC 3339 text in a JSON string. Table redefinition, extending inline tables
/// or static arrays, duplicate keys, and malformed literals raise
/// \`EncodingError\`.
///
/// `max_depth` (default `ENCODING_DEFAULT_MAX_DEPTH`) bounds the nesting of
/// arrays, inline tables and dotted-key segments; deeper input fails with an
/// `EncodingError`. Nesting is parsed with an explicit stack, so no input
/// depth or `max_depth` can exhaust the native stack.
pub fn Toml::parse(
  input : StringView,
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
) -> @json.Json raise EncodingError {
  let parser = TomlParser::new(input, max_depth)
  let root : Map[String, @json.Json] = Map([])
  let states : Map[String, Int32] = Map([])
  let mut current = root
  let mut current_id = ""
  while true {
    parser.skip_doc_ws()
    if parser.pos >= parser.len {
      break
    }
    if parser.chars[parser.pos] == '[' {
      let header_off = parser.pos
      let is_array_table = parser.pos + 1 < parser.len &&
        parser.chars[parser.pos + 1] == '['
      parser.pos += if is_array_table { 2 } else { 1 }
      let path = parser.parse_key_path()
      parser.skip_inline_ws()
      if is_array_table {
        if parser.pos + 1 >= parser.len ||
          parser.chars[parser.pos] != ']' ||
          parser.chars[parser.pos + 1] != ']' {
          raise parser.err("Expected ']]' to close array-of-tables header")
        }
        parser.pos += 2
      } else {
        if parser.pos >= parser.len || parser.chars[parser.pos] != ']' {
          raise parser.err("Expected ']' to close table header")
        }
        parser.pos += 1
      }
      parser.finish_statement()
      let (table, id) = toml_resolve_table(
        root, states, path, is_array_table, header_off,
      )
      current = table
      current_id = id
    } else {
      let key_off = parser.pos
      let path = parser.parse_key_path()
      parser.skip_inline_ws()
      if parser.pos >= parser.len || parser.chars[parser.pos] != '=' {
        raise parser.err("Expected '=' after TOML key")
      }
      parser.pos += 1
      let val = parser.parse_value()
      parser.finish_statement()
      toml_assign_path(current, current_id, states, path, val, key_off)
    }
  }
  @json.Json::object(root)
}
