/// - **Overlay**: raii-async — Streaming JSON array encoder and RFC 6901 pointer-aware JSON array decoder with Schema support.

///|
/// Category of a `JsonArrayError`.
#derive(Eq, @debug.Debug)
pub(all) enum JsonArrayErrorKind {
  Syntax
  Limit
  Pointer
  Encode
  Schema
}

///|
pub impl Show for JsonArrayErrorKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend JsonArrayErrorKind with Show::{output}

///|
/// Error raised when streaming JSON array encoding or decoding fails.
#derive(Eq, @debug.Debug)
pub(all) suberror JsonArrayError {
  JsonArrayError(
    kind~ : JsonArrayErrorKind,
    message~ : String,
    offset~ : Int32?,
  )
}

///|
/// Return the `JsonArrayErrorKind` of `self`.
pub fn JsonArrayError::kind(self : JsonArrayError) -> JsonArrayErrorKind {
  match self {
    JsonArrayError(kind~, ..) => kind
  }
}

///|
/// Return the diagnostic message of `self`.
pub fn JsonArrayError::message(self : JsonArrayError) -> String {
  match self {
    JsonArrayError(message~, ..) => message
  }
}

///|
/// Return the optional character offset of `self`.
pub fn JsonArrayError::offset(self : JsonArrayError) -> Int32? {
  match self {
    JsonArrayError(offset~, ..) => offset
  }
}

///|
/// Render `self` as a formatted diagnostic string.
pub fn JsonArrayError::to_string(self : JsonArrayError) -> String {
  match self {
    JsonArrayError(kind~, message~, offset~) =>
      match offset {
        Some(pos) => "JsonArrayError(\{kind} at \{pos}): \{message}"
        None => "JsonArrayError(\{kind}): \{message}"
      }
  }
}

///|
pub impl Show for JsonArrayError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend JsonArrayError with Show::{output}

///|
/// Namespace for streaming JSON array encoding and decoding.
pub(all) struct JsonArray {}

///|
fn parse_json_pointer_tokens(
  pointer : String,
) -> Array[String] raise JsonArrayError {
  if pointer.is_empty() {
    return []
  }
  if !pointer.has_prefix("/") {
    raise JsonArrayError(
      kind=Pointer,
      message="JSON Pointer must be empty or start with '/'",
      offset=Some(0),
    )
  }
  let tokens : Array[String] = []
  let chars = pointer.to_array()
  let mut i = 1
  let buf = StringBuilder()
  while i < chars.length() {
    let ch = chars[i]
    if ch == '/' {
      tokens.push(buf.to_string())
      buf.reset()
      i += 1
    } else if ch == '~' {
      if i + 1 >= chars.length() {
        raise JsonArrayError(
          kind=Pointer,
          message="Invalid '~' escape in JSON Pointer",
          offset=Some(i),
        )
      }
      let next = chars[i + 1]
      if next == '0' {
        buf.write_char('~')
      } else if next == '1' {
        buf.write_char('/')
      } else {
        raise JsonArrayError(
          kind=Pointer,
          message="Invalid '~\{next}' escape in JSON Pointer",
          offset=Some(i),
        )
      }
      i += 2
    } else {
      buf.write_char(ch)
      i += 1
    }
  }
  tokens.push(buf.to_string())
  tokens
}

///|
fn is_json_ws(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n'
}

///|
priv enum RootArrayState {
  BeforeOpen
  ExpectElemOrClose
  ExpectElem
  InElement
  AfterElement
  Finished
}

///|
priv struct RootArrayScanner {
  max_depth : Int32
  max_element_size : Int32
  mut state : RootArrayState
  elem_buf : StringBuilder
  mut elem_len : Int32
  mut depth : Int32
  mut in_string : Bool
  mut escape : Bool
  mut offset : Int32
  mut saw_bom : Bool
}

