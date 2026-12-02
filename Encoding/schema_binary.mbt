/// - **Overlay**: raii-async — Compact deterministic tagged binary and varint codec over `@Schema.Schema[A]` with streaming framing and optional string dictionary.

///|
/// Namespace for `SchemaBinary` compact binary codecs, framed streaming parsers, and primitive schemas.
pub(all) struct SchemaBinary {}

///|
/// Compiled binary codec derived from a `@Schema.Schema[A]`.
pub struct BinaryCodec[A] {
  priv schema : @Schema.Schema[A]
  priv fingerprint : UInt32?
  priv strict : Bool
  priv direct : Bool
}

///|
/// Connection-scoped binary frame writer with optional shared string dictionary.
pub struct BinaryEncoder[A] {
  priv schema : @Schema.Schema[A]
  priv fingerprint : UInt32?
  priv dictionary : Bool
  priv dict_index : Map[String, Int32]
  priv mut dict_next : Int32
}

///|
/// Stateful streaming binary frame parser for concatenated `SchemaBinary` frames.
pub struct BinaryParser[A] {
  priv schema : @Schema.Schema[A]
  priv fingerprint : UInt32?
  priv strict : Bool
  priv dictionary : Bool
  priv max_frame_size : Int32
  priv dict_strings : Array[String]
  priv mut carry : Array[Byte]
  priv mut failed : Bool
}

///|
const BIN_MODE_DEFAULT : Byte = b'\x01'

///|
const BIN_MODE_FINGERPRINT : Byte = b'\x02'

///|
const BIN_MODE_DICTIONARY : Byte = b'\x03'

///|
const BIN_MODE_FP_DICT : Byte = b'\x04'

///|
const BIN_TAG_NULL : Byte = b'\x00'

///|
const BIN_TAG_FALSE : Byte = b'\x01'

///|
const BIN_TAG_TRUE : Byte = b'\x02'

///|
const BIN_TAG_INT : Byte = b'\x03'

///|
const BIN_TAG_FLOAT : Byte = b'\x04'

///|
const BIN_TAG_STRING : Byte = b'\x05'

///|
const BIN_TAG_DICT_REF : Byte = b'\x06'

///|
const BIN_TAG_ARRAY : Byte = b'\x07'

///|
const BIN_TAG_OBJECT : Byte = b'\x08'

///|
const SCHEMA_BINARY_MAX_DEPTH : Int32 = 256

///|
fn fnv1a_32(s : String) -> UInt32 {
  let bytes = @utf8.encode(s)
  let mut h : UInt32 = 2166136261U
  for i in 0..<bytes.length() {
    h = h ^ bytes[i].to_uint()
    h = h * 16777619U
  }
  h
}

///|
fn[A] schema_fingerprint(schema : @Schema.Schema[A]) -> UInt32 {
  fnv1a_32(schema.to_json_schema().stringify())
}

///|
fn write_uvarint(buf : Buffer, value : UInt64) -> Unit {
  let mut v = value
  while v >= 0x80UL {
    buf.write_byte(((v & 0x7FUL) | 0x80UL).to_byte())
    v = v >> 7
  }
  buf.write_byte(v.to_byte())
}

///|
fn zigzag_encode(n : Int64) -> UInt64 {
  ((n << 1) ^ (n >> 63)).reinterpret_as_uint64()
}

///|
fn zigzag_decode(u : UInt64) -> Int64 {
  let half = (u >> 1).reinterpret_as_int64()
  let sign = -(u & 1UL).reinterpret_as_int64()
  half ^ sign
}

///|
fn write_u32_be(buf : Buffer, v : UInt32) -> Unit {
  buf.write_byte(((v >> 24) & 0xFFU).to_byte())
  buf.write_byte(((v >> 16) & 0xFFU).to_byte())
  buf.write_byte(((v >> 8) & 0xFFU).to_byte())
  buf.write_byte((v & 0xFFU).to_byte())
}

