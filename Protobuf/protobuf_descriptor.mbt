/// - **Overlay**: builder-values — Resolved protobuf descriptors and `ProtobufRegistry`: files, messages, fields, enums, extensions and services, with proto2, proto3 and editions features applied (Effect `protobuf/ProtobufDescriptor`).

///|
/// The editions this package resolves. proto2 and proto3 files are the
/// editions of their syntax.
#derive(Eq, Debug)
pub(all) enum Edition {
  Proto2
  Proto3
  Edition2023
  Edition2024
  Edition2026
}

///|
pub impl Show for Edition with fn output(self, logger) {
  logger.write_string(
    match self {
      Proto2 => "proto2"
      Proto3 => "proto3"
      Edition2023 => "2023"
      Edition2024 => "2024"
      Edition2026 => "2026"
    },
  )
}

///|
/// The scalar types of protobuf fields.
#derive(Eq, Debug)
pub(all) enum ScalarType {
  Double
  Float
  Int64
  UInt64
  Int32
  Fixed64
  Fixed32
  Bool
  String
  Bytes
  UInt32
  SFixed32
  SFixed64
  SInt32
  SInt64
}

///|
pub impl Show for ScalarType with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
/// The name of the scalar type in `.proto` files, such as `"sint64"`.
pub fn ScalarType::name(self : ScalarType) -> String {
  match self {
    Double => "double"
    Float => "float"
    Int64 => "int64"
    UInt64 => "uint64"
    Int32 => "int32"
    Fixed64 => "fixed64"
    Fixed32 => "fixed32"
    Bool => "bool"
    String => "string"
    Bytes => "bytes"
    UInt32 => "uint32"
    SFixed32 => "sfixed32"
    SFixed64 => "sfixed64"
    SInt32 => "sint32"
    SInt64 => "sint64"
  }
}

///|
/// How JavaScript code generators hold a 64-bit integer field, as
/// `[jstype = JS_NUMBER]` and `[jstype = JS_STRING]` ask. MoonBit holds
/// every 64-bit integer as an exact `Int64` or `UInt64` whatever this says;
/// it is kept for code that maps messages to JSON or JavaScript.
#derive(Eq, Debug)
pub(all) enum JsType {
  BigInt
  Number
  String
}

///|
/// When a singular field is present.
///
/// - `Implicit`: when it is not its zero value, as proto3 fields without
///   `optional`
/// - `Explicit`: when it is set, even to its zero value
/// - `Required`: always, as proto2 `required` fields
#derive(Eq, Debug)
pub(all) enum Presence {
  Implicit
  Explicit
  Required
}

///|
/// The idempotency of a method.
#derive(Eq, Debug)
pub(all) enum Idempotency {
  Unknown
  NoSideEffects
  Idempotent
}

///|
/// A resolved `.proto` file.
pub struct FileDescriptor {
  name : String
  package_ : String
  edition : Edition
  dependencies : Array[FileDescriptor]
  messages : Array[MessageDescriptor]
  enums : Array[EnumDescriptor]
  extensions : Array[ExtensionDescriptor]
  services : Array[ServiceDescriptor]
  proto : FileDescriptorProto
}

///|
/// A message type. `fields` are in declaration order. Map entry messages are
/// not part of `messages`; their fields are described by the map field.
pub struct MessageDescriptor {
  type_name : String
  name : String
  file : FileDescriptor
  parent : MessageDescriptor?
  fields : Array[FieldDescriptor]
  oneofs : Array[OneofDescriptor]
  messages : Array[MessageDescriptor]
  enums : Array[EnumDescriptor]
  extensions : Array[ExtensionDescriptor]
  /// Whether its extensions are encoded as MessageSet items.
  message_set_wire_format : Bool
  proto : DescriptorProto
  // The codec's prepared layout, built on first use.
  priv mut layout : Layout?
}

///|
/// How many values a field holds.
///
/// - `Singular`: one value, present as its `Presence` says
/// - `List`: a repeated field. `packed` decides how number, boolean and enum
///   elements are written; both encodings are read. Strings, bytes and
///   messages are never packed.
/// - `Map`: a map field, from keys of a scalar type other than a float,
///   double or bytes, to values
pub(all) enum FieldKind {
  Singular(Presence)
  List(packed~ : Bool)
  Map(key~ : ScalarValueType)
}

