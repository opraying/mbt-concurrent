/// Strict ITU-T X.690 DER cursor reader: definite minimal lengths,
/// high-tag numbers, canonical BOOLEAN/INTEGER/BIT STRING checks, and
/// constructed sub-readers (SEQUENCE / SET / EXPLICIT context).
/// Ported from AFK-surf/pion-packages `asn1` (MIT); see NOTICE.

///|
/// Zero-copy slice reader over a DER `Bytes` buffer. Sub-readers share
/// the same underlying buffer with absolute offsets (error offsets are
/// absolute too).
pub struct DerReader {
  data : Bytes
  mut pos : Int32
  end : Int32
}

///|
/// Create a `DerReader` covering the entire buffer.
pub fn DerReader::make(data : Bytes) -> DerReader {
  { data, pos: 0, end: data.length(), }
}

///|
/// Create a `DerReader` covering `[start, end)`.
pub fn DerReader::slice(data : Bytes, start : Int32, end : Int32) -> DerReader {
  { data, pos: start, end, }
}

///|
/// Current absolute position.
pub fn DerReader::pos(self : DerReader) -> Int32 {
  self.pos
}

///|
/// The underlying buffer.
pub fn DerReader::data(self : DerReader) -> Bytes {
  self.data
}

///|
/// End offset (exclusive) of this reader's view.
pub fn DerReader::end(self : DerReader) -> Int32 {
  self.end
}

///|
/// Number of unread bytes remaining.
pub fn DerReader::remaining(self : DerReader) -> Int32 {
  self.end - self.pos
}

///|
/// Whether the reader has reached its end.
pub fn DerReader::is_eof(self : DerReader) -> Bool {
  self.pos >= self.end
}

///|
/// Decode the tag class from an X.690 identifier octet (bits 7..6).
pub fn decode_tag_class_byte(b0 : Int32) -> TagClass {
  tag_class_from_code((b0 >> 6) & 3)
}

///|
/// Decode the constructed/primitive flag from an identifier octet.
pub fn decode_tag_constructed_byte(b0 : Int32) -> Bool {
  (b0 & 0x20) != 0
}

///|
/// X.690 §11.1 DER BOOLEAN canonical byte check (`0x00`/`0xFF`).
pub fn is_canonical_der_bool_byte(v : Int32) -> Bool {
  v == 0x00 || v == 0xFF
}

///|
/// X.690 DER INTEGER minimal two's-complement leading-pair check.
pub fn is_canonical_der_int_pair(b0 : Int32, b1 : Int32) -> Bool {
  if b0 == 0x00 && (b1 & 0x80) == 0 {
    false
  } else if b0 == 0xFF && (b1 & 0x80) != 0 {
    false
  } else {
    true
  }
}

///|
/// X.690 §8.6 / §11.2.2 DER BIT STRING trailing-bit padding check.
pub fn is_valid_bit_string_padding(
  data_len : Int32,
  unused_bits : Int32,
  last_byte : Int32,
) -> Bool {
  if unused_bits < 0 || unused_bits > 7 {
    false
  } else if data_len == 0 {
    unused_bits == 0
  } else if unused_bits == 0 {
    true
  } else {
    let mask = (1 << unused_bits) - 1
    (last_byte & mask) == 0
  }
}

///|
/// X.690 §8.1.3 / §10.1 canonical DER length byte count.
pub fn der_length_encoded_size(len : Int32) -> Int32 {
  if len < 0x80 {
    1
  } else if len <= 0xFF {
    2
  } else if len <= 0xFFFF {
    3
  } else if len <= 0xFFFFFF {
    4
  } else {
    5
  }
}

///|
/// Copy a byte range into a fresh `Bytes`.
fn der_slice(data : Bytes, start : Int32, end : Int32) -> Bytes {
  let buf = Buffer(capacity=end - start)
  let mut i = start
  while i < end {
    buf.write_byte(data[i])
    i += 1
  }
  buf.to_bytes()
}

