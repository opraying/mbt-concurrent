/// - **Overlay**: builder-values — Typed `google/protobuf/descriptor.proto` messages (`FileDescriptorProto` and friends) and their conversion to and from `ProtobufMessage` (Effect `protobuf/ProtobufDescriptorProto`).

///|
/// The label of a field: `FieldDescriptorProto.Label`.
#derive(Eq, Debug)
pub(all) enum FieldLabel {
  Optional
  Required
  Repeated
}

///|
pub impl Show for FieldLabel with fn output(self, logger) {
  logger.write_string(
    match self {
      Optional => "Optional"
      Required => "Required"
      Repeated => "Repeated"
    },
  )
}

///|
/// The number of the label in `descriptor.proto`.
pub fn FieldLabel::to_int(self : FieldLabel) -> Int32 {
  match self {
    Optional => 1
    Required => 2
    Repeated => 3
  }
}

///|
/// The label of a number of `descriptor.proto`, or `None` for an unknown one.
pub fn FieldLabel::from_int(n : Int32) -> FieldLabel? {
  match n {
    1 => Some(Optional)
    2 => Some(Required)
    3 => Some(Repeated)
    _ => None
  }
}

///|
/// The type of a field: `FieldDescriptorProto.Type`.
#derive(Eq, Debug)
pub(all) enum FieldType {
  Double
  Float
  Int64
  UInt64
  Int32
  Fixed64
  Fixed32
  Bool
  String
  Group
  Message
  Bytes
  UInt32
  Enum
  SFixed32
  SFixed64
  SInt32
  SInt64
}

///|
pub impl Show for FieldType with fn output(self, logger) {
  logger.write_string(
    match self {
      Double => "Double"
      Float => "Float"
      Int64 => "Int64"
      UInt64 => "UInt64"
      Int32 => "Int32"
      Fixed64 => "Fixed64"
      Fixed32 => "Fixed32"
      Bool => "Bool"
      String => "String"
      Group => "Group"
      Message => "Message"
      Bytes => "Bytes"
      UInt32 => "UInt32"
      Enum => "Enum"
      SFixed32 => "SFixed32"
      SFixed64 => "SFixed64"
      SInt32 => "SInt32"
      SInt64 => "SInt64"
    },
  )
}

///|
/// The number of the type in `descriptor.proto`.
pub fn FieldType::to_int(self : FieldType) -> Int32 {
  match self {
    Double => 1
    Float => 2
    Int64 => 3
    UInt64 => 4
    Int32 => 5
    Fixed64 => 6
    Fixed32 => 7
    Bool => 8
    String => 9
    Group => 10
    Message => 11
    Bytes => 12
    UInt32 => 13
    Enum => 14
    SFixed32 => 15
    SFixed64 => 16
    SInt32 => 17
    SInt64 => 18
  }
}

///|
/// The type of a number of `descriptor.proto`, or `None` for an unknown one.
pub fn FieldType::from_int(n : Int32) -> FieldType? {
  match n {
    1 => Some(Double)
    2 => Some(Float)
    3 => Some(Int64)
    4 => Some(UInt64)
    5 => Some(Int32)
    6 => Some(Fixed64)
    7 => Some(Fixed32)
    8 => Some(Bool)
    9 => Some(String)
    10 => Some(Group)
    11 => Some(Message)
    12 => Some(Bytes)
    13 => Some(UInt32)
    14 => Some(Enum)
    15 => Some(SFixed32)
    16 => Some(SFixed64)
    17 => Some(SInt32)
    18 => Some(SInt64)
    _ => None
  }
}

///|
/// A set of `.proto` files, as `protoc --descriptor_set_out` and `buf build` write it.
///
/// The message `google.protobuf.FileDescriptorSet`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct FileDescriptorSet {
  file : Array[FileDescriptorProto]
  unknown_fields : Bytes?
}

///|
/// Creates a `FileDescriptorSet`; every field is optional.
pub fn FileDescriptorSet::new(
  file~ : ArrayView[FileDescriptorProto] = [],
  unknown_fields? : Bytes,
) -> FileDescriptorSet {
  { file: file.to_owned(), unknown_fields, }
}

///|
/// A `.proto` file, as compilers describe it.
///
/// The message `google.protobuf.FileDescriptorProto`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct FileDescriptorProto {
  name : String?
  package_ : String?
  dependency : Array[String]
  public_dependency : Array[Int32]
  weak_dependency : Array[Int32]
  message_type : Array[DescriptorProto]
  enum_type : Array[EnumDescriptorProto]
  service : Array[ServiceDescriptorProto]
  extension : Array[FieldDescriptorProto]
  options : FileOptions?
  syntax : String?
  edition : Int32?
  unknown_fields : Bytes?
}

///|
/// Creates a `FileDescriptorProto`; every field is optional.
pub fn FileDescriptorProto::new(
  name? : String,
  package_? : String,
  dependency~ : ArrayView[String] = [],
  public_dependency~ : ArrayView[Int32] = [],
  weak_dependency~ : ArrayView[Int32] = [],
  message_type~ : ArrayView[DescriptorProto] = [],
  enum_type~ : ArrayView[EnumDescriptorProto] = [],
  service~ : ArrayView[ServiceDescriptorProto] = [],
  extension~ : ArrayView[FieldDescriptorProto] = [],
  options? : FileOptions,
  syntax? : String,
  edition? : Int32,
  unknown_fields? : Bytes,
) -> FileDescriptorProto {
  {
    name,
    package_,
    dependency: dependency.to_owned(),
    public_dependency: public_dependency.to_owned(),
    weak_dependency: weak_dependency.to_owned(),
    message_type: message_type.to_owned(),
    enum_type: enum_type.to_owned(),
    service: service.to_owned(),
    extension: extension.to_owned(),
    options,
    syntax,
    edition,
    unknown_fields,
  }
}

///|
/// A message type.
///
/// The message `google.protobuf.DescriptorProto`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct DescriptorProto {
  name : String?
  field : Array[FieldDescriptorProto]
  extension : Array[FieldDescriptorProto]
  nested_type : Array[DescriptorProto]
  enum_type : Array[EnumDescriptorProto]
  extension_range : Array[ExtensionRange]
  oneof_decl : Array[OneofDescriptorProto]
  options : MessageOptions?
  reserved_range : Array[ReservedRange]
  reserved_name : Array[String]
  unknown_fields : Bytes?
}

