/// - **Overlay**: builder-values — Immutable case-insensitive HTTP Headers, Link, Retry-After, and HTTP date helpers.

///|
/// Immutable, case-insensitive HTTP header collection (Effect Headers).
/// Names are stored lower-cased; every update returns a new value.
pub struct Headers {
  priv entries : Array[(String, String)]
}

///|
/// Headers with no entries.
pub fn Headers::empty() -> Headers {
  { entries: [], }
}

///|
/// Build headers from name/value pairs. Names are lower-cased and repeated
/// names are joined with ", " in input order.
pub fn Headers::from_input(input : ArrayView[(String, String)]) -> Headers {
  let entries : Array[(String, String)] = []
  for pair in input {
    let key = js_to_lower_case(pair.0)
    match find_entry(entries, key) {
      Some(i) => entries[i] = (key, "\{entries[i].1}, \{pair.1}")
      None => entries.push((key, pair.1))
    }
  }
  { entries, }
}

///|
fn find_entry(entries : Array[(String, String)], key : String) -> Int32? {
  for i = 0; i < entries.length(); i = i + 1 {
    if entries[i].0 == key {
      return Some(i)
    }
  }
  None
}

///|
/// Whether a header named key (any case) is present.
pub fn Headers::has(self : Headers, key : String) -> Bool {
  find_entry(self.entries, js_to_lower_case(key)) is Some(_)
}

///|
/// Value of the header named key (any case).
pub fn Headers::get(self : Headers, key : String) -> String? {
  match find_entry(self.entries, js_to_lower_case(key)) {
    Some(i) => Some(self.entries[i].1)
    None => None
  }
}

///|
/// Replace (or add) the header named key.
pub fn Headers::set(self : Headers, key : String, value : String) -> Headers {
  let key = js_to_lower_case(key)
  let entries = self.entries.copy()
  match find_entry(entries, key) {
    Some(i) => entries[i] = (key, value)
    None => entries.push((key, value))
  }
  { entries, }
}

///|
/// Append value to the header named key, joining with ", " when it already
/// exists. An empty value leaves the headers unchanged.
pub fn Headers::append(self : Headers, key : String, value : String) -> Headers {
  if value == "" {
    return self
  }
  let key = js_to_lower_case(key)
  let entries = self.entries.copy()
  match find_entry(entries, key) {
    Some(i) => entries[i] = (key, "\{entries[i].1}, \{value}")
    None => entries.push((key, value))
  }
  { entries, }
}

///|
/// Set every pair of input, replacing existing headers of the same name.
pub fn Headers::set_all(
  self : Headers,
  input : ArrayView[(String, String)],
) -> Headers {
  self.merge(Headers::from_input(input))
}

///|
/// Right-biased merge: entries of other replace entries of self.
pub fn Headers::merge(self : Headers, other : Headers) -> Headers {
  let entries = self.entries.copy()
  for pair in other.entries {
    match find_entry(entries, pair.0) {
      Some(i) => entries[i] = pair
      None => entries.push(pair)
    }
  }
  { entries, }
}

///|
/// Remove the header named key (any case).
pub fn Headers::remove(self : Headers, key : String) -> Headers {
  let key = js_to_lower_case(key)
  { entries: self.entries.filter(e => e.0 != key), }
}

///|
/// Remove every header whose name is listed in keys.
pub fn Headers::remove_many(
  self : Headers,
  keys : ArrayView[String],
) -> Headers {
  let mut out = self
  for key in keys {
    out = out.remove(key)
  }
  out
}

///|
/// Number of distinct header names.
pub fn Headers::size(self : Headers) -> Int32 {
  self.entries.length()
}

///|
/// Whether there are no headers.
pub fn Headers::is_empty(self : Headers) -> Bool {
  self.entries.is_empty()
}

///|
/// Lower-cased name/value pairs in insertion order.
pub fn Headers::to_array(self : Headers) -> Array[(String, String)] {
  self.entries.copy()
}

///|
/// Iterate over lower-cased name/value pairs in insertion order.
pub fn Headers::iter(self : Headers) -> Iter[(String, String)] {
  self.entries.iter()
}