///|
fn RootArrayScanner::new(
  max_depth : Int32,
  max_element_size : Int32,
) -> RootArrayScanner {
  {
    max_depth,
    max_element_size,
    state: BeforeOpen,
    elem_buf: StringBuilder(),
    elem_len: 0,
    depth: 0,
    in_string: false,
    escape: false,
    offset: 0,
    saw_bom: false,
  }
}

///|
fn RootArrayScanner::flush_elem(
  self : RootArrayScanner,
  out : Array[@json.Json],
) -> Unit raise JsonArrayError {
  let raw = self.elem_buf.to_string()
  self.elem_buf.reset()
  self.elem_len = 0
  let v = @json.parse(raw, max_nesting_depth=self.max_depth) catch {
    err =>
      raise JsonArrayError(
        kind=Syntax,
        message="Invalid JSON array element: \{err}",
        offset=Some(self.offset),
      )
  }
  out.push(v)
}

///|
fn RootArrayScanner::feed(
  self : RootArrayScanner,
  chunk : StringView,
) -> Array[@json.Json] raise JsonArrayError {
  let out : Array[@json.Json] = []
  for ch in chunk {
    if !self.saw_bom {
      self.saw_bom = true
      if ch == '\u{feff}' {
        self.offset += 1
        continue
      }
    }
    match self.state {
      BeforeOpen =>
        if is_json_ws(ch) {
          ()
        } else if ch == '[' {
          self.state = ExpectElemOrClose
        } else {
          raise JsonArrayError(
            kind=Syntax,
            message="Expected '[' at start of JSON array, got '\{ch}'",
            offset=Some(self.offset),
          )
        }
      ExpectElemOrClose | ExpectElem =>
        if is_json_ws(ch) {
          ()
        } else if ch == ']' {
          match self.state {
            ExpectElemOrClose => self.state = Finished
            _ =>
              raise JsonArrayError(
                kind=Syntax,
                message="Unexpected trailing comma before ']' in JSON array",
                offset=Some(self.offset),
              )
          }
        } else if ch == ',' {
          raise JsonArrayError(
            kind=Syntax,
            message="Unexpected ',' in JSON array",
            offset=Some(self.offset),
          )
        } else {
          self.state = InElement
          self.elem_buf.write_char(ch)
          self.elem_len = 1
          if ch == '"' {
            self.in_string = true
            self.escape = false
          } else if ch == '[' || ch == '{' {
            self.depth = 1
            if self.depth > self.max_depth {
              raise JsonArrayError(
                kind=Limit,
                message="JSON element exceeded max_depth of \{self.max_depth}",
                offset=Some(self.offset),
              )
            }
          }
          if self.max_element_size > 0 && self.elem_len > self.max_element_size {
            raise JsonArrayError(
              kind=Limit,
              message="JSON element exceeded max_element_size of \{self.max_element_size}",
              offset=Some(self.offset),
            )
          }
        }
      InElement =>
        if self.in_string {
          self.elem_buf.write_char(ch)
          self.elem_len += 1
          if self.max_element_size > 0 && self.elem_len > self.max_element_size {
            raise JsonArrayError(
              kind=Limit,
              message="JSON element exceeded max_element_size of \{self.max_element_size}",
              offset=Some(self.offset),
            )
          }
          if self.escape {
            self.escape = false
          } else if ch == '\\' {
            self.escape = true
          } else if ch == '"' {
            self.in_string = false
          }
        } else if self.depth == 0 && (ch == ',' || ch == ']' || is_json_ws(ch)) {
          self.flush_elem(out)
          if ch == ',' {
            self.state = ExpectElem
          } else if ch == ']' {
            self.state = Finished
          } else {
            self.state = AfterElement
          }
        } else {
          self.elem_buf.write_char(ch)
          self.elem_len += 1
          if self.max_element_size > 0 && self.elem_len > self.max_element_size {
            raise JsonArrayError(
              kind=Limit,
              message="JSON element exceeded max_element_size of \{self.max_element_size}",
              offset=Some(self.offset),
            )
          }
          if ch == '"' {
            self.in_string = true
            self.escape = false
          } else if ch == '[' || ch == '{' {
            self.depth += 1
            if self.depth > self.max_depth {
              raise JsonArrayError(
                kind=Limit,
                message="JSON element exceeded max_depth of \{self.max_depth}",
                offset=Some(self.offset),
              )
            }
          } else if ch == ']' || ch == '}' {
            self.depth -= 1
            if self.depth < 0 {
              raise JsonArrayError(
                kind=Syntax,
                message="Unbalanced closing delimiter '\{ch}'",
                offset=Some(self.offset),
              )
            }
            if self.depth == 0 {
              self.flush_elem(out)
              self.state = AfterElement
            }
          }
        }
      AfterElement =>
        if is_json_ws(ch) {
          ()
        } else if ch == ',' {
          self.state = ExpectElem
        } else if ch == ']' {
          self.state = Finished
        } else {
          raise JsonArrayError(
            kind=Syntax,
            message="Expected ',' or ']' after JSON array element, got '\{ch}'",
            offset=Some(self.offset),
          )
        }
      Finished =>
        if !is_json_ws(ch) {
          raise JsonArrayError(
            kind=Syntax,
            message="Unexpected trailing character '\{ch}' after JSON array",
            offset=Some(self.offset),
          )
        }
    }
    self.offset += 1
  }
  out
}

