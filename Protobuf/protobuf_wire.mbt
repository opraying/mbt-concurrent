/// - **Overlay**: builder-values — Protobuf wire format: `WireType`, `ProtobufReader` (bounded, hostile-input safe) and `ProtobufWriter` (Effect `protobuf/ProtobufReader`, `protobuf/ProtobufWriter`).

///|
/// The wire types of the protobuf format, which a tag carries with the field
/// number.
///
/// - `Varint`: `int32`, `int64`, `uint32`, `uint64`, `sint32`, `sint64`,
///   `bool` and enums.
/// - `I64`: `fixed64`, `sfixed64` and `double`.
/// - `Len`: strings, bytes, nested messages and packed repeated fields.
/// - `StartGroup` and `EndGroup`: the deprecated proto2 groups.
/// - `I32`: `fixed32`, `sfixed32` and `float`.
#derive(Eq, Debug)
pub(all) enum WireType {
  Varint
  I64
  Len
  StartGroup
  EndGroup
  I32
}

///|
pub impl Show for WireType with fn output(self, logger) {
  logger.write_string(
    match self {
      Varint => "Varint"
      I64 => "I64"
      Len => "Len"
      StartGroup => "StartGroup"
      EndGroup => "EndGroup"
      I32 => "I32"
    },
  )
}

///|
/// The number of the wire type on the wire, from 0 through 5.
pub fn WireType::to_int(self : WireType) -> Int32 {
  match self {
    Varint => 0
    I64 => 1
    Len => 2
    StartGroup => 3
    EndGroup => 4
    I32 => 5
  }
}

///|
/// The wire type of a number from 0 through 5, or `None` for 6 and 7.
pub fn WireType::from_int(n : Int32) -> WireType? {
  match n {
    0 => Some(Varint)
    1 => Some(I64)
    2 => Some(Len)
    3 => Some(StartGroup)
    4 => Some(EndGroup)
    5 => Some(I32)
    _ => None
  }
}

///|
/// The error raised by a `ProtobufReader` for malformed input. `offset` is the
/// position, relative to the start of the reader's input, where reading failed.
#derive(Eq, Debug)
pub(all) suberror ProtobufReaderError {
  ProtobufReaderError(message~ : String, offset~ : Int32)
}

///|
pub impl Show for ProtobufReaderError with fn output(self, logger) {
  let ProtobufReaderError(message~, ..) = self
  logger.write_string("ProtobufReaderError: ")
  logger.write_string(message)
}

///|
let max_group_depth : Int32 = 512

///|
const COMPLETE : String = "a complete value"

///|
const VARINT_64 : String = "a varint of at most 10 bytes"

///|
/// A reader of the protobuf wire format, positioned at its current offset.
///
/// The reader knows nothing about messages: the caller reads a tag, picks the
/// value to read by its field number, and skips the fields it does not know
/// with `skip`. Every read raises `ProtobufReaderError` for malformed input: a
/// truncated value, a varint longer than ten bytes, a length past the end of
/// the input, a tag with field number 0 or wire type 6 or 7, an unmatched group
/// tag, or a string that is not valid UTF-8 (unless validation is disabled).
/// No read allocates more than the bytes actually present in the input.
pub struct ProtobufReader {
  priv data : Bytes
  // The start of the input in `data`, which offsets are relative to.
  priv base : Int32
  priv mut pos : Int32
  // The end of this reader's range in `data`.
  priv limit : Int32
}

///|
/// Creates a reader of `bytes`, which are not copied.
pub fn ProtobufReader::make(bytes : BytesView) -> ProtobufReader {
  let base = bytes.start_offset()
  { data: bytes.data(), base, pos: base, limit: base + bytes.length(), }
}

///|
/// The field number of a tag from `ProtobufReader::tag`.
pub fn ProtobufReader::field_number(tag : UInt32) -> Int32 {
  (tag >> 3).reinterpret_as_int()
}

///|
/// The wire type of a tag from `ProtobufReader::tag`.
pub fn ProtobufReader::wire_type(tag : UInt32) -> WireType {
  match WireType::from_int((tag & 7U).reinterpret_as_int()) {
    Some(w) => w
    // Tags from `tag` never carry 6 or 7; a hand-made one reads as I32.
    None => I32
  }
}

///|
/// The position of the next byte to read, relative to the start of the input
/// given to `make`. Child readers from `delimited` report the same offsets.
pub fn ProtobufReader::offset(self : ProtobufReader) -> Int32 {
  self.pos - self.base
}

