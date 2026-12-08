/// - **Overlay**: pure — SchemaBinary wire engine: the frame writer and reader,
/// Effect's value encoder and decoder over JSON values (structs, row runs,
/// number runs, interning, unions, exits) and the connection string dictionary.

// ---------------------------------------------------------------------------
// Writer
// ---------------------------------------------------------------------------

///|
priv struct BWriter {
  mut buf : FixedArray[Byte]
  mut len : Int32
}

///|
fn BWriter::new() -> BWriter {
  { buf: FixedArray::make(256, b'\x00'), len: 0, }
}

///|
fn BWriter::ensure(self : BWriter, n : Int32) -> Unit {
  let need = self.len + n
  if need > self.buf.length() {
    let mut size = self.buf.length() * 2
    while size < need {
      size = size * 2
    }
    let next = FixedArray::make(size, b'\x00')
    for i in 0..<self.len {
      next[i] = self.buf[i]
    }
    self.buf = next
  }
}

///|
fn BWriter::byte(self : BWriter, b : Byte) -> Unit {
  self.ensure(1)
  self.buf[self.len] = b
  self.len += 1
}

///|
fn BWriter::bytes(self : BWriter, b : BytesView) -> Unit {
  self.ensure(b.length())
  for x in b {
    self.buf[self.len] = x
    self.len += 1
  }
}

///|
fn BWriter::uvarint64(self : BWriter, n : UInt64) -> Unit {
  let mut v = n
  while v > 0x7FUL {
    self.byte(((v & 0x7FUL) | 0x80UL).to_byte())
    v = v >> 7
  }
  self.byte(v.to_byte())
}

///|
fn BWriter::uvarint(self : BWriter, n : Int32) -> Unit {
  self.uvarint64(n.to_uint64())
}

///|
fn uvarint_size(n : UInt64) -> Int32 {
  let mut v = n
  let mut size = 1
  while v > 0x7FUL {
    v = v >> 7
    size += 1
  }
  size
}

///|
fn is_negative_double(n : Double) -> Bool {
  n < 0.0 || (n == 0.0 && 1.0 / n < 0.0)
}

///|
fn BWriter::number_varint(self : BWriter, n : Double) -> Unit {
  let negative = is_negative_double(n)
  let magnitude = if negative { -n } else { n }
  let code = magnitude.to_int64().reinterpret_as_uint64() * 2UL +
    (if negative { 1UL } else { 0UL })
  self.uvarint64(code)
}

///|
fn BWriter::u64le(self : BWriter, n : UInt64) -> Unit {
  self.ensure(8)
  for i in 0..<8 {
    self.buf[self.len] = ((n >> (i * 8)) & 0xFFUL).to_byte()
    self.len += 1
  }
}

///|
fn BWriter::f64(self : BWriter, n : Double) -> Unit {
  // Effect / JS write the canonical quiet NaN 0x7ff8_0000_0000_0000. MoonBit's
  // 0.0/0.0 and @double.not_a_number are the sign-bit NaN 0xfff8_..., which
  // would diverge on the wire.
  let bits = if n.is_nan() {
    0x7FF8000000000000UL
  } else {
    n.reinterpret_as_uint64()
  }
  self.u64le(bits)
}

///|
fn BWriter::u32le(self : BWriter, n : UInt32) -> Unit {
  self.ensure(4)
  for i in 0..<4 {
    self.buf[self.len] = ((n >> (i * 8)) & 0xFFU).to_byte()
    self.len += 1
  }
}

///|
fn BWriter::begin_sized(self : BWriter) -> Int32 {
  self.ensure(1)
  let mark = self.len
  self.len += 1
  mark
}

///|
fn BWriter::end_sized(self : BWriter, mark : Int32) -> Unit {
  self.finish_sized(mark, (self.len - mark - 1).to_uint64())
}

///|
fn BWriter::end_sized_run(self : BWriter, mark : Int32) -> Unit {
  self.finish_sized(mark, (self.len - mark - 1).to_uint64() * 2UL)
}

///|
fn BWriter::finish_sized(self : BWriter, mark : Int32, code : UInt64) -> Unit {
  if code < 0x80UL {
    self.buf[mark] = code.to_byte()
    return
  }
  let size = uvarint_size(code)
  let extra = size - 1
  self.ensure(extra)
  let mut i = self.len - 1
  while i >= mark + 1 {
    self.buf[i + extra] = self.buf[i]
    i -= 1
  }
  self.len += extra
  let mut v = code
  let mut p = mark
  while v > 0x7FUL {
    self.buf[p] = ((v & 0x7FUL) | 0x80UL).to_byte()
    v = v >> 7
    p += 1
  }
  self.buf[p] = v.to_byte()
}

///|
/// UTF-8 encode like `TextEncoder`: lone surrogates become U+FFFD.
fn BWriter::string(self : BWriter, s : String) -> Unit {
  let n = s.length()
  self.ensure(n * 3)
  let mut i = 0
  while i < n {
    let c = s.at(i).to_int()
    if c < 0x80 {
      self.buf[self.len] = c.to_byte()
      self.len += 1
    } else if c < 0x800 {
      self.buf[self.len] = (0xC0 | (c >> 6)).to_byte()
      self.buf[self.len + 1] = (0x80 | (c & 0x3F)).to_byte()
      self.len += 2
    } else if c >= 0xD800 &&
      c <= 0xDBFF &&
      i + 1 < n &&
      s.at(i + 1).to_int() >= 0xDC00 &&
      s.at(i + 1).to_int() <= 0xDFFF {
      let d = s.at(i + 1).to_int()
      let cp = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00)
      self.buf[self.len] = (0xF0 | (cp >> 18)).to_byte()
      self.buf[self.len + 1] = (0x80 | ((cp >> 12) & 0x3F)).to_byte()
      self.buf[self.len + 2] = (0x80 | ((cp >> 6) & 0x3F)).to_byte()
      self.buf[self.len + 3] = (0x80 | (cp & 0x3F)).to_byte()
      self.len += 4
      i += 1
    } else if c >= 0xD800 && c <= 0xDFFF {
      self.buf[self.len] = b'\xEF'
      self.buf[self.len + 1] = b'\xBF'
      self.buf[self.len + 2] = b'\xBD'
      self.len += 3
    } else {
      self.buf[self.len] = (0xE0 | (c >> 12)).to_byte()
      self.buf[self.len + 1] = (0x80 | ((c >> 6) & 0x3F)).to_byte()
      self.buf[self.len + 2] = (0x80 | (c & 0x3F)).to_byte()
      self.len += 3
    }
    i += 1
  }
}

///|
fn BWriter::to_bytes(self : BWriter) -> Bytes {
  Bytes::makei(self.len, i => self.buf[i])
}

// ---------------------------------------------------------------------------
// Reader
// ---------------------------------------------------------------------------

///|
priv struct BReader {
  buf : BytesView
  mut pos : Int32
  mut end : Int32
  mut nesting : Int32
  positional : Bool
  reject_unknown : Bool
  mut intern : Array[Json]?
  dict : Map[Int32, DictSlot]?
  path : Array[@Schema.PathSegment]
}

///|
/// SchemaBinary decode failure text in Effect's `reportInput: true` form
/// (`Expected <expected>, got <input>`). Truncated / wrong-kind reads pass
/// JS `undefined`; envelope and count checks pass the offending value.
fn sb_invalid(expected : String, got~ : String = "undefined") -> EncodingError {
  EncodingError::decode(
    module_name="SchemaBinary",
    "Expected " + expected + ", got " + got,
  )
}

///|
fn sb_encode_fail(expected : String) -> EncodingError {
  EncodingError::encode(module_name="SchemaBinary", "Expected " + expected)
}

///|
fn sb_decode_issue(issue : @Schema.Issue) -> EncodingError {
  EncodingError::decode(module_name="SchemaBinary", issue.format())
}

///|
fn BReader::issue_at(
  self : BReader,
  issue : @Schema.Issue,
  seg : @Schema.PathSegment,
) -> EncodingError {
  let path = self.path.copy()
  path.push(seg)
  sb_decode_issue(@Schema.Issue::Pointer(path~, issue~))
}

///|
fn BReader::missing_key(self : BReader, name : String) -> EncodingError {
  self.issue_at(@Schema.Issue::MissingKey, @Schema.PathSegment::Key(name))
}

///|
fn BReader::missing_index(self : BReader, index : Int32) -> EncodingError {
  self.issue_at(@Schema.Issue::MissingKey, @Schema.PathSegment::Index(index))
}

///|
fn BReader::push_path(self : BReader, seg : @Schema.PathSegment) -> Unit {
  self.path.push(seg)
}

///|
fn BReader::pop_path(self : BReader) -> Unit {
  if self.path.length() > 0 {
    ignore(self.path.pop())
  }
}

///|
fn BReader::missing(self : BReader) -> EncodingError {
  if self.path.length() == 0 {
    sb_decode_issue(@Schema.Issue::MissingKey)
  } else {
    sb_decode_issue(
      @Schema.Issue::Pointer(
        path=self.path.copy(),
        issue=@Schema.Issue::MissingKey,
      ),
    )
  }
}

///|
fn BReader::remaining(self : BReader) -> Int32 {
  self.end - self.pos
}

///|
fn BReader::byte(self : BReader) -> Byte raise EncodingError {
  if self.pos >= self.end {
    raise sb_invalid("complete value")
  }
  let b = self.buf[self.pos]
  self.pos += 1
  b
}