///|
fn RootArrayScanner::end(
  self : RootArrayScanner,
) -> Array[@json.Json] raise JsonArrayError {
  match self.state {
    Finished => []
    _ =>
      raise JsonArrayError(
        kind=Syntax,
        message="Unexpected end of input while reading JSON array",
        offset=Some(self.offset),
      )
  }
}

///|
fn json_pointer_is_array_index(tok : String) -> Bool {
  if tok.is_empty() || tok.length() > 10 {
    return false
  }
  if tok.has_prefix("0") {
    return tok.length() == 1
  }
  for ch in tok {
    if ch < '0' || ch > '9' {
      return false
    }
  }
  true
}

///|
#derive(Eq)
priv enum JsonPointerState {
  Value
  ObjectStart
  ObjectKey
  ObjectColon
  ObjectValue
  ObjectNext
  ArrayStart
  ArrayValue
  ArrayNext
  End
}

///|
#derive(Eq)
priv enum JsonPointerCapture {
  NoCapture
  Skip
  Element
  Key
}

///|
priv struct JsonPointerFrame {
  is_object : Bool
  // Whether this is the selected array.
  target : Bool
  // Whether the pointer token for this container has been found.
  mut found : Bool
  mut index : Int32
}

///|
/// Streaming scanner for a non-empty RFC 6901 pointer, ported from Effect's
/// `JsonArray` scanner. It walks the containers along the pointer and the
/// selected array; every other value is captured whole (bounded by
/// `max_depth` and `max_element_size`) and validated with `@json.parse`:
/// elements are emitted, keys are matched against the pointer, and the rest
/// is discarded. Memory is bounded by the largest single value, not the
/// document.
priv struct JsonPointerScanner {
  tokens : Array[String]
  // The array index selected by each token, or -1 when it is not an index.
  indices : Array[Int32]
  max_depth : Int32
  max_element_size : Int32
  mut state : JsonPointerState
  frames : Array[JsonPointerFrame]
  mut key : String
  mut started : Bool
  // The offset of the start of the current chunk.
  mut base : Int32
  mut capture : JsonPointerCapture
  mut start : Int32
  buffer : StringBuilder
  mut buffer_len : Int32
  mut scalar : Bool
  mut depth : Int32
  mut in_string : Bool
  mut escape : Bool
}

///|
fn json_pointer_token_index(tok : String) -> Int32 {
  if !json_pointer_is_array_index(tok) {
    return -1
  }
  let mut acc = 0L
  for ch in tok {
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
  }
  if acc > 2147483647L {
    -1
  } else {
    acc.to_int()
  }
}

