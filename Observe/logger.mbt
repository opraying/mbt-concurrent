/// - **Overlay**: higher-order — Structured `LogLevel`, `LogEntry`, and composable `Logger` (`console`, `json_lines`, bounded ring-buffer `in_memory`).

///|
fn default_observe_clock() -> @Concurrent.Clock {
  { now_ms: () => @async.now(), advance_ms: _ => (), }
}

///|
/// Severity level for structured log records, ordered from `Trace` to `Off`.
#derive(Eq, Compare, @debug.Debug)
pub(all) enum LogLevel {
  Trace
  Debug
  Info
  Warn
  Error
  Fatal
  Off
}

///|
pub impl Show for LogLevel with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend LogLevel with Show::{output}

///|
/// Return the numeric severity ordinal of this `LogLevel` (`Trace = 0` .. `Off = 6`).
pub fn LogLevel::ordinal(self : LogLevel) -> Int32 {
  match self {
    Trace => 0
    Debug => 1
    Info => 2
    Warn => 3
    Error => 4
    Fatal => 5
    Off => 6
  }
}

///|
/// Return the uppercase string name of this `LogLevel`.
pub fn LogLevel::as_str(self : LogLevel) -> String {
  match self {
    Trace => "TRACE"
    Debug => "DEBUG"
    Info => "INFO"
    Warn => "WARN"
    Error => "ERROR"
    Fatal => "FATAL"
    Off => "OFF"
  }
}

///|
/// Return `true` when an entry at `self` should be emitted under `min_level`.
/// `Off` never emits and disables all logging when used as `min_level`.
pub fn LogLevel::is_enabled(self : LogLevel, min_level : LogLevel) -> Bool {
  if self is Off || min_level is Off {
    false
  } else {
    self.ordinal() >= min_level.ordinal()
  }
}

///|
/// Structured log record emitted by a `Logger`.
#derive(Eq, @debug.Debug)
pub(all) struct LogEntry {
  timestamp_ms : Int64
  level : LogLevel
  message : String
  annotations : Array[(String, String)]
  span_id : String?
  trace_id : String?
}

///|
pub impl Show for LogEntry with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend LogEntry with Show::{output}

///|
/// Format this `LogEntry` as a compact human-readable console line.
pub fn LogEntry::to_console_line(self : LogEntry) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  sb.write_string(self.timestamp_ms.to_string())
  sb.write_string("] ")
  sb.write_string(self.level.as_str())
  sb.write_char(' ')
  sb.write_string(self.message)
  if self.trace_id is Some(tid) {
    sb.write_string(" trace_id=")
    sb.write_string(tid)
  }
  if self.span_id is Some(sid) {
    sb.write_string(" span_id=")
    sb.write_string(sid)
  }
  for pair in self.annotations {
    let (k, v) = pair
    sb.write_char(' ')
    sb.write_string(k)
    sb.write_char('=')
    sb.write_string(v)
  }
  sb.to_string()
}

///|
/// Serialize this `LogEntry` as a single RFC-8259 JSON line.
pub fn LogEntry::to_json_line(self : LogEntry) -> String {
  let obj : Map[String, @json.Json] = Map([
    ("timestamp_ms", @json.Json::number(self.timestamp_ms.to_double())),
    ("level", @json.Json::string(self.level.as_str())),
    ("message", @json.Json::string(self.message)),
  ])
  if self.trace_id is Some(tid) {
    obj["trace_id"] = @json.Json::string(tid)
  }
  if self.span_id is Some(sid) {
    obj["span_id"] = @json.Json::string(sid)
  }
  if !self.annotations.is_empty() {
    let ann : Map[String, @json.Json] = Map([])
    for pair in self.annotations {
      let (k, v) = pair
      ann[k] = @json.Json::string(v)
    }
    obj["annotations"] = @json.Json::object(ann)
  }
  @json.Json::object(obj).stringify()
}

///|
fn write_logfmt_value(sb : StringBuilder, value : String) -> Unit {
  let mut needs_quote = value.is_empty()
  if !needs_quote {
    for ch in value {
      if ch == ' ' ||
        ch == '\t' ||
        ch == '\n' ||
        ch == '\r' ||
        ch == '=' ||
        ch == '"' ||
        ch == '\\' {
        needs_quote = true
        break
      }
    }
  }
  if !needs_quote {
    sb.write_string(value)
    return
  }
  sb.write_char('"')
  for ch in value {
    match ch {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ => sb.write_char(ch)
    }
  }
  sb.write_char('"')
}

