/// - **Overlay**: sum-view — Driver-neutral SQL values (`SqlValue`), conversion traits, result rows (`Row`, `SqlResult`) and their JSON views for Schema decoding.

///|
/// A value bound as a statement parameter or read from a result column.
///
/// Integers are 64-bit; `Numeric` keeps arbitrary-precision decimals exactly as text.
/// Temporal values count from the Unix epoch: `Date` in days, `Time` in microseconds
/// since midnight, `Timestamp` (no zone) and `Timestamptz` (an instant, UTC) in
/// microseconds. The `Int64` limits stand for PostgreSQL's `infinity` /
/// `-infinity` timestamps (the `Int` limits for dates).
#derive(Eq, @debug.Debug)
pub(all) enum SqlValue {
  Null
  Bool(Bool)
  Int(Int64)
  Double(Double)
  Numeric(String)
  Text(String)
  Bytes(Bytes)
  Uuid(String)
  Json(Json)
  Date(Int32)
  Time(Int64)
  Timestamp(Int64)
  Timestamptz(Int64)
  Array(Array[SqlValue])
}

///|
pub impl Show for SqlValue with fn output(self, logger) {
  match self {
    Null => logger.write_string("NULL")
    Text(s) => logger.write_string(s)
    _ => logger.write_string(self.to_json().stringify())
  }
}

///|
/// Converts a value into a `SqlValue` for binding.
pub(open) trait ToSqlValue {
  fn to_sql_value(Self) -> SqlValue
}

///|
pub impl ToSqlValue for SqlValue with fn to_sql_value(self) {
  self
}

///|
pub impl ToSqlValue for Int32 with fn to_sql_value(self) {
  Int(self.to_int64())
}

///|
pub impl ToSqlValue for Int64 with fn to_sql_value(self) {
  Int(self)
}

///|
pub impl ToSqlValue for Double with fn to_sql_value(self) {
  Double(self)
}

///|
pub impl ToSqlValue for Bool with fn to_sql_value(self) {
  Bool(self)
}

///|
pub impl ToSqlValue for String with fn to_sql_value(self) {
  Text(self)
}

///|
pub impl ToSqlValue for Bytes with fn to_sql_value(self) {
  Bytes(self)
}

///|
pub impl ToSqlValue for Json with fn to_sql_value(self) {
  SqlValue::from_json(self)
}

///|
pub impl[T : ToSqlValue] ToSqlValue for T? with fn to_sql_value(self) {
  match self {
    Some(v) => v.to_sql_value()
    None => Null
  }
}

///|
pub impl[T : ToSqlValue] ToSqlValue for Array[T] with fn to_sql_value(self) {
  Array(self.map(v => v.to_sql_value()))
}

///|
let max_safe_integer : Int64 = 9007199254740991L

///|
/// Converts an encoded JSON value into a parameter: `null`, booleans and strings map to
/// their SQL counterparts, integral numbers within ±2^53 to `Int`, other numbers to
/// `Double`, and arrays and objects to `Json`.
pub fn SqlValue::from_json(json : Json) -> SqlValue {
  match json {
    Null => Null
    True => Bool(true)
    False => Bool(false)
    Number(d, ..) =>
      if d == d.floor() && d.abs() <= max_safe_integer.to_double() {
        Int(d.to_int64())
      } else {
        Double(d)
      }
    String(s) => Text(s)
    Array(_) | Object(_) => Json(json)
  }
}

///|
/// Whether this value is `Null`.
pub fn SqlValue::is_null(self : SqlValue) -> Bool {
  self is Null
}

///|
/// Effect `primitiveKind`: the kind name of this value (`"null"`, `"boolean"`,
/// `"number"`, `"bigint"`, `"string"`, `"Uint8Array"`, `"Date"`, `"json"` or `"array"`).
pub fn primitive_kind(value : SqlValue) -> String {
  match value {
    Null => "null"
    Bool(_) => "boolean"
    Int(_) | Double(_) => "number"
    Numeric(_) => "bigint"
    Text(_) | Uuid(_) => "string"
    Bytes(_) => "Uint8Array"
    Date(_) | Time(_) | Timestamp(_) | Timestamptz(_) => "Date"
    Json(_) => "json"
    Array(_) => "array"
  }
}