///|
fn JsonPointerScanner::new(
  tokens : Array[String],
  max_depth : Int32,
  max_element_size : Int32,
) -> JsonPointerScanner {
  {
    tokens,
    indices: tokens.map(json_pointer_token_index),
    max_depth,
    max_element_size,
    state: Value,
    frames: [],
    key: "",
    started: false,
    base: 0,
    capture: NoCapture,
    start: 0,
    buffer: StringBuilder(),
    buffer_len: 0,
    scalar: false,
    depth: 0,
    in_string: false,
    escape: false,
  }
}

///|
fn json_pointer_escape_token(tok : String) -> String {
  tok.replace_all(old="~", new="~0").replace_all(old="/", new="~1")
}

///|
fn JsonPointerScanner::prefix(
  self : JsonPointerScanner,
  length : Int32,
  extra? : String,
) -> String {
  let buf = StringBuilder()
  for i in 0..<length {
    buf.write_char('/')
    buf.write_string(json_pointer_escape_token(self.tokens[i]))
  }
  if extra is Some(tok) {
    buf.write_char('/')
    buf.write_string(json_pointer_escape_token(tok))
  }
  @json.Json::string(buf.to_string()).stringify()
}

///|
/// Names the value being captured, for limit errors.
fn JsonPointerScanner::subject(self : JsonPointerScanner) -> String {
  match self.capture {
    Element => "Element"
    Key => "Key in \{self.prefix(self.frames.length() - 1)}"
    _ => {
      let depth = self.frames.length() - 1
      let frame = self.frames[depth]
      let token = if frame.is_object {
        self.key
      } else {
        (frame.index - 1).to_string()
      }
      "Value outside the selected array at \{self.prefix(depth, extra=token)}"
    }
  }
}

///|
fn json_value_start(ch : Char) -> Bool {
  ch == '"' ||
  ch == '[' ||
  ch == '{' ||
  ch == '-' ||
  (ch >= '0' && ch <= '9') ||
  ch == 'f' ||
  ch == 'n' ||
  ch == 't'
}

///|
fn JsonPointerScanner::append(
  self : JsonPointerScanner,
  ch : Char,
) -> Unit raise JsonArrayError {
  self.buffer.write_char(ch)
  self.buffer_len += 1
  if self.max_element_size > 0 && self.buffer_len > self.max_element_size {
    raise JsonArrayError(
      kind=Limit,
      message="\{self.subject()} exceeded max_element_size of \{self.max_element_size}",
      offset=Some(self.start),
    )
  }
}

///|
fn JsonPointerScanner::fail_depth(self : JsonPointerScanner) -> JsonArrayError {
  JsonArrayError(
    kind=Limit,
    message="\{self.subject()} exceeded max_depth of \{self.max_depth}",
    offset=Some(self.start),
  )
}

///|
fn JsonPointerScanner::complete(
  self : JsonPointerScanner,
  out : Array[@json.Json],
) -> Unit raise JsonArrayError {
  let source = self.buffer.to_string()
  self.buffer.reset()
  self.buffer_len = 0
  let mode = self.capture
  self.capture = NoCapture
  let value = @json.parse(source, max_nesting_depth=self.max_depth) catch {
    err =>
      raise JsonArrayError(
        kind=Syntax,
        message="Invalid JSON value: \{err}",
        offset=Some(self.start),
      )
  }
  match mode {
    Element => out.push(value)
    Key =>
      self.key = match value {
        String(s) => s
        _ => ""
      }
    _ => ()
  }
}

