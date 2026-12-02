/// - **Overlay**: builder-values — YAML 1.2 document parser (block/flow mappings & sequences, quoted & block scalars, comments, anchors) returning `@json.Json`.

///|
/// Namespace for YAML 1.2 document parsing.
pub(all) struct Yaml {}

///|
/// Merges may copy at most this many keys per document (Effect's
/// `maxMergedKeys`): a chain of merge keys grows the result quadratically.
const YAML_MAX_MERGED_KEYS : Int32 = 100_000

///|
priv struct YamlLine {
  indent : Int32
  content : String
  raw : String
  line_no : Int32
}

///|
/// A quote only opens a quoted scalar at the start of a value: at the start of
/// the line or after whitespace or a flow indicator. Elsewhere (`it's`) it is
/// an ordinary character of a plain scalar.
fn yaml_quote_opens(chars : Array[Char], i : Int32) -> Bool {
  if i == 0 {
    return true
  }
  let prev = chars[i - 1]
  prev == ' ' || prev == '\t' || prev == '[' || prev == '{' || prev == ','
}

///|
fn yaml_strip_comment(s : String) -> String {
  let chars = s.to_array()
  let mut quote : Char? = None
  let mut escaped = false
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    match quote {
      Some('"') =>
        if escaped {
          escaped = false
        } else if ch == '\\' {
          escaped = true
        } else if ch == '"' {
          quote = None
        }
      Some('\'') =>
        if ch == '\'' {
          if i + 1 < chars.length() && chars[i + 1] == '\'' {
            i += 2
            continue
          }
          quote = None
        }
      Some(_) => ()
      None =>
        if (ch == '"' || ch == '\'') && yaml_quote_opens(chars, i) {
          quote = Some(ch)
        } else if ch == '#' &&
          (i == 0 || chars[i - 1] == ' ' || chars[i - 1] == '\t') {
          return String::from_array(chars[:i]).trim_end().to_owned()
        }
    }
    i += 1
  }
  s.trim_end().to_owned()
}

///|
fn yaml_find_mapping_colon(s : String) -> Int32 {
  let chars = s.to_array()
  let mut quote : Char? = None
  let mut escaped = false
  let mut flow_depth = 0
  for i in 0..<chars.length() {
    let ch = chars[i]
    match quote {
      Some('"') =>
        if escaped {
          escaped = false
        } else if ch == '\\' {
          escaped = true
        } else if ch == '"' {
          quote = None
        }
      Some('\'') => if ch == '\'' { quote = None }
      Some(_) => ()
      None =>
        if (ch == '"' || ch == '\'') && yaml_quote_opens(chars, i) {
          quote = Some(ch)
        } else if ch == '[' || ch == '{' {
          flow_depth += 1
        } else if ch == ']' || ch == '}' {
          if flow_depth > 0 {
            flow_depth -= 1
          }
        } else if ch == ':' && flow_depth == 0 {
          if i + 1 == chars.length() ||
            chars[i + 1] == ' ' ||
            chars[i + 1] == '\t' {
            return i
          }
        }
    }
  }
  -1
}

///|
/// Read `digits` hex digits at `i` (before `end`); returns the code and the
/// index after the digits.
fn yaml_read_hex_escape(
  chars : Array[Char],
  i : Int32,
  end : Int32,
  digits : Int32,
  line_no : Int32,
) -> (Int32, Int32) raise EncodingError {
  if i + digits > end {
    raise EncodingError::decode(
      module_name="Yaml",
      "Truncated hex escape at line \{line_no}",
      offset=line_no,
    )
  }
  let mut code = 0
  for k in 0..<digits {
    match hex_digit_val(chars[i + k]) {
      Some(d) => code = (code << 4) | d
      None =>
        raise EncodingError::decode(
          module_name="Yaml",
          "Invalid hex digit in escape at line \{line_no}",
          offset=line_no,
        )
    }
  }
  (code, i + digits)
}

///|
fn yaml_parse_double_quoted(
  s : String,
  line_no : Int32,
) -> String raise EncodingError {
  let chars = s.to_array()
  if chars.length() < 2 || chars[0] != '"' || chars[chars.length() - 1] != '"' {
    raise EncodingError::decode(
      module_name="Yaml",
      "Unterminated double-quoted string at line \{line_no}",
      offset=line_no,
    )
  }
  let buf = StringBuilder()
  let mut i = 1
  let end = chars.length() - 1
  while i < end {
    let ch = chars[i]
    if ch == '\\' {
      i += 1
      if i >= end {
        raise EncodingError::decode(
          module_name="Yaml",
          "Unterminated escape in double-quoted string at line \{line_no}",
          offset=line_no,
        )
      }
      let esc = chars[i]
      i += 1
      match esc {
        'n' => buf.write_char('\n')
        'r' => buf.write_char('\r')
        't' => buf.write_char('\t')
        '\\' => buf.write_char('\\')
        '"' => buf.write_char('"')
        '/' => buf.write_char('/')
        'b' => buf.write_char('\u{08}')
        'f' => buf.write_char('\u{0C}')
        '0' => buf.write_char('\u{00}')
        'a' => buf.write_char('\u{07}')
        'v' => buf.write_char('\u{0B}')
        'e' => buf.write_char('\u{1B}')
        ' ' => buf.write_char(' ')
        '\t' => buf.write_char('\t')
        'N' => buf.write_char('\u{85}')
        '_' => buf.write_char('\u{A0}')
        'L' => buf.write_char('\u{2028}')
        'P' => buf.write_char('\u{2029}')
        'x' | 'u' | 'U' => {
          let digits = match esc {
            'x' => 2
            'u' => 4
            _ => 8
          }
          let (code, next) = yaml_read_hex_escape(
            chars, i, end, digits, line_no,
          )
          i = next
          if esc == 'u' && code >= 0xD800 && code <= 0xDBFF {
            // JSON-style surrogate pair \uD83D\uDE00.
            if i + 2 > end || chars[i] != '\\' || chars[i + 1] != 'u' {
              raise EncodingError::decode(
                module_name="Yaml",
                "Unpaired UTF-16 high surrogate at line \{line_no}",
                offset=line_no,
              )
            }
            let (low, after) = yaml_read_hex_escape(
              chars,
              i + 2,
              end,
              4,
              line_no,
            )
            if low < 0xDC00 || low > 0xDFFF {
              raise EncodingError::decode(
                module_name="Yaml",
                "Invalid UTF-16 low surrogate at line \{line_no}",
                offset=line_no,
              )
            }
            i = after
            let combined = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
            match Int32::to_char(combined) {
              Some(c) => buf.write_char(c)
              None =>
                raise EncodingError::decode(
                  module_name="Yaml",
                  "Invalid Unicode scalar value at line \{line_no}",
                  offset=line_no,
                )
            }
          } else {
            match Int32::to_char(code) {
              Some(c) if code < 0xD800 || code > 0xDFFF => buf.write_char(c)
              _ =>
                raise EncodingError::decode(
                  module_name="Yaml",
                  "Invalid Unicode scalar value in escape at line \{line_no}",
                  offset=line_no,
                )
            }
          }
        }
        _ =>
          raise EncodingError::decode(
            module_name="Yaml",
            "Invalid escape sequence '\\\{esc}' in double-quoted string at line \{line_no}",
            offset=line_no,
          )
      }
    } else {
      buf.write_char(ch)
      i += 1
    }
  }
  buf.to_string()
}

///|
fn yaml_parse_single_quoted(
  s : String,
  line_no : Int32,
) -> String raise EncodingError {
  let chars = s.to_array()
  if chars.length() < 2 || chars[0] != '\'' || chars[chars.length() - 1] != '\'' {
    raise EncodingError::decode(
      module_name="Yaml",
      "Unterminated single-quoted string at line \{line_no}",
      offset=line_no,
    )
  }
  let buf = StringBuilder()
  let mut i = 1
  let end = chars.length() - 1
  while i < end {
    if chars[i] == '\'' {
      if i + 1 < end && chars[i + 1] == '\'' {
        buf.write_char('\'')
        i += 2
      } else {
        raise EncodingError::decode(
          module_name="Yaml",
          "Unescaped single quote in single-quoted string at line \{line_no}",
          offset=line_no,
        )
      }
    } else {
      buf.write_char(chars[i])
      i += 1
    }
  }
  buf.to_string()
}

