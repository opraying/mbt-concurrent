/// - **Overlay**: higher-order — Injectable pure-sync services (`Random`, `Console`, `TestConsole`, `ErrorReporter`).

///|
let next_random_seed : Ref[UInt64] = { val: 0x517CC1B727220A95UL, }

///|
/// Injectable pseudo-random number generator service backed by deterministic `SimRng`.
pub struct Random {
  priv rng : SimRng
}

///|
/// Create a new `Random` instance with an automatically advancing distinct seed.
pub fn Random::make() -> Random {
  let seed = next_random_seed.val
  next_random_seed.val = seed + 0x9E3779B97F4A7C15UL
  { rng: SimRng::new(seed), }
}

///|
/// Create a deterministic `Random` instance seeded with `seed`.
pub fn Random::seeded(seed : UInt64) -> Random {
  { rng: SimRng::new(seed), }
}

///|
/// Wrap an existing `SimRng` as a `Random` service.
pub fn Random::from_sim_rng(rng : SimRng) -> Random {
  { rng, }
}

///|
/// Generate the next 64-bit unsigned integer.
pub fn Random::next_u64(self : Random) -> UInt64 {
  self.rng.next_u64()
}

///|
/// Generate a pseudo-random integer in `[0, bound)`. Returns `0` when `bound <= 1`.
pub fn Random::next_int(self : Random, bound : Int32) -> Int32 {
  self.rng.next_int(bound)
}

///|
/// Generate a pseudo-random integer in `[min_inclusive, max_exclusive)`.
/// Returns `min_inclusive` when `max_exclusive <= min_inclusive`.
pub fn Random::int_between(
  self : Random,
  min_inclusive : Int32,
  max_exclusive : Int32,
) -> Int32 {
  if max_exclusive <= min_inclusive {
    return min_inclusive
  }
  let span = (max_exclusive.to_int64() - min_inclusive.to_int64()).reinterpret_as_uint64()
  let offset = (self.next_u64() % span).reinterpret_as_int64()
  (min_inclusive.to_int64() + offset).to_int()
}

///|
/// Generate a pseudo-random `Double` uniformly distributed in `[0.0, 1.0)`.
#alias(next)
pub fn Random::next_double(self : Random) -> Double {
  self.rng.next_double()
}

///|
/// Generate a pseudo-random boolean with 50/50 probability.
#alias(next_boolean)
pub fn Random::next_bool(self : Random) -> Bool {
  (self.next_u64() & 1UL) == 1UL
}

///|
/// Return `true` with `probability` in `[0.0, 1.0]`.
/// `NaN` or non-positive values return `false`; values `>= 1.0` return `true`.
pub fn Random::chance(self : Random, probability : Double) -> Bool {
  if probability != probability || probability <= 0.0 {
    return false
  }
  if probability >= 1.0 {
    return true
  }
  self.next_double() < probability
}

///|
/// Return a new array containing all elements of `items` shuffled via Fisher-Yates.
pub fn[A] Random::shuffle(self : Random, items : ArrayView[A]) -> Array[A] {
  let out : Array[A] = []
  for item in items {
    out.push(item)
  }
  let mut i = out.length() - 1
  while i > 0 {
    let j = self.next_int(i + 1)
    let tmp = out[i]
    out[i] = out[j]
    out[j] = tmp
    i = i - 1
  }
  out
}

///|
/// Pick a uniformly random element from `items`, or `None` when `items` is empty.
pub fn[A] Random::choice(self : Random, items : ArrayView[A]) -> A? {
  if items.is_empty() {
    return None
  }
  Some(items[self.next_int(items.length())])
}

///|
fn hex_nibble_char(nibble : UInt64) -> Char {
  match nibble & 0xFUL {
    0UL => '0'
    1UL => '1'
    2UL => '2'
    3UL => '3'
    4UL => '4'
    5UL => '5'
    6UL => '6'
    7UL => '7'
    8UL => '8'
    9UL => '9'
    10UL => 'a'
    11UL => 'b'
    12UL => 'c'
    13UL => 'd'
    14UL => 'e'
    _ => 'f'
  }
}

///|
fn write_hex_nibbles(
  sb : StringBuilder,
  val : UInt64,
  start_shift : Int32,
  count : Int32,
) -> Unit {
  let mut i = 0
  while i < count {
    let shift = start_shift - i * 4
    sb.write_char(hex_nibble_char(val >> shift))
    i = i + 1
  }
}