///|
/// A field of a message, or of an extension. `name` is the key that holds the
/// field in a `ProtobufMessage`: its original protobuf name, without casing
/// changes. `value_type` is the type of a singular value, of a list element,
/// or of a map value.
pub struct FieldDescriptor {
  name : String
  number : Int32
  /// The message the field belongs to, or that an extension extends.
  parent : MessageDescriptor
  oneof : OneofDescriptor?
  kind : FieldKind
  value_type : ValueType
  proto : FieldDescriptorProto
}

///|
/// The type of a value of a field. A `Message` that is `delimited` is
/// encoded as a group.
pub(all) enum ValueType {
  Scalar(ScalarValueType)
  Enum(EnumDescriptor)
  Message(MessageDescriptor, delimited~ : Bool)
}

///|
/// A scalar value. `js_type` applies to 64-bit integers, and `validate_utf8`
/// to strings.
#derive(Eq, Debug)
pub(all) struct ScalarValueType {
  scalar : ScalarType
  js_type : JsType
  validate_utf8 : Bool
}

///|
/// A oneof. Synthetic oneofs, of proto3 `optional` fields, are not oneofs here:
/// their fields have explicit presence.
pub struct OneofDescriptor {
  name : String
  parent : MessageDescriptor
  fields : Array[FieldDescriptor]
  proto : OneofDescriptorProto
}

///|
/// An enum type. An open enum holds any number; a closed enum holds only its
/// values, and decoding keeps other numbers as unknown fields.
pub struct EnumDescriptor {
  type_name : String
  name : String
  file : FileDescriptor
  parent : MessageDescriptor?
  values : Array[EnumValueDescriptor]
  open : Bool
  proto : EnumDescriptorProto
  // The numbers of a closed enum, built on first use.
  priv mut numbers : Map[Int32, Bool]?
}

///|
/// A value of an enum.
pub struct EnumValueDescriptor {
  name : String
  number : Int32
  parent : EnumDescriptor
  proto : EnumValueDescriptorProto
}

///|
/// An extension: a field of `extendee` declared outside of it. `field` is
/// singular, with explicit presence, or a list.
pub struct ExtensionDescriptor {
  type_name : String
  name : String
  file : FileDescriptor
  /// The message the extension is declared in, if any.
  parent : MessageDescriptor?
  extendee : MessageDescriptor
  field : FieldDescriptor
  proto : FieldDescriptorProto
  // The one-field message its occurrences decode into, built on first use.
  priv mut holder : MessageDescriptor?
}

///|
/// A service.
pub struct ServiceDescriptor {
  type_name : String
  name : String
  file : FileDescriptor
  methods : Array[MethodDescriptor]
  proto : ServiceDescriptorProto
}

///|
/// A method of a service.
pub struct MethodDescriptor {
  name : String
  parent : ServiceDescriptor
  input : MessageDescriptor
  output : MessageDescriptor
  client_streaming : Bool
  server_streaming : Bool
  idempotency : Idempotency
  proto : MethodDescriptorProto
}

///|
pub impl Show for FileDescriptor with fn output(self, logger) {
  logger.write_string("FileDescriptor(\{self.name})")
}

///|
pub impl Show for MessageDescriptor with fn output(self, logger) {
  logger.write_string("MessageDescriptor(\{self.type_name})")
}

///|
pub impl Show for FieldDescriptor with fn output(self, logger) {
  logger.write_string(
    "FieldDescriptor(\{self.parent.type_name}.\{self.name} = \{self.number})",
  )
}

///|
pub impl Show for OneofDescriptor with fn output(self, logger) {
  logger.write_string("OneofDescriptor(\{self.parent.type_name}.\{self.name})")
}

///|
pub impl Show for EnumDescriptor with fn output(self, logger) {
  logger.write_string("EnumDescriptor(\{self.type_name})")
}

///|
pub impl Show for EnumValueDescriptor with fn output(self, logger) {
  logger.write_string(
    "EnumValueDescriptor(\{self.parent.type_name}.\{self.name} = \{self.number})",
  )
}

///|
pub impl Show for ExtensionDescriptor with fn output(self, logger) {
  logger.write_string("ExtensionDescriptor(\{self.type_name})")
}

///|
pub impl Show for ServiceDescriptor with fn output(self, logger) {
  logger.write_string("ServiceDescriptor(\{self.type_name})")
}

///|
pub impl Show for MethodDescriptor with fn output(self, logger) {
  logger.write_string("MethodDescriptor(\{self.parent.type_name}.\{self.name})")
}

///|
/// The field of a message with `name`, if any.
pub fn MessageDescriptor::field(
  self : MessageDescriptor,
  name : String,
) -> FieldDescriptor? {
  for f in self.fields {
    if f.name == name {
      return Some(f)
    }
  }
  None
}