///|
/// Whether every byte of the message being read has been read.
pub fn ProtobufReader::is_done(self : ProtobufReader) -> Bool {
  self.pos >= self.limit
}

///|
fn ProtobufReader::fail(
  self : ProtobufReader,
  expected : String,
) -> Unit raise ProtobufReaderError {
  let offset = self.pos - self.base
  raise ProtobufReaderError(
    message="Expected \{expected} at offset \{offset}",
    offset~,
  )
}

///|
fn ProtobufReader::byte(
  self : ProtobufReader,
) -> UInt32 raise ProtobufReaderError {
  if self.pos >= self.limit {
    self.fail(COMPLETE)
  }
  let b = self.data[self.pos]
  self.pos += 1
  b.to_uint()
}

///|
fn ProtobufReader::need(
  self : ProtobufReader,
  n : Int32,
) -> Unit raise ProtobufReaderError {
  if n > self.limit - self.pos {
    self.fail(COMPLETE)
  }
}

///|
/// A varint of at most 32 bits, as tags and lengths are. Longer ones are
/// rejected rather than truncated, so that bytes cannot be framed two ways.
fn ProtobufReader::length32(
  self : ProtobufReader,
) -> UInt32 raise ProtobufReaderError {
  let mut result = 0U
  for i in 0..<5 {
    let b = self.byte()
    if i == 4 && b > 0x0FU {
      break
    }
    result = result | ((b & 0x7FU) << (7 * i))
    if b < 0x80U {
      return result
    }
  }
  self.fail("a varint of at most 32 bits")
  0U
}

///|
/// Reads a tag, which `field_number` and `wire_type` take apart.
pub fn ProtobufReader::tag(
  self : ProtobufReader,
) -> UInt32 raise ProtobufReaderError {
  let tag = self.length32()
  if tag >> 3 == 0U || (tag & 7U) > 5U {
    self.fail("a tag with a nonzero field number and a wire type up to 5")
  }
  tag
}

///|
/// Reads a varint of up to ten bytes. Bits past the 64th are dropped.
fn ProtobufReader::varint64(
  self : ProtobufReader,
) -> UInt64 raise ProtobufReaderError {
  // Most varints are a single byte.
  if self.pos < self.limit {
    let b = self.data[self.pos]
    if b < b'\x80' {
      self.pos += 1
      return b.to_uint64()
    }
  }
  let mut result = 0UL
  for i in 0..<10 {
    let b = self.byte()
    result = result | ((b & 0x7FU).to_uint64() << (7 * i))
    if b < 0x80U {
      return result
    }
  }
  self.fail(VARINT_64)
  0UL
}

///|
/// Reads a `uint32` varint. Varints of up to ten bytes are accepted and
/// truncated to 32 bits, as in protobuf.
pub fn ProtobufReader::uint32(
  self : ProtobufReader,
) -> UInt32 raise ProtobufReaderError {
  self.varint64().to_uint()
}

///|
/// Reads an `int32` varint.
pub fn ProtobufReader::int32(
  self : ProtobufReader,
) -> Int32 raise ProtobufReaderError {
  self.varint64().to_uint().reinterpret_as_int()
}

///|
/// Reads a `sint32` varint, with the zigzag encoding.
pub fn ProtobufReader::sint32(
  self : ProtobufReader,
) -> Int32 raise ProtobufReaderError {
  let n = self.uint32()
  ((n >> 1) ^ (0U - (n & 1U))).reinterpret_as_int()
}

///|
/// Reads a `uint64` varint.
pub fn ProtobufReader::uint64(
  self : ProtobufReader,
) -> UInt64 raise ProtobufReaderError {
  self.varint64()
}

///|
/// Reads an `int64` varint.
pub fn ProtobufReader::int64(
  self : ProtobufReader,
) -> Int64 raise ProtobufReaderError {
  self.varint64().reinterpret_as_int64()
}

///|
/// Reads a `sint64` varint, with the zigzag encoding.
pub fn ProtobufReader::sint64(
  self : ProtobufReader,
) -> Int64 raise ProtobufReaderError {
  let n = self.varint64()
  ((n >> 1) ^ (0UL - (n & 1UL))).reinterpret_as_int64()
}