///|
/// Serialize this `LogEntry` as a single `logfmt` (`key=value`) line with proper quoting and escaping.
pub fn LogEntry::to_logfmt_line(self : LogEntry) -> String {
  let sb = StringBuilder()
  sb.write_string("ts=")
  sb.write_string(self.timestamp_ms.to_string())
  sb.write_string(" level=")
  sb.write_string(self.level.as_str())
  sb.write_string(" msg=")
  write_logfmt_value(sb, self.message)
  if self.trace_id is Some(tid) {
    sb.write_string(" trace_id=")
    write_logfmt_value(sb, tid)
  }
  if self.span_id is Some(sid) {
    sb.write_string(" span_id=")
    write_logfmt_value(sb, sid)
  }
  for pair in self.annotations {
    let (k, v) = pair
    sb.write_char(' ')
    sb.write_string(k)
    sb.write_char('=')
    write_logfmt_value(sb, v)
  }
  sb.to_string()
}

///|
/// Bounded ring-buffer sink backing `Logger::in_memory`.
/// Strictly bounds retained entries to `max_entries` using O(1) `@deque.Deque` eviction.
pub struct InMemoryLogSink {
  priv max_entries_val : Int32
  priv buf : @deque.Deque[LogEntry]
  priv mut dropped_val : Int64
}

///|
fn InMemoryLogSink::new(max_entries : Int32) -> InMemoryLogSink {
  let cap = if max_entries < 0 { 0 } else { max_entries }
  { max_entries_val: cap, buf: @deque.Deque([]), dropped_val: 0L, }
}

///|
fn InMemoryLogSink::push(self : InMemoryLogSink, entry : LogEntry) -> Unit {
  if self.max_entries_val <= 0 {
    self.dropped_val = self.dropped_val + 1L
    return
  }
  while self.buf.length() >= self.max_entries_val {
    ignore(self.buf.pop_front())
    self.dropped_val = self.dropped_val + 1L
  }
  self.buf.push_back(entry)
}

///|
/// Return a snapshot array of all currently retained log entries in chronological order.
pub fn InMemoryLogSink::entries(self : InMemoryLogSink) -> Array[LogEntry] {
  self.buf.to_array()
}

///|
/// Return the number of currently retained log entries.
pub fn InMemoryLogSink::len(self : InMemoryLogSink) -> Int32 {
  self.buf.length()
}

///|
/// Return the configured maximum capacity of this ring buffer.
pub fn InMemoryLogSink::max_entries(self : InMemoryLogSink) -> Int32 {
  self.max_entries_val
}

///|
/// Return the cumulative count of older entries evicted due to capacity bounds.
pub fn InMemoryLogSink::dropped_count(self : InMemoryLogSink) -> Int64 {
  self.dropped_val
}

///|
/// Clear all retained entries from the ring buffer.
pub fn InMemoryLogSink::clear(self : InMemoryLogSink) -> Unit {
  self.buf.clear()
}

///|
/// Composable structured logger supporting level filtering, multi-sink fan-out,
/// persistent annotations, and optional trace/span correlation.
pub struct Logger {
  priv emit : (LogEntry) -> Unit
  priv clock : @Concurrent.Clock
  priv base_annotations : Array[(String, String)]
}

///|
/// Construct a custom `Logger` from an entry sink function and optional clock.
#alias(make)
pub fn Logger::new(
  emit : (LogEntry) -> Unit,
  clock? : @Concurrent.Clock,
) -> Logger {
  let clk = match clock {
    Some(c) => c
    None => default_observe_clock()
  }
  { emit, clock: clk, base_annotations: [], }
}

///|
/// Create a human-readable console logger. Defaults to `println` if `sink` is omitted.
pub fn Logger::console(
  sink? : (String) -> Unit,
  clock? : @Concurrent.Clock,
) -> Logger {
  let write = match sink {
    Some(s) => s
    None => line => println(line)
  }
  Logger::new(entry => write(entry.to_console_line()), clock?)
}

///|
/// Create a structured JSON Lines (`NDJSON`) logger emitting one JSON object per entry.
pub fn Logger::json_lines(
  sink : (String) -> Unit,
  clock? : @Concurrent.Clock,
) -> Logger {
  Logger::new(entry => sink(entry.to_json_line()), clock?)
}