///|
/// The field of a message with `number`, if any.
pub fn MessageDescriptor::field_by_number(
  self : MessageDescriptor,
  number : Int32,
) -> FieldDescriptor? {
  for f in self.fields {
    if f.number == number {
      return Some(f)
    }
  }
  None
}

///|
/// The value of an enum with `number`, the first one with aliases, if any.
pub fn EnumDescriptor::value(
  self : EnumDescriptor,
  number : Int32,
) -> EnumValueDescriptor? {
  for v in self.values {
    if v.number == number {
      return Some(v)
    }
  }
  None
}

///|
/// The error raised for descriptors that do not resolve, such as a missing
/// dependency or type, an invalid field layout or an unsupported edition.
#derive(Eq, Debug)
pub(all) suberror ProtobufDescriptorError {
  ProtobufDescriptorError(message~ : String)
}

///|
pub impl Show for ProtobufDescriptorError with fn output(self, logger) {
  let ProtobufDescriptorError(message~) = self
  logger.write_string("ProtobufDescriptorError: ")
  logger.write_string(message)
}

///|
fn[T] resolve_fail(message : String) -> T raise ProtobufDescriptorError {
  raise ProtobufDescriptorError(message~)
}

///|
/// The resolved files of a set of `.proto` files, and their types by full
/// name, such as `"acme.v1.User"`.
pub struct ProtobufRegistry {
  files : Array[FileDescriptor]
  priv by_file : Map[String, FileDescriptor]
  priv messages : Map[String, MessageDescriptor]
  priv entries : Map[String, MessageDescriptor]
  priv enums : Map[String, EnumDescriptor]
  priv services : Map[String, ServiceDescriptor]
  priv extensions : Map[String, ExtensionDescriptor]
  priv extensions_by_extendee : Map[String, Map[Int32, ExtensionDescriptor]]
}

///|
pub impl Show for ProtobufRegistry with fn output(self, logger) {
  logger.write_string("ProtobufRegistry(")
  for i, f in self.files {
    if i > 0 {
      logger.write_string(", ")
    }
    logger.write_string(f.name)
  }
  logger.write_string(")")
}

///|
/// The file named `name`, such as `"acme/v1/user.proto"`.
pub fn ProtobufRegistry::get_file(
  self : ProtobufRegistry,
  name : String,
) -> FileDescriptor? {
  self.by_file.get(name)
}

///|
/// The message with full name `type_name`, such as `"acme.v1.User"`. Map
/// entry messages are not found.
pub fn ProtobufRegistry::get_message(
  self : ProtobufRegistry,
  type_name : String,
) -> MessageDescriptor? {
  if self.entries.contains(type_name) {
    None
  } else {
    self.messages.get(type_name)
  }
}

///|
/// The enum with full name `type_name`.
pub fn ProtobufRegistry::get_enum(
  self : ProtobufRegistry,
  type_name : String,
) -> EnumDescriptor? {
  self.enums.get(type_name)
}

///|
/// The service with full name `type_name`.
pub fn ProtobufRegistry::get_service(
  self : ProtobufRegistry,
  type_name : String,
) -> ServiceDescriptor? {
  self.services.get(type_name)
}

///|
/// The extension with full name `type_name`.
pub fn ProtobufRegistry::get_extension(
  self : ProtobufRegistry,
  type_name : String,
) -> ExtensionDescriptor? {
  self.extensions.get(type_name)
}

///|
/// The extension of the message with full name `extendee` with field `number`.
pub fn ProtobufRegistry::find_extension(
  self : ProtobufRegistry,
  extendee : String,
  number : Int32,
) -> ExtensionDescriptor? {
  match self.extensions_by_extendee.get(extendee) {
    Some(by_number) => by_number.get(number)
    None => None
  }
}

// -----------------------------------------------------------------------------
// features
// -----------------------------------------------------------------------------

///|
/// The resolved features that decide how fields are encoded.
priv struct Features {
  field_presence : Presence
  open_enums : Bool
  packed : Bool
  utf8_validation : Bool
  delimited : Bool
}

///|
/// The `edition_defaults` of the features in `descriptor.proto`.
let proto2_features : Features = {
  field_presence: Explicit,
  open_enums: false,
  packed: false,
  utf8_validation: false,
  delimited: false,
}

///|
let proto3_features : Features = {
  field_presence: Implicit,
  open_enums: true,
  packed: true,
  utf8_validation: true,
  delimited: false,
}