///|
fn BReader::take(self : BReader, n : Int32) -> BytesView raise EncodingError {
  if n < 0 || self.pos + n > self.end {
    raise sb_invalid("complete value")
  }
  let out = self.buf[self.pos:self.pos + n]
  self.pos += n
  out
}

///|
fn BReader::enter(self : BReader, len : Int32) -> Int32 raise EncodingError {
  if len < 0 || self.pos + len > self.end {
    raise sb_invalid("complete value")
  }
  let saved = self.end
  self.end = self.pos + len
  saved
}

///|
fn BReader::exit(self : BReader, saved : Int32) -> Unit {
  self.pos = self.end
  self.end = saved
}

///|
fn BReader::read_utf8(self : BReader, n : Int32) -> String raise EncodingError {
  let bytes = self.take(n)
  @utf8.decode(bytes) catch {
    _ => raise sb_invalid("utf-8")
  }
}

///|
fn BReader::uvarint64(self : BReader) -> UInt64 raise EncodingError {
  let mut value = 0UL
  for shift = 0; shift < 70; shift = shift + 7 {
    let b = self.byte()
    if shift == 63 && (b.to_int() & 0x7F) > 1 {
      raise sb_invalid("uvarint")
    }
    value = value | ((b.to_uint64() & 0x7FUL) << shift)
    if (b.to_int() & 0x80) == 0 {
      return value
    }
  }
  raise sb_invalid("uvarint")
}

///|
const MAX_SAFE_INTEGER : UInt64 = 9007199254740991UL

///|
/// Unsigned varint used for lengths and counts (a safe integer in Effect).
fn BReader::uvarint(self : BReader) -> Int32 raise EncodingError {
  let v = self.uvarint64()
  if v > MAX_SAFE_INTEGER {
    raise sb_invalid("safe integer length")
  }
  if v > 0x7FFFFFFFUL {
    raise sb_invalid("complete value")
  }
  v.to_int()
}

///|
fn BReader::number_varint(self : BReader) -> Double raise EncodingError {
  let code = self.uvarint64()
  let magnitude = (code >> 1).to_double()
  if (code & 1UL) == 1UL {
    -magnitude
  } else {
    magnitude
  }
}

///|
fn BReader::f64(self : BReader) -> Double raise EncodingError {
  self.u64le().reinterpret_as_double()
}

///|
fn BReader::u64le(self : BReader) -> UInt64 raise EncodingError {
  let b = self.take(8)
  let mut v = 0UL
  for i in 0..<8 {
    v = v | (b[i].to_uint64() << (i * 8))
  }
  v
}

///|
fn BReader::u32le(self : BReader) -> UInt32 raise EncodingError {
  let b = self.take(4)
  let mut v = 0U
  for i in 0..<4 {
    v = v | (b[i].to_uint() << (i * 8))
  }
  v
}

///|
fn BReader::zigzag(self : BReader) -> @bigint.BigInt raise EncodingError {
  let mut value = @bigint.BigInt::from_int(0)
  let mut shift = 0
  while true {
    let b = self.byte()
    value = value | (@bigint.BigInt::from_int(b.to_int() & 0x7F) << shift)
    if (b.to_int() & 0x80) == 0 {
      break
    }
    shift += 7
  }
  let one = @bigint.BigInt::from_int(1)
  if (value & one) == one {
    -((value + one) >> 1)
  } else {
    value >> 1
  }
}

// ---------------------------------------------------------------------------
// Numbers
// ---------------------------------------------------------------------------

///|
let pow10 : FixedArray[Double] = [
  1.0, 10.0, 100.0, 1000.0, 10000.0, 100000.0, 1000000.0, 10000000.0, 100000000.0,
]

///|
const NUMBER_VARINT_MAX_MAGNITUDE : Double = 281474976710655.0

///|
const DECIMAL_MANTISSA_MAX : Double = 2199023255551.0

///|
const MAX_SAFE_DOUBLE : Double = 9007199254740991.0

///|
fn is_integer_double(d : Double) -> Bool {
  !d.is_nan() && !d.is_inf() && d.floor() == d
}

///|
fn is_varint_number(d : Double) -> Bool {
  is_integer_double(d) &&
  d >= -NUMBER_VARINT_MAX_MAGNITUDE &&
  d <= NUMBER_VARINT_MAX_MAGNITUDE
}

///|
fn is_safe_integer(d : Double) -> Bool {
  is_integer_double(d) && d >= -MAX_SAFE_DOUBLE && d <= MAX_SAFE_DOUBLE
}

///|
/// JavaScript `Math.round`: ties toward +Infinity, keeps the sign of zero.
fn js_round(x : Double) -> Double {
  if x.is_nan() || x.is_inf() {
    return x
  }
  let f = x.floor()
  let r = if x - f >= 0.5 { f + 1.0 } else { f }
  if r == 0.0 && is_negative_double(x) {
    -0.0
  } else {
    r
  }
}

///|
fn decimal_scale(value : Double) -> Int32 {
  for scale in 1..<=8 {
    let mantissa = js_round(value * pow10[scale])
    if !(mantissa >= -DECIMAL_MANTISSA_MAX && mantissa <= DECIMAL_MANTISSA_MAX) {
      return 0
    }
    if mantissa / pow10[scale] == value {
      return scale
    }
  }
  0
}

///|
fn json_number_value(j : Json) -> Double? {
  match j {
    Number(n, ..) => Some(n)
    String("NaN") => Some(0x7FF8000000000000UL.reinterpret_as_double())
    String("Infinity") => Some(1.0 / 0.0)
    String("-Infinity") => Some(-1.0 / 0.0)
    _ => None
  }
}

///|
fn number_json(d : Double) -> Json {
  if d.is_nan() {
    Json::string("NaN")
  } else if d.is_inf() {
    Json::string(if d > 0.0 { "Infinity" } else { "-Infinity" })
  } else {
    Json::number(d)
  }
}

///|
fn json_bigint(j : Json) -> @bigint.BigInt? {
  match j {
    String(s) => Some(@string.parse_bigint(s)) catch { _ => None }
    Number(n, ..) =>
      if is_safe_integer(n) {
        Some(@bigint.BigInt::from_int64(n.to_int64()))
      } else {
        None
      }
    _ => None
  }
}

// ---------------------------------------------------------------------------
// JSON leaf
// ---------------------------------------------------------------------------

///|
/// `JSON.stringify` text of a JSON value: numbers are re-rendered like
/// JavaScript (no source representation), non-finite numbers become `null`.
fn js_json_text(j : Json) -> String {
  normalize_json(j).stringify()
}

///|
fn normalize_json(j : Json) -> Json {
  match j {
    Number(n, ..) =>
      if n.is_nan() || n.is_inf() {
        Json::null()
      } else {
        Json::number(n)
      }
    Array(xs) => Json::array(xs.map(normalize_json))
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        out[k] = normalize_json(v)
      }
      Json::object(out)
    }
    other => other
  }
}

// ---------------------------------------------------------------------------
// Interning and dictionary
// ---------------------------------------------------------------------------

///|
priv struct InternWrite {
  values : Array[String]
  mut refs : Map[String, Int32]?
  mut hits : Int32
  mut disabled : Bool
}

///|
fn InternWrite::new() -> InternWrite {
  { values: [], refs: None, hits: 0, disabled: false, }
}

///|
fn InternWrite::find(self : InternWrite, value : String) -> Int32? {
  match self.refs {
    Some(refs) => {
      let r = refs.get(value)
      if r is Some(_) {
        self.hits += 1
      }
      r
    }
    None => {
      for i, v in self.values {
        if v == value {
          self.hits += 1
          return Some(i)
        }
      }
      None
    }
  }
}

///|
fn InternWrite::add(self : InternWrite, value : String) -> Unit {
  match self.refs {
    Some(refs) => {
      if self.hits == 0 && self.values.length() >= 64 {
        self.disabled = true
        self.refs = None
        return
      }
      refs[value] = self.values.length()
    }
    None =>
      if self.values.length() >= 16 {
        let refs : Map[String, Int32] = Map([])
        for i, v in self.values {
          refs[v] = i
        }
        refs[value] = self.values.length()
        self.refs = Some(refs)
      }
  }
  self.values.push(value)
}

///|
const DICT_WATCHING : Int32 = 0

///|
const DICT_REFERENCING : Int32 = 1

///|
const DICT_GAVE_UP : Int32 = 2

///|
priv struct DictSlot {
  values : Array[String]
  refs : Map[String, Int32]
  mut state : Int32
  mut stamp : Int32
}

///|

///|
priv struct DictWrite {
  slots : Map[Int32, DictSlot]
  marks : Array[(DictSlot, Int32, Int32)]
  mut frame : Int32
}

///|
fn dict_slot(slots : Map[Int32, DictSlot], index : Int32) -> DictSlot {
  match slots.get(index) {
    Some(s) => s
    None => {
      let s : DictSlot = {
        values: [],
        refs: Map([]),
        state: DICT_WATCHING,
        stamp: -1,
      }
      slots[index] = s
      s
    }
  }
}

///|
fn DictSlot::watch(self : DictSlot, value : String) -> Unit {
  if self.refs.contains(value) {
    self.state = DICT_REFERENCING
    return
  }
  self.refs[value] = self.values.length()
  self.values.push(value)
  if self.values.length() >= 64 {
    self.state = DICT_GAVE_UP
  }
}

///|
fn DictSlot::add(self : DictSlot, value : String) -> Unit {
  if self.values.length() >= 512 {
    return
  }
  self.refs[value] = self.values.length()
  self.values.push(value)
}