///|
fn yaml_parse_scalar(
  raw : String,
  line_no : Int32,
  anchors : Map[String, @json.Json],
) -> @json.Json raise EncodingError {
  let s = raw.trim().to_owned()
  if s.is_empty() || s == "null" || s == "Null" || s == "NULL" || s == "~" {
    return @json.Json::null()
  }
  if s.has_prefix("*") {
    let name = s[1:].to_owned()
    match anchors.get(name) {
      Some(v) => return v
      None =>
        raise EncodingError::decode(
          module_name="Yaml",
          "Unknown YAML alias '*\{name}' at line \{line_no}",
          offset=line_no,
        )
    }
  }
  if s.has_prefix("\"") {
    return @json.Json::string(yaml_parse_double_quoted(s, line_no))
  }
  if s.has_prefix("'") {
    return @json.Json::string(yaml_parse_single_quoted(s, line_no))
  }
  // Standard core-schema tags: `!!str 123` is the string "123".
  if s.has_prefix("!!") {
    let (tag, rest) = match s.find(" ") {
      Some(i) => (s[2:i].to_owned(), s[i + 1:].trim().to_owned())
      None => (s[2:].to_owned(), "")
    }
    match tag {
      "str" =>
        return if rest.has_prefix("\"") || rest.has_prefix("'") {
          yaml_parse_scalar(rest, line_no, anchors)
        } else {
          @json.Json::string(rest)
        }
      "int" | "float" | "bool" | "null" =>
        return yaml_parse_scalar(rest, line_no, anchors)
      _ => ()
    }
  }
  if s == "true" || s == "True" || s == "TRUE" {
    return @json.Json::boolean(true)
  }
  if s == "false" || s == "False" || s == "FALSE" {
    return @json.Json::boolean(false)
  }
  if s == ".inf" || s == ".Inf" || s == ".INF" || s == "+.inf" {
    return @json.Json::number(1.0 / 0.0)
  }
  if s == "-.inf" || s == "-.Inf" || s == "-.INF" {
    return @json.Json::number(-1.0 / 0.0)
  }
  if s == ".nan" || s == ".NaN" || s == ".NAN" {
    return @json.Json::number(0.0 / 0.0)
  }
  if s.has_prefix("0x") {
    match toml_parse_radix_int(s[2:].to_owned(), 16) {
      Ok(n) => return @json.Json::number(n)
      Err(_) => ()
    }
  }
  if s.has_prefix("0o") {
    match toml_parse_radix_int(s[2:].to_owned(), 8) {
      Ok(n) => return @json.Json::number(n)
      Err(_) => ()
    }
  }
  // Try numeric parsing only if string starts like a number.
  let cs = s.to_array()
  let first = cs[0]
  if first == '-' || first == '+' || (first >= '0' && first <= '9') {
    let num_candidate = if first == '+' { s[1:].to_owned() } else { s }
    // Ensure not a date like 2024-01-01 or version 1.2.3.
    let parsed_opt : Double? = Some(@string.parse_double(num_candidate)) catch {
      _ => None
    }
    match parsed_opt {
      Some(d) => return @json.Json::number(d)
      None => ()
    }
  }
  @json.Json::string(s)
}

///|
fn yaml_parse_key_str(
  raw : String,
  line_no : Int32,
) -> String raise EncodingError {
  let s = raw.trim().to_owned()
  if s.has_prefix("\"") {
    yaml_parse_double_quoted(s, line_no)
  } else if s.has_prefix("'") {
    yaml_parse_single_quoted(s, line_no)
  } else {
    s
  }
}

///|
priv struct YamlFlowParser {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  line_no : Int32
  anchors : Map[String, @json.Json]
  mut depth : Int32
  max_depth : Int32
}

///|
fn YamlFlowParser::skip_ws(self : YamlFlowParser) -> Unit {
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

///|
fn YamlFlowParser::read_quoted(
  self : YamlFlowParser,
  q : Char,
) -> String raise EncodingError {
  let start = self.pos
  self.pos += 1
  let mut escaped = false
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    self.pos += 1
    if q == '"' {
      if escaped {
        escaped = false
      } else if ch == '\\' {
        escaped = true
      } else if ch == '"' {
        let raw = String::from_array(self.chars[start:self.pos])
        return yaml_parse_double_quoted(raw, self.line_no)
      }
    } else if ch == '\'' {
      if self.pos < self.len && self.chars[self.pos] == '\'' {
        self.pos += 1
      } else {
        let raw = String::from_array(self.chars[start:self.pos])
        return yaml_parse_single_quoted(raw, self.line_no)
      }
    }
  }
  raise EncodingError::decode(
    module_name="Yaml",
    "Unterminated quoted string in YAML flow collection at line \{self.line_no}",
    offset=self.line_no,
  )
}

///|
fn YamlFlowParser::parse_value(
  self : YamlFlowParser,
) -> @json.Json raise EncodingError {
  self.skip_ws()
  if self.pos >= self.len {
    return @json.Json::null()
  }
  let ch = self.chars[self.pos]
  if ch == '[' {
    self.parse_sequence()
  } else if ch == '{' {
    self.parse_mapping()
  } else if ch == '"' || ch == '\'' {
    @json.Json::string(self.read_quoted(ch))
  } else {
    let buf = StringBuilder()
    while self.pos < self.len {
      let c = self.chars[self.pos]
      if c == ',' || c == ']' || c == '}' {
        break
      }
      buf.write_char(c)
      self.pos += 1
    }
    yaml_parse_scalar(buf.to_string(), self.line_no, self.anchors)
  }
}

///|
fn YamlFlowParser::parse_sequence(
  self : YamlFlowParser,
) -> @json.Json raise EncodingError {
  self.depth += 1
  if self.depth > self.max_depth {
    raise EncodingError::decode(
      module_name="Yaml",
      "Maximum YAML nesting depth of \{self.max_depth} exceeded at line \{self.line_no}",
      offset=self.line_no,
    )
  }
  self.pos += 1 // '['
  let arr : Array[@json.Json] = []
  self.skip_ws()
  if self.pos < self.len && self.chars[self.pos] == ']' {
    self.pos += 1
    self.depth -= 1
    return @json.Json::array(arr)
  }
  while true {
    self.skip_ws()
    if self.pos >= self.len {
      raise EncodingError::decode(
        module_name="Yaml",
        "Unterminated flow sequence at line \{self.line_no}",
        offset=self.line_no,
      )
    }
    if self.chars[self.pos] == ']' {
      self.pos += 1
      break
    }
    arr.push(self.parse_value())
    self.skip_ws()
    if self.pos < self.len && self.chars[self.pos] == ',' {
      self.pos += 1
    } else if self.pos < self.len && self.chars[self.pos] == ']' {
      self.pos += 1
      break
    } else {
      raise EncodingError::decode(
        module_name="Yaml",
        "Expected ',' or ']' in YAML flow sequence at line \{self.line_no}",
        offset=self.line_no,
      )
    }
  }
  self.depth -= 1
  @json.Json::array(arr)
}

///|
fn YamlFlowParser::parse_mapping(
  self : YamlFlowParser,
) -> @json.Json raise EncodingError {
  self.depth += 1
  if self.depth > self.max_depth {
    raise EncodingError::decode(
      module_name="Yaml",
      "Maximum YAML nesting depth of \{self.max_depth} exceeded at line \{self.line_no}",
      offset=self.line_no,
    )
  }
  self.pos += 1 // '{'
  let map : Map[String, @json.Json] = Map([])
  self.skip_ws()
  if self.pos < self.len && self.chars[self.pos] == '}' {
    self.pos += 1
    self.depth -= 1
    return @json.Json::object(map)
  }
  while true {
    self.skip_ws()
    if self.pos >= self.len {
      raise EncodingError::decode(
        module_name="Yaml",
        "Unterminated flow mapping at line \{self.line_no}",
        offset=self.line_no,
      )
    }
    if self.chars[self.pos] == '}' {
      self.pos += 1
      break
    }
    let key = if self.chars[self.pos] == '"' || self.chars[self.pos] == '\'' {
      self.read_quoted(self.chars[self.pos])
    } else {
      let kbuf = StringBuilder()
      while self.pos < self.len &&
            self.chars[self.pos] != ':' &&
            self.chars[self.pos] != '}' &&
            self.chars[self.pos] != ',' {
        kbuf.write_char(self.chars[self.pos])
        self.pos += 1
      }
      kbuf.to_string().trim().to_owned()
    }
    self.skip_ws()
    let val = if self.pos < self.len && self.chars[self.pos] == ':' {
      self.pos += 1
      self.parse_value()
    } else {
      @json.Json::null()
    }
    if map.contains(key) {
      raise EncodingError::decode(
        module_name="Yaml",
        "Duplicate key '\{key}' at line \{self.line_no}",
        offset=self.line_no,
      )
    }
    map.set(key, val)
    self.skip_ws()
    if self.pos < self.len && self.chars[self.pos] == ',' {
      self.pos += 1
    } else if self.pos < self.len && self.chars[self.pos] == '}' {
      self.pos += 1
      break
    } else {
      raise EncodingError::decode(
        module_name="Yaml",
        "Expected ',' or '}' in YAML flow mapping at line \{self.line_no}",
        offset=self.line_no,
      )
    }
  }
  self.depth -= 1
  @json.Json::object(map)
}