///|
/// Editions 2023, 2024 and 2026 share these binary defaults. Naming,
/// visibility and definition-size features have source retention and are
/// enforced by protoc.
let editions_features : Features = {
  field_presence: Explicit,
  open_enums: true,
  packed: true,
  utf8_validation: true,
  delimited: false,
}

///|
/// The `google.protobuf.Edition` numbers of the supported editions.
const EDITION_2023 : Int32 = 1000

///|
const EDITION_2024 : Int32 = 1001

///|
const EDITION_2026 : Int32 = 1002

///|
fn edition_of(
  file : FileDescriptorProto,
) -> Edition raise ProtobufDescriptorError {
  let name = file.name.unwrap_or("")
  match file.syntax {
    None | Some("") | Some("proto2") => Proto2
    Some("proto3") => Proto3
    Some("editions") =>
      match file.edition {
        Some(EDITION_2023) => Edition2023
        Some(EDITION_2024) => Edition2024
        Some(EDITION_2026) => Edition2026
        Some(n) => resolve_fail("\{name}: edition \{n} is not supported")
        None => resolve_fail("\{name}: edition undefined is not supported")
      }
    Some(s) => resolve_fail("\{name}: syntax \{s} is not supported")
  }
}

///|
/// Overrides the features that a `FeatureSet` sets; 0 is unset.
fn merge_features(features : Features, set : FeatureSet?) -> Features {
  guard set is Some(set) else { return features }
  {
    field_presence: match set.field_presence {
      Some(1) => Explicit
      Some(2) => Implicit
      Some(3) => Presence::Required
      _ => features.field_presence
    },
    open_enums: match set.enum_type {
      Some(1) => true
      Some(2) => false
      _ => features.open_enums
    },
    packed: match set.repeated_field_encoding {
      Some(1) => true
      Some(2) => false
      _ => features.packed
    },
    utf8_validation: match set.utf8_validation {
      Some(2) => true
      Some(3) => false
      _ => features.utf8_validation
    },
    delimited: match set.message_encoding {
      Some(1) => false
      Some(2) => true
      _ => features.delimited
    },
  }
}

///|
fn field_option_features(field : FieldDescriptorProto) -> FeatureSet? {
  match field.options {
    Some(o) => o.features
    None => None
  }
}

///|
/// The features of a field, from those of its parent. proto2 and proto3 spell
/// some features with their own syntax.
fn field_features(
  edition : Edition,
  parent : Features,
  field : FieldDescriptorProto,
) -> Features {
  let features = merge_features(parent, field_option_features(field))
  let group = field.type_ is Some(Group)
  match edition {
    Proto2 | Proto3 => {
      let packed_option = match field.options {
        Some(o) => o.packed
        None => None
      }
      {
        ..features,
        field_presence: if field.label is Some(FieldLabel::Required) {
          Presence::Required
        } else if field.proto3_optional is Some(true) {
          Explicit
        } else {
          features.field_presence
        },
        packed: match packed_option {
          Some(p) => p
          None => features.packed
        },
        delimited: group,
      }
    }
    _ => if group { { ..features, delimited: true, } } else { features }
  }
}

// -----------------------------------------------------------------------------
// resolve
// -----------------------------------------------------------------------------

///|
/// `.acme.v1.User` to `acme.v1.User`.
fn type_ref(
  name : String?,
  at : String,
) -> String raise ProtobufDescriptorError {
  match name {
    Some(n) if n.has_prefix(".") => n[1:].to_owned()
    Some(n) =>
      resolve_fail("\{at}: expected a fully qualified type name, got \{n}")
    None =>
      resolve_fail("\{at}: expected a fully qualified type name, got undefined")
  }
}

///|
priv struct Pending {
  message : MessageDescriptor
  features : Features
}

///|
priv struct PendingExtension {
  file : FileDescriptor
  parent : MessageDescriptor?
  proto : FieldDescriptorProto
  features : Features
}

///|
priv struct Resolver {
  by_name : Map[String, FileDescriptorProto]
  files : Map[String, FileDescriptor]
  messages : Map[String, MessageDescriptor]
  enums : Map[String, EnumDescriptor]
  services : Map[String, ServiceDescriptor]
  extensions : Map[String, ExtensionDescriptor]
  extensions_by_extendee : Map[String, Map[Int32, ExtensionDescriptor]]
  pending : Array[Pending]
  pending_extensions : Array[PendingExtension]
  // Map entry messages, by full name, which map fields read.
  entries : Map[String, Pending]
  visiting : Map[String, Bool]
}