///|
/// Creates a `DescriptorProto`; every field is optional.
pub fn DescriptorProto::new(
  name? : String,
  field~ : ArrayView[FieldDescriptorProto] = [],
  extension~ : ArrayView[FieldDescriptorProto] = [],
  nested_type~ : ArrayView[DescriptorProto] = [],
  enum_type~ : ArrayView[EnumDescriptorProto] = [],
  extension_range~ : ArrayView[ExtensionRange] = [],
  oneof_decl~ : ArrayView[OneofDescriptorProto] = [],
  options? : MessageOptions,
  reserved_range~ : ArrayView[ReservedRange] = [],
  reserved_name~ : ArrayView[String] = [],
  unknown_fields? : Bytes,
) -> DescriptorProto {
  {
    name,
    field: field.to_owned(),
    extension: extension.to_owned(),
    nested_type: nested_type.to_owned(),
    enum_type: enum_type.to_owned(),
    extension_range: extension_range.to_owned(),
    oneof_decl: oneof_decl.to_owned(),
    options,
    reserved_range: reserved_range.to_owned(),
    reserved_name: reserved_name.to_owned(),
    unknown_fields,
  }
}

///|
/// A range of extension field numbers of a message, `start` inclusive and `end` exclusive.
///
/// The message `google.protobuf.DescriptorProto.ExtensionRange`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct ExtensionRange {
  start : Int32?
  end : Int32?
  unknown_fields : Bytes?
}

///|
/// Creates a `ExtensionRange`; every field is optional.
pub fn ExtensionRange::new(
  start? : Int32,
  end? : Int32,
  unknown_fields? : Bytes,
) -> ExtensionRange {
  { start, end, unknown_fields, }
}

///|
/// A range of reserved field numbers of a message (`start` inclusive, `end` exclusive) or of enum numbers (both inclusive).
///
/// The message `google.protobuf.DescriptorProto.ReservedRange`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct ReservedRange {
  start : Int32?
  end : Int32?
  unknown_fields : Bytes?
}

///|
/// Creates a `ReservedRange`; every field is optional.
pub fn ReservedRange::new(
  start? : Int32,
  end? : Int32,
  unknown_fields? : Bytes,
) -> ReservedRange {
  { start, end, unknown_fields, }
}

///|
/// A field of a message, or an extension.
///
/// The message `google.protobuf.FieldDescriptorProto`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct FieldDescriptorProto {
  name : String?
  number : Int32?
  label : FieldLabel?
  type_ : FieldType?
  type_name : String?
  extendee : String?
  default_value : String?
  oneof_index : Int32?
  json_name : String?
  options : FieldOptions?
  proto3_optional : Bool?
  unknown_fields : Bytes?
}

///|
/// Creates a `FieldDescriptorProto`; every field is optional.
pub fn FieldDescriptorProto::new(
  name? : String,
  number? : Int32,
  label? : FieldLabel,
  type_? : FieldType,
  type_name? : String,
  extendee? : String,
  default_value? : String,
  oneof_index? : Int32,
  json_name? : String,
  options? : FieldOptions,
  proto3_optional? : Bool,
  unknown_fields? : Bytes,
) -> FieldDescriptorProto {
  {
    name,
    number,
    label,
    type_,
    type_name,
    extendee,
    default_value,
    oneof_index,
    json_name,
    options,
    proto3_optional,
    unknown_fields,
  }
}

///|
/// A oneof of a message.
///
/// The message `google.protobuf.OneofDescriptorProto`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct OneofDescriptorProto {
  name : String?
  options : OneofOptions?
  unknown_fields : Bytes?
}

///|
/// Creates a `OneofDescriptorProto`; every field is optional.
pub fn OneofDescriptorProto::new(
  name? : String,
  options? : OneofOptions,
  unknown_fields? : Bytes,
) -> OneofDescriptorProto {
  { name, options, unknown_fields, }
}

///|
/// An enum type.
///
/// The message `google.protobuf.EnumDescriptorProto`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct EnumDescriptorProto {
  name : String?
  value : Array[EnumValueDescriptorProto]
  options : EnumOptions?
  reserved_range : Array[ReservedRange]
  reserved_name : Array[String]
  unknown_fields : Bytes?
}

///|
/// Creates a `EnumDescriptorProto`; every field is optional.
pub fn EnumDescriptorProto::new(
  name? : String,
  value~ : ArrayView[EnumValueDescriptorProto] = [],
  options? : EnumOptions,
  reserved_range~ : ArrayView[ReservedRange] = [],
  reserved_name~ : ArrayView[String] = [],
  unknown_fields? : Bytes,
) -> EnumDescriptorProto {
  {
    name,
    value: value.to_owned(),
    options,
    reserved_range: reserved_range.to_owned(),
    reserved_name: reserved_name.to_owned(),
    unknown_fields,
  }
}

///|
/// A value of an enum.
///
/// The message `google.protobuf.EnumValueDescriptorProto`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct EnumValueDescriptorProto {
  name : String?
  number : Int32?
  options : EnumValueOptions?
  unknown_fields : Bytes?
}

///|
/// Creates a `EnumValueDescriptorProto`; every field is optional.
pub fn EnumValueDescriptorProto::new(
  name? : String,
  number? : Int32,
  options? : EnumValueOptions,
  unknown_fields? : Bytes,
) -> EnumValueDescriptorProto {
  { name, number, options, unknown_fields, }
}

///|
/// A service.
///
/// The message `google.protobuf.ServiceDescriptorProto`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct ServiceDescriptorProto {
  name : String?
  method_ : Array[MethodDescriptorProto]
  options : ServiceOptions?
  unknown_fields : Bytes?
}

///|
/// Creates a `ServiceDescriptorProto`; every field is optional.
pub fn ServiceDescriptorProto::new(
  name? : String,
  method_~ : ArrayView[MethodDescriptorProto] = [],
  options? : ServiceOptions,
  unknown_fields? : Bytes,
) -> ServiceDescriptorProto {
  { name, method_: method_.to_owned(), options, unknown_fields, }
}

///|
/// A method of a service.
///
/// The message `google.protobuf.MethodDescriptorProto`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct MethodDescriptorProto {
  name : String?
  input_type : String?
  output_type : String?
  options : MethodOptions?
  client_streaming : Bool?
  server_streaming : Bool?
  unknown_fields : Bytes?
}

///|
/// Creates a `MethodDescriptorProto`; every field is optional.
pub fn MethodDescriptorProto::new(
  name? : String,
  input_type? : String,
  output_type? : String,
  options? : MethodOptions,
  client_streaming? : Bool,
  server_streaming? : Bool,
  unknown_fields? : Bytes,
) -> MethodDescriptorProto {
  {
    name,
    input_type,
    output_type,
    options,
    client_streaming,
    server_streaming,
    unknown_fields,
  }
}