///|
/// The JSON view of this value, as handed to Schema decoders: integers within ±2^53
/// are numbers and larger ones strings, non-finite doubles are `"NaN"` /
/// `"Infinity"` / `"-Infinity"`, `Numeric` and `Uuid` are strings, `Bytes` is
/// standard padded base64, and temporal values are ISO 8601 strings
/// (`YYYY-MM-DD`, `HH:MM:SS[.ffffff]`, `YYYY-MM-DDTHH:MM:SS[.ffffff]`, with a `Z`
/// suffix for `Timestamptz`).
pub fn SqlValue::to_json(self : SqlValue) -> Json {
  match self {
    Null => Json::null()
    Bool(b) => Json::boolean(b)
    Int(i) =>
      if i.abs() <= max_safe_integer {
        Json::number(i.to_double())
      } else {
        Json::string(i.to_string())
      }
    Double(d) =>
      if d.is_nan() {
        Json::string("NaN")
      } else if d.is_pos_inf() {
        Json::string("Infinity")
      } else if d.is_neg_inf() {
        Json::string("-Infinity")
      } else {
        Json::number(d)
      }
    Numeric(s) | Text(s) | Uuid(s) => Json::string(s)
    Bytes(b) => Json::string(@base64.encode(b[:]))
    Json(j) => j
    Date(d) => Json::string(format_date(d))
    Time(t) => Json::string(format_time(t))
    Timestamp(t) => Json::string(format_timestamp(t, false))
    Timestamptz(t) => Json::string(format_timestamp(t, true))
    Array(xs) => Json::array(xs.map(x => x.to_json()))
  }
}

///|
fn pad_int(n : Int64, width : Int32) -> String {
  let s = n.abs().to_string()
  let pad = if s.length() < width { "0".repeat(width - s.length()) } else { "" }
  (if n < 0L { "-" } else { "" }) + pad + s
}

///|
/// Days since 1970-01-01 to (year, month, day) in the proleptic Gregorian calendar.
fn civil_from_days(days : Int64) -> (Int64, Int32, Int32) {
  let z = days + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = doy - (153L * mp + 2L) / 5L + 1L
  let m = if mp < 10L { mp + 3L } else { mp - 9L }
  (if m <= 2L { y + 1L } else { y }, m.to_int(), d.to_int())
}

///|
/// (year, month, day) to days since 1970-01-01; `None` for an invalid date.
fn days_from_civil(y0 : Int64, m : Int32, d : Int32) -> Int64? {
  if m < 1 || m > 12 || d < 1 {
    return None
  }
  let leap = (y0 % 4L == 0L && y0 % 100L != 0L) || y0 % 400L == 0L
  let mdays = [
    31,
    if leap {
      29
    } else {
      28
    },
    31,
    30,
    31,
    30,
    31,
    31,
    30,
    31,
    30,
    31,
  ]
  if d > mdays[m - 1] {
    return None
  }
  let y = if m <= 2 { y0 - 1L } else { y0 }
  let era = (if y >= 0L { y } else { y - 399L }) / 400L
  let yoe = y - era * 400L
  let mm = m.to_int64()
  let doy = (153L * (if mm > 2L { mm - 3L } else { mm + 9L }) + 2L) / 5L +
    d.to_int64() -
    1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  Some(era * 146097L + doe - 719468L)
}

///|
/// (date text without era, is BC) of a day count; year 0 renders as 1 BC.
fn ymd_parts(days : Int64) -> (String, Bool) {
  let (y, m, d) = civil_from_days(days)
  let bc = y <= 0L
  let year = if bc { 1L - y } else { y }
  (
    pad_int(year, 4) +
    "-" +
    pad_int(m.to_int64(), 2) +
    "-" +
    pad_int(d.to_int64(), 2),
    bc,
  )
}

///|
/// ISO date text of a day count since 1970-01-01 (`"infinity"` / `"-infinity"` at the
/// `Int` limits; years before 1 render with a ` BC` suffix as PostgreSQL does).
pub fn format_date(days : Int32) -> String {
  if days == 2147483647 {
    "infinity"
  } else if days == -2147483648 {
    "-infinity"
  } else {
    let (text, bc) = ymd_parts(days.to_int64())
    if bc {
      text + " BC"
    } else {
      text
    }
  }
}

///|
/// `HH:MM:SS[.ffffff]` text of microseconds since midnight (trailing zero digits of
/// the fraction are dropped, as PostgreSQL does).
pub fn format_time(micros : Int64) -> String {
  let secs = micros / 1000000L
  let frac = micros % 1000000L
  let h = secs / 3600L
  let mi = secs % 3600L / 60L
  let s = secs % 60L
  let base = pad_int(h, 2) + ":" + pad_int(mi, 2) + ":" + pad_int(s, 2)
  if frac == 0L {
    base
  } else {
    let f = pad_int(frac, 6)
    let mut end = f.length()
    while end > 0 && f.code_unit_at(end - 1) == '0' {
      end -= 1
    }
    base + "." + f.clamped_view(end~).to_owned()
  }
}

