/// RFC 7468 PEM encoder and decoder, strict label grammar and base64.
/// Ported from AFK-surf/pion-packages `asn1` (MIT); see NOTICE.

///|
/// RFC 7468 §3 PEM `labelchar`: printable ASCII `%x21-2C / %x2E-7E`
/// (excludes SP and `-`).
pub fn is_pem_label_char(c : Int32) -> Bool {
  c >= 0x21 && c <= 0x7E && c != 45
}

///|
fn is_valid_pem_label_bytes(b : Bytes, start : Int32, end : Int32) -> Bool {
  // label = [ labelchar *( ["-" / SP] labelchar ) ]; empty is legal.
  if end <= start {
    return true
  }
  if !is_pem_label_char(b[start].to_int()) ||
    !is_pem_label_char(b[end - 1].to_int()) {
    return false
  }
  let mut prev_sep = false
  let mut i = start
  while i < end {
    let c = b[i].to_int()
    if is_pem_label_char(c) {
      prev_sep = false
    } else if c == 32 || c == 45 {
      if prev_sep {
        return false
      }
      prev_sep = true
    } else {
      return false
    }
    i += 1
  }
  true
}

///|
fn match_bytes_at(data : Bytes, pos : Int32, end : Int32, pat : Bytes) -> Bool {
  let plen = pat.length()
  if pos + plen > end {
    return false
  }
  let mut i = 0
  while i < plen {
    if data[pos + i] != pat[i] {
      return false
    }
    i += 1
  }
  true
}

///|
fn trim_line_end(data : Bytes, start : Int32, end : Int32) -> Int32 {
  let mut e = end
  while e > start {
    let c = data[e - 1].to_int()
    if c == 13 || c == 32 || c == 9 {
      e -= 1
    } else {
      break
    }
  }
  e
}

///|
fn find_line_end(data : Bytes, pos : Int32, n : Int32) -> Int32 {
  let mut i = pos
  while i < n && data[i].to_int() != 10 {
    i += 1
  }
  i
}

///|
/// Strict standard-alphabet base64 decoding (padding required,
/// non-canonical trailing bits rejected).
fn pem_b64_decode(data : Bytes) -> Bytes raise Asn1Error {
  let n = data.length()
  if n % 4 != 0 {
    raise asn1_error_msg(InvalidPem, 0, "invalid base64 length")
  }
  let val = fn(c : Int32) -> Int32 {
    if c >= 65 && c <= 90 {
      c - 65
    } else if c >= 97 && c <= 122 {
      c - 97 + 26
    } else if c >= 48 && c <= 57 {
      c - 48 + 52
    } else if c == 43 {
      62
    } else if c == 47 {
      63
    } else {
      -1
    }
  }
  let mut pad = 0
  if n >= 1 && data[n - 1].to_int() == 61 {
    pad += 1
  }
  if n >= 2 && data[n - 2].to_int() == 61 {
    pad += 1
  }
  let mut i = 0
  while i < n - pad {
    if val(data[i].to_int()) < 0 {
      raise asn1_error_msg(InvalidPem, i, "invalid base64 character")
    }
    i += 1
  }
  let buf = Buffer(capacity=n / 4 * 3)
  let mut j = 0
  while j < n {
    let last = j + 4 >= n
    let v0 = val(data[j].to_int())
    let v1 = val(data[j + 1].to_int())
    if last && pad == 2 {
      if (v1 & 0x0F) != 0 {
        raise asn1_error_msg(
          InvalidPem,
          j,
          "non-canonical base64 trailing bits",
        )
      }
      buf.write_byte(((v0 << 2) | (v1 >> 4)).to_byte())
    } else if last && pad == 1 {
      let v2 = val(data[j + 2].to_int())
      if (v2 & 0x03) != 0 {
        raise asn1_error_msg(
          InvalidPem,
          j,
          "non-canonical base64 trailing bits",
        )
      }
      buf.write_byte(((v0 << 2) | (v1 >> 4)).to_byte())
      buf.write_byte((((v1 & 0x0F) << 4) | (v2 >> 2)).to_byte())
    } else {
      let v2 = val(data[j + 2].to_int())
      let v3 = val(data[j + 3].to_int())
      buf.write_byte(((v0 << 2) | (v1 >> 4)).to_byte())
      buf.write_byte((((v1 & 0x0F) << 4) | (v2 >> 2)).to_byte())
      buf.write_byte((((v2 & 0x03) << 6) | v3).to_byte())
    }
    j += 4
  }
  buf.to_bytes()
}

///|
/// Standard-alphabet base64 encoding with padding.
fn pem_b64_encode(data : Bytes) -> Bytes {
  let alphabet = @utf8.encode(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/",
  )
  let buf = Buffer()
  let n = data.length()
  let mut i = 0
  while i < n {
    let rem = n - i
    let b0 = data[i].to_int()
    if rem >= 3 {
      let b1 = data[i + 1].to_int()
      let b2 = data[i + 2].to_int()
      buf.write_byte(alphabet[b0 >> 2])
      buf.write_byte(alphabet[((b0 & 0x03) << 4) | (b1 >> 4)])
      buf.write_byte(alphabet[((b1 & 0x0F) << 2) | (b2 >> 6)])
      buf.write_byte(alphabet[b2 & 0x3F])
    } else if rem == 2 {
      let b1 = data[i + 1].to_int()
      buf.write_byte(alphabet[b0 >> 2])
      buf.write_byte(alphabet[((b0 & 0x03) << 4) | (b1 >> 4)])
      buf.write_byte(alphabet[(b1 & 0x0F) << 2])
      buf.write_byte((61).to_byte())
    } else {
      buf.write_byte(alphabet[b0 >> 2])
      buf.write_byte(alphabet[(b0 & 0x03) << 4])
      buf.write_byte((61).to_byte())
      buf.write_byte((61).to_byte())
    }
    i += 3
  }
  buf.to_bytes()
}

