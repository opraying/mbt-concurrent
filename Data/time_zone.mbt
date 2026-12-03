/// - **Overlay**: builder-values — Effect-v4 `TimeZone` (fixed `Offset` or pluggable `Named` offset function) and the `TimeZoneDatabase` registry used by `DateTime`.

///|
/// Largest absolute zone offset accepted (24 hours in milliseconds).
let time_zone_max_offset : Int64 = 86_400_000L

///|
fn time_zone_clamp_offset(offset : Int64) -> Int64 {
  if offset > time_zone_max_offset {
    time_zone_max_offset
  } else if offset < -time_zone_max_offset {
    -time_zone_max_offset
  } else {
    offset
  }
}

///|
/// A time zone: either a fixed `Offset` from UTC in milliseconds, or a `Named`
/// zone whose `offset_at` function maps a UTC instant (epoch milliseconds) to
/// the zone's offset from UTC (milliseconds, positive east of Greenwich).
///
/// The library ships no IANA tz database: named zones are built with
/// `TimeZone::custom` / `TimeZone::from_transitions` and looked up by id through
/// a `TimeZoneDatabase`. Offsets are clamped to `±24h`.
pub enum TimeZone {
  Offset(Int64)
  Named(id~ : String, offset_at~ : (Int64) -> Int64)
}

///|
/// Two `Offset` zones are equal when their offsets match; two `Named` zones are
/// equal when their ids match (the offset function is not compared).
pub impl Eq for TimeZone with fn equal(self, other) {
  match (self, other) {
    (Offset(a), Offset(b)) => a == b
    (Named(id=a, ..), Named(id=b, ..)) => a == b
    _ => false
  }
}

///|
pub impl Hash for TimeZone with fn hash_combine(self, hasher) {
  match self {
    Offset(offset) => {
      hasher.combine_int(0)
      hasher.combine_int64(offset)
    }
    Named(id~, ..) => {
      hasher.combine_int(1)
      hasher.combine_string(id)
    }
  }
}

///|
/// Renders the zone like Effect's `zoneToString`: `+01:00` for offsets, the id for named zones.
pub impl Show for TimeZone with fn output(self, logger) {
  match self {
    Offset(offset) => logger.write_string(time_zone_offset_to_string(offset))
    Named(id~, ..) => logger.write_string(id)
  }
}

///|
pub extend TimeZone with Show::{output, to_string}

///|
pub impl @debug.Debug for TimeZone with fn to_repr(self) {
  match self {
    Offset(offset) =>
      @debug.Repr::literal(
        "TimeZone.Offset(" + time_zone_offset_to_string(offset) + ")",
      )
    Named(id~, ..) => @debug.Repr::literal("TimeZone.Named(" + id + ")")
  }
}

///|
pub impl @json.ToJson for TimeZone with fn to_json(self) {
  @json.Json::string(self.to_string())
}

///|
fn time_zone_pad2(n : Int64) -> String {
  if n < 10L {
    "0" + n.to_string()
  } else {
    n.to_string()
  }
}

///|
/// `±HH:MM` (or `±HH:MM:SS` when sub-minute seconds are non-zero) rendering of an offset in milliseconds.
fn time_zone_offset_to_string(offset : Int64) -> String {
  let abs = if offset < 0L { -offset } else { offset }
  let total_seconds = (abs + 500L) / 1000L
  let hours = total_seconds / 3600L
  let minutes = total_seconds % 3600L / 60L
  let seconds = total_seconds % 60L
  let base = (if offset < 0L { "-" } else { "+" }) +
    time_zone_pad2(hours) +
    ":" +
    time_zone_pad2(minutes)
  if seconds == 0L {
    base
  } else {
    base + ":" + time_zone_pad2(seconds)
  }
}

///|
fn time_zone_digit(c : Char) -> Int64? {
  if c >= '0' && c <= '9' {
    Some((c.to_int() - 48).to_int64())
  } else {
    None
  }
}