///|
fn yaml_parse_flow(
  text : String,
  line_no : Int32,
  anchors : Map[String, @json.Json],
  initial_depth : Int32,
  max_depth : Int32,
) -> @json.Json raise EncodingError {
  let chars = text.to_array()
  let fp : YamlFlowParser = {
    chars,
    len: chars.length(),
    pos: 0,
    line_no,
    anchors,
    depth: initial_depth,
    max_depth,
  }
  let v = fp.parse_value()
  fp.skip_ws()
  if fp.pos < fp.len {
    raise EncodingError::decode(
      module_name="Yaml",
      "Unexpected trailing characters in YAML flow value at line \{line_no}",
      offset=line_no,
    )
  }
  v
}

///|
fn yaml_extract_anchor(s : String) -> (String?, String) {
  let trimmed = s.trim().to_owned()
  if !trimmed.has_prefix("&") {
    return (None, trimmed)
  }
  let chars = trimmed.to_array()
  let mut i = 1
  while i < chars.length() && chars[i] != ' ' && chars[i] != '\t' {
    i += 1
  }
  let anchor_name = String::from_array(chars[1:i])
  let rest = String::from_array(chars[i:]).trim().to_owned()
  (Some(anchor_name), rest)
}

///|
fn yaml_is_seq_line(content : String) -> Bool {
  content == "-" || content.has_prefix("- ") || content.has_prefix("-\t")
}

///|
priv struct YamlDocParser {
  lines : Array[YamlLine]
  mut idx : Int32
  anchors : Map[String, @json.Json]
  mut depth : Int32
  max_depth : Int32
  /// Keys merge keys may still copy in this document (shared with sub-parsers).
  merge_budget : Ref[Int32]
}

///|
/// Builds one block mapping: explicit keys take precedence over merged keys,
/// earlier merge sources over later ones, and a repeated key fails (as in
/// Effect's `MappingBuilder`).
priv struct YamlMapBuilder {
  map : Map[String, @json.Json]
  /// Keys added by the merge key, which an explicit key may still override.
  merged : Map[String, Bool]
  mut has_merge : Bool
}

///|
fn YamlMapBuilder::new() -> YamlMapBuilder {
  { map: Map([]), merged: Map([]), has_merge: false, }
}

///|
fn YamlMapBuilder::set(
  self : YamlMapBuilder,
  key : String,
  value : @json.Json,
  line_no : Int32,
) -> Unit raise EncodingError {
  if self.map.contains(key) {
    if self.merged.contains(key) {
      self.merged.remove(key)
    } else {
      raise EncodingError::decode(
        module_name="Yaml",
        "Duplicate key '\{key}' at line \{line_no}",
        offset=line_no,
      )
    }
  }
  self.map.set(key, value)
}

///|
fn YamlMapBuilder::merge(
  self : YamlMapBuilder,
  value : @json.Json,
  budget : Ref[Int32],
  line_no : Int32,
) -> Unit raise EncodingError {
  if self.has_merge {
    raise EncodingError::decode(
      module_name="Yaml",
      "Duplicate key '<<' at line \{line_no}",
      offset=line_no,
    )
  }
  self.has_merge = true
  let sources = match value {
    Array(items) => items
    other => [other]
  }
  for source in sources {
    guard source is Object(src) else {
      raise EncodingError::decode(
        module_name="Yaml",
        "Merge key values must be mappings at line \{line_no}",
        offset=line_no,
      )
    }
    budget.val -= src.length()
    if budget.val < 0 {
      raise EncodingError::decode(
        module_name="Yaml",
        "YAML merge keys copy more than \{YAML_MAX_MERGED_KEYS} keys in one document",
        offset=line_no,
      )
    }
    for k, v in src {
      if !self.map.contains(k) {
        self.map.set(k, v)
        self.merged.set(k, true)
      }
    }
  }
}

///|
fn YamlMapBuilder::entry(
  self : YamlMapBuilder,
  is_merge : Bool,
  key : String,
  value : @json.Json,
  budget : Ref[Int32],
  line_no : Int32,
) -> Unit raise EncodingError {
  if is_merge {
    self.merge(value, budget, line_no)
  } else {
    self.set(key, value, line_no)
  }
}

///|
fn YamlDocParser::collect_flow_text(
  self : YamlDocParser,
  initial : String,
  line_no : Int32,
) -> String raise EncodingError {
  let buf = StringBuilder()
  buf.write_string(initial)
  let mut depth = 0
  let count_delta = fn(s : String) -> Int32 {
    let mut d = 0
    let mut q : Char? = None
    let mut esc = false
    for ch in s {
      match q {
        Some('"') =>
          if esc {
            esc = false
          } else if ch == '\\' {
            esc = true
          } else if ch == '"' {
            q = None
          }
        Some('\'') => if ch == '\'' { q = None }
        Some(_) => ()
        None =>
          if ch == '"' || ch == '\'' {
            q = Some(ch)
          } else if ch == '[' || ch == '{' {
            d += 1
          } else if ch == ']' || ch == '}' {
            d -= 1
          }
      }
    }
    d
  }
  depth += count_delta(initial)
  if self.depth + depth > self.max_depth {
    raise EncodingError::decode(
      module_name="Yaml",
      "Maximum YAML nesting depth of \{self.max_depth} exceeded at line \{line_no}",
      offset=line_no,
    )
  }
  while depth > 0 {
    if self.idx >= self.lines.length() {
      raise EncodingError::decode(
        module_name="Yaml",
        "Unterminated multiline flow collection starting at line \{line_no}",
        offset=line_no,
      )
    }
    let next_line = self.lines[self.idx]
    self.idx += 1
    buf.write_char(' ')
    buf.write_string(next_line.content)
    depth += count_delta(next_line.content)
    if self.depth + depth > self.max_depth {
      raise EncodingError::decode(
        module_name="Yaml",
        "Maximum YAML nesting depth of \{self.max_depth} exceeded at line \{next_line.line_no}",
        offset=next_line.line_no,
      )
    }
  }
  buf.to_string()
}

///|
fn yaml_is_blank(s : String) -> Bool {
  for ch in s {
    if ch != ' ' && ch != '\t' {
      return false
    }
  }
  true
}

///|
fn yaml_is_more_indented(s : String) -> Bool {
  s.has_prefix(" ") || s.has_prefix("\t")
}