///|
/// Continue the captured value from `i`; returns the index after the value,
/// or the chunk length when it continues into the next chunk.
fn JsonPointerScanner::scan(
  self : JsonPointerScanner,
  chars : ArrayView[Char],
  from : Int32,
  out : Array[@json.Json],
) -> Int32 raise JsonArrayError {
  let n = chars.length()
  let mut i = from
  if self.scalar {
    while i < n {
      let c = chars[i]
      if is_json_ws(c) || c == ',' || c == ']' || c == '}' {
        self.complete(out)
        return i
      }
      self.append(c)
      i += 1
    }
    return n
  }
  while i < n {
    let c = chars[i]
    self.append(c)
    i += 1
    if self.in_string {
      if self.escape {
        self.escape = false
      } else if c == '\\' {
        self.escape = true
      } else if c == '"' {
        self.in_string = false
        if self.depth == 0 {
          self.complete(out)
          return i
        }
      }
    } else if c == '"' {
      self.in_string = true
    } else if c == '[' || c == '{' {
      self.depth += 1
      if self.depth > self.max_depth {
        raise self.fail_depth()
      }
    } else if c == ']' || c == '}' {
      self.depth -= 1
      if self.depth == 0 {
        self.complete(out)
        return i
      }
    }
  }
  n
}

///|
/// Start capturing the value that begins at `i`.
fn JsonPointerScanner::begin(
  self : JsonPointerScanner,
  mode : JsonPointerCapture,
  chars : ArrayView[Char],
  i : Int32,
  out : Array[@json.Json],
) -> Int32 raise JsonArrayError {
  let c = chars[i]
  self.capture = mode
  self.start = self.base + i
  self.in_string = c == '"'
  self.escape = false
  self.depth = if c == '[' || c == '{' { 1 } else { 0 }
  self.scalar = !self.in_string && self.depth == 0
  if self.depth > self.max_depth {
    raise self.fail_depth()
  }
  if self.scalar {
    return self.scan(chars, i, out)
  }
  self.append(c)
  self.scan(chars, i + 1, out)
}

///|
fn JsonPointerScanner::close(
  self : JsonPointerScanner,
  i : Int32,
) -> Int32 raise JsonArrayError {
  guard self.frames.pop() is Some(frame) else { return i + 1 }
  if !frame.target && !frame.found {
    raise JsonArrayError(
      kind=Pointer,
      message="No value at \{self.prefix(self.frames.length() + 1)}",
      offset=Some(self.base + i),
    )
  }
  self.state = match self.frames.last() {
    None => End
    Some(parent) => if parent.is_object { ObjectNext } else { ArrayNext }
  }
  i + 1
}

///|
/// Handle one structural character and return the next index.
fn JsonPointerScanner::step(
  self : JsonPointerScanner,
  chars : ArrayView[Char],
  i : Int32,
  c : Char,
  out : Array[@json.Json],
) -> Int32 raise JsonArrayError {
  let depth = self.frames.length()
  match self.state {
    Value => {
      let target = depth == self.tokens.length()
      if c == '[' || (c == '{' && !target) {
        self.frames.push({
          is_object: c == '{',
          target,
          found: false,
          index: 0,
        })
        self.state = if c == '{' { ObjectStart } else { ArrayStart }
        return i + 1
      }
      if json_value_start(c) {
        let expected = if target { "an array" } else { "an object or array" }
        raise JsonArrayError(
          kind=Pointer,
          message="Expected \{expected} at \{self.prefix(depth)}",
          offset=Some(self.base + i),
        )
      }
    }
    ObjectStart | ObjectKey => {
      if c == '"' {
        self.state = ObjectColon
        return self.begin(Key, chars, i, out)
      }
      if c == '}' && self.state == ObjectStart {
        return self.close(i)
      }
    }
    ObjectColon =>
      if c == ':' {
        let frame = self.frames[depth - 1]
        if self.key == self.tokens[depth - 1] {
          if frame.found {
            raise JsonArrayError(
              kind=Pointer,
              message="Duplicate key \{@json.Json::string(self.key).stringify()} along the pointer",
              offset=Some(self.base + i),
            )
          }
          frame.found = true
          self.state = Value
        } else {
          self.state = ObjectValue
        }
        return i + 1
      }
    ObjectValue =>
      if json_value_start(c) {
        self.state = ObjectNext
        return self.begin(Skip, chars, i, out)
      }
    ObjectNext | ArrayNext => {
      let is_object = self.state == ObjectNext
      if c == ',' {
        self.state = if is_object { ObjectKey } else { ArrayValue }
        return i + 1
      }
      if c == (if is_object { '}' } else { ']' }) {
        return self.close(i)
      }
    }
    ArrayStart | ArrayValue => {
      if c == ']' && self.state == ArrayStart {
        return self.close(i)
      }
      if json_value_start(c) {
        let frame = self.frames[depth - 1]
        self.state = ArrayNext
        if frame.target {
          return self.begin(Element, chars, i, out)
        }
        let index = frame.index
        frame.index += 1
        if index == self.indices[depth - 1] {
          frame.found = true
          self.state = Value
          return i
        }
        return self.begin(Skip, chars, i, out)
      }
    }
    End => ()
  }
  let message = if self.state == End {
    "Unexpected content after the document"
  } else {
    "Unexpected character '\{c}'"
  }
  raise JsonArrayError(kind=Syntax, message~, offset=Some(self.base + i))
}