///|
/// Reads a `bool` varint: any nonzero value is `true`.
pub fn ProtobufReader::bool(
  self : ProtobufReader,
) -> Bool raise ProtobufReaderError {
  self.varint64() != 0UL
}

///|
/// Reads a little-endian `fixed32`.
pub fn ProtobufReader::fixed32(
  self : ProtobufReader,
) -> UInt32 raise ProtobufReaderError {
  self.need(4)
  let d = self.data
  let p = self.pos
  self.pos = p + 4
  d[p].to_uint() |
  (d[p + 1].to_uint() << 8) |
  (d[p + 2].to_uint() << 16) |
  (d[p + 3].to_uint() << 24)
}

///|
/// Reads a little-endian `sfixed32`.
pub fn ProtobufReader::sfixed32(
  self : ProtobufReader,
) -> Int32 raise ProtobufReaderError {
  self.fixed32().reinterpret_as_int()
}

///|
/// Reads a little-endian `fixed64`.
pub fn ProtobufReader::fixed64(
  self : ProtobufReader,
) -> UInt64 raise ProtobufReaderError {
  self.need(8)
  let lo = self.fixed32()
  let hi = self.fixed32()
  lo.to_uint64() | (hi.to_uint64() << 32)
}

///|
/// Reads a little-endian `sfixed64`.
pub fn ProtobufReader::sfixed64(
  self : ProtobufReader,
) -> Int64 raise ProtobufReaderError {
  self.fixed64().reinterpret_as_int64()
}

///|
/// Reads a little-endian 32-bit `float`.
pub fn ProtobufReader::float(
  self : ProtobufReader,
) -> Float raise ProtobufReaderError {
  Float::reinterpret_from_uint(self.fixed32())
}

///|
/// Reads a little-endian 64-bit `double`.
pub fn ProtobufReader::double(
  self : ProtobufReader,
) -> Double raise ProtobufReaderError {
  self.fixed64().reinterpret_as_double()
}

///|
/// Reads a length prefix and returns the absolute position where the data ends.
fn ProtobufReader::end(
  self : ProtobufReader,
) -> Int32 raise ProtobufReaderError {
  let length = self.length32()
  // Compared as unsigned, so lengths past 2^31 cannot wrap.
  if length > (self.limit - self.pos).reinterpret_as_uint() {
    self.fail(COMPLETE)
  }
  self.pos + length.reinterpret_as_int()
}

///|
/// Reads length-prefixed bytes, as an owned copy.
pub fn ProtobufReader::bytes(
  self : ProtobufReader,
) -> Bytes raise ProtobufReaderError {
  self.bytes_view().to_owned()
}

///|
/// Reads length-prefixed bytes as a view of the input, without copying.
pub fn ProtobufReader::bytes_view(
  self : ProtobufReader,
) -> BytesView raise ProtobufReaderError {
  let end = self.end()
  let out = self.data[self.pos:end]
  self.pos = end
  out
}

///|
/// Reads a length-prefixed UTF-8 string. Invalid UTF-8 raises by default;
/// `validate_utf8=false` replaces invalid sequences with U+FFFD instead. A byte
/// order mark is kept.
pub fn ProtobufReader::string(
  self : ProtobufReader,
  validate_utf8~ : Bool = true,
) -> String raise ProtobufReaderError {
  let end = self.end()
  let view = self.data[self.pos:end]
  let out = if validate_utf8 {
    @utf8.decode(view) catch {
      _ => {
        self.fail("valid UTF-8")
        ""
      }
    }
  } else {
    @utf8.decode_lossy(view)
  }
  self.pos = end
  out
}

///|
/// Reads a length prefix and returns a child reader restricted to its payload,
/// advancing this reader past the payload. The child shares the input and
/// reports the same offsets; it cannot read past the payload.
pub fn ProtobufReader::delimited(
  self : ProtobufReader,
) -> ProtobufReader raise ProtobufReaderError {
  let end = self.end()
  let child = { data: self.data, base: self.base, pos: self.pos, limit: end, }
  self.pos = end
  child
}

///|
/// The bytes from absolute position `start` to the current position.
fn ProtobufReader::span(self : ProtobufReader, start : Int32) -> BytesView {
  self.data[start:self.pos]
}

///|
/// The absolute position of the next byte, for `span`.
fn ProtobufReader::position(self : ProtobufReader) -> Int32 {
  self.pos
}

