/// - **Overlay**: raii-async — W3C / WHATWG Server-Sent Events (SSE) parser, encoder, streaming channels, and Schema helpers.

///|
/// Reason an SSE stream operation failed.
#derive(Eq, @debug.Debug)
pub(all) enum SseErrorReason {
  EventTooLarge(Int32)
  RetryRequested(@Concurrent.Duration, String?)
  Schema(String)
  InvalidJson(String)
}

///|
pub impl Show for SseErrorReason with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SseErrorReason with Show::{output}

///|
/// Error raised when decoding or encoding a Server-Sent Events stream fails.
#derive(Eq, @debug.Debug)
pub(all) suberror SseError {
  SseError(reason~ : SseErrorReason, message~ : String)
}

///|
/// Return the `SseErrorReason` of `self`.
pub fn SseError::reason(self : SseError) -> SseErrorReason {
  match self {
    SseError(reason~, ..) => reason
  }
}

///|
/// Return the diagnostic message of `self`.
pub fn SseError::message(self : SseError) -> String {
  match self {
    SseError(message~, ..) => message
  }
}

///|
/// Render `self` as a formatted diagnostic string.
pub fn SseError::to_string(self : SseError) -> String {
  match self {
    SseError(reason~, message~) => "SseError(\{reason}): \{message}"
  }
}

///|
pub impl Show for SseError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend SseError with Show::{output}

///|
/// A parsed or outgoing Server-Sent Events message.
#derive(Eq, @debug.Debug)
pub(all) struct SseEvent {
  event : String
  id : String?
  data : String
}

///|
pub impl Show for SseEvent with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SseEvent with Show::{output}

///|
/// A Server-Sent Events `retry:` reconnection directive.
#derive(Eq, @debug.Debug)
pub(all) struct SseRetry {
  duration : @Concurrent.Duration
  last_event_id : String?
}

///|
pub impl Show for SseRetry with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SseRetry with Show::{output}

///|
/// Union of regular SSE events and SSE `retry:` directives.
#derive(Eq, @debug.Debug)
pub(all) enum SseAnyEvent {
  Event(SseEvent)
  Retry(SseRetry)
}

///|
pub impl Show for SseAnyEvent with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SseAnyEvent with Show::{output}

///|
/// Stateful W3C Server-Sent Events parser.
pub struct SseParser {
  priv on_event : (SseAnyEvent) -> Unit
  priv max_event_size : Int32
  priv dispatch_empty_named_events : Bool
  priv line_buf : StringBuilder
  priv mut pending_line_len : Int32
  priv mut pending_cr : Bool
  priv mut first_chunk : Bool
  priv mut generation : Int32
  priv mut event_type : String
  priv data_buf : StringBuilder
  priv mut data_len : Int32
  priv mut has_data : Bool
  priv mut last_event_id : String?
}

///|
/// Stateless W3C Server-Sent Events text encoder.
pub(all) struct SseEncoder {}

///|
/// Namespace for Server-Sent Events parsing, encoding, and channel combinators.
pub(all) struct Sse {}

///|
fn sse_parse_nonneg_int64(s : String) -> Int64? {
  if s.is_empty() {
    return None
  }
  let mut acc : Int64 = 0L
  for ch in s {
    if ch < '0' || ch > '9' {
      return None
    }
    let digit = (ch.to_int() - '0'.to_int()).to_int64()
    if acc > (9223372036854775807L - digit) / 10L {
      return None
    }
    acc = acc * 10L + digit
  }
  Some(acc)
}

///|
fn sse_contains_nul(s : String) -> Bool {
  for ch in s {
    if ch == '\u{0}' {
      return true
    }
  }
  false
}

///|
fn sse_char_utf16_len(ch : Char) -> Int32 {
  if ch.to_int() > 0xFFFF {
    2
  } else {
    1
  }
}