///|
/// Decode a tag starting at `pos`; returns tag and position after it.
fn decode_tag_at(
  data : Bytes,
  pos : Int32,
  end : Int32,
) -> (Tag, Int32) raise Asn1Error {
  if pos >= end {
    raise asn1_error(UnexpectedEof, pos)
  }
  let b0 = data[pos].to_int()
  let tag_class = decode_tag_class_byte(b0)
  let constructed = decode_tag_constructed_byte(b0)
  let low = b0 & 0x1F
  if low < 31 {
    return (Tag::{ tag_class, constructed, number: low, }, pos + 1)
  }
  // High-tag-number form (ITU-T X.690 §8.1.2.4)
  let mut p = pos + 1
  if p >= end {
    raise asn1_error(UnexpectedEof, p)
  }
  let first = data[p].to_int()
  if first == 0x80 {
    raise asn1_error_msg(NonCanonical, p, "high tag number has leading 0x80")
  }
  let mut num : Int32 = 0
  let mut cont = true
  while cont {
    if p >= end {
      raise asn1_error(UnexpectedEof, p)
    }
    let b = data[p].to_int()
    p += 1
    if num > 0x7FFFFFFF >> 7 {
      raise asn1_error_msg(InvalidTag, pos, "high tag number overflow")
    }
    num = (num << 7) | (b & 0x7F)
    cont = (b & 0x80) != 0
  }
  if num < 31 {
    raise asn1_error_msg(
      NonCanonical,
      pos,
      "tag number < 31 encoded in high-tag form",
    )
  }
  (Tag::{ tag_class, constructed, number: num, }, p)
}

///|
/// Decode a full TLV header starting at `pos`.
fn decode_header_at(
  data : Bytes,
  pos : Int32,
  end : Int32,
) -> DerHeader raise Asn1Error {
  if pos >= end {
    raise asn1_error(UnexpectedEof, pos)
  }
  let b0 = data[pos].to_int()
  let low = b0 & 0x1F
  let mut tag : Tag = tag_null
  let mut len_pos = pos + 1
  if low < 31 {
    tag = Tag::{
      tag_class: decode_tag_class_byte(b0),
      constructed: decode_tag_constructed_byte(b0),
      number: low,
    }
  } else {
    let (t, lp) = decode_tag_at(data, pos, end)
    tag = t
    len_pos = lp
  }
  if len_pos >= end {
    raise asn1_error(UnexpectedEof, len_pos)
  }
  let l0 = data[len_pos].to_int()
  let mut content_start = len_pos + 1
  let mut content_len : Int32 = 0
  if l0 < 0x80 {
    content_len = l0
  } else if l0 == 0x80 {
    raise asn1_error(IndefiniteLength, len_pos)
  } else {
    let num_octets = l0 & 0x7F
    if num_octets > 4 {
      raise asn1_error_msg(InvalidLength, len_pos, "length exceeds 4 octets")
    }
    if len_pos + 1 + num_octets > end {
      raise asn1_error(UnexpectedEof, len_pos + 1)
    }
    let first_len_byte = data[len_pos + 1].to_int()
    if first_len_byte == 0 {
      raise asn1_error_msg(
        NonCanonical,
        len_pos,
        "non-minimal length (leading 0x00)",
      )
    }
    if num_octets == 4 && first_len_byte >= 0x80 {
      raise asn1_error_msg(InvalidLength, len_pos, "length exceeds 2 GiB")
    }
    let mut acc : Int32 = 0
    let mut i = 0
    while i < num_octets {
      acc = (acc << 8) | data[len_pos + 1 + i].to_int()
      i += 1
    }
    if acc < 0x80 {
      raise asn1_error_msg(
        NonCanonical,
        len_pos,
        "short length encoded in long form",
      )
    }
    content_len = acc
    content_start = len_pos + 1 + num_octets
  }
  if content_len < 0 || content_len > end - content_start {
    raise asn1_error(UnexpectedEof, content_start)
  }
  {
    tag,
    tlv_start: pos,
    content_start,
    content_len,
    tlv_end: content_start + content_len,
  }
}

///|
/// Peek the next tag without advancing.
pub fn DerReader::peek_tag(self : DerReader) -> Tag raise Asn1Error {
  let (tag, _) = decode_tag_at(self.data, self.pos, self.end)
  tag
}