///|
/// Generate an RFC 4122 version 4 UUID string (`xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx`).
pub fn Random::uuid_v4(self : Random) -> String {
  let hi = (self.next_u64() & 0xFFFFFFFFFFFF0FFFUL) | 0x0000000000004000UL
  let lo = (self.next_u64() & 0x3FFFFFFFFFFFFFFFUL) | 0x8000000000000000UL
  let sb = StringBuilder()
  write_hex_nibbles(sb, hi, 60, 8)
  sb.write_char('-')
  write_hex_nibbles(sb, hi, 28, 4)
  sb.write_char('-')
  write_hex_nibbles(sb, hi, 12, 4)
  sb.write_char('-')
  write_hex_nibbles(sb, lo, 60, 4)
  sb.write_char('-')
  write_hex_nibbles(sb, lo, 44, 12)
  sb.to_string()
}

///|
/// Severity level for structured `Console` output.
#derive(Eq, @debug.Debug)
pub(all) enum ConsoleLevel {
  Trace
  Debug
  Info
  Warn
  Error
  Log
}

///|
pub impl Show for ConsoleLevel with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ConsoleLevel with Show::{output}

///|
fn console_level_tag(level : ConsoleLevel) -> String {
  match level {
    Trace => "TRACE"
    Debug => "DEBUG"
    Info => "INFO"
    Warn => "WARN"
    Error => "ERROR"
    Log => "LOG"
  }
}

///|
fn[T] push_bounded(buf : Array[T], max_len : Int32?, item : T) -> Unit {
  match max_len {
    None => buf.push(item)
    Some(limit) =>
      if limit > 0 {
        while buf.length() >= limit {
          ignore(buf.remove(0))
        }
        buf.push(item)
      }
  }
}

///|
/// Deterministic in-memory console capture buffer for testing structured log output.
/// When `max_lines` is provided, retains at most the most recent `max_lines` entries.
pub struct TestConsole {
  priv max_lines : Int32?
  priv records : Array[(ConsoleLevel, String)]
}

///|
/// Create a new `TestConsole` with optional bounded capacity `max_lines`.
pub fn TestConsole::make(max_lines? : Int32) -> TestConsole {
  { max_lines, records: [], }
}

///|
fn TestConsole::record(
  self : TestConsole,
  level : ConsoleLevel,
  message : String,
) -> Unit {
  push_bounded(self.records, self.max_lines, (level, message))
}

///|
/// Expose this `TestConsole` as a `Console` service.
pub fn TestConsole::as_console(self : TestConsole) -> Console {
  Console::from_test(self)
}

///|
/// Return all captured log messages in chronological order.
#alias(log_lines)
pub fn TestConsole::lines(self : TestConsole) -> Array[String] {
  let out : Array[String] = []
  for entry in self.records {
    out.push(entry.1)
  }
  out
}

///|
/// Return all captured messages logged at `ConsoleLevel::Error` in chronological order.
pub fn TestConsole::error_lines(self : TestConsole) -> Array[String] {
  let out : Array[String] = []
  for entry in self.records {
    if entry.0 == Error {
      out.push(entry.1)
    }
  }
  out
}

///|
/// Return a copy of all captured `(ConsoleLevel, String)` entries in chronological order.
pub fn TestConsole::entries(
  self : TestConsole,
) -> Array[(ConsoleLevel, String)] {
  self.records.copy()
}

///|
/// Clear all captured log entries.
pub fn TestConsole::clear(self : TestConsole) -> Unit {
  self.records.clear()
}

///|
/// Return the number of currently stored log entries.
pub fn TestConsole::len(self : TestConsole) -> Int32 {
  self.records.length()
}

///|
/// Injectable structured logging console service.
pub struct Console {
  priv write : (ConsoleLevel, String) -> Unit
  priv on_clear : () -> Unit
  priv state : ConsoleState
}

///|
priv struct ConsoleState {
  mut group_depth : Int32
  counts : Map[String, Int32]
  timers : Map[String, Int64]
}

///|
fn ConsoleState::new() -> ConsoleState {
  { group_depth: 0, counts: Map([]), timers: Map([]), }
}

///|
/// Create a live `Console` writing leveled lines via `println`.
pub fn Console::live() -> Console {
  {
    write: (level, msg) => println("[\{console_level_tag(level)}] \{msg}"),
    on_clear: () => (),
    state: ConsoleState::new(),
  }
}