///|
fn DictWrite::mark(self : DictWrite, slot : DictSlot) -> Unit {
  if slot.stamp == self.frame {
    return
  }
  slot.stamp = self.frame
  self.marks.push((slot, slot.values.length(), slot.state))
}

///|
fn DictWrite::commit(self : DictWrite) -> Unit {
  self.marks.clear()
  self.frame += 1
}

///|
fn DictWrite::rollback(self : DictWrite) -> Unit {
  let mut i = self.marks.length() - 1
  while i >= 0 {
    let (slot, length, state) = self.marks[i]
    for j in length..<slot.values.length() {
      slot.refs.remove(slot.values[j])
    }
    while slot.values.length() > length {
      let _ = slot.values.pop()
    }
    slot.state = state
    i -= 1
  }
  self.marks.clear()
  self.frame += 1
}

///|
fn encode_dict_string(
  dict : DictWrite,
  slot_index : Int32,
  value : String,
  w : BWriter,
) -> Unit {
  let slot = dict_slot(dict.slots, slot_index)
  let state = slot.state
  if state == DICT_GAVE_UP {
    w.string(value)
    return
  }
  dict.mark(slot)
  if state == DICT_WATCHING {
    w.string(value)
    slot.watch(value)
    return
  }
  match slot.refs.get(value) {
    Some(r) => w.uvarint(r * 2 + 1)
    None => {
      w.byte(b'\x00')
      slot.add(value)
      w.string(value)
    }
  }
}

///|
fn decode_dict_string(
  dict : Map[Int32, DictSlot],
  slot_index : Int32,
  r : BReader,
) -> String raise EncodingError {
  let slot = dict_slot(dict, slot_index)
  let state = slot.state
  if state == DICT_GAVE_UP {
    return r.read_utf8(r.end - r.pos)
  }
  if state == DICT_WATCHING {
    let value = r.read_utf8(r.end - r.pos)
    slot.watch(value)
    return value
  }
  let marker = r.uvarint()
  if (marker & 1) == 1 {
    let idx = (marker - 1) / 2
    if idx >= slot.values.length() {
      raise sb_invalid("a dictionary reference", got=marker.to_string())
    }
    return slot.values[idx]
  }
  if marker != 0 {
    raise sb_invalid("a dictionary marker", got=marker.to_string())
  }
  let value = r.read_utf8(r.end - r.pos)
  slot.add(value)
  value
}

// ---------------------------------------------------------------------------
// Encoding
// ---------------------------------------------------------------------------

///|
priv struct EncCtx {
  positional : Bool
  mut intern : InternWrite?
  dict : DictWrite?
  path : Array[@Schema.PathSegment]
}

///|
fn blit_matches(v : BLit, j : Json) -> Bool {
  match (v, j) {
    (LStr(s), String(t)) => s == t
    (LNum(n), Number(m, ..)) => n == m
    (LBool(b), True) => b
    (LBool(b), False) => !b
    _ => false
  }
}

///|
fn has_literal(values : Array[BLit], j : Json) -> Bool {
  values.iter().any(v => blit_matches(v, j))
}

///|
fn literal_expected(values : Array[BLit]) -> String {
  values
  .map(v => {
    match v {
      LStr(s) => Json::string(s).stringify()
      other => blit_text(other)
    }
  })
  .join(" | ")
}

///|
fn sb_encode_issue(issue : @Schema.Issue) -> EncodingError {
  EncodingError::encode(module_name="SchemaBinary", issue.format())
}

///|
fn encode_issue_at(
  ctx : EncCtx,
  issue : @Schema.Issue,
  seg : @Schema.PathSegment,
) -> EncodingError {
  let path = ctx.path.copy()
  path.push(seg)
  sb_encode_issue(@Schema.Issue::Pointer(path~, issue~))
}

///|
fn sb_format_u8(buf : BytesView) -> String {
  let sb = StringBuilder()
  sb.write_string("Uint8Array([")
  for i in 0..<buf.length() {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string(buf[i].to_int().to_string())
  }
  sb.write_string("])")
  sb.to_string()
}

///|
fn value_wire_code(layout : Layout, value : Json) -> Int32 raise EncodingError {
  match layout.node {
    Lit(leaf, values) => {
      if !has_literal(values, value) {
        raise sb_encode_fail(literal_expected(values))
      }
      value_wire_code(leaf, value)
    }
    Leaf(KBool, _) =>
      match value {
        True => WIRE_TRUE
        False => WIRE_FALSE
        _ => raise sb_encode_fail("a boolean")
      }
    Leaf(KNumber, _) => {
      guard json_number_value(value) is Some(d) else {
        raise sb_encode_fail("a number")
      }
      if is_varint_number(d) {
        return WIRE_VARINT
      }
      let scale = decimal_scale(d)
      if scale == 0 {
        WIRE_FIXED64
      } else {
        scale * 8 + WIRE_DECIMAL
      }
    }
    Leaf(KInt, _) => {
      guard value is Number(d, ..) && is_safe_integer(d) else {
        raise sb_encode_fail("an integer")
      }
      WIRE_VARINT
    }
    Leaf(KI32 | KU32, _) => WIRE_FIXED32
    _ => WIRE_SIZED
  }
}

///|
fn encode_wire_payload(
  ctx : EncCtx,
  layout : Layout,
  value : Json,
  wire : Int32,
  w : BWriter,
) -> Unit raise EncodingError {
  let kind = wire % 8
  if kind == WIRE_FALSE || kind == WIRE_TRUE {
    return
  }
  if kind == WIRE_VARINT {
    w.number_varint(json_number_value(value).unwrap_or(0.0))
  } else if kind == WIRE_FIXED64 {
    w.f64(json_number_value(value).unwrap_or(0.0))
  } else if kind == WIRE_FIXED32 {
    encode_value(ctx, layout, value, w)
  } else if kind == WIRE_DECIMAL {
    let scale = wire / 8
    let d = json_number_value(value).unwrap_or(0.0)
    w.number_varint(js_round(d * pow10[scale]))
    w.uvarint(scale)
  } else {
    encode_sized(ctx, layout, value, w)
  }
}

///|
fn encode_sized(
  ctx : EncCtx,
  layout : Layout,
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  let mark = w.begin_sized()
  encode_value(ctx, layout, value, w)
  w.end_sized(mark)
}

///|
fn encode_struct_field(
  ctx : EncCtx,
  field : SField,
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  let wire = value_wire_code(field.layout, value)
  let kind = wire % 8
  if kind == WIRE_SIZED {
    w.uvarint64(field.id.to_uint64() * 8UL)
    let mark = w.begin_sized()
    encode_value(ctx, field.layout, value, w)
    w.end_sized(mark)
    return
  }
  w.uvarint64(field.id.to_uint64() * 8UL + kind.to_uint64())
  encode_wire_payload(ctx, field.layout, value, wire, w)
}

///|
fn extra_pairs(sl : SL, obj : Map[String, Json]) -> Array[(String, Bytes)] {
  let pairs : Array[(String, Bytes)] = []
  if sl.extra is None {
    return pairs
  }
  for key, _ in obj {
    if sl.names.contains(key) {
      continue
    }
    pairs.push((key, utf8_of(key)))
  }
  stable_sort(pairs, (a, b) => bytes_compare(a.1, b.1))
  pairs
}

///|
fn encode_extra_pairs(
  ctx : EncCtx,
  sl : SL,
  pairs : Array[(String, Bytes)],
  obj : Map[String, Json],
  w : BWriter,
  keys : InternWrite?,
) -> Unit raise EncodingError {
  guard sl.extra is Some(extra) else { return }
  for pair in pairs {
    let (key, key_bytes) = pair
    let value = obj.get(key).unwrap_or(Json::null())
    let wire = value_wire_code(extra.layout, value)
    let kind = wire % 8
    match keys {
      None => w.uvarint(key_bytes.length() * 8 + kind)
      Some(table) => {
        if !table.disabled {
          match table.find(key) {
            Some(r) => {
              w.uvarint(r * 16 + kind * 2 + 1)
              encode_wire_payload(ctx, extra.layout, value, wire, w)
              continue
            }
            None => table.add(key)
          }
        }
        w.uvarint(key_bytes.length() * 16 + kind * 2)
      }
    }
    w.bytes(key_bytes[:])
    encode_wire_payload(ctx, extra.layout, value, wire, w)
  }
}

///|
fn missing_key(ctx : EncCtx, name : String) -> EncodingError {
  encode_issue_at(
    ctx,
    @Schema.Issue::MissingKey,
    @Schema.PathSegment::Key(name),
  )
}

///|
fn missing_index(ctx : EncCtx, index : Int32) -> EncodingError {
  encode_issue_at(
    ctx,
    @Schema.Issue::MissingKey,
    @Schema.PathSegment::Index(index),
  )
}

///|
fn excess_index(ctx : EncCtx, index : Int32) -> EncodingError {
  encode_issue_at(
    ctx,
    @Schema.Issue::InvalidValue(
      actual=None,
      message="Expected no excess property",
    ),
    @Schema.PathSegment::Index(index),
  )
}

///|
fn push_path(ctx : EncCtx, seg : @Schema.PathSegment) -> Unit {
  ctx.path.push(seg)
}

///|
fn pop_path(ctx : EncCtx) -> Unit {
  if ctx.path.length() > 0 {
    ignore(ctx.path.pop())
  }
}