///|
/// Read the next strict DER TLV header and advance to `tlv_end`.
pub fn DerReader::read_header(self : DerReader) -> DerHeader raise Asn1Error {
  let h = decode_header_at(self.data, self.pos, self.end)
  self.pos = h.tlv_end
  h
}

///|
/// Read the next TLV and return its full encoded bytes.
pub fn DerReader::read_tlv_bytes(self : DerReader) -> Bytes raise Asn1Error {
  let h = self.read_header()
  der_slice(self.data, h.tlv_start, h.tlv_end)
}

///|
/// Read a strict DER BOOLEAN (`0x00` or `0xFF` only).
pub fn DerReader::read_bool(self : DerReader) -> Bool raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_boolean) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected BOOLEAN")
  }
  if h.content_len != 1 {
    raise asn1_error_msg(
      NonCanonical,
      h.content_start,
      "BOOLEAN length must be 1",
    )
  }
  let v = self.data[h.content_start].to_int()
  if !is_canonical_der_bool_byte(v) {
    raise asn1_error_msg(
      NonCanonical,
      h.content_start,
      "DER BOOLEAN must be 0x00 or 0xFF",
    )
  }
  v == 0xFF
}

///|
/// Validate a DER INTEGER content slice (non-empty, minimal).
fn validate_der_integer_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
) -> Unit raise Asn1Error {
  if len <= 0 {
    raise asn1_error_msg(NonCanonical, start, "INTEGER must not be empty")
  }
  if len >= 2 {
    let b0 = data[start].to_int()
    let b1 = data[start + 1].to_int()
    if !is_canonical_der_int_pair(b0, b1) {
      if b0 == 0x00 {
        raise asn1_error_msg(
          NonCanonical,
          start,
          "INTEGER has redundant leading 0x00",
        )
      }
      raise asn1_error_msg(
        NonCanonical,
        start,
        "INTEGER has redundant leading 0xFF",
      )
    }
  }
}

///|
/// Read a strict DER INTEGER as raw minimal two's-complement bytes.
pub fn DerReader::read_integer_bytes(self : DerReader) -> Bytes raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_integer) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected INTEGER")
  }
  validate_der_integer_slice(self.data, h.content_start, h.content_len)
  der_slice(self.data, h.content_start, h.tlv_end)
}

///|
/// Read a strict DER INTEGER as signed `Int64`.
pub fn DerReader::read_int64(self : DerReader) -> Int64 raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_integer) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected INTEGER")
  }
  validate_der_integer_slice(self.data, h.content_start, h.content_len)
  if h.content_len > 8 {
    raise asn1_error_msg(
      IntegerOverflow,
      h.content_start,
      "INTEGER exceeds Int64",
    )
  }
  let b0 = self.data[h.content_start].to_int()
  let mut acc : Int64 = if (b0 & 0x80) != 0 { -1L } else { 0L }
  let mut i = 0
  while i < h.content_len {
    acc = (acc << 8) | self.data[h.content_start + i].to_int().to_int64()
    i += 1
  }
  acc
}

///|
/// Read a strict DER non-negative INTEGER as `UInt64`.
pub fn DerReader::read_uint64(self : DerReader) -> UInt64 raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_integer) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected INTEGER")
  }
  validate_der_integer_slice(self.data, h.content_start, h.content_len)
  let b0 = self.data[h.content_start].to_int()
  if (b0 & 0x80) != 0 {
    raise asn1_error_msg(
      IntegerOverflow,
      h.content_start,
      "negative INTEGER for UInt64",
    )
  }
  let mut start = h.content_start
  let mut len = h.content_len
  if b0 == 0 && len > 1 {
    start += 1
    len -= 1
  }
  if len > 8 {
    raise asn1_error_msg(
      IntegerOverflow,
      h.content_start,
      "INTEGER exceeds UInt64",
    )
  }
  let mut acc = 0UL
  let mut i = 0
  while i < len {
    acc = (acc << 8) |
      self.data[start + i].to_int().to_int64().reinterpret_as_uint64()
    i += 1
  }
  acc
}