///|
/// Header names that are redacted by default when headers are logged.
pub fn Headers::default_redacted_names() -> Array[String] {
  ["authorization", "cookie", "set-cookie", "x-api-key"]
}

///|
/// Whether name equals (ignoring ASCII case) one of patterns.
pub fn Headers::is_redacted_name(
  name : String,
  patterns : ArrayView[String],
) -> Bool {
  let lower = js_to_lower_case(name)
  for p in patterns {
    if js_to_lower_case(p) == lower {
      return true
    }
  }
  false
}

///|
/// Copy of the headers where the value of every header listed in names
/// (default: default_redacted_names) is replaced by "<redacted>".
pub fn Headers::redact(self : Headers, names? : ArrayView[String]) -> Headers {
  let defaults = Headers::default_redacted_names()
  let names = match names {
    Some(n) => n
    None => defaults[:]
  }
  {
    entries: self.entries.map(e => {
      if Headers::is_redacted_name(e.0, names) {
        (e.0, "<redacted>")
      } else {
        e
      }
    }),
  }
}

///|
pub impl Eq for Headers with fn equal(self, other) {
  if self.entries.length() != other.entries.length() {
    return false
  }
  for e in self.entries {
    match find_entry(other.entries, e.0) {
      Some(i) => if other.entries[i].1 != e.1 { return false }
      None => return false
    }
  }
  true
}

///|
pub impl Show for Headers with fn output(self, logger) {
  logger.write_string("Headers(")
  let red = self.redact()
  for i = 0; i < red.entries.length(); i = i + 1 {
    if i > 0 {
      logger.write_string(", ")
    }
    logger.write_string("\{red.entries[i].0}: \{red.entries[i].1}")
  }
  logger.write_string(")")
}

///|
pub extend Headers with Show::{output, to_string}

///|
pub impl @debug.Debug for Headers with fn to_repr(self) {
  @debug.Repr(self.entries)
}

///|
/// Failure to parse a structured header value.
#derive(Eq, @debug.Debug)
pub(all) suberror HeaderParseError {
  InvalidHttpDate(String)
  InvalidRetryAfter(String)
}

///|
let month_names : Array[String] = [
  "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
]

///|
let month_titles : Array[String] = [
  "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
]

///|
let day_titles : Array[String] = [
  "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed",
]

///|
fn month_index(name : String) -> Int32? {
  let lower = name.to_lower()
  for i = 0; i < 12; i = i + 1 {
    if month_names[i] == lower {
      return Some(i + 1)
    }
  }
  None
}

///|
/// `true` when `chars` has exactly the layout of `shape`: `D` is an ASCII digit, `A` an
/// ASCII letter, `_` a space or digit, a lowercase letter matches either case and any
/// other character matches itself (Effect's case-insensitive HTTP date regexes).
fn http_date_shape(chars : ArrayView[Char], shape : String) -> Bool {
  let pattern = shape.to_array()
  guard chars.length() == pattern.length() else { return false }
  for i, p in pattern {
    let c = chars[i]
    let ok = match p {
      'D' => c >= '0' && c <= '9'
      'A' => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
      '_' => c == ' ' || (c >= '0' && c <= '9')
      _ if p >= 'a' && p <= 'z' => c == p || c.to_int() == p.to_int() - 32
      _ => c == p
    }
    guard ok else { return false }
  }
  true
}

///|
/// The ASCII digits of `chars[from:to]` as a number (spaces are skipped).
fn http_date_number(chars : ArrayView[Char], from : Int32, to : Int32) -> Int32 {
  let mut n = 0
  for i in from..<to {
    let c = chars[i]
    if c != ' ' {
      n = n * 10 + (c.to_int() - '0'.to_int())
    }
  }
  n
}

///|
/// `chars[from:to]` lowercased (ASCII).
fn http_date_lower(chars : ArrayView[Char], from : Int32, to : Int32) -> String {
  let sb = StringBuilder()
  for i in from..<to {
    let c = chars[i]
    sb.write_char(
      if c >= 'A' && c <= 'Z' {
        (c.to_int() + 32).unsafe_to_char()
      } else {
        c
      },
    )
  }
  sb.to_string()
}