///|
fn encode_struct_fields(
  ctx : EncCtx,
  sl : SL,
  obj : Map[String, Json],
  w : BWriter,
) -> Unit raise EncodingError {
  if sl.extra is Some(_) {
    let keys = ctx.intern
    ctx.intern = None
    let pairs = extra_pairs(sl, obj)
    if pairs.length() > 0 {
      w.uvarint(0)
      let mark = w.begin_sized()
      encode_extra_pairs(ctx, sl, pairs, obj, w, keys)
      w.end_sized(mark)
    }
  }
  for field in sl.fields {
    match obj.get(field.name) {
      None =>
        if field.optional {
          continue
        } else {
          raise missing_key(ctx, field.name)
        }
      Some(v) => encode_struct_field(ctx, field, v, w)
    }
  }
}

///|
fn encode_struct_positional(
  ctx : EncCtx,
  sl : SL,
  obj : Map[String, Json],
  w : BWriter,
) -> Unit raise EncodingError {
  let keys = ctx.intern
  ctx.intern = None
  let bitmap_bytes = (sl.optional_count + 7) >> 3
  let bitmap = w.len
  for _ in 0..<bitmap_bytes {
    w.byte(b'\x00')
  }
  let mut optional_index = 0
  for field in sl.fields {
    let present = obj.get(field.name)
    if field.optional {
      if present is Some(_) {
        let at = bitmap + (optional_index >> 3)
        w.buf[at] = (w.buf[at].to_int() | (1 << (optional_index & 7))).to_byte()
      }
      optional_index += 1
      if present is None {
        continue
      }
    } else if present is None {
      raise missing_key(ctx, field.name)
    }
    let v = present.unwrap_or(Json::null())
    if field.inline {
      encode_value(ctx, field.layout, v, w)
    } else {
      encode_sized(ctx, field.layout, v, w)
    }
  }
  if sl.extra is Some(_) {
    let pairs = extra_pairs(sl, obj)
    w.uvarint(pairs.length())
    encode_extra_pairs(ctx, sl, pairs, obj, w, keys)
  }
}

///|
const INTERN_NONE : Int32 = 0

///|
const INTERN_SELF : Int32 = 1

///|
const INTERN_ELEMENTS : Int32 = 2

///|
const INTERN_KEYS : Int32 = 3

///|
const RUN_MAX_FIELDS : Int32 = 30

///|
const RUN_EXTRA_BIT : Int32 = 1073741824

///|
fn intern_kind(layout : Layout) -> Int32 {
  match layout.node {
    Leaf(KString, _) => INTERN_SELF
    Arr(al) =>
      match al.uniform {
        Some(u) if u.node is Leaf(KString, _) => INTERN_ELEMENTS
        _ => INTERN_NONE
      }
    Struct(sl) => if sl.extra is Some(_) { INTERN_KEYS } else { INTERN_NONE }
    _ => INTERN_NONE
  }
}

///|
priv struct RunPlan {
  sl : SL
  intern : Array[Int32]
  shapes : Bool
  by_name : Map[String, Int32]?
}

///|
fn run_plan(al : AL) -> RunPlan? {
  let uniform = match al.uniform {
    Some(u) => u
    None => {
      if al.rest.length() != 1 {
        return None
      }
      let u = al.rest[0]
      for slot in al.elements {
        if slot.optional || slot.layout.lid != u.lid {
          return None
        }
      }
      u
    }
  }
  guard uniform.node is Struct(sl) else { return None }
  let shapes = sl.fields.length() <= RUN_MAX_FIELDS
  let by_name = if shapes && sl.extra is None {
    let m : Map[String, Int32] = Map([])
    for i, f in sl.fields {
      m[f.name] = i
    }
    Some(m)
  } else {
    None
  }
  Some({
    sl,
    intern: sl.fields.map(f => intern_kind(f.layout)),
    shapes,
    by_name,
  })
}

///|
fn intern_table(tables : Array[InternWrite?], index : Int32) -> InternWrite {
  match tables[index] {
    Some(t) => t
    None => {
      let t = InternWrite::new()
      tables[index] = Some(t)
      t
    }
  }
}

///|
fn encode_interned(
  table : InternWrite,
  ctx : EncCtx,
  layout : Layout,
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  if !table.disabled {
    let key = match value {
      String(s) => Some(s)
      _ => None
    }
    if key is Some(k) {
      match table.find(k) {
        Some(r) => {
          w.uvarint(r * 2 + 1)
          return
        }
        None => table.add(k)
      }
    }
  }
  let mark = w.begin_sized()
  encode_value(ctx, layout, value, w)
  w.end_sized_run(mark)
}

///|
fn encode_struct_run(
  ctx : EncCtx,
  plan : RunPlan,
  arr : Array[Json],
  w : BWriter,
) -> Unit raise EncodingError {
  let shapes : Array[Int32] = []
  let tables : Array[InternWrite?] = Array::make(plan.sl.fields.length(), None)
  for i, row in arr {
    push_path(ctx, @Schema.PathSegment::Index(i))
    errdefer pop_path(ctx)
    let mark = w.begin_sized()
    encode_run_row(ctx, plan, shapes, tables, row, w)
    w.end_sized(mark)
    pop_path(ctx)
  }
}

///|
fn encode_run_row(
  ctx : EncCtx,
  plan : RunPlan,
  shapes : Array[Int32],
  tables : Array[InternWrite?],
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  guard value is Object(obj) else { raise sb_encode_fail("an object") }
  let sl = plan.sl
  let fields = sl.fields
  let pairs = if sl.extra is Some(_) {
    let found = extra_pairs(sl, obj)
    if found.length() > 0 {
      Some(found)
    } else {
      None
    }
  } else {
    None
  }
  let wide = !plan.shapes
  let mut mask = if pairs is Some(_) { RUN_EXTRA_BIT } else { 0 }
  match plan.by_name {
    Some(by_name) => {
      mask = 0
      for key, _ in obj {
        if by_name.get(key) is Some(i) {
          mask = mask | (1 << i)
        }
      }
      for i, f in fields {
        if !f.optional && (mask & (1 << i)) == 0 {
          raise missing_key(ctx, f.name)
        }
      }
    }
    None =>
      for i, f in fields {
        if obj.contains(f.name) {
          if !wide {
            mask = mask | (1 << i)
          }
        } else if !f.optional {
          raise missing_key(ctx, f.name)
        }
      }
  }
  let mut shape = -1
  for i, s in shapes {
    if s == mask {
      shape = i
      break
    }
  }
  if shape >= 0 {
    w.uvarint(shape + 1)
  } else {
    w.uvarint(0)
    if !wide {
      shapes.push(mask)
    }
  }
  let new_shape = shape < 0
  let positional_shape = ctx.positional && !wide
  if new_shape && positional_shape {
    w.uvarint(mask)
  }
  if pairs is Some(ps) {
    if new_shape && !positional_shape {
      w.uvarint(0)
    }
    let mark = w.begin_sized()
    encode_extra_pairs(ctx, sl, ps, obj, w, None)
    w.end_sized_run(mark)
  }
  for i, field in fields {
    let present = obj.get(field.name)
    if wide {
      if present is None {
        continue
      }
    } else if (mask & (1 << i)) == 0 {
      continue
    }
    if new_shape && !positional_shape {
      w.uvarint64(field.id.to_uint64())
    }
    let v = present.unwrap_or(Json::null())
    let kind = plan.intern[i]
    if kind == INTERN_SELF {
      encode_interned(intern_table(tables, i), ctx, field.layout, v, w)
    } else {
      if kind != INTERN_NONE {
        ctx.intern = Some(intern_table(tables, i))
      }
      let mark = w.begin_sized()
      encode_value(ctx, field.layout, v, w)
      w.end_sized_run(mark)
      ctx.intern = None
    }
  }
}

///|
fn array_slot(al : AL, index : Int32, count : Int32) -> Layout {
  let element_len = al.elements.length()
  if index < element_len {
    return al.elements[index].layout
  }
  let tail_len = if al.rest.length() > 1 { al.rest.length() - 1 } else { 0 }
  let threshold = if element_len > count - tail_len {
    element_len
  } else {
    count - tail_len
  }
  if index >= threshold {
    al.rest[index - threshold + 1]
  } else {
    al.rest[0]
  }
}

///|
fn encode_array(
  ctx : EncCtx,
  al : AL,
  arr : Array[Json],
  w : BWriter,
) -> Unit raise EncodingError {
  let count = arr.length()
  if al.rest.length() == 0 && count > al.elements.length() {
    raise excess_index(ctx, al.elements.length())
  }
  if count < al.min_count {
    raise missing_index(ctx, count)
  }
  if al.has_count {
    w.uvarint(count)
  }
  if count > 0 {
    if run_plan(al) is Some(plan) {
      encode_struct_run(ctx, plan, arr, w)
      return
    }
  }
  if al.uniform is Some(uniform) {
    if uniform.node is Leaf(KNumber, _) {
      encode_number_run(arr, w)
      return
    }
    let table = ctx.intern
    ctx.intern = None
    if table is Some(t) {
      for v in arr {
        encode_interned(t, ctx, uniform, v, w)
      }
      return
    }
    let inline = is_inline_slot(uniform)
    for v in arr {
      if inline {
        encode_value(ctx, uniform, v, w)
      } else {
        encode_sized(ctx, uniform, v, w)
      }
    }
    return
  }
  for i, v in arr {
    let slot = array_slot(al, i, count)
    if is_inline_slot(slot) {
      encode_value(ctx, slot, v, w)
    } else {
      encode_sized(ctx, slot, v, w)
    }
  }
}

