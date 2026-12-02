/// - **Overlay**: builder-values — TOML v1.0 document parser returning `@json.Json`.

///|
/// Namespace for TOML v1.0 document parsing.
pub(all) struct Toml {}

///|
const TOML_MAX_DEPTH : Int32 = 256

///|
priv struct TomlParser {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  mut depth : Int32
}

///|
fn TomlParser::new(input : StringView) -> TomlParser {
  let chars = input.to_array()
  let start = if !chars.is_empty() && chars[0] == '\u{feff}' { 1 } else { 0 }
  { chars, len: chars.length(), pos: start, depth: 0, }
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
        ' ' | '\t' | '\r' | '\n' if is_multi =>
          // Line-ending backslash trims all whitespace and newlines.
          while self.pos < self.len &&
                (
                  self.chars[self.pos] == ' ' ||
                  self.chars[self.pos] == '\t' ||
                  self.chars[self.pos] == '\r' ||
                  self.chars[self.pos] == '\n'
                ) {
            self.pos += 1
          }
        _ => raise self.err("Invalid escape sequence '\\\{esc}' in TOML string")
      }
    } else {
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
      if path.length() >= TOML_MAX_DEPTH {
        raise self.err(
          "Maximum TOML key nesting depth of \{TOML_MAX_DEPTH} exceeded",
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
fn toml_parse_radix_int(
  digits : String,
  base : Int32,
) -> Result[Double, String] {
  if digits.is_empty() {
    return Err("Empty integer literal")
  }
  let mut acc = 0.0
  let mut count = 0
  for ch in digits {
    if ch == '_' {
      continue
    }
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
  Ok(acc)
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
    return @json.Json::string(tok)
  }
  if tok.has_prefix("0x") {
    match toml_parse_radix_int(tok[2:].to_owned(), 16) {
      Ok(n) => return @json.Json::number(n)
      Err(msg) =>
        raise EncodingError::decode(module_name="Toml", msg, offset=start)
    }
  }
  if tok.has_prefix("0o") {
    match toml_parse_radix_int(tok[2:].to_owned(), 8) {
      Ok(n) => return @json.Json::number(n)
      Err(msg) =>
        raise EncodingError::decode(module_name="Toml", msg, offset=start)
    }
  }
  if tok.has_prefix("0b") {
    match toml_parse_radix_int(tok[2:].to_owned(), 2) {
      Ok(n) => return @json.Json::number(n)
      Err(msg) =>
        raise EncodingError::decode(module_name="Toml", msg, offset=start)
    }
  }
  // Strip numeric underscores and parse decimal int or float.
  let clean = StringBuilder()
  let mut has_leading_plus = false
  let chars = tok.to_array()
  for i in 0..<chars.length() {
    let c = chars[i]
    if c == '_' {
      if i == 0 || i == chars.length() - 1 {
        raise EncodingError::decode(
          module_name="Toml",
          "Invalid underscore placement in TOML number '\{tok}'",
          offset=start,
        )
      }
      continue
    }
    if i == 0 && c == '+' {
      has_leading_plus = true
      continue
    }
    clean.write_char(c)
  }
  ignore(has_leading_plus)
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
fn TomlParser::parse_array(self : TomlParser) -> @json.Json raise EncodingError {
  self.depth += 1
  if self.depth > TOML_MAX_DEPTH {
    raise self.err("Maximum TOML nesting depth of \{TOML_MAX_DEPTH} exceeded")
  }
  self.pos += 1 // skip '['
  let items : Array[@json.Json] = []
  while true {
    self.skip_doc_ws()
    if self.pos >= self.len {
      raise self.err("Unterminated TOML array")
    }
    if self.chars[self.pos] == ']' {
      self.pos += 1
      break
    }
    items.push(self.parse_value())
    self.skip_doc_ws()
    if self.pos >= self.len {
      raise self.err("Unterminated TOML array")
    }
    if self.chars[self.pos] == ',' {
      self.pos += 1
    } else if self.chars[self.pos] == ']' {
      self.pos += 1
      break
    } else {
      raise self.err("Expected ',' or ']' in TOML array")
    }
  }
  self.depth -= 1
  @json.Json::array(items)
}

///|
fn TomlParser::parse_inline_table(
  self : TomlParser,
) -> @json.Json raise EncodingError {
  self.depth += 1
  if self.depth > TOML_MAX_DEPTH {
    raise self.err("Maximum TOML nesting depth of \{TOML_MAX_DEPTH} exceeded")
  }
  self.pos += 1 // skip '{'
  let table : Map[String, @json.Json] = Map([])
  self.skip_inline_ws()
  if self.pos < self.len && self.chars[self.pos] == '}' {
    self.pos += 1
    self.depth -= 1
    return @json.Json::object(table)
  }
  while true {
    self.skip_inline_ws()
    if self.pos >= self.len {
      raise self.err("Unterminated TOML inline table")
    }
    if self.chars[self.pos] == '}' {
      self.pos += 1
      break
    }
    let path = self.parse_key_path()
    self.skip_inline_ws()
    if self.pos >= self.len || self.chars[self.pos] != '=' {
      raise self.err("Expected '=' in TOML inline table")
    }
    self.pos += 1
    let val = self.parse_value()
    toml_assign_path(table, path, val, self.pos)
    self.skip_inline_ws()
    if self.pos >= self.len {
      raise self.err("Unterminated TOML inline table")
    }
    if self.chars[self.pos] == ',' {
      self.pos += 1
    } else if self.chars[self.pos] == '}' {
      self.pos += 1
      break
    } else {
      raise self.err("Expected ',' or '}' in TOML inline table")
    }
  }
  self.depth -= 1
  @json.Json::object(table)
}

///|
fn TomlParser::parse_value(self : TomlParser) -> @json.Json raise EncodingError {
  self.skip_inline_ws()
  if self.pos >= self.len {
    raise self.err("Unexpected end of TOML input")
  }
  let ch = self.chars[self.pos]
  if ch == '"' {
    @json.Json::string(self.parse_basic_string(true))
  } else if ch == '\'' {
    @json.Json::string(self.parse_literal_string(true))
  } else if ch == '[' {
    self.parse_array()
  } else if ch == '{' {
    self.parse_inline_table()
  } else {
    self.parse_scalar_token()
  }
}

///|
fn toml_assign_path(
  root : Map[String, @json.Json],
  path : ArrayView[String],
  val : @json.Json,
  offset : Int32,
) -> Unit raise EncodingError {
  if path.is_empty() {
    return
  }
  let mut cur = root
  for i in 0..<(path.length() - 1) {
    let seg = path[i]
    match cur.get(seg) {
      None => {
        let next : Map[String, @json.Json] = Map([])
        cur.set(seg, @json.Json::object(next))
        cur = next
      }
      Some(Object(next)) => cur = next
      Some(Array(arr)) =>
        if !arr.is_empty() {
          match arr[arr.length() - 1] {
            Object(next) => cur = next
            _ =>
              raise EncodingError::decode(
                module_name="Toml",
                "Cannot index into non-table array element at '\{seg}'",
                offset~,
              )
          }
        } else {
          raise EncodingError::decode(
            module_name="Toml",
            "Cannot index into empty array at '\{seg}'",
            offset~,
          )
        }
      Some(_) =>
        raise EncodingError::decode(
          module_name="Toml",
          "Key '\{seg}' already assigned to a non-table value",
          offset~,
        )
    }
  }
  let last = path[path.length() - 1]
  if cur.contains(last) {
    raise EncodingError::decode(
      module_name="Toml",
      "Duplicate TOML key '\{last}'",
      offset~,
    )
  }
  cur.set(last, val)
}

///|
fn toml_resolve_table(
  root : Map[String, @json.Json],
  path : ArrayView[String],
  is_array_table : Bool,
  offset : Int32,
) -> Map[String, @json.Json] raise EncodingError {
  let mut cur = root
  for i in 0..<(path.length() - 1) {
    let seg = path[i]
    match cur.get(seg) {
      None => {
        let next : Map[String, @json.Json] = Map([])
        cur.set(seg, @json.Json::object(next))
        cur = next
      }
      Some(Object(next)) => cur = next
      Some(Array(arr)) =>
        if !arr.is_empty() {
          match arr[arr.length() - 1] {
            Object(next) => cur = next
            _ =>
              raise EncodingError::decode(
                module_name="Toml",
                "Expected table element in array '\{seg}'",
                offset~,
              )
          }
        } else {
          raise EncodingError::decode(
            module_name="Toml",
            "Empty array at '\{seg}'",
            offset~,
          )
        }
      Some(_) =>
        raise EncodingError::decode(
          module_name="Toml",
          "Cannot open table under scalar key '\{seg}'",
          offset~,
        )
    }
  }
  let last = path[path.length() - 1]
  if is_array_table {
    let item : Map[String, @json.Json] = Map([])
    match cur.get(last) {
      None => {
        cur.set(last, @json.Json::array([@json.Json::object(item)]))
        item
      }
      Some(Array(arr)) => {
        arr.push(@json.Json::object(item))
        item
      }
      Some(_) =>
        raise EncodingError::decode(
          module_name="Toml",
          "Cannot redefine non-array key '\{last}' as array of tables",
          offset~,
        )
    }
  } else {
    match cur.get(last) {
      None => {
        let next : Map[String, @json.Json] = Map([])
        cur.set(last, @json.Json::object(next))
        next
      }
      Some(Object(next)) => next
      Some(_) =>
        raise EncodingError::decode(
          module_name="Toml",
          "Cannot redefine key '\{last}' as table",
          offset~,
        )
    }
  }
}

///|
/// Parse a TOML v1.0 document into `@json.Json`.
pub fn Toml::parse(input : StringView) -> @json.Json raise EncodingError {
  let parser = TomlParser::new(input)
  let root : Map[String, @json.Json] = Map([])
  let mut current = root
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
      current = toml_resolve_table(root, path, is_array_table, header_off)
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
      toml_assign_path(current, path, val, key_off)
    }
  }
  @json.Json::object(root)
}