///|
fn Resolver::define_type(
  self : Resolver,
  type_name : String,
) -> Unit raise ProtobufDescriptorError {
  if self.messages.contains(type_name) ||
    self.enums.contains(type_name) ||
    self.services.contains(type_name) {
    resolve_fail("\{type_name} is defined twice")
  }
}

///|
fn scoped(scope : String, name : String) -> String {
  if scope == "" {
    name
  } else {
    "\{scope}.\{name}"
  }
}

///|
fn Resolver::add_enum(
  self : Resolver,
  file : FileDescriptor,
  parent : MessageDescriptor?,
  scope : String,
  proto : EnumDescriptorProto,
  features : Features,
) -> EnumDescriptor raise ProtobufDescriptorError {
  guard proto.name is Some(name) else {
    resolve_fail("\{scope}: an enum without a name")
  }
  let type_name = scoped(scope, name)
  self.define_type(type_name)
  let options_features = match proto.options {
    Some(o) => o.features
    None => None
  }
  let out : EnumDescriptor = {
    type_name,
    name,
    file,
    parent,
    values: [],
    open: merge_features(features, options_features).open_enums,
    proto,
    numbers: None,
  }
  for value in proto.value {
    guard value.name is Some(value_name) else {
      resolve_fail("\{type_name}: a value without a name")
    }
    guard value.number is Some(number) else {
      resolve_fail("\{type_name}.\{value_name}: a value without a number")
    }
    out.values.push({ name: value_name, number, parent: out, proto: value, })
  }
  if out.values.is_empty() {
    resolve_fail("\{type_name}: an enum without values")
  }
  self.enums.set(type_name, out)
  out
}

///|
fn Resolver::add_message(
  self : Resolver,
  file : FileDescriptor,
  parent : MessageDescriptor?,
  scope : String,
  proto : DescriptorProto,
  parent_features : Features,
) -> MessageDescriptor raise ProtobufDescriptorError {
  guard proto.name is Some(name) else {
    resolve_fail("\{scope}: a message without a name")
  }
  let type_name = scoped(scope, name)
  self.define_type(type_name)
  let (options_features, message_set, map_entry) = match proto.options {
    Some(o) =>
      (
        o.features,
        o.message_set_wire_format is Some(true),
        o.map_entry is Some(true),
      )
    None => (None, false, false)
  }
  let features = merge_features(parent_features, options_features)
  let out : MessageDescriptor = {
    type_name,
    name,
    file,
    parent,
    fields: [],
    oneofs: [],
    messages: [],
    enums: [],
    extensions: [],
    message_set_wire_format: message_set,
    proto,
    layout: None,
  }
  self.messages.set(type_name, out)
  let entry = { message: out, features, }
  if map_entry {
    self.entries.set(type_name, entry)
  } else {
    self.pending.push(entry)
  }
  for nested in proto.nested_type {
    let message = self.add_message(file, Some(out), type_name, nested, features)
    let nested_entry = match nested.options {
      Some(o) => o.map_entry is Some(true)
      None => false
    }
    if !nested_entry {
      out.messages.push(message)
    }
  }
  for nested in proto.enum_type {
    out.enums.push(self.add_enum(file, Some(out), type_name, nested, features))
  }
  for extension in proto.extension {
    self.pending_extensions.push({
      file,
      parent: Some(out),
      proto: extension,
      features,
    })
  }
  out
}

///|
/// Adds a file after its dependencies.
fn Resolver::add_file(
  self : Resolver,
  name : String,
  importer : String?,
) -> FileDescriptor raise ProtobufDescriptorError {
  if self.files.get(name) is Some(done) {
    return done
  }
  guard self.by_name.get(name) is Some(proto) else {
    match importer {
      None => resolve_fail("\{name} is missing")
      Some(i) => resolve_fail("\{i} imports \{name}, which is missing")
    }
  }
  if self.visiting.contains(name) {
    resolve_fail("\{name} is part of an import cycle")
  }
  self.visiting.set(name, true)
  let dependencies = []
  for dependency in proto.dependency {
    dependencies.push(self.add_file(dependency, Some(name)))
  }
  self.visiting.remove(name)
  let edition = edition_of(proto)
  let file_features = match proto.options {
    Some(o) => o.features
    None => None
  }
  let features = merge_features(
    match edition {
      Proto2 => proto2_features
      Proto3 => proto3_features
      _ => editions_features
    },
    file_features,
  )
  let file : FileDescriptor = {
    name,
    package_: proto.package_.unwrap_or(""),
    edition,
    dependencies,
    messages: [],
    enums: [],
    extensions: [],
    services: [],
    proto,
  }
  self.files.set(name, file)
  let scope = file.package_
  for message in proto.message_type {
    file.messages.push(self.add_message(file, None, scope, message, features))
  }
  for e in proto.enum_type {
    file.enums.push(self.add_enum(file, None, scope, e, features))
  }
  for extension in proto.extension {
    self.pending_extensions.push({
      file,
      parent: None,
      proto: extension,
      features,
    })
  }
  for service in proto.service {
    guard service.name is Some(service_name) else {
      resolve_fail("\{name}: a service without a name")
    }
    let type_name = scoped(scope, service_name)
    self.define_type(type_name)
    let out : ServiceDescriptor = {
      type_name,
      name: service_name,
      file,
      methods: [],
      proto: service,
    }
    self.services.set(type_name, out)
    file.services.push(out)
  }
  file
}

