/// Strict ITU-T X.690 DER writer with canonical SET OF sorting.
/// Ported from AFK-surf/pion-packages `asn1` (MIT); see NOTICE.
/// The generic `DerElement` tree encoder is intentionally omitted;
/// structured writers (SEQUENCE/SET/EXPLICIT wrapping of already-encoded
/// content) cover X.509 construction.

///|
/// Growable DER byte buffer writer.
pub struct DerWriter {
  buf : Buffer
}

///|
/// Create a new `DerWriter`.
pub fn DerWriter::new() -> DerWriter {
  { buf: Buffer(), }
}

///|
/// Create a `DerWriter` with an initial capacity hint.
pub fn DerWriter::with_capacity(cap : Int32) -> DerWriter {
  { buf: Buffer(capacity=if cap < 16 { 16 } else { cap }), }
}

///|
/// Encode an X.690 identifier octet for short tags (or the high-tag
/// sentinel `31`).
pub fn encode_tag_first_byte(
  cls : TagClass,
  constructed : Bool,
  num : Int32,
) -> Int32 {
  let prefix = (cls.code() << 6) | (if constructed { 0x20 } else { 0 })
  let low = if num < 31 { num & 0x1F } else { 0x1F }
  prefix | low
}

///|
/// Append one byte.
pub fn DerWriter::push_byte(self : DerWriter, b : Byte) -> Unit {
  self.buf.write_byte(b)
}

///|
/// Append raw bytes.
pub fn DerWriter::push_bytes(self : DerWriter, data : Bytes) -> Unit {
  self.buf.write_bytesview(data[:])
}

///|
/// Write a DER identifier (short or high-tag form).
fn DerWriter::write_tag(self : DerWriter, tag : Tag) -> Unit {
  if tag.number < 31 {
    self.push_byte(
      encode_tag_first_byte(tag.tag_class, tag.constructed, tag.number).to_byte(),
    )
  } else {
    self.push_byte(
      encode_tag_first_byte(tag.tag_class, tag.constructed, 31).to_byte(),
    )
    let tmp : Array[Byte] = []
    let mut x = tag.number
    tmp.push((x & 0x7F).to_byte())
    x = x >> 7
    while x > 0 {
      tmp.push(((x & 0x7F) | 0x80).to_byte())
      x = x >> 7
    }
    let mut i = tmp.length() - 1
    while i >= 0 {
      self.push_byte(tmp[i])
      i -= 1
    }
  }
}

///|
/// Write a DER definite length (minimal form).
fn DerWriter::write_length(self : DerWriter, len : Int32) -> Unit {
  let nbytes = der_length_encoded_size(len)
  if nbytes == 1 {
    self.push_byte(len.to_byte())
  } else if nbytes == 2 {
    self.push_byte((0x81).to_byte())
    self.push_byte(len.to_byte())
  } else if nbytes == 3 {
    self.push_byte((0x82).to_byte())
    self.push_byte(((len >> 8) & 0xFF).to_byte())
    self.push_byte((len & 0xFF).to_byte())
  } else if nbytes == 4 {
    self.push_byte((0x83).to_byte())
    self.push_byte(((len >> 16) & 0xFF).to_byte())
    self.push_byte(((len >> 8) & 0xFF).to_byte())
    self.push_byte((len & 0xFF).to_byte())
  } else {
    self.push_byte((0x84).to_byte())
    self.push_byte(((len >> 24) & 0xFF).to_byte())
    self.push_byte(((len >> 16) & 0xFF).to_byte())
    self.push_byte(((len >> 8) & 0xFF).to_byte())
    self.push_byte((len & 0xFF).to_byte())
  }
}

///|
/// Finalize and return the written DER bytes.
pub fn DerWriter::to_bytes(self : DerWriter) -> Bytes {
  self.buf.to_bytes()
}

///|
/// Write a raw TLV element.
pub fn DerWriter::write_tlv(
  self : DerWriter,
  tag : Tag,
  content : Bytes,
) -> Unit {
  self.write_tag(tag)
  self.write_length(content.length())
  self.push_bytes(content)
}

///|
/// Write a DER BOOLEAN.
pub fn DerWriter::write_bool(self : DerWriter, v : Bool) -> Unit {
  self.push_byte((0x01).to_byte())
  self.push_byte((0x01).to_byte())
  self.push_byte((if v { 0xFF } else { 0x00 }).to_byte())
}