///|
/// The options of a file that the resolver reads. Other options, such as `java_package`, are kept in `unknown_fields`.
///
/// The message `google.protobuf.FileOptions`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct FileOptions {
  deprecated : Bool?
  features : FeatureSet?
  unknown_fields : Bytes?
}

///|
/// Creates a `FileOptions`; every field is optional.
pub fn FileOptions::new(
  deprecated? : Bool,
  features? : FeatureSet,
  unknown_fields? : Bytes,
) -> FileOptions {
  { deprecated, features, unknown_fields, }
}

///|
/// The options of a message that the resolver reads. Other options are kept in `unknown_fields`.
///
/// The message `google.protobuf.MessageOptions`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct MessageOptions {
  message_set_wire_format : Bool?
  deprecated : Bool?
  map_entry : Bool?
  features : FeatureSet?
  unknown_fields : Bytes?
}

///|
/// Creates a `MessageOptions`; every field is optional.
pub fn MessageOptions::new(
  message_set_wire_format? : Bool,
  deprecated? : Bool,
  map_entry? : Bool,
  features? : FeatureSet,
  unknown_fields? : Bytes,
) -> MessageOptions {
  { message_set_wire_format, deprecated, map_entry, features, unknown_fields, }
}

///|
/// The options of a field that the resolver reads. `jstype` is a `FieldOptions.JSType` number (0 normal, 1 string, 2 number). Other options are kept in `unknown_fields`.
///
/// The message `google.protobuf.FieldOptions`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct FieldOptions {
  packed : Bool?
  deprecated : Bool?
  jstype : Int32?
  features : FeatureSet?
  unknown_fields : Bytes?
}

///|
/// Creates a `FieldOptions`; every field is optional.
pub fn FieldOptions::new(
  packed? : Bool,
  deprecated? : Bool,
  jstype? : Int32,
  features? : FeatureSet,
  unknown_fields? : Bytes,
) -> FieldOptions {
  { packed, deprecated, jstype, features, unknown_fields, }
}

///|
/// The options of a oneof that the resolver reads. Other options are kept in `unknown_fields`.
///
/// The message `google.protobuf.OneofOptions`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct OneofOptions {
  features : FeatureSet?
  unknown_fields : Bytes?
}

///|
/// Creates a `OneofOptions`; every field is optional.
pub fn OneofOptions::new(
  features? : FeatureSet,
  unknown_fields? : Bytes,
) -> OneofOptions {
  { features, unknown_fields, }
}

///|
/// The options of an enum that the resolver reads. Other options are kept in `unknown_fields`.
///
/// The message `google.protobuf.EnumOptions`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct EnumOptions {
  allow_alias : Bool?
  deprecated : Bool?
  features : FeatureSet?
  unknown_fields : Bytes?
}

///|
/// Creates a `EnumOptions`; every field is optional.
pub fn EnumOptions::new(
  allow_alias? : Bool,
  deprecated? : Bool,
  features? : FeatureSet,
  unknown_fields? : Bytes,
) -> EnumOptions {
  { allow_alias, deprecated, features, unknown_fields, }
}

///|
/// The options of an enum value that the resolver reads. Other options are kept in `unknown_fields`.
///
/// The message `google.protobuf.EnumValueOptions`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct EnumValueOptions {
  deprecated : Bool?
  features : FeatureSet?
  unknown_fields : Bytes?
}

///|
/// Creates a `EnumValueOptions`; every field is optional.
pub fn EnumValueOptions::new(
  deprecated? : Bool,
  features? : FeatureSet,
  unknown_fields? : Bytes,
) -> EnumValueOptions {
  { deprecated, features, unknown_fields, }
}

///|
/// The options of a service that the resolver reads. Other options are kept in `unknown_fields`.
///
/// The message `google.protobuf.ServiceOptions`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct ServiceOptions {
  deprecated : Bool?
  features : FeatureSet?
  unknown_fields : Bytes?
}

///|
/// Creates a `ServiceOptions`; every field is optional.
pub fn ServiceOptions::new(
  deprecated? : Bool,
  features? : FeatureSet,
  unknown_fields? : Bytes,
) -> ServiceOptions {
  { deprecated, features, unknown_fields, }
}

///|
/// The options of a method that the resolver reads. `idempotency_level` is a `MethodOptions.IdempotencyLevel` number (0 unknown, 1 no side effects, 2 idempotent). Other options are kept in `unknown_fields`.
///
/// The message `google.protobuf.MethodOptions`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct MethodOptions {
  deprecated : Bool?
  idempotency_level : Int32?
  features : FeatureSet?
  unknown_fields : Bytes?
}

///|
/// Creates a `MethodOptions`; every field is optional.
pub fn MethodOptions::new(
  deprecated? : Bool,
  idempotency_level? : Int32,
  features? : FeatureSet,
  unknown_fields? : Bytes,
) -> MethodOptions {
  { deprecated, idempotency_level, features, unknown_fields, }
}

///|
/// Edition features, each the number of its enum in `descriptor.proto`; `None` or 0 inherits. `field_presence`: 1 explicit, 2 implicit, 3 legacy required. `enum_type`: 1 open, 2 closed. `repeated_field_encoding`: 1 packed, 2 expanded. `utf8_validation`: 2 verify, 3 none. `message_encoding`: 1 length prefixed, 2 delimited. `json_format`: 1 allow, 2 legacy best effort.
///
/// The message `google.protobuf.FeatureSet`. `unknown_fields` holds the encoded fields that
/// this struct does not model, and unknown fields, and is written back.
#derive(Eq, Debug)
pub(all) struct FeatureSet {
  field_presence : Int32?
  enum_type : Int32?
  repeated_field_encoding : Int32?
  utf8_validation : Int32?
  message_encoding : Int32?
  json_format : Int32?
  unknown_fields : Bytes?
}

///|
/// Creates a `FeatureSet`; every field is optional.
pub fn FeatureSet::new(
  field_presence? : Int32,
  enum_type? : Int32,
  repeated_field_encoding? : Int32,
  utf8_validation? : Int32,
  message_encoding? : Int32,
  json_format? : Int32,
  unknown_fields? : Bytes,
) -> FeatureSet {
  {
    field_presence,
    enum_type,
    repeated_field_encoding,
    utf8_validation,
    message_encoding,
    json_format,
    unknown_fields,
  }
}

// -----------------------------------------------------------------------------
// descriptor.proto
// -----------------------------------------------------------------------------

///|
let descriptor_registry_cache : Ref[ProtobufRegistry?] = { val: None, }

