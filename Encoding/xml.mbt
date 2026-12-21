/// - **Overlay**: raii-async — Well-formed XML event parser, tree collector, entity escaping serializer, and streaming channels.

///|
/// Category of an XML encoding or decoding error.
#derive(Eq, @debug.Debug)
pub(all) enum XmlErrorKind {
  Syntax
  Unsupported
  Limit
  InvalidEvent
}

///|
pub impl Show for XmlErrorKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend XmlErrorKind with Show::{output}

///|
/// Error raised when XML parsing or serialization fails.
#derive(Eq, @debug.Debug)
pub(all) suberror XmlError {
  XmlError(
    kind~ : XmlErrorKind,
    message~ : String,
    line~ : Int32?,
    column~ : Int32?,
  )
}

///|
/// Return the `XmlErrorKind` of `self`.
pub fn XmlError::kind(self : XmlError) -> XmlErrorKind {
  match self {
    XmlError(kind~, ..) => kind
  }
}

///|
/// Return the diagnostic message of `self`.
pub fn XmlError::message(self : XmlError) -> String {
  match self {
    XmlError(message~, ..) => message
  }
}

///|
/// Return the optional 1-based line number of `self`.
pub fn XmlError::line(self : XmlError) -> Int32? {
  match self {
    XmlError(line~, ..) => line
  }
}

///|
/// Return the optional 1-based column number of `self`.
pub fn XmlError::column(self : XmlError) -> Int32? {
  match self {
    XmlError(column~, ..) => column
  }
}

///|
/// Render `self` as a formatted diagnostic string.
pub fn XmlError::to_string(self : XmlError) -> String {
  match self {
    XmlError(kind~, message~, line~, column~) =>
      match (line, column) {
        (Some(l), Some(c)) => "XmlError(\{kind} at \{l}:\{c}): \{message}"
        (Some(l), None) => "XmlError(\{kind} at line \{l}): \{message}"
        _ => "XmlError(\{kind}): \{message}"
      }
  }
}

///|
pub impl Show for XmlError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend XmlError with Show::{output}

///|
/// Streaming XML event produced by decoders and consumed by encoders.
#derive(Eq, @debug.Debug)
pub(all) enum XmlEvent {
  Declaration(version~ : String, encoding~ : String?, standalone~ : Bool?)
  Doctype(name~ : String, public_id~ : String?, system_id~ : String?)
  StartElement(name~ : String, attributes~ : Array[(String, String)])
  EndElement(name~ : String)
  Text(String)
  Comment(String)
  ProcessingInstruction(target~ : String, data~ : String)
}

///|
pub impl Show for XmlEvent with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend XmlEvent with Show::{output}

///|
/// Collected XML DOM node (element with ordered attributes and children, or text).
#derive(Eq, @debug.Debug)
pub(all) enum XmlNode {
  Element(
    name~ : String,
    attributes~ : Array[(String, String)],
    children~ : Array[XmlNode],
  )
  Text(String)
}

///|
pub impl Show for XmlNode with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend XmlNode with Show::{output}

///|
/// Namespace for XML parsing, serialization, and streaming event channels.
pub(all) struct Xml {}

///|
fn is_xml_ws(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n'
}

///|
fn is_xml_name_start(ch : Char) -> Bool {
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= 'a' && ch <= 'z') ||
  ch == '_' ||
  ch == ':' ||
  ch.to_int() >= 0xC0
}

///|
fn is_xml_name_char(ch : Char) -> Bool {
  is_xml_name_start(ch) ||
  (ch >= '0' && ch <= '9') ||
  ch == '-' ||
  ch == '.' ||
  ch.to_int() == 0xB7
}

///|
fn xml_is_valid_name(name : String) -> Bool {
  let chars = name.to_array()
  if chars.is_empty() || !is_xml_name_start(chars[0]) {
    return false
  }
  for i in 1..<chars.length() {
    if !is_xml_name_char(chars[i]) {
      return false
    }
  }
  true
}

///|
/// XML 1.0 `Char` production: #x9 | #xA | #xD | [#x20-#xD7FF] |
/// [#xE000-#xFFFD] | [#x10000-#x10FFFF].
fn xml_is_char(code : Int32) -> Bool {
  code == 0x9 ||
  code == 0xA ||
  code == 0xD ||
  (code >= 0x20 && code <= 0xD7FF) ||
  (code >= 0xE000 && code <= 0xFFFD) ||
  (code >= 0x10000 && code <= 0x10FFFF)
}

///|
fn xml_check_chars(s : String, what : String) -> Unit raise XmlError {
  for ch in s {
    if !xml_is_char(ch.to_int()) {
      raise XmlError(
        kind=InvalidEvent,
        message="Character U+\{ch.to_int().to_string(radix=16)} is not allowed in XML \{what}",
        line=None,
        column=None,
      )
    }
  }
}