///|
/// Skips the value of the field of `tag`, including all of a group. Group
/// nesting is bounded by `max_depth` (512 by default) and uses an explicit
/// stack, so hostile input cannot exhaust the call stack. A zero limit rejects
/// groups but permits other wire types. A negative limit is treated as zero.
pub fn ProtobufReader::skip(
  self : ProtobufReader,
  tag : UInt32,
  max_depth~ : Int32 = max_group_depth,
) -> Unit raise ProtobufReaderError {
  let groups : Array[UInt32] = []
  let mut tag = tag
  while true {
    match (tag & 7U).reinterpret_as_int() {
      0 => ignore(self.varint64())
      1 => {
        self.need(8)
        self.pos += 8
      }
      2 => self.pos = self.end()
      3 => {
        if groups.length() >= max_depth {
          self.fail("groups nested at most \{max_depth.max(0)} deep")
        }
        groups.push(tag >> 3)
      }
      4 =>
        match groups.pop() {
          None =>
            self.fail(
              "a start group tag before the end group tag of field \{tag >> 3}",
            )
          Some(number) =>
            if tag >> 3 != number {
              self.fail("an end group tag for field \{number}")
            }
        }
      5 => {
        self.need(4)
        self.pos += 4
      }
      _ => self.fail("a wire type up to 5")
    }
    if groups.is_empty() {
      return
    }
    tag = self.tag()
  }
}

///|
let initial_size : Int32 = 256

///|
/// A writer of the protobuf wire format into one growing buffer.
///
/// The writer knows nothing about messages: the caller writes each tag and
/// value in the order it wants them on the wire. Writes chain: `w.tag(1, Len).string("a")`. A nested message or packed field is
/// written between `fork` and `join`, which fills in its length prefix.
pub struct ProtobufWriter {
  priv mut buf : FixedArray[Byte]
  priv mut pos : Int32
  // The starts of the length-delimited values that are not joined yet.
  priv forks : Array[Int32]
}

///|
/// Creates a writer.
pub fn ProtobufWriter::make() -> ProtobufWriter {
  { buf: FixedArray::make(0, b'\x00'), pos: 0, forks: [], }
}

///|
/// The number of bytes written since the writer was created or last finished.
pub fn ProtobufWriter::length(self : ProtobufWriter) -> Int32 {
  self.pos
}

///|
fn ProtobufWriter::ensure(self : ProtobufWriter, n : Int32) -> Unit {
  let need = self.pos + n
  if need <= self.buf.length() {
    return
  }
  let mut size = if self.buf.length() == 0 {
    initial_size
  } else {
    self.buf.length() * 2
  }
  while size < need {
    size = size * 2
  }
  let next = FixedArray::make(size, b'\x00')
  self.buf.blit_to(next, len=self.pos)
  self.buf = next
}

///|
/// Returns the written bytes, as an owned copy, and resets the writer, which
/// can then write a new message.
///
/// Panics when a `fork` is not joined: that is a bug in the caller.
pub fn ProtobufWriter::finish(self : ProtobufWriter) -> Bytes {
  if !self.forks.is_empty() {
    abort("ProtobufWriter::finish with a fork that is not joined")
  }
  let out = Bytes::from_array(self.buf[0:self.pos])
  self.pos = 0
  out
}

///|
/// Starts a length-delimited value, such as a nested message or a packed
/// repeated field, after its tag. `join` ends it.
pub fn ProtobufWriter::fork(self : ProtobufWriter) -> Unit {
  // A one-byte length placeholder, which `join` widens if needed.
  self.ensure(1)
  self.forks.push(self.pos)
  self.pos += 1
}

///|
/// Ends the length-delimited value of the last `fork`, filling in its length.
///
/// Panics without a matching `fork`: that is a bug in the caller.
pub fn ProtobufWriter::join(self : ProtobufWriter) -> Unit {
  guard self.forks.pop() is Some(start) else {
    abort("ProtobufWriter::join without a fork")
  }
  let length = self.pos - start - 1
  if length < 0x80 {
    self.buf[start] = length.to_byte()
    return
  }
  let mut size = 1
  let mut n = length.reinterpret_as_uint()
  while n > 0x7FU {
    size += 1
    n = n >> 7
  }
  let extra = size - 1
  self.ensure(extra)
  let buf = self.buf
  // Shift the payload right by `extra` bytes, from the end, as memmove does.
  let mut i = self.pos - 1
  while i > start {
    buf[i + extra] = buf[i]
    i -= 1
  }
  self.pos += extra
  let mut n = length.reinterpret_as_uint()
  let mut p = start
  while n > 0x7FU {
    buf[p] = ((n & 0x7FU) | 0x80U).to_byte()
    p += 1
    n = n >> 7
  }
  buf[p] = n.to_byte()
}