///|
fn SseParser::dispatch(self : SseParser) -> Unit {
  let has_data = self.has_data
  let event_type = self.event_type
  let raw_data = self.data_buf.to_string()
  let last_event_id = self.last_event_id
  self.event_type = ""
  self.data_buf.reset()
  self.data_len = 0
  self.has_data = false
  if !has_data && !(self.dispatch_empty_named_events && !event_type.is_empty()) {
    return
  }
  let data = if raw_data.has_suffix("\n") {
    raw_data[:raw_data.length() - 1].to_owned()
  } else {
    raw_data
  }
  let event_name = if event_type.is_empty() { "message" } else { event_type }
  (self.on_event)(Event({ event: event_name, id: last_event_id, data, }))
}

///|
fn SseParser::process_line(self : SseParser, line : String) -> Unit {
  if line.is_empty() {
    self.dispatch()
    return
  }
  if line.has_prefix(":") {
    return
  }
  let chars = line.to_array()
  let mut colon_idx = -1
  for i in 0..<chars.length() {
    if chars[i] == ':' {
      colon_idx = i
      break
    }
  }
  let (field, value) = if colon_idx < 0 {
    (line, "")
  } else {
    let f = String::from_array(chars[:colon_idx])
    let val_start = if colon_idx + 1 < chars.length() &&
      chars[colon_idx + 1] == ' ' {
      colon_idx + 2
    } else {
      colon_idx + 1
    }
    let v = String::from_array(chars[val_start:])
    (f, v)
  }
  if field == "event" {
    self.event_type = value
  } else if field == "data" {
    self.data_buf.write_string(value)
    self.data_buf.write_char('\n')
    self.data_len += value.length() + 1
    self.has_data = true
  } else if field == "id" {
    if !sse_contains_nul(value) {
      self.last_event_id = Some(value)
    }
  } else if field == "retry" {
    match sse_parse_nonneg_int64(value) {
      Some(ms) =>
        (self.on_event)(
          Retry({
            duration: @Concurrent.Duration::millis(ms),
            last_event_id: self.last_event_id,
          }),
        )
      None => ()
    }
  }
}

///|
/// Feed a text chunk into `self`, emitting completed events to the callback.
/// Returns `Some(SseError)` if the pending event exceeds `max_event_size`.
pub fn SseParser::feed(self : SseParser, chunk : StringView) -> SseError? {
  if chunk.is_empty() {
    return None
  }
  let chars = chunk.to_array()
  let len = chars.length()
  let mut i = 0
  if self.first_chunk {
    self.first_chunk = false
    if len > 0 && chars[0] == '\u{feff}' {
      i = 1
    }
  }
  let current_generation = self.generation
  while i < len {
    if self.pending_cr {
      self.pending_cr = false
      if chars[i] == '\n' {
        i += 1
        continue
      }
    }
    let mut line_end = i
    while line_end < len && chars[line_end] != '\r' && chars[line_end] != '\n' {
      line_end += 1
    }
    if line_end == len {
      for k in i..<len {
        let ch = chars[k]
        self.line_buf.write_char(ch)
        self.pending_line_len += sse_char_utf16_len(ch)
        if self.max_event_size > 0 &&
          self.pending_line_len + self.data_len > self.max_event_size {
          self.reset()
          return Some(
            SseError(
              reason=EventTooLarge(self.max_event_size),
              message="Pending SSE event exceeded the maximum size of \{self.max_event_size}",
            ),
          )
        }
      }
      break
    }
    self.pending_cr = chars[line_end] == '\r'
    let line = if self.pending_line_len > 0 {
      for k in i..<line_end {
        self.line_buf.write_char(chars[k])
      }
      let combined = self.line_buf.to_string()
      self.line_buf.reset()
      self.pending_line_len = 0
      combined
    } else {
      String::from_array(chars[i:line_end])
    }
    self.process_line(line)
    if self.generation != current_generation {
      return None
    }
    // Like Effect, accumulated data is only checked at the end of the chunk,
    // so an event completed within this chunk is dispatched first.
    i = line_end + 1
  }
  if self.max_event_size > 0 &&
    self.pending_line_len + self.data_len > self.max_event_size {
    self.reset()
    return Some(
      SseError(
        reason=EventTooLarge(self.max_event_size),
        message="Pending SSE event exceeded the maximum size of \{self.max_event_size}",
      ),
    )
  }
  None
}

