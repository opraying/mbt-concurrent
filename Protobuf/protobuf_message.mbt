/// - **Overlay**: builder-values — `ProtobufMessage` dynamic message values and the descriptor-driven binary codec: decode, encode, unknown fields, extensions and MessageSet (Effect `protobuf/ProtobufMessage`).

// Decoding builds a `ProtobufMessage` and merges later occurrences of a field
// into the existing value, as protobuf does. Defaults are installed only when
// a message is created. A final walk checks required fields, and only runs
// when a created message has any. Descriptor preparation (`Layout`) selects
// field operations and wire tags once per message type.

///|
/// A value of a field of a `ProtobufMessage`.
///
/// - `Int` holds `int32`, `sint32` and `sfixed32`; `UInt` holds `uint32` and
///   `fixed32`; `Int64` holds `int64`, `sint64` and `sfixed64`; `UInt64`
///   holds `uint64` and `fixed64`. 64-bit integers are exact on every target.
/// - `Enum` holds the number of an enum value.
/// - `List` holds a repeated field and `Map` a map field, keyed by strings:
///   integers in decimal, booleans as `"true"` and `"false"`.
/// - `Oneof` holds the set case of a oneof: the `name` of its field and value,
///   under the name of the oneof.
///
/// Encoding is lenient where it is lossless: an integer field accepts any of
/// the integer variants (and a 64-bit one a decimal `String`) within its range,
/// a `float` accepts a `Double` within its range, and an enum an `Int`.
#derive(Eq, Debug)
pub(all) enum ProtobufValue {
  Bool(Bool)
  Int(Int32)
  UInt(UInt32)
  Int64(Int64)
  UInt64(UInt64)
  Float(Float)
  Double(Double)
  String(String)
  Bytes(Bytes)
  Enum(Int32)
  Message(ProtobufMessage)
  List(Array[ProtobufValue])
  Map(Map[String, ProtobufValue])
  Oneof(String, ProtobufValue)
}

///|
/// A message value: its fields by the `name` of each field (for a oneof, the
/// name of the oneof), and the encoded bytes of the fields its descriptor does
/// not declare.
///
/// - A field with implicit presence, such as a proto3 field without
///   `optional`, always holds a value after decoding: its zero value when it
///   is absent. A field with explicit presence is left out when absent.
/// - A repeated field holds a `List` and a map field a `Map`, empty when
///   absent.
/// - Unknown fields, extensions among them, and the numbers that a closed enum
///   does not have, are kept as their encoded bytes in `unknown_fields` and
///   written back after the known fields.
pub struct ProtobufMessage {
  priv fields : Map[String, ProtobufValue]
  priv mut unknown : Bytes?
}

///|
pub impl Eq for ProtobufMessage with fn equal(self, other) {
  self.fields == other.fields && self.unknown == other.unknown
}

///|
pub impl @debug.Debug for ProtobufMessage with fn to_repr(self) {
  @debug.Repr(Show::to_string(self))
}

///|
pub impl Show for ProtobufMessage with fn output(self, logger) {
  logger.write_string("{")
  let mut first = true
  for k, v in self.fields {
    if !first {
      logger.write_string(", ")
    }
    first = false
    logger.write_string(k)
    logger.write_string(": ")
    Show::output(v, logger)
  }
  if self.unknown is Some(u) {
    if !first {
      logger.write_string(", ")
    }
    logger.write_string("<unknown fields: \{u.length()} bytes>")
  }
  logger.write_string("}")
}

///|
pub impl Show for ProtobufValue with fn output(self, logger) {
  match self {
    Bool(b) => logger.write_string(if b { "true" } else { "false" })
    Int(n) => logger.write_string("Int(\{n})")
    UInt(n) => logger.write_string("UInt(\{n})")
    Int64(n) => logger.write_string("Int64(\{n})")
    UInt64(n) => logger.write_string("UInt64(\{n})")
    Float(n) => logger.write_string("Float(\{n})")
    Double(n) => logger.write_string("Double(\{n})")
    String(s) => logger.write_string(json_quote(s))
    Bytes(b) => {
      logger.write_string("Bytes(")
      for x in b {
        logger.write_string(hex_byte(x))
      }
      logger.write_string(")")
    }
    Enum(n) => logger.write_string("Enum(\{n})")
    Message(m) => Show::output(m, logger)
    List(items) => {
      logger.write_string("[")
      for i, v in items {
        if i > 0 {
          logger.write_string(", ")
        }
        Show::output(v, logger)
      }
      logger.write_string("]")
    }
    Map(m) => {
      logger.write_string("Map{")
      let mut first = true
      for k, v in m {
        if !first {
          logger.write_string(", ")
        }
        first = false
        logger.write_string(json_quote(k))
        logger.write_string(": ")
        Show::output(v, logger)
      }
      logger.write_string("}")
    }
    Oneof(case_, v) => {
      logger.write_string("Oneof(\{case_}, ")
      Show::output(v, logger)
      logger.write_string(")")
    }
  }
}

///|
fn hex_byte(b : Byte) -> String {
  let digits = "0123456789abcdef"
  let n = b.to_int()
  [digits[n >> 4], digits[n & 15]].map(c => c.unsafe_to_char())
  |> String::from_array
}

