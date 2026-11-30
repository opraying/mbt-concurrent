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
pub fn Random::next_double(self : Random) -> Double {
  self.rng.next_double()
}

///|
/// Generate a pseudo-random boolean with 50/50 probability.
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
}

///|
/// Create a live `Console` writing leveled lines via `println`.
pub fn Console::live() -> Console {
  { write: (level, msg) => println("[\{console_level_tag(level)}] \{msg}"), }
}

///|
/// Create a silent no-op `Console` that discards all log messages.
pub fn Console::silent() -> Console {
  { write: (_, _) => (), }
}

///|
/// Create a `Console` backed by a `TestConsole` capture buffer.
pub fn Console::from_test(test_console : TestConsole) -> Console {
  { write: (level, msg) => test_console.record(level, msg), }
}

///|
/// Create a custom `Console` from a leveled writer callback.
pub fn Console::make(write : (ConsoleLevel, String) -> Unit) -> Console {
  { write, }
}

///|
/// Write `message` at `level` to this console.
pub fn Console::log(
  self : Console,
  level : ConsoleLevel,
  message : String,
) -> Unit {
  (self.write)(level, message)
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
