/// - **Overlay**: raii-async — Newline-Delimited JSON (NDJSON) streaming channels, Schema codecs, and duplex conduits.

///|
/// Phase in which an NDJSON error occurred.
#derive(Eq, @debug.Debug)
pub(all) enum NdjsonErrorKind {
  Pack
  Unpack
}

///|
pub impl Show for NdjsonErrorKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend NdjsonErrorKind with Show::{output}

///|
/// Specific reason an NDJSON decoder rejected a line.
#derive(Eq, @debug.Debug)
pub(all) enum NdjsonErrorReason {
  InvalidJson
  InvalidUtf8
  LineTooLarge
  Schema
}

///|
pub impl Show for NdjsonErrorReason with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend NdjsonErrorReason with Show::{output}

///|
/// Error raised when NDJSON packing or unpacking fails.
#derive(Eq, @debug.Debug)
pub(all) suberror NdjsonError {
  NdjsonError(
    kind~ : NdjsonErrorKind,
    reason~ : NdjsonErrorReason?,
    unterminated~ : Bool,
    message~ : String,
  )
}

///|
/// Return the `NdjsonErrorKind` of `self`.
pub fn NdjsonError::kind(self : NdjsonError) -> NdjsonErrorKind {
  match self {
    NdjsonError(kind~, ..) => kind
  }
}

///|
/// Return the optional `NdjsonErrorReason` of `self`.
pub fn NdjsonError::reason(self : NdjsonError) -> NdjsonErrorReason? {
  match self {
    NdjsonError(reason~, ..) => reason
  }
}

///|
/// Return whether `self` occurred on an unterminated final line.
pub fn NdjsonError::unterminated(self : NdjsonError) -> Bool {
  match self {
    NdjsonError(unterminated~, ..) => unterminated
  }
}

///|
/// Return the diagnostic message of `self`.
pub fn NdjsonError::message(self : NdjsonError) -> String {
  match self {
    NdjsonError(message~, ..) => message
  }
}

///|
/// Render `self` as a formatted diagnostic string.
pub fn NdjsonError::to_string(self : NdjsonError) -> String {
  match self {
    NdjsonError(kind~, reason~, unterminated~, message~) =>
      match reason {
        Some(r) =>
          "NdjsonError(\{kind}, \{r}, unterminated=\{unterminated}): \{message}"
        None => "NdjsonError(\{kind}): \{message}"
      }
  }
}

///|
pub impl Show for NdjsonError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend NdjsonError with Show::{output}

///|
/// Namespace for NDJSON (Newline-Delimited JSON) codecs and duplex channels.
pub(all) struct Ndjson {}

///|
fn ndjson_parse_line(
  line : String,
  unterminated : Bool,
) -> @json.Json raise NdjsonError {
  let trimmed = if line.has_suffix("\r") {
    line[:line.length() - 1].to_owned()
  } else {
    line
  }
  if json_nesting_exceeds(trimmed, ENCODING_DEFAULT_MAX_DEPTH) {
    raise NdjsonError(
      kind=Unpack,
      reason=Some(InvalidJson),
      unterminated~,
      message="JSON line exceeds the maximum nesting depth",
    )
  }
  @json.parse(trimmed) catch {
    err =>
      raise NdjsonError(
        kind=Unpack,
        reason=Some(InvalidJson),
        unterminated~,
        message="Invalid JSON line: \{err}",
      )
  }
}

///|
fn ndjson_is_blank(line : String) -> Bool {
  for ch in line {
    if ch != ' ' && ch != '\t' && ch != '\r' {
      return false
    }
  }
  true
}

///|
fn ndjson_char_utf8_len(ch : Char) -> Int32 {
  let cp = ch.to_int()
  if cp <= 0x7F {
    1
  } else if cp <= 0x7FF {
    2
  } else if cp <= 0xFFFF {
    3
  } else {
    4
  }
}

