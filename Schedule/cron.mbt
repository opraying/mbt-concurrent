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
  priv tz_offset_minutes : Int32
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
  {
    seconds,
    minutes,
    hours,
    days,
    months,
    weekdays,
    has_seconds,
    day_and_weekday,
    tz_offset_minutes,
  }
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
  let total = max_val - min_val + 1
  if allow_wildcard && vals.length() == total {
    return "*"
  }
  if allow_wildcard && vals.length() >= 2 && vals[0] == min_val {
    let step = vals[1] - vals[0]
    if step > 1 {
      let mut expected = min_val
      let mut idx = 0
      let mut uniform = true
      while expected <= max_val {
        if idx >= vals.length() || vals[idx] != expected {
          uniform = false
          break
        }
        idx = idx + 1
        expected = expected + step
      }
      if uniform && idx == vals.length() {
        return "*/\{step}"
      }
    }
  }
  let buf = StringBuilder()
  let mut i = 0
  let mut first = true
  while i < vals.length() {
    let start = vals[i]
    let mut end = start
    while i + 1 < vals.length() && vals[i + 1] == end + 1 {
      i = i + 1
      end = vals[i]
    }
    if !first {
      buf.write_char(',')
    }
    first = false
    if end > start {
      buf.write_string("\{start}-\{end}")
    } else {
      buf.write_string("\{start}")
    }
    i = i + 1
  }
  buf.to_string()
}

///|
/// Format this `Cron` into a canonical normalized 5-field or 6-field cron expression
/// that round-trips identically through `Cron::parse`.
pub fn Cron::format(self : Cron) -> String {
  let min_str = format_cron_field(self.minutes, 0, 59, true)
  let hour_str = format_cron_field(self.hours, 0, 23, true)
  let day_str = format_cron_field(self.days, 1, 31, self.day_and_weekday)
  let month_str = format_cron_field(self.months, 1, 12, true)
  let dow_str = format_cron_field(self.weekdays, 0, 6, self.day_and_weekday)
  if self.has_seconds {
    let sec_str = format_cron_field(self.seconds, 0, 59, true)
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
/// Return `true` when the given UTC epoch minute (`epoch_ms / 60_000`), shifted by
/// `self.tz_offset_minutes()`, matches this cron expression's minute, hour,
/// day-of-month, month, and weekday fields.
pub fn Cron::matches_utc_minutes(self : Cron, epoch_minutes : Int64) -> Bool {
  self.matches_local_minutes(epoch_minutes + self.tz_offset_minutes.to_int64())
}

///|
/// Return `true` when the given UTC epoch millisecond timestamp, shifted by
/// `self.tz_offset_minutes()`, matches all fields (including seconds) of this cron expression.
pub fn Cron::matches_utc_ms(self : Cron, epoch_ms : Int64) -> Bool {
  let local_ms = epoch_ms + self.tz_offset_minutes.to_int64() * 60_000L
  let total_secs = floor_div_i64(local_ms, 1000L)
  let second = floor_mod_i64(total_secs, 60L).to_int()
  if !has_bit(self.seconds, second) {
    return false
  }
  let local_minutes = floor_div_i64(total_secs, 60L)
  self.matches_local_minutes(local_minutes)
}

///|
/// Compute the next strictly-future matching UTC epoch millisecond timestamp after
/// `from_ms`, or `None` if no valid date matches within 100 years (e.g., February 31).
pub fn Cron::next_ms(self : Cron, from_ms : Int64) -> Int64? {
  let offset_ms = self.tz_offset_minutes.to_int64() * 60_000L
  let local_from_ms = from_ms + offset_ms
  let start_sec = floor_div_i64(local_from_ms, 1000L) + 1L
  let start_days = floor_div_i64(start_sec, 86400L)
  let sec_of_day = floor_mod_i64(start_sec, 86400L).to_int()
  let (y0, m0, d0) = civil_from_days(start_days)
  let mut year = y0
  let mut month = m0
  let mut day = d0
  let mut hour = sec_of_day / 3600
  let mut minute = sec_of_day % 3600 / 60
  let mut second = sec_of_day % 60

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
    let target_ms = target_sec * 1000L - offset_ms
    return Some(target_ms)
  }
  None
}

///|
/// Compute the most recent matching UTC epoch millisecond timestamp strictly before
/// `from_ms`, or `None` if no valid date matches within 100 years (e.g., February 31).
pub fn Cron::prev_ms(self : Cron, from_ms : Int64) -> Int64? {
  let offset_ms = self.tz_offset_minutes.to_int64() * 60_000L
  let local_from_ms = from_ms + offset_ms
  let start_sec = floor_div_i64(local_from_ms - 1L, 1000L)
  let start_days = floor_div_i64(start_sec, 86400L)
  let sec_of_day = floor_mod_i64(start_sec, 86400L).to_int()
  let (y0, m0, d0) = civil_from_days(start_days)
  let mut year = y0
  let mut month = m0
  let mut day = d0
  let mut hour = sec_of_day / 3600
  let mut minute = sec_of_day % 3600 / 60
  let mut second = sec_of_day % 60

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
    let target_ms = target_sec * 1000L - offset_ms
    return Some(target_ms)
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
/// Parse a 5-field or 6-field cron expression (with optional `tz_offset_minutes`)
/// and wrap it as a `StepSchedule[Int64, In]`.
pub fn[In] StepSchedule::cron_expr(
  expr : String,
  tz_offset_minutes~ : Int32 = 0,
) -> StepSchedule[Int64, In] raise CronParseError {
  StepSchedule::cron(Cron::parse(expr, tz_offset_minutes~))
}