///|
fn scalar_of(t : FieldType) -> ScalarType? {
  match t {
    Double => Some(Double)
    Float => Some(Float)
    Int64 => Some(Int64)
    UInt64 => Some(UInt64)
    Int32 => Some(Int32)
    Fixed64 => Some(Fixed64)
    Fixed32 => Some(Fixed32)
    Bool => Some(Bool)
    String => Some(String)
    Bytes => Some(Bytes)
    UInt32 => Some(UInt32)
    SFixed32 => Some(SFixed32)
    SFixed64 => Some(SFixed64)
    SInt32 => Some(SInt32)
    SInt64 => Some(SInt64)
    Group | Message | Enum => None
  }
}

///|
/// A field's value type.
fn Resolver::value_type(
  self : Resolver,
  proto : FieldDescriptorProto,
  features : Features,
  at : String,
) -> ValueType raise ProtobufDescriptorError {
  guard proto.type_ is Some(t) else {
    resolve_fail("\{at}: a field without a type")
  }
  match t {
    Message | Group => {
      let type_name = type_ref(proto.type_name, at)
      guard self.messages.get(type_name) is Some(message) else {
        resolve_fail("\{at}: message \{type_name} is not defined")
      }
      Message(message, delimited=features.delimited)
    }
    Enum => {
      let type_name = type_ref(proto.type_name, at)
      guard self.enums.get(type_name) is Some(e) else {
        resolve_fail("\{at}: enum \{type_name} is not defined")
      }
      Enum(e)
    }
    _ => {
      guard scalar_of(t) is Some(scalar) else {
        resolve_fail("\{at}: field type \{t.to_int()} is not supported")
      }
      let jstype = match proto.options {
        Some(o) => o.jstype
        None => None
      }
      Scalar({
        scalar,
        js_type: match jstype {
          Some(1) => String
          Some(2) => Number
          _ => BigInt
        },
        validate_utf8: features.utf8_validation,
      })
    }
  }
}

///|
fn packable(t : ValueType) -> Bool {
  match t {
    Enum(_) => true
    Scalar(s) => !(s.scalar is (String | Bytes))
    Message(_, ..) => false
  }
}