///|
/// The registry of the resolved `google/protobuf/descriptor.proto`, whose
/// messages, such as `"google.protobuf.FileDescriptorProto"`, decode and
/// encode the descriptors that protoc, buf, gRPC server reflection and protoc
/// plugins exchange, with every field of them.
pub fn descriptor_registry() -> ProtobufRegistry {
  match descriptor_registry_cache.val {
    Some(registry) => registry
    None => {
      let registry = ProtobufRegistry::make([descriptor_proto_file()]) catch {
        e => abort("descriptor.proto does not resolve: \{e}")
      }
      descriptor_registry_cache.val = Some(registry)
      registry
    }
  }
}

///|
/// The resolved `google/protobuf/descriptor.proto`.
pub fn descriptor_file() -> FileDescriptor {
  descriptor_registry().files[0]
}

///|
fn descriptor_message(name : String) -> MessageDescriptor {
  match descriptor_registry().get_message("google.protobuf." + name) {
    Some(m) => m
    None => abort("descriptor.proto has no message \{name}")
  }
}

///|
fn[T] proto_fail(
  at : String,
  what : String,
  value : ProtobufValue,
) -> T raise ProtobufDescriptorError {
  raise ProtobufDescriptorError(
    message="\{at}: expected \{what}, got \{show(value)}",
  )
}

///|
fn proto_string(
  m : ProtobufMessage,
  name : String,
  at : String,
) -> String? raise ProtobufDescriptorError {
  match m.get(name) {
    None => None
    Some(String(s)) => Some(s)
    Some(v) => proto_fail("\{at}.\{name}", "a string", v)
  }
}

///|
fn proto_int(
  m : ProtobufMessage,
  name : String,
  at : String,
) -> Int32? raise ProtobufDescriptorError {
  match m.get(name) {
    None => None
    Some(Int(n)) | Some(Enum(n)) => Some(n)
    Some(v) => proto_fail("\{at}.\{name}", "an integer", v)
  }
}

///|
fn proto_bool(
  m : ProtobufMessage,
  name : String,
  at : String,
) -> Bool? raise ProtobufDescriptorError {
  match m.get(name) {
    None => None
    Some(Bool(b)) => Some(b)
    Some(v) => proto_fail("\{at}.\{name}", "a boolean", v)
  }
}

///|
fn proto_list(
  m : ProtobufMessage,
  name : String,
  at : String,
) -> Array[ProtobufValue] raise ProtobufDescriptorError {
  match m.get(name) {
    None => []
    Some(List(items)) => items
    Some(v) => proto_fail("\{at}.\{name}", "a list", v)
  }
}

///|
fn proto_strings(
  m : ProtobufMessage,
  name : String,
  at : String,
) -> Array[String] raise ProtobufDescriptorError {
  proto_list(m, name, at).map(v => {
    match v {
      String(s) => s
      _ => proto_fail("\{at}.\{name}", "a string", v)
    }
  })
}

///|
fn proto_ints(
  m : ProtobufMessage,
  name : String,
  at : String,
) -> Array[Int32] raise ProtobufDescriptorError {
  proto_list(m, name, at).map(v => {
    match v {
      Int(n) => n
      _ => proto_fail("\{at}.\{name}", "an integer", v)
    }
  })
}

///|
fn proto_messages(
  m : ProtobufMessage,
  name : String,
  at : String,
) -> Array[ProtobufMessage] raise ProtobufDescriptorError {
  proto_list(m, name, at).map(v => {
    match v {
      Message(m) => m
      _ => proto_fail("\{at}.\{name}", "a message", v)
    }
  })
}

///|
fn proto_message(
  m : ProtobufMessage,
  name : String,
  at : String,
) -> ProtobufMessage? raise ProtobufDescriptorError {
  match m.get(name) {
    None => None
    Some(Message(inner)) => Some(inner)
    Some(v) => proto_fail("\{at}.\{name}", "a message", v)
  }
}

///|
/// The fields of `m` that a struct does not model, and its unknown fields,
/// encoded.
fn proto_rest(
  m : ProtobufMessage,
  d : MessageDescriptor,
  modeled : Array[String],
) -> Bytes? raise ProtobufDescriptorError {
  let rest = ProtobufMessage::new()
  rest.unknown = m.unknown
  for k, v in m.fields {
    if !modeled.contains(k) {
      rest.fields.set(k, v)
    }
  }
  let bytes = rest.encode(d) catch {
    ProtobufMessageError(message~, ..) =>
      raise ProtobufDescriptorError(message="\{d.type_name}: \{message}")
  }
  if bytes.is_empty() {
    None
  } else {
    Some(bytes)
  }
}

///|
/// A message of `d` holding the decoded `unknown_fields` of a struct.
fn proto_base(
  d : MessageDescriptor,
  unknown : Bytes?,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let bytes = match unknown {
    Some(b) => b
    None => b""
  }
  ProtobufMessage::decode(d, bytes) catch {
    ProtobufMessageError(message~, ..) =>
      raise ProtobufDescriptorError(message="\{d.type_name}: \{message}")
  }
}

///|
fn[T] proto_set(
  m : ProtobufMessage,
  name : String,
  value : T?,
  f : (T) -> ProtobufValue raise ProtobufDescriptorError,
) -> Unit raise ProtobufDescriptorError {
  match value {
    Some(v) => m.fields.set(name, f(v))
    None => m.fields.remove(name)
  }
}

///|
fn FileDescriptorSet::from_proto_message(
  m : ProtobufMessage,
) -> FileDescriptorSet raise ProtobufDescriptorError {
  let d = descriptor_message("FileDescriptorSet")
  let at = d.type_name
  {
    file: proto_messages(m, "file", at).map(x => {
      FileDescriptorProto::from_proto_message(x)
    }),
    unknown_fields: proto_rest(m, d, ["file"]),
  }
}

///|
fn FileDescriptorSet::to_proto_message(
  self : FileDescriptorSet,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("FileDescriptorSet")
  let m = proto_base(d, self.unknown_fields)
  m.fields.set("file", List(self.file.map(v => Message(v.to_proto_message()))))
  m
}