///|
fn encode_number_run(
  arr : Array[Json],
  w : BWriter,
) -> Unit raise EncodingError {
  let values : Array[Double] = []
  let scales : Array[Int32] = []
  let mut varint = true
  let mut decimal = true
  for v in arr {
    guard json_number_value(v) is Some(d) else {
      raise sb_encode_fail("a number")
    }
    values.push(d)
    if !varint && !decimal {
      scales.push(0)
      continue
    }
    if is_varint_number(d) {
      let magnitude = if d < 0.0 { -d } else { d }
      if magnitude > DECIMAL_MANTISSA_MAX {
        decimal = false
      }
      scales.push(0)
    } else {
      varint = false
      let scale = decimal_scale(d)
      if scale == 0 {
        decimal = false
      }
      scales.push(scale)
    }
  }
  if varint {
    w.byte(b'\x01')
    for d in values {
      w.number_varint(d)
    }
  } else if decimal {
    w.byte(b'\x02')
    for i, d in values {
      let scale = if is_integer_double(d) { 0 } else { scales[i] }
      let mantissa = if scale == 0 { d } else { js_round(d * pow10[scale]) }
      let negative = is_negative_double(mantissa)
      let magnitude = if negative { -mantissa } else { mantissa }
      let code = (
          magnitude.to_int64().reinterpret_as_uint64() * 2UL +
          (if negative { 1UL } else { 0UL })
        ) *
        16UL +
        scale.to_uint64()
      w.uvarint64(code)
    }
  } else {
    w.byte(b'\x00')
    for d in values {
      w.f64(d)
    }
  }
}

///|
fn object_has_sentinels(variant : Variant, obj : Map[String, Json]) -> Bool {
  for s in variant.sentinels {
    guard s.0 is KName(k) else { return false }
    guard obj.get(k) is Some(v) && blit_matches(s.1, v) else { return false }
  }
  true
}

///|
fn array_has_sentinels(variant : Variant, arr : Array[Json]) -> Bool {
  for s in variant.sentinels {
    guard s.0 is KIndex(i) else { return false }
    guard i < arr.length() && blit_matches(s.1, arr[i]) else { return false }
  }
  true
}

///|
fn matches_variant(variant : Variant, value : Json) -> Bool {
  match value {
    Array(arr) => variant.tuple && array_has_sentinels(variant, arr)
    Object(obj) => !variant.tuple && object_has_sentinels(variant, obj)
    _ => false
  }
}

///|
fn encode_variant(
  ctx : EncCtx,
  variant : Variant,
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  if ctx.positional {
    w.uvarint(variant.position)
  } else {
    w.byte(b'\x0A')
    w.u32le(variant.tag)
  }
  encode_value(ctx, variant.payload, value, w)
}

///|
fn matches_layout(layout : Layout, value : Json) -> Bool {
  match (layout.node, value) {
    (Lit(_, values), v) => has_literal(values, v)
    (Leaf(KBool, _), True | False) => true
    (Leaf(KNull | KUndefined, _), Null) => true
    (Leaf(KNumber | KInt | KI32 | KU32, _), Number(_, ..)) => true
    (Leaf(KString | KBigInt | KI64 | KU64 | KBytes, _), String(_)) => true
    (Leaf(KJson, _), _) => true
    (Arr(_), Array(_)) => true
    (Struct(_), Object(_)) => true
    (ExitL(_, _, _), Object(m)) =>
      m.get("_tag") is Some(String("Success" | "Failure"))
    _ => false
  }
}

///|
fn encode_union(
  ctx : EncCtx,
  ul : UL,
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  match ul.discriminator {
    Some((key, rows)) =>
      if value is Object(obj) && obj.get(key) is Some(tag) {
        for row in rows {
          if blit_matches(row.0, tag) {
            if object_has_sentinels(row.1, obj) {
              encode_variant(ctx, row.1, value, w)
              return
            }
            break
          }
        }
      }
    None =>
      for variant in ul.variants {
        if matches_variant(variant, value) {
          encode_variant(ctx, variant, value, w)
          return
        }
      }
  }
  for mem in ul.others {
    if matches_layout(mem.layout, value) {
      if ctx.positional {
        w.uvarint(mem.position)
      } else {
        w.byte(mem.kind.to_byte())
      }
      encode_value(ctx, mem.layout, value, w)
      return
    }
  }
  raise sb_encode_fail(ul.expected)
}

///|
fn encode_exit(
  ctx : EncCtx,
  value_l : Layout,
  error_l : Layout,
  defect_l : Layout,
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  guard value is Object(m) else { raise sb_encode_fail("an Exit") }
  match m.get("_tag") {
    Some(String("Success")) => {
      w.byte(b'\x00')
      encode_value(ctx, value_l, m.get("value").unwrap_or(Json::null()), w)
    }
    Some(String("Failure")) => {
      guard m.get("cause") is Some(Array(reasons)) else {
        raise sb_encode_fail("a Cause")
      }
      w.byte(b'\x01')
      w.uvarint(reasons.length())
      for reason in reasons {
        guard reason is Object(rm) else {
          raise sb_encode_fail("a Cause.Reason")
        }
        let mark = w.begin_sized()
        match rm.get("_tag") {
          Some(String("Fail")) => {
            w.byte(b'\x00')
            encode_value(
              ctx,
              error_l,
              rm.get("error").unwrap_or(Json::null()),
              w,
            )
          }
          Some(String("Die")) => {
            w.byte(b'\x01')
            encode_value(
              ctx,
              defect_l,
              rm.get("defect").unwrap_or(Json::null()),
              w,
            )
          }
          Some(String("Interrupt")) =>
            match rm.get("fiberId") {
              Some(Number(n, ..)) => {
                w.byte(b'\x03')
                w.f64(n)
              }
              _ => w.byte(b'\x02')
            }
          _ => raise sb_encode_fail("a Cause.Reason")
        }
        w.end_sized(mark)
      }
    }
    _ => raise sb_encode_fail("an Exit")
  }
}

///|
fn encode_value(
  ctx : EncCtx,
  layout : Layout,
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  match layout.node {
    Lit(leaf, values) => {
      if !has_literal(values, value) {
        raise sb_encode_fail(literal_expected(values))
      }
      encode_value(ctx, leaf, value, w)
    }
    Leaf(KBool, _) =>
      match value {
        True => w.byte(b'\x01')
        False => w.byte(b'\x00')
        _ => raise sb_encode_fail("a boolean")
      }
    Leaf(KNull, _) => if !(value is Null) { raise sb_encode_fail("null") }
    Leaf(KUndefined, _) =>
      if !(value is Null) {
        raise sb_encode_fail("undefined")
      }
    Leaf(KNumber, _) => {
      guard json_number_value(value) is Some(d) else {
        raise sb_encode_fail("a number")
      }
      if is_varint_number(d) {
        w.number_varint(d)
        return
      }
      let scale = decimal_scale(d)
      if scale > 0 {
        w.number_varint(js_round(d * pow10[scale]))
        w.byte(scale.to_byte())
      } else {
        w.f64(d)
      }
    }
    Leaf(KInt, _) => {
      guard value is Number(d, ..) && is_safe_integer(d) else {
        raise sb_encode_fail("an integer")
      }
      w.number_varint(d)
    }
    Leaf(KString, slot) => {
      guard value is String(s) else { raise sb_encode_fail("a string") }
      match ctx.dict {
        None => w.string(s)
        Some(dict) => encode_dict_string(dict, slot, s, w)
      }
    }
    Leaf(KBytes, _) => {
      guard value is String(s) else { raise sb_encode_fail("a Uint8Array") }
      let bytes = Base64::decode(s) catch {
        _ => raise sb_encode_fail("a Uint8Array (base64)")
      }
      w.bytes(bytes[:])
    }
    Leaf(KBigInt, _) => {
      guard json_bigint(value) is Some(n) else {
        raise sb_encode_fail("a bigint")
      }
      let zero = @bigint.BigInt::from_int(0)
      let one = @bigint.BigInt::from_int(1)
      let mut u = if n >= zero { n << 1 } else { (-n << 1) - one }
      let mask = @bigint.BigInt::from_int(0x7F)
      while u > mask {
        w.byte(((u & mask).to_int() | 0x80).to_byte())
        u = u >> 7
      }
      w.byte(u.to_int().to_byte())
    }
    Leaf(KI32, _) => {
      guard value is Number(d, ..) &&
        is_integer_double(d) &&
        d >= -2147483648.0 &&
        d <= 2147483647.0 else {
        raise sb_encode_fail("a 32-bit integer")
      }
      w.u32le(d.to_int().reinterpret_as_uint())
    }
    Leaf(KU32, _) => {
      guard value is Number(d, ..) &&
        is_integer_double(d) &&
        d >= 0.0 &&
        d <= 4294967295.0 else {
        raise sb_encode_fail("a 32-bit unsigned integer")
      }
      w.u32le(d.to_int64().to_uint())
    }
    Leaf(KI64, _) => {
      guard json_bigint(value) is Some(n) &&
        n >= @bigint.BigInt::from_int64(-9223372036854775808L) &&
        n <= @bigint.BigInt::from_int64(9223372036854775807L) else {
        raise sb_encode_fail("a 64-bit integer")
      }
      w.u64le(n.to_int64().reinterpret_as_uint64())
    }
    Leaf(KU64, _) => {
      guard json_bigint(value) is Some(n) &&
        n >= @bigint.BigInt::from_int(0) &&
        n <= @bigint.BigInt::from_uint64(18446744073709551615UL) else {
        raise sb_encode_fail("a 64-bit unsigned integer")
      }
      w.u64le(n.to_uint64())
    }
    Leaf(KJson, _) => w.string(js_json_text(value))
    Struct(sl) => {
      guard value is Object(obj) else { raise sb_encode_fail("an object") }
      if ctx.positional {
        encode_struct_positional(ctx, sl, obj, w)
      } else {
        encode_struct_fields(ctx, sl, obj, w)
      }
    }
    Arr(al) => {
      guard value is Array(arr) else { raise sb_encode_fail("an array") }
      encode_array(ctx, al, arr, w)
    }
    Union(ul) => encode_union(ctx, ul, value, w)
    ExitL(v, e, d) => encode_exit(ctx, v, e, d, value, w)
    Never | Pending => raise sb_encode_fail("never")
  }
}

