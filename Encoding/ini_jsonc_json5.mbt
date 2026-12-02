/// - **Overlay**: builder-values — Document and configuration parsers for `Ini`, `Jsonc`, and `Json5` returning `@json.Json`.

///|
/// Namespace for INI configuration document parsing.
pub(all) struct Ini {}

///|
/// Namespace for JSON with Comments (JSONC) parsing.
pub(all) struct Jsonc {}

///|
/// Namespace for JSON5 1.0 document parsing.
pub(all) struct Json5 {}

// =============================================================================
// Ini
// =============================================================================

///|
fn ini_trim(s : String) -> String {
  s.trim().to_owned()
}

///|
fn ini_unquote(raw : String) -> String {
  let trimmed = ini_trim(raw)
  // First strip any trailing comment outside quotes, or unquote if starts with quote.
  if trimmed.has_prefix("\"") || trimmed.has_prefix("'") {
    let chars = trimmed.to_array()
    let q = chars[0]
    let mut end_idx = -1
    let mut escaped = false
    for i in 1..<chars.length() {
      let ch = chars[i]
      if q == '"' && escaped {
        escaped = false
      } else if q == '"' && ch == '\\' {
        escaped = true
      } else if ch == q {
        end_idx = i
        break
      }
    }
    if end_idx > 0 {
      let quoted = String::from_array(chars[:end_idx + 1])
      let rest = ini_trim(String::from_array(chars[end_idx + 1:]))
      if rest.is_empty() || rest.has_prefix("#") || rest.has_prefix(";") {
        if q == '\'' {
          return String::from_array(chars[1:end_idx])
        }
        let parsed = @json.parse(quoted) catch {
          _ => return String::from_array(chars[1:end_idx])
        }
        match parsed {
          String(s) => return s
          _ => return quoted
        }
      }
    }
  }
  let buf = StringBuilder()
  let mut escaped = false
  for ch in trimmed {
    if escaped {
      if ch == ';' || ch == '#' || ch == '\\' {
        buf.write_char(ch)
      } else {
        buf.write_char('\\')
        buf.write_char(ch)
      }
      escaped = false
    } else if ch == ';' || ch == '#' {
      break
    } else if ch == '\\' {
      escaped = true
    } else {
      buf.write_char(ch)
    }
  }
  if escaped {
    buf.write_char('\\')
  }
  ini_trim(buf.to_string())
}

///|
fn ini_parse_section_parts(inner : String) -> Array[String] {
  let trimmed = ini_trim(inner)
  if (trimmed.has_prefix("\"") && trimmed.has_suffix("\"")) ||
    (trimmed.has_prefix("'") && trimmed.has_suffix("'")) {
    let chars = trimmed.to_array()
    let q = chars[0]
    let mut end_idx = -1
    let mut escaped = false
    for i in 1..<chars.length() {
      let ch = chars[i]
      if q == '"' && escaped {
        escaped = false
      } else if q == '"' && ch == '\\' {
        escaped = true
      } else if ch == q {
        end_idx = i
        break
      }
    }
    if end_idx == chars.length() - 1 {
      return [ini_unquote(trimmed)]
    }
  }
  let chars = trimmed.to_array()
  let parts : Array[String] = []
  let buf = StringBuilder()
  let mut i = 0
  let mut quote : Char? = None
  let mut in_escape = false
  while i < chars.length() {
    let ch = chars[i]
    match quote {
      Some(q) => {
        buf.write_char(ch)
        if q == '"' && in_escape {
          in_escape = false
        } else if q == '"' && ch == '\\' {
          in_escape = true
        } else if ch == q {
          quote = None
        }
        i += 1
      }
      None =>
        if ch == '\\' && i + 1 < chars.length() && chars[i + 1] == '.' {
          buf.write_char('.')
          i += 2
        } else if ch == '"' || ch == '\'' {
          quote = Some(ch)
          buf.write_char(ch)
          i += 1
        } else if ch == '.' {
          parts.push(ini_unquote(buf.to_string()))
          buf.reset()
          i += 1
        } else {
          buf.write_char(ch)
          i += 1
        }
    }
  }
  parts.push(ini_unquote(buf.to_string()))
  parts
}