///|
/// Parse a literal (\`|\`) or folded (\`>\`) block scalar from the raw source
/// lines (so \`#\` and document markers inside it are content), ending at the
/// first non-blank line indented at most \`parent_indent\` or less than the
/// block's own indentation.
fn YamlDocParser::parse_block_scalar(
  self : YamlDocParser,
  header : String,
  parent_indent : Int32,
) -> String {
  let folded = header.has_prefix(">")
  let strip = header.contains("-")
  let keep = header.contains("+")
  let collected : Array[String] = []
  let mut block_indent : Int32? = None
  while self.idx < self.lines.length() {
    let line = self.lines[self.idx]
    if yaml_is_blank(line.raw) {
      let bi = block_indent.unwrap_or(0)
      let raw_chars = line.raw.to_array()
      // Keep spaces beyond the block indentation of an otherwise blank line.
      collected.push(
        if raw_chars.length() > bi && bi > 0 {
          String::from_array(raw_chars[bi:])
        } else {
          ""
        },
      )
      self.idx += 1
      continue
    }
    if line.indent <= parent_indent {
      break
    }
    let bi = match block_indent {
      Some(b) => b
      None => {
        block_indent = Some(line.indent)
        line.indent
      }
    }
    if line.indent < bi {
      break
    }
    let raw_chars = line.raw.to_array()
    collected.push(String::from_array(raw_chars[bi:]))
    self.idx += 1
  }
  // Trailing blank lines only matter for chomping.
  let mut end = collected.length()
  while end > 0 && yaml_is_blank(collected[end - 1]) {
    end -= 1
  }
  let buf = StringBuilder()
  if folded {
    let mut last_text : String? = None
    for i in 0..<end {
      let cur = collected[i]
      if i == 0 {
        buf.write_string(cur)
      } else if cur.is_empty() {
        // Each empty line between text lines becomes one line feed.
        buf.write_char('\n')
      } else if collected[i - 1].is_empty() {
        // Line breaks next to more-indented lines are kept, not folded.
        if last_text is Some(t) &&
          (yaml_is_more_indented(t) || yaml_is_more_indented(cur)) {
          buf.write_char('\n')
        }
        buf.write_string(cur)
      } else if yaml_is_more_indented(collected[i - 1]) ||
        yaml_is_more_indented(cur) {
        buf.write_char('\n')
        buf.write_string(cur)
      } else {
        buf.write_char(' ')
        buf.write_string(cur)
      }
      if !cur.is_empty() {
        last_text = Some(cur)
      }
    }
  } else {
    for i in 0..<end {
      if i > 0 {
        buf.write_char('\n')
      }
      buf.write_string(collected[i])
    }
  }
  if keep {
    for _ in end..<collected.length() {
      buf.write_char('\n')
    }
    if end > 0 {
      buf.write_char('\n')
    }
  } else if !strip && end > 0 {
    buf.write_char('\n')
  }
  buf.to_string()
}

///|
/// Fold the continuation lines of a multi-line plain scalar (lines indented
/// more than \`parent_indent\` that are not \`key: value\` entries).
fn YamlDocParser::fold_plain_continuation(
  self : YamlDocParser,
  first : String,
  parent_indent : Int32,
) -> String {
  let buf = StringBuilder()
  buf.write_string(first)
  let mut pending_newlines = 0
  let mut j = self.idx
  while j < self.lines.length() {
    let line = self.lines[j]
    if line.content.is_empty() {
      // A comment line ends a plain scalar.
      if !yaml_is_blank(line.raw) {
        break
      }
      pending_newlines += 1
      j += 1
      continue
    }
    if line.indent <= parent_indent ||
      yaml_find_mapping_colon(line.content) >= 0 {
      break
    }
    if pending_newlines > 0 {
      for _ in 0..<pending_newlines {
        buf.write_char('\n')
      }
    } else {
      buf.write_char(' ')
    }
    pending_newlines = 0
    buf.write_string(line.content)
    j += 1
    self.idx = j
  }
  buf.to_string()
}

///|
fn yaml_is_plain_start(s : String) -> Bool {
  match s.get_char(0) {
    Some('"' | '\'' | '[' | '{' | '*' | '&' | '!' | '|' | '>' | '%' | '@' | '`') =>
      false
    Some(_) => true
    None => false
  }
}

///|
fn YamlDocParser::parse_inline_or_nested(
  self : YamlDocParser,
  rest : String,
  parent_indent : Int32,
  line_no : Int32,
) -> @json.Json raise EncodingError {
  let (anchor_opt, val_str) = yaml_extract_anchor(rest)
  let result : @json.Json = if val_str.is_empty() {
    self.skip_empty_lines()
    if self.idx < self.lines.length() {
      let next = self.lines[self.idx]
      if next.indent > parent_indent ||
        (next.indent == parent_indent && yaml_is_seq_line(next.content)) {
        self.parse_node(next.indent)
      } else {
        @json.Json::null()
      }
    } else {
      @json.Json::null()
    }
  } else if val_str == "|" ||
    val_str == "|-" ||
    val_str == "|+" ||
    val_str == ">" ||
    val_str == ">-" ||
    val_str == ">+" {
    @json.Json::string(self.parse_block_scalar(val_str, parent_indent))
  } else if val_str.has_prefix("[") || val_str.has_prefix("{") {
    let full = self.collect_flow_text(val_str, line_no)
    yaml_parse_flow(full, line_no, self.anchors, self.depth, self.max_depth)
  } else if yaml_is_plain_start(val_str) {
    let text = self.fold_plain_continuation(val_str, parent_indent)
    // YAML 1.2.2 §7.3.3: `: ` cannot appear in a plain scalar, so
    // `a: b: c` is an error rather than the string "b: c" (as in Effect).
    if yaml_find_mapping_colon(text) >= 0 {
      raise EncodingError::decode(
        module_name="Yaml",
        "Invalid colon in plain scalar at line \{line_no}",
        offset=line_no,
      )
    }
    yaml_parse_scalar(text, line_no, self.anchors)
  } else {
    yaml_parse_scalar(val_str, line_no, self.anchors)
  }
  match anchor_opt {
    Some(name) => self.anchors.set(name, result)
    None => ()
  }
  result
}

///|
fn YamlDocParser::skip_empty_lines(self : YamlDocParser) -> Unit {
  while self.idx < self.lines.length() &&
        self.lines[self.idx].content.is_empty() {
    self.idx += 1
  }
}

///|
fn YamlDocParser::parse_sequence(
  self : YamlDocParser,
  base_indent : Int32,
) -> @json.Json raise EncodingError {
  let items : Array[@json.Json] = []
  while true {
    self.skip_empty_lines()
    if self.idx >= self.lines.length() {
      break
    }
    let line = self.lines[self.idx]
    if line.indent < base_indent || !yaml_is_seq_line(line.content) {
      break
    }
    if line.indent > base_indent {
      break
    }
    self.idx += 1
    let after_dash = if line.content.length() > 1 {
      line.content[1:].trim().to_owned()
    } else {
      ""
    }
    if after_dash.is_empty() {
      self.skip_empty_lines()
      if self.idx < self.lines.length() &&
        self.lines[self.idx].indent > base_indent {
        items.push(self.parse_node(self.lines[self.idx].indent))
      } else {
        items.push(@json.Json::null())
      }
    } else {
      // Check if inline mapping entry like `- name: alice` or nested `- - x`.
      let item_indent = base_indent + 2
      if yaml_is_seq_line(after_dash) {
        // Synthesize virtual line for nested sequence.
        let sub_lines : Array[YamlLine] = [
          {
            indent: item_indent,
            content: after_dash,
            raw: line.raw,
            line_no: line.line_no,
          },
        ]
        while self.idx < self.lines.length() {
          let nl = self.lines[self.idx]
          if nl.content.is_empty() || nl.indent >= item_indent {
            sub_lines.push(nl)
            self.idx += 1
          } else {
            break
          }
        }
        let sub_parser : YamlDocParser = {
          lines: sub_lines,
          idx: 0,
          anchors: self.anchors,
          // The nested sequence's own `parse_node` counts its level.
          depth: self.depth,
          max_depth: self.max_depth,
          merge_budget: self.merge_budget,
        }
        items.push(sub_parser.parse_node(item_indent))
      } else {
        let colon = yaml_find_mapping_colon(after_dash)
        if colon >= 0 &&
          !after_dash.has_prefix("{") &&
          !after_dash.has_prefix("[") {
          let map = YamlMapBuilder::new()
          let ad_chars = after_dash.to_array()
          let raw_key = String::from_array(ad_chars[:colon])
          // Only the plain spelling merges; a quoted "<<" is an ordinary key.
          let is_merge = raw_key.trim() == "<<"
          let key = yaml_parse_key_str(raw_key, line.line_no)
          let rest = String::from_array(ad_chars[colon + 1:]).trim().to_owned()
          let val = self.parse_inline_or_nested(rest, item_indent, line.line_no)
          map.entry(is_merge, key, val, self.merge_budget, line.line_no)
          // Parse additional keys aligned at item_indent (or greater than base_indent).
          self.skip_empty_lines()
          if self.idx < self.lines.length() &&
            self.lines[self.idx].indent > base_indent &&
            !yaml_is_seq_line(self.lines[self.idx].content) {
            let map_indent = self.lines[self.idx].indent
            self.parse_mapping_into(map, map_indent)
          }
          items.push(@json.Json::object(map.map))
        } else {
          items.push(
            self.parse_inline_or_nested(after_dash, base_indent, line.line_no),
          )
        }
      }
    }
  }
  @json.Json::array(items)
}