///|
fn FileDescriptorProto::from_proto_message(
  m : ProtobufMessage,
) -> FileDescriptorProto raise ProtobufDescriptorError {
  let d = descriptor_message("FileDescriptorProto")
  let at = d.type_name
  {
    name: proto_string(m, "name", at),
    package_: proto_string(m, "package", at),
    dependency: proto_strings(m, "dependency", at),
    public_dependency: proto_ints(m, "public_dependency", at),
    weak_dependency: proto_ints(m, "weak_dependency", at),
    message_type: proto_messages(m, "message_type", at).map(x => {
      DescriptorProto::from_proto_message(x)
    }),
    enum_type: proto_messages(m, "enum_type", at).map(x => {
      EnumDescriptorProto::from_proto_message(x)
    }),
    service: proto_messages(m, "service", at).map(x => {
      ServiceDescriptorProto::from_proto_message(x)
    }),
    extension: proto_messages(m, "extension", at).map(x => {
      FieldDescriptorProto::from_proto_message(x)
    }),
    options: match proto_message(m, "options", at) {
      Some(x) => Some(FileOptions::from_proto_message(x))
      None => None
    },
    syntax: proto_string(m, "syntax", at),
    edition: proto_int(m, "edition", at),
    unknown_fields: proto_rest(m, d, [
      "name", "package", "dependency", "public_dependency", "weak_dependency", "message_type",
      "enum_type", "service", "extension", "options", "syntax", "edition",
    ]),
  }
}

///|
fn FileDescriptorProto::to_proto_message(
  self : FileDescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("FileDescriptorProto")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "name", self.name, v => String(v))
  proto_set(m, "package", self.package_, v => String(v))
  m.fields.set("dependency", List(self.dependency.map(v => String(v))))
  m.fields.set(
    "public_dependency",
    List(self.public_dependency.map(v => Int(v))),
  )
  m.fields.set("weak_dependency", List(self.weak_dependency.map(v => Int(v))))
  m.fields.set(
    "message_type",
    List(self.message_type.map(v => Message(v.to_proto_message()))),
  )
  m.fields.set(
    "enum_type",
    List(self.enum_type.map(v => Message(v.to_proto_message()))),
  )
  m.fields.set(
    "service",
    List(self.service.map(v => Message(v.to_proto_message()))),
  )
  m.fields.set(
    "extension",
    List(self.extension.map(v => Message(v.to_proto_message()))),
  )
  proto_set(m, "options", self.options, v => Message(v.to_proto_message()))
  proto_set(m, "syntax", self.syntax, v => String(v))
  proto_set(m, "edition", self.edition, v => proto_int_value(d, "edition", v))
  m
}

///|
fn DescriptorProto::from_proto_message(
  m : ProtobufMessage,
) -> DescriptorProto raise ProtobufDescriptorError {
  let d = descriptor_message("DescriptorProto")
  let at = d.type_name
  {
    name: proto_string(m, "name", at),
    field: proto_messages(m, "field", at).map(x => {
      FieldDescriptorProto::from_proto_message(x)
    }),
    extension: proto_messages(m, "extension", at).map(x => {
      FieldDescriptorProto::from_proto_message(x)
    }),
    nested_type: proto_messages(m, "nested_type", at).map(x => {
      DescriptorProto::from_proto_message(x)
    }),
    enum_type: proto_messages(m, "enum_type", at).map(x => {
      EnumDescriptorProto::from_proto_message(x)
    }),
    extension_range: proto_messages(m, "extension_range", at).map(x => {
      ExtensionRange::from_proto_message(x)
    }),
    oneof_decl: proto_messages(m, "oneof_decl", at).map(x => {
      OneofDescriptorProto::from_proto_message(x)
    }),
    options: match proto_message(m, "options", at) {
      Some(x) => Some(MessageOptions::from_proto_message(x))
      None => None
    },
    reserved_range: proto_messages(m, "reserved_range", at).map(x => {
      ReservedRange::from_proto_message(
        x,
        range_descriptor(d, "reserved_range"),
      )
    }),
    reserved_name: proto_strings(m, "reserved_name", at),
    unknown_fields: proto_rest(m, d, [
      "name", "field", "extension", "nested_type", "enum_type", "extension_range",
      "oneof_decl", "options", "reserved_range", "reserved_name",
    ]),
  }
}

///|
fn DescriptorProto::to_proto_message(
  self : DescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("DescriptorProto")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "name", self.name, v => String(v))
  m.fields.set(
    "field",
    List(self.field.map(v => Message(v.to_proto_message()))),
  )
  m.fields.set(
    "extension",
    List(self.extension.map(v => Message(v.to_proto_message()))),
  )
  m.fields.set(
    "nested_type",
    List(self.nested_type.map(v => Message(v.to_proto_message()))),
  )
  m.fields.set(
    "enum_type",
    List(self.enum_type.map(v => Message(v.to_proto_message()))),
  )
  m.fields.set(
    "extension_range",
    List(self.extension_range.map(v => Message(v.to_proto_message()))),
  )
  m.fields.set(
    "oneof_decl",
    List(self.oneof_decl.map(v => Message(v.to_proto_message()))),
  )
  proto_set(m, "options", self.options, v => Message(v.to_proto_message()))
  m.fields.set(
    "reserved_range",
    List(
      self.reserved_range.map(v => {
        Message(v.to_proto_message(range_descriptor(d, "reserved_range")))
      }),
    ),
  )
  m.fields.set("reserved_name", List(self.reserved_name.map(v => String(v))))
  m
}

///|
fn ExtensionRange::from_proto_message(
  m : ProtobufMessage,
) -> ExtensionRange raise ProtobufDescriptorError {
  let d = descriptor_message("DescriptorProto.ExtensionRange")
  let at = d.type_name
  {
    start: proto_int(m, "start", at),
    end: proto_int(m, "end", at),
    unknown_fields: proto_rest(m, d, ["start", "end"]),
  }
}

///|
fn ExtensionRange::to_proto_message(
  self : ExtensionRange,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("DescriptorProto.ExtensionRange")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "start", self.start, v => proto_int_value(d, "start", v))
  proto_set(m, "end", self.end, v => proto_int_value(d, "end", v))
  m
}

///|
fn ReservedRange::from_proto_message(
  m : ProtobufMessage,
  d : MessageDescriptor,
) -> ReservedRange raise ProtobufDescriptorError {
  let at = d.type_name
  {
    start: proto_int(m, "start", at),
    end: proto_int(m, "end", at),
    unknown_fields: proto_rest(m, d, ["start", "end"]),
  }
}

///|
fn ReservedRange::to_proto_message(
  self : ReservedRange,
  d : MessageDescriptor,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "start", self.start, v => proto_int_value(d, "start", v))
  proto_set(m, "end", self.end, v => proto_int_value(d, "end", v))
  m
}

