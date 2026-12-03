/// - **Overlay**: builder-values — Pure-MoonBit 5/6-field UTC `Cron` parser, matcher, next-delay solver, and `StepSchedule::cron`.

///|
/// Structured error raised when parsing an invalid 5-field or 6-field cron expression.
#derive(Eq, @debug.Debug)
pub(all) suberror CronParseError {
  InvalidFieldCount(Int32)
  InvalidField(String, String)
  OutOfRange(String, Int32, Int32, Int32)
  InvalidRange(String, Int32, Int32)
  InvalidStep(String, String)
}

///|
pub impl Show for CronParseError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CronParseError with Show::{output}

///|
/// Pure-MoonBit UTC cron schedule supporting standard 5-field (`min hour dom month dow`)
/// and optional 6-field (`sec min hour dom month dow`) expressions.
#derive(Eq, @debug.Debug)
pub struct Cron {
  priv seconds : UInt64
  priv minutes : UInt64
  priv hours : UInt64
  priv days : UInt64
  priv months : UInt64
  priv weekdays : UInt64
  priv has_seconds : Bool
  priv day_and_weekday : Bool
  /// Bit `i` set when field `i` (second, minute, hour, day, month, weekday) is Effect's
  /// empty (unrestricted) set rather than an explicit list, which only `format` observes.
  priv unrestricted : Int32
  priv tz_offset_minutes : Int32
  priv tz : @Data.TimeZone?
}

///|
pub impl Show for Cron with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Cron with Show::{output}

///|
fn is_ascii_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

///|
fn split_ws(input : String) -> Array[String] {
  let fields : Array[String] = []
  let buf = StringBuilder()
  let mut has_chars = false
  for c in input {
    if is_ascii_ws(c) {
      if has_chars {
        fields.push(buf.to_string())
        buf.reset()
        has_chars = false
      }
    } else {
      buf.write_char(c)
      has_chars = true
    }
  }
  if has_chars {
    fields.push(buf.to_string())
  }
  fields
}

///|
fn split_char(input : String, sep : Char) -> Array[String] {
  let parts : Array[String] = []
  let buf = StringBuilder()
  for c in input {
    if c == sep {
      parts.push(buf.to_string())
      buf.reset()
    } else {
      buf.write_char(c)
    }
  }
  parts.push(buf.to_string())
  parts
}