///|
fn json_quote(s : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  for c in s {
    match c {
      '"' => sb.write_string("\\\"")
      '\\' => sb.write_string("\\\\")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      '\u{08}' => sb.write_string("\\b")
      '\u{0C}' => sb.write_string("\\f")
      _ =>
        if c.to_int() < 0x20 {
          let n = c.to_int()
          sb.write_string("\\u00")
          sb.write_string(hex_byte(n.to_byte()))
        } else {
          sb.write_char(c)
        }
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
/// Creates an empty message.
pub fn ProtobufMessage::new() -> ProtobufMessage {
  { fields: Map::Map([]), unknown: None, }
}

///|
/// Creates a message from its fields, and optionally its unknown fields.
pub fn ProtobufMessage::of(
  fields : ArrayView[(String, ProtobufValue)],
  unknown_fields? : Bytes,
) -> ProtobufMessage {
  let m = Map::Map([])
  for entry in fields {
    m.set(entry.0, entry.1)
  }
  { fields: m, unknown: unknown_fields, }
}

///|
/// The value of the field `name` (for a oneof, the name of the oneof).
pub fn ProtobufMessage::get(
  self : ProtobufMessage,
  name : String,
) -> ProtobufValue? {
  self.fields.get(name)
}

///|
/// Sets the value of the field `name` (for a oneof, the name of the oneof).
pub fn ProtobufMessage::set(
  self : ProtobufMessage,
  name : String,
  value : ProtobufValue,
) -> Unit {
  self.fields.set(name, value)
}

///|
/// Removes the field `name`, which leaves a field with explicit presence
/// absent.
pub fn ProtobufMessage::remove(self : ProtobufMessage, name : String) -> Unit {
  self.fields.remove(name)
}

///|
/// Whether the message holds a value for the field `name`.
pub fn ProtobufMessage::contains(self : ProtobufMessage, name : String) -> Bool {
  self.fields.contains(name)
}

///|
/// The number of fields the message holds a value for.
pub fn ProtobufMessage::size(self : ProtobufMessage) -> Int32 {
  self.fields.length()
}

///|
/// The fields of the message and their values, in insertion order.
pub fn ProtobufMessage::iter(
  self : ProtobufMessage,
) -> Iter2[String, ProtobufValue] {
  self.fields.iter2()
}

///|
/// The encoded bytes of the fields the message's descriptor does not declare,
/// extensions among them, and of numbers that a closed enum does not have.
pub fn ProtobufMessage::unknown_fields(self : ProtobufMessage) -> Bytes? {
  self.unknown
}

///|
/// Replaces the unknown fields of the message. They must be encoded fields;
/// `encode` writes them as they are.
pub fn ProtobufMessage::set_unknown_fields(
  self : ProtobufMessage,
  bytes : Bytes?,
) -> Unit {
  self.unknown = bytes
}

///|
/// A shallow copy of the message: its own field table, sharing the values.
pub fn ProtobufMessage::copy(self : ProtobufMessage) -> ProtobufMessage {
  { fields: self.fields.copy(), unknown: self.unknown, }
}

// -----------------------------------------------------------------------------
// errors
// -----------------------------------------------------------------------------

///|
/// A step of the path to the value that failed: a field (or oneof, or map
/// key) by name, or a list element by index.
#derive(Eq, Debug)
pub(all) enum ProtobufPathSegment {
  Key(String)
  Index(Int32)
}

///|
/// The error for a value that does not encode, or bytes that do not decode.
/// `path` leads to the field that failed: the names of message fields, the
/// indexes of list elements and the keys of map entries. `message` starts with
/// the path, when there is one, as `a.b[0]: Expected ...`.
#derive(Eq, Debug)
pub(all) suberror ProtobufMessageError {
  ProtobufMessageError(message~ : String, path~ : Array[ProtobufPathSegment])
}

///|
pub impl Show for ProtobufMessageError with fn output(self, logger) {
  let ProtobufMessageError(message~, ..) = self
  logger.write_string("ProtobufMessageError: ")
  logger.write_string(message)
}

///|
/// An internal failure. Its path is innermost first, so that each enclosing
/// field appends its key; `to_error` reverses it.
priv suberror Failure {
  Failure(String, Array[ProtobufPathSegment])
}

///|
fn[T] fail(reason : String) -> T raise Failure {
  raise Failure(reason, [])
}

///|
/// Appends `key` to the path of a failure, and turns a reader error into one.
fn rethrow(e : Error, key : ProtobufPathSegment) -> Error {
  match e {
    Failure(reason, path) => {
      path.push(key)
      Failure(reason, path)
    }
    ProtobufReaderError(message~, ..) => Failure(message, [key])
    other => other
  }
}

///|
fn is_identifier(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for i, c in s.to_array() {
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      c == '_' ||
      c == '$' ||
      (i > 0 && c >= '0' && c <= '9')
    if !ok {
      return false
    }
  }
  true
}

///|
fn format_path(path : Array[ProtobufPathSegment]) -> String {
  let sb = StringBuilder()
  let mut empty = true
  for segment in path {
    match segment {
      Index(i) => sb.write_string("[\{i}]")
      Key(k) if is_identifier(k) => {
        if !empty {
          sb.write_char('.')
        }
        sb.write_string(k)
      }
      Key(k) => {
        sb.write_char('[')
        sb.write_string(json_quote(k))
        sb.write_char(']')
      }
    }
    empty = false
  }
  sb.to_string()
}

///|
fn to_error(e : Error) -> ProtobufMessageError {
  match e {
    Failure(reason, inner_first) => {
      let path = inner_first.rev()
      let message = if path.is_empty() {
        reason
      } else {
        "\{format_path(path)}: \{reason}"
      }
      ProtobufMessageError(message~, path~)
    }
    ProtobufReaderError(message~, ..) => ProtobufMessageError(message~, path=[])
    ProtobufMessageError(_) as err => err
    other => ProtobufMessageError(message=other.to_string(), path=[])
  }
}

///|
fn show(value : ProtobufValue) -> String {
  match value {
    Bool(b) => b.to_string()
    Int(n) => n.to_string()
    UInt(n) => n.to_string()
    Int64(n) => n.to_string()
    UInt64(n) => n.to_string()
    Float(n) => n.to_string()
    Double(n) => n.to_string()
    Enum(n) => n.to_string()
    String(s) => json_quote(s)
    Bytes(_) => "a Bytes"
    Message(_) => "a message"
    List(_) => "a list"
    Map(_) => "a map"
    Oneof(_, _) => "a oneof case"
  }
}

///|
fn[T] expected(what : String, value : ProtobufValue) -> T raise Failure {
  fail("Expected \{what}, got \{show(value)}")
}

///|
/// "a uint64", "an int64".
fn article(scalar : ScalarType) -> String {
  let name = scalar.name()
  if name.has_prefix("int") {
    "an \{name}"
  } else {
    "a \{name}"
  }
}

///|
const DEFAULT_MAX_DEPTH : Int32 = 100

///|
fn check_depth(depth : Int32, limit : Int32) -> Unit raise Failure {
  if depth > limit {
    fail("Expected messages nested at most \{limit} deep")
  }
}

// -----------------------------------------------------------------------------
// layout
// -----------------------------------------------------------------------------

///|
/// A field prepared for the codec.
priv struct Plan {
  field : FieldDescriptor
  // The message key: the name of its oneof, or its own name.
  key : String
  // The wire type its values are written with.
  wire : Int32
  // Its tag for that wire type.
  tag : UInt32
  // A repeated field whose elements can be packed.
  packable : Bool
}

///|
priv struct Layout {
  by_number : FixedArray[Plan?]
  by_number_sparse : Map[Int32, Plan]
  ordered : Array[Plan]
  oneofs : Array[(OneofDescriptor, Array[String])]
  defaults : Array[FieldDescriptor]
  finish : Array[Plan]
  required : Bool
}

///|
fn Layout::lookup(self : Layout, number : Int32) -> Plan? {
  if number < self.by_number.length() {
    self.by_number[number]
  } else {
    self.by_number_sparse.get(number)
  }
}

///|
fn wire_of_scalar(scalar : ScalarType) -> Int32 {
  match scalar {
    Double | Fixed64 | SFixed64 => 1
    Float | Fixed32 | SFixed32 => 5
    String | Bytes => 2
    _ => 0
  }
}

///|
fn wire_of(t : ValueType) -> Int32 {
  match t {
    Enum(_) => 0
    Message(_, delimited~) => if delimited { 3 } else { 2 }
    Scalar(s) => wire_of_scalar(s.scalar)
  }
}

///|
fn layout_of(descriptor : MessageDescriptor) -> Layout {
  if descriptor.layout is Some(layout) {
    return layout
  }
  let mut max = 0
  for f in descriptor.fields {
    if f.number > max {
      max = f.number
    }
  }
  let dense = if max <= 1024 { max + 1 } else { 0 }
  let by_number : FixedArray[Plan?] = FixedArray::make(dense, None)
  let by_number_sparse : Map[Int32, Plan] = Map::Map([])
  let plans = []
  let defaults = []
  let finish = []
  let mut required = false
  for field in descriptor.fields {
    let wire = match field.kind {
      Map(..) => 2
      _ => wire_of(field.value_type)
    }
    let plan : Plan = {
      field,
      key: match field.oneof {
        Some(o) => o.name
        None => field.name
      },
      wire,
      tag: (field.number.reinterpret_as_uint() << 3) |
      wire.reinterpret_as_uint(),
      packable: field.kind is List(..) && packable(field.value_type),
    }
    plans.push(plan)
    if dense > 0 {
      by_number[field.number] = Some(plan)
    } else {
      by_number_sparse.set(field.number, plan)
    }
    let implicit_scalar = field.kind is Singular(Implicit) &&
      !(field.value_type is Message(_, ..))
    if field.oneof is None && (!(field.kind is Singular(_)) || implicit_scalar) {
      defaults.push(field)
    }
    let is_required = field.kind is Singular(Required)
    if is_required {
      required = true
    }
    if field.value_type is Message(_, ..) || is_required {
      finish.push(plan)
    }
  }
  let ordered = plans.copy()
  ordered.sort_by((a, b) => a.field.number.compare(b.field.number))
  let oneofs = descriptor.oneofs.map(o => (o, o.fields.map(f => f.name)))
  let layout = {
    by_number,
    by_number_sparse,
    ordered,
    oneofs,
    defaults,
    finish,
    required,
  }
  descriptor.layout = Some(layout)
  layout
}

///|
fn scalar_zero(scalar : ScalarType) -> ProtobufValue {
  match scalar {
    Bool => Bool(false)
    String => String("")
    Bytes => Bytes(b"")
    Double => Double(0.0)
    Float => Float(0.0)
    Int32 | SInt32 | SFixed32 => Int(0)
    UInt32 | Fixed32 => UInt(0)
    Int64 | SInt64 | SFixed64 => Int64(0L)
    UInt64 | Fixed64 => UInt64(0UL)
  }
}

///|
fn enum_default(e : EnumDescriptor) -> Int32 {
  if e.open {
    0
  } else {
    e.values[0].number
  }
}

///|
fn value_default(t : ValueType) -> ProtobufValue {
  match t {
    Message(_, ..) => Message(ProtobufMessage::new())
    Enum(e) => Enum(enum_default(e))
    Scalar(s) => scalar_zero(s.scalar)
  }
}

///|
fn field_default(field : FieldDescriptor) -> ProtobufValue {
  match field.kind {
    List(..) => List([])
    Map(..) => Map(Map::Map([]))
    Singular(_) => value_default(field.value_type)
  }
}

///|
fn accepts_enum(e : EnumDescriptor, n : Int32) -> Bool {
  if e.open {
    return true
  }
  let numbers = match e.numbers {
    Some(numbers) => numbers
    None => {
      let numbers = Map::Map([])
      for v in e.values {
        numbers.set(v.number, true)
      }
      e.numbers = Some(numbers)
      numbers
    }
  }
  numbers.contains(n)
}

///|
/// Concatenates byte chunks after `before`.
fn concat_chunks(before : Bytes?, chunks : Array[BytesView]) -> Bytes {
  let w = ProtobufWriter::make()
  if before is Some(b) {
    w.raw(b)
  }
  for c in chunks {
    w.raw(c)
  }
  w.finish()
}

// -----------------------------------------------------------------------------
// decoding
// -----------------------------------------------------------------------------

///|
priv struct DecodeContext {
  max_depth : Int32
  keep_unknown : Bool
  mut needs_finish : Bool
}

///|
fn create_message(ctx : DecodeContext, layout : Layout) -> ProtobufMessage {
  let target = ProtobufMessage::new()
  for field in layout.defaults {
    target.fields.set(field.name, field_default(field))
  }
  if layout.required {
    ctx.needs_finish = true
  }
  target
}

///|
fn read_scalar(r : ProtobufReader, s : ScalarValueType) -> ProtobufValue raise {
  match s.scalar {
    Double => Double(r.double())
    Float => Float(r.float())
    Int64 => Int64(r.int64())
    UInt64 => UInt64(r.uint64())
    Int32 => Int(r.int32())
    Fixed64 => UInt64(r.fixed64())
    Fixed32 => UInt(r.fixed32())
    Bool => Bool(r.bool())
    String => String(r.string(validate_utf8=s.validate_utf8))
    Bytes => Bytes(r.bytes())
    UInt32 => UInt(r.uint32())
    SFixed32 => Int(r.sfixed32())
    SFixed64 => Int64(r.sfixed64())
    SInt32 => Int(r.sint32())
    SInt64 => Int64(r.sint64())
  }
}

///|
fn read_fields(
  ctx : DecodeContext,
  r : ProtobufReader,
  descriptor : MessageDescriptor,
  before : ProtobufMessage?,
  depth : Int32,
  group : Int32,
) -> ProtobufMessage raise {
  check_depth(depth, ctx.max_depth)
  let layout = layout_of(descriptor)
  let target = match before {
    Some(m) => m
    None => create_message(ctx, layout)
  }
  let unknown : Array[BytesView] = []
  while group != 0 || !r.is_done() {
    let start = r.position()
    let tag = r.tag()
    let number = (tag >> 3).reinterpret_as_int()
    let actual = (tag & 7U).reinterpret_as_int()
    if actual == 4 {
      if number == group {
        break
      }
      fail(
        "Expected a start group tag before the end group tag of field \{number}",
      )
    }
    match layout.lookup(number) {
      Some(plan) if actual == plan.wire || (actual == 2 && plan.packable) =>
        read_field(
          ctx,
          r,
          plan,
          target,
          depth,
          start,
          actual != plan.wire,
          unknown,
        ) catch {
          e => raise rethrow(e, Key(plan.key))
        }
      _ => {
        r.skip(tag, max_depth=ctx.max_depth - depth)
        if ctx.keep_unknown {
          unknown.push(r.span(start))
        }
      }
    }
  }
  if !unknown.is_empty() {
    target.unknown = Some(concat_chunks(target.unknown, unknown))
  }
  target
}

///|
fn read_field(
  ctx : DecodeContext,
  r : ProtobufReader,
  plan : Plan,
  target : ProtobufMessage,
  depth : Int32,
  start : Int32,
  packed : Bool,
  unknown : Array[BytesView],
) -> Unit raise {
  let field = plan.field
  match field.kind {
    Singular(_) => {
      let before = if field.value_type is Message(_, ..) {
        match (target.fields.get(plan.key), field.oneof) {
          (Some(Message(m)), None) => Some(m)
          (Some(Oneof(case_, Message(m))), Some(_)) if case_ == field.name =>
            Some(m)
          _ => None
        }
      } else {
        None
      }
      let value = read_value(
        ctx,
        r,
        field.value_type,
        field.number,
        before,
        depth,
      )
      // Classify the occurrence before changing the active oneof case.
      if field.value_type is Enum(e) && value is Enum(n) && !accepts_enum(e, n) {
        if ctx.keep_unknown {
          unknown.push(r.span(start))
        }
        return
      }
      target.fields.set(
        plan.key,
        match field.oneof {
          None => value
          Some(_) => Oneof(field.name, value)
        },
      )
    }
    List(..) => {
      let list = match target.fields.get(field.name) {
        Some(List(list)) => list
        _ => {
          let list = []
          target.fields.set(field.name, List(list))
          list
        }
      }
      if packed {
        read_packed(ctx, r, field, list, unknown)
      } else {
        let value = read_value(
          ctx,
          r,
          field.value_type,
          field.number,
          None,
          depth,
        ) catch {
          e => raise rethrow(e, Index(list.length()))
        }
        if field.value_type is Enum(e) &&
          value is Enum(n) &&
          !accepts_enum(e, n) {
          if ctx.keep_unknown {
            unknown.push(r.span(start))
          }
        } else {
          list.push(value)
        }
      }
    }
    Map(key~) => read_map(ctx, r, field, key, target, depth, start, unknown)
  }
}

///|
fn read_value(
  ctx : DecodeContext,
  r : ProtobufReader,
  t : ValueType,
  number : Int32,
  before : ProtobufMessage?,
  depth : Int32,
) -> ProtobufValue raise {
  match t {
    Scalar(s) => read_scalar(r, s)
    Enum(_) => Enum(r.int32())
    Message(m, delimited~) =>
      if delimited {
        Message(read_fields(ctx, r, m, before, depth + 1, number))
      } else {
        Message(read_fields(ctx, r.delimited(), m, before, depth + 1, 0))
      }
  }
}

///|
fn read_packed(
  ctx : DecodeContext,
  r : ProtobufReader,
  field : FieldDescriptor,
  list : Array[ProtobufValue],
  unknown : Array[BytesView],
) -> Unit raise {
  match field.value_type {
    Enum(e) => {
      let child = r.delimited()
      let rejected = ProtobufWriter::make()
      while !child.is_done() {
        let n = child.int32() catch {
          err => raise rethrow(err, Index(list.length()))
        }
        if accepts_enum(e, n) {
          list.push(Enum(n))
        } else if ctx.keep_unknown {
          rejected.tag(field.number, Varint)
          rejected.int32(n)
        }
      }
      if rejected.length() > 0 {
        unknown.push(rejected.finish())
      }
    }
    Scalar({ scalar: Double | Float as scalar, .. }) => {
      let size = if scalar is Double { 8 } else { 4 }
      let bytes = r.bytes_view()
      let len = bytes.length()
      if len % size != 0 {
        let complete = len - len % size
        raise Failure(
          "Expected a complete value at offset \{r.offset() - len + complete}",
          [Index(list.length() + complete / size)],
        )
      }
      let child = ProtobufReader::make(bytes)
      if size == 8 {
        while !child.is_done() {
          list.push(Double(child.double()))
        }
      } else {
        while !child.is_done() {
          list.push(Float(child.float()))
        }
      }
    }
    Scalar(s) => {
      let child = r.delimited()
      while !child.is_done() {
        list.push(
          read_scalar(child, s) catch {
            err => raise rethrow(err, Index(list.length()))
          },
        )
      }
    }
    Message(_, ..) => ()
  }
}

///|
fn map_key_default(key : ScalarValueType) -> String {
  match key.scalar {
    String => ""
    Bool => "false"
    _ => "0"
  }
}

///|
fn map_key_string(value : ProtobufValue) -> String {
  match value {
    String(s) => s
    Bool(b) => if b { "true" } else { "false" }
    Int(n) => n.to_string()
    UInt(n) => n.to_string()
    Int64(n) => n.to_string()
    UInt64(n) => n.to_string()
    _ => show(value)
  }
}

///|
fn read_map(
  ctx : DecodeContext,
  r : ProtobufReader,
  field : FieldDescriptor,
  key_type : ScalarValueType,
  target : ProtobufMessage,
  depth : Int32,
  start : Int32,
  unknown : Array[BytesView],
) -> Unit raise {
  let child = r.delimited()
  let mut key = map_key_default(key_type)
  let mut value : ProtobufValue? = None
  let key_wire = wire_of_scalar(key_type.scalar).reinterpret_as_uint()
  let value_wire = wire_of(field.value_type).reinterpret_as_uint()
  // Stage the entire entry before replacing any existing value at its key.
  while !child.is_done() {
    let tag = child.tag()
    if tag >> 3 == 1U && (tag & 7U) == key_wire {
      key = map_key_string(read_scalar(child, key_type))
    } else if tag >> 3 == 2U && (tag & 7U) == value_wire {
      let before = match value {
        Some(Message(m)) => Some(m)
        _ => None
      }
      value = Some(
        read_value(ctx, child, field.value_type, 2, before, depth) catch {
          e => raise rethrow(e, Key(key))
        },
      )
    } else {
      child.skip(tag, max_depth=ctx.max_depth - depth)
    }
  }
  if field.value_type is Enum(e) &&
    value is Some(Enum(n)) &&
    !accepts_enum(e, n) {
    if ctx.keep_unknown {
      unknown.push(r.span(start))
    }
    return
  }
  let value = match value {
    Some(v) => v
    None =>
      match field.value_type {
        Message(m, ..) => {
          check_depth(depth + 1, ctx.max_depth) catch {
            e => raise rethrow(e, Key(key))
          }
          Message(create_message(ctx, layout_of(m)))
        }
        t => value_default(t)
      }
  }
  match target.fields.get(field.name) {
    Some(Map(record)) => record.set(key, value)
    _ => target.fields.set(field.name, Map(Map::Map([(key, value)])))
  }
}

///|
/// Checks required fields of surviving values. Explicit absence stays absent,
/// and required fields never receive a default that could conceal their
/// absence on the wire.
fn finish_message(
  descriptor : MessageDescriptor,
  target : ProtobufMessage,
) -> Unit raise {
  let layout = layout_of(descriptor)
  for plan in layout.finish {
    let field = plan.field
    let stored = target.fields.get(plan.key)
    let value = match (field.oneof, stored) {
      (Some(_), Some(Oneof(case_, v))) =>
        if case_ == field.name {
          Some(v)
        } else {
          continue
        }
      (Some(_), _) => continue
      (None, v) => v
    }
    finish_field(descriptor, field, value) catch {
      e => raise rethrow(e, Key(plan.key))
    }
  }
}

///|
fn finish_field(
  descriptor : MessageDescriptor,
  field : FieldDescriptor,
  value : ProtobufValue?,
) -> Unit raise {
  guard value is Some(value) else {
    if field.kind is Singular(Required) {
      fail("Expected required field \{field.name} of \{descriptor.type_name}")
    }
    return
  }
  guard field.value_type is Message(m, ..) else { return }
  match value {
    Message(inner) => finish_message(m, inner)
    List(items) =>
      for i, item in items {
        if item is Message(inner) {
          finish_message(m, inner) catch {
            e => raise rethrow(e, Index(i))
          }
        }
      }
    Map(entries) =>
      for k, item in entries {
        if item is Message(inner) {
          finish_message(m, inner) catch {
            e => raise rethrow(e, Key(k))
          }
        }
      }
    _ => ()
  }
}

///|
fn decode_message(
  descriptor : MessageDescriptor,
  bytes : BytesView,
  keep_unknown : Bool,
  max_depth : Int32,
) -> ProtobufMessage raise {
  let ctx = { max_depth, keep_unknown, needs_finish: false, }
  let target = read_fields(
    ctx,
    ProtobufReader::make(bytes),
    descriptor,
    None,
    0,
    0,
  )
  if ctx.needs_finish {
    finish_message(descriptor, target)
  }
  target
}

///|
fn check_max_depth(max_depth : Int32) -> Unit raise ProtobufMessageError {
  if max_depth < 0 {
    raise ProtobufMessageError(
      message="Expected max_depth to be a non-negative integer",
      path=[],
    )
  }
}

///|
/// Decodes the binary encoding of a message of `descriptor`.
///
/// Repeated occurrences of a singular message field merge, as do repeated
/// occurrences of the active message case of a oneof; changing cases discards
/// the previous value. Repeated map keys replace earlier values. Required
/// fields are checked after this, including in empty message values made for
/// map entries that omit their value. Malformed bytes fail even when a later
/// occurrence would replace their value. A field with an incompatible wire type
/// is kept as unknown.
///
/// - `read_unknown_fields`: whether to keep the fields the descriptor does not
///   declare, `true` by default.
/// - `max_depth`: the limit of nested message values and unknown groups, 100 by
///   default. The root message has depth zero. A map does not add depth; its
///   message values do. Unknown length-delimited bytes remain opaque.
pub fn ProtobufMessage::decode(
  descriptor : MessageDescriptor,
  bytes : BytesView,
  read_unknown_fields~ : Bool = true,
  max_depth~ : Int32 = DEFAULT_MAX_DEPTH,
) -> ProtobufMessage raise ProtobufMessageError {
  check_max_depth(max_depth)
  decode_message(descriptor, bytes, read_unknown_fields, max_depth) catch {
    e => raise to_error(e)
  }
}

// -----------------------------------------------------------------------------
// encoding
// -----------------------------------------------------------------------------

///|
priv struct EncodeContext {
  max_depth : Int32
  write_unknown : Bool
}

///|
/// An integer value, of any variant, signed when it fits an `Int64`.
priv enum Integer {
  Signed(Int64)
  Unsigned(UInt64)
  NotInteger
  // A decimal string out of the 64-bit range.
  Overflow
}

///|
fn integer_of(value : ProtobufValue, strings : Bool) -> Integer {
  match value {
    Int(n) => Signed(n.to_int64())
    UInt(n) => Signed(n.to_int64())
    Int64(n) => Signed(n)
    UInt64(n) =>
      if n > 0x7FFFFFFFFFFFFFFFUL {
        Unsigned(n)
      } else {
        Signed(n.reinterpret_as_int64())
      }
    String(s) if strings => parse_decimal(s)
    _ => NotInteger
  }
}

///|
/// A decimal integer, `-?[0-9]+`.
fn parse_decimal(s : String) -> Integer {
  let len = s.length()
  let negative = len > 0 && s.unsafe_get(0) == '-'
  let start = if negative { 1 } else { 0 }
  if start >= len {
    return NotInteger
  }
  let mut n = 0UL
  let mut overflow = false
  for i in start..<len {
    let c = s.unsafe_get(i).to_int()
    if c < 0x30 || c > 0x39 {
      return NotInteger
    }
    let d = (c - 0x30).to_uint64()
    if n > (0xFFFFFFFFFFFFFFFFUL - d) / 10UL {
      overflow = true
    } else {
      n = n * 10UL + d
    }
  }
  if overflow {
    Overflow
  } else if negative {
    if n > 0x8000000000000000UL {
      Overflow
    } else {
      Signed((0UL - n).reinterpret_as_int64())
    }
  } else if n > 0x7FFFFFFFFFFFFFFFUL {
    Unsigned(n)
  } else {
    Signed(n.reinterpret_as_int64())
  }
}

///|
fn to_int32(scalar : ScalarType, value : ProtobufValue) -> Int32 raise Failure {
  match integer_of(value, false) {
    Signed(n) if n >= -2147483648L && n <= 2147483647L => n.to_int()
    _ => expected("an integer for \{article(scalar)}", value)
  }
}

///|
fn to_uint32(
  scalar : ScalarType,
  value : ProtobufValue,
) -> UInt32 raise Failure {
  match integer_of(value, false) {
    Signed(n) if n >= 0L && n <= 4294967295L => n.to_uint()
    _ => expected("a non-negative integer for \{article(scalar)}", value)
  }
}

///|
fn to_int64(scalar : ScalarType, value : ProtobufValue) -> Int64 raise Failure {
  match integer_of(value, true) {
    Signed(n) => n
    Unsigned(_) | Overflow => expected("\{article(scalar)} in range", value)
    NotInteger =>
      expected("an integer or decimal string for \{article(scalar)}", value)
  }
}

///|
fn to_uint64(
  scalar : ScalarType,
  value : ProtobufValue,
) -> UInt64 raise Failure {
  match integer_of(value, true) {
    Signed(n) if n >= 0L => n.reinterpret_as_uint64()
    Unsigned(n) => n
    Signed(_) | Overflow => expected("\{article(scalar)} in range", value)
    NotInteger =>
      expected("an integer or decimal string for \{article(scalar)}", value)
  }
}

///|
const FLOAT32_MAX : Double = 3.4028234663852886e38

///|
fn to_float(value : ProtobufValue) -> Float raise Failure {
  match value {
    Float(f) => f
    Double(d) if d.is_nan() || d.is_inf() || d.abs() <= FLOAT32_MAX =>
      Float::from_double(d)
    _ => expected("a number in the range of a float", value)
  }
}

///|
fn write_scalar(
  w : ProtobufWriter,
  scalar : ScalarType,
  value : ProtobufValue,
) -> Unit raise Failure {
  match scalar {
    String =>
      match value {
        String(s) => w.string(s)
        _ => expected("a string", value)
      }
    Bytes =>
      match value {
        Bytes(b) => w.bytes(b)
        _ => expected("a Bytes", value)
      }
    Double =>
      match value {
        Double(d) => w.double(d)
        Float(f) => w.double(f.to_double())
        _ => expected("a number for a double", value)
      }
    Float => w.float(to_float(value))
    Int32 => w.int32(to_int32(scalar, value))
    SInt32 => w.sint32(to_int32(scalar, value))
    SFixed32 => w.sfixed32(to_int32(scalar, value))
    UInt32 => w.uint32(to_uint32(scalar, value))
    Fixed32 => w.fixed32(to_uint32(scalar, value))
    Bool =>
      match value {
        Bool(b) => w.bool(b)
        _ => expected("a boolean", value)
      }
    Int64 => w.int64(to_int64(scalar, value))
    SInt64 => w.sint64(to_int64(scalar, value))
    SFixed64 => w.sfixed64(to_int64(scalar, value))
    UInt64 => w.uint64(to_uint64(scalar, value))
    Fixed64 => w.fixed64(to_uint64(scalar, value))
  }
}

///|
fn enum_number(
  e : EnumDescriptor,
  value : ProtobufValue,
) -> Int32 raise Failure {
  let n = match value {
    Enum(n) => n
    _ => to_int32(Int32, value)
  }
  if !accepts_enum(e, n) {
    expected("a value of \{e.type_name}", value)
  }
  n
}

///|
fn is_zero(t : ValueType, value : ProtobufValue) -> Bool {
  match t {
    Message(_, ..) => false
    Enum(e) =>
      match value {
        Enum(n) | Int(n) => n == enum_default(e)
        _ => false
      }
    Scalar(s) =>
      match (s.scalar, value) {
        (Double | Float, Double(d)) => d == 0.0 && 1.0 / d > 0.0
        (Double | Float, Float(f)) => f == 0.0 && 1.0 / f.to_double() > 0.0
        (Bool, Bool(b)) => !b
        (String, String(str)) => str.is_empty()
        (Bytes, Bytes(b)) => b.is_empty()
        (Double | Float | Bool | String | Bytes, _) => false
        (Int64 | UInt64 | SInt64 | Fixed64 | SFixed64, String(str)) =>
          str == "0"
        (_, v) => integer_of(v, false) is Signed(0L)
      }
  }
}

///|
fn write_fields(
  ctx : EncodeContext,
  w : ProtobufWriter,
  descriptor : MessageDescriptor,
  message : ProtobufMessage,
  depth : Int32,
) -> Unit raise {
  check_depth(depth, ctx.max_depth)
  let layout = layout_of(descriptor)
  for entry in layout.oneofs {
    let (oneof, cases) = entry
    match message.fields.get(oneof.name) {
      None => ()
      Some(Oneof(case_, _)) if cases.contains(case_) => ()
      Some(Oneof(case_, _)) =>
        raise Failure(
          "Expected a case of oneof \{oneof.name}, got \{json_quote(case_)}",
          [Key(oneof.name)],
        )
      Some(v) =>
        raise Failure(
          "Expected a case of oneof \{oneof.name}, got \{show(v)}",
          [Key(oneof.name)],
        )
    }
  }
  for plan in layout.ordered {
    write_field(ctx, w, plan, message, depth) catch {
      e => raise rethrow(e, Key(plan.key))
    }
  }
  if ctx.write_unknown && message.unknown is Some(unknown) {
    w.raw(unknown)
  }
}

///|
fn write_field(
  ctx : EncodeContext,
  w : ProtobufWriter,
  plan : Plan,
  target : ProtobufMessage,
  depth : Int32,
) -> Unit raise {
  let field = plan.field
  let stored = target.fields.get(plan.key)
  let value = match (field.oneof, stored) {
    (Some(_), Some(Oneof(case_, v))) if case_ == field.name => v
    (Some(_), _) => return
    (None, Some(v)) => v
    (None, None) => {
      if field.kind is Singular(Required) {
        fail("Expected a value for required field \{field.name}")
      }
      return
    }
  }
  match field.kind {
    Singular(presence) =>
      if presence != Implicit || !is_zero(field.value_type, value) {
        write_value(
          ctx,
          w,
          field.value_type,
          plan.tag,
          field.number,
          value,
          depth,
        )
      }
    List(packed~) => {
      guard value is List(items) else { expected("a list", value) }
      if items.is_empty() {
        return
      }
      if packed && plan.packable {
        write_packed(w, field, items)
      } else {
        for i, item in items {
          write_value(
            ctx,
            w,
            field.value_type,
            plan.tag,
            field.number,
            item,
            depth,
          ) catch {
            e => raise rethrow(e, Index(i))
          }
        }
      }
    }
    Map(key~) => {
      guard value is Map(entries) else { expected("a map", value) }
      let value_tag = (2U << 3) |
        wire_of(field.value_type).reinterpret_as_uint()
      for k, item in entries {
        write_map_entry(ctx, w, field, key, value_tag, k, item, depth) catch {
          e => raise rethrow(e, Key(k))
        }
      }
    }
  }
}

///|
fn write_map_entry(
  ctx : EncodeContext,
  w : ProtobufWriter,
  field : FieldDescriptor,
  key_type : ScalarValueType,
  value_tag : UInt32,
  key : String,
  value : ProtobufValue,
  depth : Int32,
) -> Unit raise {
  w.uint32(plan_tag(field.number, 2))
  w.fork()
  write_map_key(w, key_type, key)
  write_value(ctx, w, field.value_type, value_tag, 2, value, depth)
  w.join()
}

///|
fn plan_tag(number : Int32, wire : Int32) -> UInt32 {
  (number.reinterpret_as_uint() << 3) | wire.reinterpret_as_uint()
}

///|
fn write_value(
  ctx : EncodeContext,
  w : ProtobufWriter,
  t : ValueType,
  tag : UInt32,
  number : Int32,
  value : ProtobufValue,
  depth : Int32,
) -> Unit raise {
  match t {
    Scalar(s) => {
      w.uint32(tag)
      write_scalar(w, s.scalar, value)
    }
    Enum(e) => {
      let n = enum_number(e, value)
      w.uint32(tag)
      w.int32(n)
    }
    Message(m, delimited~) => {
      guard value is Message(message) else {
        expected("a message for \{m.type_name}", value)
      }
      if delimited {
        w.uint32(tag)
        write_fields(ctx, w, m, message, depth + 1)
        w.uint32(plan_tag(number, 4))
      } else {
        w.uint32(tag)
        w.fork()
        write_fields(ctx, w, m, message, depth + 1)
        w.join()
      }
    }
  }
}

///|
fn write_packed(
  w : ProtobufWriter,
  field : FieldDescriptor,
  items : Array[ProtobufValue],
) -> Unit raise {
  w.uint32(plan_tag(field.number, 2))
  let wire = wire_of(field.value_type)
  let size = if wire == 1 { 8 } else if wire == 5 { 4 } else { 0 }
  if size == 0 {
    w.fork()
  } else {
    w.uint64(items.length().to_uint64() * size.to_uint64())
  }
  for i, item in items {
    match field.value_type {
      Enum(e) =>
        w.int32(
          enum_number(e, item) catch {
            err => raise rethrow(err, Index(i))
          },
        )
      Scalar(s) =>
        write_scalar(w, s.scalar, item) catch {
          err => raise rethrow(err, Index(i))
        }
      Message(_, ..) => ()
    }
  }
  if size == 0 {
    w.join()
  }
}

///|
fn write_map_key(
  w : ProtobufWriter,
  key_type : ScalarValueType,
  key : String,
) -> Unit raise Failure {
  let scalar = key_type.scalar
  w.uint32(plan_tag(1, wire_of_scalar(scalar)))
  match scalar {
    String => w.string(key)
    Bool =>
      match key {
        "true" => w.bool(true)
        "false" => w.bool(false)
        _ => expected("a boolean key", String(key))
      }
    _ => {
      let value = match parse_decimal(key) {
        Signed(n) => ProtobufValue::Int64(n)
        Unsigned(n) => ProtobufValue::UInt64(n)
        NotInteger =>
          expected("an integer key for \{article(scalar)}", String(key))
        Overflow => ProtobufValue::String(key)
      }
      write_scalar(w, scalar, value)
    }
  }
}

///|
/// Encodes a message of `descriptor`. Fields are written in field-number
/// order, and unknown fields last.
///
/// Checks field types, numeric ranges, closed enum values, oneof cases and
/// required fields while encoding, and raises `ProtobufMessageError` with the
/// path of an invalid value; no partial output is returned.
///
/// - `write_unknown_fields`: whether to write the unknown fields of messages,
///   `true` by default.
/// - `max_depth`: the limit of nested message values, 100 by default. The root
///   message has depth zero. A map does not add depth; its message values do.
pub fn ProtobufMessage::encode(
  self : ProtobufMessage,
  descriptor : MessageDescriptor,
  write_unknown_fields~ : Bool = true,
  max_depth~ : Int32 = DEFAULT_MAX_DEPTH,
) -> Bytes raise ProtobufMessageError {
  check_max_depth(max_depth)
  let w = ProtobufWriter::make()
  write_fields(
    { max_depth, write_unknown: write_unknown_fields, },
    w,
    descriptor,
    self,
    0,
  ) catch {
    e => raise to_error(e)
  }
  w.finish()
}

// -----------------------------------------------------------------------------
// extensions
// -----------------------------------------------------------------------------

///|
/// A MessageSet item: `repeated group Item = 1 { required int32 type_id = 2;
/// required bytes message = 3; }`.
const ITEM_START : UInt32 = 11

///|
const ITEM_END : UInt32 = 12

///|
/// Splits unknown fields into occurrences of an extension and the rest.
/// MessageSet occurrences are bare message payloads; ordinary extensions
/// include their field tags so they decode into a holder.
fn split_extension(
  message : ProtobufMessage,
  extension : ExtensionDescriptor,
) -> (Array[BytesView], Array[BytesView]) raise {
  let own = []
  let rest = []
  guard message.unknown is Some(bytes) else { return (own, rest) }
  let number = extension.field.number.reinterpret_as_uint()
  let message_set = extension.extendee.message_set_wire_format
  let r = ProtobufReader::make(bytes)
  while !r.is_done() {
    let start = r.position()
    let tag = r.tag()
    if message_set && tag == ITEM_START {
      match read_item(r, number) {
        Some(payload) => own.push(payload)
        None => rest.push(r.span(start))
      }
      continue
    }
    // MessageSet also accepts ordinary length-delimited extension fields.
    if message_set && tag >> 3 == number && (tag & 7U) == 2U {
      own.push(r.bytes_view())
      continue
    }
    r.skip(tag)
    // A field with an incompatible wire type remains unknown when setting or
    // clearing the extension, as it does when decoding the message.
    let actual = (tag & 7U).reinterpret_as_int()
    let t = extension.field.value_type
    let packed = extension.field.kind is List(..) && actual == 2 && packable(t)
    let matches = !message_set &&
      tag >> 3 == number &&
      (actual == wire_of(t) || packed)
    if matches {
      own.push(r.span(start))
    } else {
      rest.push(r.span(start))
    }
  }
  (own, rest)
}

///|
/// Reads the rest of a MessageSet item after its start tag, and returns its
/// message bytes when its type id is `type_id`. Only the first type id and
/// payload are used; incomplete items do not set an extension.
fn read_item(r : ProtobufReader, type_id : UInt32) -> BytesView? raise {
  let mut id = None
  let mut payload = None
  while true {
    let tag = r.tag()
    if tag == ITEM_END {
      break
    }
    if tag == 16U {
      let value = r.uint32()
      if value == 0U {
        fail("Expected a nonzero MessageSet type id")
      }
      if id is None {
        id = Some(value)
      }
    } else if tag == 26U {
      let value = r.bytes_view()
      if payload is None {
        payload = Some(value)
      }
    } else {
      r.skip(tag)
    }
  }
  if id == Some(type_id) {
    payload
  } else {
    None
  }
}

///|
/// The message of one field, the extension, which its occurrences decode into.
fn holder_of(extension : ExtensionDescriptor) -> MessageDescriptor {
  match extension.holder {
    Some(h) => h
    None => {
      let h = {
        ..extension.extendee,
        fields: [extension.field],
        oneofs: [],
        layout: None,
      }
      extension.holder = Some(h)
      h
    }
  }
}

///|
fn message_set_descriptor(
  extension : ExtensionDescriptor,
) -> MessageDescriptor raise Failure {
  match (extension.field.kind, extension.field.value_type) {
    (Singular(_), Message(m, ..)) => m
    _ => fail("Expected a singular message extension of a MessageSet")
  }
}

///|
/// Called with at least one payload. Each reader is bounded to its occurrence,
/// while merge state survives until the final check.
fn read_message_set(
  extension : ExtensionDescriptor,
  occurrences : Array[BytesView],
) -> ProtobufMessage raise {
  let descriptor = message_set_descriptor(extension)
  let ctx = {
    max_depth: DEFAULT_MAX_DEPTH,
    keep_unknown: true,
    needs_finish: false,
  }
  let target = create_message(ctx, layout_of(descriptor))
  for input in occurrences {
    // The payload is nested one level inside the extended message.
    ignore(
      read_fields(
        ctx,
        ProtobufReader::make(input),
        descriptor,
        Some(target),
        1,
        0,
      ),
    )
  }
  if ctx.needs_finish {
    finish_message(descriptor, target)
  }
  target
}

///|
fn read_extension(
  extension : ExtensionDescriptor,
  occurrences : Array[BytesView],
) -> ProtobufMessage raise {
  decode_message(
    holder_of(extension),
    concat_chunks(None, occurrences),
    true,
    DEFAULT_MAX_DEPTH,
  )
}

///|
/// Reads an extension from the unknown fields of a message: its value, or
/// `None` when it is not set, or a `List` (possibly empty) for a repeated
/// extension. Message occurrences merge before required fields are checked.
/// MessageSet extensions accept both group items and ordinary
/// length-delimited fields.
pub fn ProtobufMessage::get_extension(
  self : ProtobufMessage,
  extension : ExtensionDescriptor,
) -> ProtobufValue? raise ProtobufMessageError {
  let field = extension.field
  let result = try {
    let (own, _) = split_extension(self, extension)
    if own.is_empty() {
      if field.kind is List(..) {
        Some(ProtobufValue::List([]))
      } else {
        None
      }
    } else if extension.extendee.message_set_wire_format {
      Some(
        ProtobufValue::Message(
          read_message_set(extension, own) catch {
            e => raise rethrow(e, Key(field.name))
          },
        ),
      )
    } else {
      read_extension(extension, own).fields.get(field.name)
    }
  } catch {
    e => raise to_error(e)
  }
  result
}

///|
/// Returns a copy of the message with an extension set in its unknown fields,
/// replacing an earlier value; `None` clears the extension. Other unknown
/// fields are preserved, including occurrences of the extension's field number
/// with an incompatible wire type and unknown closed-enum numbers.
pub fn ProtobufMessage::set_extension(
  self : ProtobufMessage,
  extension : ExtensionDescriptor,
  value : ProtobufValue?,
) -> ProtobufMessage raise ProtobufMessageError {
  let chunks = try {
    let (own, rest) = split_extension(self, extension)
    let chunks = rest.copy()
    // Closed-enum numbers outside the descriptor are unknown data, even when
    // they share the extension's field number or a packed occurrence.
    if !own.is_empty() &&
      extension.field.value_type is Enum(e) &&
      !e.open &&
      read_extension(extension, own).unknown is Some(unknown) {
      chunks.push(unknown)
    }
    if value is Some(v) {
      let w = ProtobufWriter::make()
      let ctx = { max_depth: DEFAULT_MAX_DEPTH, write_unknown: true, }
      let field = extension.field
      if extension.extendee.message_set_wire_format {
        w.uint32(ITEM_START)
        w.uint32(16U)
        w.uint32(field.number.reinterpret_as_uint())
        w.uint32(26U)
        w.fork()
        let descriptor = message_set_descriptor(extension)
        let message = match v {
          Message(m) => m
          _ =>
            raise rethrow(
              Failure(
                "Expected a message for \{descriptor.type_name}, got \{show(v)}",
                [],
              ),
              Key(field.name),
            )
        }
        write_fields(ctx, w, descriptor, message, 1) catch {
          e => raise rethrow(e, Key(field.name))
        }
        w.join()
        w.uint32(ITEM_END)
      } else {
        write_fields(
          ctx,
          w,
          holder_of(extension),
          ProtobufMessage::of([(field.name, v)]),
          0,
        )
      }
      chunks.push(w.finish())
    }
    chunks
  } catch {
    e => raise to_error(e)
  }
  let out = self.copy()
  out.unknown = if chunks.is_empty() {
    None
  } else {
    Some(concat_chunks(None, chunks))
  }
  out
}