///|
/// Reset buffered parser, event, and BOM state on `self`.
pub fn SseParser::reset(self : SseParser) -> Unit {
  self.generation += 1
  self.first_chunk = true
  self.line_buf.reset()
  self.pending_line_len = 0
  self.pending_cr = false
  self.event_type = ""
  self.data_buf.reset()
  self.data_len = 0
  self.has_data = false
  self.last_event_id = None
}

///|
/// Create a stateful W3C Server-Sent Events parser invoking `on_event` for each event or retry directive.
pub fn Sse::make_parser(
  on_event : (SseAnyEvent) -> Unit,
  max_event_size~ : Int32 = 10485760,
  dispatch_empty_named_events~ : Bool = false,
) -> SseParser {
  {
    on_event,
    max_event_size,
    dispatch_empty_named_events,
    line_buf: StringBuilder(),
    pending_line_len: 0,
    pending_cr: false,
    first_chunk: true,
    generation: 0,
    event_type: "",
    data_buf: StringBuilder(),
    data_len: 0,
    has_data: false,
    last_event_id: None,
  }
}

///|
fn sse_write_sanitized(
  buf : StringBuilder,
  value : String,
  strip_nul~ : Bool,
) -> Unit {
  for ch in value {
    if ch == '\r' || ch == '\n' || (strip_nul && ch == '\u{0}') {
      continue
    }
    buf.write_char(ch)
  }
}

///|
/// Render an `SseAnyEvent` (`Event` or `Retry`) as wire-format Server-Sent Events text.
/// Like Effect's encoder, CR/LF are stripped from `event` and CR/LF/NUL from `id`.
pub fn SseEncoder::write(self : SseEncoder, event : SseAnyEvent) -> String {
  ignore(self)
  let buf = StringBuilder()
  match event {
    Retry(r) =>
      // An infinite duration is written like Effect (`retry: Infinity`), which
      // parsers ignore, rather than `retry: 0` (reconnect immediately).
      match r.duration.to_millis() {
        Some(ms) => buf.write_string("retry: \{ms}\n\n")
        None => buf.write_string("retry: Infinity\n\n")
      }
    Event(ev) => {
      // Strip line terminators (and NUL from ids) so field values cannot
      // inject extra fields or end the event early.
      match ev.id {
        Some(id) => {
          buf.write_string("id: ")
          sse_write_sanitized(buf, id, strip_nul=true)
          buf.write_char('\n')
        }
        None => ()
      }
      if !ev.event.is_empty() && ev.event != "message" {
        buf.write_string("event: ")
        sse_write_sanitized(buf, ev.event, strip_nul=false)
        buf.write_char('\n')
      }
      // Split data on \r\n, \n, or \r and prefix each line with "data: ".
      let chars = ev.data.to_array()
      let mut i = 0
      buf.write_string("data: ")
      while i < chars.length() {
        let ch = chars[i]
        if ch == '\r' || ch == '\n' {
          buf.write_char('\n')
          if ch == '\r' && i + 1 < chars.length() && chars[i + 1] == '\n' {
            i += 2
          } else {
            i += 1
          }
          buf.write_string("data: ")
        } else {
          buf.write_char(ch)
          i += 1
        }
      }
      buf.write_string("\n\n")
    }
  }
  buf.to_string()
}

///|
/// Return the default `SseEncoder`.
pub fn Sse::encoder() -> SseEncoder {
  SseEncoder::{ }
}

