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
    let key = pair.0.to_lower()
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
  find_entry(self.entries, key.to_lower()) is Some(_)
}

///|
/// Value of the header named key (any case).
pub fn Headers::get(self : Headers, key : String) -> String? {
  match find_entry(self.entries, key.to_lower()) {
    Some(i) => Some(self.entries[i].1)
    None => None
  }
}

///|
/// Replace (or add) the header named key.
pub fn Headers::set(self : Headers, key : String, value : String) -> Headers {
  let key = key.to_lower()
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
  let key = key.to_lower()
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
  let key = key.to_lower()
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
  let lower = name.to_lower()
  for p in patterns {
    if p.to_lower() == lower {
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
fn small_int(s : String) -> Int32? {
  match parse_digits(trim_str(s)) {
    Some(n) => Some(n.to_int())
    None => None
  }
}

///|
fn parse_clock(s : String) -> (Int32, Int32, Int32)? {
  let parts = split_str(s, ":")
  if parts.length() != 3 {
    return None
  }
  match (small_int(parts[0]), small_int(parts[1]), small_int(parts[2])) {
    (Some(h), Some(m), Some(sec)) =>
      if parts[0].length() != 2 ||
        parts[1].length() != 2 ||
        parts[2].length() != 2 ||
        h > 23 ||
        m > 59 ||
        sec > 60 {
        None
      } else {
        Some((h, m, sec))
      }
    _ => None
  }
}

///|
fn http_date_to_millis(input : String) -> Int64? {
  let tokens = input
    .replace_all(old=",", new=" ")
    .split(" ")
    .map(p => p.to_owned())
    .filter(p => p != "")
    .collect()
  // (day, month, year, clock) extracted from the three RFC 9110 forms
  let fields : (String, String, String, String) = if tokens.length() == 6 &&
    tokens[5].to_lower() == "gmt" {
    // Sun, 06 Nov 1994 08:49:37 GMT
    if tokens[1].length() != 2 || tokens[3].length() != 4 {
      return None
    }
    (tokens[1], tokens[2], tokens[3], tokens[4])
  } else if tokens.length() == 4 && tokens[3].to_lower() == "gmt" {
    // Sunday, 06-Nov-94 08:49:37 GMT
    let dmy = tokens[1].split("-").map(p => p.to_owned()).collect()
    if dmy.length() != 3 || dmy[0].length() != 2 || dmy[2].length() != 2 {
      return None
    }
    (dmy[0], dmy[1], dmy[2], tokens[2])
  } else if tokens.length() == 5 {
    // Sun Nov  6 08:49:37 1994
    if tokens[4].length() != 4 {
      return None
    }
    (tokens[2], tokens[1], tokens[4], tokens[3])
  } else {
    return None
  }
  let (day_s, month_s, year_s, clock_s) = fields
  guard month_index(month_s) is Some(month) else { return None }
  guard small_int(day_s) is Some(day) else { return None }
  guard small_int(year_s) is Some(year0) else { return None }
  guard parse_clock(clock_s) is Some((h, m, s)) else { return None }
  let year = if year_s.length() == 2 {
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
