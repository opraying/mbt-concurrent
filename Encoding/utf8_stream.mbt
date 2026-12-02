/// - **Overlay**: builder-values — Internal incremental UTF-8 byte-chunk decoder shared by streaming text codecs.

///|
priv struct Utf8StreamDecoder {
  mut carry : Array[Byte]
}

///|
fn Utf8StreamDecoder::new() -> Utf8StreamDecoder {
  { carry: [], }
}

///|
fn utf8_seq_len(b : Byte) -> Int32 {
  let v = b.to_int()
  if v < 0x80 {
    1
  } else if v >= 0xC0 && v <= 0xDF {
    2
  } else if v >= 0xE0 && v <= 0xEF {
    3
  } else if v >= 0xF0 && v <= 0xF7 {
    4
  } else {
    1
  }
}

///|
fn Utf8StreamDecoder::push(
  self : Utf8StreamDecoder,
  chunk : BytesView,
) -> Result[String, String] {
  if chunk.length() == 0 {
    return Ok("")
  }
  let buf = Buffer(capacity=self.carry.length() + chunk.length())
  for b in self.carry {
    buf.write_byte(b)
  }
  buf.write_bytesview(chunk)
  self.carry = []
  let combined = buf.to_bytes()
  let len = combined.length()
  // Check whether the tail holds an incomplete UTF-8 sequence (at most 3 trailing bytes).
  let mut split = len
  let min_start = if len > 4 { len - 4 } else { 0 }
  let mut pos = len - 1
  while pos >= min_start {
    let b = combined[pos]
    let v = b.to_int()
    if v < 0x80 {
      break
    }
    if v >= 0xC0 {
      let expected = utf8_seq_len(b)
      let avail = len - pos
      if avail < expected {
        split = pos
      }
      break
    }
    pos -= 1
  }
  if split < len {
    for i in split..<len {
      self.carry.push(combined[i])
    }
  }
  if split == 0 {
    return Ok("")
  }
  let s = @utf8.decode(combined[:split]) catch {
    _ => return Err("Invalid UTF-8 byte sequence")
  }
  Ok(s)
}

///|
fn Utf8StreamDecoder::finish(
  self : Utf8StreamDecoder,
) -> Result[String, String] {
  if self.carry.is_empty() {
    return Ok("")
  }
  let buf = Buffer(capacity=self.carry.length())
  for b in self.carry {
    buf.write_byte(b)
  }
  self.carry = []
  let bytes = buf.to_bytes()
  let s = @utf8.decode(bytes) catch {
    _ => return Err("Truncated or invalid UTF-8 sequence at end of stream")
  }
  Ok(s)
}