///|
/// The largest field number of the protobuf format.
pub const MAX_FIELD_NUMBER : Int32 = 536870911

///|
/// Writes a tag: a field number from 1 through `MAX_FIELD_NUMBER` and a wire
/// type.
///
/// Panics for a field number out of range: that is a bug in the caller.
pub fn ProtobufWriter::tag(
  self : ProtobufWriter,
  field_number : Int32,
  wire_type : WireType,
) -> Unit {
  if field_number < 1 || field_number > MAX_FIELD_NUMBER {
    abort(
      "ProtobufWriter::tag field_number must be from 1 through 536870911, got \{field_number}",
    )
  }
  self.uint32(
    (field_number.reinterpret_as_uint() << 3) |
    wire_type.to_int().reinterpret_as_uint(),
  )
}

///|
/// Writes a `uint32` varint.
pub fn ProtobufWriter::uint32(self : ProtobufWriter, n : UInt32) -> Unit {
  self.ensure(5)
  let buf = self.buf
  let mut n = n
  let mut p = self.pos
  while n > 0x7FU {
    buf[p] = ((n & 0x7FU) | 0x80U).to_byte()
    p += 1
    n = n >> 7
  }
  buf[p] = n.to_byte()
  self.pos = p + 1
}

///|
/// Writes a `uint64` varint.
pub fn ProtobufWriter::uint64(self : ProtobufWriter, n : UInt64) -> Unit {
  self.ensure(10)
  let buf = self.buf
  let mut n = n
  let mut p = self.pos
  while n > 0x7FUL {
    buf[p] = ((n & 0x7FUL) | 0x80UL).to_byte()
    p += 1
    n = n >> 7
  }
  buf[p] = n.to_byte()
  self.pos = p + 1
}

///|
/// Writes an `int32` varint. Negative values take ten bytes, as for `int64`.
pub fn ProtobufWriter::int32(self : ProtobufWriter, n : Int32) -> Unit {
  if n >= 0 {
    self.uint32(n.reinterpret_as_uint())
  } else {
    self.uint64(n.to_int64().reinterpret_as_uint64())
  }
}

///|
/// Writes a `sint32` varint, with the zigzag encoding.
pub fn ProtobufWriter::sint32(self : ProtobufWriter, n : Int32) -> Unit {
  self.uint32(((n << 1) ^ (n >> 31)).reinterpret_as_uint())
}

///|
/// Writes an `int64` varint. Negative values take ten bytes.
pub fn ProtobufWriter::int64(self : ProtobufWriter, n : Int64) -> Unit {
  self.uint64(n.reinterpret_as_uint64())
}

///|
/// Writes a `sint64` varint, with the zigzag encoding.
pub fn ProtobufWriter::sint64(self : ProtobufWriter, n : Int64) -> Unit {
  self.uint64(((n << 1) ^ (n >> 63)).reinterpret_as_uint64())
}

///|
/// Writes a `bool` varint.
pub fn ProtobufWriter::bool(self : ProtobufWriter, value : Bool) -> Unit {
  self.ensure(1)
  self.buf[self.pos] = if value { b'\x01' } else { b'\x00' }
  self.pos += 1
}

///|
/// Writes a little-endian `fixed32`.
pub fn ProtobufWriter::fixed32(self : ProtobufWriter, n : UInt32) -> Unit {
  self.ensure(4)
  let buf = self.buf
  let p = self.pos
  buf[p] = n.to_byte()
  buf[p + 1] = (n >> 8).to_byte()
  buf[p + 2] = (n >> 16).to_byte()
  buf[p + 3] = (n >> 24).to_byte()
  self.pos = p + 4
}

///|
/// Writes a little-endian `sfixed32`.
pub fn ProtobufWriter::sfixed32(self : ProtobufWriter, n : Int32) -> Unit {
  self.fixed32(n.reinterpret_as_uint())
}

///|
/// Writes a little-endian `fixed64`.
pub fn ProtobufWriter::fixed64(self : ProtobufWriter, n : UInt64) -> Unit {
  self.fixed32(n.to_uint())
  self.fixed32((n >> 32).to_uint())
}