///|
/// Write a DER INTEGER from raw big-endian two's-complement bytes
/// (canonicalized: redundant leading 0x00/0xFF stripped).
pub fn DerWriter::write_integer_bytes(self : DerWriter, raw : Bytes) -> Unit {
  let n = raw.length()
  if n == 0 {
    self.write_int64(0L)
    return ()
  }
  let mut start = 0
  while start + 1 < n {
    let b0 = raw[start].to_int()
    let b1 = raw[start + 1].to_int()
    if (b0 == 0x00 && (b1 & 0x80) == 0) || (b0 == 0xFF && (b1 & 0x80) != 0) {
      start += 1
    } else {
      break
    }
  }
  self.write_length_header(tag_integer, raw, start)
}

///|
/// Header + sliced content for `write_integer_bytes` (kept separate so
/// the canonicalization reads linearly).
fn DerWriter::write_length_header(
  self : DerWriter,
  tag : Tag,
  raw : Bytes,
  start : Int32,
) -> Unit {
  self.write_tag(tag)
  self.write_length(raw.length() - start)
  let mut i = start
  while i < raw.length() {
    self.push_byte(raw[i])
    i += 1
  }
}

///|
/// Write a DER INTEGER from signed `Int64`.
pub fn DerWriter::write_int64(self : DerWriter, v : Int64) -> Unit {
  let tmp : Array[Byte] = []
  let mut x = v
  let mut i = 0
  while i < 8 {
    tmp.push((x & 0xFFL).to_int().to_byte())
    x = x >> 8
    i += 1
  }
  // tmp is little-endian; emit from the most-significant needed byte.
  let mut start = 7
  while start > 0 {
    let b = tmp[start].to_int()
    let next = tmp[start - 1].to_int()
    if (b == 0x00 && (next & 0x80) == 0) || (b == 0xFF && (next & 0x80) != 0) {
      start -= 1
    } else {
      break
    }
  }
  let count = start + 1
  self.push_byte((0x02).to_byte())
  self.push_byte(count.to_byte())
  let mut k = start
  while k >= 0 {
    self.push_byte(tmp[k])
    k -= 1
  }
}

///|
/// Write a DER INTEGER from unsigned `UInt64`.
pub fn DerWriter::write_uint64(self : DerWriter, v : UInt64) -> Unit {
  let tmp : Array[Byte] = []
  let mut x = v
  let mut i = 0
  while i < 8 {
    tmp.push((x & 0xFFUL).to_int().to_byte())
    x = x >> 8
    i += 1
  }
  let mut start = 7
  while start > 0 {
    if tmp[start].to_int() == 0 && (tmp[start - 1].to_int() & 0x80) == 0 {
      start -= 1
    } else {
      break
    }
  }
  // Sign bit: prepend 0x00 when the top bit is set.
  let need_sign_pad = (tmp[start].to_int() & 0x80) != 0
  let count = start + 1 + (if need_sign_pad { 1 } else { 0 })
  self.push_byte((0x02).to_byte())
  self.push_byte(count.to_byte())
  if need_sign_pad {
    self.push_byte((0x00).to_byte())
  }
  let mut k = start
  while k >= 0 {
    self.push_byte(tmp[k])
    k -= 1
  }
}

///|
/// Write a DER BIT STRING with `unused_bits` (0..=7) zero padding bits.
pub fn DerWriter::write_bit_string(
  self : DerWriter,
  unused_bits : Int32,
  data : Bytes,
) -> Unit raise Asn1Error {
  if unused_bits < 0 || unused_bits > 7 {
    raise asn1_error_msg(
      NonCanonical,
      0,
      "BIT STRING unused_bits must be 0..=7",
    )
  }
  let n = data.length()
  if n == 0 && unused_bits != 0 {
    raise asn1_error_msg(
      NonCanonical,
      0,
      "empty BIT STRING must have unused_bits == 0",
    )
  }
  if n > 0 && unused_bits > 0 {
    let mask = (1 << unused_bits) - 1
    if (data[n - 1].to_int() & mask) != 0 {
      raise asn1_error_msg(
        NonCanonical,
        n - 1,
        "BIT STRING unused trailing bits must be 0",
      )
    }
  }
  self.write_tag(tag_bit_string)
  self.write_length(n + 1)
  self.push_byte(unused_bits.to_byte())
  self.push_bytes(data)
}

///|
/// Write a DER OCTET STRING.
pub fn DerWriter::write_octet_string(self : DerWriter, data : Bytes) -> Unit {
  self.write_tlv(tag_octet_string, data)
}

///|
/// Write a DER NULL.
pub fn DerWriter::write_null(self : DerWriter) -> Unit {
  self.push_byte((0x05).to_byte())
  self.push_byte((0x00).to_byte())
}