///|
let http_date_short_days : Array[String] = [
  "mon", "tue", "wed", "thu", "fri", "sat", "sun",
]

///|
let http_date_long_days : Array[String] = [
  "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
]

///|
/// Effect's `httpDateToMillis`: the IMF-fixdate (`Sun, 06 Nov 1994 08:49:37 GMT`), RFC 850
/// (`Sunday, 06-Nov-94 08:49:37 GMT`) and asctime (`Sun Nov  6 08:49:37 1994`) layouts with
/// exactly the separators shown (case-insensitive names), hours up to 23, minutes up to 59,
/// seconds up to 60 (a leap second reads as the next second), two-digit years pivoting at
/// 70, and impossible days such as 31 Feb rejected.
fn http_date_to_millis(input : String) -> Int64? {
  let chars = input.to_array()[:]
  let n = chars.length()
  // (day, month, year, hour, minute, second) start offsets and the year width.
  let layout : (Int32, Int32, Int32, Int32, Int32, Int32, Int32)? = if n >= 3 &&
    http_date_short_days.contains(http_date_lower(chars, 0, 3)) &&
    http_date_shape(chars[3:], ", DD AAA DDDD DD:DD:DD gmt") {
    Some((5, 8, 12, 17, 20, 23, 4))
  } else if n >= 3 &&
    http_date_short_days.contains(http_date_lower(chars, 0, 3)) &&
    http_date_shape(chars[3:], " AAA _D DD:DD:DD DDDD") {
    Some((8, 4, 20, 11, 14, 17, 4))
  } else {
    match chars.search(',') {
      Some(comma) if http_date_long_days.contains(
          http_date_lower(chars, 0, comma),
        ) &&
        http_date_shape(chars[comma:], ", DD-AAA-DD DD:DD:DD gmt") =>
        Some(
          (
            comma + 2,
            comma + 5,
            comma + 9,
            comma + 12,
            comma + 15,
            comma + 18,
            2,
          ),
        )
      _ => None
    }
  }
  guard layout is Some((d_at, m_at, y_at, h_at, min_at, s_at, y_len)) else {
    return None
  }
  guard month_index(http_date_lower(chars, m_at, m_at + 3)) is Some(month) else {
    return None
  }
  let day = http_date_number(chars, d_at, d_at + 2)
  let h = http_date_number(chars, h_at, h_at + 2)
  let m = http_date_number(chars, min_at, min_at + 2)
  let s = http_date_number(chars, s_at, s_at + 2)
  guard h <= 23 && m <= 59 && s <= 60 else { return None }
  let year0 = http_date_number(chars, y_at, y_at + y_len)
  let year = if y_len == 2 {
    year0 + (if year0 < 70 { 2000 } else { 1900 })
  } else {
    year0
  }
  let days = days_from_civil(year, month, day)
  // reject impossible days such as 31 Feb
  if civil_from_days(days) != (year, month, day) {
    return None
  }
  Some(days * 86400000L + ((h * 60 + m) * 60 + s).to_int64() * 1000L)
}

///|
/// Parse an HTTP date (IMF-fixdate, RFC 850 or asctime form, RFC 9110 5.6.7)
/// into epoch milliseconds.
pub fn Headers::parse_http_date(input : String) -> Int64 raise HeaderParseError {
  match http_date_to_millis(trim_str(input)) {
    Some(ms) => ms
    None => raise InvalidHttpDate(input)
  }
}

///|
/// Format epoch milliseconds as an IMF-fixdate, e.g. "Sun, 06 Nov 1994 08:49:37 GMT".
pub fn Headers::format_http_date(epoch_ms : Int64) -> String {
  let days = floor_div(epoch_ms, 86400000L)
  let rem = ((epoch_ms - days * 86400000L) / 1000L).to_int()
  let (y, m, d) = civil_from_days(days)
  let dow = ((days % 7L + 7L) % 7L).to_int()
  let year = y.to_string().pad_start(4, '0')
  "\{day_titles[dow]}, \{pad2(d)} \{month_titles[m - 1]} \{year} \{pad2(rem / 3600)}:\{pad2(rem % 3600 / 60)}:\{pad2(rem % 60)} GMT"
}