///|
fn write_u64_be(buf : Buffer, v : UInt64) -> Unit {
  buf.write_byte(((v >> 56) & 0xFFUL).to_byte())
  buf.write_byte(((v >> 48) & 0xFFUL).to_byte())
  buf.write_byte(((v >> 40) & 0xFFUL).to_byte())
  buf.write_byte(((v >> 32) & 0xFFUL).to_byte())
  buf.write_byte(((v >> 24) & 0xFFUL).to_byte())
  buf.write_byte(((v >> 16) & 0xFFUL).to_byte())
  buf.write_byte(((v >> 8) & 0xFFUL).to_byte())
  buf.write_byte((v & 0xFFUL).to_byte())
}

///|
fn write_string_value(
  buf : Buffer,
  s : String,
  dict : (Map[String, Int32], Ref[Int32])?,
) -> Unit {
  match dict {
    Some((table, next_id)) =>
      match table.get(s) {
        Some(id) => {
          buf.write_byte(BIN_TAG_DICT_REF)
          write_uvarint(buf, id.to_int64().reinterpret_as_uint64())
        }
        None => {
          let id = next_id.val
          next_id.val = id + 1
          table.set(s, id)
          let utf8 = @utf8.encode(s)
          buf.write_byte(BIN_TAG_STRING)
          write_uvarint(buf, utf8.length().to_int64().reinterpret_as_uint64())
          buf.write_bytes(utf8)
        }
      }
    None => {
      let utf8 = @utf8.encode(s)
      buf.write_byte(BIN_TAG_STRING)
      write_uvarint(buf, utf8.length().to_int64().reinterpret_as_uint64())
      buf.write_bytes(utf8)
    }
  }
}

///|
fn is_exact_int_double(d : Double) -> Int64? {
  if d.is_nan() || d.is_inf() {
    return None
  }
  // Avoid losing negative zero or exceeding exact 53-bit integer precision.
  if d == 0.0 && d.reinterpret_as_uint64() == 0x8000000000000000UL {
    return None
  }
  if d < -9007199254740991.0 || d > 9007199254740991.0 {
    return None
  }
  let i = d.to_int64()
  if i.to_double() == d {
    Some(i)
  } else {
    None
  }
}

///|
fn encode_json_binary(
  buf : Buffer,
  v : @json.Json,
  dict : (Map[String, Int32], Ref[Int32])?,
) -> Unit {
  match v {
    Null => buf.write_byte(BIN_TAG_NULL)
    False => buf.write_byte(BIN_TAG_FALSE)
    True => buf.write_byte(BIN_TAG_TRUE)
    Number(d, ..) =>
      match is_exact_int_double(d) {
        Some(i) => {
          buf.write_byte(BIN_TAG_INT)
          write_uvarint(buf, zigzag_encode(i))
        }
        None => {
          buf.write_byte(BIN_TAG_FLOAT)
          write_u64_be(buf, d.reinterpret_as_uint64())
        }
      }
    String(s) => write_string_value(buf, s, dict)
    Array(arr) => {
      buf.write_byte(BIN_TAG_ARRAY)
      write_uvarint(buf, arr.length().to_int64().reinterpret_as_uint64())
      for item in arr {
        encode_json_binary(buf, item, dict)
      }
    }
    Object(map) => {
      let keys : Array[String] = []
      for k, _ in map {
        keys.push(k)
      }
      keys.sort()
      buf.write_byte(BIN_TAG_OBJECT)
      write_uvarint(buf, keys.length().to_int64().reinterpret_as_uint64())
      for k in keys {
        write_string_value(buf, k, dict)
        match map.get(k) {
          Some(val) => encode_json_binary(buf, val, dict)
          None => buf.write_byte(BIN_TAG_NULL)
        }
      }
    }
  }
}

///|
priv struct BinReader {
  bytes : BytesView
  mut pos : Int32
}

///|
fn BinReader::new(bytes : BytesView) -> BinReader {
  { bytes, pos: 0, }
}

///|
fn BinReader::remaining(self : BinReader) -> Int32 {
  self.bytes.length() - self.pos
}

///|
fn BinReader::read_byte(self : BinReader) -> Byte raise EncodingError {
  if self.pos >= self.bytes.length() {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Unexpected end of binary payload",
      offset=self.pos,
    )
  }
  let b = self.bytes[self.pos]
  self.pos += 1
  b
}