///|
fn to_ascii_lower(input : String) -> String {
  let buf = StringBuilder()
  for c in input {
    if c >= 'A' && c <= 'Z' {
      buf.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
fn parse_uint_strict(token : String) -> Int32? {
  if token.is_empty() {
    return None
  }
  let mut acc = 0
  for c in token {
    if c < '0' || c > '9' {
      return None
    }
    let digit = c.to_int() - '0'.to_int()
    if acc > 100_000_000 {
      return None
    }
    acc = acc * 10 + digit
  }
  Some(acc)
}

///|
fn month_alias(token : String) -> Int32? {
  match to_ascii_lower(token) {
    "jan" => Some(1)
    "feb" => Some(2)
    "mar" => Some(3)
    "apr" => Some(4)
    "may" => Some(5)
    "jun" => Some(6)
    "jul" => Some(7)
    "aug" => Some(8)
    "sep" => Some(9)
    "oct" => Some(10)
    "nov" => Some(11)
    "dec" => Some(12)
    _ => None
  }
}

///|
fn weekday_alias(token : String) -> Int32? {
  match to_ascii_lower(token) {
    "sun" => Some(0)
    "mon" => Some(1)
    "tue" => Some(2)
    "wed" => Some(3)
    "thu" => Some(4)
    "fri" => Some(5)
    "sat" => Some(6)
    _ => None
  }
}

///|
fn parse_atom(
  field_name : String,
  token : String,
  allow_month_alias : Bool,
  allow_weekday_alias : Bool,
) -> Int32 raise CronParseError {
  if allow_month_alias {
    if month_alias(token) is Some(v) {
      return v
    }
  }
  if allow_weekday_alias {
    if weekday_alias(token) is Some(v) {
      return v
    }
  }
  match parse_uint_strict(token) {
    Some(v) => v
    None => raise InvalidField(field_name, token)
  }
}

///|
fn set_field_bit(
  mask : UInt64,
  value : Int32,
  normalize_sunday : Bool,
) -> UInt64 {
  let normalized = if normalize_sunday && value == 7 { 0 } else { value }
  mask | (1UL << normalized)
}

///|
fn parse_cron_field(
  field_name : String,
  raw : String,
  min_val : Int32,
  max_val : Int32,
  allow_month_alias : Bool,
  allow_weekday_alias : Bool,
  normalize_sunday : Bool,
) -> (UInt64, Bool) raise CronParseError {
  let items = split_char(raw, ',')
  if items.is_empty() {
    raise InvalidField(field_name, raw)
  }
  let mut mask = 0UL
  let mut first_is_wildcard = false
  for idx in 0..<items.length() {
    let item = items[idx]
    if item.is_empty() {
      raise InvalidField(field_name, raw)
    }
    let slash_parts = split_char(item, '/')
    if slash_parts.length() > 2 {
      raise InvalidStep(field_name, item)
    }
    let base = slash_parts[0]
    let step : Int32? = if slash_parts.length() == 2 {
      let step_raw = slash_parts[1]
      match parse_uint_strict(step_raw) {
        Some(s) =>
          if s < 1 || s > max_val {
            raise InvalidStep(field_name, item)
          } else {
            Some(s)
          }
        None => raise InvalidStep(field_name, item)
      }
    } else {
      None
    }
    if idx == 0 && base == "*" {
      first_is_wildcard = true
    }
    if base == "*" {
      let stride = match step {
        Some(s) => s
        None => 1
      }
      let mut v = min_val
      while v <= max_val {
        mask = set_field_bit(mask, v, normalize_sunday)
        v = v + stride
      }
    } else {
      let dash_parts = split_char(base, '-')
      if dash_parts.length() > 2 {
        raise InvalidField(field_name, item)
      }
      if dash_parts.length() == 2 {
        let lo = parse_atom(
          field_name,
          dash_parts[0],
          allow_month_alias,
          allow_weekday_alias,
        )
        let hi = parse_atom(
          field_name,
          dash_parts[1],
          allow_month_alias,
          allow_weekday_alias,
        )
        if lo < min_val || lo > max_val {
          raise OutOfRange(field_name, lo, min_val, max_val)
        }
        if hi < min_val || hi > max_val {
          raise OutOfRange(field_name, hi, min_val, max_val)
        }
        if lo > hi {
          raise InvalidRange(field_name, lo, hi)
        }
        let stride = match step {
          Some(s) => s
          None => 1
        }
        let mut v = lo
        while v <= hi {
          mask = set_field_bit(mask, v, normalize_sunday)
          v = v + stride
        }
      } else {
        let start = parse_atom(
          field_name, base, allow_month_alias, allow_weekday_alias,
        )
        if start < min_val || start > max_val {
          raise OutOfRange(field_name, start, min_val, max_val)
        }
        match step {
          Some(stride) => {
            let mut v = start
            while v <= max_val {
              mask = set_field_bit(mask, v, normalize_sunday)
              v = v + stride
            }
          }
          None => mask = set_field_bit(mask, start, normalize_sunday)
        }
      }
    }
  }
  if mask == 0UL {
    raise InvalidField(field_name, raw)
  }
  (mask, first_is_wildcard)
}

///|
/// Parse a 5-field (`minute hour day month weekday`) or 6-field
/// (`second minute hour day month weekday`) cron expression with an optional
/// fixed timezone offset in minutes from UTC (`tz_offset_minutes`, default `0` UTC).
/// Supports `*`, ranges `a-b`, steps `*/n`, `a-b/n`, `a/n`, comma lists,
/// month aliases (`jan`-`dec`), weekday aliases (`sun`-`sat`), and Sunday as `0` or `7`.
pub fn Cron::parse(
  expr : String,
  tz_offset_minutes~ : Int32 = 0,
  tz? : @Data.TimeZone,
) -> Cron raise CronParseError {
  let parts = split_ws(expr)
  let count = parts.length()
  if count != 5 && count != 6 {
    raise InvalidFieldCount(count)
  }
  let has_seconds = count == 6
  let offset = if has_seconds { 1 } else { 0 }
  let seconds = if has_seconds {
    parse_cron_field("second", parts[0], 0, 59, false, false, false).0
  } else {
    1UL
  }
  let (minutes, _) = parse_cron_field(
    "minute",
    parts[offset],
    0,
    59,
    false,
    false,
    false,
  )
  let (hours, _) = parse_cron_field(
    "hour",
    parts[offset + 1],
    0,
    23,
    false,
    false,
    false,
  )
  let (days, days_wildcard) = parse_cron_field(
    "day",
    parts[offset + 2],
    1,
    31,
    false,
    false,
    false,
  )
  let (months, _) = parse_cron_field(
    "month",
    parts[offset + 3],
    1,
    12,
    true,
    false,
    false,
  )
  let (weekdays, weekdays_wildcard) = parse_cron_field(
    "weekday",
    parts[offset + 4],
    0,
    7,
    false,
    true,
    true,
  )
  let day_and_weekday = days_wildcard || weekdays_wildcard
  let field_offset = if has_seconds { 0 } else { 1 }
  let mut unrestricted = 0
  for i in 0..<count {
    if cron_field_is_unrestricted(parts[i]) {
      unrestricted = unrestricted | (1 << (i + field_offset))
    }
  }
  let eff_tz_offset_minutes = match tz {
    Some(@Data.TimeZone::Offset(ms)) => (ms / 60_000L).to_int()
    _ => tz_offset_minutes
  }
  {
    seconds,
    minutes,
    hours,
    days,
    months,
    weekdays,
    has_seconds,
    day_and_weekday,
    unrestricted,
    tz_offset_minutes: eff_tz_offset_minutes,
    tz,
  }
}

///|
/// Effect's `parseSegment` leaves a field's set empty (unrestricted) exactly when its
/// first comma item is `*` or `*/1`; every other field lists its values explicitly.
fn cron_field_is_unrestricted(raw : String) -> Bool {
  let first = split_char(raw, ',')[0]
  let slash_parts = split_char(first, '/')
  slash_parts[0] == "*" &&
  (
    slash_parts.length() == 1 ||
    (slash_parts.length() == 2 && parse_uint_strict(slash_parts[1]) == Some(1))
  )
}

///|
fn build_cron_field_mask(
  field_name : String,
  values : ArrayView[Int32],
  min_val : Int32,
  max_val : Int32,
  normalize_sunday : Bool,
) -> (UInt64, Bool) raise CronParseError {
  let mut mask = 0UL
  if values.is_empty() {
    for v in min_val..<=max_val {
      mask = set_field_bit(mask, v, normalize_sunday)
    }
    return (mask, true)
  }
  for v in values {
    if v < min_val || v > max_val {
      raise OutOfRange(field_name, v, min_val, max_val)
    }
    mask = set_field_bit(mask, v, normalize_sunday)
  }
  (mask, false)
}

///|
/// Construct a `Cron` directly from explicit allowed field values (Effect `Cron.make` counterpart).
/// Empty `ArrayView`s leave that unit unrestricted (except `seconds`, which defaults to `[0]` and
/// produces a 5-field cron unless explicit `seconds` are provided). Raises `CronParseError::OutOfRange`
/// if any value falls outside its valid field bounds. Weekdays accept `0..=7` (`0` and `7` are Sunday).
pub fn Cron::make(
  seconds~ : ArrayView[Int32] = [][:],
  minutes~ : ArrayView[Int32] = [][:],
  hours~ : ArrayView[Int32] = [][:],
  days~ : ArrayView[Int32] = [][:],
  months~ : ArrayView[Int32] = [][:],
  weekdays~ : ArrayView[Int32] = [][:],
  day_and_weekday~ : Bool = false,
  tz_offset_minutes~ : Int32 = 0,
  tz? : @Data.TimeZone,
) -> Cron raise CronParseError {
  let (sec_mask, has_seconds) = if seconds.is_empty() {
    (1UL, false)
  } else {
    let (m, _) = build_cron_field_mask("second", seconds, 0, 59, false)
    (m, true)
  }
  let (min_mask, _) = build_cron_field_mask("minute", minutes, 0, 59, false)
  let (hour_mask, _) = build_cron_field_mask("hour", hours, 0, 23, false)
  let (day_mask, days_wildcard) = build_cron_field_mask(
    "day", days, 1, 31, false,
  )
  let (month_mask, _) = build_cron_field_mask("month", months, 1, 12, false)
  let (weekday_mask, weekdays_wildcard) = build_cron_field_mask(
    "weekday", weekdays, 0, 7, true,
  )
  let eff_and = day_and_weekday || days_wildcard || weekdays_wildcard
  let eff_tz_offset_minutes = match tz {
    Some(@Data.TimeZone::Offset(ms)) => (ms / 60_000L).to_int()
    _ => tz_offset_minutes
  }
  {
    seconds: sec_mask,
    minutes: min_mask,
    hours: hour_mask,
    days: day_mask,
    months: month_mask,
    weekdays: weekday_mask,
    has_seconds,
    day_and_weekday: eff_and,
    unrestricted: (if minutes.is_empty() { 1 << 1 } else { 0 }) |
    (if hours.is_empty() { 1 << 2 } else { 0 }) |
    (if days.is_empty() { 1 << 3 } else { 0 }) |
    (if months.is_empty() { 1 << 4 } else { 0 }) |
    (if weekdays.is_empty() { 1 << 5 } else { 0 }),
    tz_offset_minutes: eff_tz_offset_minutes,
    tz,
  }
}

///|
/// Parse a 5-field or 6-field cron expression, aborting if invalid (Effect `Cron.parseUnsafe`).
/// Prefer `Cron::parse` when handling untrusted input.
pub fn Cron::parse_unsafe(
  expr : String,
  tz_offset_minutes~ : Int32 = 0,
  tz? : @Data.TimeZone,
) -> Cron {
  Cron::parse(expr, tz_offset_minutes~, tz?) catch {
    err => abort("Cron::parse_unsafe failed for '\{expr}': \{err}")
  }
}

///|
/// Return `true` if `self` and `other` have identical cron field constraints and timezone.
pub fn Cron::equals(self : Cron, other : Cron) -> Bool {
  self == other
}

///|
/// Return `true` if this `Cron` was parsed from a 6-field expression with explicit seconds.
pub fn Cron::has_seconds(self : Cron) -> Bool {
  self.has_seconds
}

///|
/// Return this `Cron`'s fixed timezone offset in minutes relative to UTC (`0` for UTC).
pub fn Cron::tz_offset_minutes(self : Cron) -> Int32 {
  self.tz_offset_minutes
}

///|
/// Return the optional `@Data.TimeZone` attached to this `Cron`, if any.
pub fn Cron::time_zone(self : Cron) -> @Data.TimeZone? {
  self.tz
}

///|
/// Format one field like Effect's `Cron.format`: `*` when unrestricted (Effect's empty
/// set; an explicit full list such as `sun-sat` is written out), otherwise
/// the ascending values with every run of three or more equally spaced values
/// written as `start-end` (step 1) or `start-end/step`.
fn format_cron_field(
  mask : UInt64,
  min_val : Int32,
  max_val : Int32,
  allow_wildcard : Bool,
) -> String {
  let vals : Array[Int32] = []
  for v in min_val..<=max_val {
    if has_bit(mask, v) {
      vals.push(v)
    }
  }
  if allow_wildcard && vals.length() == max_val - min_val + 1 {
    return "*"
  }
  let parts : Array[String] = []
  let mut i = 0
  while i < vals.length() {
    let start = vals[i]
    if i + 2 < vals.length() && vals[i + 2] - vals[i + 1] == vals[i + 1] - start {
      let step = vals[i + 1] - start
      let mut end = i + 2
      while end + 1 < vals.length() && vals[end + 1] - vals[end] == step {
        end = end + 1
      }
      parts.push(
        if step == 1 {
          "\{start}-\{vals[end]}"
        } else {
          "\{start}-\{vals[end]}/\{step}"
        },
      )
      i = end + 1
    } else {
      parts.push(start.to_string())
      i = i + 1
    }
  }
  parts.join(",")
}

///|
/// Format this `Cron` as a cron expression exactly like Effect's `Cron.format`: the seconds
/// field is omitted when it is just `0` unless `include_seconds=true`, and each field is `*`
/// or its values with runs of three or more equally spaced values compressed to
/// `start-end[/step]`. Parsing the result yields the same schedule.
pub fn Cron::format(self : Cron, include_seconds~ : Bool = false) -> String {
  let free = i => (self.unrestricted & (1 << i)) != 0
  let min_str = format_cron_field(self.minutes, 0, 59, free(1))
  let hour_str = format_cron_field(self.hours, 0, 23, free(2))
  let day_str = format_cron_field(self.days, 1, 31, free(3))
  let month_str = format_cron_field(self.months, 1, 12, free(4))
  let dow_str = format_cron_field(self.weekdays, 0, 6, free(5))
  if include_seconds || self.seconds != 1UL {
    let sec_str = format_cron_field(self.seconds, 0, 59, free(0))
    "\{sec_str} \{min_str} \{hour_str} \{day_str} \{month_str} \{dow_str}"
  } else {
    "\{min_str} \{hour_str} \{day_str} \{month_str} \{dow_str}"
  }
}

///|
fn floor_div_i64(a : Int64, b : Int64) -> Int64 {
  let q = a / b
  let r = a % b
  if r < 0L {
    q - 1L
  } else {
    q
  }
}

///|
fn floor_mod_i64(a : Int64, b : Int64) -> Int64 {
  let r = a % b
  if r < 0L {
    r + b
  } else {
    r
  }
}

///|
fn is_leap_year(year : Int32) -> Bool {
  (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

///|
fn days_in_month(year : Int32, month : Int32) -> Int32 {
  match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if is_leap_year(year) { 29 } else { 28 }
    _ => 30
  }
}

///|
fn days_from_civil(year : Int32, month : Int32, day : Int32) -> Int64 {
  let y = if month <= 2 { year - 1 } else { year }
  let era = if y >= 0 { y / 400 } else { (y - 399) / 400 }
  let yoe = y - era * 400
  let doy = (153 * (if month > 2 { month - 3 } else { month + 9 }) + 2) / 5 +
    day -
    1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  era.to_int64() * 146097L + doe.to_int64() - 719468L
}

///|
fn civil_from_days(z : Int64) -> (Int32, Int32, Int32) {
  let z1 = z + 719468L
  let era = if z1 >= 0L { z1 / 146097L } else { (z1 - 146096L) / 146097L }
  let doe = (z1 - era * 146097L).to_int()
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y = yoe + era.to_int() * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let m = if mp < 10 { mp + 3 } else { mp - 9 }
  let year = if m <= 2 { y + 1 } else { y }
  (year, m, d)
}

///|
fn weekday_from_days(z : Int64) -> Int32 {
  let w = ((z + 4L) % 7L).to_int()
  if w < 0 {
    w + 7
  } else {
    w
  }
}

///|
fn has_bit(mask : UInt64, bit : Int32) -> Bool {
  ((mask >> bit) & 1UL) != 0UL
}

///|
fn first_bit(mask : UInt64, min_val : Int32, max_val : Int32) -> Int32 {
  for v in min_val..<=max_val {
    if has_bit(mask, v) {
      return v
    }
  }
  min_val
}

///|
fn next_bit_at_or_after(mask : UInt64, from : Int32, max_val : Int32) -> Int32? {
  if from > max_val {
    return None
  }
  for v in from..<=max_val {
    if has_bit(mask, v) {
      return Some(v)
    }
  }
  None
}

///|
fn last_bit(mask : UInt64, min_val : Int32, max_val : Int32) -> Int32 {
  let mut v = max_val
  while v >= min_val {
    if has_bit(mask, v) {
      return v
    }
    v = v - 1
  }
  max_val
}

///|
fn prev_bit_at_or_before(
  mask : UInt64,
  from : Int32,
  min_val : Int32,
) -> Int32? {
  if from < min_val {
    return None
  }
  let mut v = from
  while v >= min_val {
    if has_bit(mask, v) {
      return Some(v)
    }
    v = v - 1
  }
  None
}

///|
fn Cron::matches_day(self : Cron, day : Int32, weekday : Int32) -> Bool {
  let day_ok = has_bit(self.days, day)
  let weekday_ok = has_bit(self.weekdays, weekday)
  if self.day_and_weekday {
    day_ok && weekday_ok
  } else {
    day_ok || weekday_ok
  }
}

///|
fn Cron::matches_local_minutes(self : Cron, local_minutes : Int64) -> Bool {
  let days = floor_div_i64(local_minutes, 1440L)
  let min_of_day = floor_mod_i64(local_minutes, 1440L).to_int()
  let hour = min_of_day / 60
  let minute = min_of_day % 60
  if !has_bit(self.minutes, minute) || !has_bit(self.hours, hour) {
    return false
  }
  let (_, month, day) = civil_from_days(days)
  if !has_bit(self.months, month) {
    return false
  }
  let weekday = weekday_from_days(days)
  self.matches_day(day, weekday)
}

///|

///|
fn Cron::offset_ms_at(self : Cron, epoch_ms : Int64) -> Int64 {
  match self.tz {
    Some(zone) => zone.offset_at(epoch_ms)
    None => self.tz_offset_minutes.to_int64() * 60_000L
  }
}

///|
fn Cron::dynamic_zone(self : Cron) -> @Data.TimeZone? {
  match self.tz {
    Some(@Data.TimeZone::Named(id~, ..) as zone) if id != "UTC" => Some(zone)
    _ => None
  }
}

///|
priv enum WallResolution {
  Unique(Int64)
  Fold(Int64, Int64, Int64, Int64)
  /// A wall time inside a spring-forward gap, carrying the instant the
  /// pre-transition offset maps it to (just after the gap).
  Gap(Int64)
}

///|
fn resolve_wall_ms(zone : @Data.TimeZone, wall_ms : Int64) -> WallResolution {
  let day_ms = 86_400_000L
  let before = zone.offset_at(wall_ms - day_ms)
  let after = zone.offset_at(wall_ms + day_ms)
  if before == after {
    return Unique(wall_ms - before)
  }
  let with_before = wall_ms - before
  let with_after = wall_ms - after
  let before_valid = zone.offset_at(with_before) == before
  let after_valid = zone.offset_at(with_after) == after
  if before_valid && after_valid {
    if with_before <= with_after {
      Fold(with_before, with_after, before, after)
    } else {
      Fold(with_after, with_before, after, before)
    }
  } else if before_valid {
    Unique(with_before)
  } else if after_valid {
    Unique(with_after)
  } else if with_after <= with_before {
    Gap(with_before)
  } else {
    Gap(with_after)
  }
}

///|
fn find_transition_sec(
  zone : @Data.TimeZone,
  lo_utc_ms : Int64,
  hi_utc_ms : Int64,
  before_offset : Int64,
) -> Int64 {
  let mut lo = floor_div_i64(lo_utc_ms, 1000L)
  let mut hi = floor_div_i64(hi_utc_ms + 999L, 1000L)
  while lo < hi {
    let mid = lo + (hi - lo) / 2L
    if zone.offset_at(mid * 1000L) == before_offset {
      lo = mid + 1L
    } else {
      hi = mid
    }
  }
  lo
}

///|
fn wall_sec_to_parts(
  wall_sec : Int64,
) -> (Int32, Int32, Int32, Int32, Int32, Int32) {
  let days = floor_div_i64(wall_sec, 86400L)
  let sec_of_day = floor_mod_i64(wall_sec, 86400L).to_int()
  let (y, m, d) = civil_from_days(days)
  (y, m, d, sec_of_day / 3600, sec_of_day % 3600 / 60, sec_of_day % 60)
}

///|
/// Return `true` when the given UTC epoch minute (`epoch_ms / 60_000`), shifted by
/// this `Cron`'s timezone or offset, matches this cron expression's minute, hour,
/// day-of-month, month, and weekday fields.
pub fn Cron::matches_utc_minutes(self : Cron, epoch_minutes : Int64) -> Bool {
  let epoch_ms = epoch_minutes * 60_000L
  let local_minutes = floor_div_i64(
    epoch_ms + self.offset_ms_at(epoch_ms),
    60_000L,
  )
  self.matches_local_minutes(local_minutes)
}

///|
/// Return `true` when the given UTC epoch millisecond timestamp, shifted by
/// this `Cron`'s timezone or offset, matches all fields (including seconds) of this cron expression.
#alias(match_)
#alias(match_epoch_ms)
pub fn Cron::matches_utc_ms(self : Cron, epoch_ms : Int64) -> Bool {
  let local_ms = epoch_ms + self.offset_ms_at(epoch_ms)
  let total_secs = floor_div_i64(local_ms, 1000L)
  let second = floor_mod_i64(total_secs, 60L).to_int()
  if !has_bit(self.seconds, second) {
    return false
  }
  let local_minutes = floor_div_i64(total_secs, 60L)
  self.matches_local_minutes(local_minutes)
}

///|
/// Return `true` when the given UTC civil date/time components match this cron expression
/// (shifted by this `Cron`'s timezone or offset). Returns `false` for invalid calendar dates.
pub fn Cron::match_date(
  self : Cron,
  year~ : Int32,
  month~ : Int32,
  day~ : Int32,
  hour~ : Int32 = 0,
  minute~ : Int32 = 0,
  second~ : Int32 = 0,
) -> Bool {
  if month < 1 ||
    month > 12 ||
    day < 1 ||
    day > days_in_month(year, month) ||
    hour < 0 ||
    hour > 23 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 59 {
    return false
  }
  let secs = days_from_civil(year, month, day) * 86400L +
    (hour * 3600 + minute * 60 + second).to_int64()
  self.matches_utc_ms(secs * 1000L)
}

///|
/// Compute the next strictly-future matching UTC epoch millisecond timestamp after
/// `from_ms`, or `None` if no valid date matches within 100 years (e.g., February 31).
/// Honors `@Data.TimeZone` DST transitions like Effect: a wall time inside a
/// spring-forward gap fires shifted forward by the gap (`02:30` fires at `03:30`),
/// and ambiguous fall-back wall times fire once (on their first occurrence).
#alias(next)
pub fn Cron::next_ms(self : Cron, from_ms : Int64) -> Int64? {
  let start_offset_ms = self.offset_ms_at(from_ms)
  let local_from_ms = from_ms + start_offset_ms
  let start_sec = floor_div_i64(local_from_ms, 1000L) + 1L
  let (y0, m0, d0, h0, min0, s0) = wall_sec_to_parts(start_sec)
  let mut year = y0
  let mut month = m0
  let mut day = d0
  let mut hour = h0
  let mut minute = min0
  let mut second = s0

  let first_month = first_bit(self.months, 1, 12)
  let first_hour = first_bit(self.hours, 0, 23)
  let first_minute = first_bit(self.minutes, 0, 59)
  let first_second = first_bit(self.seconds, 0, 59)
  let max_year = year + 100

  while year <= max_year {
    match next_bit_at_or_after(self.months, month, 12) {
      None => {
        year = year + 1
        month = first_month
        day = 1
        hour = first_hour
        minute = first_minute
        second = first_second
        continue
      }
      Some(next_m) =>
        if next_m > month {
          month = next_m
          day = 1
          hour = first_hour
          minute = first_minute
          second = first_second
          continue
        }
    }

    let dim = days_in_month(year, month)
    if day > dim {
      month = month + 1
      if month > 12 {
        month = 1
        year = year + 1
      }
      day = 1
      hour = first_hour
      minute = first_minute
      second = first_second
      continue
    }

    let wd = weekday_from_days(days_from_civil(year, month, day))
    if !self.matches_day(day, wd) {
      day = day + 1
      hour = first_hour
      minute = first_minute
      second = first_second
      continue
    }

    match next_bit_at_or_after(self.hours, hour, 23) {
      None => {
        day = day + 1
        hour = first_hour
        minute = first_minute
        second = first_second
        continue
      }
      Some(next_h) =>
        if next_h > hour {
          hour = next_h
          minute = first_minute
          second = first_second
          continue
        }
    }

    match next_bit_at_or_after(self.minutes, minute, 59) {
      None => {
        hour = hour + 1
        minute = first_minute
        second = first_second
        if hour > 23 {
          hour = first_hour
          day = day + 1
        }
        continue
      }
      Some(next_min) =>
        if next_min > minute {
          minute = next_min
          second = first_second
          continue
        }
    }

    match next_bit_at_or_after(self.seconds, second, 59) {
      None => {
        minute = minute + 1
        second = first_second
        if minute > 59 {
          minute = first_minute
          hour = hour + 1
          if hour > 23 {
            hour = first_hour
            day = day + 1
          }
        }
        continue
      }
      Some(next_s) =>
        if next_s > second {
          second = next_s
          continue
        }
    }

    let target_sec = days_from_civil(year, month, day) * 86400L +
      (hour * 3600 + minute * 60 + second).to_int64()
    match self.dynamic_zone() {
      None => return Some(target_sec * 1000L - start_offset_ms)
      Some(zone) =>
        match resolve_wall_ms(zone, target_sec * 1000L) {
          Unique(utc_ms) =>
            if utc_ms > from_ms {
              return Some(utc_ms)
            } else {
              let (ny, nm, nd, nh, nmin, ns) = wall_sec_to_parts(
                target_sec + 1L,
              )
              year = ny
              month = nm
              day = nd
              hour = nh
              minute = nmin
              second = ns
              continue
            }
          Fold(earlier_utc, later_utc, before_off, _after_off) =>
            if earlier_utc > from_ms {
              return Some(earlier_utc)
            } else {
              let t_sec = find_transition_sec(
                zone, earlier_utc, later_utc, before_off,
              )
              let post_fold_wall_sec = t_sec + floor_div_i64(before_off, 1000L)
              let next_sec = if post_fold_wall_sec > target_sec {
                post_fold_wall_sec
              } else {
                target_sec + 1L
              }
              let (ny, nm, nd, nh, nmin, ns) = wall_sec_to_parts(next_sec)
              year = ny
              month = nm
              day = nd
              hour = nh
              minute = nmin
              second = ns
              continue
            }
          // A wall time inside a spring-forward gap fires at the instant the
          // pre-transition offset maps it to, i.e. shifted forward by the gap
          // (Effect `Cron.next` parity: "02:30" fires at 03:30 on that day).
          Gap(hi_utc) => {
            if hi_utc > from_ms {
              return Some(hi_utc)
            }
            let (ny, nm, nd, nh, nmin, ns) = wall_sec_to_parts(target_sec + 1L)
            year = ny
            month = nm
            day = nd
            hour = nh
            minute = nmin
            second = ns
            continue
          }
        }
    }
  }
  None
}

///|
/// Compute the most recent matching UTC epoch millisecond timestamp strictly before
/// `from_ms`, or `None` if no valid date matches within 100 years (e.g., February 31).
/// Honors `@Data.TimeZone` DST transitions like `Cron::next_ms`: gap wall times
/// resolve to the instant after the gap, and ambiguous fall-back wall times select
/// their first occurrence.
#alias(prev)
pub fn Cron::prev_ms(self : Cron, from_ms : Int64) -> Int64? {
  let start_offset_ms = self.offset_ms_at(from_ms)
  let local_from_ms = from_ms + start_offset_ms
  let mut start_sec = floor_div_i64(local_from_ms - 1L, 1000L)
  if self.dynamic_zone() is Some(zone) {
    if resolve_wall_ms(zone, local_from_ms)
      is Fold(earlier_utc, later_utc, before_off, _after_off) &&
      from_ms >= later_utc {
      let t_sec = find_transition_sec(zone, earlier_utc, later_utc, before_off)
      let first_fold_end_wall_sec = t_sec -
        1L +
        floor_div_i64(before_off, 1000L)
      if first_fold_end_wall_sec > start_sec {
        start_sec = first_fold_end_wall_sec
      }
    }
  }
  let (y0, m0, d0, h0, min0, s0) = wall_sec_to_parts(start_sec)
  let mut year = y0
  let mut month = m0
  let mut day = d0
  let mut hour = h0
  let mut minute = min0
  let mut second = s0

  let last_month = last_bit(self.months, 1, 12)
  let last_hour = last_bit(self.hours, 0, 23)
  let last_minute = last_bit(self.minutes, 0, 59)
  let last_second = last_bit(self.seconds, 0, 59)
  let min_year = year - 100

  while year >= min_year {
    match prev_bit_at_or_before(self.months, month, 1) {
      None => {
        year = year - 1
        month = last_month
        day = days_in_month(year, month)
        hour = last_hour
        minute = last_minute
        second = last_second
        continue
      }
      Some(prev_m) =>
        if prev_m < month {
          month = prev_m
          day = days_in_month(year, month)
          hour = last_hour
          minute = last_minute
          second = last_second
          continue
        }
    }

    let dim = days_in_month(year, month)
    if day < 1 {
      month = month - 1
      if month < 1 {
        month = 12
        year = year - 1
      }
      day = days_in_month(year, month)
      hour = last_hour
      minute = last_minute
      second = last_second
      continue
    }
    if day > dim {
      day = dim
      hour = last_hour
      minute = last_minute
      second = last_second
      continue
    }

    let wd = weekday_from_days(days_from_civil(year, month, day))
    if !self.matches_day(day, wd) {
      day = day - 1
      hour = last_hour
      minute = last_minute
      second = last_second
      continue
    }

    match prev_bit_at_or_before(self.hours, hour, 0) {
      None => {
        day = day - 1
        hour = last_hour
        minute = last_minute
        second = last_second
        continue
      }
      Some(prev_h) =>
        if prev_h < hour {
          hour = prev_h
          minute = last_minute
          second = last_second
          continue
        }
    }

    match prev_bit_at_or_before(self.minutes, minute, 0) {
      None => {
        hour = hour - 1
        minute = last_minute
        second = last_second
        if hour < 0 {
          hour = last_hour
          day = day - 1
        }
        continue
      }
      Some(prev_min) =>
        if prev_min < minute {
          minute = prev_min
          second = last_second
          continue
        }
    }

    match prev_bit_at_or_before(self.seconds, second, 0) {
      None => {
        minute = minute - 1
        second = last_second
        if minute < 0 {
          minute = last_minute
          hour = hour - 1
          if hour < 0 {
            hour = last_hour
            day = day - 1
          }
        }
        continue
      }
      Some(prev_s) =>
        if prev_s < second {
          second = prev_s
          continue
        }
    }

    let target_sec = days_from_civil(year, month, day) * 86400L +
      (hour * 3600 + minute * 60 + second).to_int64()
    match self.dynamic_zone() {
      None => return Some(target_sec * 1000L - start_offset_ms)
      Some(zone) =>
        match resolve_wall_ms(zone, target_sec * 1000L) {
          Unique(utc_ms) =>
            if utc_ms < from_ms {
              return Some(utc_ms)
            } else {
              let (ny, nm, nd, nh, nmin, ns) = wall_sec_to_parts(
                target_sec - 1L,
              )
              year = ny
              month = nm
              day = nd
              hour = nh
              minute = nmin
              second = ns
              continue
            }
          Fold(earlier_utc, _later_utc, _before_off, _after_off) =>
            if earlier_utc < from_ms {
              return Some(earlier_utc)
            } else {
              let (ny, nm, nd, nh, nmin, ns) = wall_sec_to_parts(
                target_sec - 1L,
              )
              year = ny
              month = nm
              day = nd
              hour = nh
              minute = nmin
              second = ns
              continue
            }
          // Gap wall times resolve to the instant after the gap, as in `next_ms`.
          Gap(hi_utc) => {
            if hi_utc < from_ms {
              return Some(hi_utc)
            }
            let (ny, nm, nd, nh, nmin, ns) = wall_sec_to_parts(target_sec - 1L)
            year = ny
            month = nm
            day = nd
            hour = nh
            minute = nmin
            second = ns
            continue
          }
        }
    }
  }
  None
}

///|
/// Return up to `count` upcoming matching UTC epoch millisecond timestamps strictly after `from_ms`.
pub fn Cron::sequence(
  self : Cron,
  from_ms : Int64,
  count : Int32,
) -> Array[Int64] {
  let out : Array[Int64] = []
  if count <= 0 {
    return out
  }
  let mut cursor = from_ms
  for _ in 0..<count {
    match self.next_ms(cursor) {
      Some(next) => {
        out.push(next)
        cursor = next
      }
      None => break
    }
  }
  out
}

///|
/// Compute the delay in milliseconds from `now_ms` (UTC epoch milliseconds) to
/// the next strictly-future matching instant, or `None` if no valid date matches
/// within 100 years (e.g., February 31).
pub fn Cron::next_delay_ms(self : Cron, now_ms : Int64) -> Int64? {
  match self.next_ms(now_ms) {
    Some(target_ms) => Some(target_ms - now_ms)
    None => None
  }
}

///|
/// Construct a `StepSchedule[Int64, In]` that recurs on every instant matched
/// by `cron`, outputting each computed delay in milliseconds. Stops if the cron
/// expression has no future matching instant.
#alias(from_cron)
pub fn[In] StepSchedule::cron(cron : Cron) -> StepSchedule[Int64, In] {
  StepSchedule::from_step(() => {
    (now_ms, _input) => {
      match cron.next_delay_ms(now_ms) {
        Some(delay) => Continue(delay, delay)
        None => Done(0L)
      }
    }
  })
}

///|
/// Parse a 5-field or 6-field cron expression (with optional `tz_offset_minutes` or `tz`)
/// and wrap it as a `StepSchedule[Int64, In]`.
pub fn[In] StepSchedule::cron_expr(
  expr : String,
  tz_offset_minutes~ : Int32 = 0,
  tz? : @Data.TimeZone,
) -> StepSchedule[Int64, In] raise CronParseError {
  StepSchedule::cron(Cron::parse(expr, tz_offset_minutes~, tz?))
}