///|
fn ini_section_key(parts : ArrayView[String]) -> String {
  let buf = StringBuilder()
  for i in 0..<parts.length() {
    if i > 0 {
      buf.write_char('\u{0}')
    }
    buf.write_string(parts[i])
  }
  buf.to_string()
}

///|
fn ini_scalar_json(raw : String) -> @json.Json {
  if raw == "true" {
    @json.Json::boolean(true)
  } else if raw == "false" {
    @json.Json::boolean(false)
  } else if raw == "null" {
    @json.Json::null()
  } else {
    @json.Json::string(raw)
  }
}

///|
fn ini_insert_nested_section(
  root : Map[String, @json.Json],
  parts : ArrayView[String],
  table : Map[String, @json.Json],
) -> Unit {
  if parts.is_empty() {
    return
  }
  let mut cur = root
  for i in 0..<(parts.length() - 1) {
    let seg = parts[i]
    cur = match cur.get(seg) {
      Some(Object(existing)) => existing
      _ => {
        let fresh : Map[String, @json.Json] = Map([])
        cur.set(seg, @json.Json::object(fresh))
        fresh
      }
    }
  }
  let leaf = parts[parts.length() - 1]
  match cur.get(leaf) {
    Some(Object(existing)) =>
      for k, v in table {
        existing.set(k, v)
      }
    _ => cur.set(leaf, @json.Json::object(table))
  }
}

///|
/// Parse an INI configuration string into a `@json.Json` object.
/// Dotted section names (`[a.b]`) produce nested objects, keys ending in `[]`
/// accumulate arrays, and `true`, `false`, and `null` decode to JSON primitives.
///
/// Name collisions resolve in favour of sections: a section replaces a root
/// key of the same name (`a = 1` then `[a]`), and a nested section replaces
/// a same-named key of its parent section (`b = 1` in `[a]` and `[a.b]`),
/// regardless of their order in the input. (Effect's `Ini.parse` throws a
/// `TypeError` for the first case.)
pub fn Ini::parse(input : StringView) -> @json.Json {
  let root : Map[String, @json.Json] = Map([])
  let sections : Array[(Array[String], Map[String, @json.Json])] = []
  let section_map : Map[String, Map[String, @json.Json]] = Map([])
  let mut current : Map[String, @json.Json] = root
  // Split lines on \r or \n.
  let lines : Array[String] = []
  let line_buf = StringBuilder()
  for ch in input {
    if ch == '\r' || ch == '\n' {
      lines.push(line_buf.to_string())
      line_buf.reset()
    } else {
      line_buf.write_char(ch)
    }
  }
  lines.push(line_buf.to_string())
  for line in lines {
    let trimmed = ini_trim(line)
    if trimmed.is_empty() || trimmed.has_prefix(";") || trimmed.has_prefix("#") {
      continue
    }
    if trimmed.has_prefix("[") && trimmed.has_suffix("]") {
      let inner = trimmed[1:trimmed.length() - 1].to_owned()
      let parts = ini_parse_section_parts(inner)
      let sec_key = ini_section_key(parts[:])
      match section_map.get(sec_key) {
        Some(tbl) => current = tbl
        None => {
          let tbl : Map[String, @json.Json] = Map([])
          section_map.set(sec_key, tbl)
          sections.push((parts, tbl))
          current = tbl
        }
      }
      continue
    }
    // Find first '=' outside quotes.
    let chars = line.to_array()
    let mut eq_idx = -1
    let mut quote : Char? = None
    let mut escaped = false
    for i in 0..<chars.length() {
      let ch = chars[i]
      match quote {
        Some(q) =>
          if q == '"' && escaped {
            escaped = false
          } else if q == '"' && ch == '\\' {
            escaped = true
          } else if ch == q {
            quote = None
          }
        None =>
          if ch == '"' || ch == '\'' {
            quote = Some(ch)
          } else if ch == '=' {
            eq_idx = i
            break
          }
      }
    }
    let (raw_key, val_json) = if eq_idx < 0 {
      (ini_unquote(trimmed), @json.Json::boolean(true))
    } else {
      let k = ini_unquote(String::from_array(chars[:eq_idx]))
      let v = ini_unquote(String::from_array(chars[eq_idx + 1:]))
      (k, ini_scalar_json(v))
    }
    if raw_key.is_empty() {
      continue
    }
    let is_arr = raw_key.length() > 2 && raw_key.has_suffix("[]")
    let key = if is_arr {
      raw_key[:raw_key.length() - 2].to_owned()
    } else {
      raw_key
    }
    if is_arr {
      match current.get(key) {
        None => current.set(key, @json.Json::array([val_json]))
        Some(Array(xs)) => xs.push(val_json)
        Some(prev) => current.set(key, @json.Json::array([prev, val_json]))
      }
    } else {
      match current.get(key) {
        Some(Array(xs)) => xs.push(val_json)
        _ => current.set(key, val_json)
      }
    }
  }
  // Shallow sections first, so a nested section (`[a.b]`) always replaces a
  // same-named key of its parent (`b` in `[a]`) whatever their order in the
  // input, as in Effect. The sort is stable, so equal depths keep their order.
  let mut max_parts = 0
  for pair in sections {
    if pair.0.length() > max_parts {
      max_parts = pair.0.length()
    }
  }
  for depth in 1..<=max_parts {
    for pair in sections {
      let (parts, tbl) = pair
      if parts.length() == depth {
        ini_insert_nested_section(root, parts[:], tbl)
      }
    }
  }
  @json.Json::object(root)
}