///|
fn BinReader::read_uvarint(self : BinReader) -> UInt64 raise EncodingError {
  let mut result : UInt64 = 0UL
  let mut shift = 0
  while true {
    let b = self.read_byte()
    let low = (b.to_int() & 0x7F).to_uint64()
    if shift >= 64 || (shift == 63 && low > 1UL) {
      raise EncodingError::decode(
        module_name="SchemaBinary",
        "Varint overflow",
        offset=self.pos,
      )
    }
    result = result | (low << shift)
    if (b.to_int() & 0x80) == 0 {
      return result
    }
    shift += 7
  }
  result
}

///|
fn BinReader::read_u32_be(self : BinReader) -> UInt32 raise EncodingError {
  if self.remaining() < 4 {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Truncated 32-bit integer",
      offset=self.pos,
    )
  }
  let b0 = self.read_byte().to_uint()
  let b1 = self.read_byte().to_uint()
  let b2 = self.read_byte().to_uint()
  let b3 = self.read_byte().to_uint()
  (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
}

///|
fn BinReader::read_u64_be(self : BinReader) -> UInt64 raise EncodingError {
  if self.remaining() < 8 {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Truncated 64-bit float",
      offset=self.pos,
    )
  }
  let mut acc : UInt64 = 0UL
  for _ in 0..<8 {
    acc = (acc << 8) | self.read_byte().to_int().to_uint64()
  }
  acc
}

///|
fn BinReader::read_string(
  self : BinReader,
  dict : Array[String]?,
) -> String raise EncodingError {
  let tag = self.read_byte()
  if tag == BIN_TAG_DICT_REF {
    let raw_id = self.read_uvarint()
    match dict {
      Some(table) =>
        if raw_id >= table.length().to_uint64() {
          raise EncodingError::decode(
            module_name="SchemaBinary",
            "Invalid string dictionary reference \{raw_id}",
            offset=self.pos,
          )
        } else {
          table[raw_id.to_int()]
        }
      None =>
        raise EncodingError::decode(
          module_name="SchemaBinary",
          "Dictionary reference encountered without dictionary enabled",
          offset=self.pos,
        )
    }
  } else if tag == BIN_TAG_STRING {
    let raw_len = self.read_uvarint()
    if raw_len > self.remaining().to_uint64() {
      raise EncodingError::decode(
        module_name="SchemaBinary",
        "Truncated UTF-8 string of length \{raw_len}",
        offset=self.pos,
      )
    }
    let len = raw_len.to_int()
    let slice = self.bytes[self.pos:self.pos + len]
    self.pos += len
    let s = @utf8.decode(slice) catch {
      _ =>
        raise EncodingError::decode(
          module_name="SchemaBinary",
          "Invalid UTF-8 string in binary payload",
          offset=self.pos,
        )
    }
    match dict {
      Some(table) => table.push(s)
      None => ()
    }
    s
  } else {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Expected string tag, got \{tag.to_int()}",
      offset=self.pos,
    )
  }
}