///|
fn write_frame(
  ctx : EncCtx,
  c : CompiledLayout,
  value : Json,
  w : BWriter,
) -> Unit raise EncodingError {
  let mark = w.begin_sized()
  if ctx.positional {
    w.byte(b'\x21')
    w.bytes(c.fingerprint[:])
  } else {
    w.byte(b'\x20')
  }
  encode_value(ctx, c.root, value, w)
  w.end_sized(mark)
}

///|
fn encode_frames(
  c : CompiledLayout,
  values : ArrayView[Json],
  positional : Bool,
  dict : DictWrite?,
) -> Bytes raise EncodingError {
  let ctx : EncCtx = { positional, intern: None, dict, path: [], }
  let w = BWriter::new()
  errdefer (if dict is Some(d) { d.rollback() })
  for v in values {
    write_frame(ctx, c, v, w)
  }
  if dict is Some(d) {
    d.commit()
  }
  w.to_bytes()
}

// ---------------------------------------------------------------------------
// Decoding
// ---------------------------------------------------------------------------

///|
const MAX_NESTING_DEPTH : Int32 = 512

///|
fn decode_checked(layout : Layout, r : BReader) -> Json? raise EncodingError {
  let value = decode_value(layout, r)
  if value is Some(_) && r.pos != r.end {
    raise sb_invalid("no leftover bytes")
  }
  value
}

///|
fn decode_sized(layout : Layout, r : BReader) -> Json? raise EncodingError {
  let saved = r.enter(r.uvarint())
  let value = decode_checked(layout, r)
  r.exit(saved)
  value
}

///|
fn decode_slot(layout : Layout, r : BReader) -> Json? raise EncodingError {
  if is_self_delimiting(layout) {
    return decode_value(layout, r)
  }
  let size = match packed_size(layout) {
    Some(s) => s
    None => if is_zero_width_leaf(layout) { 0 } else { r.uvarint() }
  }
  let saved = r.enter(size)
  let value = decode_checked(layout, r)
  r.exit(saved)
  value
}

///|
fn is_zero_width_leaf(layout : Layout) -> Bool {
  layout.node is Leaf(KNull | KUndefined, _)
}

///|
fn skip_field_varint(r : BReader) -> Unit raise EncodingError {
  while (r.byte().to_int() & 0x80) != 0 {

  }
}

///|
fn skip_field_payload(kind : Int32, r : BReader) -> Unit raise EncodingError {
  if kind == WIRE_SIZED {
    let _ = r.take(r.uvarint())
  } else if kind == WIRE_VARINT {
    skip_field_varint(r)
  } else if kind == WIRE_FIXED64 {
    let _ = r.take(8)
  } else if kind == WIRE_DECIMAL {
    skip_field_varint(r)
    skip_field_varint(r)
  } else if kind == WIRE_FIXED32 {
    let _ = r.take(4)
  }
}

///|
fn decode_scalar_field(kind : Int32, r : BReader) -> Json raise EncodingError {
  if kind == WIRE_FALSE {
    Json::boolean(false)
  } else if kind == WIRE_TRUE {
    Json::boolean(true)
  } else if kind == WIRE_VARINT {
    Json::number(r.number_varint())
  } else if kind == WIRE_FIXED64 {
    number_json(r.f64())
  } else if kind == WIRE_DECIMAL {
    let mantissa = r.number_varint()
    let scale = r.uvarint()
    if scale == 0 || scale > 8 {
      raise sb_invalid("a decimal scale in [1, 8]")
    }
    Json::number(mantissa / pow10[scale])
  } else {
    raise sb_invalid("matching field wire kind")
  }
}

///|
fn decode_field_payload(
  layout : Layout,
  wire_mask : Int32,
  kind : Int32,
  r : BReader,
) -> Json? raise EncodingError {
  if (wire_mask & (1 << kind)) == 0 {
    if r.reject_unknown {
      raise sb_invalid("matching field wire kind")
    }
    skip_field_payload(kind, r)
    return None
  }
  if kind == WIRE_FIXED32 {
    return Some(decode_fixed32(layout, r))
  }
  if kind != WIRE_SIZED {
    let value = decode_scalar_field(kind, r)
    if layout.node is Lit(_, values) && !has_literal(values, value) {
      raise sb_invalid(literal_expected(values))
    }
    return Some(value)
  }
  let saved = r.enter(r.uvarint())
  let value = decode_checked(layout, r)
  r.exit(saved)
  value
}

///|
fn decode_fixed32(layout : Layout, r : BReader) -> Json raise EncodingError {
  let u = r.u32le()
  if layout.node is Leaf(KU32, _) {
    Json::number(u.to_uint64().to_double())
  } else {
    Json::number(u.reinterpret_as_int().to_double())
  }
}

///|
fn decode_extra_pair(
  sl : SL,
  r : BReader,
  out : Map[String, Json],
  seen : Map[String, Bool],
  keys : Array[Json]?,
) -> Unit raise EncodingError {
  let code = r.uvarint()
  let (key, kind) = match keys {
    None => {
      let key_len = code / 8
      (r.read_utf8(key_len), code - key_len * 8)
    }
    Some(table) => {
      let key_code = code / 16
      let kind = (code - key_code * 16) / 2
      if (code & 1) == 1 {
        if key_code >= table.length() {
          raise sb_invalid("a known back-reference")
        }
        guard table[key_code] is String(k) else {
          raise sb_invalid("a known back-reference")
        }
        (k, kind)
      } else {
        let k = r.read_utf8(key_code)
        table.push(Json::string(k))
        (k, kind)
      }
    }
  }
  if sl.names.contains(key) {
    raise sb_invalid("an extra key distinct from declared fields")
  }
  if seen.contains(key) {
    raise sb_invalid("unique extra keys")
  }
  seen[key] = true
  guard sl.extra is Some(extra) else {
    if r.reject_unknown {
      raise sb_invalid("a key matching an index signature")
    }
    skip_field_payload(kind, r)
    return
  }
  let value = decode_field_payload(extra.layout, extra.wire_mask, kind, r)
  if value is Some(v) {
    out[key] = v
  }
}

///|
fn decode_extra_pairs(
  sl : SL,
  r : BReader,
  out : Map[String, Json],
  keys : Array[Json]?,
) -> Unit raise EncodingError {
  let seen : Map[String, Bool] = Map([])
  while r.pos < r.end {
    decode_extra_pair(sl, r, out, seen, keys)
  }
}

///|
fn check_required_fields(
  sl : SL,
  r : BReader,
  out : Map[String, Json],
) -> Unit raise EncodingError {
  for f in sl.fields {
    if !f.optional && !out.contains(f.name) {
      raise r.missing_key(f.name)
    }
  }
}

///|
fn decode_struct(sl : SL, r : BReader) -> Json raise EncodingError {
  let keys = if sl.extra is Some(_) {
    let k = r.intern
    r.intern = None
    k
  } else {
    None
  }
  let out : Map[String, Json] = Map([])
  let seen : Map[UInt32, Bool] = Map([])
  let mut seen_extra = false
  while r.pos < r.end {
    let tag = r.uvarint64()
    if tag > 0x7FFFFFFFFUL {
      raise sb_invalid("uvarint")
    }
    let id = (tag >> 3).to_uint()
    let kind = (tag & 7UL).to_int()
    if id == 0U {
      if seen_extra {
        raise sb_invalid("unique field ids")
      }
      seen_extra = true
      if kind != WIRE_SIZED {
        raise sb_invalid("extra field map")
      }
      let saved = r.enter(r.uvarint())
      decode_extra_pairs(sl, r, out, keys)
      r.exit(saved)
      continue
    }
    if seen.contains(id) {
      raise sb_invalid("unique field ids")
    }
    seen[id] = true
    match sl.by_id.get(id) {
      None => {
        if r.reject_unknown {
          raise sb_invalid("a known field id")
        }
        skip_field_payload(kind, r)
      }
      Some(field) => {
        let value = decode_field_payload(field.layout, field.wire_mask, kind, r)
        if value is Some(v) {
          out[field.name] = v
        }
      }
    }
  }
  check_required_fields(sl, r, out)
  Json::object(out)
}