///|
/// Create a silent no-op `Console` that discards all log messages.
pub fn Console::silent() -> Console {
  { write: (_, _) => (), on_clear: () => (), state: ConsoleState::new(), }
}

///|
/// Create a `Console` backed by a `TestConsole` capture buffer.
pub fn Console::from_test(test_console : TestConsole) -> Console {
  {
    write: (level, msg) => test_console.record(level, msg),
    on_clear: () => test_console.clear(),
    state: ConsoleState::new(),
  }
}

///|
/// Create a custom `Console` from a leveled writer callback.
pub fn Console::make(write : (ConsoleLevel, String) -> Unit) -> Console {
  { write, on_clear: () => (), state: ConsoleState::new(), }
}

///|
/// Write `message` at `level` to this console, indented by two spaces per open group.
pub fn Console::log(
  self : Console,
  level : ConsoleLevel,
  message : String,
) -> Unit {
  if self.state.group_depth <= 0 {
    (self.write)(level, message)
  } else {
    (self.write)(level, "  ".repeat(self.state.group_depth) + message)
  }
}

///|
/// Write an `Info`-level message to this console.
pub fn Console::info(self : Console, message : String) -> Unit {
  self.log(Info, message)
}

///|
/// Write a `Warn`-level message to this console.
pub fn Console::warn(self : Console, message : String) -> Unit {
  self.log(Warn, message)
}

///|
/// Write an `Error`-level message to this console.
pub fn Console::error(self : Console, message : String) -> Unit {
  self.log(Error, message)
}

///|
/// Write a `Debug`-level message to this console.
pub fn Console::debug(self : Console, message : String) -> Unit {
  self.log(Debug, message)
}

///|
/// Write a `Trace`-level message to this console.
pub fn Console::trace(self : Console, message : String) -> Unit {
  self.log(Trace, message)
}

///|
/// Write a default `Log`-level message to this console (Effect `Console.log`).
pub fn Console::log_line(self : Console, message : String) -> Unit {
  self.log(Log, message)
}

///|
/// Injectable structured error/defect/cause reporter service with cumulative report count.
pub struct ErrorReporter {
  priv on_report : (String, String) -> Unit
  priv reported_count : Ref[Int64]
}

///|
/// Create an `ErrorReporter` backed by `on_report(category, message)`.
pub fn ErrorReporter::make(
  on_report : (String, String) -> Unit,
) -> ErrorReporter {
  { on_report, reported_count: { val: 0L, }, }
}

///|
/// Create a no-op `ErrorReporter` that discards messages while still tracking `count()`.
pub fn ErrorReporter::noop() -> ErrorReporter {
  ErrorReporter::make((_, _) => ())
}

///|
/// Create an in-memory `ErrorReporter` paired with a snapshot getter returning `(category, message)` pairs.
/// When `max_entries` is provided, retains at most the most recent `max_entries` reports.
pub fn ErrorReporter::in_memory(
  max_entries? : Int32,
) -> (ErrorReporter, () -> Array[(String, String)]) {
  let records : Array[(String, String)] = []
  let reporter = ErrorReporter::make((category, message) => {
    push_bounded(records, max_entries, (category, message))
  })
  (reporter, () => records.copy())
}

///|
/// Combine two `ErrorReporter` instances so reports are fanned out to both sinks.
pub fn ErrorReporter::combine(
  self : ErrorReporter,
  other : ErrorReporter,
) -> ErrorReporter {
  ErrorReporter::make((category, message) => {
    self.report_message(category, message)
    other.report_message(category, message)
  })
}

///|
/// Report a categorized diagnostic message and increment `count()`.
pub fn ErrorReporter::report_message(
  self : ErrorReporter,
  category : String,
  message : String,
) -> Unit {
  self.reported_count.val = self.reported_count.val + 1L
  (self.on_report)(category, message)
}

///|
/// Report an unexpected `Defect` under the `"defect"` category.
pub fn ErrorReporter::report_defect(
  self : ErrorReporter,
  defect : Defect,
) -> Unit {
  let msg = if defect.location.is_empty() {
    defect.message
  } else {
    "\{defect.location}: \{defect.message}"
  }
  self.report_message("defect", msg)
}

