/// - **Overlay**: builder-values — constant-time comparison and byte/word helpers shared by every crypto module.

///|
/// Constant-time equality: the running time depends only on the lengths, never on
/// where the inputs differ. Inputs of different lengths are unequal.
fn ct_equal(a : BytesView, b : BytesView) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut diff = 0
  for i in 0..<a.length() {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
}

///|
fn fixed_to_bytes(src : FixedArray[Byte]) -> Bytes {
  Bytes::makei(src.length(), i => src[i])
}

///|
fn bytes_concat(parts : ArrayView[BytesView]) -> Bytes {
  let mut total = 0
  for p in parts {
    total += p.length()
  }
  let out = FixedArray::make(total, b'\x00')
  let mut off = 0
  for p in parts {
    out.blit_from_bytesview(off, p)
    off += p.length()
  }
  fixed_to_bytes(out)
}

///|
fn load_le32(b : FixedArray[Byte], off : Int32) -> UInt32 {
  b[off].to_uint() |
  (b[off + 1].to_uint() << 8) |
  (b[off + 2].to_uint() << 16) |
  (b[off + 3].to_uint() << 24)
}

///|
fn load_le32_view(b : BytesView, off : Int32) -> UInt32 {
  b[off].to_uint() |
  (b[off + 1].to_uint() << 8) |
  (b[off + 2].to_uint() << 16) |
  (b[off + 3].to_uint() << 24)
}

///|
fn store_le32(b : FixedArray[Byte], off : Int32, v : UInt32) -> Unit {
  b[off] = (v & 0xffU).to_byte()
  b[off + 1] = ((v >> 8) & 0xffU).to_byte()
  b[off + 2] = ((v >> 16) & 0xffU).to_byte()
  b[off + 3] = ((v >> 24) & 0xffU).to_byte()
}

///|
fn load_be64(b : FixedArray[Byte], off : Int32) -> UInt64 {
  let mut v = 0UL
  for i in 0..<8 {
    v = (v << 8) | b[off + i].to_uint64()
  }
  v
}

///|
fn store_be64(b : FixedArray[Byte], off : Int32, v : UInt64) -> Unit {
  for i in 0..<8 {
    b[off + i] = ((v >> (56 - 8 * i)) & 0xffUL).to_byte()
  }
}

///|
fn store_le64(b : FixedArray[Byte], off : Int32, v : UInt64) -> Unit {
  for i in 0..<8 {
    b[off + i] = ((v >> (8 * i)) & 0xffUL).to_byte()
  }
}

///|
/// Redacted rendering shared by every key type: `Name(algorithm, <redacted>)`.
fn redacted_key_output(
  logger : &Logger,
  type_name : String,
  algorithm : String,
) -> Unit {
  logger.write_string(type_name)
  logger.write_string("(")
  logger.write_string(algorithm)
  logger.write_string(", <redacted>)")
}