///|
fn Resolver::field(
  self : Resolver,
  parent : MessageDescriptor,
  oneof : OneofDescriptor?,
  proto : FieldDescriptorProto,
  features : Features,
  at : String,
) -> FieldDescriptor raise ProtobufDescriptorError {
  guard proto.name is Some(name) else {
    resolve_fail("\{at}: a field without a name")
  }
  let where_ = "\{at}.\{name}"
  guard proto.number is Some(number) else {
    resolve_fail("\{where_}: a field without a number")
  }
  // MessageSet extension IDs are encoded as values, not as field tags.
  let max_number = if proto.extendee is Some(_) &&
    parent.message_set_wire_format {
    2147483646
  } else {
    MAX_FIELD_NUMBER
  }
  if number < 1 || number > max_number {
    resolve_fail(
      "\{where_}: expected a field number from 1 through \{max_number}",
    )
  }
  if proto.label is Some(Repeated) {
    if proto.type_ is Some(Message) &&
      self.entries.get(type_ref(proto.type_name, where_)) is Some(entry) {
      let entry_proto = entry.message.proto
      let entry_file = entry.message.file
      let mut key_proto = None
      let mut value_proto = None
      for f in entry_proto.field {
        if f.number is Some(1) && key_proto is None {
          key_proto = Some(f)
        } else if f.number is Some(2) && value_proto is None {
          value_proto = Some(f)
        }
      }
      guard key_proto is Some(key) else {
        resolve_fail("\{where_}: a map entry without a key")
      }
      guard value_proto is Some(value) else {
        resolve_fail("\{where_}: a map entry without a value")
      }
      let key_type = self.value_type(
        key,
        field_features(entry_file.edition, entry.features, key),
        where_,
      )
      guard key_type is Scalar(key_scalar) &&
        !(key_scalar.scalar is (Bytes | Float | Double)) else {
        resolve_fail("\{where_}: expected a string, boolean or integer map key")
      }
      let value_features = field_features(
        entry_file.edition,
        entry.features,
        value,
      )
      // Map values are never encoded as groups.
      return {
        name,
        number,
        parent,
        oneof,
        kind: Map(key=key_scalar),
        value_type: self.value_type(
          value,
          { ..value_features, delimited: false, },
          where_,
        ),
        proto,
      }
    }
    let value_type = self.value_type(proto, features, where_)
    return {
      name,
      number,
      parent,
      oneof,
      kind: List(packed=packable(value_type) && features.packed),
      value_type,
      proto,
    }
  }
  let value_type = self.value_type(proto, features, where_)
  // Messages and fields of oneofs always have explicit presence.
  let presence : Presence = match features.field_presence {
    Presence::Required => Presence::Required
    _ if value_type is Message(_, ..) || oneof is Some(_) => Explicit
    p => p
  }
  { name, number, parent, oneof, kind: Singular(presence), value_type, proto, }
}

///|
fn Resolver::resolve_fields(
  self : Resolver,
  entry : Pending,
) -> Unit raise ProtobufDescriptorError {
  let message = entry.message
  let features = entry.features
  let proto = message.proto
  let at = message.type_name
  let names : Map[String, Bool] = Map::Map([])
  let numbers : Map[Int32, Bool] = Map::Map([])
  let oneofs : Array[OneofDescriptor?] = []
  for index, decl in proto.oneof_decl {
    // A synthetic oneof holds only proto3 `optional` fields.
    let mut members = 0
    let mut synthetic = 0
    for f in proto.field {
      if f.oneof_index is Some(i) && i == index {
        members += 1
        if f.proto3_optional is Some(true) {
          synthetic += 1
        }
      }
    }
    if members > 0 && members == synthetic {
      oneofs.push(None)
      continue
    }
    guard decl.name is Some(name) else {
      resolve_fail("\{at}: a oneof without a name")
    }
    if names.contains(name) {
      resolve_fail("\{at}: \{name} is defined twice")
    }
    names.set(name, true)
    let oneof : OneofDescriptor = {
      name,
      parent: message,
      fields: [],
      proto: decl,
    }
    oneofs.push(Some(oneof))
    message.oneofs.push(oneof)
  }
  for f in proto.field {
    let field_name = f.name.unwrap_or("undefined")
    let oneof = match f.oneof_index {
      None => None
      Some(i) => {
        if i < 0 || i >= oneofs.length() {
          resolve_fail("\{at}.\{field_name}: invalid oneof index \{i}")
        }
        if f.label is Some(l) && l != Optional {
          resolve_fail("\{at}.\{field_name}: a oneof member must be optional")
        }
        oneofs[i]
      }
    }
    let parent_features = match oneof {
      None => features
      Some(o) =>
        merge_features(
          features,
          match o.proto.options {
            Some(opts) => opts.features
            None => None
          },
        )
    }
    let out = self.field(
      message,
      oneof,
      f,
      field_features(message.file.edition, parent_features, f),
      at,
    )
    if names.contains(out.name) {
      resolve_fail("\{at}: \{out.name} is defined twice")
    }
    if numbers.contains(out.number) {
      resolve_fail("\{at}: field number \{out.number} is defined twice")
    }
    names.set(out.name, true)
    numbers.set(out.number, true)
    message.fields.push(out)
    if oneof is Some(o) {
      o.fields.push(out)
    }
  }
}