///|
/// Parses `[+-]HH:MM`, `[+-]HHMM`, `[+-]HH:MM:SS`, or `[+-]HHMMSS` occupying exactly
/// `chars[start:]`, rejecting out-of-range components (`hours > 23`, `minutes > 59`, `seconds > 59`).
fn time_zone_parse_offset(chars : Array[Char], start : Int32) -> Int64? {
  let n = chars.length() - start
  guard n == 5 || n == 6 || n == 7 || n == 9 else { return None }
  let sign = match chars[start] {
    '+' => 1L
    '-' => -1L
    _ => return None
  }
  guard time_zone_digit(chars[start + 1]) is Some(h1) else { return None }
  guard time_zone_digit(chars[start + 2]) is Some(h2) else { return None }
  let hours = h1 * 10L + h2
  guard hours <= 23L else { return None }
  let has_colon = n == 6 || n == 9
  let m_at = if has_colon {
    guard chars[start + 3] == ':' else { return None }
    start + 4
  } else {
    start + 3
  }
  guard time_zone_digit(chars[m_at]) is Some(m1) else { return None }
  guard time_zone_digit(chars[m_at + 1]) is Some(m2) else { return None }
  let minutes = m1 * 10L + m2
  guard minutes <= 59L else { return None }
  let seconds = if n == 7 || n == 9 {
    let s_at = if has_colon {
      guard chars[m_at + 2] == ':' else { return None }
      m_at + 3
    } else {
      m_at + 2
    }
    guard time_zone_digit(chars[s_at]) is Some(s1) else { return None }
    guard time_zone_digit(chars[s_at + 1]) is Some(s2) else { return None }
    let s = s1 * 10L + s2
    guard s <= 59L else { return None }
    s
  } else {
    0L
  }
  Some(sign * ((hours * 60L + minutes) * 60L + seconds) * 1000L)
}

///|
/// Effect's `parseOffset`: the leftmost match of `/([+-])(\d{2}):?(\d{2})$/` in `chars`,
/// as milliseconds (hours and minutes are not range-checked).
fn time_zone_effect_offset_suffix(chars : Array[Char]) -> Int64? {
  let n = chars.length()
  for len in [6, 5] {
    let at = n - len
    if at < 0 || !(chars[at] == '+' || chars[at] == '-') {
      continue
    }
    if len == 6 && chars[at + 3] != ':' {
      continue
    }
    let m_at = if len == 6 { at + 4 } else { at + 3 }
    guard time_zone_digit(chars[at + 1]) is Some(h1) &&
      time_zone_digit(chars[at + 2]) is Some(h2) &&
      time_zone_digit(chars[m_at]) is Some(m1) &&
      time_zone_digit(chars[m_at + 1]) is Some(m2) else {
      continue
    }
    let sign = if chars[at] == '-' { -1L } else { 1L }
    return Some(
      sign * ((h1 * 10L + h2) * 60L + m1 * 10L + m2) * date_time_ms_per_minute,
    )
  }
  None
}

///|
fn time_zone_chars(s : StringView) -> Array[Char] {
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  chars
}

///|
fn time_zone_lower(s : StringView) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      sb.write_char((c.to_int() + 32).unsafe_to_char())
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Fixed-offset zone; `offset` is in milliseconds east of UTC (clamped to `±24h`).
pub fn TimeZone::make_offset(offset : Int64) -> TimeZone {
  TimeZone::Offset(time_zone_clamp_offset(offset))
}

///|
/// The named zone `UTC` (offset `0` at every instant).
pub fn TimeZone::utc() -> TimeZone {
  TimeZone::Named(id="UTC", offset_at=_ => 0L)
}

///|
/// Named zone backed by a user supplied offset function: `offset_at(epoch_millis)`
/// returns the zone's offset from UTC in milliseconds at that UTC instant. This is
/// the plug-in point for IANA data (e.g. generated transition tables); results are
/// clamped to `±24h`.
pub fn TimeZone::custom(
  id : StringView,
  offset_at : (Int64) -> Int64,
) -> TimeZone {
  TimeZone::Named(id=id.to_owned(), offset_at=ms => {
    time_zone_clamp_offset(offset_at(ms))
  })
}