///|
fn JsonPointerScanner::feed(
  self : JsonPointerScanner,
  chunk : StringView,
) -> Array[@json.Json] raise JsonArrayError {
  let out : Array[@json.Json] = []
  let chars = chunk.to_array()
  let n = chars.length()
  let mut i = 0
  if !self.started && n > 0 {
    self.started = true
    if chars[0] == '\u{feff}' {
      i = 1
    }
  }
  if self.capture != NoCapture {
    i = self.scan(chars[:], i, out)
  }
  while i < n {
    let c = chars[i]
    i = if is_json_ws(c) { i + 1 } else { self.step(chars[:], i, c, out) }
  }
  self.base += n
  out
}

///|
fn JsonPointerScanner::end(
  self : JsonPointerScanner,
) -> Unit raise JsonArrayError {
  if self.state != End || self.capture != NoCapture {
    raise JsonArrayError(
      kind=Syntax,
      message="Unexpected end of input while reading JSON document",
      offset=Some(self.base),
    )
  }
}

///|
/// Synchronously decode a JSON array (or nested array located by RFC 6901 `pointer`) from a string.
///
/// Limits, as in Effect's `JsonArray`: `max_depth` (default
/// `ENCODING_DEFAULT_MAX_DEPTH`, 256, below Effect's 1000 so the recursive
/// element parse stays within every target's stack) bounds the nesting of
/// arrays and objects inside one value (an array or object element has depth
/// 1), and `max_element_size` (`<= 0` disables it) bounds the length of one
/// value. With a `pointer`, the containers along the pointer are walked
/// without buffering, and both limits also apply to every value outside the
/// selected array (and to object keys), which are validated and discarded.
/// `Pointer` errors report a missing target, a target that is not an array, a
/// scalar along the pointer, or a key repeated along the pointer.
pub fn JsonArray::parse_string(
  input : StringView,
  pointer~ : String = "",
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
  max_element_size~ : Int32 = 16777216,
) -> Array[@json.Json] raise JsonArrayError {
  let tokens = parse_json_pointer_tokens(pointer)
  if tokens.is_empty() {
    let scanner = RootArrayScanner::new(max_depth, max_element_size)
    let items = scanner.feed(input)
    let _ = scanner.end()
    items
  } else {
    let scanner = JsonPointerScanner::new(tokens, max_depth, max_element_size)
    let items = scanner.feed(input)
    scanner.end()
    items
  }
}

///|
/// Synchronously encode a slice of `@json.Json` values as a compact JSON array string.
pub fn JsonArray::stringify(values : ArrayView[@json.Json]) -> String {
  let buf = StringBuilder()
  buf.write_char('[')
  for i in 0..<values.length() {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(values[i].stringify())
  }
  buf.write_char(']')
  buf.to_string()
}

