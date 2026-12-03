/// - **Overlay**: builder-values — Effect-v4 `DateTime` (`Utc` / `Zoned` instants on proleptic-Gregorian `Int64` epoch milliseconds) with parsing, parts, calendar arithmetic, rounding and ISO / pattern formatting.

///|
/// Largest absolute epoch milliseconds (the ECMAScript `Date` range, ±100,000,000 days).
let date_time_max_millis : Int64 = 8_640_000_000_000_000L

///|
let date_time_ms_per_day : Int64 = 86_400_000L

///|
let date_time_ms_per_hour : Int64 = 3_600_000L

///|
let date_time_ms_per_minute : Int64 = 60_000L

///|
let date_time_month_names : FixedArray[String] = [
  "January", "February", "March", "April", "May", "June", "July", "August", "September",
  "October", "November", "December",
]

///|
let date_time_week_day_names : FixedArray[String] = [
  "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday",
]

///|
fn date_time_floor_div(a : Int64, b : Int64) -> Int64 {
  let q = a / b
  if a % b != 0L && (a < 0L) != (b < 0L) {
    q - 1L
  } else {
    q
  }
}

///|
fn date_time_floor_mod(a : Int64, b : Int64) -> Int64 {
  a - date_time_floor_div(a, b) * b
}

///|
fn date_time_clamp(value : Int64, lo : Int64, hi : Int64) -> Int64 {
  if value < lo {
    lo
  } else if value > hi {
    hi
  } else {
    value
  }
}

///|
fn date_time_clamp_millis(ms : Int64) -> Int64 {
  date_time_clamp(ms, -date_time_max_millis, date_time_max_millis)
}

///|
/// Saturating `a + b` (never wraps).
fn date_time_sat_add(a : Int64, b : Int64) -> Int64 {
  let max = 9223372036854775807L
  let min = -9223372036854775807L - 1L
  if b > 0L && a > max - b {
    max
  } else if b < 0L && a < min - b {
    min
  } else {
    a + b
  }
}

///|
/// Saturating `value * unit` for a positive `unit`, bounded to `±4 * max_millis`.
fn date_time_sat_mul(value : Int64, unit : Int64) -> Int64 {
  let bound = 4L * date_time_max_millis
  let limit = bound / unit
  if value > limit {
    bound
  } else if value < -limit {
    -bound
  } else {
    value * unit
  }
}