///|
fn FieldDescriptorProto::from_proto_message(
  m : ProtobufMessage,
) -> FieldDescriptorProto raise ProtobufDescriptorError {
  let d = descriptor_message("FieldDescriptorProto")
  let at = d.type_name
  {
    name: proto_string(m, "name", at),
    number: proto_int(m, "number", at),
    label: match proto_int(m, "label", at) {
      Some(n) => FieldLabel::from_int(n)
      None => None
    },
    type_: match proto_int(m, "type", at) {
      Some(n) => FieldType::from_int(n)
      None => None
    },
    type_name: proto_string(m, "type_name", at),
    extendee: proto_string(m, "extendee", at),
    default_value: proto_string(m, "default_value", at),
    oneof_index: proto_int(m, "oneof_index", at),
    json_name: proto_string(m, "json_name", at),
    options: match proto_message(m, "options", at) {
      Some(x) => Some(FieldOptions::from_proto_message(x))
      None => None
    },
    proto3_optional: proto_bool(m, "proto3_optional", at),
    unknown_fields: proto_rest(m, d, [
      "name", "number", "label", "type", "type_name", "extendee", "default_value",
      "oneof_index", "json_name", "options", "proto3_optional",
    ]),
  }
}

///|
fn FieldDescriptorProto::to_proto_message(
  self : FieldDescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("FieldDescriptorProto")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "name", self.name, v => String(v))
  proto_set(m, "number", self.number, v => proto_int_value(d, "number", v))
  proto_set(m, "label", self.label, v => Enum(v.to_int()))
  proto_set(m, "type", self.type_, v => Enum(v.to_int()))
  proto_set(m, "type_name", self.type_name, v => String(v))
  proto_set(m, "extendee", self.extendee, v => String(v))
  proto_set(m, "default_value", self.default_value, v => String(v))
  proto_set(m, "oneof_index", self.oneof_index, v => {
    proto_int_value(d, "oneof_index", v)
  })
  proto_set(m, "json_name", self.json_name, v => String(v))
  proto_set(m, "options", self.options, v => Message(v.to_proto_message()))
  proto_set(m, "proto3_optional", self.proto3_optional, v => Bool(v))
  m
}

///|
fn OneofDescriptorProto::from_proto_message(
  m : ProtobufMessage,
) -> OneofDescriptorProto raise ProtobufDescriptorError {
  let d = descriptor_message("OneofDescriptorProto")
  let at = d.type_name
  {
    name: proto_string(m, "name", at),
    options: match proto_message(m, "options", at) {
      Some(x) => Some(OneofOptions::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, ["name", "options"]),
  }
}

///|
fn OneofDescriptorProto::to_proto_message(
  self : OneofDescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("OneofDescriptorProto")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "name", self.name, v => String(v))
  proto_set(m, "options", self.options, v => Message(v.to_proto_message()))
  m
}

///|
fn EnumDescriptorProto::from_proto_message(
  m : ProtobufMessage,
) -> EnumDescriptorProto raise ProtobufDescriptorError {
  let d = descriptor_message("EnumDescriptorProto")
  let at = d.type_name
  {
    name: proto_string(m, "name", at),
    value: proto_messages(m, "value", at).map(x => {
      EnumValueDescriptorProto::from_proto_message(x)
    }),
    options: match proto_message(m, "options", at) {
      Some(x) => Some(EnumOptions::from_proto_message(x))
      None => None
    },
    reserved_range: proto_messages(m, "reserved_range", at).map(x => {
      ReservedRange::from_proto_message(
        x,
        range_descriptor(d, "reserved_range"),
      )
    }),
    reserved_name: proto_strings(m, "reserved_name", at),
    unknown_fields: proto_rest(m, d, [
      "name", "value", "options", "reserved_range", "reserved_name",
    ]),
  }
}

///|
fn EnumDescriptorProto::to_proto_message(
  self : EnumDescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("EnumDescriptorProto")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "name", self.name, v => String(v))
  m.fields.set(
    "value",
    List(self.value.map(v => Message(v.to_proto_message()))),
  )
  proto_set(m, "options", self.options, v => Message(v.to_proto_message()))
  m.fields.set(
    "reserved_range",
    List(
      self.reserved_range.map(v => {
        Message(v.to_proto_message(range_descriptor(d, "reserved_range")))
      }),
    ),
  )
  m.fields.set("reserved_name", List(self.reserved_name.map(v => String(v))))
  m
}

///|
fn EnumValueDescriptorProto::from_proto_message(
  m : ProtobufMessage,
) -> EnumValueDescriptorProto raise ProtobufDescriptorError {
  let d = descriptor_message("EnumValueDescriptorProto")
  let at = d.type_name
  {
    name: proto_string(m, "name", at),
    number: proto_int(m, "number", at),
    options: match proto_message(m, "options", at) {
      Some(x) => Some(EnumValueOptions::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, ["name", "number", "options"]),
  }
}

///|
fn EnumValueDescriptorProto::to_proto_message(
  self : EnumValueDescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("EnumValueDescriptorProto")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "name", self.name, v => String(v))
  proto_set(m, "number", self.number, v => proto_int_value(d, "number", v))
  proto_set(m, "options", self.options, v => Message(v.to_proto_message()))
  m
}

///|
fn ServiceDescriptorProto::from_proto_message(
  m : ProtobufMessage,
) -> ServiceDescriptorProto raise ProtobufDescriptorError {
  let d = descriptor_message("ServiceDescriptorProto")
  let at = d.type_name
  {
    name: proto_string(m, "name", at),
    method_: proto_messages(m, "method", at).map(x => {
      MethodDescriptorProto::from_proto_message(x)
    }),
    options: match proto_message(m, "options", at) {
      Some(x) => Some(ServiceOptions::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, ["name", "method", "options"]),
  }
}

///|
fn ServiceDescriptorProto::to_proto_message(
  self : ServiceDescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("ServiceDescriptorProto")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "name", self.name, v => String(v))
  m.fields.set(
    "method",
    List(self.method_.map(v => Message(v.to_proto_message()))),
  )
  proto_set(m, "options", self.options, v => Message(v.to_proto_message()))
  m
}

///|
fn MethodDescriptorProto::from_proto_message(
  m : ProtobufMessage,
) -> MethodDescriptorProto raise ProtobufDescriptorError {
  let d = descriptor_message("MethodDescriptorProto")
  let at = d.type_name
  {
    name: proto_string(m, "name", at),
    input_type: proto_string(m, "input_type", at),
    output_type: proto_string(m, "output_type", at),
    options: match proto_message(m, "options", at) {
      Some(x) => Some(MethodOptions::from_proto_message(x))
      None => None
    },
    client_streaming: proto_bool(m, "client_streaming", at),
    server_streaming: proto_bool(m, "server_streaming", at),
    unknown_fields: proto_rest(m, d, [
      "name", "input_type", "output_type", "options", "client_streaming", "server_streaming",
    ]),
  }
}