///|
/// Transform an `SseEvent` into its canonical `@json.Json` representation:
/// an object with `"_tag": "Event"`, `event`, `data`, and an optional `id`.
pub fn Sse::transform_event(ev : SseEvent) -> @json.Json {
  let obj : Map[String, @json.Json] = Map([])
  obj.set("_tag", @json.Json::string("Event"))
  obj.set("event", @json.Json::string(ev.event))
  match ev.id {
    Some(id) => obj.set("id", @json.Json::string(id))
    None => ()
  }
  obj.set("data", @json.Json::string(ev.data))
  @json.Json::object(obj)
}

///|
/// Convert a `@json.Json` object back into an `SseEvent`.
pub fn Sse::event_from_json(v : @json.Json) -> SseEvent raise SseError {
  match v {
    Object(obj) => {
      let data = match obj.get("data") {
        Some(String(s)) => s
        _ =>
          raise SseError(
            reason=Schema("Missing string 'data' field in SSE event"),
            message="Missing string 'data' field in SSE event",
          )
      }
      let event = match obj.get("event") {
        Some(String(s)) => s
        None | Some(Null) => "message"
        _ =>
          raise SseError(
            reason=Schema("Expected string 'event' field in SSE event"),
            message="Expected string 'event' field in SSE event",
          )
      }
      let id = match obj.get("id") {
        Some(String(s)) => Some(s)
        None | Some(Null) => None
        _ =>
          raise SseError(
            reason=Schema("Expected string 'id' field in SSE event"),
            message="Expected string 'id' field in SSE event",
          )
      }
      { event, id, data, }
    }
    _ =>
      raise SseError(
        reason=Schema("Expected JSON object for SSE event"),
        message="Expected JSON object for SSE event",
      )
  }
}