///|
/// Write a DER OBJECT IDENTIFIER from dotted string.
pub fn DerWriter::write_oid_str(
  self : DerWriter,
  oid : String,
) -> Unit raise Asn1Error {
  let raw = encode_oid_bytes(parse_oid_str(oid))
  self.write_tlv(tag_oid, raw)
}

///|
/// Write a DER UTF8String.
pub fn DerWriter::write_utf8_string(self : DerWriter, s : String) -> Unit {
  self.write_tlv(tag_utf8_string, @utf8.encode(s))
}

///|
/// Write a DER PrintableString with charset validation.
pub fn DerWriter::write_printable_string(
  self : DerWriter,
  s : String,
) -> Unit raise Asn1Error {
  let b = @utf8.encode(s)
  let mut i = 0
  while i < b.length() {
    if !is_printable_byte(b[i].to_int()) {
      raise asn1_error_msg(
        InvalidString,
        i,
        "invalid PrintableString character",
      )
    }
    i += 1
  }
  self.write_tlv(tag_printable_string, b)
}

///|
/// Write a DER IA5String (ASCII-only) with validation.
pub fn DerWriter::write_ia5_string(
  self : DerWriter,
  s : String,
) -> Unit raise Asn1Error {
  let b = @utf8.encode(s)
  let mut i = 0
  while i < b.length() {
    if b[i].to_int() >= 0x80 {
      raise asn1_error_msg(InvalidString, i, "non-ASCII byte in IA5String")
    }
    i += 1
  }
  let ia5_tag : Tag = {
    tag_class: Universal,
    constructed: false,
    number: 0x16,
  }
  self.write_tlv(ia5_tag, b)
}

///|
/// Write a DER SEQUENCE wrapping `content`.
pub fn DerWriter::write_sequence(self : DerWriter, content : Bytes) -> Unit {
  self.write_tlv(tag_sequence, content)
}

///|
/// Write a DER SET wrapping `content` (caller supplies canonical order).
pub fn DerWriter::write_set(self : DerWriter, content : Bytes) -> Unit {
  self.write_tlv(tag_set, content)
}

///|
/// Lexicographic byte comparison returning -1/0/1 by content then length.
fn compare_bytes_lex(a : Bytes, b : Bytes) -> Int32 {
  let na = a.length()
  let nb = b.length()
  let lim = if na < nb { na } else { nb }
  let mut i = 0
  while i < lim {
    let ba = a[i].to_int()
    let bb = b[i].to_int()
    if ba != bb {
      return ba - bb
    }
    i += 1
  }
  na - nb
}

///|
/// Write a DER SET OF with canonical lexicographical sorting of encoded
/// elements (ITU-T X.690 §11.6).
pub fn DerWriter::write_set_of_sorted(
  self : DerWriter,
  elements : ArrayView[Bytes],
) -> Unit {
  let n = elements.length()
  let sorted : Array[Bytes] = []
  let mut i = 0
  while i < n {
    sorted.push(elements[i])
    i += 1
  }
  // Insertion sort (stable; SET OF sizes are small in practice).
  i = 1
  while i < n {
    let key = sorted[i]
    let mut j = i - 1
    while j >= 0 && compare_bytes_lex(sorted[j], key) > 0 {
      sorted[j + 1] = sorted[j]
      j -= 1
    }
    sorted[j + 1] = key
    i += 1
  }
  let mut total = 0
  i = 0
  while i < n {
    total += sorted[i].length()
    i += 1
  }
  self.write_tag(tag_set)
  self.write_length(total)
  i = 0
  while i < n {
    self.push_bytes(sorted[i])
    i += 1
  }
}

///|
/// Write an EXPLICIT context-specific `[tag_num]` constructed element.
pub fn DerWriter::write_explicit_context(
  self : DerWriter,
  tag_num : Int32,
  content : Bytes,
) -> Unit {
  self.write_tlv(Tag::context(tag_num, true), content)
}

///|
/// Write an IMPLICIT context-specific primitive element.
pub fn DerWriter::write_implicit_context(
  self : DerWriter,
  tag_num : Int32,
  content : Bytes,
) -> Unit {
  self.write_tlv(Tag::context(tag_num, false), content)
}

///|
/// Write a DER UTCTime from Unix seconds (1950..2049).
pub fn DerWriter::write_utc_time(self : DerWriter, unix_sec : Int64) -> Unit {
  self.write_tlv(tag_utc_time, @utf8.encode(format_utc_time(unix_sec)))
}

///|
/// Write a DER GeneralizedTime from Unix seconds.
pub fn DerWriter::write_generalized_time(
  self : DerWriter,
  unix_sec : Int64,
) -> Unit {
  self.write_tlv(
    tag_generalized_time,
    @utf8.encode(format_generalized_time(unix_sec)),
  )
}