///|
/// Report a non-empty `Cause[E]` under the `"cause"` category using `format_error`.
/// Empty causes are ignored without incrementing `count()`.
pub fn[E] ErrorReporter::report_cause_with(
  self : ErrorReporter,
  cause : Cause[E],
  format_error : (E) -> String,
) -> Unit {
  if cause.is_empty() {
    return
  }
  self.report_message("cause", cause.pretty_with(format_error))
}

///|
/// Report a non-empty `Cause[E]` under the `"cause"` category using `Show`.
/// Empty causes are ignored without incrementing `count()`.
#alias(report)
pub fn[E : Show] ErrorReporter::report_cause(
  self : ErrorReporter,
  cause : Cause[E],
) -> Unit {
  self.report_cause_with(cause, e => e.to_string())
}

///|
/// Return the total number of reports delivered through this `ErrorReporter`.
pub fn ErrorReporter::count(self : ErrorReporter) -> Int64 {
  self.reported_count.val
}

///|
/// Generate a pseudo-random `Double` uniformly distributed in `[min, max)`.
/// Returns `min` when `max <= min`, when either bound is `NaN`, or when either bound is
/// infinite (there is no uniform distribution over an unbounded range). The result never
/// overflows (`max - min` may exceed `Double`'s range for bounds of opposite sign) and is
/// always strictly below `max`, even where floating-point rounding would reach it.
pub fn Random::next_between(
  self : Random,
  min : Double,
  max : Double,
) -> Double {
  if !(max > min) || min.is_inf() || max.is_inf() {
    return min
  }
  let d = self.next_double()
  let span = max - min
  let r = if span.is_inf() {
    // Opposite-sign bounds: interpolate without forming the overflowing span.
    min * (1.0 - d) + max * d
  } else {
    min + d * span
  }
  if r >= max {
    double_next_below(max, min)
  } else if r < min {
    min
  } else {
    r
  }
}

///|
/// Largest `Double` strictly below finite `x`, but never below `floor`.
fn double_next_below(x : Double, floor : Double) -> Double {
  let bits = x.reinterpret_as_uint64()
  let below = if x == 0.0 {
    // Below +0.0 / -0.0 is the smallest negative subnormal.
    0x8000_0000_0000_0001UL.reinterpret_as_double()
  } else if x > 0.0 {
    (bits - 1UL).reinterpret_as_double()
  } else {
    (bits + 1UL).reinterpret_as_double()
  }
  if below < floor {
    floor
  } else {
    below
  }
}

///|
/// Generate a pseudo-random integer in `[min, max]` (both inclusive, as in Effect), or in
/// `[min, max)` when `half_open` is `true`. Returns `min` when the range is empty.
pub fn Random::next_int_between(
  self : Random,
  min : Int32,
  max : Int32,
  half_open~ : Bool = false,
) -> Int32 {
  let span = max.to_int64() - min.to_int64() + (if half_open { 0L } else { 1L })
  if span <= 0L {
    return min
  }
  let offset = (self.next_u64() % span.reinterpret_as_uint64()).reinterpret_as_int64()
  (min.to_int64() + offset).to_int()
}

///|
/// Return all captured messages logged at `ConsoleLevel::Warn` in chronological order.
pub fn TestConsole::warn_lines(self : TestConsole) -> Array[String] {
  self.lines_at(Warn)
}

///|
/// Return all captured messages logged at `ConsoleLevel::Info` in chronological order.
pub fn TestConsole::info_lines(self : TestConsole) -> Array[String] {
  self.lines_at(Info)
}

///|
/// Return all captured messages logged at `ConsoleLevel::Debug` in chronological order.
pub fn TestConsole::debug_lines(self : TestConsole) -> Array[String] {
  self.lines_at(Debug)
}

///|
/// Return all captured messages logged at `ConsoleLevel::Trace` in chronological order.
pub fn TestConsole::trace_lines(self : TestConsole) -> Array[String] {
  self.lines_at(Trace)
}

///|
fn TestConsole::lines_at(
  self : TestConsole,
  level : ConsoleLevel,
) -> Array[String] {
  let out : Array[String] = []
  for entry in self.records {
    if entry.0 == level {
      out.push(entry.1)
    }
  }
  out
}

///|
/// Write an `Error`-level `"Assertion failed: <message>"` line when `condition` is `false`;
/// does nothing otherwise.
pub fn Console::assert_(
  self : Console,
  condition : Bool,
  message : String,
) -> Unit {
  if !condition {
    self.log(Error, "Assertion failed: " + message)
  }
}

