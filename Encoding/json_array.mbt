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
  let v = @json.parse(raw) catch {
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
fn resolve_pointer_array(
  doc : @json.Json,
  tokens : ArrayView[String],
) -> Array[@json.Json] raise JsonArrayError {
  let mut cur = doc
  for tok in tokens {
    match cur {
      Object(map) =>
        match map.get(tok) {
          Some(next) => cur = next
          None =>
            raise JsonArrayError(
              kind=Pointer,
              message="JSON Pointer key '\{tok}' not found",
              offset=None,
            )
        }
      Array(arr) => {
        let idx = @string.parse_int(tok) catch {
          _ =>
            raise JsonArrayError(
              kind=Pointer,
              message="Invalid array index '\{tok}' in JSON Pointer",
              offset=None,
            )
        }
        if idx < 0 || idx >= arr.length() {
          raise JsonArrayError(
            kind=Pointer,
            message="JSON Pointer index \{idx} out of bounds",
            offset=None,
          )
        }
        cur = arr[idx]
      }
      _ =>
        raise JsonArrayError(
          kind=Pointer,
          message="Cannot traverse through scalar at pointer token '\{tok}'",
          offset=None,
        )
    }
  }
  match cur {
    Array(arr) => arr
    _ =>
      raise JsonArrayError(
        kind=Pointer,
        message="Target value at JSON Pointer is not an array",
        offset=None,
      )
  }
}

///|
fn json_array_check_doc_depth(
  input : StringView,
  max_depth : Int32,
) -> Unit raise JsonArrayError {
  let mut depth = 0
  let mut in_string = false
  let mut escaped = false
  let mut offset = 0
  for ch in input {
    if in_string {
      if escaped {
        escaped = false
      } else if ch == '\\' {
        escaped = true
      } else if ch == '"' {
        in_string = false
      }
    } else if ch == '"' {
      in_string = true
      escaped = false
    } else if ch == '[' || ch == '{' {
      depth += 1
      if max_depth >= 0 && depth > max_depth {
        raise JsonArrayError(
          kind=Limit,
          message="JSON document exceeded max_depth of \{max_depth}",
          offset=Some(offset),
        )
      }
    } else if ch == ']' || ch == '}' {
      if depth > 0 {
        depth -= 1
      }
    }
    offset += 1
  }
}

///|
/// Synchronously decode a JSON array (or nested array located by RFC 6901 `pointer`) from a string.
pub fn JsonArray::parse_string(
  input : StringView,
  pointer~ : String = "",
  max_depth~ : Int32 = 1000,
  max_element_size~ : Int32 = 16777216,
) -> Array[@json.Json] raise JsonArrayError {
  let tokens = parse_json_pointer_tokens(pointer)
  if tokens.is_empty() {
    let scanner = RootArrayScanner::new(max_depth, max_element_size)
    let items = scanner.feed(input)
    let _ = scanner.end()
    items
  } else {
    json_array_check_doc_depth(input, max_depth)
    let doc = @json.parse(input) catch {
      err =>
        raise JsonArrayError(
          kind=Syntax,
          message="Invalid JSON document: \{err}",
          offset=None,
        )
    }
    resolve_pointer_array(doc, tokens)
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
pub fn JsonArray::decode_string(
  pointer~ : String = "",
  max_depth~ : Int32 = 1000,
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
    let full_buf = StringBuilder()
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
              for chunk in chunks {
                full_buf.write_string(chunk)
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
              let full_str = full_buf.to_string()
              let _ = json_array_check_doc_depth(full_str, max_depth) catch {
                err => return Halt(@Concurrent.Cause::fail(err))
              }
              let doc = @json.parse(full_str) catch {
                err =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      JsonArrayError(
                        kind=Syntax,
                        message="Invalid JSON document: \{err}",
                        offset=None,
                      ),
                    ),
                  )
              }
              let arr = resolve_pointer_array(doc, tokens) catch {
                err => return Halt(@Concurrent.Cause::fail(err))
              }
              if arr.is_empty() {
                return Done(())
              } else {
                return Emit(arr)
              }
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
  max_depth~ : Int32 = 1000,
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
  max_depth~ : Int32 = 1000,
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
  max_depth~ : Int32 = 1000,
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