///|
/// Days since 1970-01-01 of the proleptic Gregorian date `y-m-d` (`m` in `1..=12`, `d` unbounded).
fn date_time_days_from_civil(y : Int64, m : Int64, d : Int64) -> Int64 {
  let y = if m <= 2L { y - 1L } else { y }
  let era = date_time_floor_div(y, 400L)
  let yoe = y - era * 400L
  let mp = if m > 2L { m - 3L } else { m + 9L }
  let doy = (153L * mp + 2L) / 5L + d - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
/// Proleptic Gregorian `(year, month, day)` of a day count since 1970-01-01.
fn date_time_civil_from_days(days : Int64) -> (Int64, Int64, Int64) {
  let z = days + 719468L
  let era = date_time_floor_div(z, 146097L)
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = doy - (153L * mp + 2L) / 5L + 1L
  let m = if mp < 10L { mp + 3L } else { mp - 9L }
  (if m <= 2L { y + 1L } else { y }, m, d)
}

///|
/// ECMAScript `MakeDay`: day count for `year`, zero-based `month0` (any integer, overflow carries into the year) and `day`.
fn date_time_make_day(year : Int64, month0 : Int64, day : Int64) -> Int64 {
  let y = year + date_time_floor_div(month0, 12L)
  let m = date_time_floor_mod(month0, 12L) + 1L
  date_time_days_from_civil(y, m, 1L) + day - 1L
}

///|
fn date_time_is_leap(year : Int64) -> Bool {
  date_time_floor_mod(year, 4L) == 0L &&
  (
    date_time_floor_mod(year, 100L) != 0L ||
    date_time_floor_mod(year, 400L) == 0L
  )
}

///|
fn date_time_days_in_month(year : Int64, month : Int64) -> Int64 {
  match month {
    2L => if date_time_is_leap(year) { 29L } else { 28L }
    4L | 6L | 9L | 11L => 30L
    _ => 31L
  }
}

///|
/// How a wall-clock time that does not map to exactly one instant is resolved
/// (Effect `Disambiguation`): in a gap (clocks jump forward) `Compatible` and
/// `Later` pick the later instant, `Earlier` the earlier one; in an overlap
/// (clocks fall back) `Compatible` and `Earlier` pick the first occurrence,
/// `Later` the second; `Reject` fails with a `DateTimeError`.
#derive(Eq, @debug.Debug)
pub(all) enum DateTimeDisambiguation {
  Compatible
  Earlier
  Later
  Reject
}

///|
/// Rounding / arithmetic unit used by `start_of`, `end_of` and `nearest`.
#derive(Eq, @debug.Debug)
pub(all) enum DateTimeUnit {
  Millisecond
  Second
  Minute
  Hour
  Day
  Week
  Month
  Year
}

///|
/// Selector for `DateTime::get_part` / `DateTime::get_part_utc`.
#derive(Eq, @debug.Debug)
pub(all) enum DateTimePart {
  Millisecond
  Second
  Minute
  Hour
  Day
  WeekDay
  Month
  Year
}

///|
/// Calendar fields of a `DateTime` (Effect `PartsWithWeekday`): `month` is
/// `1..=12`, `week_day` is `0` (Sunday) to `6` (Saturday).
#derive(Eq, @debug.Debug)
pub(all) struct DateTimeParts {
  year : Int32
  month : Int32
  day : Int32
  hour : Int32
  minute : Int32
  second : Int32
  millisecond : Int32
  week_day : Int32
}

///|
pub impl Show for DateTimeParts with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Failures of `DateTime` construction and wall-clock resolution.
pub(all) suberror DateTimeError {
  /// The input string is not a supported ISO-8601 date-time.
  InvalidInput(String)
  /// The zone id / offset string is unknown or malformed.
  InvalidTimeZone(String)
  /// `Reject` disambiguation: the wall-clock time falls in a gap.
  GapTime(String)
  /// `Reject` disambiguation: the wall-clock time occurs twice.
  AmbiguousTime(String)
}

///|
pub impl Show for DateTimeError with fn output(self, logger) {
  match self {
    InvalidInput(msg) => logger.write_string("Invalid date: " + msg)
    InvalidTimeZone(msg) => logger.write_string("Invalid time zone: " + msg)
    GapTime(msg) => logger.write_string("Gap time: " + msg)
    AmbiguousTime(msg) => logger.write_string("Ambiguous time: " + msg)
  }
}

///|
pub extend DateTimeError with Show::{output, to_string}

///|
/// A point in time (Effect `DateTime`): `Utc` carries only the epoch
/// milliseconds, `Zoned` additionally carries the `TimeZone` used for
/// wall-clock ("adjusted") parts and formatting. Epoch milliseconds are kept in
/// the ECMAScript `Date` range `±8.64e15` (constructors and arithmetic saturate).
///
/// `Eq`, `Compare` and `Hash` follow Effect's `Equivalence` / `Order`: they look
/// at the instant only, so a `Zoned` value equals the `Utc` value of the same instant.
pub enum DateTime {
  Utc(epoch_millis~ : Int64)
  Zoned(epoch_millis~ : Int64, zone~ : TimeZone)
}

///|
pub impl Eq for DateTime with fn equal(self, other) {
  self.to_epoch_millis() == other.to_epoch_millis()
}

///|
pub impl Compare for DateTime with fn compare(self, other) {
  self.to_epoch_millis().compare(other.to_epoch_millis())
}

///|
pub impl Hash for DateTime with fn hash_combine(self, hasher) {
  hasher.combine_int64(self.to_epoch_millis())
}

///|
/// `DateTime.Utc(<iso>)` / `DateTime.Zoned(<iso with offset>[zone])`, like Effect's `toString`.
pub impl Show for DateTime with fn output(self, logger) {
  match self {
    Utc(..) => {
      logger.write_string("DateTime.Utc(")
      logger.write_string(self.format_iso())
    }
    Zoned(..) => {
      logger.write_string("DateTime.Zoned(")
      logger.write_string(self.format_iso_zoned())
    }
  }
  logger.write_string(")")
}

///|
pub extend DateTime with Show::{output, to_string}

///|
pub impl @debug.Debug for DateTime with fn to_repr(self) {
  @debug.Repr::literal(self.to_string())
}

///|
/// Serialises as the UTC ISO-8601 string, like Effect's `toJSON`.
pub impl @json.ToJson for DateTime with fn to_json(self) {
  @json.Json::string(self.format_iso())
}

///|
fn date_time_parts_of(ms : Int64) -> DateTimeParts {
  let days = date_time_floor_div(ms, date_time_ms_per_day)
  let rem = ms - days * date_time_ms_per_day
  let (y, m, d) = date_time_civil_from_days(days)
  {
    year: y.to_int(),
    month: m.to_int(),
    day: d.to_int(),
    hour: (rem / date_time_ms_per_hour).to_int(),
    minute: (rem % date_time_ms_per_hour / date_time_ms_per_minute).to_int(),
    second: (rem % date_time_ms_per_minute / 1000L).to_int(),
    millisecond: (rem % 1000L).to_int(),
    week_day: date_time_floor_mod(days + 4L, 7L).to_int(),
  }
}

///|
/// ECMAScript `setUTC*` semantics applied to a millisecond timestamp: the date
/// fields are replaced first, then the weekday, then each time field, with
/// out-of-range values carrying into the next larger unit.
fn date_time_apply_parts(
  ms : Int64,
  year : Int32?,
  month : Int32?,
  day : Int32?,
  week_day : Int32?,
  hour : Int32?,
  minute : Int32?,
  second : Int32?,
  millisecond : Int32?,
) -> Int64 {
  let mut t = ms
  if year is Some(_) || month is Some(_) || day is Some(_) {
    let p = date_time_parts_of(t)
    let time = date_time_floor_mod(t, date_time_ms_per_day)
    let y = date_time_clamp(
      year.unwrap_or(p.year).to_int64(),
      -400_000L,
      400_000L,
    )
    let m0 = date_time_clamp(
      month.unwrap_or(p.month).to_int64() - 1L,
      -5_000_000L,
      5_000_000L,
    )
    let d = date_time_clamp(
      day.unwrap_or(p.day).to_int64(),
      -200_000_000L,
      200_000_000L,
    )
    t = date_time_make_day(y, m0, d) * date_time_ms_per_day + time
  }
  if week_day is Some(wd) {
    let current = date_time_parts_of(t).week_day
    t = t + (wd - current).to_int64() * date_time_ms_per_day
  }
  if hour is Some(h) {
    t = t + (h - date_time_parts_of(t).hour).to_int64() * date_time_ms_per_hour
  }
  if minute is Some(m) {
    t = t +
      (m - date_time_parts_of(t).minute).to_int64() * date_time_ms_per_minute
  }
  if second is Some(s) {
    t = t + (s - date_time_parts_of(t).second).to_int64() * 1000L
  }
  if millisecond is Some(v) {
    t = t + (v - date_time_parts_of(t).millisecond).to_int64()
  }
  t
}

///|
fn date_time_pad(n : Int64, width : Int32) -> String {
  let digits = (if n < 0L { -n } else { n }).to_string()
  let sb = StringBuilder()
  if n < 0L {
    sb.write_char('-')
  }
  for _ in digits.length()..<width {
    sb.write_char('0')
  }
  sb.write_string(digits)
  sb.to_string()
}

///|
/// ECMAScript `toISOString` year: four digits, or a sign and six digits outside `0..=9999`.
fn date_time_iso_year(year : Int32) -> String {
  if year >= 0 && year <= 9999 {
    date_time_pad(year.to_int64(), 4)
  } else if year < 0 {
    "-" + date_time_pad(-year.to_int64(), 6)
  } else {
    "+" + date_time_pad(year.to_int64(), 6)
  }
}

///|
fn date_time_iso_date(ms : Int64) -> String {
  let p = date_time_parts_of(ms)
  date_time_iso_year(p.year) +
  "-" +
  date_time_pad(p.month.to_int64(), 2) +
  "-" +
  date_time_pad(p.day.to_int64(), 2)
}

///|
/// `YYYY-MM-DDTHH:mm:ss.sss` (no zone designator) of a millisecond timestamp.
fn date_time_iso_local(ms : Int64) -> String {
  let p = date_time_parts_of(ms)
  date_time_iso_date(ms) +
  "T" +
  date_time_pad(p.hour.to_int64(), 2) +
  ":" +
  date_time_pad(p.minute.to_int64(), 2) +
  ":" +
  date_time_pad(p.second.to_int64(), 2) +
  "." +
  date_time_pad(p.millisecond.to_int64(), 3)
}

///|
/// Reads exactly `count` ASCII digits at `pos`.
fn date_time_read_digits(
  chars : Array[Char],
  pos : Int32,
  count : Int32,
) -> Int64? {
  guard pos + count <= chars.length() else { return None }
  let mut value = 0L
  for i in 0..<count {
    guard time_zone_digit(chars[pos + i]) is Some(d) else { return None }
    value = value * 10L + d
  }
  Some(value)
}

///|
/// Parses the ECMAScript date-time string format (ISO-8601 subset) into epoch
/// milliseconds. Strings without a zone designator are read as UTC.
fn date_time_parse_iso(input : StringView) -> Int64? {
  let chars = time_zone_chars(input)
  let n = chars.length()
  let mut pos = 0
  guard n >= 4 else { return None }
  // year: YYYY or ±YYYYYY
  let year = if chars[0] == '+' || chars[0] == '-' {
    guard date_time_read_digits(chars, 1, 6) is Some(y) else { return None }
    pos = 7
    if chars[0] == '-' {
      guard y != 0L else { return None }
      -y
    } else {
      y
    }
  } else {
    guard date_time_read_digits(chars, 0, 4) is Some(y) else { return None }
    pos = 4
    y
  }
  let mut month = 1L
  let mut day = 1L
  if pos < n && chars[pos] == '-' {
    guard date_time_read_digits(chars, pos + 1, 2) is Some(m) else {
      return None
    }
    month = m
    pos = pos + 3
    if pos < n && chars[pos] == '-' {
      guard date_time_read_digits(chars, pos + 1, 2) is Some(d) else {
        return None
      }
      day = d
      pos = pos + 3
    }
  }
  guard month >= 1L && month <= 12L else { return None }
  guard day >= 1L && day <= date_time_days_in_month(year, month) else {
    return None
  }
  let days = date_time_days_from_civil(year, month, day)
  if pos == n {
    return date_time_checked_millis(days * date_time_ms_per_day)
  }
  guard chars[pos] == 'T' || chars[pos] == 't' || chars[pos] == ' ' else {
    return None
  }
  pos = pos + 1
  guard date_time_read_digits(chars, pos, 2) is Some(hour) else { return None }
  guard pos + 2 < n && chars[pos + 2] == ':' else { return None }
  guard date_time_read_digits(chars, pos + 3, 2) is Some(minute) else {
    return None
  }
  pos = pos + 5
  let mut second = 0L
  let mut millis = 0L
  if pos < n && chars[pos] == ':' {
    guard date_time_read_digits(chars, pos + 1, 2) is Some(s) else {
      return None
    }
    second = s
    pos = pos + 3
    if pos < n && (chars[pos] == '.' || chars[pos] == ',') {
      pos = pos + 1
      let mut count = 0
      while pos < n && time_zone_digit(chars[pos]) is Some(d) {
        if count < 3 {
          millis = millis * 10L + d
        }
        count = count + 1
        pos = pos + 1
      }
      guard count > 0 else { return None }
      while count < 3 {
        millis = millis * 10L
        count = count + 1
      }
    }
  }
  guard minute <= 59L && second <= 59L else { return None }
  guard hour <= 23L ||
    (hour == 24L && minute == 0L && second == 0L && millis == 0L) else {
    return None
  }
  let offset = if pos == n {
    0L
  } else if (chars[pos] == 'Z' || chars[pos] == 'z') && pos + 1 == n {
    0L
  } else if n - pos == 3 && (chars[pos] == '+' || chars[pos] == '-') {
    // ±HH
    guard date_time_read_digits(chars, pos + 1, 2) is Some(h) && h <= 23L else {
      return None
    }
    (if chars[pos] == '-' { -h } else { h }) * date_time_ms_per_hour
  } else {
    guard time_zone_parse_offset(chars, pos) is Some(o) else { return None }
    o
  }
  let wall = days * date_time_ms_per_day +
    hour * date_time_ms_per_hour +
    minute * date_time_ms_per_minute +
    second * 1000L +
    millis
  date_time_checked_millis(wall - offset)
}

///|
fn date_time_checked_millis(ms : Int64) -> Int64? {
  if ms < -date_time_max_millis || ms > date_time_max_millis {
    None
  } else {
    Some(ms)
  }
}

///|
priv enum InternalDisambiguation {
  Pub(DateTimeDisambiguation)
  EndOf
}

///|
fn date_time_clamp_before_gap(
  adjusted : Int64,
  lo : Int64,
  hi : Int64,
  zone : TimeZone,
) -> DateTime {
  let mut lo = lo
  let mut hi = hi
  while lo + 1L < hi {
    let mid = lo + (hi - lo) / 2L
    if mid + zone.offset_at(mid) <= adjusted {
      lo = mid
    } else {
      hi = mid
    }
  }
  DateTime::Zoned(epoch_millis=date_time_clamp_millis(lo), zone~)
}

///|
/// Resolves wall-clock ("adjusted") milliseconds in `zone` to an instant.
/// Raises only for `Reject`.
fn date_time_from_adjusted_internal(
  adjusted : Int64,
  zone : TimeZone,
  disambiguation : InternalDisambiguation,
) -> DateTime raise DateTimeError {
  let make = (ms : Int64) => {
    DateTime::Zoned(epoch_millis=date_time_clamp_millis(ms), zone~)
  }
  guard zone is Named(id~, ..) else {
    return make(adjusted - zone.offset_at(adjusted))
  }
  // Probe the offsets in force one day either side of the wall-clock time.
  let before = zone.offset_at(adjusted - date_time_ms_per_day)
  let after = zone.offset_at(adjusted + date_time_ms_per_day)
  if before == after {
    return make(adjusted - before)
  }
  let with_before = adjusted - before
  let with_after = adjusted - after
  let before_valid = zone.offset_at(with_before) == before
  let after_valid = zone.offset_at(with_after) == after
  let earlier = if with_before < with_after { with_before } else { with_after }
  let later = if with_before < with_after { with_after } else { with_before }
  if before_valid && after_valid {
    // Overlap: the wall-clock time occurs twice.
    match disambiguation {
      Pub(Compatible | Earlier) => make(earlier)
      Pub(Later) | EndOf => make(later)
      Pub(Reject) =>
        raise AmbiguousTime(
          date_time_iso_local(adjusted) + "Z occurs twice in time zone " + id,
        )
    }
  } else if before_valid {
    make(with_before)
  } else if after_valid {
    make(with_after)
  } else {
    // Gap: the wall-clock time does not exist.
    match disambiguation {
      Pub(Compatible | Later) => make(later)
      Pub(Earlier) => make(earlier)
      EndOf => date_time_clamp_before_gap(adjusted, earlier, later, zone)
      Pub(Reject) =>
        raise GapTime(
          date_time_iso_local(adjusted) + "Z does not exist in time zone " + id,
        )
    }
  }
}

///|
fn date_time_from_adjusted(
  adjusted : Int64,
  zone : TimeZone,
  disambiguation : DateTimeDisambiguation,
) -> DateTime raise DateTimeError {
  date_time_from_adjusted_internal(adjusted, zone, Pub(disambiguation))
}

///|
/// `date_time_from_adjusted_internal` for the disambiguations that cannot fail.
fn date_time_from_adjusted_total_internal(
  adjusted : Int64,
  zone : TimeZone,
  disambiguation : InternalDisambiguation,
) -> DateTime {
  date_time_from_adjusted_internal(adjusted, zone, disambiguation) catch {
    _ =>
      date_time_from_adjusted_internal(adjusted, zone, Pub(Compatible)) catch {
        _ =>
          DateTime::Zoned(epoch_millis=date_time_clamp_millis(adjusted), zone~)
      }
  }
}

///|
/// `date_time_from_adjusted` for the disambiguations that cannot fail.
fn date_time_from_adjusted_total(
  adjusted : Int64,
  zone : TimeZone,
  disambiguation : DateTimeDisambiguation,
) -> DateTime {
  date_time_from_adjusted_total_internal(adjusted, zone, Pub(disambiguation))
}

///|
fn date_time_mutate_internal(
  dt : DateTime,
  f : (Int64) -> Int64,
  disambiguation : InternalDisambiguation,
) -> DateTime {
  match dt {
    Utc(epoch_millis~) =>
      DateTime::Utc(epoch_millis=date_time_clamp_millis(f(epoch_millis)))
    Zoned(zone~, ..) =>
      date_time_from_adjusted_total_internal(
        f(dt.to_adjusted_epoch_millis()),
        zone,
        disambiguation,
      )
  }
}

///|
/// Effect's `mutate`: maps the wall-clock milliseconds and resolves the result in the zone.
fn date_time_mutate(
  dt : DateTime,
  f : (Int64) -> Int64,
  disambiguation : DateTimeDisambiguation,
) -> DateTime {
  date_time_mutate_internal(dt, f, Pub(disambiguation))
}

///|
/// Effect's `mutateWithOffset`: keeps the current offset when it is still valid
/// for the updated wall-clock time, so repeated hours stay in the same occurrence.
fn date_time_mutate_with_offset_internal(
  dt : DateTime,
  f : (Int64) -> Int64,
  disambiguation : InternalDisambiguation,
) -> DateTime {
  guard dt is Zoned(epoch_millis~, zone~) && zone is Named(..) else {
    return date_time_mutate_internal(dt, f, disambiguation)
  }
  let offset = zone.offset_at(epoch_millis)
  let adjusted = f(epoch_millis + offset)
  let candidate = date_time_clamp_millis(adjusted - offset)
  if zone.offset_at(candidate) == offset {
    DateTime::Zoned(epoch_millis=candidate, zone~)
  } else {
    date_time_from_adjusted_total_internal(adjusted, zone, disambiguation)
  }
}

///|
fn date_time_mutate_with_offset(
  dt : DateTime,
  f : (Int64) -> Int64,
  disambiguation : DateTimeDisambiguation,
) -> DateTime {
  date_time_mutate_with_offset_internal(dt, f, Pub(disambiguation))
}

///|
/// `Utc` value at `epoch_millis` milliseconds since 1970-01-01T00:00:00Z
/// (saturating to the supported range `±8.64e15`).
pub fn DateTime::from_epoch_millis(epoch_millis : Int64) -> DateTime {
  DateTime::Utc(epoch_millis=date_time_clamp_millis(epoch_millis))
}

///|
/// `Utc` value at `seconds` seconds since the Unix epoch (saturating).
pub fn DateTime::from_epoch_seconds(seconds : Int64) -> DateTime {
  DateTime::from_epoch_millis(date_time_sat_mul(seconds, 1000L))
}

///|
/// `Utc` value from calendar fields; omitted fields default to those of
/// 1970-01-01T00:00:00.000. Like ECMAScript `Date` setters, out-of-range fields
/// carry over (`month=13` is January of the next year, `day=0` the last day of
/// the previous month).
pub fn DateTime::from_parts(
  year? : Int32,
  month? : Int32,
  day? : Int32,
  hour? : Int32,
  minute? : Int32,
  second? : Int32,
  millisecond? : Int32,
) -> DateTime {
  DateTime::from_epoch_millis(
    date_time_apply_parts(
      0L,
      year,
      month,
      day,
      None,
      hour,
      minute,
      second,
      millisecond,
    ),
  )
}

///|
/// Parses an ISO-8601 / ECMAScript date-time string into a `Utc` value:
/// `YYYY`, `YYYY-MM`, `YYYY-MM-DD` (or `±YYYYYY` years), optionally followed by
/// `T` (or a space) `HH:mm[:ss[.fff]]` and a zone designator `Z` / `±HH:MM` /
/// `±HHMM` / `±HH`. Strings without a designator are read as UTC, as Effect
/// does. Unlike lenient JS engines, impossible dates such as `2023-02-30` are rejected.
#alias(parse)
pub fn DateTime::make(input : StringView) -> DateTime raise DateTimeError {
  match date_time_parse_iso(input) {
    Some(ms) => DateTime::Utc(epoch_millis=ms)
    None => raise InvalidInput(input.to_owned())
  }
}

///|
/// Parses `input` like `DateTime::make` and attaches `time_zone`. With
/// `adjust_for_time_zone=true` the parsed fields are taken as wall-clock time
/// in that zone (resolved with `disambiguation`) instead of as a UTC instant.
pub fn DateTime::make_zoned(
  input : StringView,
  time_zone~ : TimeZone,
  adjust_for_time_zone~ : Bool = false,
  disambiguation~ : DateTimeDisambiguation = Compatible,
) -> DateTime raise DateTimeError {
  let utc = DateTime::make(input)
  if adjust_for_time_zone {
    utc.set_zone_adjusted(time_zone, disambiguation~)
  } else {
    utc.set_zone(time_zone)
  }
}

///|
/// Parses a zoned string as produced by `format_iso_zoned`:
/// `2024-01-01T12:00:00.000+01:00[Europe/Paris]` (zone resolved through
/// `TimeZone::from_string` and the optional `database`) or a plain ISO string
/// ending in an offset such as `2024-01-01T12:00:00+01:00` (fixed-offset zone).
pub fn DateTime::make_zoned_from_string(
  input : StringView,
  database? : TimeZoneDatabase,
) -> DateTime raise DateTimeError {
  let chars = time_zone_chars(input)
  let n = chars.length()
  let open = chars.search('[')
  if n > 0 && chars[n - 1] == ']' && open is Some(i) {
    guard i >= 17 && i <= 35 && i + 2 < n else {
      raise InvalidInput(input.to_owned())
    }
    let zone_id = String::from_array(chars[i + 1:n - 1])
    guard TimeZone::from_string(zone_id, database?) is Some(zone) else {
      raise InvalidTimeZone(zone_id)
    }
    return DateTime::make(String::from_array(chars[0:i])).set_zone(zone)
  }
  match time_zone_parse_offset_suffix(chars) {
    Some(offset) =>
      DateTime::make(input).set_zone(TimeZone::make_offset(offset))
    None => raise InvalidInput(input.to_owned())
  }
}

///|
/// Current time of `clock` as a `Utc` value (Effect `now` / `nowUnsafe` with the clock passed explicitly).
pub fn DateTime::now(clock : @Concurrent.Clock) -> DateTime {
  DateTime::from_epoch_millis(clock.now_ms())
}

///|
/// Drops the zone, keeping the instant.
pub fn DateTime::to_utc(self : DateTime) -> DateTime {
  DateTime::Utc(epoch_millis=self.to_epoch_millis())
}

///|
/// The attached zone (`None` for `Utc` values).
pub fn DateTime::zone(self : DateTime) -> TimeZone? {
  match self {
    Utc(..) => None
    Zoned(zone~, ..) => Some(zone)
  }
}

///|
/// Attaches `zone` without changing the instant.
pub fn DateTime::set_zone(self : DateTime, zone : TimeZone) -> DateTime {
  DateTime::Zoned(epoch_millis=self.to_epoch_millis(), zone~)
}

///|
/// Effect `setZone(..., { adjustForTimeZone: true })`: reinterprets this value's
/// UTC fields as wall-clock time in `zone`. Gaps and overlaps of named zones are
/// resolved with `disambiguation`; only `Reject` can raise.
pub fn DateTime::set_zone_adjusted(
  self : DateTime,
  zone : TimeZone,
  disambiguation~ : DateTimeDisambiguation = Compatible,
) -> DateTime raise DateTimeError {
  date_time_from_adjusted(self.to_epoch_millis(), zone, disambiguation)
}

///|
/// Attaches a fixed-offset zone (`offset` in milliseconds). With
/// `adjust_for_time_zone=true` the UTC fields are kept as wall-clock time, i.e.
/// the instant moves back by `offset`.
pub fn DateTime::set_zone_offset(
  self : DateTime,
  offset : Int64,
  adjust_for_time_zone~ : Bool = false,
) -> DateTime {
  let zone = TimeZone::make_offset(offset)
  if adjust_for_time_zone {
    date_time_from_adjusted_total(self.to_epoch_millis(), zone, Compatible)
  } else {
    self.set_zone(zone)
  }
}

///|
/// Attaches the named zone `zone_id` resolved through `TimeZone::make_named`
/// (`None` when the id is unknown to the `database`).
pub fn DateTime::set_zone_named(
  self : DateTime,
  zone_id : StringView,
  database? : TimeZoneDatabase,
) -> DateTime? {
  match TimeZone::make_named(zone_id, database?) {
    Some(zone) => Some(self.set_zone(zone))
    None => None
  }
}

///|
/// Milliseconds since the Unix epoch.
pub fn DateTime::to_epoch_millis(self : DateTime) -> Int64 {
  match self {
    Utc(epoch_millis~) => epoch_millis
    Zoned(epoch_millis~, ..) => epoch_millis
  }
}

///|
/// Whole seconds since the Unix epoch (rounded towards negative infinity).
pub fn DateTime::to_epoch_seconds(self : DateTime) -> Int64 {
  date_time_floor_div(self.to_epoch_millis(), 1000L)
}

///|
/// Epoch milliseconds shifted by the zone offset: the timestamp whose UTC
/// fields read as this value's wall-clock time (the direct-style counterpart
/// of Effect's `toDate`). Equals `to_epoch_millis` for `Utc` values.
pub fn DateTime::to_adjusted_epoch_millis(self : DateTime) -> Int64 {
  self.to_epoch_millis() + self.zoned_offset()
}

///|
/// Zone offset from UTC in milliseconds at this instant (`0` for `Utc` values).
pub fn DateTime::zoned_offset(self : DateTime) -> Int64 {
  match self {
    Utc(..) => 0L
    Zoned(epoch_millis~, zone~) => zone.offset_at(epoch_millis)
  }
}

///|
/// Zone offset at this instant formatted as `±HH:MM`.
pub fn DateTime::zoned_offset_iso(self : DateTime) -> String {
  time_zone_offset_to_string(self.zoned_offset())
}

///|
/// `Utc` value holding this value's wall-clock date at midnight (time and zone removed).
pub fn DateTime::remove_time(self : DateTime) -> DateTime {
  let adjusted = self.to_adjusted_epoch_millis()
  DateTime::Utc(
    epoch_millis=date_time_clamp_millis(
      adjusted - date_time_floor_mod(adjusted, date_time_ms_per_day),
    ),
  )
}

///|
/// Calendar fields in the value's own zone (UTC for `Utc` values).
pub fn DateTime::to_parts(self : DateTime) -> DateTimeParts {
  date_time_parts_of(self.to_adjusted_epoch_millis())
}

///|
/// Calendar fields in UTC, ignoring the zone.
pub fn DateTime::to_parts_utc(self : DateTime) -> DateTimeParts {
  date_time_parts_of(self.to_epoch_millis())
}

///|
fn date_time_select_part(parts : DateTimeParts, part : DateTimePart) -> Int32 {
  match part {
    Millisecond => parts.millisecond
    Second => parts.second
    Minute => parts.minute
    Hour => parts.hour
    Day => parts.day
    WeekDay => parts.week_day
    Month => parts.month
    Year => parts.year
  }
}

///|
/// One calendar field in the value's own zone.
pub fn DateTime::get_part(self : DateTime, part : DateTimePart) -> Int32 {
  date_time_select_part(self.to_parts(), part)
}

///|
/// One calendar field in UTC.
pub fn DateTime::get_part_utc(self : DateTime, part : DateTimePart) -> Int32 {
  date_time_select_part(self.to_parts_utc(), part)
}

///|
fn date_time_day_of_year_of(ms : Int64) -> Int32 {
  let days = date_time_floor_div(ms, date_time_ms_per_day)
  let (y, _, _) = date_time_civil_from_days(days)
  (days - date_time_days_from_civil(y, 1L, 1L) + 1L).to_int()
}

///|
/// Ordinal day of the year (`1..=366`) in the value's own zone.
pub fn DateTime::day_of_year(self : DateTime) -> Int32 {
  date_time_day_of_year_of(self.to_adjusted_epoch_millis())
}

///|
/// Computes `(iso_week_year, iso_week)` according to ISO-8601 (Monday-first weeks,
/// week 1 contains the first Thursday / January 4).
fn date_time_iso_week_of(ms : Int64) -> (Int32, Int32) {
  let days = date_time_floor_div(ms, date_time_ms_per_day)
  // 1970-01-01 was Thursday (dow = 3 when Monday = 0 .. Sunday = 6).
  let dow = date_time_floor_mod(days + 3L, 7L)
  let thursday = days - dow + 3L
  let (iso_year, _, _) = date_time_civil_from_days(thursday)
  let jan1 = date_time_days_from_civil(iso_year, 1L, 1L)
  let week = (thursday - jan1) / 7L + 1L
  (iso_year.to_int(), week.to_int())
}

///|
/// ISO-8601 week number (`1..=53`) in the value's own zone (Monday-based weeks;
/// week 1 contains the first Thursday of the year).
pub fn DateTime::iso_week(self : DateTime) -> Int32 {
  date_time_iso_week_of(self.to_adjusted_epoch_millis()).1
}

///|
/// ISO-8601 week-numbering year in the value's own zone (may differ from the calendar
/// year during the first/last days of January and December).
pub fn DateTime::iso_week_year(self : DateTime) -> Int32 {
  date_time_iso_week_of(self.to_adjusted_epoch_millis()).0
}

///|
/// ISO-8601 week number (`1..=53`) in UTC.
pub fn DateTime::iso_week_utc(self : DateTime) -> Int32 {
  date_time_iso_week_of(self.to_epoch_millis()).1
}

///|
/// ISO-8601 week-numbering year in UTC.
pub fn DateTime::iso_week_year_utc(self : DateTime) -> Int32 {
  date_time_iso_week_of(self.to_epoch_millis()).0
}

///|
/// Replaces wall-clock fields in the value's own zone, keeping the zone.
/// Fields are applied like ECMAScript `Date` setters: date fields, then
/// `week_day` (moves within the current Sunday-based week), then time fields;
/// out-of-range values carry over. Missing or repeated wall-clock times of
/// named zones are resolved with `Compatible` disambiguation, keeping the
/// current offset when it is still valid.
pub fn DateTime::set_parts(
  self : DateTime,
  year? : Int32,
  month? : Int32,
  day? : Int32,
  week_day? : Int32,
  hour? : Int32,
  minute? : Int32,
  second? : Int32,
  millisecond? : Int32,
) -> DateTime {
  date_time_mutate_with_offset(
    self,
    ms => {
      date_time_apply_parts(
        ms, year, month, day, week_day, hour, minute, second, millisecond,
      )
    },
    Compatible,
  )
}

///|
/// Replaces UTC fields (see `set_parts` for the carry rules), keeping the zone.
pub fn DateTime::set_parts_utc(
  self : DateTime,
  year? : Int32,
  month? : Int32,
  day? : Int32,
  week_day? : Int32,
  hour? : Int32,
  minute? : Int32,
  second? : Int32,
  millisecond? : Int32,
) -> DateTime {
  self.map_epoch_millis(ms => {
    date_time_apply_parts(
      ms, year, month, day, week_day, hour, minute, second, millisecond,
    )
  })
}

///|
/// Maps the wall-clock ("adjusted") milliseconds through `f` and resolves the
/// result back to an instant in the same zone (Effect `mutate`, with the JS
/// `Date` replaced by its timestamp). Only `Reject` can raise.
pub fn DateTime::mutate(
  self : DateTime,
  f : (Int64) -> Int64,
  disambiguation~ : DateTimeDisambiguation = Compatible,
) -> DateTime raise DateTimeError {
  match self {
    Utc(epoch_millis~) =>
      DateTime::Utc(epoch_millis=date_time_clamp_millis(f(epoch_millis)))
    Zoned(zone~, ..) =>
      date_time_from_adjusted(
        f(self.to_adjusted_epoch_millis()),
        zone,
        disambiguation,
      )
  }
}

///|
/// Maps the epoch milliseconds through `f`, keeping the zone (also covers Effect `mutateUtc`).
pub fn DateTime::map_epoch_millis(
  self : DateTime,
  f : (Int64) -> Int64,
) -> DateTime {
  let ms = date_time_clamp_millis(f(self.to_epoch_millis()))
  match self {
    Utc(..) => DateTime::Utc(epoch_millis=ms)
    Zoned(zone~, ..) => DateTime::Zoned(epoch_millis=ms, zone~)
  }
}

///|
fn date_time_duration_millis(duration : @Concurrent.Duration) -> Int64 {
  match duration.to_millis() {
    Some(ms) => ms
    None => 4L * date_time_max_millis
  }
}

///|
/// Moves the instant forward by `duration` (saturating; `Infinity` yields the maximum value).
pub fn DateTime::add_duration(
  self : DateTime,
  duration : @Concurrent.Duration,
) -> DateTime {
  let delta = date_time_duration_millis(duration)
  self.map_epoch_millis(ms => date_time_sat_add(ms, delta))
}

///|
/// Moves the instant backward by `duration` (saturating).
pub fn DateTime::subtract_duration(
  self : DateTime,
  duration : @Concurrent.Duration,
) -> DateTime {
  let delta = date_time_duration_millis(duration)
  self.map_epoch_millis(ms => date_time_sat_add(ms, -delta))
}

///|
/// Adds clock and calendar units in Effect's `DateTime.add` order: clock units
/// (`milliseconds` .. `hours`) first shift the instant, then `days` and `weeks` move
/// the wall-clock date in the value's zone, then `months` and finally `years`, each
/// clamping the day to the target month's length (so `2023-01-31 + 1y 1m` is
/// `2024-02-28`: January 31 + 1 month is February 28, then + 1 year). Negative
/// amounts subtract.
pub fn DateTime::add(
  self : DateTime,
  years~ : Int64 = 0L,
  months~ : Int64 = 0L,
  weeks~ : Int64 = 0L,
  days~ : Int64 = 0L,
  hours~ : Int64 = 0L,
  minutes~ : Int64 = 0L,
  seconds~ : Int64 = 0L,
  milliseconds~ : Int64 = 0L,
) -> DateTime {
  let mut delta = date_time_sat_mul(milliseconds, 1L)
  delta = date_time_sat_add(delta, date_time_sat_mul(seconds, 1000L))
  delta = date_time_sat_add(
    delta,
    date_time_sat_mul(minutes, date_time_ms_per_minute),
  )
  delta = date_time_sat_add(
    delta,
    date_time_sat_mul(hours, date_time_ms_per_hour),
  )
  let shifted = if delta == 0L {
    self
  } else {
    self.map_epoch_millis(ms => date_time_sat_add(ms, delta))
  }
  if years == 0L && months == 0L && weeks == 0L && days == 0L {
    return shifted
  }
  let limit = 200_000_000L
  let day_delta = date_time_clamp(days, -limit, limit) +
    date_time_clamp(weeks, -limit, limit) * 7L
  let clamped_months = date_time_clamp(months, -5_000_000L, 5_000_000L)
  let clamped_years = date_time_clamp(years, -400_000L, 400_000L)
  date_time_mutate(
    shifted,
    ms => {
      let mut t = ms
      if day_delta != 0L {
        t = t + day_delta * date_time_ms_per_day
      }
      if clamped_months != 0L {
        t = date_time_shift_months(t, 0L, clamped_months)
      }
      if clamped_years != 0L {
        t = date_time_shift_months(t, clamped_years, 0L)
      }
      t
    },
    Compatible,
  )
}

///|
/// Moves a timestamp by `years` and `months`, clamping the day to the target month's length.
fn date_time_shift_months(ms : Int64, years : Int64, months : Int64) -> Int64 {
  let ms = date_time_clamp(
    ms,
    -4L * date_time_max_millis,
    4L * date_time_max_millis,
  )
  let p = date_time_parts_of(ms)
  let time = date_time_floor_mod(ms, date_time_ms_per_day)
  // Day 0 of the following month is the last day of the target month.
  let last = date_time_make_day(
    p.year.to_int64() + years,
    p.month.to_int64() + months,
    0L,
  )
  let (_, _, last_day) = date_time_civil_from_days(last)
  let day = p.day.to_int64()
  let target = if day < last_day { last - last_day + day } else { last }
  target * date_time_ms_per_day + time
}

///|
/// Subtracts calendar and clock units: `add` with every amount negated.
pub fn DateTime::subtract(
  self : DateTime,
  years~ : Int64 = 0L,
  months~ : Int64 = 0L,
  weeks~ : Int64 = 0L,
  days~ : Int64 = 0L,
  hours~ : Int64 = 0L,
  minutes~ : Int64 = 0L,
  seconds~ : Int64 = 0L,
  milliseconds~ : Int64 = 0L,
) -> DateTime {
  let neg = (v : Int64) => {
    if v == -9223372036854775807L - 1L {
      9223372036854775807L
    } else {
      -v
    }
  }
  self.add(
    years=neg(years),
    months=neg(months),
    weeks=neg(weeks),
    days=neg(days),
    hours=neg(hours),
    minutes=neg(minutes),
    seconds=neg(seconds),
    milliseconds=neg(milliseconds),
  )
}

///|
fn date_time_start_of_millis(
  ms : Int64,
  unit : DateTimeUnit,
  week_starts_on : Int32,
) -> Int64 {
  let day = date_time_floor_div(ms, date_time_ms_per_day)
  match unit {
    Millisecond => ms
    Second => ms - date_time_floor_mod(ms, 1000L)
    Minute => ms - date_time_floor_mod(ms, date_time_ms_per_minute)
    Hour => ms - date_time_floor_mod(ms, date_time_ms_per_hour)
    Day => day * date_time_ms_per_day
    Week => {
      let week_day = date_time_floor_mod(day + 4L, 7L)
      let diff = date_time_floor_mod(week_day - week_starts_on.to_int64(), 7L)
      (day - diff) * date_time_ms_per_day
    }
    Month => {
      let (y, m, _) = date_time_civil_from_days(day)
      date_time_days_from_civil(y, m, 1L) * date_time_ms_per_day
    }
    Year => {
      let (y, _, _) = date_time_civil_from_days(day)
      date_time_days_from_civil(y, 1L, 1L) * date_time_ms_per_day
    }
  }
}

///|
fn date_time_end_of_millis(
  ms : Int64,
  unit : DateTimeUnit,
  week_starts_on : Int32,
) -> Int64 {
  let start = date_time_start_of_millis(ms, unit, week_starts_on)
  let day = date_time_floor_div(ms, date_time_ms_per_day)
  match unit {
    Millisecond => ms
    Second => start + 999L
    Minute => start + date_time_ms_per_minute - 1L
    Hour => start + date_time_ms_per_hour - 1L
    Day => start + date_time_ms_per_day - 1L
    Week => start + 7L * date_time_ms_per_day - 1L
    Month => {
      let (y, m, _) = date_time_civil_from_days(day)
      date_time_make_day(y, m, 1L) * date_time_ms_per_day - 1L
    }
    Year => {
      let (y, _, _) = date_time_civil_from_days(day)
      date_time_days_from_civil(y + 1L, 1L, 1L) * date_time_ms_per_day - 1L
    }
  }
}

///|
fn date_time_mutate_rounding(
  dt : DateTime,
  unit : DateTimeUnit,
  f : (Int64) -> Int64,
  disambiguation : InternalDisambiguation,
) -> DateTime {
  match unit {
    Day | Week | Month | Year =>
      date_time_mutate_internal(dt, f, disambiguation)
    _ => date_time_mutate_with_offset_internal(dt, f, disambiguation)
  }
}

///|
/// Start of the enclosing `unit` in the value's own zone (e.g. midnight for
/// `Day`). `week_starts_on` is the first weekday of a week, `0` (Sunday, default) to `6`.
pub fn DateTime::start_of(
  self : DateTime,
  unit : DateTimeUnit,
  week_starts_on~ : Int32 = 0,
) -> DateTime {
  date_time_mutate_rounding(
    self,
    unit,
    ms => date_time_start_of_millis(ms, unit, week_starts_on),
    Pub(Compatible),
  )
}

///|
/// Last millisecond of the enclosing `unit` in the value's own zone (e.g. `23:59:59.999` for `Day`).
/// When a forward time zone transition skips the period's final wall-clock millisecond,
/// returns the last instant before the gap.
pub fn DateTime::end_of(
  self : DateTime,
  unit : DateTimeUnit,
  week_starts_on~ : Int32 = 0,
) -> DateTime {
  date_time_mutate_rounding(
    self,
    unit,
    ms => date_time_end_of_millis(ms, unit, week_starts_on),
    EndOf,
  )
}

///|
/// Rounds to the nearest `unit` boundary in the value's own zone; a value
/// exactly halfway rounds up.
pub fn DateTime::nearest(
  self : DateTime,
  unit : DateTimeUnit,
  week_starts_on~ : Int32 = 0,
) -> DateTime {
  date_time_mutate_rounding(
    self,
    unit,
    ms => {
      if unit is Millisecond {
        return ms
      }
      let start = date_time_start_of_millis(ms, unit, week_starts_on)
      let end = date_time_end_of_millis(ms, unit, week_starts_on) + 1L
      if ms - start < end - ms {
        start
      } else {
        end
      }
    },
    Pub(Compatible),
  )
}

///|
/// Signed milliseconds from `self` to `other`: positive when `other` is later
/// (the sign-carrying form of Effect's `distance`).
pub fn DateTime::distance_millis(self : DateTime, other : DateTime) -> Int64 {
  other.to_epoch_millis() - self.to_epoch_millis()
}

///|
/// Absolute time between two values as a `Duration`. `@Concurrent.Duration` is
/// non-negative, so the direction is dropped; use `distance_millis` for the sign.
pub fn DateTime::distance(
  self : DateTime,
  other : DateTime,
) -> @Concurrent.Duration {
  let delta = self.distance_millis(other)
  @Concurrent.Duration::millis(if delta < 0L { -delta } else { delta })
}

///|
/// The earlier of two values (`self` when they are the same instant).
pub fn DateTime::min(self : DateTime, other : DateTime) -> DateTime {
  if other < self {
    other
  } else {
    self
  }
}

///|
/// The later of two values (`self` when they are the same instant).
pub fn DateTime::max(self : DateTime, other : DateTime) -> DateTime {
  if other > self {
    other
  } else {
    self
  }
}

///|
/// Restricts `self` to the inclusive range `minimum..=maximum`.
pub fn DateTime::clamp(
  self : DateTime,
  minimum~ : DateTime,
  maximum~ : DateTime,
) -> DateTime {
  if self < minimum {
    minimum
  } else if self > maximum {
    maximum
  } else {
    self
  }
}

///|
/// Whether `minimum <= self <= maximum`.
pub fn DateTime::between(
  self : DateTime,
  minimum~ : DateTime,
  maximum~ : DateTime,
) -> Bool {
  self >= minimum && self <= maximum
}

///|
/// Whether `self` is strictly after the current time of `clock`.
pub fn DateTime::is_future(self : DateTime, clock : @Concurrent.Clock) -> Bool {
  self.to_epoch_millis() > clock.now_ms()
}

///|
/// Whether `self` is strictly before the current time of `clock`.
pub fn DateTime::is_past(self : DateTime, clock : @Concurrent.Clock) -> Bool {
  self.to_epoch_millis() < clock.now_ms()
}

///|
/// UTC ISO-8601 string `YYYY-MM-DDTHH:mm:ss.sssZ` (years outside `0..=9999` use `±YYYYYY`).
pub fn DateTime::format_iso(self : DateTime) -> String {
  date_time_iso_local(self.to_epoch_millis()) + "Z"
}

///|
/// Wall-clock date `YYYY-MM-DD` in the value's own zone.
pub fn DateTime::format_iso_date(self : DateTime) -> String {
  date_time_iso_date(self.to_adjusted_epoch_millis())
}

///|
/// UTC date `YYYY-MM-DD`.
pub fn DateTime::format_iso_date_utc(self : DateTime) -> String {
  date_time_iso_date(self.to_epoch_millis())
}

///|
/// Wall-clock ISO string with the zone offset, e.g. `2024-01-01T13:00:00.000+01:00` (`Z` form for `Utc` values).
pub fn DateTime::format_iso_offset(self : DateTime) -> String {
  match self {
    Utc(..) => self.format_iso()
    Zoned(..) =>
      date_time_iso_local(self.to_adjusted_epoch_millis()) +
      self.zoned_offset_iso()
  }
}

///|
/// `format_iso_offset` followed by `[zone id]` for named zones, e.g.
/// `2024-06-01T13:00:00.000+01:00[Europe/London]`; parsed back by `make_zoned_from_string`.
pub fn DateTime::format_iso_zoned(self : DateTime) -> String {
  match self {
    Zoned(zone=Named(id~, ..), ..) => self.format_iso_offset() + "[" + id + "]"
    _ => self.format_iso_offset()
  }
}

///|
fn date_time_offset_pattern(offset : Int64, colon : Bool) -> String {
  let text = time_zone_offset_to_string(offset)
  if colon {
    text
  } else {
    text.replace_all(old=":", new="")
  }
}

///|
fn date_time_format_pattern(
  dt : DateTime,
  pattern : StringView,
  adjusted : Int64,
  offset : Int64,
) -> String {
  let chars = time_zone_chars(pattern)
  let n = chars.length()
  let p = date_time_parts_of(adjusted)
  let sb = StringBuilder()
  let mut i = 0
  while i < n {
    let c = chars[i]
    if c == '\'' {
      // quoted literal; '' is a literal quote
      if i + 1 < n && chars[i + 1] == '\'' {
        sb.write_char('\'')
        i = i + 2
        continue
      }
      i = i + 1
      while i < n {
        if chars[i] == '\'' {
          if i + 1 < n && chars[i + 1] == '\'' {
            sb.write_char('\'')
            i = i + 2
            continue
          }
          i = i + 1
          break
        }
        sb.write_char(chars[i])
        i = i + 1
      }
      continue
    }
    let mut count = 1
    while i + count < n && chars[i + count] == c {
      count = count + 1
    }
    match c {
      'y' =>
        if count == 2 {
          sb.write_string(
            date_time_pad(date_time_floor_mod(p.year.to_int64(), 100L), 2),
          )
        } else {
          sb.write_string(date_time_pad(p.year.to_int64(), count))
        }
      'Y' => {
        let iso_year = date_time_iso_week_of(adjusted).0.to_int64()
        if count == 2 {
          sb.write_string(date_time_pad(date_time_floor_mod(iso_year, 100L), 2))
        } else {
          sb.write_string(date_time_pad(iso_year, count))
        }
      }
      'w' =>
        sb.write_string(
          date_time_pad(date_time_iso_week_of(adjusted).1.to_int64(), count),
        )
      'M' =>
        if count <= 2 {
          sb.write_string(date_time_pad(p.month.to_int64(), count))
        } else {
          let name = date_time_month_names[p.month - 1]
          sb.write_string(
            if count == 3 {
              String::from_array(time_zone_chars(name)[0:3])
            } else {
              name
            },
          )
        }
      'd' => sb.write_string(date_time_pad(p.day.to_int64(), count))
      'D' =>
        sb.write_string(
          date_time_pad(date_time_day_of_year_of(adjusted).to_int64(), count),
        )
      'E' => {
        let name = date_time_week_day_names[p.week_day]
        sb.write_string(
          if count <= 3 {
            String::from_array(time_zone_chars(name)[0:3])
          } else {
            name
          },
        )
      }
      'H' => sb.write_string(date_time_pad(p.hour.to_int64(), count))
      'h' => {
        let h = p.hour % 12
        sb.write_string(
          date_time_pad((if h == 0 { 12 } else { h }).to_int64(), count),
        )
      }
      'm' => sb.write_string(date_time_pad(p.minute.to_int64(), count))
      's' => sb.write_string(date_time_pad(p.second.to_int64(), count))
      'S' => {
        let digits = time_zone_chars(date_time_pad(p.millisecond.to_int64(), 3))
        for k in 0..<count {
          sb.write_char(if k < 3 { digits[k] } else { '0' })
        }
      }
      'a' => sb.write_string(if p.hour < 12 { "AM" } else { "PM" })
      'X' =>
        if offset == 0L {
          sb.write_char('Z')
        } else {
          sb.write_string(date_time_offset_pattern(offset, count >= 3))
        }
      'x' => sb.write_string(date_time_offset_pattern(offset, count >= 3))
      'V' =>
        sb.write_string(
          match dt {
            Utc(..) => "UTC"
            Zoned(zone~, ..) => zone.to_string()
          },
        )
      _ =>
        for _ in 0..<count {
          sb.write_char(c)
        }
    }
    i = i + count
  }
  sb.to_string()
}

///|
/// Formats the wall-clock time in the value's own zone with a small,
/// locale-free pattern language (there is no `Intl`; names are English):
/// `yyyy`/`yy` year, `YYYY`/`YY` ISO week-year, `w`/`ww` ISO week number,
/// `M`/`MM` month number, `MMM`/`MMMM` month name, `d`/`dd` day, `DDD` day of year,
/// `EEE`/`EEEE` weekday name, `H`/`HH` hour (0-23), `h`/`hh` hour (1-12), `a` AM/PM,
/// `m`/`mm` minute, `s`/`ss` second, `S`..`SSS` fraction, `XXX` offset `+01:00` or `Z`,
/// `xxx` offset `+01:00` (`xx`/`XX` without colons), `VV` zone id. Text inside single
/// quotes is copied verbatim (`''` is a quote); other characters are copied as they are.
/// A run of a numeric letter longer than shown pads with zeros.
pub fn DateTime::format(self : DateTime, pattern : StringView) -> String {
  date_time_format_pattern(
    self,
    pattern,
    self.to_adjusted_epoch_millis(),
    self.zoned_offset(),
  )
}

///|
/// `format` applied to the UTC fields (offset tokens render UTC, `VV` still names the value's zone).
pub fn DateTime::format_utc(self : DateTime, pattern : StringView) -> String {
  date_time_format_pattern(self, pattern, self.to_epoch_millis(), 0L)
}

///|
/// Return `true` when `self` is a `DateTime::Utc` value.
pub fn DateTime::is_utc(self : DateTime) -> Bool {
  self is Utc(..)
}

///|
/// Return `true` when `self` is a `DateTime::Zoned` value.
pub fn DateTime::is_zoned(self : DateTime) -> Bool {
  self is Zoned(..)
}

///|
/// Return `true` when `self` represents a strictly later instant than `other`.
pub fn DateTime::is_greater_than(self : DateTime, other : DateTime) -> Bool {
  self.to_epoch_millis() > other.to_epoch_millis()
}

///|
/// Return `true` when `self` represents an instant at or after `other`.
pub fn DateTime::is_greater_than_or_equal_to(
  self : DateTime,
  other : DateTime,
) -> Bool {
  self.to_epoch_millis() >= other.to_epoch_millis()
}

///|
/// Return `true` when `self` represents a strictly earlier instant than `other`.
pub fn DateTime::is_less_than(self : DateTime, other : DateTime) -> Bool {
  self.to_epoch_millis() < other.to_epoch_millis()
}

///|
/// Return `true` when `self` represents an instant at or before `other`.
pub fn DateTime::is_less_than_or_equal_to(
  self : DateTime,
  other : DateTime,
) -> Bool {
  self.to_epoch_millis() <= other.to_epoch_millis()
}

///|
/// Look up a named `TimeZone` by `id` (consulting `database` first), raising
/// `DateTimeError::InvalidTimeZone` when unknown (Effect `DateTime.zoneMakeNamedUnsafe`).
pub fn DateTime::zone_make_named_unsafe(
  id : StringView,
  database? : TimeZoneDatabase,
) -> TimeZone raise DateTimeError {
  match TimeZone::make_named(id, database?) {
    Some(zone) => zone
    None => raise InvalidTimeZone(id.to_owned())
  }
}

///|
/// Pattern-match on `DateTime`, invoking `on_utc` for `Utc` values and `on_zoned`
/// for `Zoned` values (Effect `DateTime.match`).
pub fn[A] DateTime::match_(
  self : DateTime,
  on_utc~ : (DateTime) -> A raise?,
  on_zoned~ : (DateTime) -> A raise?,
) -> A raise? {
  match self {
    Utc(..) => on_utc(self)
    Zoned(..) => on_zoned(self)
  }
}

///|
/// Apply `f` to this `DateTime`'s time-zone-adjusted wall-clock epoch milliseconds
/// and return the result (Effect `DateTime.withDate`).
pub fn[A] DateTime::with_date(
  self : DateTime,
  f : (Int64) -> A raise?,
) -> A raise? {
  f(self.to_adjusted_epoch_millis())
}

///|
/// Apply `f` to this `DateTime`'s UTC epoch milliseconds, ignoring any time zone,
/// and return the result (Effect `DateTime.withDateUtc`).
pub fn[A] DateTime::with_date_utc(
  self : DateTime,
  f : (Int64) -> A raise?,
) -> A raise? {
  f(self.to_epoch_millis())
}

///|
/// Return a deterministic local `TimeZone` (`UTC`, as pure-sync MoonBit has no host TZ database;
/// Effect `DateTime.zoneMakeLocal`).
#alias(make_local)
pub fn TimeZone::zone_make_local() -> TimeZone {
  TimeZone::utc()
}

///|
/// Format this `DateTime` using its attached time zone offset or UTC ISO-8601 when unzoned
/// (Effect `DateTime.formatLocal`).
pub fn DateTime::format_local(self : DateTime) -> String {
  match self {
    Utc(..) => self.format_iso()
    Zoned(..) => self.format_iso_offset()
  }
}