///|
fn decode_json_binary(
  reader : BinReader,
  dict : Array[String]?,
  depth : Int32,
) -> @json.Json raise EncodingError {
  if depth > SCHEMA_BINARY_MAX_DEPTH {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Maximum binary nesting depth of \{SCHEMA_BINARY_MAX_DEPTH} exceeded",
      offset=reader.pos,
    )
  }
  let tag = reader.read_byte()
  if tag == BIN_TAG_NULL {
    @json.Json::null()
  } else if tag == BIN_TAG_FALSE {
    @json.Json::boolean(false)
  } else if tag == BIN_TAG_TRUE {
    @json.Json::boolean(true)
  } else if tag == BIN_TAG_INT {
    let raw = reader.read_uvarint()
    let signed = zigzag_decode(raw)
    @json.Json::number(signed.to_double())
  } else if tag == BIN_TAG_FLOAT {
    let bits = reader.read_u64_be()
    @json.Json::number(bits.reinterpret_as_double())
  } else if tag == BIN_TAG_STRING || tag == BIN_TAG_DICT_REF {
    reader.pos -= 1
    @json.Json::string(reader.read_string(dict))
  } else if tag == BIN_TAG_ARRAY {
    let raw_count = reader.read_uvarint()
    if raw_count > reader.remaining().to_uint64() {
      raise EncodingError::decode(
        module_name="SchemaBinary",
        "Binary array count \{raw_count} exceeds remaining payload bytes",
        offset=reader.pos,
      )
    }
    let count = raw_count.to_int()
    let arr : Array[@json.Json] = []
    for _ in 0..<count {
      arr.push(decode_json_binary(reader, dict, depth + 1))
    }
    @json.Json::array(arr)
  } else if tag == BIN_TAG_OBJECT {
    let raw_count = reader.read_uvarint()
    if raw_count > (reader.remaining() / 2).to_uint64() {
      raise EncodingError::decode(
        module_name="SchemaBinary",
        "Binary object entry count \{raw_count} exceeds remaining payload bytes",
        offset=reader.pos,
      )
    }
    let count = raw_count.to_int()
    let map : Map[String, @json.Json] = Map([])
    for _ in 0..<count {
      let key = reader.read_string(dict)
      let val = decode_json_binary(reader, dict, depth + 1)
      map.set(key, val)
    }
    @json.Json::object(map)
  } else {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Unknown binary value tag \{tag.to_int()}",
      offset=reader.pos - 1,
    )
  }
}

///|
fn frame_mode_byte(has_fp : Bool, has_dict : Bool) -> Byte {
  match (has_fp, has_dict) {
    (false, false) => BIN_MODE_DEFAULT
    (true, false) => BIN_MODE_FINGERPRINT
    (false, true) => BIN_MODE_DICTIONARY
    (true, true) => BIN_MODE_FP_DICT
  }
}

///|
fn write_framed_json(
  out : Buffer,
  value : @json.Json,
  fingerprint : UInt32?,
  dict : (Map[String, Int32], Ref[Int32])?,
) -> Unit {
  let payload = Buffer()
  encode_json_binary(payload, value, dict)
  let payload_bytes = payload.to_bytes()
  out.write_byte(frame_mode_byte(fingerprint is Some(_), dict is Some(_)))
  match fingerprint {
    Some(fp) => write_u32_be(out, fp)
    None => ()
  }
  write_uvarint(out, payload_bytes.length().to_int64().reinterpret_as_uint64())
  out.write_bytes(payload_bytes)
}

///|
fn[A] decode_single_frame(
  schema : @Schema.Schema[A],
  bytes : BytesView,
  expected_fp : UInt32?,
  strict : Bool,
  dict : Array[String]?,
) -> (A, Int32) raise EncodingError {
  let reader = BinReader::new(bytes)
  let mode = reader.read_byte()
  let has_fp = mode == BIN_MODE_FINGERPRINT || mode == BIN_MODE_FP_DICT
  let has_dict = mode == BIN_MODE_DICTIONARY || mode == BIN_MODE_FP_DICT
  if mode != BIN_MODE_DEFAULT &&
    mode != BIN_MODE_FINGERPRINT &&
    mode != BIN_MODE_DICTIONARY &&
    mode != BIN_MODE_FP_DICT {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Unsupported binary frame mode \{mode.to_int()}",
      offset=0,
    )
  }
  if has_dict && dict is None {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Frame requires dictionary mode enabled on parser",
      offset=0,
    )
  }
  if has_fp {
    let actual_fp = reader.read_u32_be()
    match expected_fp {
      Some(exp) =>
        if actual_fp != exp {
          raise EncodingError::decode(
            module_name="SchemaBinary",
            "Schema fingerprint mismatch: expected \{exp}, got \{actual_fp}",
            offset=1,
          )
        }
      None => ()
    }
  } else if expected_fp is Some(_) {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Expected fingerprinted binary frame",
      offset=0,
    )
  }
  let raw_payload_len = reader.read_uvarint()
  if raw_payload_len > reader.remaining().to_uint64() {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Truncated binary frame payload",
      offset=reader.pos,
    )
  }
  let payload_len = raw_payload_len.to_int()
  let payload_view = bytes[reader.pos:reader.pos + payload_len]
  let end_pos = reader.pos + payload_len
  let payload_reader = BinReader::new(payload_view)
  // Only dictionary-mode frames read or register dictionary strings.
  let json_val = decode_json_binary(
    payload_reader,
    if has_dict {
      dict
    } else {
      None
    },
    0,
  )
  if payload_reader.remaining() != 0 {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Trailing bytes inside binary frame payload",
      offset=reader.pos + payload_reader.pos,
    )
  }
  let excess = if strict {
    @Schema.OnExcessProperty::Reject
  } else {
    @Schema.OnExcessProperty::Ignore
  }
  let decoded = schema.decode(json_val, on_excess_property=excess) catch {
    err =>
      raise EncodingError::decode(
        module_name="SchemaBinary",
        err.issue().format(),
      )
  }
  (decoded, end_pos)
}