///|
/// Increment the call counter for `label` and write `"<label>: <count>"` at `Info` level.
pub fn Console::count(self : Console, label~ : String = "default") -> Unit {
  let n = self.state.counts.get(label).unwrap_or(0) + 1
  self.state.counts[label] = n
  self.log(Info, "\{label}: \{n}")
}

///|
/// Reset the call counter for `label` so the next `count` starts again at `1`.
pub fn Console::count_reset(
  self : Console,
  label~ : String = "default",
) -> Unit {
  self.state.counts.remove(label)
}

///|
/// Write the structural (`Debug`) rendering of `item` at `Info` level.
pub fn[A : @debug.Debug] Console::dir(self : Console, item : A) -> Unit {
  self.log(Info, @debug.to_string(item))
}

///|
/// Open an output group: write the optional `label` at `Info` level, then indent every
/// following line by two more spaces until the matching `group_end`.
pub fn Console::group(self : Console, label? : String) -> Unit {
  if label is Some(text) {
    self.log(Info, text)
  }
  self.state.group_depth = self.state.group_depth + 1
}

///|
/// Close the innermost output group opened by `group` (no-op when none is open).
pub fn Console::group_end(self : Console) -> Unit {
  if self.state.group_depth > 0 {
    self.state.group_depth = self.state.group_depth - 1
  }
}

///|
/// Run `body` inside an output group; the group is closed when `body` returns or raises.
pub fn[T] Console::with_group(
  self : Console,
  body : () -> T raise?,
  label? : String,
) -> T raise? {
  self.group(label?)
  defer self.group_end()
  body()
}

///|
/// Start (or restart) the timer `label`, reading the current time from `clock`.
pub fn Console::time(
  self : Console,
  clock : Clock,
  label~ : String = "default",
) -> Unit {
  self.state.timers[label] = clock.now_ms()
}

///|
/// Write `"<label>: <elapsed>ms"` at `Info` level for a running timer without stopping it.
/// Unknown labels write a `Warn`-level notice instead.
pub fn Console::time_log(
  self : Console,
  clock : Clock,
  label~ : String = "default",
) -> Unit {
  match self.state.timers.get(label) {
    Some(started) => self.log(Info, "\{label}: \{clock.now_ms() - started}ms")
    None => self.log(Warn, "Timer '\{label}' does not exist")
  }
}

///|
/// Stop the timer `label` and write `"<label>: <elapsed>ms"` at `Info` level.
/// Unknown labels write a `Warn`-level notice instead.
pub fn Console::time_end(
  self : Console,
  clock : Clock,
  label~ : String = "default",
) -> Unit {
  self.time_log(clock, label~)
  self.state.timers.remove(label)
}

///|
/// Run `body` under the timer `label`: the timer starts before `body` and its elapsed time
/// is written when `body` returns or raises.
pub fn[T] Console::with_time(
  self : Console,
  clock : Clock,
  body : () -> T raise?,
  label~ : String = "default",
) -> T raise? {
  self.time(clock, label~)
  defer self.time_end(clock, label~)
  body()
}

///|
/// Per-error reporting metadata consulted by `ErrorReporter::report_reportable`
/// (Effect's `ErrorReporter.ignore` / `severity` / `attributes` annotations).
/// Every method has a default, so `impl Reportable for MyError` is enough to opt in.
pub(open) trait Reportable {
  /// `true` when this error must not be reported at all.
  fn is_ignored(Self) -> Bool = _
  /// Severity attached to the report (defaults to `Info`, as in Effect).
  fn get_severity(Self) -> ConsoleLevel = _
  /// Extra key/value attributes attached to the report.
  fn get_attributes(Self) -> Map[String, String] = _
}

///|
impl Reportable with fn is_ignored(_self) {
  false
}

///|
impl Reportable with fn get_severity(_self) {
  Info
}

///|
impl Reportable with fn get_attributes(_self) {
  Map([])
}