///|
/// A parsed Retry-After header: a relative delay or an absolute instant.
#derive(Eq, @debug.Debug)
pub(all) enum RetryAfter {
  /// Wait for a duration.
  Delay(@Concurrent.Duration)
  /// Wait until an instant (epoch milliseconds).
  At(Int64)
}

///|
/// Retry-After value for a relative delay; negative durations clamp to zero.
pub fn[D : @Concurrent.ToDuration] Headers::retry_after_duration(
  delay : D,
) -> RetryAfter {
  let d = delay.to_duration()
  match d.to_millis() {
    Some(ms) if ms < 0L => Delay(@Concurrent.Duration::zero())
    _ => Delay(d)
  }
}

///|
/// Retry-After value for an absolute instant (epoch milliseconds).
pub fn Headers::retry_after_date_time(epoch_ms : Int64) -> RetryAfter {
  At(epoch_ms)
}

///|
/// Parse a Retry-After header value: whole seconds or an HTTP date (RFC 9110 10.2.3).
pub fn Headers::parse_retry_after(
  input : String,
) -> RetryAfter raise HeaderParseError {
  let trimmed = trim_str(input)
  match parse_digits(trimmed) {
    Some(seconds) => Delay(@Concurrent.Duration::seconds(seconds))
    None =>
      match http_date_to_millis(trimmed) {
        Some(ms) => At(ms)
        None => raise InvalidRetryAfter(input)
      }
  }
}

///|
/// Format a Retry-After value: delays round up to whole seconds, instants
/// format as an HTTP date.
pub fn Headers::format_retry_after(value : RetryAfter) -> String {
  match value {
    Delay(d) =>
      match d.to_millis() {
        Some(ms) => ((ms + 999L) / 1000L).to_string()
        None => "0"
      }
    At(ms) => Headers::format_http_date(ms)
  }
}

///|
/// Delay to wait for a Retry-After value, relative to now_ms (never negative).
pub fn Headers::retry_after_delay(
  value : RetryAfter,
  now_ms : Int64,
) -> @Concurrent.Duration {
  match value {
    Delay(d) => d
    At(ms) =>
      @Concurrent.Duration::millis(if ms > now_ms { ms - now_ms } else { 0L })
  }
}

///|
/// One entry of a Link header (RFC 8288).
#derive(Eq, @debug.Debug)
pub(all) struct Link {
  target : String
  rel : Array[String]
  params : Array[(String, String)]
}

///|
fn is_link_ws(chars : Array[Char], i : Int32) -> Bool {
  i < chars.length() && (chars[i] == ' ' || chars[i] == '\t')
}

///|
fn char_is(chars : Array[Char], i : Int32, c : Char) -> Bool {
  i < chars.length() && chars[i] == c
}

///|
/// Decode an RFC 8187 ext-value (UTF-8''percent-encoded); None when unsupported.
fn decode_ext_value(value : String) -> String? {
  let chars = value.to_array()
  let first = index_of_char(chars, '\'', 0)
  if first < 0 {
    return None
  }
  let second = index_of_char(chars, '\'', first + 1)
  if second < 0 || slice_chars(chars, 0, first).to_lower() != "utf-8" {
    return None
  }
  percent_decode(slice_chars(chars, second + 1, chars.length()))
}