///|
/// Writes a little-endian `sfixed64`.
pub fn ProtobufWriter::sfixed64(self : ProtobufWriter, n : Int64) -> Unit {
  self.fixed64(n.reinterpret_as_uint64())
}

///|
/// Writes a little-endian 32-bit `float`.
pub fn ProtobufWriter::float(self : ProtobufWriter, n : Float) -> Unit {
  // Effect / JS write the canonical quiet NaN 0x7fc0_0000. MoonBit NaNs may
  // differ in payload or sign bit.
  let bits = if n.to_double().is_nan() {
    0x7FC00000U
  } else {
    n.reinterpret_as_uint()
  }
  self.fixed32(bits)
}

///|
/// Writes a little-endian 64-bit `double`.
pub fn ProtobufWriter::double(self : ProtobufWriter, n : Double) -> Unit {
  // Effect / JS write the canonical quiet NaN 0x7ff8_0000_0000_0000.
  let bits = if n.is_nan() {
    0x7FF8000000000000UL
  } else {
    n.reinterpret_as_uint64()
  }
  self.fixed64(bits)
}

///|
/// Writes length-prefixed bytes.
pub fn ProtobufWriter::bytes(self : ProtobufWriter, bytes : BytesView) -> Unit {
  self.uint32(bytes.length().reinterpret_as_uint())
  self.raw(bytes)
}

///|
/// Writes bytes as they are, without a length prefix, such as fields that are
/// already encoded.
pub fn ProtobufWriter::raw(self : ProtobufWriter, bytes : BytesView) -> Unit {
  let n = bytes.length()
  self.ensure(n)
  self.buf.blit_from_bytesview(self.pos, bytes)
  self.pos += n
}

///|
/// Writes a length-prefixed UTF-8 string. Unpaired UTF-16 surrogates are
/// written as U+FFFD, as `TextEncoder` writes them.
pub fn ProtobufWriter::string(self : ProtobufWriter, s : StringView) -> Unit {
  let n = s.length()
  // The UTF-8 length first, so the prefix is written once.
  let mut size = 0
  let mut i = 0
  while i < n {
    let c = s.unsafe_get(i).to_int()
    if c < 0x80 {
      size += 1
    } else if c < 0x800 {
      size += 2
    } else if c >= 0xD800 && c <= 0xDBFF && i + 1 < n {
      let next = s.unsafe_get(i + 1).to_int()
      if next >= 0xDC00 && next <= 0xDFFF {
        size += 4
        i += 1
      } else {
        size += 3
      }
    } else {
      size += 3
    }
    i += 1
  }
  self.uint32(size.reinterpret_as_uint())
  self.ensure(size)
  let buf = self.buf
  let mut p = self.pos
  let mut i = 0
  while i < n {
    let mut c = s.unsafe_get(i).to_int()
    if c < 0x80 {
      buf[p] = c.to_byte()
      p += 1
    } else if c < 0x800 {
      buf[p] = (0xC0 | (c >> 6)).to_byte()
      buf[p + 1] = (0x80 | (c & 0x3F)).to_byte()
      p += 2
    } else {
      let mut wide = false
      if c >= 0xD800 && c <= 0xDFFF {
        let next = if i + 1 < n { s.unsafe_get(i + 1).to_int() } else { 0 }
        if c <= 0xDBFF && next >= 0xDC00 && next <= 0xDFFF {
          let cp = 0x10000 + ((c - 0xD800) << 10) + (next - 0xDC00)
          buf[p] = (0xF0 | (cp >> 18)).to_byte()
          buf[p + 1] = (0x80 | ((cp >> 12) & 0x3F)).to_byte()
          buf[p + 2] = (0x80 | ((cp >> 6) & 0x3F)).to_byte()
          buf[p + 3] = (0x80 | (cp & 0x3F)).to_byte()
          p += 4
          i += 1
          wide = true
        } else {
          // A lone surrogate is written as U+FFFD.
          c = 0xFFFD
        }
      }
      if !wide {
        buf[p] = (0xE0 | (c >> 12)).to_byte()
        buf[p + 1] = (0x80 | ((c >> 6) & 0x3F)).to_byte()
        buf[p + 2] = (0x80 | (c & 0x3F)).to_byte()
        p += 3
      }
    }
    i += 1
  }
  self.pos = p
}