///|
fn decode_struct_positional(sl : SL, r : BReader) -> Json raise EncodingError {
  let keys = if sl.extra is Some(_) {
    let k = r.intern
    r.intern = None
    k
  } else {
    None
  }
  let out : Map[String, Json] = Map([])
  let bitmap_bytes = (sl.optional_count + 7) >> 3
  let bitmap = r.pos
  if bitmap_bytes > 0 {
    if r.pos + bitmap_bytes > r.end {
      raise sb_invalid("complete value")
    }
    r.pos += bitmap_bytes
  }
  let mut optional_index = 0
  for field in sl.fields {
    if field.optional {
      let b = r.buf[bitmap + (optional_index >> 3)].to_int()
      let present = (b & (1 << (optional_index & 7))) != 0
      optional_index += 1
      if !present {
        continue
      }
    }
    let value = if field.inline {
      decode_slot(field.layout, r)
    } else {
      decode_sized(field.layout, r)
    }
    match value {
      Some(v) => out[field.name] = v
      None => if !field.optional { raise r.missing_key(field.name) }
    }
  }
  if sl.extra is Some(_) {
    let count = r.uvarint()
    if count > r.remaining() {
      raise sb_invalid("complete value")
    }
    let seen : Map[String, Bool] = Map([])
    for _ in 0..<count {
      decode_extra_pair(sl, r, out, seen, keys)
    }
  }
  Json::object(out)
}

///|
priv enum RunSlot {
  RField(SField)
  RExtra
  RUnknown
}

///|
fn decode_interned(
  table : Array[Json],
  layout : Layout,
  r : BReader,
) -> Json? raise EncodingError {
  let code = r.uvarint()
  if (code & 1) == 1 {
    let idx = (code - 1) / 2
    if idx >= table.length() {
      raise sb_invalid("a known back-reference")
    }
    return Some(table[idx])
  }
  if layout.node is Leaf(KString, _) && r.dict is None {
    let value = Json::string(r.read_utf8(code / 2))
    table.push(value)
    return Some(value)
  }
  let saved = r.enter(code / 2)
  let value = decode_checked(layout, r)
  r.exit(saved)
  if value is Some(v) {
    table.push(v)
  }
  value
}

///|
fn decode_struct_run(
  plan : RunPlan,
  count : Int32,
  r : BReader,
) -> Json raise EncodingError {
  let out : Array[Json] = []
  let shapes : Array[Array[RunSlot]] = []
  let tables : Array[Array[Json]?] = Array::make(plan.sl.fields.length(), None)
  for i in 0..<count {
    r.push_path(@Schema.PathSegment::Index(i))
    errdefer r.pop_path()
    let saved = r.enter(r.uvarint())
    let row = decode_run_row(plan, shapes, tables, r)
    r.exit(saved)
    r.pop_path()
    out.push(row)
  }
  Json::array(out)
}

///|
fn positional_run_shape(
  sl : SL,
  r : BReader,
) -> Array[RunSlot] raise EncodingError {
  let mask = r.uvarint()
  let n = sl.fields.length()
  let field_bits = mask & (RUN_EXTRA_BIT - 1)
  if mask > RUN_EXTRA_BIT * 2 - 1 || (n < 31 && field_bits >> n != 0) {
    raise sb_invalid("a known row shape")
  }
  let shape : Array[RunSlot] = []
  if (mask & RUN_EXTRA_BIT) != 0 {
    shape.push(RExtra)
  }
  for i, f in sl.fields {
    if (field_bits & (1 << i)) != 0 {
      shape.push(RField(f))
    }
  }
  shape
}

///|
fn decode_run_row(
  plan : RunPlan,
  shapes : Array[Array[RunSlot]],
  tables : Array[Array[Json]?],
  r : BReader,
) -> Json raise EncodingError {
  let sl = plan.sl
  let out : Map[String, Json] = Map([])
  let code = r.uvarint()
  let mut shape : Array[RunSlot]? = None
  if code == 0 {
    if r.positional && plan.shapes {
      let s = positional_run_shape(sl, r)
      shapes.push(s)
      shape = Some(s)
    }
  } else {
    if code - 1 >= shapes.length() {
      raise sb_invalid("a known row shape")
    }
    shape = Some(shapes[code - 1])
  }
  match shape {
    Some(s) => {
      for slot in s {
        decode_run_slot(plan, tables, slot, out, r)
      }
      if r.pos != r.end {
        raise sb_invalid("no leftover bytes")
      }
    }
    None => {
      let declared : Array[RunSlot] = []
      let seen_ids : Map[UInt32, Bool] = Map([])
      let mut seen_extra = false
      while r.pos < r.end {
        let id = r.uvarint64()
        if id > 0xFFFFFFFFUL {
          raise sb_invalid("a known field id")
        }
        let id = id.to_uint()
        let slot = if id == 0U {
          if seen_extra {
            raise sb_invalid("unique field ids")
          }
          seen_extra = true
          RExtra
        } else {
          if seen_ids.contains(id) {
            raise sb_invalid("unique field ids")
          }
          seen_ids[id] = true
          match sl.by_id.get(id) {
            Some(f) => RField(f)
            None => {
              if r.reject_unknown {
                raise sb_invalid("a known field id")
              }
              RUnknown
            }
          }
        }
        declared.push(slot)
        decode_run_slot(plan, tables, slot, out, r)
      }
      if plan.shapes {
        shapes.push(declared)
      }
    }
  }
  check_required_fields(sl, r, out)
  Json::object(out)
}

///|
fn decode_run_slot(
  plan : RunPlan,
  tables : Array[Array[Json]?],
  slot : RunSlot,
  out : Map[String, Json],
  r : BReader,
) -> Unit raise EncodingError {
  let code = r.uvarint()
  if (code & 1) == 1 {
    guard slot is RField(f) else { return }
    let idx = (code - 1) / 2
    match tables[f.index] {
      Some(table) if idx < table.length() => out[f.name] = table[idx]
      _ => raise sb_invalid("a known back-reference")
    }
    return
  }
  let saved = r.enter(code / 2)
  match slot {
    RExtra => {
      decode_extra_pairs(plan.sl, r, out, None)
      r.exit(saved)
    }
    RUnknown => r.exit(saved)
    RField(f) => {
      let kind = plan.intern[f.index]
      if kind == INTERN_ELEMENTS || kind == INTERN_KEYS {
        r.intern = Some(run_table(tables, f.index))
      }
      let value = decode_checked(f.layout, r)
      r.intern = None
      r.exit(saved)
      if kind == INTERN_SELF {
        // Effect pushes even an absent value; absent never happens for strings
        run_table(tables, f.index).push(value.unwrap_or(Json::null()))
      }
      if value is Some(v) {
        out[f.name] = v
      }
    }
  }
}

///|
fn run_table(tables : Array[Array[Json]?], index : Int32) -> Array[Json] {
  match tables[index] {
    Some(t) => t
    None => {
      let t : Array[Json] = []
      tables[index] = Some(t)
      t
    }
  }
}

///|
fn decode_array(al : AL, r : BReader) -> Json raise EncodingError {
  let element_len = al.elements.length()
  // Effect's uvarint is a JS safe integer (up to 2^53-1). Read the count
  // widely so allocation-limit bombs like 0xffffffff surface as
  // `Expected array count within allocation limit, got …` instead of an
  // Int32 overflow `complete value`.
  let count_u = if al.has_count {
    let v = r.uvarint64()
    if v > MAX_SAFE_INTEGER {
      raise sb_invalid("safe integer length")
    }
    v
  } else {
    element_len.to_uint64()
  }
  if al.rest.length() == 0 && count_u > element_len.to_uint64() {
    raise sb_invalid("at most \{element_len} elements")
  }
  if count_u < al.min_count.to_uint64() {
    raise sb_invalid("at least \{al.min_count} elements")
  }
  if al.has_count {
    let limit = if al.rest.length() > 0 && is_zero_width_slot(al.rest[0]) {
      4194304
    } else {
      r.remaining() + 1048576
    }
    if count_u > limit.to_uint64() {
      raise sb_invalid(
        "array count within allocation limit",
        got=count_u.to_string(),
      )
    }
  }
  let count = count_u.to_int()
  if count > 0 {
    if run_plan(al) is Some(plan) {
      return decode_struct_run(plan, count, r)
    }
  }
  let out : Array[Json] = []
  if al.uniform is Some(uniform) {
    if uniform.node is Leaf(KNumber, _) {
      return decode_number_run(count, r)
    }
    let table = r.intern
    r.intern = None
    if table is Some(t) {
      for i in 0..<count {
        match decode_interned(t, uniform, r) {
          Some(v) => out.push(v)
          None => raise r.missing_index(i)
        }
      }
      return Json::array(out)
    }
    if is_self_delimiting(uniform) {
      for i in 0..<count {
        match decode_value(uniform, r) {
          Some(v) => out.push(v)
          None => raise r.missing_index(i)
        }
      }
      return Json::array(out)
    }
    if uniform.node is Leaf(KString, _) && r.dict is None {
      for _ in 0..<count {
        out.push(Json::string(r.read_utf8(r.uvarint())))
      }
      return Json::array(out)
    }
    let packed = packed_size(uniform)
    let inline = is_inline_slot(uniform)
    for i in 0..<count {
      let size = if inline { packed.unwrap_or(0) } else { r.uvarint() }
      let saved = r.enter(size)
      let value = decode_checked(uniform, r)
      r.exit(saved)
      match value {
        Some(v) => out.push(v)
        None => raise r.missing_index(i)
      }
    }
    return Json::array(out)
  }
  for i in 0..<count {
    let slot = array_slot(al, i, count)
    let optional = i < element_len && al.elements[i].optional
    if !al.has_count &&
      r.remaining() == 0 &&
      !optional &&
      !is_zero_width_leaf(slot) {
      raise r.missing_index(i)
    }
    match decode_slot(slot, r) {
      Some(v) => out.push(v)
      None =>
        if optional {
          raise sb_invalid("known union mem")
        } else {
          raise r.missing_index(i)
        }
    }
  }
  if !al.has_count && r.pos < r.end {
    raise sb_invalid("at most \{element_len} elements")
  }
  Json::array(out)
}

