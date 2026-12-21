/// - **Overlay**: raii-async — Streaming UTF-8 and NDJSON codecs with cross-chunk boundary buffering.

///|
/// Streaming UTF-8 decoder matching the WHATWG TextDecoder that Effect's
/// decodeText uses: incomplete trailing sequences are buffered across chunks,
/// invalid or truncated sequences are replaced with U+FFFD, and a leading
/// UTF-8 BOM is stripped.
priv struct Utf8StreamDecoder {
  pending : Array[Byte]
  bom_buf : Array[Byte]
  bom_done : Ref[Bool]
}

///|
fn Utf8StreamDecoder::new() -> Utf8StreamDecoder {
  { pending: [], bom_buf: [], bom_done: { val: false, }, }
}

///|
fn utf8_seq_len(b : Int32) -> Int32 {
  if b < 0x80 {
    1
  } else if b >= 0xC2 && b <= 0xDF {
    2
  } else if b >= 0xE0 && b <= 0xEF {
    3
  } else if b >= 0xF0 && b <= 0xF4 {
    4
  } else {
    0
  }
}

///|
fn utf8_push_code_point(sb : StringBuilder, cp : Int32) -> Unit {
  if cp >= 0x10000 {
    let v = cp - 0x10000
    sb.write_char((0xD800 + (v >> 10)).unsafe_to_char())
    sb.write_char((0xDC00 + (v & 0x3FF)).unsafe_to_char())
  } else {
    sb.write_char(cp.unsafe_to_char())
  }
}

///|
fn Utf8StreamDecoder::decode_bytes(
  self : Utf8StreamDecoder,
  bytes : Array[Byte],
) -> String {
  let sb = StringBuilder()
  let n = bytes.length()
  let mut i = 0
  while i < n {
    let b = bytes[i].to_int()
    if self.pending.is_empty() {
      if b < 0x80 {
        sb.write_char(b.unsafe_to_char())
        i = i + 1
        continue
      }
      let len = utf8_seq_len(b)
      if len == 0 {
        sb.write_char((65533).unsafe_to_char())
        i = i + 1
        continue
      }
      self.pending.push(bytes[i])
      i = i + 1
      continue
    }
    let lead = self.pending[0].to_int()
    let pos = self.pending.length()
    let mut lo = 0x80
    let mut hi = 0xBF
    if pos == 1 {
      if lead == 0xE0 {
        lo = 0xA0
      } else if lead == 0xED {
        hi = 0x9F
      } else if lead == 0xF0 {
        lo = 0x90
      } else if lead == 0xF4 {
        hi = 0x8F
      }
    }
    if b < lo || b > hi {
      // Invalid continuation: emit one replacement and reprocess this byte.
      sb.write_char((65533).unsafe_to_char())
      self.pending.clear()
      continue
    }
    self.pending.push(bytes[i])
    i = i + 1
    if self.pending.length() == utf8_seq_len(lead) {
      let mut cp = 0
      match utf8_seq_len(lead) {
        2 => cp = lead & 0x1F
        3 => cp = lead & 0x0F
        _ => cp = lead & 0x07
      }
      for k in 1..<self.pending.length() {
        cp = (cp << 6) | (self.pending[k].to_int() & 0x3F)
      }
      utf8_push_code_point(sb, cp)
      self.pending.clear()
    }
  }
  sb.to_string()
}

///|
/// Decode one input chunk, returning the decoded text (possibly empty).
fn Utf8StreamDecoder::push(self : Utf8StreamDecoder, chunk : Bytes) -> String {
  if self.bom_done.val {
    let bytes : Array[Byte] = self.pending.copy()
    self.pending.clear()
    for b in chunk {
      bytes.push(b)
    }
    return self.decode_bytes(bytes)
  }
  for b in chunk {
    self.bom_buf.push(b)
  }
  let bom : Array[Int32] = [0xEF, 0xBB, 0xBF]
  let mut is_prefix = true
  let k = if self.bom_buf.length() < 3 { self.bom_buf.length() } else { 3 }
  for i in 0..<k {
    if self.bom_buf[i].to_int() != bom[i] {
      is_prefix = false
    }
  }
  if is_prefix && self.bom_buf.length() < 3 {
    // Could still be a BOM: wait for more bytes.
    return ""
  }
  self.bom_done.val = true
  let bytes : Array[Byte] = []
  if is_prefix {
    for i in 3..<self.bom_buf.length() {
      bytes.push(self.bom_buf[i])
    }
  } else {
    bytes.append(self.bom_buf)
  }
  self.bom_buf.clear()
  self.decode_bytes(bytes)
}