///|
fn YamlDocParser::parse_mapping_into(
  self : YamlDocParser,
  map : YamlMapBuilder,
  base_indent : Int32,
) -> Unit raise EncodingError {
  while true {
    self.skip_empty_lines()
    if self.idx >= self.lines.length() {
      break
    }
    let line = self.lines[self.idx]
    if line.indent != base_indent {
      break
    }
    if yaml_is_seq_line(line.content) {
      break
    }
    let colon = yaml_find_mapping_colon(line.content)
    if colon < 0 {
      raise EncodingError::decode(
        module_name="Yaml",
        "Expected ':' in YAML mapping at line \{line.line_no}",
        offset=line.line_no,
      )
    }
    self.idx += 1
    let line_chars = line.content.to_array()
    let raw_key = String::from_array(line_chars[:colon])
    // Only the plain spelling merges; a quoted "<<" is an ordinary key.
    let is_merge = raw_key.trim() == "<<"
    let key = yaml_parse_key_str(raw_key, line.line_no)
    let rest = String::from_array(line_chars[colon + 1:]).trim().to_owned()
    let val = self.parse_inline_or_nested(rest, base_indent, line.line_no)
    map.entry(is_merge, key, val, self.merge_budget, line.line_no)
  }
}

///|
fn YamlDocParser::parse_node(
  self : YamlDocParser,
  base_indent : Int32,
) -> @json.Json raise EncodingError {
  self.skip_empty_lines()
  if self.idx >= self.lines.length() {
    return @json.Json::null()
  }
  let line = self.lines[self.idx]
  self.depth += 1
  if self.depth > self.max_depth {
    raise EncodingError::decode(
      module_name="Yaml",
      "Maximum YAML nesting depth of \{self.max_depth} exceeded at line \{line.line_no}",
      offset=line.line_no,
    )
  }
  let res : @json.Json = if yaml_is_seq_line(line.content) {
    self.parse_sequence(base_indent)
  } else if line.content.has_prefix("[") || line.content.has_prefix("{") {
    self.idx += 1
    let full = self.collect_flow_text(line.content, line.line_no)
    // The flow parser counts this collection's level itself.
    yaml_parse_flow(
      full,
      line.line_no,
      self.anchors,
      self.depth - 1,
      self.max_depth,
    )
  } else {
    let colon = yaml_find_mapping_colon(line.content)
    if colon >= 0 {
      let map = YamlMapBuilder::new()
      self.parse_mapping_into(map, base_indent)
      @json.Json::object(map.map)
    } else {
      self.idx += 1
      self.parse_inline_or_nested(line.content, base_indent, line.line_no)
    }
  }
  self.depth -= 1
  res
}

///|
/// Split `input` into raw lines (CR, LF and CRLF breaks), dropping a leading
/// byte-order mark. A final line break does not start another (empty) line.
fn yaml_split_raw_lines(input : StringView) -> Array[String] {
  let text = if input.has_prefix("\u{feff}") {
    input[1:].to_owned()
  } else {
    input.to_owned()
  }
  let raw_lines : Array[String] = []
  let lb = StringBuilder()
  let chars = text.to_array()
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '\r' {
      raw_lines.push(lb.to_string())
      lb.reset()
      if i + 1 < chars.length() && chars[i + 1] == '\n' {
        i += 2
      } else {
        i += 1
      }
    } else if ch == '\n' {
      raw_lines.push(lb.to_string())
      lb.reset()
      i += 1
    } else {
      lb.write_char(ch)
      i += 1
    }
  }
  if !lb.is_empty() {
    raw_lines.push(lb.to_string())
  }
  raw_lines
}

///|
fn yaml_make_line(raw : String, line_no : Int32) -> YamlLine {
  let cs = raw.to_array()
  let mut indent = 0
  while indent < cs.length() && cs[indent] == ' ' {
    indent += 1
  }
  let after_indent = raw[indent:].to_owned()
  let content = yaml_strip_comment(after_indent)
  { indent, content, raw, line_no, }
}

///|
/// Parse the lines of one document (document markers already removed).
fn yaml_parse_lines(
  lines : Array[YamlLine],
  max_depth : Int32,
) -> @json.Json raise EncodingError {
  let parser : YamlDocParser = {
    lines,
    idx: 0,
    anchors: Map([]),
    depth: 0,
    max_depth,
    merge_budget: Ref(YAML_MAX_MERGED_KEYS),
  }
  parser.skip_empty_lines()
  if parser.idx >= parser.lines.length() {
    return @json.Json::null()
  }
  let result = parser.parse_node(parser.lines[parser.idx].indent)
  parser.skip_empty_lines()
  if parser.idx < parser.lines.length() {
    let line = parser.lines[parser.idx]
    raise EncodingError::decode(
      module_name="Yaml",
      "Unexpected content at line \{line.line_no} (unsupported or mis-indented YAML)",
      offset=line.line_no,
    )
  }
  result
}

///|
/// Parse a single YAML 1.2 document into `@json.Json`.
///
/// Empty or comment-only input parses to `null`. A stream holding more than
/// one document fails with an `EncodingError` pointing to
/// `Yaml::parse_all`, as Effect's `Yaml.parse` does; a `%YAML 1.2`
/// directive and `---`/`...` markers around the single document are
/// accepted. Repeated mapping keys, `: ` inside a plain scalar
/// (`a: b: c`), merge values that are not mappings, and merges copying more
/// than 100,000 keys per document fail too.
///
/// `max_depth` (default `ENCODING_DEFAULT_MAX_DEPTH`, 256)
/// bounds the combined block and flow collection nesting; deeper input fails
/// with an `EncodingError` instead of exhausting the stack.
pub fn Yaml::parse(
  input : StringView,
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
) -> @json.Json raise EncodingError {
  let docs = yaml_parse_stream(input, max_depth, true)
  if docs.is_empty() {
    @json.Json::null()
  } else {
    docs[0]
  }
}

///|
/// Classify a raw line as a document marker (YAML 1.2.2 §9.1: `---` or `...`
/// at column 0, followed by white space or the end of the line). Returns
/// whether it starts a document and the text after the marker.
fn yaml_document_marker(raw : String) -> (Bool, String)? {
  let is_start = raw.has_prefix("---")
  if !is_start && !raw.has_prefix("...") {
    return None
  }
  if raw.length() > 3 {
    let next = raw.at(3)
    if next != (' ' : Char).to_int().to_uint16() &&
      next != ('\t' : Char).to_int().to_uint16() {
      return None
    }
  }
  Some((is_start, raw[3:].to_owned()))
}

///|
/// Parse a YAML stream into one `@json.Json` value per document.
///
/// Documents are separated by `---` and `...` markers at the start of a
/// line; content may follow `---` on the same line (`--- text`). An empty
/// explicit document parses to `null`, and input holding no documents (empty,
/// blank or comment-only) parses to an empty array. Anchors are scoped to the
/// document that defines them. A document may be preceded by a `%YAML 1.2`
/// directive, which must be followed by `---`; other YAML versions and other
/// directives (such as `%TAG`) fail. Each document is parsed like
/// `Yaml::parse` (`max_depth` applies to each document). Mirrors Effect's
/// `Yaml.parseAll`.
pub fn Yaml::parse_all(
  input : StringView,
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
) -> Array[@json.Json] raise EncodingError {
  yaml_parse_stream(input, max_depth, false)
}

///|
/// Fail when `single` is set and a second document starts at `line_no`.
fn yaml_check_single(
  single : Bool,
  parsed : Int32,
  line_no : Int32,
) -> Unit raise EncodingError {
  if single && parsed >= 1 {
    raise EncodingError::decode(
      module_name="Yaml",
      "Expected a single YAML document at line \{line_no}, use Yaml::parse_all to parse a document stream",
      offset=line_no,
    )
  }
}