// =============================================================================
// Jsonc
// =============================================================================

///|
fn jsonc_strip(
  input : StringView,
  allow_trailing_commas : Bool,
  max_depth : Int32,
) -> String raise EncodingError {
  let chars = input.to_array()
  let len = chars.length()
  let mut i = 0
  if len > 0 && chars[0] == '\u{feff}' {
    i = 1
  }
  let out = StringBuilder()
  let mut depth = 0
  while i < len {
    let ch = chars[i]
    if ch == '"' {
      out.write_char(ch)
      i += 1
      let mut escaped = false
      while i < len {
        let c = chars[i]
        out.write_char(c)
        i += 1
        if escaped {
          escaped = false
        } else if c == '\\' {
          escaped = true
        } else if c == '"' {
          break
        }
      }
    } else if ch == '/' && i + 1 < len && chars[i + 1] == '/' {
      out.write_char(' ')
      i += 2
      while i < len && chars[i] != '\n' && chars[i] != '\r' {
        i += 1
      }
    } else if ch == '/' && i + 1 < len && chars[i + 1] == '*' {
      let start_off = i
      out.write_char(' ')
      i += 2
      let mut closed = false
      while i + 1 < len {
        if chars[i] == '*' && chars[i + 1] == '/' {
          i += 2
          closed = true
          break
        }
        i += 1
      }
      if !closed {
        raise EncodingError::decode(
          module_name="Jsonc",
          "Unterminated block comment",
          offset=start_off,
        )
      }
    } else {
      if ch == '[' || ch == '{' {
        depth += 1
        if depth > max_depth {
          raise EncodingError::decode(
            module_name="Jsonc",
            "Maximum JSONC nesting depth of \{max_depth} exceeded",
            offset=i,
          )
        }
      } else if ch == ']' || ch == '}' {
        if depth > 0 {
          depth -= 1
        }
      }
      out.write_char(ch)
      i += 1
    }
  }
  let stripped = out.to_string()
  if !allow_trailing_commas {
    return stripped
  }
  // Remove trailing commas immediately before ']' or '}' outside strings.
  let sc = stripped.to_array()
  let slen = sc.length()
  let final_buf = StringBuilder()
  let mut j = 0
  let mut last_non_ws : Char = ' '
  while j < slen {
    let ch = sc[j]
    if ch == '"' {
      final_buf.write_char(ch)
      j += 1
      let mut escaped = false
      while j < slen {
        let c = sc[j]
        final_buf.write_char(c)
        j += 1
        if escaped {
          escaped = false
        } else if c == '\\' {
          escaped = true
        } else if c == '"' {
          break
        }
      }
      last_non_ws = '"'
    } else if ch == ',' {
      let mut k = j + 1
      while k < slen &&
            (sc[k] == ' ' || sc[k] == '\t' || sc[k] == '\r' || sc[k] == '\n') {
        k += 1
      }
      if k < slen &&
        (sc[k] == ']' || sc[k] == '}') &&
        last_non_ws != '[' &&
        last_non_ws != '{' &&
        last_non_ws != ',' {
        j += 1
      } else {
        final_buf.write_char(ch)
        last_non_ws = ','
        j += 1
      }
    } else {
      final_buf.write_char(ch)
      if ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n' {
        last_non_ws = ch
      }
      j += 1
    }
  }
  final_buf.to_string()
}

