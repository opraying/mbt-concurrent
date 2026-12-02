/// - **Overlay**: builder-values — Internal percent-encoding, RFC 1123 date, and string helpers.

///|
/// Lower-case hexadecimal digits used by percent-encoding helpers.
let hex_upper : String = "0123456789ABCDEF"

///|
fn hex_value(c : Char) -> Int32? {
  let i = c.to_int()
  if i >= 48 && i <= 57 {
    Some(i - 48)
  } else if i >= 65 && i <= 70 {
    Some(i - 55)
  } else if i >= 97 && i <= 102 {
    Some(i - 87)
  } else {
    None
  }
}

///|
fn is_alnum(c : Char) -> Bool {
  c.is_ascii_alphabetic() || c.is_ascii_digit()
}

///|
/// Percent-encode `s` as UTF-8, keeping ASCII alphanumerics and every char of `keep`.
/// With `plus_space`, spaces become `+` (application/x-www-form-urlencoded).
fn percent_encode(
  s : String,
  keep : String,
  plus_space~ : Bool = false,
) -> String {
  let sb = StringBuilder()
  for c in s {
    if is_alnum(c) || keep.contains_char(c) {
      sb.write_char(c)
    } else if plus_space && c == ' ' {
      sb.write_char('+')
    } else {
      let bytes = @utf8.encode(c.to_string())
      for b in bytes {
        let v = b.to_int()
        sb.write_char('%')
        sb.write_char(hex_upper.to_array()[v / 16])
        sb.write_char(hex_upper.to_array()[v % 16])
      }
    }
  }
  sb.to_string()
}

///|
/// `encodeURIComponent` equivalent.
fn encode_uri_component(s : String) -> String {
  percent_encode(s, "-_.!~*'()")
}

///|
/// `URLSearchParams` serialisation of one key or value.
fn form_encode(s : String) -> String {
  percent_encode(s, "*-._", plus_space=true)
}

///|
/// Decode percent-escapes as UTF-8. Returns `None` on a malformed escape or invalid UTF-8.
fn percent_decode(s : String, plus_space~ : Bool = false) -> String? {
  if !s.contains_char('%') && !(plus_space && s.contains_char('+')) {
    return Some(s)
  }
  let chars = s.to_array()
  let out : Array[Byte] = []
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '%' {
      if i + 2 >= chars.length() {
        return None
      }
      match (hex_value(chars[i + 1]), hex_value(chars[i + 2])) {
        (Some(h), Some(l)) => out.push((h * 16 + l).to_byte())
        _ => return None
      }
      i = i + 3
    } else {
      if plus_space && c == '+' {
        out.push(b' ')
      } else {
        for b in @utf8.encode(c.to_string()) {
          out.push(b)
        }
      }
      i = i + 1
    }
  }
  Some(@utf8.decode(Bytes::from_array(out[:])) catch { _ => return None })
}

///|
/// Lenient variant of `percent_decode`: returns the input unchanged when it is malformed.
fn percent_decode_or_self(s : String, plus_space~ : Bool = false) -> String {
  match percent_decode(s, plus_space~) {
    Some(v) => v
    None => s
  }
}

///|
/// Parse a non-empty run of ASCII digits (no sign, no overflow past Int64).
fn parse_digits(s : String) -> Int64? {
  if s.is_empty() || s.length() > 18 {
    return None
  }
  let mut n = 0L
  for c in s {
    if !c.is_ascii_digit() {
      return None
    }
    n = n * 10L + (c.to_int() - 48).to_int64()
  }
  Some(n)
}

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0\{n}"
  } else {
    n.to_string()
  }
}

///|
/// Index of the first `c` in `chars` at or after `from`, or -1.
fn index_of_char(chars : Array[Char], c : Char, from : Int32) -> Int32 {
  for i = from; i < chars.length(); i = i + 1 {
    if chars[i] == c {
      return i
    }
  }
  -1
}

///|
fn slice_chars(chars : Array[Char], start : Int32, end : Int32) -> String {
  if start >= end {
    ""
  } else {
    String::from_array(chars[start:end])
  }
}

///|
/// Days since 1970-01-01 for a proleptic Gregorian civil date.
fn days_from_civil(y : Int32, m : Int32, d : Int32) -> Int64 {
  let y = if m <= 2 { y - 1 } else { y }
  let era = (if y >= 0 { y } else { y - 399 }) / 400
  let yoe = y - era * 400
  let mp = (m + 9) % 12
  let doy = (153 * mp + 2) / 5 + d - 1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  era.to_int64() * 146097L + doe.to_int64() - 719468L
}

///|
/// Inverse of `days_from_civil`: (year, month 1..12, day 1..31).
fn civil_from_days(z : Int64) -> (Int32, Int32, Int32) {
  let z = z + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = (z - era * 146097L).to_int()
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y = yoe + era.to_int() * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let m = if mp < 10 { mp + 3 } else { mp - 9 }
  (if m <= 2 { y + 1 } else { y }, m, d)
}

///|
fn floor_div(a : Int64, b : Int64) -> Int64 {
  let q = a / b
  if a % b != 0L && (a < 0L) != (b < 0L) {
    q - 1L
  } else {
    q
  }
}

///|
/// Owned substring by UTF-16 code unit offsets.
fn sub(s : String, start : Int32, end : Int32) -> String {
  if start >= end {
    ""
  } else {
    s[start:end].to_owned()
  }
}

///|
fn split_str(s : String, sep : String) -> Array[String] {
  s.split(sep).map(v => v.to_owned()).collect()
}

///|
fn trim_str(s : String) -> String {
  s.trim().to_owned()
}