///|
fn Resolver::resolve_extension(
  self : Resolver,
  pending : PendingExtension,
) -> Unit raise ProtobufDescriptorError {
  let { file, parent, proto, features, } = pending
  let scope = match parent {
    Some(p) => p.type_name
    None => file.package_
  }
  guard proto.name is Some(name) else {
    resolve_fail("\{scope}: an extension without a name")
  }
  let type_name = scoped(scope, name)
  if self.extensions.contains(type_name) {
    resolve_fail("\{type_name} is defined twice")
  }
  let extendee_name = type_ref(proto.extendee, type_name)
  guard self.messages.get(extendee_name) is Some(extendee) else {
    resolve_fail("\{type_name}: message \{extendee_name} is not defined")
  }
  let resolved = self.field(
    extendee,
    None,
    proto,
    field_features(file.edition, features, proto),
    scope,
  )
  let field = match resolved.kind {
    Map(..) => resolve_fail("\{type_name}: an extension cannot be a map")
    // Extensions always have explicit presence.
    Singular(Implicit) => { ..resolved, kind: Singular(Explicit), }
    _ => resolved
  }
  let out : ExtensionDescriptor = {
    type_name,
    name,
    file,
    parent,
    extendee,
    field,
    proto,
    holder: None,
  }
  self.extensions.set(type_name, out)
  match parent {
    Some(p) => p.extensions.push(out)
    None => file.extensions.push(out)
  }
  let by_number = match self.extensions_by_extendee.get(extendee_name) {
    Some(m) => m
    None => {
      let m = Map::Map([])
      self.extensions_by_extendee.set(extendee_name, m)
      m
    }
  }
  if by_number.contains(field.number) {
    resolve_fail(
      "\{type_name}: \{extendee_name} has two extensions \{field.number}",
    )
  }
  by_number.set(field.number, out)
}

///|
fn Resolver::resolve_methods(
  self : Resolver,
  service : ServiceDescriptor,
) -> Unit raise ProtobufDescriptorError {
  for m in service.proto.method_ {
    let method_name = m.name.unwrap_or("undefined")
    let at = "\{service.type_name}.\{method_name}"
    let input = type_ref(m.input_type, at)
    let output = type_ref(m.output_type, at)
    guard m.name is Some(name) else {
      resolve_fail("\{service.type_name}: a method without a name")
    }
    guard self.messages.get(input) is Some(input_descriptor) else {
      resolve_fail("\{at}: message \{input} is not defined")
    }
    guard self.messages.get(output) is Some(output_descriptor) else {
      resolve_fail("\{at}: message \{output} is not defined")
    }
    let level = match m.options {
      Some(o) => o.idempotency_level
      None => None
    }
    service.methods.push({
      name,
      parent: service,
      input: input_descriptor,
      output: output_descriptor,
      client_streaming: m.client_streaming is Some(true),
      server_streaming: m.server_streaming is Some(true),
      idempotency: match level {
        Some(1) => NoSideEffects
        Some(2) => Idempotent
        _ => Unknown
      },
      proto: m,
    })
  }
}

///|
/// Resolves `FileDescriptorProto`s into a `ProtobufRegistry`. Files may come in
/// any order, but every dependency must be among them.
///
/// Resolving checks references and the field layout used by the message codec,
/// including field-number bounds, duplicate names and numbers, oneof
/// membership, map key types and import cycles, and raises
/// `ProtobufDescriptorError` for an invalid one. It does not replace protoc's
/// validation of `.proto` source files. Type references must be fully
/// qualified, with a leading dot, as protoc and buf write them.
pub fn ProtobufRegistry::make(
  files : ArrayView[FileDescriptorProto],
) -> ProtobufRegistry raise ProtobufDescriptorError {
  let r : Resolver = {
    by_name: {},
    files: {},
    messages: {},
    enums: {},
    services: {},
    extensions: {},
    extensions_by_extendee: {},
    pending: [],
    pending_extensions: [],
    entries: {},
    visiting: {},
  }
  let order = []
  for proto in files {
    guard proto.name is Some(name) else {
      resolve_fail("a file without a name")
    }
    if r.by_name.contains(name) {
      resolve_fail("\{name}: the file is given twice")
    }
    r.by_name.set(name, proto)
    order.push(name)
  }
  for name in order {
    ignore(r.add_file(name, None))
  }
  for entry in r.pending {
    r.resolve_fields(entry)
  }
  for _, entry in r.entries {
    r.resolve_fields(entry)
  }
  for pending in r.pending_extensions {
    r.resolve_extension(pending)
  }
  // All message descriptors exist before resolving service methods.
  for _, service in r.services {
    r.resolve_methods(service)
  }
  let entries = Map::Map([])
  for name, entry in r.entries {
    entries.set(name, entry.message)
  }
  {
    files: r.files.values().collect(),
    by_file: r.files,
    messages: r.messages,
    entries,
    enums: r.enums,
    services: r.services,
    extensions: r.extensions,
    extensions_by_extendee: r.extensions_by_extendee,
  }
}