///|
fn decode_number_run(count : Int32, r : BReader) -> Json raise EncodingError {
  let out : Array[Json] = []
  let mode = r.byte().to_int()
  if mode == 0 {
    if r.remaining() != count * 8 {
      raise sb_invalid("f64")
    }
    for _ in 0..<count {
      out.push(number_json(r.f64()))
    }
    return Json::array(out)
  }
  if mode == 2 {
    for _ in 0..<count {
      let code = r.uvarint64()
      let scale = (code % 16UL).to_int()
      if scale > 8 {
        raise sb_invalid("decimal")
      }
      let sm = code / 16UL
      let magnitude = (sm >> 1).to_double()
      let value = if (sm & 1UL) == 1UL { -magnitude } else { magnitude }
      out.push(
        Json::number(if scale == 0 { value } else { value / pow10[scale] }),
      )
    }
    return Json::array(out)
  }
  if mode != 1 {
    raise sb_invalid("f64")
  }
  for _ in 0..<count {
    out.push(Json::number(r.number_varint()))
  }
  Json::array(out)
}

///|
fn add_sentinels(variant : Variant, payload : Json?) -> Json? {
  match payload {
    Some(Object(m)) if !variant.tuple => {
      for s in variant.sentinels {
        if s.0 is KName(k) {
          m[k] = blit_json(s.1)
        }
      }
      Some(Json::object(m))
    }
    other => other
  }
}

///|
fn blit_json(v : BLit) -> Json {
  match v {
    LStr(s) => Json::string(s)
    LNum(n) => Json::number(n)
    LBool(b) => Json::boolean(b)
  }
}

///|
fn decode_union(ul : UL, r : BReader) -> Json? raise EncodingError {
  let kind = r.byte().to_int()
  if kind == 10 {
    let tag = r.u32le()
    guard ul.by_tag.get(tag) is Some(variant) else {
      if r.reject_unknown {
        raise sb_invalid("known union mem")
      }
      let _ = r.take(r.remaining())
      return None
    }
    return add_sentinels(variant, decode_checked(variant.payload, r))
  }
  guard ul.by_kind.get(kind) is Some(mem) else {
    if r.reject_unknown {
      raise sb_invalid("known union mem")
    }
    let _ = r.take(r.remaining())
    return None
  }
  decode_checked(mem, r)
}

///|
fn decode_union_positional(ul : UL, r : BReader) -> Json? raise EncodingError {
  let p = r.uvarint()
  if p >= ul.by_pos.length() {
    raise sb_invalid("known union mem")
  }
  let (variant, layout) = ul.by_pos[p]
  let payload = decode_checked(layout, r)
  match variant {
    Some(v) => add_sentinels(v, payload)
    None => payload
  }
}

///|
fn require_present(v : Json?) -> Json raise EncodingError {
  match v {
    Some(v) => v
    None => raise sb_invalid("present value")
  }
}

///|
fn decode_exit(
  value_l : Layout,
  error_l : Layout,
  defect_l : Layout,
  r : BReader,
) -> Json raise EncodingError {
  let tag = r.byte().to_int()
  if tag == 0 {
    let v = require_present(decode_checked(value_l, r))
    return { "_tag": "Success", "value": v }
  }
  if tag != 1 {
    raise sb_invalid("bool")
  }
  let count = r.uvarint()
  let reasons : Array[Json] = []
  for _ in 0..<count {
    let saved = r.enter(r.uvarint())
    let rt = r.byte().to_int()
    if rt == 0 {
      let e = require_present(decode_checked(error_l, r))
      reasons.push({ "_tag": "Fail", "error": e })
    } else if rt == 1 {
      let d = require_present(decode_checked(defect_l, r))
      reasons.push({ "_tag": "Die", "defect": d })
    } else if rt == 2 {
      if r.remaining() != 0 {
        raise sb_invalid("empty")
      }
      reasons.push({ "_tag": "Interrupt", "fiberId": Json::null() })
    } else if rt == 3 {
      if r.remaining() != 8 {
        raise sb_invalid("f64")
      }
      reasons.push({ "_tag": "Interrupt", "fiberId": Json::number(r.f64()) })
    } else {
      let _ = r.take(r.remaining())
    }
    r.exit(saved)
  }
  if r.pos != r.end {
    raise sb_invalid("no leftover bytes")
  }
  { "_tag": "Failure", "cause": Json::array(reasons) }
}

///|
fn decode_value(layout : Layout, r : BReader) -> Json? raise EncodingError {
  if r.nesting >= MAX_NESTING_DEPTH {
    raise sb_invalid("nesting depth at most \{MAX_NESTING_DEPTH}")
  }
  r.nesting += 1
  defer {
    r.nesting -= 1
  }
  decode_value_unchecked(layout, r)
}

///|
fn decode_value_unchecked(
  layout : Layout,
  r : BReader,
) -> Json? raise EncodingError {
  match layout.node {
    Lit(leaf, values) => {
      let v = decode_value(leaf, r)
      match v {
        Some(x) if has_literal(values, x) => v
        _ => raise sb_invalid(literal_expected(values))
      }
    }
    Leaf(KBool, _) => {
      if r.remaining() != 1 {
        raise sb_invalid("bool")
      }
      let b = r.byte().to_int()
      if b > 1 {
        raise sb_invalid("bool")
      }
      Some(Json::boolean(b == 1))
    }
    Leaf(KNull | KUndefined, _) => {
      if r.remaining() != 0 {
        raise sb_invalid("empty")
      }
      Some(Json::null())
    }
    Leaf(KNumber, _) => {
      let len = r.remaining()
      if len == 8 {
        return Some(number_json(r.f64()))
      }
      if len == 0 || len > 7 {
        raise sb_invalid("f64")
      }
      let value = r.number_varint()
      if r.remaining() == 0 {
        return Some(Json::number(value))
      }
      let scale = r.byte().to_int()
      if r.remaining() != 0 || scale == 0 || scale > 8 {
        raise sb_invalid("decimal")
      }
      Some(Json::number(value / pow10[scale]))
    }
    Leaf(KInt, _) => Some(Json::number(r.number_varint()))
    Leaf(KString, slot) =>
      match r.dict {
        None => Some(Json::string(r.read_utf8(r.end - r.pos)))
        Some(dict) => Some(Json::string(decode_dict_string(dict, slot, r)))
      }
    Leaf(KBytes, _) => Some(Json::string(Base64::encode(r.take(r.end - r.pos))))
    Leaf(KBigInt, _) => Some(Json::string(r.zigzag().to_string()))
    Leaf(KI32 | KU32, _) => {
      if r.remaining() != 4 {
        raise sb_invalid("a 32-bit integer")
      }
      Some(decode_fixed32(layout, r))
    }
    Leaf(KI64, _) => {
      if r.remaining() != 8 {
        raise sb_invalid("a 64-bit integer")
      }
      Some(Json::string(r.u64le().reinterpret_as_int64().to_string()))
    }
    Leaf(KU64, _) => {
      if r.remaining() != 8 {
        raise sb_invalid("a 64-bit unsigned integer")
      }
      Some(Json::string(r.u64le().to_string()))
    }
    Leaf(KJson, _) => {
      let text = r.read_utf8(r.end - r.pos)
      Some(@json.parse(text) catch { _ => raise sb_invalid("json") })
    }
    ExitL(v, e, d) => Some(decode_exit(v, e, d, r))
    Struct(sl) =>
      Some(
        if r.positional {
          decode_struct_positional(sl, r)
        } else {
          decode_struct(sl, r)
        },
      )
    Arr(al) => Some(decode_array(al, r))
    Union(ul) =>
      if r.positional {
        decode_union_positional(ul, r)
      } else {
        decode_union(ul, r)
      }
    Never | Pending => raise sb_invalid("never")
  }
}

///|
fn decode_frame_body(
  c : CompiledLayout,
  r : BReader,
) -> Json raise EncodingError {
  let envelope = r.byte()
  if r.positional {
    if envelope != b'\x21' {
      raise sb_invalid(
        "version 2 envelope, flags 1",
        got=envelope.to_int().to_string(),
      )
    }
    if r.remaining() < 8 {
      raise sb_invalid("complete value")
    }
    for i in 0..<8 {
      if r.buf[r.pos + i] != c.fingerprint[i] {
        raise sb_invalid("matching layout fingerprint")
      }
    }
    r.pos += 8
  } else if envelope != b'\x20' {
    raise sb_invalid(
      "version 2 envelope, flags 0",
      got=envelope.to_int().to_string(),
    )
  }
  match decode_checked(c.root, r) {
    Some(v) => v
    None => raise r.missing()
  }
}

///|
fn decode_one_shot(
  c : CompiledLayout,
  bytes : BytesView,
  positional : Bool,
  strict : Bool,
) -> Json raise EncodingError {
  let r : BReader = {
    buf: bytes,
    pos: 0,
    end: bytes.length(),
    nesting: 0,
    positional,
    reject_unknown: strict,
    intern: None,
    dict: None,
    path: [],
  }
  let n = r.uvarint()
  if n == 0 {
    raise sb_invalid("nonzero frame length")
  }
  let saved = r.enter(n)
  let value = decode_frame_body(c, r)
  r.exit(saved)
  if r.pos != bytes.length() {
    raise sb_invalid("no leftover bytes")
  }
  value
}