///|
/// Flush at end of stream: incomplete sequences become U+FFFD.
fn Utf8StreamDecoder::finish(self : Utf8StreamDecoder) -> String {
  let mut out = ""
  if !self.bom_done.val {
    self.bom_done.val = true
    let bytes = self.bom_buf.copy()
    self.bom_buf.clear()
    out = self.decode_bytes(bytes)
  }
  if !self.pending.is_empty() {
    self.pending.clear()
    out = out + (65533).unsafe_to_char().to_string()
  }
  out
}

///|
/// Encode a String as UTF-8 like the WHATWG TextEncoder behind Effect's
/// encodeText: a well-formed surrogate pair becomes one 4-byte sequence and a
/// lone surrogate becomes U+FFFD (EF BF BD). The core utf8 encoder aborts on a
/// lone surrogate on the native and wasm targets, so encoding is done here.
fn encode_utf8_text(s : String) -> Bytes {
  let out : Array[Byte] = []
  let len = s.length()
  let mut i = 0
  while i < len {
    let mut cp = s[i].to_int()
    i = i + 1
    if cp >= 0xD800 && cp <= 0xDBFF {
      if i < len {
        let lo = s[i].to_int()
        if lo >= 0xDC00 && lo <= 0xDFFF {
          cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
          i = i + 1
        } else {
          cp = 0xFFFD
        }
      } else {
        cp = 0xFFFD
      }
    } else if cp >= 0xDC00 && cp <= 0xDFFF {
      cp = 0xFFFD
    }
    if cp < 0x80 {
      out.push(cp.to_byte())
    } else if cp < 0x800 {
      out.push((0xC0 | (cp >> 6)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    } else if cp < 0x10000 {
      out.push((0xE0 | (cp >> 12)).to_byte())
      out.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    } else {
      out.push((0xF0 | (cp >> 18)).to_byte())
      out.push((0x80 | ((cp >> 12) & 0x3F)).to_byte())
      out.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// Encode each `String` element in `self` to UTF-8 `Bytes`.
#alias(encode_text)
pub fn[E] Stream::encode_utf8(self : Stream[String, E]) -> Stream[Bytes, E] {
  self.map(encode_utf8_text)
}

///|
/// Decode a stream of arbitrary Bytes chunks into UTF-8 String chunks, one
/// output string per input chunk (Effect Stream.decodeText). Multi-byte
/// sequences split across chunk boundaries are buffered, invalid or truncated
/// UTF-8 is replaced with U+FFFD, and a leading UTF-8 BOM is stripped.
/// on_invalid is kept for source compatibility and is never called.
#alias(decode_text)
pub fn[E] Stream::decode_utf8(
  self : Stream[Bytes, E],
  on_invalid~ : (String) -> E,
) -> Stream[String, E] {
  ignore(on_invalid)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let dec = Utf8StreamDecoder::new()
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            if chunk.is_empty() {
              continue
            }
            let out : Array[String] = []
            for bs in chunk {
              out.push(dec.push(bs))
            }
            return Emit(out)
          }
          End => {
            done.val = true
            let last = dec.finish()
            if !last.is_empty() {
              return Emit([last])
            }
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}

///|
/// Encode each `@json.Json` element as a newline-delimited JSON line (`"<json>\n"`).
pub fn[E] Stream::ndjson_encode(
  self : Stream[@json.Json, E],
) -> Stream[String, E] {
  self.map(v => v.stringify() + "\n")
}

///|
/// Decode a stream of arbitrary `String` chunks as newline-delimited JSON (`NDJSON`),
/// handling lines split across chunk boundaries and `\r\n` endings while skipping blank lines.
pub fn[E] Stream::ndjson_decode(
  self : Stream[String, E],
  on_invalid~ : (String) -> E,
) -> Stream[@json.Json, E] {
  Stream::from_pull((scope, group) => {
    let up = self.split_lines().to_pull(scope, group)
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(lines) => {
            let out : Array[@json.Json] = []
            for raw_line in lines {
              let trimmed = raw_line.trim().to_owned()
              if trimmed.is_empty() {
                continue
              }
              let parsed = @json.parse(trimmed) catch {
                err => {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::fail(
                      on_invalid(
                        "invalid NDJSON line: \{@debug.to_string(err)}",
                      ),
                    ),
                  )
                }
              }
              out.push(parsed)
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          End => {
            done.val = true
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}
