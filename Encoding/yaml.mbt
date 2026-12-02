/// - **Overlay**: builder-values — YAML 1.2 document parser (block/flow mappings & sequences, quoted & block scalars, comments, anchors) returning `@json.Json`.

///|
/// Namespace for YAML 1.2 document parsing.
pub(all) struct Yaml {}

///|
const YAML_MAX_DEPTH : Int32 = 256

///|
priv struct YamlLine {
  indent : Int32
  content : String
  raw : String
  line_no : Int32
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
        if ch == '"' || ch == '\'' {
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
        if ch == '"' || ch == '\'' {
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
        'u' => {
          if i + 4 > end {
            raise EncodingError::decode(
              module_name="Yaml",
              "Truncated \\u escape at line \{line_no}",
              offset=line_no,
            )
          }
          let mut code = 0
          for _ in 0..<4 {
            match hex_digit_val(chars[i]) {
              Some(d) => {
                code = (code << 4) | d
                i += 1
              }
              None =>
                raise EncodingError::decode(
                  module_name="Yaml",
                  "Invalid hex digit in \\u escape at line \{line_no}",
                  offset=line_no,
                )
            }
          }
          if code >= 0xD800 && code <= 0xDBFF {
            if i + 6 > end || chars[i] != '\\' || chars[i + 1] != 'u' {
              raise EncodingError::decode(
                module_name="Yaml",
                "Unpaired UTF-16 high surrogate at line \{line_no}",
                offset=line_no,
              )
            }
            i += 2
            let mut low = 0
            for _ in 0..<4 {
              match hex_digit_val(chars[i]) {
                Some(d) => {
                  low = (low << 4) | d
                  i += 1
                }
                None =>
                  raise EncodingError::decode(
                    module_name="Yaml",
                    "Invalid hex digit in \\u surrogate escape at line \{line_no}",
                    offset=line_no,
                  )
              }
            }
            if low < 0xDC00 || low > 0xDFFF {
              raise EncodingError::decode(
                module_name="Yaml",
                "Invalid UTF-16 low surrogate at line \{line_no}",
                offset=line_no,
              )
            }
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
          } else if code >= 0xDC00 && code <= 0xDFFF {
            raise EncodingError::decode(
              module_name="Yaml",
              "Unpaired UTF-16 low surrogate at line \{line_no}",
              offset=line_no,
            )
          } else {
            match Int32::to_char(code) {
              Some(c) => buf.write_char(c)
              None =>
                raise EncodingError::decode(
                  module_name="Yaml",
                  "Invalid Unicode scalar value at line \{line_no}",
                  offset=line_no,
                )
            }
          }
        }
        _ => buf.write_char(esc)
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
  if self.depth > YAML_MAX_DEPTH {
    raise EncodingError::decode(
      module_name="Yaml",
      "Maximum YAML nesting depth of \{YAML_MAX_DEPTH} exceeded at line \{self.line_no}",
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
  if self.depth > YAML_MAX_DEPTH {
    raise EncodingError::decode(
      module_name="Yaml",
      "Maximum YAML nesting depth of \{YAML_MAX_DEPTH} exceeded at line \{self.line_no}",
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
) -> @json.Json raise EncodingError {
  let chars = text.to_array()
  let fp : YamlFlowParser = {
    chars,
    len: chars.length(),
    pos: 0,
    line_no,
    anchors,
    depth: initial_depth,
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
  if self.depth + depth > YAML_MAX_DEPTH {
    raise EncodingError::decode(
      module_name="Yaml",
      "Maximum YAML nesting depth of \{YAML_MAX_DEPTH} exceeded at line \{line_no}",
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
    if self.depth + depth > YAML_MAX_DEPTH {
      raise EncodingError::decode(
        module_name="Yaml",
        "Maximum YAML nesting depth of \{YAML_MAX_DEPTH} exceeded at line \{next_line.line_no}",
        offset=next_line.line_no,
      )
    }
  }
  buf.to_string()
}

///|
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
    if line.content.is_empty() {
      collected.push("")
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
    let raw_chars = line.raw.to_array()
    let slice_start = if bi <= raw_chars.length() {
      bi
    } else {
      raw_chars.length()
    }
    collected.push(String::from_array(raw_chars[slice_start:]))
    self.idx += 1
  }
  // Trim trailing empty lines for chomping.
  let mut end = collected.length()
  while end > 0 && collected[end - 1].is_empty() {
    end -= 1
  }
  let buf = StringBuilder()
  if folded {
    for i in 0..<end {
      if i > 0 {
        if collected[i].is_empty() || collected[i - 1].is_empty() {
          buf.write_char('\n')
        } else {
          buf.write_char(' ')
        }
      }
      buf.write_string(collected[i])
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
    yaml_parse_flow(full, line_no, self.anchors, self.depth)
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
          depth: self.depth + 1,
        }
        items.push(sub_parser.parse_node(item_indent))
      } else {
        let colon = yaml_find_mapping_colon(after_dash)
        if colon >= 0 &&
          !after_dash.has_prefix("{") &&
          !after_dash.has_prefix("[") {
          let map : Map[String, @json.Json] = Map([])
          let ad_chars = after_dash.to_array()
          let key = yaml_parse_key_str(
            String::from_array(ad_chars[:colon]),
            line.line_no,
          )
          let rest = String::from_array(ad_chars[colon + 1:]).trim().to_owned()
          let val = self.parse_inline_or_nested(rest, item_indent, line.line_no)
          if key == "<<" {
            match val {
              Object(src) =>
                for k, v in src {
                  if !map.contains(k) {
                    map.set(k, v)
                  }
                }
              _ => map.set(key, val)
            }
          } else {
            map.set(key, val)
          }
          // Parse additional keys aligned at item_indent (or greater than base_indent).
          self.skip_empty_lines()
          if self.idx < self.lines.length() &&
            self.lines[self.idx].indent > base_indent &&
            !yaml_is_seq_line(self.lines[self.idx].content) {
            let map_indent = self.lines[self.idx].indent
            self.parse_mapping_into(map, map_indent)
          }
          items.push(@json.Json::object(map))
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
  map : Map[String, @json.Json],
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
    let key = yaml_parse_key_str(
      String::from_array(line_chars[:colon]),
      line.line_no,
    )
    let rest = String::from_array(line_chars[colon + 1:]).trim().to_owned()
    let val = self.parse_inline_or_nested(rest, base_indent, line.line_no)
    if key == "<<" {
      match val {
        Object(src) =>
          for k, v in src {
            if !map.contains(k) {
              map.set(k, v)
            }
          }
        Array(srcs) =>
          for item in srcs {
            match item {
              Object(src) =>
                for k, v in src {
                  if !map.contains(k) {
                    map.set(k, v)
                  }
                }
              _ => ()
            }
          }
        _ => map.set(key, val)
      }
    } else {
      map.set(key, val)
    }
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
  if self.depth > YAML_MAX_DEPTH {
    raise EncodingError::decode(
      module_name="Yaml",
      "Maximum YAML nesting depth of \{YAML_MAX_DEPTH} exceeded at line \{line.line_no}",
      offset=line.line_no,
    )
  }
  let res : @json.Json = if yaml_is_seq_line(line.content) {
    self.parse_sequence(base_indent)
  } else if line.content.has_prefix("[") || line.content.has_prefix("{") {
    self.idx += 1
    let full = self.collect_flow_text(line.content, line.line_no)
    yaml_parse_flow(full, line.line_no, self.anchors, self.depth)
  } else {
    let colon = yaml_find_mapping_colon(line.content)
    if colon >= 0 {
      let map : Map[String, @json.Json] = Map([])
      self.parse_mapping_into(map, base_indent)
      @json.Json::object(map)
    } else {
      self.idx += 1
      self.parse_inline_or_nested(line.content, base_indent, line.line_no)
    }
  }
  self.depth -= 1
  res
}

///|
/// Parse a YAML 1.2 document into `@json.Json`.
pub fn Yaml::parse(input : StringView) -> @json.Json raise EncodingError {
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
  raw_lines.push(lb.to_string())
  let lines : Array[YamlLine] = []
  for idx in 0..<raw_lines.length() {
    let raw = raw_lines[idx]
    let line_no = idx + 1
    let cs = raw.to_array()
    let mut indent = 0
    while indent < cs.length() && cs[indent] == ' ' {
      indent += 1
    }
    let after_indent = raw[indent:].to_owned()
    let trimmed = yaml_strip_comment(after_indent)
    if trimmed == "---" {
      continue
    }
    if trimmed == "..." {
      break
    }
    lines.push({ indent, content: trimmed, raw, line_no, })
  }
  let parser : YamlDocParser = { lines, idx: 0, anchors: Map([]), depth: 0, }
  parser.skip_empty_lines()
  if parser.idx >= parser.lines.length() {
    return @json.Json::null()
  }
  parser.parse_node(parser.lines[parser.idx].indent)
}