///|
/// Read a strict DER BIT STRING.
pub fn DerReader::read_bit_string(
  self : DerReader,
) -> BitString raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_bit_string) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected BIT STRING")
  }
  if h.content_len < 1 {
    raise asn1_error_msg(
      NonCanonical,
      h.content_start,
      "BIT STRING must have at least 1 byte",
    )
  }
  let unused = self.data[h.content_start].to_int()
  let payload_len = h.content_len - 1
  let last = if payload_len > 0 { self.data[h.tlv_end - 1].to_int() } else { 0 }
  if !is_valid_bit_string_padding(payload_len, unused, last) {
    raise asn1_error_msg(
      NonCanonical,
      h.content_start,
      "invalid DER BIT STRING padding",
    )
  }
  if payload_len == 0 {
    return { unused_bits: 0, bytes: Bytes::make(0, b'\x00'), }
  }
  {
    unused_bits: unused,
    bytes: der_slice(self.data, h.content_start + 1, h.tlv_end),
  }
}

///|
/// Read a strict DER OCTET STRING.
pub fn DerReader::read_octet_string(self : DerReader) -> Bytes raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_octet_string) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected OCTET STRING")
  }
  der_slice(self.data, h.content_start, h.tlv_end)
}

///|
/// Read a strict DER NULL (length 0).
pub fn DerReader::read_null(self : DerReader) -> Unit raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_null) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected NULL")
  }
  if h.content_len != 0 {
    raise asn1_error_msg(
      NonCanonical,
      h.content_start,
      "NULL must have length 0",
    )
  }
}

///|
/// Read a strict DER OBJECT IDENTIFIER.
pub fn DerReader::read_oid(self : DerReader) -> Oid raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_oid) {
    raise asn1_error_msg(
      UnexpectedTag,
      h.tlv_start,
      "expected OBJECT IDENTIFIER",
    )
  }
  decode_oid_slice(self.data, h.content_start, h.content_len)
}

///|
/// Read a strict DER OBJECT IDENTIFIER as its dotted string.
pub fn DerReader::read_oid_str(self : DerReader) -> String raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_oid) {
    raise asn1_error_msg(
      UnexpectedTag,
      h.tlv_start,
      "expected OBJECT IDENTIFIER",
    )
  }
  decode_oid_str_slice(self.data, h.content_start, h.content_len)
}

///|
/// Read a SEQUENCE and return a sub-reader over its contents.
pub fn DerReader::read_sequence(self : DerReader) -> DerReader raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_sequence) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected SEQUENCE")
  }
  { data: self.data, pos: h.content_start, end: h.tlv_end, }
}

///|
/// Read a SET and return a sub-reader over its contents.
pub fn DerReader::read_set(self : DerReader) -> DerReader raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_set) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected SET")
  }
  { data: self.data, pos: h.content_start, end: h.tlv_end, }
}

///|
/// Read an EXPLICIT context-specific `[n]` wrapper and return a
/// sub-reader over its contents.
pub fn DerReader::read_explicit_context(
  self : DerReader,
  tag_num : Int32,
) -> DerReader raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(Tag::context(tag_num, true)) {
    raise asn1_error_msg(
      UnexpectedTag,
      h.tlv_start,
      "expected explicit context tag",
    )
  }
  { data: self.data, pos: h.content_start, end: h.tlv_end, }
}

///|
/// Skip one TLV element.
pub fn DerReader::skip_element(self : DerReader) -> Unit raise Asn1Error {
  ignore(self.read_header())
}

///|
/// Validate an IMPLICIT BIT STRING content slice (unique identifiers).
fn validate_implicit_bit_string_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
) -> BitString raise Asn1Error {
  if len < 1 {
    raise asn1_error_msg(
      NonCanonical,
      start,
      "BIT STRING must have at least 1 byte",
    )
  }
  let unused = data[start].to_int()
  if unused > 7 {
    raise asn1_error_msg(NonCanonical, start, "BIT STRING unused_bits > 7")
  }
  if len == 1 {
    if unused != 0 {
      raise asn1_error_msg(
        NonCanonical,
        start,
        "empty BIT STRING must have unused_bits == 0",
      )
    }
    return { unused_bits: 0, bytes: Bytes::make(0, b'\x00'), }
  }
  if unused > 0 {
    let last = data[start + len - 1].to_int()
    let mask = (1 << unused) - 1
    if (last & mask) != 0 {
      raise asn1_error_msg(
        NonCanonical,
        start + len - 1,
        "BIT STRING has non-zero unused trailing bits",
      )
    }
  }
  { unused_bits: unused, bytes: der_slice(data, start + 1, start + len), }
}