///|
/// Create a structured `logfmt` logger emitting one `key=value` line per entry.
pub fn Logger::logfmt(
  sink : (String) -> Unit,
  clock? : @Concurrent.Clock,
) -> Logger {
  Logger::new(entry => sink(entry.to_logfmt_line()), clock?)
}

///|
/// Create a strictly bounded in-memory ring-buffer logger paired with its readable `InMemoryLogSink`.
/// Retains at most `max_entries` (default `1024`) newest entries in O(1) per log call.
pub fn Logger::in_memory(
  max_entries~ : Int32 = 1024,
  clock? : @Concurrent.Clock,
) -> (Logger, InMemoryLogSink) {
  let sink = InMemoryLogSink::new(max_entries)
  let logger = Logger::new(entry => sink.push(entry), clock?)
  (logger, sink)
}

///|
/// Return a new `Logger` that drops all entries below `min_level`.
pub fn Logger::filter_min_level(self : Logger, min_level : LogLevel) -> Logger {
  let inner = self.emit
  {
    emit: entry => if entry.level.is_enabled(min_level) { inner(entry) },
    clock: self.clock,
    base_annotations: self.base_annotations.copy(),
  }
}

///|
/// Return a new `Logger` whose minimum severity threshold is read dynamically
/// from `level_ref` on every emitted log entry, allowing live runtime threshold updates.
pub fn Logger::dynamic_min_level(
  self : Logger,
  level_ref : Ref[LogLevel],
) -> Logger {
  let inner = self.emit
  {
    emit: entry => if entry.level.is_enabled(level_ref.val) { inner(entry) },
    clock: self.clock,
    base_annotations: self.base_annotations.copy(),
  }
}

///|
/// Combine two loggers so every emitted entry is delivered to both `self` and `other`.
pub fn Logger::combine(self : Logger, other : Logger) -> Logger {
  let emit_a = self.emit
  let emit_b = other.emit
  let merged = self.base_annotations.copy()
  for pair in other.base_annotations {
    merged.push(pair)
  }
  {
    emit: entry => {
      emit_a(entry)
      emit_b(entry)
    },
    clock: self.clock,
    base_annotations: merged,
  }
}

///|
/// Return a new `Logger` with additional key-value `annotations` attached to every entry.
pub fn Logger::with_annotations(
  self : Logger,
  annotations : ArrayView[(String, String)],
) -> Logger {
  let merged = self.base_annotations.copy()
  for pair in annotations {
    merged.push(pair)
  }
  { emit: self.emit, clock: self.clock, base_annotations: merged, }
}

///|
/// Emit a structured log entry at `level` with optional per-call annotations and `Span` correlation.
pub fn Logger::log(
  self : Logger,
  level : LogLevel,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  span? : Span,
) -> Unit {
  if level is Off {
    return
  }
  let all_anns = self.base_annotations.copy()
  for pair in annotations {
    all_anns.push(pair)
  }
  let (sid, tid) = match span {
    Some(s) => (Some(s.span_id()), Some(s.trace_id()))
    None => (None, None)
  }
  let entry : LogEntry = {
    timestamp_ms: self.clock.now_ms(),
    level,
    message,
    annotations: all_anns,
    span_id: sid,
    trace_id: tid,
  }
  (self.emit)(entry)
}

///|
/// Emit a `Trace`-level log entry.
pub fn Logger::trace(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  span? : Span,
) -> Unit {
  self.log(Trace, message, annotations~, span?)
}

///|
/// Emit a `Debug`-level log entry.
pub fn Logger::debug(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  span? : Span,
) -> Unit {
  self.log(Debug, message, annotations~, span?)
}

///|
/// Emit an `Info`-level log entry.
pub fn Logger::info(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  span? : Span,
) -> Unit {
  self.log(Info, message, annotations~, span?)
}

///|
/// Emit a `Warn`-level log entry.
pub fn Logger::warn(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  span? : Span,
) -> Unit {
  self.log(Warn, message, annotations~, span?)
}

///|
/// Emit an `Error`-level log entry.
pub fn Logger::error(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  span? : Span,
) -> Unit {
  self.log(Error, message, annotations~, span?)
}

///|
/// Emit a `Fatal`-level log entry.
pub fn Logger::fatal(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  span? : Span,
) -> Unit {
  self.log(Fatal, message, annotations~, span?)
}