///|
/// Synchronously parse an NDJSON string into an array of `@json.Json` values.
pub fn Ndjson::parse_all(
  input : StringView,
  ignore_empty_lines~ : Bool = false,
) -> Array[@json.Json] raise NdjsonError {
  let out : Array[@json.Json] = []
  let buf = StringBuilder()
  let mut has_chars = false
  let mut first_char = true
  let mut pending_cr = false
  for ch in input {
    if first_char {
      first_char = false
      if ch == '\u{feff}' {
        continue
      }
    }
    if pending_cr {
      pending_cr = false
      if ch == '\n' {
        continue
      }
    }
    if ch == '\r' || ch == '\n' {
      let line = buf.to_string()
      buf.reset()
      has_chars = false
      if ch == '\r' {
        pending_cr = true
      }
      if ignore_empty_lines && ndjson_is_blank(line) {
        continue
      }
      out.push(ndjson_parse_line(line, false))
    } else {
      buf.write_char(ch)
      has_chars = true
    }
  }
  if has_chars {
    let line = buf.to_string()
    if !(ignore_empty_lines && ndjson_is_blank(line)) {
      out.push(ndjson_parse_line(line, true))
    }
  }
  out
}

///|
/// Synchronously stringify an array of `@json.Json` values as NDJSON with a trailing newline.
pub fn Ndjson::stringify_all(values : ArrayView[@json.Json]) -> String {
  if values.is_empty() {
    return ""
  }
  let buf = StringBuilder()
  for v in values {
    buf.write_string(v.stringify())
    buf.write_char('\n')
  }
  buf.to_string()
}