///|
/// Named zone described by a transition table: the offset is `initial_offset`
/// before the first transition, and each `(utc_epoch_millis, offset_millis)` entry
/// switches to `offset_millis` from that instant on. Entries need not be sorted.
pub fn TimeZone::from_transitions(
  id : StringView,
  initial_offset~ : Int64,
  transitions : ArrayView[(Int64, Int64)],
) -> TimeZone {
  let table : Array[(Int64, Int64)] = []
  for t in transitions {
    table.push((t.0, time_zone_clamp_offset(t.1)))
  }
  table.sort_by((a, b) => a.0.compare(b.0))
  let initial = time_zone_clamp_offset(initial_offset)
  TimeZone::Named(id=id.to_owned(), offset_at=ms => {
    // Binary search for the last transition at or before `ms`.
    let mut lo = 0
    let mut hi = table.length()
    while lo < hi {
      let mid = (lo + hi) / 2
      if table[mid].0 <= ms {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    if lo == 0 {
      initial
    } else {
      table[lo - 1].1
    }
  })
}

///|
/// Offset from UTC in milliseconds that this zone observes at the UTC instant `epoch_millis`.
pub fn TimeZone::offset_at(self : TimeZone, epoch_millis : Int64) -> Int64 {
  match self {
    Offset(offset) => offset
    Named(offset_at~, ..) => offset_at(epoch_millis)
  }
}

///|
/// Looks up a named zone by id (Effect `zoneMakeNamed`). Without a `database`
/// only the built-in ids `UTC`, `Etc/UTC`, `GMT` and `Etc/GMT` resolve; with one,
/// registered zones are consulted first (case-insensitively).
pub fn TimeZone::make_named(
  id : StringView,
  database? : TimeZoneDatabase,
) -> TimeZone? {
  if database is Some(db) && db.get(id) is Some(zone) {
    return Some(zone)
  }
  match time_zone_lower(id) {
    "utc" => Some(TimeZone::utc())
    "etc/utc" | "gmt" | "etc/gmt" =>
      Some(TimeZone::Named(id=id.to_owned(), offset_at=_ => 0L))
    _ => None
  }
}

///|
/// Parses a zone exactly like Effect's `zoneFromString`: a string starting with `+`, `-`,
/// `GMT+` or `GMT-` is a fixed offset read from its trailing `±HH:MM` / `±HHMM` (two-digit
/// fields without range checks, so `+24:00` and `+25:00` are accepted as Effect does;
/// `None` when there is no such suffix, e.g. `-12`); anything else is resolved with
/// `TimeZone::make_named`.
pub fn TimeZone::from_string(
  zone : StringView,
  database? : TimeZoneDatabase,
) -> TimeZone? {
  let chars = time_zone_chars(zone)
  let start = if chars.length() >= 3 &&
    chars[0] == 'G' &&
    chars[1] == 'M' &&
    chars[2] == 'T' {
    3
  } else {
    0
  }
  if chars.length() > start && (chars[start] == '+' || chars[start] == '-') {
    return time_zone_effect_offset_suffix(chars).map(o => TimeZone::Offset(o))
  }
  TimeZone::make_named(zone, database?)
}

///|
/// Registry of named zones: the pluggable replacement for the host `Intl` tz
/// database that Effect relies on. Ids are matched case-insensitively.
pub struct TimeZoneDatabase {
  priv zones : Map[String, TimeZone]
}

///|
/// Empty zone database.
pub fn TimeZoneDatabase::new() -> TimeZoneDatabase {
  { zones: {}, }
}

///|
/// Database holding every `Named` zone of `zones` (fixed `Offset` zones are ignored).
pub fn TimeZoneDatabase::from_array(
  zones : ArrayView[TimeZone],
) -> TimeZoneDatabase {
  let db = TimeZoneDatabase::new()
  for zone in zones {
    db.register(zone)
  }
  db
}

///|
/// Registers (or replaces) a `Named` zone under its id; `Offset` zones are ignored.
pub fn TimeZoneDatabase::register(
  self : TimeZoneDatabase,
  zone : TimeZone,
) -> Unit {
  if zone is Named(id~, ..) {
    self.zones[time_zone_lower(id)] = zone
  }
}

///|
/// Looks up a registered zone by id (case-insensitive).
pub fn TimeZoneDatabase::get(
  self : TimeZoneDatabase,
  id : StringView,
) -> TimeZone? {
  self.zones.get(time_zone_lower(id))
}

///|
/// Ids of all registered zones, in registration order.
pub fn TimeZoneDatabase::ids(self : TimeZoneDatabase) -> Array[String] {
  let out : Array[String] = []
  for _, zone in self.zones {
    if zone is Named(id~, ..) {
      out.push(id)
    }
  }
  out
}