///|
/// Create a `Channel` that parses Server-Sent Events text chunks into `SseEvent` values.
/// `retry:` directives fail the channel with `SseErrorReason::RetryRequested` so callers can reconnect.
pub fn Sse::decode(
  max_event_size~ : Int32 = 10485760,
  dispatch_empty_named_events~ : Bool = false,
) -> @Stream.Channel[SseEvent, String, SseError, SseError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let mut buffer : Array[SseEvent] = []
    let mut failure : SseError? = None
    let parser = Sse::make_parser(
      fn(ev) {
        match ev {
          Event(e) => buffer.push(e)
          Retry(r) =>
            failure = Some(
              SseError(
                reason=RetryRequested(r.duration, r.last_event_id),
                message="SSE retry directive: \{r.duration}",
              ),
            )
        }
      },
      max_event_size~,
      dispatch_empty_named_events~,
    )
    let mut done = false
    async fn() -> @Stream.ChannelStep[SseEvent, SseError, Unit] noraise {
      if !buffer.is_empty() {
        let out = buffer
        buffer = []
        return Emit(out)
      }
      match failure {
        Some(err) => {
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
            for chunk in chunks {
              match parser.feed(chunk) {
                Some(err) => {
                  failure = Some(err)
                  break
                }
                None => ()
              }
            }
            if !buffer.is_empty() {
              let out = buffer
              buffer = []
              return Emit(out)
            }
            match failure {
              Some(err) => {
                done = true
                return Halt(@Concurrent.Cause::fail(err))
              }
              None => ()
            }
          }
          Done(_) => {
            done = true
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
/// Create a `Channel` that parses Server-Sent Events text chunks and decodes each event object with `@Schema.Schema[A]`.
pub fn[A] Sse::decode_schema(
  schema : @Schema.Schema[A],
  max_event_size~ : Int32 = 10485760,
  dispatch_empty_named_events~ : Bool = false,
) -> @Stream.Channel[A, String, SseError, SseError, Unit, Unit] {
  let stage : @Stream.Channel[A, SseEvent, SseError, SseError, Unit, Unit] = @Stream.Channel::from_pull(fn(
      _scope,
      _group,
      upstream,
    ) {
      async fn() -> @Stream.ChannelStep[A, SseError, Unit] noraise {
        match upstream.next() {
          Emit(events) => {
            let out : Array[A] = []
            for ev in events {
              match schema.decode_result(Sse::transform_event(ev)) {
                Ok(v) => out.push(v)
                Err(issue) =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      SseError(
                        reason=Schema(issue.format()),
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
    },
  )
  Sse::decode(max_event_size~, dispatch_empty_named_events~).pipe_to_or_fail(
    stage,
  )
}

///|
/// Create a `Channel` that parses SSE events, JSON-parses each event's `data` payload, and decodes it with `@Schema.Schema[A]`.
pub fn[A] Sse::decode_data_schema(
  schema : @Schema.Schema[A],
  max_event_size~ : Int32 = 10485760,
  dispatch_empty_named_events~ : Bool = false,
) -> @Stream.Channel[A, String, SseError, SseError, Unit, Unit] {
  let stage : @Stream.Channel[A, SseEvent, SseError, SseError, Unit, Unit] = @Stream.Channel::from_pull(fn(
      _scope,
      _group,
      upstream,
    ) {
      async fn() -> @Stream.ChannelStep[A, SseError, Unit] noraise {
        match upstream.next() {
          Emit(events) => {
            let out : Array[A] = []
            for ev in events {
              if json_nesting_exceeds(ev.data, ENCODING_DEFAULT_MAX_DEPTH) {
                return Halt(
                  @Concurrent.Cause::fail(
                    SseError(
                      reason=InvalidJson("maximum nesting depth exceeded"),
                      message="Invalid JSON in SSE data: maximum nesting depth exceeded",
                    ),
                  ),
                )
              }
              let parsed = @json.parse(ev.data) catch {
                err =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      SseError(
                        reason=InvalidJson("\{err}"),
                        message="Invalid JSON in SSE data: \{err}",
                      ),
                    ),
                  )
              }
              match schema.decode_result(parsed) {
                Ok(v) => out.push(v)
                Err(issue) =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      SseError(
                        reason=Schema(issue.format()),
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
    },
  )
  Sse::decode(max_event_size~, dispatch_empty_named_events~).pipe_to_or_fail(
    stage,
  )
}

///|
/// Create a `Channel` that encodes `SseAnyEvent` values into Server-Sent Events wire text.
pub fn Sse::encode() -> @Stream.Channel[
  String,
  SseAnyEvent,
  SseError,
  SseError,
  Unit,
  Unit,
] {
  let enc = Sse::encoder()
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[String, SseError, Unit] noraise {
      match upstream.next() {
        Emit(events) => {
          let buf = StringBuilder()
          for ev in events {
            buf.write_string(enc.write(ev))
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
/// Create a `Channel` that encodes typed values via `@Schema.Schema[A]` (producing event objects) into SSE wire text.
pub fn[A] Sse::encode_schema(
  schema : @Schema.Schema[A],
) -> @Stream.Channel[String, A, SseError, SseError, Unit, Unit] {
  let to_events : @Stream.Channel[
    SseAnyEvent,
    A,
    SseError,
    SseError,
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[SseAnyEvent, SseError, Unit] noraise {
      match upstream.next() {
        Emit(items) => {
          let out : Array[SseAnyEvent] = []
          for item in items {
            let encoded = match schema.encode_result(item) {
              Ok(j) => j
              Err(issue) =>
                return Halt(
                  @Concurrent.Cause::fail(
                    SseError(
                      reason=Schema(issue.format()),
                      message=issue.format(),
                    ),
                  ),
                )
            }
            let ev = Sse::event_from_json(encoded) catch {
              err => return Halt(@Concurrent.Cause::fail(err))
            }
            out.push(Event(ev))
          }
          Emit(out)
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
  to_events.pipe_to_or_fail(Sse::encode())
}
