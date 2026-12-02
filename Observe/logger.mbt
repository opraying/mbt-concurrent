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
#alias(get_ordinal)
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
/// Return all `LogLevel` values ordered from least restrictive (`Trace`) to most restrictive (`Off`).
#alias(all_levels)
pub fn LogLevel::values() -> Array[LogLevel] {
  [Trace, Debug, Info, Warn, Error, Fatal, Off]
}

///|
/// Return `true` if `self` is strictly more severe than `other`.
pub fn LogLevel::is_greater_than(self : LogLevel, other : LogLevel) -> Bool {
  self.ordinal() > other.ordinal()
}

///|
/// Return `true` if `self` is at least as severe as `other`.
pub fn LogLevel::is_greater_than_or_equal_to(
  self : LogLevel,
  other : LogLevel,
) -> Bool {
  self.ordinal() >= other.ordinal()
}

///|
/// Return `true` if `self` is strictly less severe than `other`.
pub fn LogLevel::is_less_than(self : LogLevel, other : LogLevel) -> Bool {
  self.ordinal() < other.ordinal()
}

///|
/// Return `true` if `self` is at most as severe as `other`.
pub fn LogLevel::is_less_than_or_equal_to(
  self : LogLevel,
  other : LogLevel,
) -> Bool {
  self.ordinal() <= other.ordinal()
}

