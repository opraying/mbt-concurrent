/// CBOR Diagnostic Notation (RFC 8949 §8).

///|
/// Append a string's UTF-8 bytes to `buf`.
fn write_str(buf : Buffer, s : String) -> Unit {
  let b = @utf8.encode(s)
  buf.write_bytesview(b[:])
}

///|
fn diag_hex_char(n : Int32) -> Byte {
  if n < 10 {
    (48 + n).to_byte()
  } else {
    (97 + n - 10).to_byte()
  }
}

///|
fn write_hex_u16(buf : Buffer, code : Int32) -> Unit {
  write_str(buf, "\\u")
  buf.write_byte(diag_hex_char((code >> 12) & 15))
  buf.write_byte(diag_hex_char((code >> 8) & 15))
  buf.write_byte(diag_hex_char((code >> 4) & 15))
  buf.write_byte(diag_hex_char(code & 15))
}

///|
fn write_diag_text(buf : Buffer, s : String) -> Unit {
  buf.write_byte((34).to_byte()) // '"'
  let b = @utf8.encode(s)
  let n = b.length()
  let mut i = 0
  while i < n {
    let c = b[i].to_int()
    if c == 34 {
      write_str(buf, "\\\"")
    } else if c == 92 {
      write_str(buf, "\\\\")
    } else if c == 8 {
      write_str(buf, "\\b")
    } else if c == 12 {
      write_str(buf, "\\f")
    } else if c == 10 {
      write_str(buf, "\\n")
    } else if c == 13 {
      write_str(buf, "\\r")
    } else if c == 9 {
      write_str(buf, "\\t")
    } else if c < 32 {
      write_hex_u16(buf, c)
    } else {
      buf.write_byte(b[i])
    }
    i += 1
  }
  buf.write_byte((34).to_byte())
}

///|
fn write_diag_float(buf : Buffer, d : Double) -> Unit {
  let bits = d.reinterpret_as_int64()
  let exp = ((bits >> 52) & 0x7FFL).to_int()
  let frac = bits & 0x000FFFFFFFFFFFFFL
  let neg = ((bits >> 63) & 1L) != 0L
  if exp == 0x7FF {
    if frac != 0L {
      write_str(buf, "NaN")
    } else if neg {
      write_str(buf, "-Infinity")
    } else {
      write_str(buf, "Infinity")
    }
    return
  }
  if exp == 0 && frac == 0L {
    if neg {
      write_str(buf, "-0.0")
    } else {
      write_str(buf, "0.0")
    }
    return
  }
  let s = d.to_string()
  write_str(buf, s)
  // Ensure a decimal point is present (RFC 8949 diagnostic notation).
  let b = @utf8.encode(s)
  let mut has_dot_or_exp = false
  let mut i = 0
  while i < b.length() {
    let ch = b[i].to_int()
    if ch == 46 || ch == 101 || ch == 69 {
      has_dot_or_exp = true
      break
    }
    i += 1
  }
  if !has_dot_or_exp {
    write_str(buf, ".0")
  }
}

///|
fn write_diag(buf : Buffer, value : CborValue) -> Unit {
  match value {
    Unsigned(u) => write_str(buf, u.to_string())
    Negative(n) =>
      if n == 18446744073709551615UL {
        write_str(buf, "-18446744073709551616")
      } else {
        buf.write_byte((45).to_byte())
        write_str(buf, (n + 1UL).to_string())
      }
    Bytes(b) => {
      write_str(buf, "h'")
      let mut i = 0
      while i < b.length() {
        let v = b[i].to_int()
        buf.write_byte(diag_hex_char((v >> 4) & 15))
        buf.write_byte(diag_hex_char(v & 15))
        i += 1
      }
      buf.write_byte((39).to_byte())
    }
    Text(s) => write_diag_text(buf, s)
    Array(items) => {
      buf.write_byte((91).to_byte())
      let mut i = 0
      while i < items.length() {
        if i > 0 {
          write_str(buf, ", ")
        }
        write_diag(buf, items[i])
        i += 1
      }
      buf.write_byte((93).to_byte())
    }
    Map(pairs) => {
      buf.write_byte((123).to_byte())
      let mut i = 0
      while i < pairs.length() {
        if i > 0 {
          write_str(buf, ", ")
        }
        let (k, v) = pairs[i]
        write_diag(buf, k)
        write_str(buf, ": ")
        write_diag(buf, v)
        i += 1
      }
      buf.write_byte((125).to_byte())
    }
    Tag(t, inner) => {
      write_str(buf, t.to_string())
      buf.write_byte((40).to_byte())
      write_diag(buf, inner)
      buf.write_byte((41).to_byte())
    }
    Bool(b) => write_str(buf, if b { "true" } else { "false" })
    Null => write_str(buf, "null")
    Undefined => write_str(buf, "undefined")
    Simple(v) => {
      write_str(buf, "simple(")
      write_str(buf, v.to_string())
      buf.write_byte((41).to_byte())
    }
    Float(d) => write_diag_float(buf, d)
  }
}

///|
/// Render `value` in CBOR Diagnostic Notation (RFC 8949 §8).
pub fn to_diagnostic(value : CborValue) -> String {
  let buf = Buffer()
  write_diag(buf, value)
  @utf8.decode_lossy(buf.to_bytes()[:])
}