///|
/// Encode a single typed value into a self-delimiting binary frame.
pub fn[A] BinaryCodec::encode(
  self : BinaryCodec[A],
  value : A,
) -> Bytes raise EncodingError {
  let json_val = self.schema.encode(value, disable_checks=self.direct) catch {
    err =>
      raise EncodingError::encode(
        module_name="SchemaBinary",
        err.issue().format(),
      )
  }
  let out = Buffer()
  write_framed_json(out, json_val, self.fingerprint, None)
  out.to_bytes()
}

///|
/// Decode a single self-delimiting binary frame into a typed value.
pub fn[A] BinaryCodec::decode(
  self : BinaryCodec[A],
  bytes : BytesView,
) -> A raise EncodingError {
  let (val, consumed) = decode_single_frame(
    self.schema,
    bytes,
    self.fingerprint,
    self.strict,
    None,
  )
  if consumed != bytes.length() {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Trailing bytes after binary frame",
      offset=consumed,
    )
  }
  val
}

///|
/// Derive a compact deterministic `BinaryCodec[A]` from a `@Schema.Schema[A]`.
pub fn[A] SchemaBinary::to_codec(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
) -> BinaryCodec[A] {
  let fp = if fingerprint { Some(schema_fingerprint(schema)) } else { None }
  { schema, fingerprint: fp, strict: false, direct: false, }
}

///|
/// Derive a strict `BinaryCodec[A]` that rejects unknown excess object fields during decoding.
pub fn[A] SchemaBinary::to_codec_strict(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
) -> BinaryCodec[A] {
  let fp = if fingerprint { Some(schema_fingerprint(schema)) } else { None }
  { schema, fingerprint: fp, strict: true, direct: false, }
}

///|
/// Derive a direct `BinaryCodec[A]` skipping redundant validation checks on encode.
pub fn[A] SchemaBinary::to_codec_direct(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
) -> BinaryCodec[A] {
  let fp = if fingerprint { Some(schema_fingerprint(schema)) } else { None }
  { schema, fingerprint: fp, strict: false, direct: true, }
}

///|
/// Synchronously encode a single value with `schema` into a compact binary frame.
pub fn[A] SchemaBinary::encode_unknown_sync(
  schema : @Schema.Schema[A],
  value : A,
  fingerprint~ : Bool = false,
) -> Bytes raise EncodingError {
  SchemaBinary::to_codec(schema, fingerprint~).encode(value)
}

///|
/// Synchronously encode a batch of values into concatenated binary frames in one buffer pass.
pub fn[A] SchemaBinary::encode_many_unknown_sync(
  schema : @Schema.Schema[A],
  values : ArrayView[A],
  fingerprint~ : Bool = false,
) -> Bytes raise EncodingError {
  let fp = if fingerprint { Some(schema_fingerprint(schema)) } else { None }
  let out = Buffer()
  for v in values {
    let json_val = schema.encode(v) catch {
      err =>
        raise EncodingError::encode(
          module_name="SchemaBinary",
          err.issue().format(),
        )
    }
    write_framed_json(out, json_val, fp, None)
  }
  out.to_bytes()
}

///|
/// Create a connection-scoped `BinaryEncoder[A]` supporting optional cross-frame string dictionary compression.
pub fn[A] SchemaBinary::encoder(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
  dictionary~ : Bool = false,
) -> BinaryEncoder[A] {
  let fp = if fingerprint { Some(schema_fingerprint(schema)) } else { None }
  { schema, fingerprint: fp, dictionary, dict_index: Map([]), dict_next: 0, }
}