///|
fn MethodDescriptorProto::to_proto_message(
  self : MethodDescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("MethodDescriptorProto")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "name", self.name, v => String(v))
  proto_set(m, "input_type", self.input_type, v => String(v))
  proto_set(m, "output_type", self.output_type, v => String(v))
  proto_set(m, "options", self.options, v => Message(v.to_proto_message()))
  proto_set(m, "client_streaming", self.client_streaming, v => Bool(v))
  proto_set(m, "server_streaming", self.server_streaming, v => Bool(v))
  m
}

///|
fn FileOptions::from_proto_message(
  m : ProtobufMessage,
) -> FileOptions raise ProtobufDescriptorError {
  let d = descriptor_message("FileOptions")
  let at = d.type_name
  {
    deprecated: proto_bool(m, "deprecated", at),
    features: match proto_message(m, "features", at) {
      Some(x) => Some(FeatureSet::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, ["deprecated", "features"]),
  }
}

///|
fn FileOptions::to_proto_message(
  self : FileOptions,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("FileOptions")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "deprecated", self.deprecated, v => Bool(v))
  proto_set(m, "features", self.features, v => Message(v.to_proto_message()))
  m
}

///|
fn MessageOptions::from_proto_message(
  m : ProtobufMessage,
) -> MessageOptions raise ProtobufDescriptorError {
  let d = descriptor_message("MessageOptions")
  let at = d.type_name
  {
    message_set_wire_format: proto_bool(m, "message_set_wire_format", at),
    deprecated: proto_bool(m, "deprecated", at),
    map_entry: proto_bool(m, "map_entry", at),
    features: match proto_message(m, "features", at) {
      Some(x) => Some(FeatureSet::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, [
      "message_set_wire_format", "deprecated", "map_entry", "features",
    ]),
  }
}

///|
fn MessageOptions::to_proto_message(
  self : MessageOptions,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("MessageOptions")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "message_set_wire_format", self.message_set_wire_format, v => {
    Bool(v)
  })
  proto_set(m, "deprecated", self.deprecated, v => Bool(v))
  proto_set(m, "map_entry", self.map_entry, v => Bool(v))
  proto_set(m, "features", self.features, v => Message(v.to_proto_message()))
  m
}

///|
fn FieldOptions::from_proto_message(
  m : ProtobufMessage,
) -> FieldOptions raise ProtobufDescriptorError {
  let d = descriptor_message("FieldOptions")
  let at = d.type_name
  {
    packed: proto_bool(m, "packed", at),
    deprecated: proto_bool(m, "deprecated", at),
    jstype: proto_int(m, "jstype", at),
    features: match proto_message(m, "features", at) {
      Some(x) => Some(FeatureSet::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, [
      "packed", "deprecated", "jstype", "features",
    ]),
  }
}

///|
fn FieldOptions::to_proto_message(
  self : FieldOptions,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("FieldOptions")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "packed", self.packed, v => Bool(v))
  proto_set(m, "deprecated", self.deprecated, v => Bool(v))
  proto_set(m, "jstype", self.jstype, v => proto_int_value(d, "jstype", v))
  proto_set(m, "features", self.features, v => Message(v.to_proto_message()))
  m
}

///|
fn OneofOptions::from_proto_message(
  m : ProtobufMessage,
) -> OneofOptions raise ProtobufDescriptorError {
  let d = descriptor_message("OneofOptions")
  let at = d.type_name
  {
    features: match proto_message(m, "features", at) {
      Some(x) => Some(FeatureSet::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, ["features"]),
  }
}

///|
fn OneofOptions::to_proto_message(
  self : OneofOptions,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("OneofOptions")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "features", self.features, v => Message(v.to_proto_message()))
  m
}

///|
fn EnumOptions::from_proto_message(
  m : ProtobufMessage,
) -> EnumOptions raise ProtobufDescriptorError {
  let d = descriptor_message("EnumOptions")
  let at = d.type_name
  {
    allow_alias: proto_bool(m, "allow_alias", at),
    deprecated: proto_bool(m, "deprecated", at),
    features: match proto_message(m, "features", at) {
      Some(x) => Some(FeatureSet::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, ["allow_alias", "deprecated", "features"]),
  }
}

///|
fn EnumOptions::to_proto_message(
  self : EnumOptions,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("EnumOptions")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "allow_alias", self.allow_alias, v => Bool(v))
  proto_set(m, "deprecated", self.deprecated, v => Bool(v))
  proto_set(m, "features", self.features, v => Message(v.to_proto_message()))
  m
}

///|
fn EnumValueOptions::from_proto_message(
  m : ProtobufMessage,
) -> EnumValueOptions raise ProtobufDescriptorError {
  let d = descriptor_message("EnumValueOptions")
  let at = d.type_name
  {
    deprecated: proto_bool(m, "deprecated", at),
    features: match proto_message(m, "features", at) {
      Some(x) => Some(FeatureSet::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, ["deprecated", "features"]),
  }
}

///|
fn EnumValueOptions::to_proto_message(
  self : EnumValueOptions,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("EnumValueOptions")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "deprecated", self.deprecated, v => Bool(v))
  proto_set(m, "features", self.features, v => Message(v.to_proto_message()))
  m
}

///|
fn ServiceOptions::from_proto_message(
  m : ProtobufMessage,
) -> ServiceOptions raise ProtobufDescriptorError {
  let d = descriptor_message("ServiceOptions")
  let at = d.type_name
  {
    deprecated: proto_bool(m, "deprecated", at),
    features: match proto_message(m, "features", at) {
      Some(x) => Some(FeatureSet::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, ["deprecated", "features"]),
  }
}

///|
fn ServiceOptions::to_proto_message(
  self : ServiceOptions,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("ServiceOptions")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "deprecated", self.deprecated, v => Bool(v))
  proto_set(m, "features", self.features, v => Message(v.to_proto_message()))
  m
}

///|
fn MethodOptions::from_proto_message(
  m : ProtobufMessage,
) -> MethodOptions raise ProtobufDescriptorError {
  let d = descriptor_message("MethodOptions")
  let at = d.type_name
  {
    deprecated: proto_bool(m, "deprecated", at),
    idempotency_level: proto_int(m, "idempotency_level", at),
    features: match proto_message(m, "features", at) {
      Some(x) => Some(FeatureSet::from_proto_message(x))
      None => None
    },
    unknown_fields: proto_rest(m, d, [
      "deprecated", "idempotency_level", "features",
    ]),
  }
}

///|
fn MethodOptions::to_proto_message(
  self : MethodOptions,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("MethodOptions")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "deprecated", self.deprecated, v => Bool(v))
  proto_set(m, "idempotency_level", self.idempotency_level, v => {
    proto_int_value(d, "idempotency_level", v)
  })
  proto_set(m, "features", self.features, v => Message(v.to_proto_message()))
  m
}

