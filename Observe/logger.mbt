/// - **Overlay**: higher-order — Structured `LogLevel`, `LogEntry`, and composable `Logger` (`console`, `json_lines`, bounded ring-buffer `in_memory`).

///|
fn default_observe_clock() -> @Concurrent.Clock {
  { now_ms: () => @async.now(), advance_ms: _ => (), }
}

///|
/// Severity level for structured log records, ordered from `All` (least
/// restrictive, Effect's `All`) through `Trace` .. `Fatal` to `Off` (Effect's
/// `None`).
#derive(Eq, Compare, @debug.Debug)
pub(all) enum LogLevel {
  All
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
/// Return the numeric severity ordinal of this `LogLevel` (`All = 0`,
/// `Trace = 1` .. `Off = 7`).
#alias(get_ordinal)
pub fn LogLevel::ordinal(self : LogLevel) -> Int32 {
  match self {
    All => 0
    Trace => 1
    Debug => 2
    Info => 3
    Warn => 4
    Error => 5
    Fatal => 6
    Off => 7
  }
}

///|
/// Return all `LogLevel` values ordered from least restrictive (`All`) to most restrictive (`Off`).
#alias(all_levels)
pub fn LogLevel::values() -> Array[LogLevel] {
  [All, Trace, Debug, Info, Warn, Error, Fatal, Off]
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
/// Parse a log level exactly as Effect decodes `LogLevel` (`Schema.Literals` of
/// its values): `All`, `Trace`, `Debug`, `Info`, `Warn`, `Error`, `Fatal` and
/// `None` (`Off`), case-sensitive and untrimmed. Returns `None` for anything
/// else; see `LogLevel::from_string_lenient` for user-facing input.
#alias(parse)
pub fn LogLevel::from_string(raw : StringView) -> LogLevel? {
  match raw {
    "All" => Some(All)
    "Trace" => Some(Trace)
    "Debug" => Some(Debug)
    "Info" => Some(Info)
    "Warn" => Some(Warn)
    "Error" => Some(Error)
    "Fatal" => Some(Fatal)
    "None" => Some(Off)
    _ => None
  }
}

///|
/// Parse a log level leniently (environment variables, flags): surrounding
/// whitespace is ignored, case is ignored, and `warning`, `off` and `none` are
/// accepted (`all`, `trace`, `debug`, `info`, `warn`, `error`, `fatal`).
pub fn LogLevel::from_string_lenient(raw : StringView) -> LogLevel? {
  match normalize_log_level_token(raw) {
    "all" => Some(All)
    "trace" => Some(Trace)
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
/// Return the uppercase label of this `LogLevel` (Effect's `label`: `ALL`,
/// `TRACE`, ..., `FATAL`, and `NONE` for `Off`).
pub fn LogLevel::as_str(self : LogLevel) -> String {
  match self {
    All => "ALL"
    Trace => "TRACE"
    Debug => "DEBUG"
    Info => "INFO"
    Warn => "WARN"
    Error => "ERROR"
    Fatal => "FATAL"
    Off => "NONE"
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
///
/// Besides the level, message, time and annotations it carries Effect's log
/// context: `fiber_id` (rendered as `#<id>`), `log_spans` (Effect
/// `withLogSpan` labels with their start time in milliseconds, innermost
/// first) and `cause` (an already rendered cause, e.g. `Cause::pretty`).
/// `span_id` and `trace_id` correlate the record with a tracer `Span`.
#derive(Eq, @debug.Debug)
pub(all) struct LogEntry {
  timestamp_ms : Int64
  level : LogLevel
  message : String
  annotations : Array[(String, String)]
  span_id : String?
  trace_id : String?
  fiber_id : Int32?
  log_spans : Array[(String, Int64)]
  cause : String?
}

///|
pub impl Show for LogEntry with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend LogEntry with Show::{output}

///|
/// Build a `LogEntry`; every field other than the time, level and message is
/// optional (no annotations, log spans, fiber, cause or tracer correlation).
pub fn LogEntry::new(
  timestamp_ms~ : Int64,
  level~ : LogLevel,
  message~ : String,
  annotations? : ArrayView[(String, String)],
  span_id? : String,
  trace_id? : String,
  fiber_id? : Int32,
  log_spans? : ArrayView[(String, Int64)],
  cause? : String,
) -> LogEntry {
  {
    timestamp_ms,
    level,
    message,
    annotations: match annotations {
      Some(a) => a.to_owned()
      None => []
    },
    span_id,
    trace_id,
    fiber_id,
    log_spans: match log_spans {
      Some(s) => s.to_owned()
      None => []
    },
    cause,
  }
}

///|
fn pad_int(n : Int64, width : Int32) -> String {
  let s = n.to_string()
  if s.length() >= width {
    s
  } else {
    "0".repeat(width - s.length()) + s
  }
}

///|
/// Split an epoch millisecond time into the UTC civil date and time of day:
/// (year, month, day, hour, minute, second, millisecond).
fn civil_from_epoch_ms(
  ms : Int64,
) -> (Int64, Int64, Int64, Int64, Int64, Int64, Int64) {
  let day_ms = 86_400_000L
  let mut days = ms / day_ms
  let mut rem = ms % day_ms
  if rem < 0L {
    rem = rem + day_ms
    days = days - 1L
  }
  // Howard Hinnant's days_from_civil inverse.
  let z = days + 719_468L
  let era = (if z >= 0L { z } else { z - 146_096L }) / 146_097L
  let doe = z - era * 146_097L
  let yoe = (doe - doe / 1460L + doe / 36_524L - doe / 146_096L) / 365L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = doy - (153L * mp + 2L) / 5L + 1L
  let m = if mp < 10L { mp + 3L } else { mp - 9L }
  let y = yoe + era * 400L + (if m <= 2L { 1L } else { 0L })
  (
    y,
    m,
    d,
    rem / 3_600_000L,
    rem / 60_000L % 60L,
    rem / 1000L % 60L,
    rem % 1000L,
  )
}

///|
/// `Date.prototype.toISOString` of an epoch millisecond time
/// (`YYYY-MM-DDTHH:MM:SS.mmmZ`, with a signed six-digit year outside 0..9999).
fn iso_timestamp(ms : Int64) -> String {
  let (y, mo, d, h, mi, s, milli) = civil_from_epoch_ms(ms)
  let year = if y >= 0L && y <= 9999L {
    pad_int(y, 4)
  } else if y < 0L {
    "-" + pad_int(-y, 6)
  } else {
    "+" + pad_int(y, 6)
  }
  "\{year}-\{pad_int(mo, 2)}-\{pad_int(d, 2)}T\{pad_int(h, 2)}:\{pad_int(mi, 2)}:\{pad_int(s, 2)}.\{pad_int(milli, 3)}Z"
}

///|
/// `HH:MM:SS.mmm` in UTC: Effect's default date format for the console loggers.
fn time_of_day(ms : Int64) -> String {
  let (_, _, _, h, mi, s, milli) = civil_from_epoch_ms(ms)
  "\{pad_int(h, 2)}:\{pad_int(mi, 2)}:\{pad_int(s, 2)}.\{pad_int(milli, 3)}"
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
/// Effect's `formatLabel`: white space, `=` and `"` become `_` so a key can
/// never split or forge a `key=value` pair.
fn format_log_label(key : String) -> String {
  let sb = StringBuilder()
  for ch in key {
    if is_logfmt_space(ch) || ch == '=' || ch == '"' {
      sb.write_char('_')
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// A value is written bare unless it contains white space, `"` or `=`.
fn is_text_only(value : String) -> Bool {
  for ch in value {
    if is_logfmt_space(ch) || ch == '"' || ch == '=' {
      return false
    }
  }
  true
}

///|
/// Quote a value with JSON string syntax (Effect's `formatLogFmt`).
fn json_quote(value : String) -> String {
  @json.Json::string(value).stringify()
}

///|
/// Quote a value in double quotes, escaping bare `"` and leaving backslash
/// sequences as they are (Effect's `formatSimple`).
fn simple_quote(value : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  let chars = value.to_array()
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '\\' && i + 1 < chars.length() {
      sb.write_char('\\')
      sb.write_char(chars[i + 1])
      i = i + 2
      continue
    }
    if ch == '"' {
      sb.write_string("\\\"")
    } else {
      sb.write_char(ch)
    }
    i = i + 1
  }
  sb.write_char('"')
  sb.to_string()
}

///|
/// Annotations as a record: a repeated key keeps its first position and its last value.
fn dedupe_annotations(
  annotations : Array[(String, String)],
) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  for pair in annotations {
    let mut replaced = false
    for i in 0..<out.length() {
      if out[i].0 == pair.0 {
        out[i] = pair
        replaced = true
        break
      }
    }
    if !replaced {
      out.push(pair)
    }
  }
  out
}

///|
/// The key-value line shared by Effect's `formatLogFmt` and `formatSimple`.
fn LogEntry::key_value_line(
  self : LogEntry,
  quote : (String) -> String,
) -> String {
  let sb = StringBuilder()
  let field = (label : String, value : String) => {
    sb.write_string(format_log_label(label))
    sb.write_char('=')
    sb.write_string(if is_text_only(value) { value } else { quote(value) })
  }
  field("timestamp", iso_timestamp(self.timestamp_ms))
  sb.write_char(' ')
  field("level", self.level.as_str())
  if self.fiber_id is Some(id) {
    sb.write_char(' ')
    field("fiber", "#\{id}")
  }
  sb.write_char(' ')
  field("message", self.message)
  if self.cause is Some(cause) && !cause.is_empty() {
    sb.write_char(' ')
    field("cause", cause)
  }
  for span in self.log_spans {
    sb.write_char(' ')
    sb.write_string(format_log_label(span.0))
    sb.write_char('=')
    sb.write_string((self.timestamp_ms - span.1).to_string())
    sb.write_string("ms")
  }
  for pair in dedupe_annotations(self.annotations) {
    sb.write_char(' ')
    field(pair.0, pair.1)
  }
  if self.trace_id is Some(tid) {
    sb.write_char(' ')
    field("trace_id", tid)
  }
  if self.span_id is Some(sid) {
    sb.write_char(' ')
    field("span_id", sid)
  }
  sb.to_string()
}

///|
/// Format this `LogEntry` as Effect's `Logger.formatLogFmt` line:
/// `timestamp=<ISO> level=<LEVEL> fiber=#<id> message=<msg> cause=<cause> <span>=<n>ms <key>=<value>`.
/// Values containing white space, `"` or `=` are JSON-quoted; in keys and span
/// labels those characters become `_`. `fiber` and `cause` are omitted when
/// absent; `trace_id` and `span_id` follow the annotations when present.
pub fn LogEntry::to_logfmt_line(self : LogEntry) -> String {
  self.key_value_line(json_quote)
}

///|
/// Format this `LogEntry` as Effect's `Logger.formatSimple` line: the same fields
/// as `LogEntry::to_logfmt_line`, but quoted values only escape bare `"`
/// (control characters and backslash sequences are written as they are).
pub fn LogEntry::to_simple_line(self : LogEntry) -> String {
  self.key_value_line(simple_quote)
}

///|
/// Convert this `LogEntry` into Effect's `Logger.formatStructured` object:
/// `message`, `level`, `timestamp` (ISO-8601), `cause` (when present), `annotations`,
/// `spans` (label to elapsed milliseconds) and `fiberId` (`#<id>`, when known),
/// followed by `trace_id` and `span_id` when the entry is correlated with a span.
pub fn LogEntry::to_structured(self : LogEntry) -> @json.Json {
  let obj : Map[String, @json.Json] = Map([
    ("message", @json.Json::string(self.message)),
    ("level", @json.Json::string(self.level.as_str())),
    ("timestamp", @json.Json::string(iso_timestamp(self.timestamp_ms))),
  ])
  if self.cause is Some(cause) && !cause.is_empty() {
    obj["cause"] = @json.Json::string(cause)
  }
  let ann : Map[String, @json.Json] = Map([])
  for pair in self.annotations {
    ann[pair.0] = @json.Json::string(pair.1)
  }
  obj["annotations"] = @json.Json::object(ann)
  let spans : Map[String, @json.Json] = Map([])
  for span in self.log_spans {
    spans[span.0] = @json.Json::number((self.timestamp_ms - span.1).to_double())
  }
  obj["spans"] = @json.Json::object(spans)
  if self.fiber_id is Some(id) {
    obj["fiberId"] = @json.Json::string("#\{id}")
  }
  if self.trace_id is Some(tid) {
    obj["trace_id"] = @json.Json::string(tid)
  }
  if self.span_id is Some(sid) {
    obj["span_id"] = @json.Json::string(sid)
  }
  @json.Json::object(obj)
}

///|
/// Serialize this `LogEntry` as Effect's `Logger.formatJson` line (the
/// `LogEntry::to_structured` object as compact JSON).
pub fn LogEntry::to_json_line(self : LogEntry) -> String {
  self.to_structured().stringify()
}

///|
/// The `[<time>] <LEVEL> (#<fiber>) <span>=<n>ms...` prefix shared by the console loggers.
fn LogEntry::console_header(
  self : LogEntry,
  color : (String, Array[String]) -> String,
) -> String {
  let sb = StringBuilder()
  sb.write_string(color("[" + time_of_day(self.timestamp_ms) + "]", ["37"]))
  sb.write_char(' ')
  sb.write_string(color(self.level.as_str(), level_ansi_colors(self.level)))
  if self.fiber_id is Some(id) {
    sb.write_string(" (#\{id})")
  }
  for span in self.log_spans {
    sb.write_char(' ')
    sb.write_string(format_log_label(span.0))
    sb.write_char('=')
    sb.write_string((self.timestamp_ms - span.1).to_string())
    sb.write_string("ms")
  }
  sb.write_char(':')
  sb.to_string()
}

///|
/// Node's `util.inspect` quoting of a string: single quotes unless the text
/// contains one (then double quotes, then backticks), with control characters,
/// the chosen quote and backslash escaped.
fn inspect_string(s : String) -> String {
  let mut quote = '\''
  if s.contains("'") {
    if !s.contains("\"") {
      quote = '"'
    } else if !s.contains("`") && !s.contains("$" + "{") {
      quote = '`'
    }
  }
  let hex = "0123456789ABCDEF"
  let sb = StringBuilder()
  sb.write_char(quote)
  for ch in s {
    let code = ch.to_int()
    match ch {
      '\n' => sb.write_string("\\n")
      '\t' => sb.write_string("\\t")
      '\r' => sb.write_string("\\r")
      '\u{08}' => sb.write_string("\\b")
      '\u{0C}' => sb.write_string("\\f")
      '\\' => sb.write_string("\\\\")
      '\'' if quote == '\'' => sb.write_string("\\'")
      _ =>
        if code < 0x20 || (code >= 0x7F && code <= 0x9F) {
          sb.write_string("\\x")
          sb.write_char(hex.get_char(code >> 4).unwrap_or('0'))
          sb.write_char(hex.get_char(code & 15).unwrap_or('0'))
        } else {
          sb.write_char(ch)
        }
    }
  }
  sb.write_char(quote)
  sb.to_string()
}

///|
fn is_inspect_identifier(key : String) -> Bool {
  if key.is_empty() {
    return false
  }
  let mut first = true
  for ch in key {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      ch == '_' ||
      (!first && ch >= '0' && ch <= '9')
    if !ok {
      return false
    }
    first = false
  }
  true
}

///|
/// Node's `util.inspect` of a flat record of strings: on one line when it fits
/// the 80-column break length, otherwise one property per line.
fn inspect_record(pairs : Array[(String, String)]) -> String {
  let entries = pairs.map(pair => {
    let key = if is_inspect_identifier(pair.0) {
      pair.0
    } else {
      inspect_string(pair.0)
    }
    key + ": " + inspect_string(pair.1)
  })
  let n = entries.length()
  let mut total = 2 * n + 11
  let mut fits = total + n <= 80
  if fits {
    for e in entries {
      total = total + e.length()
      if total > 80 {
        fits = false
        break
      }
    }
  }
  if fits {
    "{ " + entries.join(", ") + " }"
  } else {
    "{\n  " + entries.join(",\n  ") + "\n}"
  }
}

///|
/// Format this `LogEntry` like Effect's `Logger.defaultLogger` console output:
/// `[HH:MM:SS.mmm] <LEVEL> (#<fiber>) <span>=<n>ms: <message> <cause> { key: 'value' }`,
/// with the time in UTC and the annotations rendered as Node's `util.inspect` does.
/// Tracer correlation, when present, follows as `trace_id=`/`span_id=`.
pub fn LogEntry::to_console_line(self : LogEntry) -> String {
  let sb = StringBuilder()
  sb.write_string(self.console_header((text, _) => text))
  sb.write_char(' ')
  sb.write_string(self.message)
  if self.cause is Some(cause) && !cause.is_empty() {
    sb.write_char(' ')
    sb.write_string(cause)
  }
  let anns = dedupe_annotations(self.annotations)
  if !anns.is_empty() {
    sb.write_char(' ')
    sb.write_string(inspect_record(anns))
  }
  if self.trace_id is Some(tid) {
    sb.write_string(" trace_id=")
    sb.write_string(tid)
  }
  if self.span_id is Some(sid) {
    sb.write_string(" span_id=")
    sb.write_string(sid)
  }
  sb.to_string()
}

///|
/// ANSI SGR codes Effect's pretty logger uses for each level.
fn level_ansi_colors(level : LogLevel) -> Array[String] {
  match level {
    Trace => ["90"]
    Debug => ["34"]
    Info => ["32"]
    Warn => ["33"]
    Error => ["31"]
    Fatal => ["101", "30"]
    All | Off => []
  }
}

///|
fn ansi_color(text : String, codes : Array[String]) -> String {
  let sb = StringBuilder()
  for code in codes {
    sb.write_string("\u001b[")
    sb.write_string(code)
    sb.write_char('m')
  }
  sb.write_string(text)
  sb.write_string("\u001b[0m")
  sb.to_string()
}

///|
fn write_indented(sb : StringBuilder, text : String) -> Unit {
  for line in text.split("\n") {
    sb.write_string("\n  ")
    sb.write_view(line)
  }
}

///|
/// Format this `LogEntry` like Effect's `Logger.consolePrettyTty`: a first line
/// `[HH:MM:SS.mmm] <LEVEL> (#<fiber>) <span>=<n>ms: <message>` (time in UTC), then,
/// indented by two spaces, the cause and one `key: value` line per annotation.
/// With `colors`, the time, level, message and keys get Effect's ANSI colors.
/// Tracer correlation, when present, is listed as `trace_id`/`span_id` annotations.
pub fn LogEntry::to_pretty_line(
  self : LogEntry,
  colors~ : Bool = false,
) -> String {
  let color = (text : String, codes : Array[String]) => {
    if colors {
      ansi_color(text, codes)
    } else {
      text
    }
  }
  let sb = StringBuilder()
  sb.write_string(self.console_header(color))
  sb.write_char(' ')
  sb.write_string(color(self.message, ["1", "36"]))
  if self.cause is Some(cause) && !cause.is_empty() {
    write_indented(sb, cause)
  }
  let anns = dedupe_annotations(self.annotations)
  if self.trace_id is Some(tid) {
    anns.push(("trace_id", tid))
  }
  if self.span_id is Some(sid) {
    anns.push(("span_id", sid))
  }
  for pair in anns {
    write_indented(sb, color(pair.0 + ":", ["1", "37"]) + " " + pair.1)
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
  priv base_spans : Array[(String, Int64)]
  priv fiber_id : Int32?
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
  { emit, clock: clk, base_annotations: [], base_spans: [], fiber_id: None, }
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
            All | Trace => c.trace(line)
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
/// Like Effect's `Logger.tracerLogger`, the event's attributes are the entry's
/// annotations followed by `effect.fiberId` (when known), `effect.logLevel` (the
/// uppercase label) and `effect.cause` (when the entry has a cause).
pub fn Logger::tracer_logger(
  active_span : () -> Span?,
  clock? : @Concurrent.Clock,
) -> Logger {
  Logger::new(
    entry => {
      if active_span() is Some(span) && !span.is_ended() {
        // Effect's tracerLogger: the annotations, then `effect.fiberId`,
        // `effect.logLevel` and (with a cause) `effect.cause`.
        let attrs : Array[(String, String)] = []
        for pair in entry.annotations {
          attrs.push(pair)
        }
        if entry.fiber_id is Some(id) {
          attrs.push(("effect.fiberId", id.to_string()))
        }
        attrs.push(("effect.logLevel", entry.level.as_str()))
        if entry.cause is Some(cause) && cause != "" {
          attrs.push(("effect.cause", cause))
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
  self.with_emit(entry => inner(f(entry)))
}

///|
/// This logger's context (clock, annotations, log spans, fiber) with a new sink.
fn Logger::with_emit(self : Logger, emit : (LogEntry) -> Unit) -> Logger {
  {
    emit,
    clock: self.clock,
    base_annotations: self.base_annotations.copy(),
    base_spans: self.base_spans.copy(),
    fiber_id: self.fiber_id,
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
  self.with_emit(entry => if entry.level.is_enabled(min_level) { inner(entry) })
}

///|
/// Return a new `Logger` whose minimum severity threshold is read dynamically
/// from `level_ref` on every emitted log entry, allowing live runtime threshold updates.
pub fn Logger::dynamic_min_level(
  self : Logger,
  level_ref : Ref[LogLevel],
) -> Logger {
  let inner = self.emit
  self.with_emit(entry => {
    if entry.level.is_enabled(level_ref.val) {
      inner(entry)
    }
  })
}

///|
fn prepend_logger_context(logger : Logger, entry : LogEntry) -> LogEntry {
  if logger.base_annotations.is_empty() &&
    logger.base_spans.is_empty() &&
    (logger.fiber_id is None || entry.fiber_id is Some(_)) {
    return entry
  }
  let all = logger.base_annotations.copy()
  for pair in entry.annotations {
    all.push(pair)
  }
  let spans = entry.log_spans.copy()
  for span in logger.base_spans {
    spans.push(span)
  }
  {
    ..entry,
    annotations: dedupe_annotations(all),
    log_spans: spans,
    fiber_id: match entry.fiber_id {
      Some(id) => Some(id)
      None => logger.fiber_id
    },
  }
}

///|
/// Combine two loggers so every emitted entry is delivered to both `self` and `other`,
/// while keeping each child's private annotations, log spans and fiber id isolated
/// from its sibling.
#alias(zip)
pub fn Logger::combine(self : Logger, other : Logger) -> Logger {
  let emit_a = self.emit
  let emit_b = other.emit
  let ctx_a = self.with_emit(emit_a)
  let ctx_b = other.with_emit(emit_b)
  {
    emit: entry => {
      emit_a(prepend_logger_context(ctx_a, entry))
      emit_b(prepend_logger_context(ctx_b, entry))
    },
    clock: self.clock,
    base_annotations: [],
    base_spans: [],
    fiber_id: None,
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
  { ..self.with_emit(self.emit), base_annotations: dedupe_annotations(merged), }
}

///|
/// Return a new `Logger` that adds an Effect log span (`Effect.withLogSpan`) to every
/// entry: `label` with its start time `start_ms` (default: now on this logger's
/// clock). Formatters render it as `<label>=<elapsed>ms`; the newest span comes first.
pub fn Logger::with_log_span(
  self : Logger,
  label : String,
  start_ms? : Int64,
) -> Logger {
  let start = match start_ms {
    Some(ms) => ms
    None => self.clock.now_ms()
  }
  let spans = [(label, start)]
  for span in self.base_spans {
    spans.push(span)
  }
  { ..self.with_emit(self.emit), base_spans: spans, }
}

///|
/// Return a new `Logger` whose entries carry `fiber_id` (rendered as `#<id>`, like
/// the id of the Effect fiber that logs).
pub fn Logger::with_fiber_id(self : Logger, fiber_id : Int32) -> Logger {
  { ..self.with_emit(self.emit), fiber_id: Some(fiber_id), }
}

///|
/// Emit a structured log entry at `level` with optional per-call annotations, an
/// already rendered `cause` (e.g. `@Concurrent.Cause::pretty`) and `Span` correlation.
/// Annotations behave as a record: a repeated key keeps its first position and
/// takes the last value.
pub fn Logger::log(
  self : Logger,
  level : LogLevel,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  cause? : String,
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
    annotations: dedupe_annotations(all_anns),
    span_id: sid,
    trace_id: tid,
    fiber_id: self.fiber_id,
    log_spans: self.base_spans.copy(),
    cause,
  }
  (self.emit)(entry)
}

///|
/// Emit a `Trace`-level log entry.
pub fn Logger::trace(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  cause? : String,
  span? : Span,
) -> Unit {
  self.log(Trace, message, annotations~, cause?, span?)
}

///|
/// Emit a `Debug`-level log entry.
pub fn Logger::debug(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  cause? : String,
  span? : Span,
) -> Unit {
  self.log(Debug, message, annotations~, cause?, span?)
}

///|
/// Emit an `Info`-level log entry.
pub fn Logger::info(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  cause? : String,
  span? : Span,
) -> Unit {
  self.log(Info, message, annotations~, cause?, span?)
}

///|
/// Emit a `Warn`-level log entry.
pub fn Logger::warn(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  cause? : String,
  span? : Span,
) -> Unit {
  self.log(Warn, message, annotations~, cause?, span?)
}

///|
/// Emit an `Error`-level log entry.
pub fn Logger::error(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  cause? : String,
  span? : Span,
) -> Unit {
  self.log(Error, message, annotations~, cause?, span?)
}

///|
/// Emit a `Fatal`-level log entry.
pub fn Logger::fatal(
  self : Logger,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
  cause? : String,
  span? : Span,
) -> Unit {
  self.log(Fatal, message, annotations~, cause?, span?)
}