///|
/// Encode a single value using `self`, updating its shared dictionary if enabled.
pub fn[A] BinaryEncoder::encode(
  self : BinaryEncoder[A],
  value : A,
) -> Bytes raise EncodingError {
  let json_val = self.schema.encode(value) catch {
    err =>
      raise EncodingError::encode(
        module_name="SchemaBinary",
        err.issue().format(),
      )
  }
  let out = Buffer()
  let dict_ref = if self.dictionary {
    let r : Ref[Int32] = { val: self.dict_next, }
    Some((self.dict_index, r))
  } else {
    None
  }
  write_framed_json(out, json_val, self.fingerprint, dict_ref)
  match dict_ref {
    Some((_, r)) => self.dict_next = r.val
    None => ()
  }
  out.to_bytes()
}

///|
/// Remove dictionary entries assigned at or after `committed_next`.
fn binary_dict_rollback(
  table : Map[String, Int32],
  committed_next : Int32,
) -> Unit {
  let stale : Array[String] = []
  for key, id in table {
    if id >= committed_next {
      stale.push(key)
    }
  }
  for key in stale {
    table.remove(key)
  }
}

///|
/// Encode multiple values into concatenated frames using `self`.
pub fn[A] BinaryEncoder::encode_many(
  self : BinaryEncoder[A],
  values : ArrayView[A],
) -> Bytes raise EncodingError {
  let out = Buffer()
  let dict_ref = if self.dictionary {
    let r : Ref[Int32] = { val: self.dict_next, }
    Some((self.dict_index, r))
  } else {
    None
  }
  // The batch is all-or-nothing: on failure, forget the dictionary ids that
  // were assigned to strings in frames that are never returned.
  errdefer binary_dict_rollback(self.dict_index, self.dict_next)
  for v in values {
    let json_val = self.schema.encode(v) catch {
      err =>
        raise EncodingError::encode(
          module_name="SchemaBinary",
          err.issue().format(),
        )
    }
    write_framed_json(out, json_val, self.fingerprint, dict_ref)
  }
  match dict_ref {
    Some((_, r)) => self.dict_next = r.val
    None => ()
  }
  out.to_bytes()
}

///|
/// Create a stateful `BinaryParser[A]` for decoding a stream of concatenated binary frames.
pub fn[A] SchemaBinary::parser(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
  strict~ : Bool = false,
  dictionary~ : Bool = false,
  max_frame_size~ : Int32 = 16777216,
) -> BinaryParser[A] {
  let fp = if fingerprint { Some(schema_fingerprint(schema)) } else { None }
  {
    schema,
    fingerprint: fp,
    strict,
    dictionary,
    max_frame_size,
    dict_strings: [],
    carry: [],
    failed: false,
  }
}

///|
fn try_peek_frame_size(buf : BytesView) -> Int32? raise EncodingError {
  if buf.length() == 0 {
    return None
  }
  let mode = buf[0]
  let has_fp = mode == BIN_MODE_FINGERPRINT || mode == BIN_MODE_FP_DICT
  if mode != BIN_MODE_DEFAULT &&
    mode != BIN_MODE_FINGERPRINT &&
    mode != BIN_MODE_DICTIONARY &&
    mode != BIN_MODE_FP_DICT {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Invalid binary frame mode \{mode.to_int()}",
      offset=0,
    )
  }
  let mut pos = 1
  if has_fp {
    if buf.length() < 5 {
      return None
    }
    pos = 5
  }
  let mut payload_len : UInt64 = 0UL
  let mut shift = 0
  while true {
    if pos >= buf.length() {
      return None
    }
    let b = buf[pos]
    pos += 1
    let low = (b.to_int() & 0x7F).to_uint64()
    if shift >= 64 || (shift == 63 && low > 1UL) {
      raise EncodingError::decode(
        module_name="SchemaBinary",
        "Frame length varint overflow",
        offset=pos,
      )
    }
    payload_len = payload_len | (low << shift)
    if (b.to_int() & 0x80) == 0 {
      break
    }
    shift += 7
  }
  if payload_len > 2147483647UL - pos.to_uint64() {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Binary frame size overflow",
      offset=pos,
    )
  }
  let total = pos + payload_len.to_int()
  Some(total)
}

