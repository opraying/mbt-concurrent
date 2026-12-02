/// - **Overlay**: builder-values — strict DER reader / writer, PEM (RFC 7468) armour and unpadded base64url (RFC 7515) shared by the key formats.

///|
/// One DER element: its tag, its content, and the bytes that follow it.
priv struct Tlv {
  tag : Int32
  body : BytesView
}

///|
let der_integer : Int32 = 0x02

///|
let der_bit_string : Int32 = 0x03

///|
let der_octet_string : Int32 = 0x04

///|
let der_null : Int32 = 0x05

///|
let der_oid : Int32 = 0x06

///|
let der_sequence : Int32 = 0x30

///|
/// Read one element from the front of `b`: single-byte tags and definite,
/// minimally encoded lengths only (DER). Returns the element and the rest.
fn der_next(b : BytesView) -> (Tlv, BytesView)? {
  if b.length() < 2 {
    return None
  }
  let tag = b[0].to_int()
  // High tag numbers (low five bits all set) never occur in key formats.
  if (tag & 0x1f) == 0x1f {
    return None
  }
  let first = b[1].to_int()
  let mut len = 0
  let mut off = 2
  if first < 0x80 {
    len = first
  } else {
    let count = first & 0x7f
    // Indefinite lengths (0x80) and lengths over 2^24 are rejected.
    if count == 0 || count > 3 || b.length() < 2 + count {
      return None
    }
    if b[2] == b'\x00' {
      return None
    }
    for i in 0..<count {
      len = (len << 8) | b[2 + i].to_int()
    }
    if len < 0x80 {
      return None
    }
    off = 2 + count
  }
  if b.length() - off < len {
    return None
  }
  Some(({ tag, body: b[off:off + len], }, b[off + len:]))
}

///|
/// Exactly one element with `tag` spanning all of `b`.
fn der_only(b : BytesView, tag : Int32) -> BytesView? {
  guard der_next(b) is Some((tlv, rest)) else { return None }
  if tlv.tag != tag || rest.length() != 0 {
    return None
  }
  Some(tlv.body)
}

///|
/// All elements of a constructed value's content, in order.
fn der_children(body : BytesView) -> Array[Tlv]? {
  let out = []
  let mut rest = body
  while rest.length() > 0 {
    guard der_next(rest) is Some((tlv, next)) else { return None }
    out.push(tlv)
    rest = next
  }
  Some(out)
}

///|
/// A non-negative, minimally encoded INTEGER, as big-endian bytes without the
/// sign octet (zero is one 0x00 byte).
fn der_uint(tlv : Tlv) -> Bytes? {
  let b = tlv.body
  if tlv.tag != der_integer || b.length() == 0 {
    return None
  }
  if b[0].to_int() >= 0x80 {
    return None
  }
  if b.length() > 1 && b[0] == b'\x00' && b[1].to_int() < 0x80 {
    return None
  }
  Some(strip_zeros(b))
}

///|
/// The contents of a BIT STRING with no unused bits.
fn der_bits(tlv : Tlv) -> BytesView? {
  if tlv.tag != der_bit_string ||
    tlv.body.length() == 0 ||
    tlv.body[0] != b'\x00' {
    return None
  }
  Some(tlv.body[1:])
}

///|
fn der_len(len : Int32) -> Bytes {
  if len < 0x80 {
    Bytes::make(1, len.to_byte())
  } else if len < 0x100 {
    bytes_concat([b"\x81", Bytes::make(1, len.to_byte())])
  } else if len < 0x10000 {
    Bytes::makei(3, i => {
      match i {
        0 => b'\x82'
        1 => (len >> 8).to_byte()
        _ => len.to_byte()
      }
    })
  } else {
    Bytes::makei(4, i => {
      match i {
        0 => b'\x83'
        1 => (len >> 16).to_byte()
        2 => (len >> 8).to_byte()
        _ => len.to_byte()
      }
    })
  }
}

///|
fn der_tlv(tag : Int32, body : BytesView) -> Bytes {
  bytes_concat([Bytes::make(1, tag.to_byte()), der_len(body.length()), body])
}

///|
fn der_seq(parts : Array[Bytes]) -> Bytes {
  der_tlv(der_sequence, bytes_concat(parts.map(p => p[:])))
}

///|
/// A non-negative INTEGER from big-endian bytes.
fn der_int(be : BytesView) -> Bytes {
  let v = strip_zeros(be)
  if v.length() == 0 {
    der_tlv(der_integer, b"\x00")
  } else if v[0].to_int() >= 0x80 {
    der_tlv(der_integer, bytes_concat([b"\x00", v]))
  } else {
    der_tlv(der_integer, v)
  }
}

///|
fn der_bit_string_of(content : BytesView) -> Bytes {
  der_tlv(der_bit_string, bytes_concat([b"\x00", content]))
}