///|
/// Report a `Cause[E]` reason by reason, honouring `Reportable` metadata: interrupts are
/// skipped, typed failures with `is_ignored() == true` are skipped, and each remaining reason
/// is delivered as `on_report(category, message)` where `category` is the upper-case severity
/// (`"INFO"`, `"ERROR"`, ...; defects and cleanup failures use `"ERROR"`) and `message` is the
/// pretty-printed reason followed by ` {key=value, ...}` when attributes are present.
pub fn[E : Show + Reportable] ErrorReporter::report_reportable(
  self : ErrorReporter,
  cause : Cause[E],
) -> Unit {
  for reason in cause.reasons {
    match reason {
      Interrupt(_) => ()
      Fail(e) =>
        if !Reportable::is_ignored(e) {
          let sb = StringBuilder()
          sb.write_string(reason_pretty(reason, x => Show::to_string(x)))
          let attrs = Reportable::get_attributes(e)
          if !attrs.is_empty() {
            sb.write_string(" {")
            let mut first = true
            attrs.each((k, v) => {
              if !first {
                sb.write_string(", ")
              }
              first = false
              sb.write_string("\{k}=\{v}")
            })
            sb.write_string("}")
          }
          self.report_message(
            console_level_tag(Reportable::get_severity(e)),
            sb.to_string(),
          )
        }
      Die(_) | Cleanup(_) =>
        self.report_message(
          "ERROR",
          reason_pretty(reason, x => Show::to_string(x)),
        )
    }
  }
}

///|
/// Execute `f(self)` with access to this `Console` instance (Effect `Console.consoleWith` parity).
pub fn[A] Console::console_with(
  self : Console,
  f : (Console) -> A raise?,
) -> A raise? {
  f(self)
}

///|
/// Clear console output (clearing the backing `TestConsole` when attached) and reset
/// active group indentation, counters, and timers (Effect `Console.clear` parity).
pub fn Console::clear(self : Console) -> Unit {
  self.state.group_depth = 0
  self.state.counts.clear()
  self.state.timers.clear()
  (self.on_clear)()
}

///|
/// Format tabular `rows` (each row given as `(column, value)` pairs) and log them at `Info`
/// level, optionally filtering to `columns` when non-empty (Effect `Console.table` parity).
pub fn Console::table(
  self : Console,
  rows : ArrayView[Array[(String, String)]],
  columns~ : ArrayView[String] = [][:],
) -> Unit {
  if rows.is_empty() {
    self.log(Info, "(empty table)")
    return
  }
  let headers : Array[String] = []
  if !columns.is_empty() {
    for col in columns {
      headers.push(col)
    }
  } else {
    let seen : Map[String, Unit] = Map([])
    for row in rows {
      for pair in row {
        if !seen.contains(pair.0) {
          seen[pair.0] = ()
          headers.push(pair.0)
        }
      }
    }
  }
  let sb = StringBuilder()
  for i in 0..<headers.length() {
    if i > 0 {
      sb.write_string(" | ")
    }
    sb.write_string(headers[i])
  }
  for row in rows {
    sb.write_char('\n')
    let row_map : Map[String, String] = Map([])
    for pair in row {
      row_map[pair.0] = pair.1
    }
    for i in 0..<headers.length() {
      if i > 0 {
        sb.write_string(" | ")
      }
      sb.write_string(row_map.get(headers[i]).unwrap_or(""))
    }
  }
  self.log(Info, sb.to_string())
}

///|
/// Return the canonical annotation key marking an error as ignored by error reporting
/// (Effect `ErrorReporter.ignore` parity).
pub fn ErrorReporter::ignore() -> String {
  "~effect/ErrorReporter/ignore"
}

///|
/// Return the canonical annotation key overriding the severity level of a reported error
/// (Effect `ErrorReporter.severity` parity).
pub fn ErrorReporter::severity() -> String {
  "~effect/ErrorReporter/severity"
}

///|
/// Return the canonical annotation key attaching key-value metadata to a reported error
/// (Effect `ErrorReporter.attributes` parity).
pub fn ErrorReporter::attributes() -> String {
  "~effect/ErrorReporter/attributes"
}

///|
/// Return `true` when `error` is marked as ignored by its `Reportable` implementation
/// (Effect `ErrorReporter.isIgnored`).
pub fn[E : Reportable] ErrorReporter::is_ignored(error : E) -> Bool {
  Reportable::is_ignored(error)
}

///|
/// Return the reporting severity attached to `error` via its `Reportable` implementation
/// (Effect `ErrorReporter.getSeverity`).
pub fn[E : Reportable] ErrorReporter::get_severity(error : E) -> ConsoleLevel {
  Reportable::get_severity(error)
}

///|
/// Return the extra key/value attributes attached to `error` via its `Reportable` implementation
/// (Effect `ErrorReporter.getAttributes`).
pub fn[E : Reportable] ErrorReporter::get_attributes(
  error : E,
) -> Map[String, String] {
  Reportable::get_attributes(error)
}