///|
/// Parse a JSONC document supporting `//` line comments, `/* */` block comments,
/// and an optional leading BOM.
///
/// Trailing commas (`[1,]`, `{"a": 1,}`) are rejected by default, as in
/// Effect's `Jsonc.parse`; `allow_trailing_commas=true` accepts them (the
/// VS Code / `tsconfig.json` dialect).
///
/// `max_depth` (default `ENCODING_DEFAULT_MAX_DEPTH`, 1000, as in Effect)
/// bounds the nesting of arrays and objects; deeper input fails with an
/// `EncodingError`.
pub fn Jsonc::parse(
  input : StringView,
  allow_trailing_commas~ : Bool = false,
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
) -> @json.Json raise EncodingError {
  let clean = jsonc_strip(input, allow_trailing_commas, max_depth)
  @json.parse(clean, max_nesting_depth=max_depth) catch {
    err =>
      raise EncodingError::decode(
        module_name="Jsonc",
        "Invalid JSONC syntax: \{err}",
      )
  }
}

// =============================================================================
// Json5
// =============================================================================

///|
priv struct Json5Parser {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  mut depth : Int32
  max_depth : Int32
}

///|
fn Json5Parser::new(input : StringView, max_depth : Int32) -> Json5Parser {
  let chars = input.to_array()
  let start = if !chars.is_empty() && chars[0] == '\u{feff}' { 1 } else { 0 }
  { chars, len: chars.length(), pos: start, depth: 0, max_depth, }
}

///|
fn Json5Parser::err(self : Json5Parser, msg : String) -> EncodingError {
  EncodingError::decode(module_name="Json5", msg, offset=self.pos)
}

///|
fn is_json5_ws(ch : Char) -> Bool {
  let code = ch.to_int()
  ch == ' ' ||
  ch == '\t' ||
  ch == '\r' ||
  ch == '\n' ||
  code == 0x0B ||
  code == 0x0C ||
  code == 0xA0 ||
  code == 0xFEFF ||
  code == 0x2028 ||
  code == 0x2029 ||
  // Remaining Unicode Space_Separator (Zs) code points.
  code == 0x1680 ||
  (code >= 0x2000 && code <= 0x200A) ||
  code == 0x202F ||
  code == 0x205F ||
  code == 0x3000
}

///|
fn is_json5_ident_start(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  ch == '_' ||
  ch == '$' ||
  (ch.to_int() >= 0x80 && !is_json5_ws(ch))
}

///|
fn is_json5_ident_part(ch : Char) -> Bool {
  is_json5_ident_start(ch) || (ch >= '0' && ch <= '9')
}

///|
fn hex_digit_val(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - '0'.to_int())
  } else if ch >= 'a' && ch <= 'f' {
    Some(10 + ch.to_int() - 'a'.to_int())
  } else if ch >= 'A' && ch <= 'F' {
    Some(10 + ch.to_int() - 'A'.to_int())
  } else {
    None
  }
}

