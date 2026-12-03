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
/// WHATWG UTF-8 decode: every maximal invalid subsequence becomes one U+FFFD (what
/// JavaScript's `TextDecoder` and `URLSearchParams` produce).
fn utf8_decode_replacing(bytes : Array[Byte]) -> String {
  let sb = StringBuilder()
  let mut needed = 0
  let mut seen = 0
  let mut cp = 0
  let mut lower = 0x80
  let mut upper = 0xBF
  let mut i = 0
  while i < bytes.length() {
    let b = bytes[i].to_int()
    if needed == 0 {
      if b <= 0x7F {
        sb.write_char(b.unsafe_to_char())
      } else if b >= 0xC2 && b <= 0xDF {
        needed = 1
        cp = b & 0x1F
      } else if b >= 0xE0 && b <= 0xEF {
        if b == 0xE0 {
          lower = 0xA0
        }
        if b == 0xED {
          upper = 0x9F
        }
        needed = 2
        cp = b & 0xF
      } else if b >= 0xF0 && b <= 0xF4 {
        if b == 0xF0 {
          lower = 0x90
        }
        if b == 0xF4 {
          upper = 0x8F
        }
        needed = 3
        cp = b & 0x7
      } else {
        sb.write_char('\u{FFFD}')
      }
      i = i + 1
      continue
    }
    if b < lower || b > upper {
      // Emit one replacement for the broken sequence and reprocess this byte.
      needed = 0
      seen = 0
      cp = 0
      lower = 0x80
      upper = 0xBF
      sb.write_char('\u{FFFD}')
      continue
    }
    lower = 0x80
    upper = 0xBF
    cp = (cp << 6) | (b & 0x3F)
    seen = seen + 1
    if seen == needed {
      sb.write_char(cp.unsafe_to_char())
      needed = 0
      seen = 0
      cp = 0
    }
    i = i + 1
  }
  if needed != 0 {
    sb.write_char('\u{FFFD}')
  }
  sb.to_string()
}

///|
/// WHATWG `application/x-www-form-urlencoded` decoding of a name or value (what
/// `URLSearchParams` does): `+` is a space, `%XX` with two hex digits is a byte, any
/// other `%` is kept literally, and the bytes are UTF-8 decoded with U+FFFD replacement.
fn form_urlencoded_decode(s : String) -> String {
  if !s.contains_char('%') && !s.contains_char('+') {
    return s
  }
  let chars = s.to_array()
  let out : Array[Byte] = []
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '%' &&
      i + 2 < chars.length() &&
      hex_value(chars[i + 1]) is Some(h) &&
      hex_value(chars[i + 2]) is Some(l) {
      out.push((h * 16 + l).to_byte())
      i = i + 3
      continue
    }
    if c == '+' {
      out.push(b' ')
    } else {
      for b in @utf8.encode(c.to_string()) {
        out.push(b)
      }
    }
    i = i + 1
  }
  utf8_decode_replacing(out)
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