///|
/// Read a strict DER UTCTime as Unix seconds.
pub fn DerReader::read_utc_time(self : DerReader) -> Int64 raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_utc_time) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected UTCTime")
  }
  parse_utc_time_slice(self.data, h.content_start, h.content_len)
}

///|
/// Read a strict DER GeneralizedTime as Unix seconds.
pub fn DerReader::read_generalized_time(
  self : DerReader,
) -> Int64 raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_generalized_time) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected GeneralizedTime")
  }
  parse_generalized_time_slice(self.data, h.content_start, h.content_len)
}

///|
/// Read either UTCTime or GeneralizedTime as Unix seconds.
pub fn DerReader::read_time(self : DerReader) -> Int64 raise Asn1Error {
  let h = self.read_header()
  if h.tag.equals(tag_utc_time) {
    parse_utc_time_slice(self.data, h.content_start, h.content_len)
  } else if h.tag.equals(tag_generalized_time) {
    parse_generalized_time_slice(self.data, h.content_start, h.content_len)
  } else {
    raise asn1_error_msg(
      UnexpectedTag,
      h.tlv_start,
      "expected UTCTime or GeneralizedTime",
    )
  }
}

///|
/// Read a DER UTF8String with strict UTF-8 validation.
pub fn DerReader::read_utf8_string(self : DerReader) -> String raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_utf8_string) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected UTF8String")
  }
  let bytes = der_slice(self.data, h.content_start, h.tlv_end)
  @utf8.decode(bytes[:]) catch {
    _ => raise asn1_error(InvalidUtf8, h.content_start)
  }
}

///|
/// Whether `b` is in the RFC 5280 PrintableString character set.
pub fn is_printable_byte(b : Int32) -> Bool {
  (b >= 48 && b <= 57) ||
  (b >= 65 && b <= 90) ||
  (b >= 97 && b <= 122) ||
  b == 32 ||
  b == 39 ||
  b == 40 ||
  b == 41 ||
  b == 43 ||
  b == 44 ||
  b == 45 ||
  b == 46 ||
  b == 47 ||
  b == 58 ||
  b == 61 ||
  b == 63
}

///|
/// Read a DER PrintableString with charset validation.
pub fn DerReader::read_printable_string(
  self : DerReader,
) -> String raise Asn1Error {
  let h = self.read_header()
  if !h.tag.equals(tag_printable_string) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected PrintableString")
  }
  let mut i = h.content_start
  while i < h.tlv_end {
    if !is_printable_byte(self.data[i].to_int()) {
      raise asn1_error_msg(
        InvalidString,
        i,
        "invalid PrintableString character",
      )
    }
    i += 1
  }
  let bytes = der_slice(self.data, h.content_start, h.tlv_end)
  @utf8.decode(bytes[:]) catch {
    _ => raise asn1_error(InvalidUtf8, h.content_start)
  }
}

///|
/// Read a DER IA5String (ASCII-only) with validation.
pub fn DerReader::read_ia5_string(self : DerReader) -> String raise Asn1Error {
  let ia5_tag : Tag = {
    tag_class: Universal,
    constructed: false,
    number: 0x16,
  }
  let h = self.read_header()
  if !h.tag.equals(ia5_tag) {
    raise asn1_error_msg(UnexpectedTag, h.tlv_start, "expected IA5String")
  }
  let mut i = h.content_start
  while i < h.tlv_end {
    if self.data[i].to_int() >= 0x80 {
      raise asn1_error_msg(InvalidString, i, "non-ASCII byte in IA5String")
    }
    i += 1
  }
  let bytes = der_slice(self.data, h.content_start, h.tlv_end)
  @utf8.decode(bytes[:]) catch {
    _ => raise asn1_error(InvalidUtf8, h.content_start)
  }
}