///|
/// ISO 8601 text of microseconds since the Unix epoch, with a `Z` suffix when `utc`
/// (`"infinity"` / `"-infinity"` at the `Int64` limits).
pub fn format_timestamp(micros : Int64, utc : Bool) -> String {
  if micros == 9223372036854775807L {
    return "infinity"
  } else if micros == -9223372036854775808L {
    return "-infinity"
  }
  let day_micros = 86400000000L
  let mut days = micros / day_micros
  let mut rem = micros % day_micros
  if rem < 0L {
    rem += day_micros
    days -= 1L
  }
  let (date, bc) = ymd_parts(days)
  date +
  "T" +
  format_time(rem) +
  (if utc { "Z" } else { "" }) +
  (if bc { " BC" } else { "" })
}

///|
fn parse_digits(s : StringView) -> Int64? {
  if s.length() == 0 || s.length() > 18 {
    return None
  }
  let mut n = 0L
  for c in s {
    guard c >= '0' && c <= '9' else { return None }
    n = n * 10L + (c.to_int() - '0'.to_int()).to_int64()
  }
  Some(n)
}

///|
/// Parses `YYYY-MM-DD` (optionally followed by ` BC`) into days since 1970-01-01.
pub fn parse_date(text : StringView) -> Int32? {
  let s = text.to_owned()
  if s == "infinity" {
    return Some(2147483647)
  } else if s == "-infinity" {
    return Some(-2147483648)
  }
  let (body, bc) = if s.has_suffix(" BC") {
    (s.clamped_view(end=s.length() - 3).to_owned(), true)
  } else {
    (s, false)
  }
  let parts = body.split("-").collect()
  guard parts.length() == 3 else { return None }
  guard parse_digits(parts[0]) is Some(yy) &&
    parse_digits(parts[1]) is Some(mm) &&
    parse_digits(parts[2]) is Some(dd) else {
    return None
  }
  let year = if bc { 1L - yy } else { yy }
  match days_from_civil(year, mm.to_int(), dd.to_int()) {
    Some(days) => Some(days.to_int())
    None => None
  }
}

///|
/// Parses `HH:MM:SS[.ffffff]` into microseconds since midnight.
pub fn parse_time(text : StringView) -> Int64? {
  let s = text.to_owned()
  let (hms, frac) = match s.find(".") {
    Some(i) =>
      (s.clamped_view(end=i).to_owned(), s.clamped_view(start=i + 1).to_owned())
    None => (s, "")
  }
  let parts = hms.split(":").collect()
  guard parts.length() == 3 else { return None }
  guard parse_digits(parts[0]) is Some(h) &&
    parse_digits(parts[1]) is Some(mi) &&
    parse_digits(parts[2]) is Some(sec) else {
    return None
  }
  guard h <= 24L && mi < 60L && sec <= 60L else { return None }
  let mut micros = 0L
  if frac.length() > 0 {
    guard frac.length() <= 6 && parse_digits(frac) is Some(f) else {
      return None
    }
    micros = f
    for _ in frac.length()..<6 {
      micros = micros * 10L
    }
  }
  Some(((h * 60L + mi) * 60L + sec) * 1000000L + micros)
}

///|
/// Parses an ISO 8601 / PostgreSQL timestamp (`YYYY-MM-DD[T| ]HH:MM:SS[.ffffff]`, an
/// optional `Z` or `±HH[:MM[:SS]]` offset, and an optional ` BC` suffix) into
/// microseconds since the Unix epoch, normalized to UTC when an offset is present.
pub fn parse_timestamp(text : StringView) -> Int64? {
  let s0 = text.to_owned()
  if s0 == "infinity" {
    return Some(9223372036854775807L)
  } else if s0 == "-infinity" {
    return Some(-9223372036854775808L)
  }
  let (s, bc) = if s0.has_suffix(" BC") {
    (s0.clamped_view(end=s0.length() - 3).to_owned(), true)
  } else {
    (s0, false)
  }
  guard s.length() >= 10 else { return None }
  let date_text = s.clamped_view(end=10).to_owned()
  guard parse_date(date_text + (if bc { " BC" } else { "" })) is Some(days) else {
    return None
  }
  if s.length() == 10 {
    return Some(days.to_int64() * 86400000000L)
  }
  let sep = s.code_unit_at(10)
  guard sep == 'T' || sep == ' ' else { return None }
  let rest = s.clamped_view(start=11).to_owned()
  let mut zone_at = rest.length()
  for i in 0..<rest.length() {
    let c = rest.code_unit_at(i)
    if c == 'Z' || c == '+' || c == '-' {
      zone_at = i
      break
    }
  }
  guard parse_time(rest.clamped_view(end=zone_at)) is Some(t) else {
    return None
  }
  let mut offset_secs = 0L
  if zone_at < rest.length() {
    let zone = rest.clamped_view(start=zone_at).to_owned()
    if zone != "Z" {
      let sign = if zone.code_unit_at(0) == '-' { -1L } else { 1L }
      let parts = zone.clamped_view(start=1).to_owned().split(":").collect()
      guard parts.length() >= 1 && parts.length() <= 3 else { return None }
      let mut secs = 0L
      let mults = [3600L, 60L, 1L]
      for i, p in parts {
        guard parse_digits(p) is Some(v) else { return None }
        secs += v * mults[i]
      }
      offset_secs = sign * secs
    }
  }
  Some(days.to_int64() * 86400000000L + t - offset_secs * 1000000L)
}