///|
fn Json5Parser::skip_ws_and_comments(
  self : Json5Parser,
) -> Unit raise EncodingError {
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    if is_json5_ws(ch) {
      self.pos += 1
    } else if ch == '/' &&
      self.pos + 1 < self.len &&
      self.chars[self.pos + 1] == '/' {
      self.pos += 2
      while self.pos < self.len &&
            self.chars[self.pos] != '\n' &&
            self.chars[self.pos] != '\r' {
        self.pos += 1
      }
    } else if ch == '/' &&
      self.pos + 1 < self.len &&
      self.chars[self.pos + 1] == '*' {
      let start = self.pos
      self.pos += 2
      let mut closed = false
      while self.pos + 1 < self.len {
        if self.chars[self.pos] == '*' && self.chars[self.pos + 1] == '/' {
          self.pos += 2
          closed = true
          break
        }
        self.pos += 1
      }
      if !closed {
        raise EncodingError::decode(
          module_name="Json5",
          "Unterminated block comment",
          offset=start,
        )
      }
    } else {
      break
    }
  }
}

///|
fn Json5Parser::read_hex_code(
  self : Json5Parser,
  digits : Int32,
) -> Int32 raise EncodingError {
  let mut code = 0
  for _ in 0..<digits {
    if self.pos >= self.len {
      raise self.err("Truncated hex escape in string")
    }
    match hex_digit_val(self.chars[self.pos]) {
      Some(d) => {
        code = (code << 4) | d
        self.pos += 1
      }
      None => raise self.err("Invalid hex digit in escape sequence")
    }
  }
  code
}

///|
fn Json5Parser::read_unicode_escape(
  self : Json5Parser,
) -> Char raise EncodingError {
  let code = self.read_hex_code(4)
  if code >= 0xD800 && code <= 0xDBFF {
    if self.pos + 1 >= self.len ||
      self.chars[self.pos] != '\\' ||
      self.chars[self.pos + 1] != 'u' {
      raise self.err("Invalid unpaired UTF-16 high surrogate in JSON5 string")
    }
    self.pos += 2
    let low = self.read_hex_code(4)
    if low < 0xDC00 || low > 0xDFFF {
      raise self.err("Invalid UTF-16 low surrogate in JSON5 string")
    }
    let combined = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
    match Int32::to_char(combined) {
      Some(c) => c
      None => raise self.err("Invalid Unicode scalar value in JSON5 string")
    }
  } else if code >= 0xDC00 && code <= 0xDFFF {
    raise self.err("Invalid unpaired UTF-16 low surrogate in JSON5 string")
  } else {
    match Int32::to_char(code) {
      Some(c) => c
      None => raise self.err("Invalid Unicode scalar value in JSON5 string")
    }
  }
}

///|
fn Json5Parser::parse_string(self : Json5Parser) -> String raise EncodingError {
  let quote = self.chars[self.pos]
  self.pos += 1
  let buf = StringBuilder()
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    self.pos += 1
    if ch == quote {
      return buf.to_string()
    }
    if ch == '\n' || ch == '\r' {
      raise self.err("Unescaped line terminator in JSON5 string")
    }
    if ch == '\\' {
      if self.pos >= self.len {
        raise self.err("Unterminated escape in JSON5 string")
      }
      let esc = self.chars[self.pos]
      self.pos += 1
      match esc {
        '\'' => buf.write_char('\'')
        '"' => buf.write_char('"')
        '\\' => buf.write_char('\\')
        'b' => buf.write_char('\u{08}')
        'f' => buf.write_char('\u{0C}')
        'n' => buf.write_char('\n')
        'r' => buf.write_char('\r')
        't' => buf.write_char('\t')
        'v' => buf.write_char('\u{0B}')
        '0' =>
          // `\0` must not be followed by a decimal digit (no legacy octal escapes).
          if self.pos < self.len &&
            self.chars[self.pos] >= '0' &&
            self.chars[self.pos] <= '9' {
            raise self.err("Octal escape sequences are not allowed in JSON5")
          } else {
            buf.write_char('\u{00}')
          }
        '1'..<='9' =>
          raise self.err(
            "Decimal digit escape sequences are not allowed in JSON5",
          )
        '\u{2028}' | '\u{2029}' => ()
        '\n' => ()
        '\r' =>
          if self.pos < self.len && self.chars[self.pos] == '\n' {
            self.pos += 1
          }
        'x' =>
          match Int32::to_char(self.read_hex_code(2)) {
            Some(c) => buf.write_char(c)
            None => raise self.err("Invalid hex escape in JSON5 string")
          }
        'u' => buf.write_char(self.read_unicode_escape())
        _ => buf.write_char(esc)
      }
    } else {
      buf.write_char(ch)
    }
  }
  raise self.err("Unterminated JSON5 string")
}