///|
/// Read exactly one PEM block (RFC 7468) labelled `label`; surrounding whitespace
/// is allowed, anything else is not.
fn pem_decode(label : String, text : StringView) -> Result[Bytes, String] {
  let problem = Err("Expected exactly one PEM block labelled \{label}")
  let t = text.trim()
  let begin = "-----BEGIN \{label}-----"
  let end = "-----END \{label}-----"
  guard t.strip_prefix(begin) is Some(rest) else { return problem }
  guard rest.strip_suffix(end) is Some(body) else { return problem }
  // The body is base64 on lines; the header must end with a line break.
  guard body.strip_prefix("\n") is Some(body) else {
    guard body.strip_prefix("\r\n") is Some(body) else { return problem }
    return pem_body(label, body)
  }
  pem_body(label, body)
}

///|
fn pem_body(label : String, body : StringView) -> Result[Bytes, String] {
  let sb = StringBuilder()
  for c in body {
    if c == '\n' || c == '\r' {
      continue
    }
    if (c >= 'A' && c <= 'Z') ||
      (c >= 'a' && c <= 'z') ||
      (c >= '0' && c <= '9') ||
      c == '+' ||
      c == '/' ||
      c == '=' {
      sb.write_char(c)
    } else {
      return Err("Expected exactly one PEM block labelled \{label}")
    }
  }
  let b64 = sb.to_string()
  if b64.length() == 0 {
    return Err("Expected exactly one PEM block labelled \{label}")
  }
  let der = @base64.decode(b64) catch {
    _ => return Err("The \{label} PEM block is not valid base64")
  }
  Ok(der)
}

///|
/// PEM text with 64-column lines and a trailing newline.
fn pem_encode(label : String, der : BytesView) -> String {
  let b64 = @base64.encode(der)
  let sb = StringBuilder()
  sb.write_string("-----BEGIN \{label}-----\n")
  let mut i = 0
  while i < b64.length() {
    let end = @cmp.minimum(i + 64, b64.length())
    sb.write_string(b64.clamped_view(start=i, end~).to_owned())
    sb.write_char('\n')
    i = end
  }
  sb.write_string("-----END \{label}-----\n")
  sb.to_string()
}

///|
let base64url_alphabet : String = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

///|
/// Unpadded base64url (RFC 7515 appendix C).
fn base64url_encode(data : BytesView) -> String {
  let sb = StringBuilder()
  let mut i = 0
  while i + 3 <= data.length() {
    let v = (data[i].to_int() << 16) |
      (data[i + 1].to_int() << 8) |
      data[i + 2].to_int()
    for s in [18, 12, 6, 0] {
      sb.write_char(base64url_alphabet.get_char((v >> s) & 63).unwrap())
    }
    i += 3
  }
  let rem = data.length() - i
  if rem == 1 {
    let v = data[i].to_int() << 16
    sb.write_char(base64url_alphabet.get_char((v >> 18) & 63).unwrap())
    sb.write_char(base64url_alphabet.get_char((v >> 12) & 63).unwrap())
  } else if rem == 2 {
    let v = (data[i].to_int() << 16) | (data[i + 1].to_int() << 8)
    sb.write_char(base64url_alphabet.get_char((v >> 18) & 63).unwrap())
    sb.write_char(base64url_alphabet.get_char((v >> 12) & 63).unwrap())
    sb.write_char(base64url_alphabet.get_char((v >> 6) & 63).unwrap())
  }
  sb.to_string()
}

///|
fn base64url_value(c : Char) -> Int32 {
  if c >= 'A' && c <= 'Z' {
    c.to_int() - 'A'.to_int()
  } else if c >= 'a' && c <= 'z' {
    c.to_int() - 'a'.to_int() + 26
  } else if c >= '0' && c <= '9' {
    c.to_int() - '0'.to_int() + 52
  } else if c == '-' {
    62
  } else if c == '_' {
    63
  } else {
    -1
  }
}

///|
/// Strict unpadded base64url: no padding, no whitespace, and zero trailing bits.
fn base64url_decode(text : StringView) -> Bytes? {
  let values = []
  for c in text {
    let v = base64url_value(c)
    if v < 0 {
      return None
    }
    values.push(v)
  }
  let n = values.length()
  if n % 4 == 1 {
    return None
  }
  let out = []
  let mut i = 0
  while i + 4 <= n {
    let v = (values[i] << 18) |
      (values[i + 1] << 12) |
      (values[i + 2] << 6) |
      values[i + 3]
    out.push((v >> 16).to_byte())
    out.push((v >> 8).to_byte())
    out.push(v.to_byte())
    i += 4
  }
  let rem = n - i
  if rem == 2 {
    let v = (values[i] << 18) | (values[i + 1] << 12)
    if (v & 0xffff) != 0 {
      return None
    }
    out.push((v >> 16).to_byte())
  } else if rem == 3 {
    let v = (values[i] << 18) | (values[i + 1] << 12) | (values[i + 2] << 6)
    if (v & 0xff) != 0 {
      return None
    }
    out.push((v >> 16).to_byte())
    out.push((v >> 8).to_byte())
  }
  Some(Bytes::from_array(out))
}