///|
fn xml_escape_text(text : String) -> String {
  let buf = StringBuilder()
  for ch in text {
    match ch {
      '&' => buf.write_string("&amp;")
      '<' => buf.write_string("&lt;")
      '>' => buf.write_string("&gt;")
      // A literal CR would be normalized to LF by parsers.
      '\r' => buf.write_string("&#13;")
      _ => buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn xml_escape_attr(value : String) -> String {
  let buf = StringBuilder()
  for ch in value {
    match ch {
      '&' => buf.write_string("&amp;")
      '<' => buf.write_string("&lt;")
      '"' => buf.write_string("&quot;")
      '\t' => buf.write_string("&#9;")
      '\n' => buf.write_string("&#10;")
      '\r' => buf.write_string("&#13;")
      _ => buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn xml_unescape_entities(
  raw : String,
  line : Int32,
  col : Int32,
) -> String raise XmlError {
  let chars = raw.to_array()
  let len = chars.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < len {
    let ch = chars[i]
    if ch == '\r' {
      buf.write_char('\n')
      if i + 1 < len && chars[i + 1] == '\n' {
        i += 2
      } else {
        i += 1
      }
      continue
    }
    if ch != '&' {
      buf.write_char(ch)
      i += 1
      continue
    }
    let mut semi = -1
    let mut j = i + 1
    while j < len && j < i + 32 {
      if chars[j] == ';' {
        semi = j
        break
      }
      j += 1
    }
    if semi < 0 {
      raise XmlError(
        kind=Syntax,
        message="Unterminated XML entity reference",
        line=Some(line),
        column=Some(col),
      )
    }
    let ent = String::from_array(chars[i + 1:semi])
    if ent == "amp" {
      buf.write_char('&')
    } else if ent == "lt" {
      buf.write_char('<')
    } else if ent == "gt" {
      buf.write_char('>')
    } else if ent == "quot" {
      buf.write_char('"')
    } else if ent == "apos" {
      buf.write_char('\'')
    } else if ent.has_prefix("#x") || ent.has_prefix("#X") {
      let hex_str = ent[2:].to_owned()
      if hex_str.is_empty() {
        raise XmlError(
          kind=Syntax,
          message="Empty hex character reference",
          line=Some(line),
          column=Some(col),
        )
      }
      let mut code = 0
      for hc in hex_str {
        match hex_digit_val(hc) {
          Some(d) => {
            if code > 0x10FFFF {
              raise XmlError(
                kind=Syntax,
                message="XML character code point out of range in '&#x\{hex_str};'",
                line=Some(line),
                column=Some(col),
              )
            }
            code = (code << 4) | d
          }
          None =>
            raise XmlError(
              kind=Syntax,
              message="Invalid hex character reference '&#x\{hex_str};'",
              line=Some(line),
              column=Some(col),
            )
        }
      }
      if !xml_is_char(code) {
        raise XmlError(
          kind=Syntax,
          message="Invalid XML character code point \{code}",
          line=Some(line),
          column=Some(col),
        )
      }
      match Int32::to_char(code) {
        Some(c) => buf.write_char(c)
        None =>
          raise XmlError(
            kind=Syntax,
            message="Invalid XML character code point \{code}",
            line=Some(line),
            column=Some(col),
          )
      }
    } else if ent.has_prefix("#") {
      // CharRef ::= '&#' [0-9]+ ';' (no sign, radix prefix or underscores).
      let dec_str = ent[1:].to_owned()
      let mut code = 0
      let mut valid = !dec_str.is_empty()
      for dch in dec_str {
        if dch < '0' || dch > '9' || code > 0x10FFFF {
          valid = false
          break
        }
        code = code * 10 + (dch.to_int() - '0'.to_int())
      }
      if !valid {
        raise XmlError(
          kind=Syntax,
          message="Invalid numeric character reference '&#\{dec_str};'",
          line=Some(line),
          column=Some(col),
        )
      }
      if !xml_is_char(code) {
        raise XmlError(
          kind=Syntax,
          message="Invalid XML character code point \{code}",
          line=Some(line),
          column=Some(col),
        )
      }
      match Int32::to_char(code) {
        Some(c) => buf.write_char(c)
        None =>
          raise XmlError(
            kind=Syntax,
            message="Invalid XML character code point \{code}",
            line=Some(line),
            column=Some(col),
          )
      }
    } else {
      raise XmlError(
        kind=Syntax,
        message="Unknown XML entity '&\{ent};'",
        line=Some(line),
        column=Some(col),
      )
    }
    i = semi + 1
  }
  buf.to_string()
}

///|
priv struct XmlParser {
  chars : Array[Char]
  len : Int32
  max_depth : Int32
  mut pos : Int32
  mut line : Int32
  mut col : Int32
}

///|
fn XmlParser::new(input : StringView, max_depth : Int32) -> XmlParser {
  let chars = input.to_array()
  let start = if !chars.is_empty() && chars[0] == '\u{feff}' { 1 } else { 0 }
  { chars, len: chars.length(), max_depth, pos: start, line: 1, col: 1, }
}

///|
fn XmlParser::err(
  self : XmlParser,
  kind : XmlErrorKind,
  msg : String,
) -> XmlError {
  XmlError(kind~, message=msg, line=Some(self.line), column=Some(self.col))
}

///|
fn XmlParser::advance(self : XmlParser) -> Char {
  let ch = self.chars[self.pos]
  self.pos += 1
  if ch == '\n' {
    self.line += 1
    self.col = 1
  } else {
    self.col += 1
  }
  ch
}

///|
fn XmlParser::starts_with(self : XmlParser, s : String) -> Bool {
  let pat = s.to_array()
  if self.pos + pat.length() > self.len {
    return false
  }
  for i in 0..<pat.length() {
    if self.chars[self.pos + i] != pat[i] {
      return false
    }
  }
  true
}

///|
fn XmlParser::skip_ws(self : XmlParser) -> Unit {
  while self.pos < self.len && is_xml_ws(self.chars[self.pos]) {
    let _ = self.advance()
  }
}

///|
fn XmlParser::read_name(self : XmlParser) -> String raise XmlError {
  if self.pos >= self.len || !is_xml_name_start(self.chars[self.pos]) {
    raise self.err(Syntax, "Expected XML name")
  }
  let buf = StringBuilder()
  while self.pos < self.len && is_xml_name_char(self.chars[self.pos]) {
    buf.write_char(self.advance())
  }
  buf.to_string()
}

///|
fn XmlParser::read_attr_value(self : XmlParser) -> String raise XmlError {
  if self.pos >= self.len ||
    (self.chars[self.pos] != '"' && self.chars[self.pos] != '\'') {
    raise self.err(Syntax, "Expected quoted XML attribute value")
  }
  let quote = self.advance()
  let start_line = self.line
  let start_col = self.col
  let buf = StringBuilder()
  while self.pos < self.len {
    let ch = self.advance()
    if ch == quote {
      return xml_unescape_entities(buf.to_string(), start_line, start_col)
    }
    if ch == '<' {
      raise self.err(Syntax, "Unescaped '<' inside XML attribute value")
    }
    // Attribute-value normalization: literal line breaks and tabs become
    // spaces (character references such as `&#10;` are kept).
    if ch == '\r' {
      if self.pos < self.len && self.chars[self.pos] == '\n' {
        let _ = self.advance()
      }
      buf.write_char(' ')
    } else if ch == '\n' || ch == '\t' {
      buf.write_char(' ')
    } else {
      buf.write_char(ch)
    }
  }
  raise self.err(Syntax, "Unterminated XML attribute value")
}

///|
fn XmlParser::parse_attributes(
  self : XmlParser,
) -> Array[(String, String)] raise XmlError {
  let attrs : Array[(String, String)] = []
  let seen : Map[String, Bool] = Map([])
  while true {
    let had_ws = self.pos < self.len && is_xml_ws(self.chars[self.pos])
    self.skip_ws()
    if self.pos >= self.len {
      raise self.err(Syntax, "Unterminated XML tag")
    }
    let ch = self.chars[self.pos]
    if ch == '>' || ch == '/' || ch == '?' {
      break
    }
    if !attrs.is_empty() && !had_ws {
      raise self.err(Syntax, "Expected whitespace between XML attributes")
    }
    let name = self.read_name()
    if seen.contains(name) {
      raise self.err(Syntax, "Duplicate XML attribute '\{name}'")
    }
    seen.set(name, true)
    self.skip_ws()
    if self.pos >= self.len || self.chars[self.pos] != '=' {
      raise self.err(Syntax, "Expected '=' after XML attribute '\{name}'")
    }
    let _ = self.advance()
    self.skip_ws()
    let val = self.read_attr_value()
    attrs.push((name, val))
  }
  attrs
}

///|
fn XmlParser::parse_all(self : XmlParser) -> Array[XmlEvent] raise XmlError {
  // Reject characters outside the XML 1.0 `Char` production up front.
  let mut line = 1
  let mut col = 1
  for i in self.pos..<self.len {
    let ch = self.chars[i]
    if !xml_is_char(ch.to_int()) {
      raise XmlError(
        kind=Syntax,
        message="Character U+\{ch.to_int().to_string(radix=16)} is not allowed in XML",
        line=Some(line),
        column=Some(col),
      )
    }
    if ch == '\n' {
      line += 1
      col = 1
    } else {
      col += 1
    }
  }
  let events : Array[XmlEvent] = []
  let stack : Array[String] = []
  let mut root_seen = false
  let mut root_closed = false
  let text_buf = StringBuilder()
  let flush_text = fn() -> Unit raise XmlError {
    let raw = text_buf.to_string()
    text_buf.reset()
    if !raw.is_empty() {
      if !stack.is_empty() {
        events.push(Text(raw))
      } else {
        for ch in raw {
          if !is_xml_ws(ch) {
            raise self.err(
              Syntax,
              "Unexpected character data outside XML root element",
            )
          }
        }
      }
    }
  }
  while self.pos < self.len {
    if self.chars[self.pos] != '<' {
      let start_line = self.line
      let start_col = self.col
      let raw_buf = StringBuilder()
      while self.pos < self.len && self.chars[self.pos] != '<' {
        let ch = self.advance()
        raw_buf.write_char(ch)
      }
      let raw_text = raw_buf.to_string()
      if raw_text.contains("]]>") {
        raise XmlError(
          kind=Syntax,
          message="\"]]>\" is not allowed in text",
          line=Some(start_line),
          column=Some(start_col),
        )
      }
      let decoded = xml_unescape_entities(raw_text, start_line, start_col)
      text_buf.write_string(decoded)
      continue
    }
    if self.starts_with("<![CDATA[") {
      if stack.is_empty() {
        raise self.err(Syntax, "CDATA section outside root element")
      }
      for _ in 0..<9 {
        let _ = self.advance()
      }
      let mut closed = false
      while self.pos < self.len {
        if self.starts_with("]]>") {
          let _ = self.advance()
          let _ = self.advance()
          let _ = self.advance()
          closed = true
          break
        }
        let ch = self.advance()
        if ch == '\r' {
          text_buf.write_char('\n')
          if self.pos < self.len && self.chars[self.pos] == '\n' {
            let _ = self.advance()
          }
        } else {
          text_buf.write_char(ch)
        }
      }
      if !closed {
        raise self.err(Syntax, "Unterminated CDATA section")
      }
      continue
    }
    flush_text()
    if self.starts_with("<!--") {
      for _ in 0..<4 {
        let _ = self.advance()
      }
      let cbuf = StringBuilder()
      let mut closed = false
      while self.pos < self.len {
        if self.starts_with("-->") {
          let _ = self.advance()
          let _ = self.advance()
          let _ = self.advance()
          closed = true
          break
        }
        if self.starts_with("--") {
          raise self.err(Syntax, "'--' is not permitted inside XML comments")
        }
        cbuf.write_char(self.advance())
      }
      if !closed {
        raise self.err(Syntax, "Unterminated XML comment")
      }
      events.push(Comment(cbuf.to_string()))
    } else if self.starts_with("<?") {
      let _ = self.advance()
      let _ = self.advance()
      let target = self.read_name()
      if target == "xml" && events.is_empty() && !root_seen {
        let attrs = self.parse_attributes()
        if !self.starts_with("?>") {
          raise self.err(Syntax, "Expected '?>' to close XML declaration")
        }
        let _ = self.advance()
        let _ = self.advance()
        let mut version = "1.0"
        let mut encoding : String? = None
        let mut standalone : Bool? = None
        for pair in attrs {
          let (k, v) = pair
          if k == "version" {
            version = v
          } else if k == "encoding" {
            encoding = Some(v)
          } else if k == "standalone" {
            if v == "yes" {
              standalone = Some(true)
            } else if v == "no" {
              standalone = Some(false)
            } else {
              raise self.err(Syntax, "Invalid standalone value '\{v}'")
            }
          }
        }
        events.push(Declaration(version~, encoding~, standalone~))
      } else {
        self.skip_ws()
        let dbuf = StringBuilder()
        let mut closed = false
        while self.pos < self.len {
          if self.starts_with("?>") {
            let _ = self.advance()
            let _ = self.advance()
            closed = true
            break
          }
          dbuf.write_char(self.advance())
        }
        if !closed {
          raise self.err(Syntax, "Unterminated XML processing instruction")
        }
        events.push(ProcessingInstruction(target~, data=dbuf.to_string()))
      }
    } else if self.starts_with("<!DOCTYPE") {
      if root_seen {
        raise self.err(Syntax, "DOCTYPE must appear before root element")
      }
      for _ in 0..<9 {
        let _ = self.advance()
      }
      self.skip_ws()
      let name = self.read_name()
      self.skip_ws()
      let mut public_id : String? = None
      let mut system_id : String? = None
      if self.starts_with("PUBLIC") {
        for _ in 0..<6 {
          let _ = self.advance()
        }
        self.skip_ws()
        public_id = Some(self.read_attr_value())
        self.skip_ws()
        system_id = Some(self.read_attr_value())
      } else if self.starts_with("SYSTEM") {
        for _ in 0..<6 {
          let _ = self.advance()
        }
        self.skip_ws()
        system_id = Some(self.read_attr_value())
      }
      // Skip optional internal subset [...] until '>'.
      let mut bracket_depth = 0
      let mut closed = false
      let mut quote : Char? = None
      while self.pos < self.len {
        let ch = self.advance()
        // Quoted literals in the internal subset may contain ']' and '>'.
        if quote is Some(q) {
          if ch == q {
            quote = None
          }
          continue
        }
        if bracket_depth > 0 && (ch == '"' || ch == '\'') {
          quote = Some(ch)
        } else if ch == '[' {
          bracket_depth += 1
        } else if ch == ']' && bracket_depth > 0 {
          bracket_depth -= 1
        } else if ch == '>' && bracket_depth == 0 {
          closed = true
          break
        }
      }
      if !closed {
        raise self.err(Syntax, "Unterminated DOCTYPE declaration")
      }
      events.push(Doctype(name~, public_id~, system_id~))
    } else if self.starts_with("</") {
      let _ = self.advance()
      let _ = self.advance()
      let name = self.read_name()
      self.skip_ws()
      if self.pos >= self.len || self.chars[self.pos] != '>' {
        raise self.err(Syntax, "Expected '>' in closing tag </\{name}>")
      }
      let _ = self.advance()
      match stack.pop() {
        Some(expected) =>
          if expected != name {
            raise self.err(
              Syntax,
              "Mismatched closing tag </\{name}>; expected </\{expected}>",
            )
          }
        None => raise self.err(Syntax, "Unexpected closing tag </\{name}>")
      }
      events.push(EndElement(name~))
      if stack.is_empty() {
        root_closed = true
      }
    } else {
      let _ = self.advance() // '<'
      if root_closed {
        raise self.err(Syntax, "Multiple root elements in XML document")
      }
      let name = self.read_name()
      let attrs = self.parse_attributes()
      let self_closing = if self.starts_with("/>") {
        let _ = self.advance()
        let _ = self.advance()
        true
      } else if self.pos < self.len && self.chars[self.pos] == '>' {
        let _ = self.advance()
        false
      } else {
        raise self.err(Syntax, "Expected '>' or '/>' to close tag <\{name}>")
      }
      root_seen = true
      let next_depth = stack.length() + 1
      if self.max_depth > 0 && next_depth > self.max_depth {
        raise self.err(
          Limit,
          "XML nesting depth exceeded max_depth of \{self.max_depth}",
        )
      }
      events.push(StartElement(name~, attributes=attrs))
      if self_closing {
        events.push(EndElement(name~))
        if stack.is_empty() {
          root_closed = true
        }
      } else {
        stack.push(name)
      }
    }
  }
  flush_text()
  if !stack.is_empty() {
    let unclosed = stack[stack.length() - 1]
    raise self.err(Syntax, "Unclosed XML element <\{unclosed}>")
  }
  if !root_seen {
    raise self.err(Syntax, "Empty XML document (missing root element)")
  }
  events
}

///|
/// Default `max_depth` of the XML parsers: Effect's `Xml` default of 1024
/// nested elements.
const XML_DEFAULT_MAX_DEPTH : Int32 = 1024

///|
/// Synchronously parse an XML document string into a flat sequence of `XmlEvent`s.
pub fn Xml::parse_events(
  input : StringView,
  max_depth~ : Int32 = XML_DEFAULT_MAX_DEPTH,
) -> Array[XmlEvent] raise XmlError {
  let parser = XmlParser::new(input, max_depth)
  parser.parse_all()
}

///|
fn collect_elements_from_events(
  events : ArrayView[XmlEvent],
  target_depth : Int32,
) -> Array[XmlNode] raise XmlError {
  let out : Array[XmlNode] = []
  let stack : Array[(String, Array[(String, String)], Array[XmlNode])] = []
  let mut depth = 0
  for ev in events {
    match ev {
      StartElement(name~, attributes~) => {
        depth += 1
        if depth >= target_depth {
          stack.push((name, attributes, []))
        }
      }
      Text(t) =>
        if !stack.is_empty() {
          let (_, _, children) = stack[stack.length() - 1]
          if !children.is_empty() {
            match children[children.length() - 1] {
              Text(prev) => children[children.length() - 1] = Text(prev + t)
              _ => children.push(Text(t))
            }
          } else {
            children.push(Text(t))
          }
        }
      EndElement(name~) => {
        if depth <= 0 {
          raise XmlError(
            kind=InvalidEvent,
            message="Unexpected EndElement '\{name}'",
            line=None,
            column=None,
          )
        }
        if depth >= target_depth {
          match stack.pop() {
            Some((open_name, attrs, children)) => {
              if open_name != name {
                raise XmlError(
                  kind=InvalidEvent,
                  message="Mismatched EndElement '\{name}' for '\{open_name}'",
                  line=None,
                  column=None,
                )
              }
              let node = XmlNode::Element(
                name=open_name,
                attributes=attrs,
                children~,
              )
              if stack.is_empty() {
                out.push(node)
              } else {
                let (_, _, parent_children) = stack[stack.length() - 1]
                parent_children.push(node)
              }
            }
            None =>
              raise XmlError(
                kind=InvalidEvent,
                message="Unexpected EndElement '\{name}'",
                line=None,
                column=None,
              )
          }
        }
        depth -= 1
      }
      Declaration(..) | Doctype(..) | Comment(_) | ProcessingInstruction(..) =>
        ()
    }
  }
  if !stack.is_empty() {
    raise XmlError(
      kind=InvalidEvent,
      message="Unclosed XML element in event stream",
      line=None,
      column=None,
    )
  }
  out
}

///|
/// Synchronously parse an XML document string into its root `XmlNode`.
pub fn Xml::parse_document(
  input : StringView,
  max_depth~ : Int32 = XML_DEFAULT_MAX_DEPTH,
) -> XmlNode raise XmlError {
  let events = Xml::parse_events(input, max_depth~)
  let roots = collect_elements_from_events(events, 1)
  if roots.is_empty() {
    raise XmlError(
      kind=Syntax,
      message="No root element in XML document",
      line=None,
      column=None,
    )
  }
  roots[0]
}

///|
fn xml_push_node_events(node : XmlNode, out : Array[XmlEvent]) -> Unit {
  match node {
    Text(t) => if !t.is_empty() { out.push(Text(t)) }
    Element(name~, attributes~, children~) => {
      out.push(StartElement(name~, attributes~))
      for child in children {
        xml_push_node_events(child, out)
      }
      out.push(EndElement(name~))
    }
  }
}

///|
/// Convert an `XmlNode` tree into its corresponding flat `Array[XmlEvent]` stream.
pub fn Xml::to_events(node : XmlNode) -> Array[XmlEvent] {
  let out : Array[XmlEvent] = []
  xml_push_node_events(node, out)
  out
}

///|
fn xml_quote_literal(s : String) -> String raise XmlError {
  if !s.contains("\"") {
    "\"\{s}\""
  } else if !s.contains("'") {
    "'\{s}'"
  } else {
    raise XmlError(
      kind=InvalidEvent,
      message="DOCTYPE system id cannot contain both quote characters",
      line=None,
      column=None,
    )
  }
}

///|
fn xml_render_event(ev : XmlEvent) -> String raise XmlError {
  let buf = StringBuilder()
  match ev {
    Declaration(version~, encoding~, standalone~) => {
      buf.write_string("<?xml version=\"\{xml_escape_attr(version)}\"")
      match encoding {
        Some(enc) => buf.write_string(" encoding=\"\{xml_escape_attr(enc)}\"")
        None => ()
      }
      match standalone {
        Some(true) => buf.write_string(" standalone=\"yes\"")
        Some(false) => buf.write_string(" standalone=\"no\"")
        None => ()
      }
      buf.write_string("?>")
    }
    Doctype(name~, public_id~, system_id~) => {
      if !xml_is_valid_name(name) {
        raise XmlError(
          kind=InvalidEvent,
          message="Invalid DOCTYPE name '\{name}'",
          line=None,
          column=None,
        )
      }
      buf.write_string("<!DOCTYPE \{name}")
      match (public_id, system_id) {
        (Some(pub_id), Some(sys_id)) => {
          if pub_id.contains("\"") {
            raise XmlError(
              kind=InvalidEvent,
              message="Invalid DOCTYPE public id",
              line=None,
              column=None,
            )
          }
          buf.write_string(" PUBLIC \"\{pub_id}\" \{xml_quote_literal(sys_id)}")
        }
        (None, Some(sys_id)) =>
          buf.write_string(" SYSTEM \{xml_quote_literal(sys_id)}")
        _ => ()
      }
      buf.write_char('>')
    }
    StartElement(name~, attributes~) => {
      if !xml_is_valid_name(name) {
        raise XmlError(
          kind=InvalidEvent,
          message="Invalid XML element name '\{name}'",
          line=None,
          column=None,
        )
      }
      buf.write_char('<')
      buf.write_string(name)
      for pair in attributes {
        let (k, v) = pair
        if !xml_is_valid_name(k) {
          raise XmlError(
            kind=InvalidEvent,
            message="Invalid XML attribute name '\{k}'",
            line=None,
            column=None,
          )
        }
        xml_check_chars(v, "attribute values")
        buf.write_char(' ')
        buf.write_string(k)
        buf.write_string("=\"")
        buf.write_string(xml_escape_attr(v))
        buf.write_char('"')
      }
      buf.write_char('>')
    }
    EndElement(name~) => {
      if !xml_is_valid_name(name) {
        raise XmlError(
          kind=InvalidEvent,
          message="Invalid XML closing tag name '\{name}'",
          line=None,
          column=None,
        )
      }
      buf.write_string("</\{name}>")
    }
    Text(t) => {
      xml_check_chars(t, "text")
      buf.write_string(xml_escape_text(t))
    }
    Comment(c) => {
      xml_check_chars(c, "comments")
      if c.contains("--") || c.has_suffix("-") {
        raise XmlError(
          kind=InvalidEvent,
          message="Invalid '--' sequence in XML comment",
          line=None,
          column=None,
        )
      }
      buf.write_string("<!--\{c}-->")
    }
    ProcessingInstruction(target~, data~) => {
      if !xml_is_valid_name(target) {
        raise XmlError(
          kind=InvalidEvent,
          message="Invalid processing instruction target '\{target}'",
          line=None,
          column=None,
        )
      }
      xml_check_chars(data, "processing instructions")
      // The data must not close the instruction early, and `xml` is reserved
      // for the declaration.
      if data.contains("?>") || target.to_lower() == "xml" {
        raise XmlError(
          kind=InvalidEvent,
          message="Invalid processing instruction '\{target}'",
          line=None,
          column=None,
        )
      }
      if data.is_empty() {
        buf.write_string("<?\{target}?>")
      } else {
        buf.write_string("<?\{target} \{data}?>")
      }
    }
  }
  buf.to_string()
}

///|
/// Synchronously serialize a sequence of `XmlEvent`s into well-formed XML text.
/// Raises `XmlErrorKind::InvalidEvent` for invalid names, characters, comments,
/// or processing instructions, and for end tags that do not match the open
/// start tags (fragments with several top-level elements are allowed, but every
/// element must be closed).
pub fn Xml::stringify_events(
  events : ArrayView[XmlEvent],
) -> String raise XmlError {
  let buf = StringBuilder()
  let open : Array[String] = []
  for ev in events {
    match ev {
      StartElement(name~, ..) => open.push(name)
      EndElement(name~) =>
        match open.pop() {
          Some(expected) if expected == name => ()
          _ =>
            raise XmlError(
              kind=InvalidEvent,
              message="Unbalanced XML end tag </\{name}>",
              line=None,
              column=None,
            )
        }
      _ => ()
    }
    buf.write_string(xml_render_event(ev))
  }
  if open.last() is Some(name) {
    raise XmlError(
      kind=InvalidEvent,
      message="Unclosed XML element <\{name}>",
      line=None,
      column=None,
    )
  }
  buf.to_string()
}

///|
/// Synchronously serialize an `XmlNode` tree into well-formed XML text.
pub fn Xml::stringify_node(node : XmlNode) -> String raise XmlError {
  Xml::stringify_events(Xml::to_events(node))
}

///|
/// Create a streaming `Channel` that decodes XML string chunks into `XmlEvent` values.
pub fn Xml::decode_string(
  max_depth~ : Int32 = XML_DEFAULT_MAX_DEPTH,
) -> @Stream.Channel[XmlEvent, String, XmlError, XmlError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let acc = StringBuilder()
    let mut done = false
    async fn() -> @Stream.ChannelStep[XmlEvent, XmlError, Unit] noraise {
      if done {
        return Done(())
      }
      while true {
        match upstream.next() {
          Emit(chunks) =>
            for c in chunks {
              acc.write_string(c)
            }
          Done(_) => {
            done = true
            let events = Xml::parse_events(acc.to_string(), max_depth~) catch {
              err => return Halt(@Concurrent.Cause::fail(err))
            }
            if events.is_empty() {
              return Done(())
            }
            return Emit(events)
          }
          Halt(cause) => {
            done = true
            return Halt(cause)
          }
        }
      }
      Done(())
    }
  })
}

///|
/// Create a streaming `Channel` that decodes UTF-8 XML byte chunks into `XmlEvent` values.
pub fn Xml::decode(
  max_depth~ : Int32 = XML_DEFAULT_MAX_DEPTH,
) -> @Stream.Channel[XmlEvent, Bytes, XmlError, XmlError, Unit, Unit] {
  let utf8_ch : @Stream.Channel[String, Bytes, XmlError, XmlError, Unit, Unit] = @Stream.Channel::from_pull(fn(
      _scope,
      _group,
      upstream,
    ) {
      let dec = Utf8StreamDecoder::new()
      let mut done = false
      async fn() -> @Stream.ChannelStep[String, XmlError, Unit] noraise {
        if done {
          return Done(())
        }
        while true {
          match upstream.next() {
            Emit(chunks) => {
              let out : Array[String] = []
              for b in chunks {
                match dec.push(b) {
                  Ok(s) => if !s.is_empty() { out.push(s) }
                  Err(msg) => {
                    done = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        XmlError(
                          kind=Syntax,
                          message=msg,
                          line=None,
                          column=None,
                        ),
                      ),
                    )
                  }
                }
              }
              if !out.is_empty() {
                return Emit(out)
              }
            }
            Done(_) => {
              done = true
              match dec.finish() {
                Ok(s) =>
                  if !s.is_empty() {
                    return Emit([s])
                  } else {
                    return Done(())
                  }
                Err(msg) =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      XmlError(kind=Syntax, message=msg, line=None, column=None),
                    ),
                  )
              }
            }
            Halt(cause) => {
              done = true
              return Halt(cause)
            }
          }
        }
        Done(())
      }
    },
  )
  utf8_ch.pipe_to_or_fail(Xml::decode_string(max_depth~))
}