///|
fn Json5Parser::parse_identifier(
  self : Json5Parser,
) -> String raise EncodingError {
  let buf = StringBuilder()
  if self.pos >= self.len || !is_json5_ident_start(self.chars[self.pos]) {
    raise self.err("Expected identifier")
  }
  while self.pos < self.len && is_json5_ident_part(self.chars[self.pos]) {
    buf.write_char(self.chars[self.pos])
    self.pos += 1
  }
  buf.to_string()
}

///|
fn Json5Parser::matches_word(self : Json5Parser, word : String) -> Bool {
  let w = word.to_array()
  if self.pos + w.length() > self.len {
    return false
  }
  for i in 0..<w.length() {
    if self.chars[self.pos + i] != w[i] {
      return false
    }
  }
  if self.pos + w.length() < self.len &&
    is_json5_ident_part(self.chars[self.pos + w.length()]) {
    return false
  }
  true
}

///|
fn Json5Parser::parse_number(
  self : Json5Parser,
) -> @json.Json raise EncodingError {
  let start = self.pos
  let mut sign = 1.0
  if self.pos < self.len &&
    (self.chars[self.pos] == '+' || self.chars[self.pos] == '-') {
    if self.chars[self.pos] == '-' {
      sign = -1.0
    }
    self.pos += 1
  }
  if self.matches_word("Infinity") {
    self.pos += 8
    return @json.Json::number(sign * (1.0 / 0.0))
  }
  if self.matches_word("NaN") {
    self.pos += 3
    return @json.Json::number(0.0 / 0.0)
  }
  if self.pos + 1 < self.len &&
    self.chars[self.pos] == '0' &&
    (self.chars[self.pos + 1] == 'x' || self.chars[self.pos + 1] == 'X') {
    self.pos += 2
    let mut digits = 0
    let mut acc = 0.0
    while self.pos < self.len {
      match hex_digit_val(self.chars[self.pos]) {
        Some(d) => {
          acc = acc * 16.0 + d.to_double()
          digits += 1
          self.pos += 1
        }
        None => break
      }
    }
    if digits == 0 {
      raise self.err("Invalid hexadecimal number in JSON5")
    }
    return @json.Json::number(sign * acc)
  }
  let buf = StringBuilder()
  if sign < 0.0 {
    buf.write_char('-')
  }
  let mut has_int = false
  let int_start = self.pos
  while self.pos < self.len &&
        self.chars[self.pos] >= '0' &&
        self.chars[self.pos] <= '9' {
    buf.write_char(self.chars[self.pos])
    self.pos += 1
    has_int = true
  }
  // ECMAScript NumericLiteral (and so JSON5) forbids leading zeros such as `01`.
  if self.pos - int_start > 1 && self.chars[int_start] == '0' {
    self.pos = int_start
    raise self.err("Leading zeros are not allowed in JSON5 numbers")
  }
  let mut has_frac = false
  if self.pos < self.len && self.chars[self.pos] == '.' {
    if !has_int {
      buf.write_char('0')
    }
    buf.write_char('.')
    self.pos += 1
    while self.pos < self.len &&
          self.chars[self.pos] >= '0' &&
          self.chars[self.pos] <= '9' {
      buf.write_char(self.chars[self.pos])
      self.pos += 1
      has_frac = true
    }
    if !has_frac {
      buf.write_char('0')
    }
  }
  if !has_int && !has_frac {
    self.pos = start
    raise self.err("Invalid number literal in JSON5")
  }
  if self.pos < self.len &&
    (self.chars[self.pos] == 'e' || self.chars[self.pos] == 'E') {
    buf.write_char('e')
    self.pos += 1
    if self.pos < self.len &&
      (self.chars[self.pos] == '+' || self.chars[self.pos] == '-') {
      buf.write_char(self.chars[self.pos])
      self.pos += 1
    }
    let mut exp_digits = 0
    while self.pos < self.len &&
          self.chars[self.pos] >= '0' &&
          self.chars[self.pos] <= '9' {
      buf.write_char(self.chars[self.pos])
      self.pos += 1
      exp_digits += 1
    }
    if exp_digits == 0 {
      raise self.err("Invalid exponent in JSON5 number")
    }
  }
  let num = @string.parse_double(buf.to_string()) catch {
    _ => raise self.err("Failed to parse JSON5 number")
  }
  @json.Json::number(num)
}