///|
/// Split a YAML stream into documents and parse each one. With `single`,
/// fail as soon as a second document starts (Effect's `parseStream(1)`).
fn yaml_parse_stream(
  input : StringView,
  max_depth : Int32,
  single : Bool,
) -> Array[@json.Json] raise EncodingError {
  let raw_lines = yaml_split_raw_lines(input)
  let docs : Array[@json.Json] = []
  let mut cur : Array[YamlLine] = []
  let mut in_doc = false
  let mut directive_line : Int32? = None
  for idx in 0..<raw_lines.length() {
    let raw = raw_lines[idx]
    let line_no = idx + 1
    match yaml_document_marker(raw) {
      Some((true, rest)) => {
        if in_doc {
          docs.push(yaml_parse_lines(cur, max_depth))
        }
        yaml_check_single(single, docs.length(), line_no)
        cur = []
        in_doc = true
        directive_line = None
        let content = yaml_strip_comment(rest.trim().to_owned())
        if !content.is_empty() {
          cur.push({ indent: 0, content, raw: content, line_no, })
        }
        continue
      }
      Some((false, rest)) => {
        if !yaml_strip_comment(rest.trim().to_owned()).is_empty() {
          raise EncodingError::decode(
            module_name="Yaml",
            "Unexpected content after the document end marker at line \{line_no}",
            offset=line_no,
          )
        }
        if directive_line is Some(dl) {
          raise EncodingError::decode(
            module_name="Yaml",
            "A YAML directive must be followed by '---' at line \{dl}",
            offset=dl,
          )
        }
        if in_doc {
          docs.push(yaml_parse_lines(cur, max_depth))
          cur = []
          in_doc = false
        }
        continue
      }
      None => ()
    }
    let line = yaml_make_line(raw, line_no)
    if in_doc {
      cur.push(line)
      continue
    }
    if line.content.is_empty() {
      continue
    }
    if line.indent == 0 && line.content.has_prefix("%") {
      let parts : Array[String] = []
      for part in line.content.split(" ") {
        let p = part.trim().to_owned()
        if !p.is_empty() {
          parts.push(p)
        }
      }
      if parts.length() == 2 &&
        parts[0] == "%YAML" &&
        parts[1] == "1.2" &&
        directive_line is None {
        directive_line = Some(line_no)
        continue
      }
      raise EncodingError::decode(
        module_name="Yaml",
        "Unsupported YAML directive '\{line.content}' at line \{line_no} (only %YAML 1.2 is supported)",
        offset=line_no,
      )
    }
    if directive_line is Some(dl) {
      raise EncodingError::decode(
        module_name="Yaml",
        "A YAML directive must be followed by '---' at line \{dl}",
        offset=dl,
      )
    }
    yaml_check_single(single, docs.length(), line_no)
    in_doc = true
    cur.push(line)
  }
  if directive_line is Some(dl) {
    raise EncodingError::decode(
      module_name="Yaml",
      "A YAML directive must be followed by '---' at line \{dl}",
      offset=dl,
    )
  }
  if in_doc {
    docs.push(yaml_parse_lines(cur, max_depth))
  }
  docs
}

// ---------------------------------------------------------------------------
// Printing
// ---------------------------------------------------------------------------

///|
/// YAML 1.2.2 §7.4.2 limits an implicit key to 1024 characters, quotes included.
const YAML_IMPLICIT_KEY_LIMIT : Int32 = 1024

///|
priv enum YamlPathSegment {
  Key(String)
  Index(Int32)
}

///|
priv struct YamlPrinter {
  lines : Array[String]
  step : Int32
  root : String
  trail : Array[YamlPathSegment]
  mut depth : Int32
}

///|
fn yaml_is_identifier(key : String) -> Bool {
  if key.is_empty() {
    return false
  }
  let mut first = true
  for ch in key {
    let alpha = (ch >= 'A' && ch <= 'Z') ||
      (ch >= 'a' && ch <= 'z') ||
      ch == '_' ||
      ch == '$'
    if first {
      if !alpha {
        return false
      }
      first = false
    } else if !alpha && !(ch >= '0' && ch <= '9') {
      return false
    }
  }
  true
}

///|
fn YamlPrinter::path(self : YamlPrinter) -> String {
  let buf = StringBuilder()
  buf.write_string(self.root)
  for seg in self.trail {
    match seg {
      Index(i) => buf.write_string("[\{i}]")
      Key(k) =>
        if yaml_is_identifier(k) {
          buf.write_char('.')
          buf.write_string(k)
        } else {
          buf.write_char('[')
          buf.write_string(@json.Json::string(k).stringify())
          buf.write_char(']')
        }
    }
  }
  buf.to_string()
}

///|
fn YamlPrinter::fail(self : YamlPrinter, message : String) -> EncodingError {
  EncodingError::encode(module_name="Yaml", "\{message} at \{self.path()}")
}

///|
fn yaml_pad(width : Int32) -> String {
  " ".repeat(width)
}

///|
fn YamlPrinter::line(
  self : YamlPrinter,
  indentation : Int32,
  prefix : String,
  text : String,
) -> Unit {
  let content = if prefix.is_empty() {
    text
  } else if text.is_empty() {
    prefix
  } else {
    prefix + " " + text
  }
  self.lines.push(
    if indentation == 0 {
      content
    } else {
      yaml_pad(indentation) + content
    },
  )
}

///|
/// YAML 1.2 non-printables (§5.1), the BOM (§5.4) and the YAML 1.1 line and
/// paragraph separators.
fn yaml_is_non_printable_code(code : Int32) -> Bool {
  (code < 0x20 && code != 0x09 && code != 0x0a && code != 0x0d) ||
  (code >= 0x7f && code <= 0x9f) ||
  code == 0x2028 ||
  code == 0x2029 ||
  code == 0xfeff ||
  code == 0xfffe ||
  code == 0xffff
}

///|
/// Whether `text` holds a non-printable code unit or a lone surrogate.
fn yaml_has_non_printable(text : String) -> Bool {
  let n = text.length()
  let mut i = 0
  while i < n {
    let code = text.at(i).to_int()
    if yaml_is_non_printable_code(code) {
      return true
    }
    if code >= 0xd800 && code <= 0xdfff {
      let next = if i + 1 < n { text.at(i + 1).to_int() } else { -1 }
      if code > 0xdbff || !(next >= 0xdc00 && next <= 0xdfff) {
        return true
      }
      i += 1
    }
    i += 1
  }
  false
}

///|
/// A code unit JavaScript's `\s` matches.
fn yaml_is_space_code(code : Int32) -> Bool {
  code == 0x20 ||
  (code >= 0x09 && code <= 0x0d) ||
  code == 0xa0 ||
  code == 0x1680 ||
  (code >= 0x2000 && code <= 0x200a) ||
  code == 0x2028 ||
  code == 0x2029 ||
  code == 0x202f ||
  code == 0x205f ||
  code == 0x3000 ||
  code == 0xfeff
}

///|
fn yaml_js_trim_differs(text : String) -> Bool {
  let n = text.length()
  n > 0 &&
  (
    yaml_is_space_code(text.at(0).to_int()) ||
    yaml_is_space_code(text.at(n - 1).to_int())
  )
}

///|
fn yaml_all_in(
  chars : ArrayView[Char],
  from : Int32,
  to : Int32,
  pred : (Char) -> Bool,
) -> Bool {
  if from >= to {
    return false
  }
  for i in from..<to {
    if !pred(chars[i]) {
      return false
    }
  }
  true
}