///|
/// Feed a chunk of bytes into `self` and return all completed decoded values.
pub fn[A] BinaryParser::feed(
  self : BinaryParser[A],
  chunk : BytesView,
) -> Array[A] raise EncodingError {
  if self.failed {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "BinaryParser cannot be used after a previous error",
    )
  }
  errdefer {
    self.failed = true
  }
  for i in 0..<chunk.length() {
    self.carry.push(chunk[i])
  }
  // Peek at the frame header only, and wait (in O(chunk) time) until the
  // whole frame is buffered: re-copying the carry on every small chunk would
  // make a large frame fed in tiny chunks quadratic.
  let head_len = if self.carry.length() < 16 { self.carry.length() } else { 16 }
  match try_peek_frame_size(Bytes::from_array(self.carry[:head_len])) {
    Some(total) if total > self.carry.length() => {
      if self.max_frame_size > 0 && total > self.max_frame_size {
        raise EncodingError::decode(
          module_name="SchemaBinary",
          "Binary frame size \{total} exceeded max_frame_size of \{self.max_frame_size}",
        )
      }
      return []
    }
    _ => ()
  }
  if self.max_frame_size > 0 && self.carry.length() > self.max_frame_size {
    let tmp = Bytes::from_array(self.carry)
    match try_peek_frame_size(tmp) {
      Some(total) =>
        if total > self.max_frame_size {
          raise EncodingError::decode(
            module_name="SchemaBinary",
            "Binary frame size \{total} exceeded max_frame_size of \{self.max_frame_size}",
          )
        }
      None =>
        raise EncodingError::decode(
          module_name="SchemaBinary",
          "Buffered binary frame exceeded max_frame_size of \{self.max_frame_size}",
        )
    }
  }
  let out : Array[A] = []
  let bytes = Bytes::from_array(self.carry)
  let mut offset = 0
  while offset < bytes.length() {
    let view = bytes[offset:]
    match try_peek_frame_size(view) {
      None => break
      Some(frame_total) => {
        if self.max_frame_size > 0 && frame_total > self.max_frame_size {
          raise EncodingError::decode(
            module_name="SchemaBinary",
            "Binary frame size \{frame_total} exceeded max_frame_size of \{self.max_frame_size}",
          )
        }
        if view.length() < frame_total {
          break
        }
        let dict_opt = if self.dictionary {
          Some(self.dict_strings)
        } else {
          None
        }
        let (val, consumed) = decode_single_frame(
          self.schema,
          view[:frame_total],
          self.fingerprint,
          self.strict,
          dict_opt,
        )
        out.push(val)
        offset += consumed
      }
    }
  }
  let next_carry : Array[Byte] = []
  for i in offset..<bytes.length() {
    next_carry.push(bytes[i])
  }
  self.carry = next_carry
  out
}

///|
/// Finish parsing on `self`, failing if any incomplete trailing frame bytes remain.
pub fn[A] BinaryParser::end(self : BinaryParser[A]) -> Unit raise EncodingError {
  if self.failed {
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "BinaryParser cannot be ended after a previous error",
    )
  }
  if !self.carry.is_empty() {
    self.failed = true
    raise EncodingError::decode(
      module_name="SchemaBinary",
      "Incomplete binary frame (\{self.carry.length()} trailing bytes)",
    )
  }
}