///|
/// A result column: its name and the driver's type identifier (a PostgreSQL type
/// OID, or 0 when the driver has none).
#derive(Eq, @debug.Debug)
pub(all) struct Column {
  name : String
  type_id : Int32
}

///|
/// One result row. Rows of one result share their column-name array.
pub struct Row {
  priv columns : Array[String]
  priv values : Array[SqlValue]
}

///|
/// Builds a row from column names and values (both copied).
pub fn Row::make(
  columns : ArrayView[String],
  values : ArrayView[SqlValue],
) -> Row {
  { columns: columns.to_owned(), values: values.to_owned(), }
}

///|
/// Builds a row from `(column, value)` pairs.
pub fn Row::from_pairs(pairs : ArrayView[(String, SqlValue)]) -> Row {
  { columns: pairs.map(p => p.0), values: pairs.map(p => p.1), }
}

///|
fn Row::shared(columns : Array[String], values : Array[SqlValue]) -> Row {
  { columns, values, }
}

///|
/// Column names of this row.
pub fn Row::columns(self : Row) -> Array[String] {
  self.columns
}

///|
/// Values of this row, in column order.
pub fn Row::values(self : Row) -> Array[SqlValue] {
  self.values
}

///|
/// Number of values in this row.
pub fn Row::length(self : Row) -> Int32 {
  self.values.length()
}

///|
fn Row::width(self : Row) -> Int32 {
  if self.columns.length() < self.values.length() {
    self.columns.length()
  } else {
    self.values.length()
  }
}

///|
/// The value at column position `index`, if any.
pub fn Row::at(self : Row, index : Int32) -> SqlValue? {
  if index >= 0 && index < self.values.length() {
    Some(self.values[index])
  } else {
    None
  }
}

///|
/// The value of the last column named `name` (a later duplicate name wins, as in a
/// JavaScript row object).
pub fn Row::get(self : Row, name : StringView) -> SqlValue? {
  for i = self.width() - 1; i >= 0; i = i - 1 {
    if name == self.columns[i][:] {
      return Some(self.values[i])
    }
  }
  None
}

///|
/// `(column, value)` pairs of this row.
pub fn Row::to_pairs(self : Row) -> Array[(String, SqlValue)] {
  Array::makei(self.width(), i => (self.columns[i], self.values[i]))
}

///|
/// The row as a JSON object (column name to `SqlValue::to_json`), the input Schema
/// decoders see.
pub fn Row::to_json(self : Row) -> Json {
  let obj : Map[String, Json] = Map([])
  for pair in self.to_pairs() {
    obj[pair.0] = pair.1.to_json()
  }
  Json::object(obj)
}

///|
/// A copy of this row with column names mapped through `f`.
pub fn Row::rename(self : Row, f : (String) -> String) -> Row {
  { columns: self.columns.map(f), values: self.values, }
}

///|
pub impl Eq for Row with fn equal(self, other) {
  self.to_pairs() == other.to_pairs()
}

///|
pub impl Show for Row with fn output(self, logger) {
  logger.write_string(self.to_json().stringify())
}

///|
/// The complete outcome of one statement: its command tag (`"SELECT"`, `"INSERT"`, ...),
/// the affected-row count the server reported, the result columns, and the rows.
pub(all) struct SqlResult {
  command : String
  rows_affected : Int64
  columns : Array[Column]
  rows : Array[Row]
}

///|
/// A result with no rows or columns.
pub fn SqlResult::empty(
  command~ : String = "",
  rows_affected~ : Int64 = 0L,
) -> SqlResult {
  { command, rows_affected, columns: [], rows: [], }
}

///|
/// The rows as arrays of values (Effect `executeValues`).
pub fn SqlResult::values(self : SqlResult) -> Array[Array[SqlValue]] {
  self.rows.map(r => r.values)
}

///|
/// Builds rows sharing one column array from value arrays.
pub fn rows_of(
  columns : ArrayView[String],
  values : ArrayView[Array[SqlValue]],
) -> Array[Row] {
  let cols = columns.to_owned()
  values.map(v => Row::shared(cols, v))
}

///|
pub extend SqlValue with Show::{output, to_string}

///|
pub extend Row with Show::{output, to_string}