///|
/// An open array or object on `Json5Parser::parse_value`'s explicit stack:
/// the partially built container and, for an object, the key whose value is
/// being parsed.
priv enum Json5Frame {
  Json5ArrayFrame(Array[@json.Json])
  Json5ObjectFrame(Map[String, @json.Json], String)
}

///|
/// Enter a `[` or `{` container: enforce `max_depth` and consume the opener.
fn Json5Parser::open_container(self : Json5Parser) -> Unit raise EncodingError {
  self.depth += 1
  if self.depth > self.max_depth {
    raise self.err("Maximum JSON5 nesting depth of \{self.max_depth} exceeded")
  }
  self.pos += 1
}

///|
/// Head of the array element loop: `true` when an element follows, `false`
/// once the closing `]` has been consumed.
fn Json5Parser::array_next(self : Json5Parser) -> Bool raise EncodingError {
  self.skip_ws_and_comments()
  if self.pos >= self.len {
    raise self.err("Unterminated JSON5 array")
  }
  if self.chars[self.pos] == ']' {
    self.pos += 1
    return false
  }
  true
}

///|
/// After an array element: `true` when another element follows, `false` once
/// the closing `]` (possibly after a trailing comma) has been consumed.
fn Json5Parser::array_after_item(
  self : Json5Parser,
) -> Bool raise EncodingError {
  self.skip_ws_and_comments()
  if self.pos >= self.len {
    raise self.err("Unterminated JSON5 array")
  }
  if self.chars[self.pos] == ',' {
    self.pos += 1
    self.skip_ws_and_comments()
    if self.pos < self.len && self.chars[self.pos] == ']' {
      self.pos += 1
      return false
    }
    self.array_next()
  } else if self.chars[self.pos] == ']' {
    self.pos += 1
    false
  } else {
    raise self.err("Expected ',' or ']' in JSON5 array")
  }
}

///|
/// Head of the object member loop: the member's key once its `:` has been
/// consumed, or `None` once the closing `}` has been consumed.
fn Json5Parser::object_next(self : Json5Parser) -> String? raise EncodingError {
  self.skip_ws_and_comments()
  if self.pos >= self.len {
    raise self.err("Unterminated JSON5 object")
  }
  if self.chars[self.pos] == '}' {
    self.pos += 1
    return None
  }
  let key = if self.chars[self.pos] == '"' || self.chars[self.pos] == '\'' {
    self.parse_string()
  } else {
    self.parse_identifier()
  }
  self.skip_ws_and_comments()
  if self.pos >= self.len || self.chars[self.pos] != ':' {
    raise self.err("Expected ':' after object key '\{key}'")
  }
  self.pos += 1
  Some(key)
}

///|
/// After an object member: the next member's key, or `None` once the closing
/// `}` (possibly after a trailing comma) has been consumed.
fn Json5Parser::object_after_member(
  self : Json5Parser,
) -> String? raise EncodingError {
  self.skip_ws_and_comments()
  if self.pos >= self.len {
    raise self.err("Unterminated JSON5 object")
  }
  if self.chars[self.pos] == ',' {
    self.pos += 1
    self.skip_ws_and_comments()
    if self.pos < self.len && self.chars[self.pos] == '}' {
      self.pos += 1
      return None
    }
    self.object_next()
  } else if self.chars[self.pos] == '}' {
    self.pos += 1
    None
  } else {
    raise self.err("Expected ',' or '}' in JSON5 object")
  }
}