///|
/// Parse a Link header value. Malformed trailing input is ignored; the rel
/// parameter is split into lower-cased relation types and removed from params.
pub fn Headers::parse_link(input : String) -> Array[Link] {
  let links : Array[Link] = []
  let chars = input.to_array()
  let n = chars.length()
  let mut i = 0
  while true {
    while is_link_ws(chars, i) || char_is(chars, i, ',') {
      i = i + 1
    }
    if !char_is(chars, i, '<') {
      break
    }
    let end = index_of_char(chars, '>', i + 1)
    if end < 0 {
      break
    }
    let target = slice_chars(chars, i + 1, end)
    i = end + 1
    let plain : Array[(String, String)] = []
    let extended : Array[(String, String?)] = []
    while true {
      while is_link_ws(chars, i) {
        i = i + 1
      }
      if !char_is(chars, i, ';') {
        break
      }
      i = i + 1
      while is_link_ws(chars, i) {
        i = i + 1
      }
      let name_start = i
      while i < n &&
            chars[i] != '=' &&
            chars[i] != ';' &&
            chars[i] != ',' &&
            !is_link_ws(chars, i) {
        i = i + 1
      }
      let name = slice_chars(chars, name_start, i).to_lower()
      while is_link_ws(chars, i) {
        i = i + 1
      }
      let mut value = ""
      if char_is(chars, i, '=') {
        i = i + 1
        while is_link_ws(chars, i) {
          i = i + 1
        }
        if char_is(chars, i, '"') {
          i = i + 1
          let sb = StringBuilder()
          while i < n && chars[i] != '"' {
            if chars[i] == '\\' {
              i = i + 1
            }
            if i < n {
              sb.write_char(chars[i])
            }
            i = i + 1
          }
          i = i + 1
          value = sb.to_string()
        } else {
          let value_start = i
          while i < n && chars[i] != ';' && chars[i] != ',' {
            i = i + 1
          }
          value = slice_chars(chars, value_start, i).trim().to_owned()
        }
      }
      if name.length() > 1 && name.has_suffix("*") {
        let base = sub(name, 0, name.length() - 1)
        if !extended.iter().any(e => e.0 == base) {
          extended.push((base, decode_ext_value(value)))
        }
      } else if name != "" && !plain.iter().any(e => e.0 == name) {
        plain.push((name, value))
      }
    }
    // rel is read before extended params are merged so rel* cannot set it
    let mut rel : Array[String] = []
    for p in plain {
      if p.0 == "rel" {
        rel = p.1
          .to_lower()
          .replace_all(old="\t", new=" ")
          .split(" ")
          .map(s => s.to_owned())
          .filter(s => s != "")
          .collect()
      }
    }
    for e in extended {
      if e.1 is Some(decoded) {
        match find_entry(plain, e.0) {
          Some(k) => plain[k] = (e.0, decoded)
          None => plain.push((e.0, decoded))
        }
      }
    }
    links.push({ target, rel, params: plain.filter(p => p.0 != "rel"), })
  }
  links
}

///|
fn is_quotable(value : String) -> Bool {
  for c in value {
    let i = c.to_int()
    if !(i == 9 || (i >= 0x20 && i <= 0x7e)) {
      return false
    }
  }
  true
}

///|
fn format_link_param(name : String, value : String) -> String {
  if value == "" {
    return name
  }
  if is_quotable(value) {
    let escaped = value
      .replace_all(old="\\", new="\\\\")
      .replace_all(old="\"", new="\\\"")
    return "\{name}=\"\{escaped}\""
  }
  "\{name}*=UTF-8''\{percent_encode(value, "-_.!~")}"
}

///|
/// Format links as a Link header value. Relation types are quoted and joined
/// by spaces; values outside printable ASCII use the RFC 8187 extended form.
pub fn Headers::format_link(links : ArrayView[Link]) -> String {
  let parts : Array[String] = []
  for link in links {
    let sb = StringBuilder()
    sb.write_string("<\{link.target}>")
    if link.rel.length() > 0 {
      let rels = link.rel.map(r => {
        percent_encode(r, "!#$%&'()*+,-./:;<=>?@[]^_`{|}~")
      })
      sb.write_string("; rel=\"\{rels.join(" ")}\"")
    }
    for p in link.params {
      if p.0.to_lower() != "rel" {
        sb.write_string("; \{format_link_param(p.0, p.1)}")
      }
    }
    parts.push(sb.to_string())
  }
  parts.join(", ")
}