///|
/// Create a streaming `Channel` that collects complete `XmlNode` elements at `depth` (default `1`, the root element).
pub fn Xml::elements(
  depth~ : Int32 = 1,
) -> @Stream.Channel[XmlNode, XmlEvent, XmlError, XmlError, Unit, Unit] {
  let target_depth = if depth < 1 { 1 } else { depth }
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let stack : Array[(String, Array[(String, String)], Array[XmlNode])] = []
    let mut cur_depth = 0
    let mut done = false
    async fn() -> @Stream.ChannelStep[XmlNode, XmlError, Unit] noraise {
      if done {
        return Done(())
      }
      while true {
        match upstream.next() {
          Emit(events) => {
            let out : Array[XmlNode] = []
            for ev in events {
              match ev {
                StartElement(name~, attributes~) => {
                  cur_depth += 1
                  if cur_depth >= target_depth {
                    stack.push((name, attributes, []))
                  }
                }
                Text(t) =>
                  if !stack.is_empty() {
                    let (_, _, children) = stack[stack.length() - 1]
                    if !children.is_empty() {
                      match children[children.length() - 1] {
                        Text(prev) =>
                          children[children.length() - 1] = Text(prev + t)
                        _ => children.push(Text(t))
                      }
                    } else {
                      children.push(Text(t))
                    }
                  }
                EndElement(name~) => {
                  if cur_depth <= 0 {
                    done = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        XmlError(
                          kind=InvalidEvent,
                          message="Unexpected EndElement '\{name}'",
                          line=None,
                          column=None,
                        ),
                      ),
                    )
                  }
                  if cur_depth >= target_depth {
                    match stack.pop() {
                      Some((open_name, attrs, children)) => {
                        if open_name != name {
                          done = true
                          return Halt(
                            @Concurrent.Cause::fail(
                              XmlError(
                                kind=InvalidEvent,
                                message="Mismatched EndElement '\{name}' for '\{open_name}'",
                                line=None,
                                column=None,
                              ),
                            ),
                          )
                        }
                        let node = XmlNode::Element(
                          name=open_name,
                          attributes=attrs,
                          children~,
                        )
                        if stack.is_empty() {
                          out.push(node)
                        } else {
                          let (_, _, parent_children) = stack[stack.length() - 1]
                          parent_children.push(node)
                        }
                      }
                      None => {
                        done = true
                        return Halt(
                          @Concurrent.Cause::fail(
                            XmlError(
                              kind=InvalidEvent,
                              message="Unexpected EndElement '\{name}'",
                              line=None,
                              column=None,
                            ),
                          ),
                        )
                      }
                    }
                  }
                  cur_depth -= 1
                }
                Declaration(..)
                | Doctype(..)
                | Comment(_)
                | ProcessingInstruction(..) => ()
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(_) => {
            done = true
            if !stack.is_empty() {
              return Halt(
                @Concurrent.Cause::fail(
                  XmlError(
                    kind=InvalidEvent,
                    message="Unclosed XML element at end of stream",
                    line=None,
                    column=None,
                  ),
                ),
              )
            }
            return Done(())
          }
          Halt(cause) => {
            done = true
            return Halt(cause)
          }
        }
      }
      Done(())
    }
  })
}

///|
/// Create a streaming `Channel` that serializes `XmlEvent` values into well-formed XML text chunks.
pub fn Xml::encode_string() -> @Stream.Channel[
  String,
  XmlEvent,
  XmlError,
  XmlError,
  Unit,
  Unit,
] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[String, XmlError, Unit] noraise {
      match upstream.next() {
        Emit(events) => {
          let text = Xml::stringify_events(events) catch {
            err => return Halt(@Concurrent.Cause::fail(err))
          }
          Emit([text])
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Create a streaming `Channel` that serializes `XmlEvent` values into UTF-8 XML byte chunks.
pub fn Xml::encode() -> @Stream.Channel[
  Bytes,
  XmlEvent,
  XmlError,
  XmlError,
  Unit,
  Unit,
] {
  Xml::encode_string().map_out(s => @utf8.encode(s))
}