///|
/// Parse one JSON5 value. Arrays and objects are parsed with an explicit stack
/// of open containers, so native stack use does not grow with the nesting
/// depth of the input.
fn Json5Parser::parse_value(
  self : Json5Parser,
) -> @json.Json raise EncodingError {
  let stack : Array[Json5Frame] = []
  while true {
    self.skip_ws_and_comments()
    if self.pos >= self.len {
      raise self.err("Unexpected end of JSON5 input")
    }
    let ch = self.chars[self.pos]
    let mut value = if ch == '{' {
      self.open_container()
      let map : Map[String, @json.Json] = Map([])
      self.skip_ws_and_comments()
      if self.pos < self.len && self.chars[self.pos] == '}' {
        self.pos += 1
        self.depth -= 1
        @json.Json::object(map)
      } else {
        match self.object_next() {
          Some(key) => {
            stack.push(Json5ObjectFrame(map, key))
            continue
          }
          None => {
            self.depth -= 1
            @json.Json::object(map)
          }
        }
      }
    } else if ch == '[' {
      self.open_container()
      let arr : Array[@json.Json] = []
      self.skip_ws_and_comments()
      if self.pos < self.len && self.chars[self.pos] == ']' {
        self.pos += 1
        self.depth -= 1
        @json.Json::array(arr)
      } else if self.array_next() {
        stack.push(Json5ArrayFrame(arr))
        continue
      } else {
        self.depth -= 1
        @json.Json::array(arr)
      }
    } else if ch == '"' || ch == '\'' {
      @json.Json::string(self.parse_string())
    } else if self.matches_word("true") {
      self.pos += 4
      @json.Json::boolean(true)
    } else if self.matches_word("false") {
      self.pos += 5
      @json.Json::boolean(false)
    } else if self.matches_word("null") {
      self.pos += 4
      @json.Json::null()
    } else if ch == '+' ||
      ch == '-' ||
      ch == '.' ||
      (ch >= '0' && ch <= '9') ||
      self.matches_word("Infinity") ||
      self.matches_word("NaN") {
      self.parse_number()
    } else {
      raise self.err("Unexpected character '\{ch}' in JSON5 value")
    }
    // Attach the finished value to the innermost open container, closing
    // every container that ends right after it.
    while true {
      guard stack.last() is Some(top) else { return value }
      match top {
        Json5ArrayFrame(arr) => {
          arr.push(value)
          if self.array_after_item() {
            break
          }
          stack.pop() |> ignore
          self.depth -= 1
          value = @json.Json::array(arr)
        }
        Json5ObjectFrame(map, key) => {
          map.set(key, value)
          match self.object_after_member() {
            Some(next_key) => {
              stack[stack.length() - 1] = Json5ObjectFrame(map, next_key)
              break
            }
            None => {
              stack.pop() |> ignore
              self.depth -= 1
              value = @json.Json::object(map)
            }
          }
        }
      }
    }
  }
  // Unreachable: the loop only ends by returning the top-level value.
  raise self.err("Internal JSON5 parser error")
}

///|
/// Parse a JSON5 1.0 document (comments, trailing commas, unquoted keys,
/// single-quoted strings, hex and leading/trailing-dot numbers, `Infinity`, `NaN`)
/// into `@json.Json`.
///
/// `max_depth` (default `ENCODING_DEFAULT_MAX_DEPTH`) bounds the nesting of
/// arrays and objects; deeper input fails with an `EncodingError`. Nesting is
/// parsed with an explicit stack, so no input depth or `max_depth` can
/// exhaust the native stack.
pub fn Json5::parse(
  input : StringView,
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
) -> @json.Json raise EncodingError {
  let parser = Json5Parser::new(input, max_depth)
  let value = parser.parse_value()
  parser.skip_ws_and_comments()
  if parser.pos < parser.len {
    raise parser.err("Unexpected trailing content in JSON5 document")
  }
  value
}