///|
/// Create a streaming `Channel` that encodes values of `@Schema.Schema[A]` into binary frames.
pub fn[A] SchemaBinary::encode(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
  dictionary~ : Bool = false,
) -> @Stream.Channel[Bytes, A, EncodingError, EncodingError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let enc = SchemaBinary::encoder(schema, fingerprint~, dictionary~)
    async fn() -> @Stream.ChannelStep[Bytes, EncodingError, Unit] noraise {
      match upstream.next() {
        Emit(items) => {
          let bytes = enc.encode_many(items) catch {
            err => return Halt(@Concurrent.Cause::fail(err))
          }
          Emit([bytes])
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Create a streaming `Channel` that decodes binary frame chunks into values of `@Schema.Schema[A]`.
pub fn[A] SchemaBinary::decode(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
  strict~ : Bool = false,
  dictionary~ : Bool = false,
  max_frame_size~ : Int32 = 16777216,
) -> @Stream.Channel[A, Bytes, EncodingError, EncodingError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let p = SchemaBinary::parser(
      schema,
      fingerprint~,
      strict~,
      dictionary~,
      max_frame_size~,
    )
    let mut done = false
    async fn() -> @Stream.ChannelStep[A, EncodingError, Unit] noraise {
      if done {
        return Done(())
      }
      while true {
        match upstream.next() {
          Emit(chunks) => {
            let out : Array[A] = []
            for chunk in chunks {
              let vals = p.feed(chunk) catch {
                err => {
                  done = true
                  return Halt(@Concurrent.Cause::fail(err))
                }
              }
              for v in vals {
                out.push(v)
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(_) => {
            done = true
            let _ = p.end() catch {
              err => return Halt(@Concurrent.Cause::fail(err))
            }
            return Done(())
          }
          Halt(cause) => {
            done = true
            return Halt(cause)
          }
        }
      }
      Done(())
    }
  })
}

///|
/// Wrap a bidirectional byte `Channel` with SchemaBinary encoding on input and decoding on output.
pub fn[In, Out] SchemaBinary::duplex(
  transport : @Stream.Channel[
    Bytes,
    Bytes,
    EncodingError,
    EncodingError,
    Unit,
    Unit,
  ],
  input_schema~ : @Schema.Schema[In],
  output_schema~ : @Schema.Schema[Out],
  fingerprint~ : Bool = false,
  strict~ : Bool = false,
  dictionary~ : Bool = false,
  max_frame_size~ : Int32 = 16777216,
) -> @Stream.Channel[Out, In, EncodingError, EncodingError, Unit, Unit] {
  SchemaBinary::encode(input_schema, fingerprint~, dictionary~)
  .pipe_to_or_fail(transport)
  .pipe_to_or_fail(
    SchemaBinary::decode(
      output_schema,
      fingerprint~,
      strict~,
      dictionary~,
      max_frame_size~,
    ),
  )
}

///|
/// Attach a stable numeric binary field identifier annotation to a `@Schema.Schema[A]`.
pub fn[A] SchemaBinary::field_id(
  schema : @Schema.Schema[A],
  id : Int32,
) -> @Schema.Schema[A] {
  schema.annotate(identifier="field_id:\{id}")
}

///|
/// Schema for signed 32-bit integers (`-2147483648..2147483647`).
pub fn SchemaBinary::int32() -> @Schema.Schema[Int32] {
  @Schema.Schema::int().annotate(identifier="SchemaBinary.int32")
}

///|
/// Schema for unsigned 32-bit integers (`0..4294967295`) represented as `Int64`.
pub fn SchemaBinary::uint32() -> @Schema.Schema[Int64] {
  @Schema.Schema::int64()
  .check(@Schema.is_between(minimum=0L, maximum=4294967295L))
  .annotate(identifier="SchemaBinary.uint32")
}

///|
/// Schema for signed 64-bit integers.
pub fn SchemaBinary::int64() -> @Schema.Schema[Int64] {
  @Schema.Schema::int64().annotate(identifier="SchemaBinary.int64")
}

///|
/// Schema for unsigned 64-bit integers (`0..18446744073709551615`) represented as `@bigint.BigInt`.
pub fn SchemaBinary::uint64() -> @Schema.Schema[@bigint.BigInt] {
  let max_u64 = @string.parse_bigint("18446744073709551615") catch {
    _ => @bigint.BigInt::from_int(0)
  }
  let zero = @bigint.BigInt::from_int(0)
  @Schema.Schema::bigint()
  .filter(
    fn(v) { v >= zero && v <= max_u64 },
    expected="uint64",
    message="Expected an unsigned 64-bit integer between 0 and 18446744073709551615",
  )
  .annotate(identifier="SchemaBinary.uint64")
}