///|
/// Create a streaming `Channel` that decodes JSON array string chunks into `@json.Json` elements.
///
/// Each output chunk holds the elements completed by one input chunk, also
/// when a `pointer` selects a nested array: memory stays bounded by the
/// largest single value rather than the whole document. See
/// `JsonArray::parse_string` for the `max_depth` and `max_element_size`
/// limits and pointer errors.
pub fn JsonArray::decode_string(
  pointer~ : String = "",
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
  max_element_size~ : Int32 = 16777216,
) -> @Stream.Channel[
  @json.Json,
  String,
  JsonArrayError,
  JsonArrayError,
  Unit,
  Unit,
] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let scanner = RootArrayScanner::new(max_depth, max_element_size)
    let mut pointer_scanner : JsonPointerScanner? = None
    let mut done = false
    async fn() -> @Stream.ChannelStep[@json.Json, JsonArrayError, Unit] noraise {
      if done {
        return Done(())
      }
      let tokens = parse_json_pointer_tokens(pointer) catch {
        err => {
          done = true
          return Halt(@Concurrent.Cause::fail(err))
        }
      }
      while true {
        match upstream.next() {
          Emit(chunks) =>
            if tokens.is_empty() {
              let out : Array[@json.Json] = []
              for chunk in chunks {
                let xs = scanner.feed(chunk) catch {
                  err => {
                    done = true
                    return Halt(@Concurrent.Cause::fail(err))
                  }
                }
                for x in xs {
                  out.push(x)
                }
              }
              if !out.is_empty() {
                return Emit(out)
              }
            } else {
              let ps = match pointer_scanner {
                Some(ps) => ps
                None => {
                  let ps = JsonPointerScanner::new(
                    tokens, max_depth, max_element_size,
                  )
                  pointer_scanner = Some(ps)
                  ps
                }
              }
              let out : Array[@json.Json] = []
              for chunk in chunks {
                let xs = ps.feed(chunk) catch {
                  err => {
                    done = true
                    return Halt(@Concurrent.Cause::fail(err))
                  }
                }
                for x in xs {
                  out.push(x)
                }
              }
              if !out.is_empty() {
                return Emit(out)
              }
            }
          Done(_) => {
            done = true
            if tokens.is_empty() {
              let _ = scanner.end() catch {
                err => return Halt(@Concurrent.Cause::fail(err))
              }
              return Done(())
            } else {
              let ps = match pointer_scanner {
                Some(ps) => ps
                None =>
                  JsonPointerScanner::new(tokens, max_depth, max_element_size)
              }
              ps.end() catch {
                err => return Halt(@Concurrent.Cause::fail(err))
              }
              return Done(())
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
  })
}

///|
/// Create a streaming `Channel` that decodes UTF-8 JSON array byte chunks into `@json.Json` elements.
pub fn JsonArray::decode(
  pointer~ : String = "",
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
  max_element_size~ : Int32 = 16777216,
) -> @Stream.Channel[
  @json.Json,
  Bytes,
  JsonArrayError,
  JsonArrayError,
  Unit,
  Unit,
] {
  let utf8_ch : @Stream.Channel[
    String,
    Bytes,
    JsonArrayError,
    JsonArrayError,
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let dec = Utf8StreamDecoder::new()
    let mut done = false
    async fn() -> @Stream.ChannelStep[String, JsonArrayError, Unit] noraise {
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
                      JsonArrayError(kind=Syntax, message=msg, offset=None),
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
                    JsonArrayError(kind=Syntax, message=msg, offset=None),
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
  })
  utf8_ch.pipe_to_or_fail(
    JsonArray::decode_string(pointer~, max_depth~, max_element_size~),
  )
}

///|
fn[A] json_array_decode_stage(
  schema : @Schema.Schema[A],
) -> @Stream.Channel[A, @json.Json, JsonArrayError, JsonArrayError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[A, JsonArrayError, Unit] noraise {
      match upstream.next() {
        Emit(items) => {
          let out : Array[A] = []
          for item in items {
            match schema.decode_result(item) {
              Ok(v) => out.push(v)
              Err(issue) =>
                return Halt(
                  @Concurrent.Cause::fail(
                    JsonArrayError(
                      kind=Schema,
                      message=issue.format(),
                      offset=None,
                    ),
                  ),
                )
            }
          }
          Emit(out)
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Create a streaming `Channel` that decodes JSON array string chunks into typed values via `@Schema.Schema[A]`.
pub fn[A] JsonArray::decode_schema_string(
  schema : @Schema.Schema[A],
  pointer~ : String = "",
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
  max_element_size~ : Int32 = 16777216,
) -> @Stream.Channel[A, String, JsonArrayError, JsonArrayError, Unit, Unit] {
  JsonArray::decode_string(pointer~, max_depth~, max_element_size~).pipe_to_or_fail(
    json_array_decode_stage(schema),
  )
}

///|
/// Create a streaming `Channel` that decodes UTF-8 JSON array byte chunks into typed values via `@Schema.Schema[A]`.
pub fn[A] JsonArray::decode_schema(
  schema : @Schema.Schema[A],
  pointer~ : String = "",
  max_depth~ : Int32 = ENCODING_DEFAULT_MAX_DEPTH,
  max_element_size~ : Int32 = 16777216,
) -> @Stream.Channel[A, Bytes, JsonArrayError, JsonArrayError, Unit, Unit] {
  JsonArray::decode(pointer~, max_depth~, max_element_size~).pipe_to_or_fail(
    json_array_decode_stage(schema),
  )
}

///|
/// Create a streaming `Channel` that encodes `@json.Json` elements into a single JSON array string stream.
pub fn JsonArray::encode_string() -> @Stream.Channel[
  String,
  @json.Json,
  JsonArrayError,
  JsonArrayError,
  Unit,
  Unit,
] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let mut started = false
    let mut closed = false
    async fn() -> @Stream.ChannelStep[String, JsonArrayError, Unit] noraise {
      if closed {
        return Done(())
      }
      match upstream.next() {
        Emit(items) => {
          let buf = StringBuilder()
          for item in items {
            if !started {
              buf.write_char('[')
              started = true
            } else {
              buf.write_char(',')
            }
            buf.write_string(item.stringify())
          }
          Emit([buf.to_string()])
        }
        Done(_) => {
          closed = true
          if !started {
            Emit(["[]"])
          } else {
            Emit(["]"])
          }
        }
        Halt(cause) => {
          closed = true
          Halt(cause)
        }
      }
    }
  })
}

///|
/// Create a streaming `Channel` that encodes `@json.Json` elements into UTF-8 JSON array bytes.
pub fn JsonArray::encode() -> @Stream.Channel[
  Bytes,
  @json.Json,
  JsonArrayError,
  JsonArrayError,
  Unit,
  Unit,
] {
  JsonArray::encode_string().map_out(s => @utf8.encode(s))
}

///|
/// Create a streaming `Channel` that encodes typed values via `@Schema.Schema[A]` into a JSON array string stream.
pub fn[A] JsonArray::encode_schema_string(
  schema : @Schema.Schema[A],
) -> @Stream.Channel[String, A, JsonArrayError, JsonArrayError, Unit, Unit] {
  let to_json : @Stream.Channel[
    @json.Json,
    A,
    JsonArrayError,
    JsonArrayError,
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[@json.Json, JsonArrayError, Unit] noraise {
      match upstream.next() {
        Emit(items) => {
          let out : Array[@json.Json] = []
          for item in items {
            match schema.encode_result(item) {
              Ok(j) => out.push(j)
              Err(issue) =>
                return Halt(
                  @Concurrent.Cause::fail(
                    JsonArrayError(
                      kind=Schema,
                      message=issue.format(),
                      offset=None,
                    ),
                  ),
                )
            }
          }
          Emit(out)
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
  to_json.pipe_to_or_fail(JsonArray::encode_string())
}

///|
/// Create a streaming `Channel` that encodes typed values via `@Schema.Schema[A]` into UTF-8 JSON array bytes.
pub fn[A] JsonArray::encode_schema(
  schema : @Schema.Schema[A],
) -> @Stream.Channel[Bytes, A, JsonArrayError, JsonArrayError, Unit, Unit] {
  JsonArray::encode_schema_string(schema).map_out(s => @utf8.encode(s))
}