///|
fn yaml_is_dec(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn yaml_is_hex_char(ch : Char) -> Bool {
  (ch >= '0' && ch <= '9') ||
  (ch >= 'a' && ch <= 'f') ||
  (ch >= 'A' && ch <= 'F')
}

///|
fn yaml_is_oct(ch : Char) -> Bool {
  ch >= '0' && ch <= '7'
}

///|
/// `[-+]?(?:\.[0-9]+|[0-9]+(?:\.[0-9]*)?)(?:[eE][-+]?[0-9]+)?` over `chars`,
/// which also covers the integer form `[-+]?[0-9]+`.
fn yaml_matches_decimal(chars : ArrayView[Char]) -> Bool {
  let n = chars.length()
  let mut i = 0
  if i < n && (chars[i] == '-' || chars[i] == '+') {
    i += 1
  }
  let int_start = i
  while i < n && yaml_is_dec(chars[i]) {
    i += 1
  }
  let int_digits = i - int_start
  if i < n && chars[i] == '.' {
    i += 1
    let frac_start = i
    while i < n && yaml_is_dec(chars[i]) {
      i += 1
    }
    if int_digits == 0 && i == frac_start {
      return false
    }
  } else if int_digits == 0 {
    return false
  }
  if i < n && (chars[i] == 'e' || chars[i] == 'E') {
    i += 1
    if i < n && (chars[i] == '-' || chars[i] == '+') {
      i += 1
    }
    let exp_start = i
    while i < n && yaml_is_dec(chars[i]) {
      i += 1
    }
    if i == exp_start {
      return false
    }
  }
  i == n
}

///|
/// Whether the YAML 1.2 core schema (§10.3.2) resolves the plain scalar
/// `text` to something other than a string.
fn yaml_core_non_string(text : String) -> Bool {
  if text.is_empty() {
    return true
  }
  match text {
    "null" | "Null" | "NULL" | "~" => return true
    "true" | "True" | "TRUE" | "false" | "False" | "FALSE" => return true
    ".nan" | ".NaN" | ".NAN" => return true
    _ => ()
  }
  let chars = text.to_array()
  let n = chars.length()
  if n > 2 &&
    chars[0] == '0' &&
    chars[1] == 'o' &&
    yaml_all_in(chars[:], 2, n, yaml_is_oct) {
    return true
  }
  if n > 2 &&
    chars[0] == '0' &&
    chars[1] == 'x' &&
    yaml_all_in(chars[:], 2, n, yaml_is_hex_char) {
    return true
  }
  let unsigned = if n > 0 && (chars[0] == '-' || chars[0] == '+') {
    text[1:].to_owned()
  } else {
    text
  }
  if unsigned == ".inf" || unsigned == ".Inf" || unsigned == ".INF" {
    return true
  }
  yaml_matches_decimal(chars[:])
}

///|
fn yaml_ascii_lower(text : String) -> String {
  let buf = StringBuilder()
  for ch in text {
    buf.write_char(
      if ch >= 'A' && ch <= 'Z' {
        (ch.to_int() + 32).unsafe_to_char()
      } else {
        ch
      },
    )
  }
  buf.to_string()
}

///|
/// `^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:(?:[Tt]|[ \t]+)[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]*)?(?:[ \t]*(?:Z|[-+][0-9]{1,2}(?::[0-9]{2})?))?)?$`
fn yaml_is_lenient_timestamp(chars : ArrayView[Char]) -> Bool {
  let n = chars.length()
  let digits = fn(from : Int32, count : Int32) -> Bool {
    from + count <= n && yaml_all_in(chars, from, from + count, yaml_is_dec)
  }
  if !(digits(0, 4) &&
    n > 4 &&
    chars[4] == '-' &&
    digits(5, 2) &&
    n > 7 &&
    chars[7] == '-' &&
    digits(8, 2)) {
    return false
  }
  let mut i = 10
  if i == n {
    return true
  }
  if chars[i] == 'T' || chars[i] == 't' {
    i += 1
  } else if chars[i] == ' ' || chars[i] == '\t' {
    while i < n && (chars[i] == ' ' || chars[i] == '\t') {
      i += 1
    }
  } else {
    return false
  }
  if !(digits(i, 2) &&
    i + 2 < n &&
    chars[i + 2] == ':' &&
    digits(i + 3, 2) &&
    i + 5 < n &&
    chars[i + 5] == ':' &&
    digits(i + 6, 2)) {
    return false
  }
  i += 8
  if i < n && chars[i] == '.' {
    i += 1
    while i < n && yaml_is_dec(chars[i]) {
      i += 1
    }
  }
  while i < n && (chars[i] == ' ' || chars[i] == '\t') {
    i += 1
  }
  if i == n {
    return true
  }
  if chars[i] == 'Z' {
    return i + 1 == n
  }
  if chars[i] != '-' && chars[i] != '+' {
    return false
  }
  i += 1
  let hour_start = i
  while i < n && i - hour_start < 2 && yaml_is_dec(chars[i]) {
    i += 1
  }
  if i == hour_start {
    return false
  }
  if i == n {
    return true
  }
  chars[i] == ':' && digits(i + 1, 2) && i + 3 == n
}

///|
/// The closed list of spellings YAML 1.1 readers take for non-strings: any
/// letter case of `null`, `~`, booleans (`y`/`n`/`yes`/`no`/`on`/`off`),
/// non-finite numbers, numbers with `_` separators or base prefixes, and
/// dates/times.
fn yaml_is_lenient_non_string(text : String) -> Bool {
  let lower = yaml_ascii_lower(text)
  match lower {
    "null" | "~" | "true" | "false" | "y" | "n" | "yes" | "no" | "on" | "off" =>
      return true
    ".inf" | "+.inf" | "-.inf" | ".nan" => return true
    _ => ()
  }
  if yaml_is_lenient_timestamp(text.to_array()[:]) {
    return true
  }
  let cleaned = StringBuilder()
  for ch in lower {
    if ch != '_' {
      cleaned.write_char(ch)
    }
  }
  let chars = cleaned.to_string().to_array()
  let n = chars.length()
  let mut i = 0
  if i < n && (chars[i] == '-' || chars[i] == '+') {
    i += 1
  }
  if i + 2 < n && chars[i] == '0' && chars[i + 1] == 'x' {
    return yaml_all_in(chars[:], i + 2, n, yaml_is_hex_char)
  }
  if i + 2 < n && chars[i] == '0' && chars[i + 1] == 'o' {
    return yaml_all_in(chars[:], i + 2, n, yaml_is_oct)
  }
  yaml_matches_decimal(chars[:])
}

///|
/// Whether `text` may be printed as a plain scalar that `Yaml::parse` reads
/// back as the same string. Follows Effect's printer, plus the extra
/// restrictions of this line-oriented parser (flow brackets and quotes that
/// would open a quoted scalar are always quoted).
fn yaml_is_plain_safe(text : String) -> Bool {
  if text.is_empty() || yaml_js_trim_differs(text) {
    return false
  }
  match text.get_char(0) {
    Some(
      ','
      | '['
      | ']'
      | '{'
      | '}'
      | '#'
      | '&'
      | '*'
      | '!'
      | '|'
      | '>'
      | '\''
      | '"'
      | '%'
      | '@'
      | '`',
    ) => return false
    Some('-' | '?' | ':') =>
      if text.length() == 1 || yaml_is_space_code(text.at(1).to_int()) {
        return false
      }
    _ => ()
  }
  if text.has_prefix("---") ||
    text.has_prefix("...") ||
    yaml_has_non_printable(text) {
    return false
  }
  let n = text.length()
  for i in 0..<n {
    let code = text.at(i).to_int()
    if code == 0x09 || code == 0x0a || code == 0x0d {
      return false
    }
    if code == 0x3a {
      if i + 1 == n || yaml_is_space_code(text.at(i + 1).to_int()) {
        return false
      }
    } else if code == 0x23 &&
      i > 0 &&
      yaml_is_space_code(text.at(i - 1).to_int()) {
      return false
    } else if code == 0x5b || code == 0x5d || code == 0x7b || code == 0x7d {
      return false
    } else if (code == 0x22 || code == 0x27) &&
      i > 0 &&
      yaml_is_space_code(text.at(i - 1).to_int()) {
      return false
    }
  }
  if yaml_core_non_string(text) || yaml_is_lenient_non_string(text) {
    return false
  }
  // Belt and braces: the scalar resolver of this parser must agree.
  let back = yaml_parse_scalar(text, 0, Map([])) catch { _ => return false }
  back == @json.Json::string(text)
}

///|
fn yaml_escape_code(code : Int32) -> String {
  let hex : FixedArray[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let buf = StringBuilder()
  let shifts : Array[Int32] = if code < 0x100 {
    buf.write_string("\\x")
    [4, 0]
  } else {
    buf.write_string("\\u")
    [12, 8, 4, 0]
  }
  for shift in shifts {
    buf.write_char(hex[(code >> shift) & 15])
  }
  buf.to_string()
}

///|
fn yaml_double_quote(text : String) -> String {
  let buf = StringBuilder()
  buf.write_char('"')
  let n = text.length()
  let mut i = 0
  while i < n {
    let code = text.at(i).to_int()
    if code >= 0xd800 && code <= 0xdbff && i + 1 < n {
      let next = text.at(i + 1).to_int()
      if next >= 0xdc00 && next <= 0xdfff {
        buf.write_char(text.get_char(i).unwrap())
        i += 2
        continue
      }
    }
    match code {
      0x00 => buf.write_string("\\0")
      0x07 => buf.write_string("\\a")
      0x08 => buf.write_string("\\b")
      0x09 => buf.write_string("\\t")
      0x0a => buf.write_string("\\n")
      0x0b => buf.write_string("\\v")
      0x0c => buf.write_string("\\f")
      0x0d => buf.write_string("\\r")
      0x1b => buf.write_string("\\e")
      0x22 => buf.write_string("\\\"")
      0x5c => buf.write_string("\\\\")
      0x85 => buf.write_string("\\N")
      0x2028 => buf.write_string("\\L")
      0x2029 => buf.write_string("\\P")
      _ =>
        if code < 0x20 ||
          (code >= 0x7f && code <= 0x9f) ||
          (code >= 0xd800 && code <= 0xdfff) ||
          code == 0xfeff ||
          code == 0xfffe ||
          code == 0xffff {
          buf.write_string(yaml_escape_code(code))
        } else {
          buf.write_char(code.unsafe_to_char())
        }
    }
    i += 1
  }
  buf.write_char('"')
  buf.to_string()
}

///|
fn yaml_print_single_line(text : String) -> String {
  if yaml_is_plain_safe(text) {
    text
  } else {
    yaml_double_quote(text)
  }
}

///|
fn yaml_print_number(value : Double, repr : String?) -> String {
  if value.is_nan() {
    return ".nan"
  }
  if value.is_pos_inf() {
    return ".inf"
  }
  if value.is_neg_inf() {
    return "-.inf"
  }
  if value == 0.0 && 1.0 / value < 0.0 {
    return "-0.0"
  }
  match repr {
    Some(r) if yaml_matches_decimal(r.to_array()[:]) => r
    _ => @json.Json::number(value).stringify()
  }
}

///|
/// The header and lines of a literal block scalar for `text`, when its lines
/// need no escaping or surrounding-whitespace preservation.
fn yaml_literal_block(text : String) -> (String, Array[String])? {
  let mut end = text.length()
  while end > 0 && text.at(end - 1) == ('\n' : Char).to_int().to_uint16() {
    end -= 1
  }
  let body = text[:end].to_owned()
  if body.is_empty() || body.contains("\r") || yaml_has_non_printable(body) {
    return None
  }
  let lines : Array[String] = []
  for part in body.split("\n") {
    let line = part.to_owned()
    if yaml_js_trim_differs(line) {
      return None
    }
    lines.push(line)
  }
  let trailing = text.length() - end
  for _ in 1..<trailing {
    lines.push("")
  }
  let header = if trailing == 0 {
    "|-"
  } else if trailing == 1 {
    "|"
  } else {
    "|+"
  }
  Some((header, lines))
}

///|
fn YamlPrinter::print_key(
  self : YamlPrinter,
  key : String,
) -> String raise EncodingError {
  let printed = if key == "<<" {
    yaml_double_quote(key)
  } else {
    yaml_print_single_line(key)
  }
  if printed.length() > YAML_IMPLICIT_KEY_LIMIT {
    raise self.fail(
      "Cannot print a mapping key of \{printed.length()} characters (implicit keys are limited to \{YAML_IMPLICIT_KEY_LIMIT})",
    )
  }
  printed
}

///|
fn YamlPrinter::scalar(
  self : YamlPrinter,
  text : String,
  indentation : Int32,
  prefix : String,
) -> Unit {
  let block = if text.contains("\n") { yaml_literal_block(text) } else { None }
  match block {
    None => self.line(indentation, prefix, yaml_print_single_line(text))
    Some((header, lines)) => {
      self.line(indentation, prefix, header)
      let pad = yaml_pad(indentation + self.step)
      for line in lines {
        self.lines.push(if line.is_empty() { "" } else { pad + line })
      }
    }
  }
}

///|
fn YamlPrinter::node(
  self : YamlPrinter,
  value : @json.Json,
  indentation : Int32,
  prefix : String,
) -> Unit raise EncodingError {
  match value {
    Null => self.line(indentation, prefix, "null")
    True => self.line(indentation, prefix, "true")
    False => self.line(indentation, prefix, "false")
    Number(d, repr~) =>
      self.line(indentation, prefix, yaml_print_number(d, repr))
    String(s) => self.scalar(s, indentation, prefix)
    Array(_) | Object(_) => {
      // Count empty collections too, matching `parse` and bounding recursion.
      if self.depth >= ENCODING_DEFAULT_MAX_DEPTH {
        raise self.fail(
          "YAML collections exceed the maximum nesting depth of \{ENCODING_DEFAULT_MAX_DEPTH}",
        )
      }
      self.depth += 1
      self.collection(value, indentation, prefix)
      self.depth -= 1
    }
  }
}

///|
fn YamlPrinter::collection(
  self : YamlPrinter,
  value : @json.Json,
  indentation : Int32,
  prefix : String,
) -> Unit raise EncodingError {
  match value {
    Array(items) => {
      if items.is_empty() {
        self.line(indentation, prefix, "[]")
        return
      }
      let column = if prefix.is_empty() {
        indentation
      } else {
        indentation + self.step
      }
      if !prefix.is_empty() {
        self.line(indentation, prefix, "")
      }
      for i, item in items {
        self.trail.push(Index(i))
        self.node(item, column, "-")
        ignore(self.trail.pop())
      }
    }
    Object(map) => {
      // A mapping starts on the line of its sequence dash and continues two
      // columns in, aligned with its first key.
      let item = prefix == "-"
      let column = if prefix.is_empty() {
        indentation
      } else if item {
        indentation + 2
      } else {
        indentation + self.step
      }
      let start = self.lines.length()
      for key, entry in map {
        if self.lines.length() == start && !item && !prefix.is_empty() {
          self.line(indentation, prefix, "")
        }
        let printed = self.print_key(key)
        self.trail.push(Key(key))
        self.node(entry, column, printed + ":")
        ignore(self.trail.pop())
      }
      if self.lines.length() == start {
        self.line(indentation, prefix, "{}")
        return
      }
      if item {
        let first = self.lines[start]
        self.lines[start] = yaml_pad(indentation) +
          "- " +
          first[column:].to_owned()
      }
    }
    _ => self.node(value, indentation, prefix)
  }
}

///|
fn yaml_indent_step(indent : Int32) -> Int32 raise EncodingError {
  if indent < 1 {
    raise EncodingError::encode(
      module_name="Yaml",
      "Indent must be a positive integer, got \{indent}",
    )
  }
  indent
}

///|
fn yaml_print_document(
  value : @json.Json,
  root : String,
  step : Int32,
) -> String raise EncodingError {
  let printer : YamlPrinter = { lines: [], step, root, trail: [], depth: 0, }
  printer.node(value, 0, "")
  let buf = StringBuilder()
  for line in printer.lines {
    buf.write_string(line)
    buf.write_char('\n')
  }
  buf.to_string()
}

///|
/// Print a `@json.Json` value as a block-style YAML document that
/// `Yaml::parse` reads back unchanged.
///
/// Collections print in block style with keys in insertion order, empty ones
/// as `{}` and `[]`, nested `indent` spaces per level (default 2; must be
/// positive). Strings print plain when `Yaml::parse` would read them back
/// unchanged and double-quoted otherwise, so `"true"`, `"1"`, `"a: b"` and
/// the merge key `"<<"` stay strings; YAML 1.1 spellings such as `yes`, `on`,
/// `1_000` and dates are quoted too. Multiline strings print as literal block
/// scalars when their lines have no surrounding whitespace, and non-printable
/// characters are escaped. Non-finite numbers print as `.inf`, `-.inf` and
/// `.nan`. Output ends with a line break. Comments and formatting are not
/// retained. Fails with an `Encode` `EncodingError` naming the value's path
/// (such as `value.servers[0]`) for nesting beyond the parser's depth limit
/// (empty collections included) and for implicit keys longer than 1024
/// characters. Mirrors Effect's `Yaml.stringify`.
pub fn Yaml::stringify(
  value : @json.Json,
  indent~ : Int32 = 2,
) -> String raise EncodingError {
  yaml_print_document(value, "value", yaml_indent_step(indent))
}

///|
/// Print `values` as a stream of YAML documents separated by `---`.
///
/// Each value is printed with the rules of `Yaml::stringify`, and an empty
/// view prints as an empty string. A value that cannot be printed fails with
/// an `EncodingError` whose path starts with the document index, such as
/// `value[1].id`. `Yaml::parse_all` reads the output back unchanged. Mirrors
/// Effect's `Yaml.stringifyAll`.
pub fn Yaml::stringify_all(
  values : ArrayView[@json.Json],
  indent~ : Int32 = 2,
) -> String raise EncodingError {
  let step = yaml_indent_step(indent)
  let buf = StringBuilder()
  for i, value in values {
    if i > 0 {
      buf.write_string("---\n")
    }
    buf.write_string(yaml_print_document(value, "value[\{i}]", step))
  }
  buf.to_string()
}