///|
fn normalize_log_level_token(raw : StringView) -> String {
  let chars : Array[Char] = []
  for ch in raw {
    chars.push(ch)
  }
  let mut lo = 0
  let mut hi = chars.length()
  while lo < hi &&
        (
          chars[lo] == ' ' ||
          chars[lo] == '\t' ||
          chars[lo] == '\n' ||
          chars[lo] == '\r'
        ) {
    lo = lo + 1
  }
  while hi > lo &&
        (
          chars[hi - 1] == ' ' ||
          chars[hi - 1] == '\t' ||
          chars[hi - 1] == '\n' ||
          chars[hi - 1] == '\r'
        ) {
    hi = hi - 1
  }
  let sb = StringBuilder()
  for i in lo..<hi {
    let ch = chars[i]
    if ch >= 'A' && ch <= 'Z' {
      sb.write_char(Int32::unsafe_to_char(ch.to_int() + 32))
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Parse a case-insensitive log level string (`trace`, `debug`, `info`, `warn`/`warning`,
/// `error`, `fatal`, `off`/`none`, `all` -> `Trace`), returning `None` for unrecognized input.
#alias(parse)
pub fn LogLevel::from_string(raw : StringView) -> LogLevel? {
  match normalize_log_level_token(raw) {
    "trace" | "all" => Some(Trace)
    "debug" => Some(Debug)
    "info" => Some(Info)
    "warn" | "warning" => Some(Warn)
    "error" => Some(Error)
    "fatal" => Some(Fatal)
    "off" | "none" => Some(Off)
    _ => None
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
/// Convert this `LogEntry` into a structured `@json.Json` object containing
/// `timestamp_ms`, `level`, `message`, and optional `trace_id`, `span_id`, and `annotations`.
pub fn LogEntry::to_structured(self : LogEntry) -> @json.Json {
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
  @json.Json::object(obj)
}

///|
/// Serialize this `LogEntry` as a single RFC-8259 JSON line.
pub fn LogEntry::to_json_line(self : LogEntry) -> String {
  self.to_structured().stringify()
}

///|
/// White space as matched by JavaScript's `\s` (Effect's logfmt rules).
fn is_logfmt_space(ch : Char) -> Bool {
  match ch {
    ' ' | '\t' | '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{A0}' | '\u{1680}' =>
      true
    '\u{2028}'
    | '\u{2029}'
    | '\u{202F}'
    | '\u{205F}'
    | '\u{3000}'
    | '\u{FEFF}' => true
    _ => ch >= '\u{2000}' && ch <= '\u{200A}'
  }
}

///|
fn is_logfmt_control(ch : Char) -> Bool {
  ch.to_int() < 0x20 || ch.to_int() == 0x7F
}

///|
/// Write an annotation key like Effect's `formatLabel`: white space, `=` and
/// `"` become `_` so a key can never split or forge a `key=value` pair or
/// a log line. Other control characters are replaced too.
fn write_logfmt_key(sb : StringBuilder, key : String) -> Unit {
  for ch in key {
    if is_logfmt_space(ch) || ch == '=' || ch == '"' || is_logfmt_control(ch) {
      sb.write_char('_')
    } else {
      sb.write_char(ch)
    }
  }
}

///|
fn write_logfmt_value(sb : StringBuilder, value : String) -> Unit {
  let mut needs_quote = value.is_empty()
  if !needs_quote {
    for ch in value {
      if is_logfmt_space(ch) ||
        is_logfmt_control(ch) ||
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
      _ =>
        if is_logfmt_control(ch) {
          // JSON-style escape, as Effect's logfmt quotes values with JSON.
          let code = ch.to_int()
          let hex = "0123456789abcdef"
          sb.write_string("\\u00")
          sb.write_char(hex.get_char(code >> 4).unwrap_or('0'))
          sb.write_char(hex.get_char(code & 15).unwrap_or('0'))
        } else {
          sb.write_char(ch)
        }
    }
  }
  sb.write_char('"')
}

///|
/// Serialize this `LogEntry` as a single `logfmt` (`key=value`) line with proper quoting and escaping.
/// Values with white space, `=`, `"`, `\\` or control characters are quoted and
/// escaped; in annotation keys those characters become `_` (Effect's
/// `formatLabel`), so the output is always exactly one line.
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
    write_logfmt_key(sb, k)
    sb.write_char('=')
    write_logfmt_value(sb, v)
  }
  sb.to_string()
}

///|
/// Format this `LogEntry` in Effect's simple key-value style
/// (`timestamp=<ms> level=<LEVEL> message=<value> ...`), quoting values and
/// sanitizing annotation keys like `LogEntry::to_logfmt_line`.
pub fn LogEntry::to_simple_line(self : LogEntry) -> String {
  let sb = StringBuilder()
  sb.write_string("timestamp=")
  sb.write_string(self.timestamp_ms.to_string())
  sb.write_string(" level=")
  sb.write_string(self.level.as_str())
  sb.write_string(" message=")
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
    write_logfmt_key(sb, k)
    sb.write_char('=')
    write_logfmt_value(sb, v)
  }
  sb.to_string()
}

///|
fn level_ansi_prefix(level : LogLevel) -> String {
  match level {
    Trace => "\u001b[90m"
    Debug => "\u001b[34m"
    Info => "\u001b[32m"
    Warn => "\u001b[33m"
    Error => "\u001b[31m"
    Fatal => "\u001b[1;31m"
    Off => "\u001b[90m"
  }
}

///|
/// Format this `LogEntry` as a pretty human-readable console line with optional ANSI colors.
pub fn LogEntry::to_pretty_line(
  self : LogEntry,
  colors~ : Bool = false,
) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  sb.write_string(self.timestamp_ms.to_string())
  sb.write_string("] ")
  if colors {
    sb.write_string(level_ansi_prefix(self.level))
    sb.write_string(self.level.as_str())
    sb.write_string("\u001b[0m")
  } else {
    sb.write_string(self.level.as_str())
  }
  sb.write_string(": ")
  sb.write_string(self.message)
  if self.trace_id is Some(tid) {
    sb.write_string(" | trace_id=")
    sb.write_string(tid)
  }
  if self.span_id is Some(sid) {
    sb.write_string(" | span_id=")
    sb.write_string(sid)
  }
  for pair in self.annotations {
    let (k, v) = pair
    sb.write_string(" | ")
    sb.write_string(k)
    sb.write_char('=')
    sb.write_string(v)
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
/// Create a `Logger` backed by a pluggable line `sink` and optional `format` callback
/// (defaults to `LogEntry::to_console_line`). Useful for bridging `Observe` to external
/// IO, file writers, or custom transports without adding IO dependencies to `Observe`.
pub fn Logger::from_sink(
  sink : (String) -> Unit,
  format? : (LogEntry) -> String,
  clock? : @Concurrent.Clock,
) -> Logger {
  let fmt = match format {
    Some(f) => f
    None => entry => entry.to_console_line()
  }
  Logger::new(entry => sink(fmt(entry)), clock?)
}

///|
/// Format a `LogEntry` as a single RFC-8259 JSON line.
pub fn Logger::format_json(entry : LogEntry) -> String {
  entry.to_json_line()
}

///|
/// Format a `LogEntry` as a single `logfmt` (`key=value`) line.
#alias(format_log_fmt)
pub fn Logger::format_logfmt(entry : LogEntry) -> String {
  entry.to_logfmt_line()
}

///|
/// Format a `LogEntry` as a structured `@json.Json` object.
pub fn Logger::format_structured(entry : LogEntry) -> @json.Json {
  entry.to_structured()
}

///|
/// Format a `LogEntry` as a pretty human-readable console line with optional ANSI colors.
pub fn Logger::format_pretty(
  entry : LogEntry,
  colors~ : Bool = false,
) -> String {
  entry.to_pretty_line(colors~)
}

///|
/// Format a `LogEntry` in Effect's simple key-value format.
pub fn Logger::format_simple(entry : LogEntry) -> String {
  entry.to_simple_line()
}

///|
/// Create the default human-readable logger (Effect `defaultLogger` counterpart).
/// Defaults to `println` if `sink` is omitted.
pub fn Logger::default_logger(
  sink? : (String) -> Unit,
  clock? : @Concurrent.Clock,
) -> Logger {
  Logger::console(sink?, clock?)
}

///|
/// Create a pretty-formatted console logger with optional ANSI `colors` and pluggable `sink`.
pub fn Logger::console_pretty(
  sink? : (String) -> Unit,
  colors~ : Bool = false,
  clock? : @Concurrent.Clock,
) -> Logger {
  let write = match sink {
    Some(s) => s
    None => line => println(line)
  }
  Logger::from_sink(
    write,
    format=entry => entry.to_pretty_line(colors~),
    clock?,
  )
}

///|
/// Create a TTY pretty-formatted console logger with ANSI colors enabled by default
/// (`colors=true`) and an optional pluggable `sink` (Effect `Logger.consolePrettyTty` parity).
pub fn Logger::console_pretty_tty(
  sink? : (String) -> Unit,
  colors~ : Bool = true,
  clock? : @Concurrent.Clock,
) -> Logger {
  Logger::console_pretty(sink?, colors~, clock?)
}

///|
/// Create a console logger emitting `logfmt` lines. Defaults to `println` if `sink` is omitted.
#alias(console_log_fmt)
pub fn Logger::console_logfmt(
  sink? : (String) -> Unit,
  clock? : @Concurrent.Clock,
) -> Logger {
  let write = match sink {
    Some(s) => s
    None => line => println(line)
  }
  Logger::logfmt(write, clock?)
}

///|
/// Create a console logger emitting single-line JSON entries. Defaults to `println` if `sink` is omitted.
pub fn Logger::console_json(
  sink? : (String) -> Unit,
  clock? : @Concurrent.Clock,
) -> Logger {
  let write = match sink {
    Some(s) => s
    None => line => println(line)
  }
  Logger::json_lines(write, clock?)
}

///|
/// Create a console logger emitting structured JSON objects serialized as lines.
/// Defaults to `println` if `sink` is omitted.
pub fn Logger::console_structured(
  sink? : (String) -> Unit,
  clock? : @Concurrent.Clock,
) -> Logger {
  let write = match sink {
    Some(s) => s
    None => line => println(line)
  }
  Logger::from_sink(
    write,
    format=entry => entry.to_structured().stringify(),
    clock?,
  )
}

///|
/// Build a `Logger` that formats each `LogEntry` with `format` and writes it to
/// `console.info(...)` (or `println` when `console` is omitted).
pub fn Logger::with_console_log(
  format : (LogEntry) -> String,
  console? : @Concurrent.Console,
  clock? : @Concurrent.Clock,
) -> Logger {
  let write = match console {
    Some(c) => line => c.info(line)
    None => line => println(line)
  }
  Logger::from_sink(write, format~, clock?)
}

///|
/// Build a `Logger` that formats each `LogEntry` with `format` and writes it to
/// `console.error(...)` (or `println` when `console` is omitted).
pub fn Logger::with_console_error(
  format : (LogEntry) -> String,
  console? : @Concurrent.Console,
  clock? : @Concurrent.Clock,
) -> Logger {
  let write = match console {
    Some(c) => line => c.error(line)
    None => line => println(line)
  }
  Logger::from_sink(write, format~, clock?)
}

///|
/// Build a `Logger` that formats each `LogEntry` with `format` and dispatches to
/// the matching `@Concurrent.Console` severity method (`trace`/`debug`/`info`/`warn`/`error`),
/// falling back to `println` when `console` is omitted.
pub fn Logger::with_leveled_console(
  format : (LogEntry) -> String,
  console? : @Concurrent.Console,
  clock? : @Concurrent.Clock,
) -> Logger {
  Logger::new(
    entry => {
      let line = format(entry)
      match console {
        Some(c) =>
          match entry.level {
            Trace => c.trace(line)
            Debug => c.debug(line)
            Info => c.info(line)
            Warn => c.warn(line)
            Error | Fatal => c.error(line)
            Off => ()
          }
        None => println(line)
      }
    },
    clock?,
  )
}

///|
/// Build a `Logger` that records each log entry as a `SpanEvent` on the currently active
/// `Span` returned by `active_span()` (no-op when no span is active or the span has ended).
pub fn Logger::tracer_logger(
  active_span : () -> Span?,
  clock? : @Concurrent.Clock,
) -> Logger {
  Logger::new(
    entry => {
      if active_span() is Some(span) && !span.is_ended() {
        let attrs : Array[(String, String)] = [("level", entry.level.as_str())]
        for pair in entry.annotations {
          attrs.push(pair)
        }
        span.add_event(entry.message, attributes=attrs[:])
      }
    },
    clock?,
  )
}

///|
fn clamp_sleep_ms_i32(ms : Int64) -> Int32 {
  if ms <= 0L {
    0
  } else if ms > 2_147_483_647L {
    2_147_483_647
  } else {
    ms.to_int()
  }
}

///|
/// Create a batched `Logger` paired with a manual `flush_now` closure.
/// Buffers emitted `LogEntry` values and delivers them to `flush` whenever
/// `max_batch_size` (default `64`, clamped to `>= 1`) entries accumulate, when
/// `flush_interval_ms` has elapsed on `clock` since the previous flush, or when
/// `flush_now()` is invoked.
///
/// When `test_clock` or `group` is supplied alongside a positive `flush_interval_ms`,
/// schedules a periodic flush timer that automatically flushes buffered entries at each
/// interval. When `scope` is supplied, registers a scope finalizer that stops any
/// periodic flush timer and flushes all remaining buffered entries on scope close.
#alias(with_batched)
pub fn Logger::batched(
  flush : (ArrayView[LogEntry]) -> Unit,
  max_batch_size~ : Int32 = 64,
  flush_interval_ms? : Int64,
  clock? : @Concurrent.Clock,
  test_clock? : @Concurrent.TestClock,
  scope? : @Concurrent.Scope,
  group? : @async.TaskGroup,
) -> (Logger, () -> Unit) {
  let clk = match clock {
    Some(c) => c
    None =>
      match test_clock {
        Some(tc) => tc.as_clock()
        None => default_observe_clock()
      }
  }
  let cap = if max_batch_size < 1 { 1 } else { max_batch_size }
  let buf : Array[LogEntry] = []
  let mut last_flush_ms = clk.now_ms()
  let stopped : Ref[Bool] = { val: false, }
  let flush_now = () => {
    if !buf.is_empty() {
      let snapshot = buf.copy()
      buf.clear()
      last_flush_ms = clk.now_ms()
      flush(snapshot[:])
    }
  }
  let pending_waiter : Ref[UInt64?] = { val: None, }
  let mut cancel_timer : () -> Unit = () => ()
  if flush_interval_ms is Some(interval) && interval > 0L {
    match test_clock {
      Some(tc) => {
        let tick_ref : Ref[() -> Unit] = { val: () => (), }
        tick_ref.val = () => {
          pending_waiter.val = None
          if stopped.val {
            return
          }
          flush_now()
          if !stopped.val {
            pending_waiter.val = Some(tc.schedule_after(interval, tick_ref.val))
          }
        }
        pending_waiter.val = Some(tc.schedule_after(interval, tick_ref.val))
        cancel_timer = () => {
          if pending_waiter.val is Some(wid) {
            pending_waiter.val = None
            ignore(tc.cancel_waiter(wid))
          }
        }
      }
      None =>
        if group is Some(g) {
          let sleep_ms = clamp_sleep_ms_i32(interval)
          let task = g.spawn(no_wait=true, allow_failure=true, () => {
            while !stopped.val {
              @async.sleep(sleep_ms)
              if stopped.val || @async.is_being_cancelled() {
                break
              }
              flush_now()
            }
          })
          cancel_timer = () => task.cancel()
        }
    }
  }
  if scope is Some(s) {
    s.add_finalizer("Logger::batched", _exit => {
      stopped.val = true
      cancel_timer()
      flush_now()
      Ok(())
    })
  }
  let logger = Logger::new(
    entry => {
      if flush_interval_ms is Some(interval) &&
        interval >= 0L &&
        !buf.is_empty() &&
        entry.timestamp_ms - last_flush_ms >= interval {
        flush_now()
      }
      buf.push(entry)
      if buf.length() >= cap {
        flush_now()
      }
    },
    clock=clk,
  )
  (logger, flush_now)
}

///|
/// Return a new `Logger` that transforms each `LogEntry` via `f` before emitting to `self`.
pub fn Logger::map(self : Logger, f : (LogEntry) -> LogEntry) -> Logger {
  let inner = self.emit
  {
    emit: entry => inner(f(entry)),
    clock: self.clock,
    base_annotations: self.base_annotations.copy(),
  }
}

///|
/// Return a new `Logger` that transforms every incoming message string via `f`
/// before delivering the entry to `self`.
pub fn Logger::map_input(self : Logger, f : (String) -> String) -> Logger {
  self.map(entry => { ..entry, message: f(entry.message), })
}

///|
/// Return a new `Logger` that drops all entries below `min_level`.
#alias(filter_log_level)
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
fn prepend_logger_annotations(
  base : Array[(String, String)],
  entry : LogEntry,
) -> LogEntry {
  if base.is_empty() {
    return entry
  }
  let all = base.copy()
  for pair in entry.annotations {
    all.push(pair)
  }
  { ..entry, annotations: all, }
}

///|
/// Combine two loggers so every emitted entry is delivered to both `self` and `other`,
/// while keeping each child's private `base_annotations` isolated from its sibling.
#alias(zip)
pub fn Logger::combine(self : Logger, other : Logger) -> Logger {
  let emit_a = self.emit
  let emit_b = other.emit
  let base_a = self.base_annotations.copy()
  let base_b = other.base_annotations.copy()
  {
    emit: entry => {
      emit_a(prepend_logger_annotations(base_a, entry))
      emit_b(prepend_logger_annotations(base_b, entry))
    },
    clock: self.clock,
    base_annotations: [],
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