///|
/// Parse one PEM block starting the scan at `start_pos`; returns the
/// block and the offset just past its END line, or `None` at EOF.
fn parse_one_pem_from(
  data : Bytes,
  start_pos : Int32,
) -> (PemBlock, Int32)? raise Asn1Error {
  let begin_prefix = @utf8.encode("-----BEGIN ")
  let end_prefix = @utf8.encode("-----END ")
  let suffix = @utf8.encode("-----")
  let n = data.length()
  let mut pos = start_pos
  let mut label_start = -1
  let mut label_end = -1
  while pos < n {
    let line_end = find_line_end(data, pos, n)
    let trimmed_end = trim_line_end(data, pos, line_end)
    let next_pos = if line_end < n { line_end + 1 } else { n }
    if match_bytes_at(data, pos, trimmed_end, begin_prefix) &&
      trimmed_end - pos >= 16 &&
      match_bytes_at(data, trimmed_end - 5, trimmed_end, suffix) {
      let ls = pos + 11
      let le = trimmed_end - 5
      if !is_valid_pem_label_bytes(data, ls, le) {
        raise asn1_error_msg(InvalidPem, pos, "invalid PEM BEGIN label")
      }
      label_start = ls
      label_end = le
      pos = next_pos
      break
    }
    pos = next_pos
  }
  if label_start < 0 {
    return None
  }
  let label_len = label_end - label_start
  let body_start = pos
  let mut body_end = -1
  let mut after_end = n
  let mut non_ws_count = 0
  while pos < n {
    let line_end = find_line_end(data, pos, n)
    let trimmed_end = trim_line_end(data, pos, line_end)
    let next_pos = if line_end < n { line_end + 1 } else { n }
    if match_bytes_at(data, pos, trimmed_end, end_prefix) &&
      trimmed_end - pos >= 14 &&
      match_bytes_at(data, trimmed_end - 5, trimmed_end, suffix) {
      let es = pos + 9
      let ee = trimmed_end - 5
      if ee - es != label_len {
        raise asn1_error_msg(InvalidPem, pos, "mismatched PEM END label")
      }
      let mut k = 0
      while k < label_len {
        if data[label_start + k] != data[es + k] {
          raise asn1_error_msg(InvalidPem, pos, "mismatched PEM END label")
        }
        k += 1
      }
      body_end = pos
      after_end = next_pos
      break
    }
    let mut i = pos
    while i < line_end {
      let c = data[i].to_int()
      if c != 32 && c != 9 && c != 13 && c != 10 {
        non_ws_count += 1
      }
      i += 1
    }
    pos = next_pos
  }
  if body_end < 0 {
    raise asn1_error_msg(InvalidPem, body_start, "missing PEM END marker")
  }
  let compact = Buffer(capacity=non_ws_count)
  let mut si = body_start
  while si < body_end {
    let c = data[si].to_int()
    if c != 32 && c != 9 && c != 13 && c != 10 {
      compact.write_byte(data[si])
    }
    si += 1
  }
  let decoded = pem_b64_decode(compact.to_bytes())
  let label_bytes = der_slice(data, label_start, label_end)
  let label = @utf8.decode(label_bytes[:]) catch {
    _ =>
      raise asn1_error_msg(
        InvalidPem,
        label_start,
        "invalid PEM label encoding",
      )
  }
  Some(({ label, data: decoded, }, after_end))
}

///|
/// Parse the first PEM block from `input`.
pub fn parse_pem(input : String) -> PemBlock raise Asn1Error {
  let raw = @utf8.encode(input)
  match parse_one_pem_from(raw, 0) {
    Some((block, _)) => block
    None => raise asn1_error_msg(InvalidPem, 0, "no PEM block found")
  }
}

///|
/// Parse all PEM blocks from `input` (e.g. a certificate chain bundle).
pub fn parse_pem_all(input : String) -> Array[PemBlock] raise Asn1Error {
  let raw = @utf8.encode(input)
  let blocks : Array[PemBlock] = []
  let mut pos = 0
  while pos < raw.length() {
    match parse_one_pem_from(raw, pos) {
      Some((block, next_pos)) => {
        blocks.push(block)
        pos = next_pos
      }
      None => break
    }
  }
  if blocks.length() == 0 {
    raise asn1_error_msg(InvalidPem, 0, "no PEM block found")
  }
  blocks
}

///|
/// Encode binary data into PEM with 64-character line wrapping.
pub fn encode_pem(label : String, data : Bytes) -> String raise Asn1Error {
  let lb = @utf8.encode(label)
  if !is_valid_pem_label_bytes(lb, 0, lb.length()) {
    raise asn1_error_msg(InvalidPem, 0, "invalid PEM label")
  }
  let b64 = pem_b64_encode(data)
  let n = b64.length()
  let out = Buffer()
  out.write_bytesview(@utf8.encode("-----BEGIN ")[:])
  out.write_bytesview(lb[:])
  out.write_bytesview(@utf8.encode("-----\n")[:])
  let mut i = 0
  while i < n {
    let end = if i + 64 < n { i + 64 } else { n }
    let mut j = i
    while j < end {
      out.write_byte(b64[j])
      j += 1
    }
    out.write_byte((10).to_byte())
    i = end
  }
  out.write_bytesview(@utf8.encode("-----END ")[:])
  out.write_bytesview(lb[:])
  out.write_bytesview(@utf8.encode("-----\n")[:])
  @utf8.decode_lossy(out.to_bytes()[:])
}