///|
fn FeatureSet::from_proto_message(
  m : ProtobufMessage,
) -> FeatureSet raise ProtobufDescriptorError {
  let d = descriptor_message("FeatureSet")
  let at = d.type_name
  {
    field_presence: proto_int(m, "field_presence", at),
    enum_type: proto_int(m, "enum_type", at),
    repeated_field_encoding: proto_int(m, "repeated_field_encoding", at),
    utf8_validation: proto_int(m, "utf8_validation", at),
    message_encoding: proto_int(m, "message_encoding", at),
    json_format: proto_int(m, "json_format", at),
    unknown_fields: proto_rest(m, d, [
      "field_presence", "enum_type", "repeated_field_encoding", "utf8_validation",
      "message_encoding", "json_format",
    ]),
  }
}

///|
fn FeatureSet::to_proto_message(
  self : FeatureSet,
) -> ProtobufMessage raise ProtobufDescriptorError {
  let d = descriptor_message("FeatureSet")
  let m = proto_base(d, self.unknown_fields)
  proto_set(m, "field_presence", self.field_presence, v => {
    proto_int_value(d, "field_presence", v)
  })
  proto_set(m, "enum_type", self.enum_type, v => {
    proto_int_value(d, "enum_type", v)
  })
  proto_set(m, "repeated_field_encoding", self.repeated_field_encoding, v => {
    proto_int_value(d, "repeated_field_encoding", v)
  })
  proto_set(m, "utf8_validation", self.utf8_validation, v => {
    proto_int_value(d, "utf8_validation", v)
  })
  proto_set(m, "message_encoding", self.message_encoding, v => {
    proto_int_value(d, "message_encoding", v)
  })
  proto_set(m, "json_format", self.json_format, v => {
    proto_int_value(d, "json_format", v)
  })
  m
}

///|
/// The message type of the reserved ranges of messages or enums.
fn range_descriptor(d : MessageDescriptor, name : String) -> MessageDescriptor {
  match d.field(name) {
    Some({ value_type: Message(m, ..), .. }) => m
    _ =>
      abort("descriptor.proto: \{d.type_name}.\{name} is not a message field")
  }
}

///|
/// An integer of field `name` of `d`: an `Enum` for an enum field.
fn proto_int_value(
  d : MessageDescriptor,
  name : String,
  n : Int32,
) -> ProtobufValue {
  match d.field(name) {
    Some({ value_type: Enum(_), .. }) => Enum(n)
    _ => Int(n)
  }
}

///|
/// Converts a `google.protobuf.FileDescriptorProto` message value, as
/// `ProtobufMessage::decode` returns it with `FileDescriptorProto::descriptor`,
/// to a `FileDescriptorProto`. Fields it does not model go to `unknown_fields`.
pub fn FileDescriptorProto::from_message(
  m : ProtobufMessage,
) -> FileDescriptorProto raise ProtobufDescriptorError {
  FileDescriptorProto::from_proto_message(m)
}

///|
/// Converts a `FileDescriptorProto` to a `google.protobuf.FileDescriptorProto`
/// message value, with its `unknown_fields` decoded back into fields.
pub fn FileDescriptorProto::to_message(
  self : FileDescriptorProto,
) -> ProtobufMessage raise ProtobufDescriptorError {
  self.to_proto_message()
}

///|
/// The message descriptor of `google.protobuf.FileDescriptorProto`.
pub fn FileDescriptorProto::descriptor() -> MessageDescriptor {
  descriptor_message("FileDescriptorProto")
}

///|
/// Decodes the binary encoding of a `google.protobuf.FileDescriptorProto`.
pub fn FileDescriptorProto::decode(
  bytes : BytesView,
) -> FileDescriptorProto raise ProtobufDescriptorError {
  let m = ProtobufMessage::decode(FileDescriptorProto::descriptor(), bytes) catch {
    ProtobufMessageError(message~, ..) =>
      raise ProtobufDescriptorError(message~)
  }
  FileDescriptorProto::from_proto_message(m)
}

///|
/// Encodes a `FileDescriptorProto` in the binary format, fields in
/// field-number order.
pub fn FileDescriptorProto::encode(
  self : FileDescriptorProto,
) -> Bytes raise ProtobufDescriptorError {
  let m = self.to_proto_message()
  m.encode(FileDescriptorProto::descriptor()) catch {
    ProtobufMessageError(message~, ..) =>
      raise ProtobufDescriptorError(message~)
  }
}

///|
/// Converts a `google.protobuf.FileDescriptorSet` message value to a
/// `FileDescriptorSet`.
pub fn FileDescriptorSet::from_message(
  m : ProtobufMessage,
) -> FileDescriptorSet raise ProtobufDescriptorError {
  FileDescriptorSet::from_proto_message(m)
}

///|
/// Converts a `FileDescriptorSet` to a `google.protobuf.FileDescriptorSet`
/// message value.
pub fn FileDescriptorSet::to_message(
  self : FileDescriptorSet,
) -> ProtobufMessage raise ProtobufDescriptorError {
  self.to_proto_message()
}

///|
/// The message descriptor of `google.protobuf.FileDescriptorSet`.
pub fn FileDescriptorSet::descriptor() -> MessageDescriptor {
  descriptor_message("FileDescriptorSet")
}

///|
/// Decodes a `FileDescriptorSet`, as `protoc --descriptor_set_out` and
/// `buf build` write it.
pub fn FileDescriptorSet::decode(
  bytes : BytesView,
) -> FileDescriptorSet raise ProtobufDescriptorError {
  let m = ProtobufMessage::decode(FileDescriptorSet::descriptor(), bytes) catch {
    ProtobufMessageError(message~, ..) =>
      raise ProtobufDescriptorError(message~)
  }
  FileDescriptorSet::from_proto_message(m)
}

///|
/// Encodes a `FileDescriptorSet` in the binary format.
pub fn FileDescriptorSet::encode(
  self : FileDescriptorSet,
) -> Bytes raise ProtobufDescriptorError {
  let m = self.to_proto_message()
  m.encode(FileDescriptorSet::descriptor()) catch {
    ProtobufMessageError(message~, ..) =>
      raise ProtobufDescriptorError(message~)
  }
}

///|
/// Decodes a `FileDescriptorSet`, as `protoc --descriptor_set_out` and
/// `buf build` write it, and resolves its files into a `ProtobufRegistry`.
pub fn ProtobufRegistry::from_file_descriptor_set(
  bytes : BytesView,
) -> ProtobufRegistry raise ProtobufDescriptorError {
  ProtobufRegistry::make(FileDescriptorSet::decode(bytes).file)
}