///|
/// Create a `Channel` that encodes `@json.Json` values into newline-delimited JSON strings.
pub fn Ndjson::encode_string() -> @Stream.Channel[
  String,
  @json.Json,
  NdjsonError,
  NdjsonError,
  Unit,
  Unit,
] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[String, NdjsonError, Unit] noraise {
      match upstream.next() {
        Emit(items) => {
          let buf = StringBuilder()
          for item in items {
            buf.write_string(item.stringify())
            buf.write_char('\n')
          }
          Emit([buf.to_string()])
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Create a `Channel` that encodes `@json.Json` values into UTF-8 NDJSON byte chunks.
pub fn Ndjson::encode() -> @Stream.Channel[
  Bytes,
  @json.Json,
  NdjsonError,
  NdjsonError,
  Unit,
  Unit,
] {
  Ndjson::encode_string().map_out(s => @utf8.encode(s))
}

///|
/// Create a `Channel` that encodes typed values via `@Schema.Schema[A]` into NDJSON strings.
pub fn[A] Ndjson::encode_schema_string(
  schema : @Schema.Schema[A],
) -> @Stream.Channel[String, A, NdjsonError, NdjsonError, Unit, Unit] {
  let to_json : @Stream.Channel[
    @json.Json,
    A,
    NdjsonError,
    NdjsonError,
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[@json.Json, NdjsonError, Unit] noraise {
      match upstream.next() {
        Emit(items) => {
          let out : Array[@json.Json] = []
          for item in items {
            match schema.encode_result(item) {
              Ok(j) => out.push(j)
              Err(issue) =>
                return Halt(
                  @Concurrent.Cause::fail(
                    NdjsonError(
                      kind=Pack,
                      reason=Some(Schema),
                      unterminated=false,
                      message=issue.format(),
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
  to_json.pipe_to_or_fail(Ndjson::encode_string())
}

///|
/// Create a `Channel` that encodes typed values via `@Schema.Schema[A]` into UTF-8 NDJSON bytes.
pub fn[A] Ndjson::encode_schema(
  schema : @Schema.Schema[A],
) -> @Stream.Channel[Bytes, A, NdjsonError, NdjsonError, Unit, Unit] {
  Ndjson::encode_schema_string(schema).map_out(s => @utf8.encode(s))
}

///|
/// Create a `Channel` that decodes NDJSON string chunks into `@json.Json` values.
pub fn Ndjson::decode_string(
  ignore_empty_lines~ : Bool = false,
  max_line_bytes~ : Int32 = 0,
) -> @Stream.Channel[@json.Json, String, NdjsonError, NdjsonError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let carry = StringBuilder()
    let mut carry_bytes = 0
    let mut first_char = true
    let mut pending_cr = false
    let mut pending_failure : NdjsonError? = None
    let mut done = false
    async fn() -> @Stream.ChannelStep[@json.Json, NdjsonError, Unit] noraise {
      match pending_failure {
        Some(err) => {
          pending_failure = None
          done = true
          return Halt(@Concurrent.Cause::fail(err))
        }
        None => ()
      }
      if done {
        return Done(())
      }
      while true {
        match upstream.next() {
          Emit(chunks) => {
            let out : Array[@json.Json] = []
            let mut failed = false
            for chunk in chunks {
              if failed {
                break
              }
              for ch in chunk {
                if first_char {
                  first_char = false
                  if ch == '\u{feff}' {
                    continue
                  }
                }
                if pending_cr {
                  pending_cr = false
                  if ch == '\n' {
                    continue
                  }
                }
                if ch == '\r' || ch == '\n' {
                  let line = carry.to_string()
                  carry.reset()
                  carry_bytes = 0
                  if ch == '\r' {
                    pending_cr = true
                  }
                  if ignore_empty_lines && ndjson_is_blank(line) {
                    continue
                  }
                  let v = ndjson_parse_line(line, false) catch {
                    err => {
                      pending_failure = Some(err)
                      failed = true
                      break
                    }
                  }
                  out.push(v)
                } else {
                  carry.write_char(ch)
                  carry_bytes += ndjson_char_utf8_len(ch)
                  if max_line_bytes > 0 && carry_bytes > max_line_bytes {
                    pending_failure = Some(
                      NdjsonError(
                        kind=Unpack,
                        reason=Some(LineTooLarge),
                        unterminated=false,
                        message="NDJSON line exceeded max_line_bytes of \{max_line_bytes}",
                      ),
                    )
                    failed = true
                    break
                  }
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
            match pending_failure {
              Some(err) => {
                pending_failure = None
                done = true
                return Halt(@Concurrent.Cause::fail(err))
              }
              None => ()
            }
          }
          Done(_) => {
            done = true
            if carry_bytes > 0 {
              let line = carry.to_string()
              carry.reset()
              carry_bytes = 0
              if !(ignore_empty_lines && ndjson_is_blank(line)) {
                let v = ndjson_parse_line(line, true) catch {
                  err => return Halt(@Concurrent.Cause::fail(err))
                }
                return Emit([v])
              }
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
fn ndjson_decode_line_bytes(
  line_bytes : Bytes,
  ignore_empty_lines : Bool,
  unterminated : Bool,
) -> @json.Json? raise NdjsonError {
  let line = @utf8.decode(line_bytes) catch {
    _ =>
      raise NdjsonError(
        kind=Unpack,
        reason=Some(InvalidUtf8),
        unterminated~,
        message="Invalid UTF-8 byte sequence",
      )
  }
  if ignore_empty_lines && ndjson_is_blank(line) {
    return None
  }
  Some(ndjson_parse_line(line, unterminated))
}

///|
/// Create a `Channel` that decodes UTF-8 NDJSON byte chunks into `@json.Json` values.
pub fn Ndjson::decode(
  ignore_empty_lines~ : Bool = false,
  max_line_bytes~ : Int32 = 0,
) -> @Stream.Channel[@json.Json, Bytes, NdjsonError, NdjsonError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let carry = Buffer()
    let mut carry_bytes = 0
    // 0: awaiting byte 0, 1: saw 0xEF, 2: saw 0xEF 0xBB, 3: BOM check complete
    let mut bom_state = 0
    let mut pending_cr = false
    let mut pending_failure : NdjsonError? = None
    let mut done = false
    let push_byte = fn(b : Byte, out : Array[@json.Json]) -> NdjsonError? {
      if pending_cr {
        pending_cr = false
        if b == b'\n' {
          return None
        }
      }
      if b == b'\r' || b == b'\n' {
        let line_bytes = carry.to_bytes()
        carry.reset()
        carry_bytes = 0
        if b == b'\r' {
          pending_cr = true
        }
        let parsed = ndjson_decode_line_bytes(
          line_bytes, ignore_empty_lines, false,
        ) catch {
          err => return Some(err)
        }
        match parsed {
          Some(v) => out.push(v)
          None => ()
        }
        None
      } else {
        carry.write_byte(b)
        carry_bytes += 1
        if max_line_bytes > 0 && carry_bytes > max_line_bytes {
          Some(
            NdjsonError(
              kind=Unpack,
              reason=Some(LineTooLarge),
              unterminated=false,
              message="NDJSON line exceeded max_line_bytes of \{max_line_bytes}",
            ),
          )
        } else {
          None
        }
      }
    }
    async fn() -> @Stream.ChannelStep[@json.Json, NdjsonError, Unit] noraise {
      match pending_failure {
        Some(err) => {
          pending_failure = None
          done = true
          return Halt(@Concurrent.Cause::fail(err))
        }
        None => ()
      }
      if done {
        return Done(())
      }
      while true {
        match upstream.next() {
          Emit(chunks) => {
            let out : Array[@json.Json] = []
            let mut failed = false
            for chunk in chunks {
              if failed {
                break
              }
              for i in 0..<chunk.length() {
                let b = chunk[i]
                if bom_state == 0 {
                  if b == b'\xef' {
                    bom_state = 1
                    continue
                  }
                  bom_state = 3
                } else if bom_state == 1 {
                  if b == b'\xbb' {
                    bom_state = 2
                    continue
                  }
                  bom_state = 3
                  match push_byte(b'\xef', out) {
                    Some(err) => {
                      pending_failure = Some(err)
                      failed = true
                      break
                    }
                    None => ()
                  }
                } else if bom_state == 2 {
                  if b == b'\xbf' {
                    bom_state = 3
                    continue
                  }
                  bom_state = 3
                  match push_byte(b'\xef', out) {
                    Some(err) => {
                      pending_failure = Some(err)
                      failed = true
                      break
                    }
                    None => ()
                  }
                  match push_byte(b'\xbb', out) {
                    Some(err) => {
                      pending_failure = Some(err)
                      failed = true
                      break
                    }
                    None => ()
                  }
                }
                match push_byte(b, out) {
                  Some(err) => {
                    pending_failure = Some(err)
                    failed = true
                    break
                  }
                  None => ()
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
            match pending_failure {
              Some(err) => {
                pending_failure = None
                done = true
                return Halt(@Concurrent.Cause::fail(err))
              }
              None => ()
            }
          }
          Done(_) => {
            done = true
            if bom_state == 1 {
              carry.write_byte(b'\xef')
              carry_bytes += 1
            } else if bom_state == 2 {
              carry.write_byte(b'\xef')
              carry.write_byte(b'\xbb')
              carry_bytes += 2
            }
            bom_state = 3
            if carry_bytes > 0 {
              let line_bytes = carry.to_bytes()
              carry.reset()
              carry_bytes = 0
              let parsed = ndjson_decode_line_bytes(
                line_bytes, ignore_empty_lines, true,
              ) catch {
                err => return Halt(@Concurrent.Cause::fail(err))
              }
              match parsed {
                Some(v) => return Emit([v])
                None => ()
              }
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
fn[A] ndjson_schema_decode_stage(
  schema : @Schema.Schema[A],
) -> @Stream.Channel[A, @json.Json, NdjsonError, NdjsonError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[A, NdjsonError, Unit] noraise {
      match upstream.next() {
        Emit(items) => {
          let out : Array[A] = []
          for item in items {
            match schema.decode_result(item) {
              Ok(v) => out.push(v)
              Err(issue) =>
                return Halt(
                  @Concurrent.Cause::fail(
                    NdjsonError(
                      kind=Unpack,
                      reason=Some(Schema),
                      unterminated=false,
                      message=issue.format(),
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
/// Create a `Channel` that decodes NDJSON string chunks into typed values via `@Schema.Schema[A]`.
pub fn[A] Ndjson::decode_schema_string(
  schema : @Schema.Schema[A],
  ignore_empty_lines~ : Bool = false,
  max_line_bytes~ : Int32 = 0,
) -> @Stream.Channel[A, String, NdjsonError, NdjsonError, Unit, Unit] {
  Ndjson::decode_string(ignore_empty_lines~, max_line_bytes~).pipe_to_or_fail(
    ndjson_schema_decode_stage(schema),
  )
}

///|
/// Create a `Channel` that decodes UTF-8 NDJSON byte chunks into typed values via `@Schema.Schema[A]`.
pub fn[A] Ndjson::decode_schema(
  schema : @Schema.Schema[A],
  ignore_empty_lines~ : Bool = false,
  max_line_bytes~ : Int32 = 0,
) -> @Stream.Channel[A, Bytes, NdjsonError, NdjsonError, Unit, Unit] {
  Ndjson::decode(ignore_empty_lines~, max_line_bytes~).pipe_to_or_fail(
    ndjson_schema_decode_stage(schema),
  )
}

///|
/// Wrap a bidirectional byte `Channel` with NDJSON encoding on input and NDJSON decoding on output.
pub fn Ndjson::duplex(
  transport : @Stream.Channel[
    Bytes,
    Bytes,
    NdjsonError,
    NdjsonError,
    Unit,
    Unit,
  ],
  ignore_empty_lines~ : Bool = false,
  max_line_bytes~ : Int32 = 0,
) -> @Stream.Channel[
  @json.Json,
  @json.Json,
  NdjsonError,
  NdjsonError,
  Unit,
  Unit,
] {
  Ndjson::encode()
  .pipe_to_or_fail(transport)
  .pipe_to_or_fail(Ndjson::decode(ignore_empty_lines~, max_line_bytes~))
}

///|
/// Wrap a bidirectional string `Channel` with NDJSON string encoding on input and decoding on output.
pub fn Ndjson::duplex_string(
  transport : @Stream.Channel[
    String,
    String,
    NdjsonError,
    NdjsonError,
    Unit,
    Unit,
  ],
  ignore_empty_lines~ : Bool = false,
  max_line_bytes~ : Int32 = 0,
) -> @Stream.Channel[
  @json.Json,
  @json.Json,
  NdjsonError,
  NdjsonError,
  Unit,
  Unit,
] {
  Ndjson::encode_string()
  .pipe_to_or_fail(transport)
  .pipe_to_or_fail(Ndjson::decode_string(ignore_empty_lines~, max_line_bytes~))
}

///|
/// Wrap a bidirectional byte `Channel` with Schema-typed NDJSON encoding and decoding.
pub fn[In, Out] Ndjson::duplex_schema(
  transport : @Stream.Channel[
    Bytes,
    Bytes,
    NdjsonError,
    NdjsonError,
    Unit,
    Unit,
  ],
  input_schema~ : @Schema.Schema[In],
  output_schema~ : @Schema.Schema[Out],
  ignore_empty_lines~ : Bool = false,
  max_line_bytes~ : Int32 = 0,
) -> @Stream.Channel[Out, In, NdjsonError, NdjsonError, Unit, Unit] {
  Ndjson::encode_schema(input_schema)
  .pipe_to_or_fail(transport)
  .pipe_to_or_fail(
    Ndjson::decode_schema(output_schema, ignore_empty_lines~, max_line_bytes~),
  )
}

///|
/// Wrap a bidirectional string `Channel` with Schema-typed NDJSON encoding and decoding.
pub fn[In, Out] Ndjson::duplex_schema_string(
  transport : @Stream.Channel[
    String,
    String,
    NdjsonError,
    NdjsonError,
    Unit,
    Unit,
  ],
  input_schema~ : @Schema.Schema[In],
  output_schema~ : @Schema.Schema[Out],
  ignore_empty_lines~ : Bool = false,
  max_line_bytes~ : Int32 = 0,
) -> @Stream.Channel[Out, In, NdjsonError, NdjsonError, Unit, Unit] {
  Ndjson::encode_schema_string(input_schema)
  .pipe_to_or_fail(transport)
  .pipe_to_or_fail(
    Ndjson::decode_schema_string(
      output_schema,
      ignore_empty_lines~,
      max_line_bytes~,
    ),
  )
}
