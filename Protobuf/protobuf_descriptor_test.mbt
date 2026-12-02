///|
test "golden descriptor set resolves like Effect" {
  assert_eq(describe_registry(golden_registry()), golden_descriptor_oracle())
}

///|
test "descriptor.proto encodes to Effect's bytes" {
  let bytes = effect_descriptor_proto_bytes()
  let file = @Protobuf.descriptor_file()
  assert_eq(file.name, "google/protobuf/descriptor.proto")
  assert_eq(file.package_, "google.protobuf")
  assert_eq(file.proto.encode(), bytes)
  // And back: Effect's bytes decode to the bootstrap descriptor.
  let decoded = @Protobuf.FileDescriptorProto::decode(bytes)
  assert_true(decoded == file.proto)
  // The dynamic codec round-trips them, with every field of descriptor.proto.
  let d = @Protobuf.FileDescriptorProto::descriptor()
  let m = @Protobuf.ProtobufMessage::decode(d, bytes)
  assert_eq(m.encode(d), bytes)
  assert_eq(m.unknown_fields(), None)
}

///|
test "descriptor registry finds descriptor.proto types" {
  let reg = @Protobuf.descriptor_registry()
  let field = reg.get_message("google.protobuf.FieldDescriptorProto").unwrap()
  assert_eq(field.fields.length(), 11)
  let label = reg
    .get_enum("google.protobuf.FieldDescriptorProto.Label")
    .unwrap()
  assert_false(label.open)
  assert_eq(label.values.map(v => v.number), [1, 3, 2])
  let ext_range = reg.get_message(
    "google.protobuf.DescriptorProto.ExtensionRange",
  )
  assert_true(ext_range is Some(_))
  inspect(
    @Protobuf.FileDescriptorSet::descriptor(),
    content="MessageDescriptor(google.protobuf.FileDescriptorSet)",
  )
}

///|
test "file descriptor set round-trips" {
  let bytes = golden_set_bytes()
  let set = @Protobuf.FileDescriptorSet::decode(bytes)
  assert_eq(set.file.length(), 4)
  assert_eq(set.encode(), bytes)
  let m = set.to_message()
  let again = @Protobuf.FileDescriptorSet::from_message(m)
  assert_true(again == set)
}

///|
fn proto3_file(
  name : String,
  messages : Array[@Protobuf.DescriptorProto],
  dependency~ : Array[String] = [],
) -> @Protobuf.FileDescriptorProto {
  @Protobuf.FileDescriptorProto::new(
    name~,
    syntax="proto3",
    message_type=messages,
    dependency~,
  )
}

///|
fn int32_field(
  name : String,
  number : Int32,
  oneof_index? : Int32,
) -> @Protobuf.FieldDescriptorProto {
  @Protobuf.FieldDescriptorProto::new(
    name~,
    number~,
    label=Optional,
    type_=Int32,
    oneof_index?,
  )
}

///|
fn resolve_error(files : Array[@Protobuf.FileDescriptorProto]) -> String {
  match (Ok(@Protobuf.ProtobufRegistry::make(files)) catch { e => Err(e) }) {
    Ok(_) => "ok"
    Err(@Protobuf.ProtobufDescriptorError(message~)) => message
  }
}

///|
test "point example from Effect" {
  // message Point { int32 x = 1; int32 y = 2; }
  let reg = @Protobuf.ProtobufRegistry::make([
    proto3_file("point.proto", [
      @Protobuf.DescriptorProto::new(name="Point", field=[
        int32_field("x", 1),
        int32_field("y", 2),
      ]),
    ]),
  ])
  let point = reg.get_message("Point").unwrap()
  assert_true(point.fields[0].kind is Singular(Implicit))
  let bytes = @Protobuf.ProtobufMessage::of([("x", Int(3)), ("y", Int(-1))]).encode(
    point,
  )
  assert_eq(to_hex(bytes), "080310ffffffffffffffffff01")
  let decoded = @Protobuf.ProtobufMessage::decode(point, bytes)
  assert_eq(decoded.get("x"), Some(Int(3)))
  assert_eq(decoded.get("y"), Some(Int(-1)))
  assert_eq(decoded.size(), 2)
}

///|
test "resolution errors" {
  let point = @Protobuf.DescriptorProto::new(name="P", field=[
    int32_field("x", 1),
  ])
  assert_eq(
    resolve_error([proto3_file("a.proto", [point]), proto3_file("a.proto", [])]),
    "a.proto: the file is given twice",
  )
  assert_eq(
    resolve_error([proto3_file("a.proto", [point], dependency=["b.proto"])]),
    "a.proto imports b.proto, which is missing",
  )
  assert_eq(
    resolve_error([
      proto3_file("a.proto", [], dependency=["b.proto"]),
      proto3_file("b.proto", [], dependency=["a.proto"]),
    ]),
    "a.proto is part of an import cycle",
  )
  assert_eq(
    resolve_error([proto3_file("a.proto", [point, point])]),
    "P is defined twice",
  )
  assert_eq(
    resolve_error([
      proto3_file("a.proto", [
        @Protobuf.DescriptorProto::new(name="Q", field=[
          int32_field("x", 1),
          int32_field("y", 1),
        ]),
      ]),
    ]),
    "Q: field number 1 is defined twice",
  )
  assert_eq(
    resolve_error([
      proto3_file("a.proto", [
        @Protobuf.DescriptorProto::new(name="Q", field=[int32_field("x", 0)]),
      ]),
    ]),
    "Q.x: expected a field number from 1 through 536870911",
  )
  assert_eq(
    resolve_error([
      proto3_file("a.proto", [
        @Protobuf.DescriptorProto::new(name="Q", field=[
          int32_field("x", 536870912),
        ]),
      ]),
    ]),
    "Q.x: expected a field number from 1 through 536870911",
  )
  assert_eq(
    resolve_error([
      proto3_file("a.proto", [
        @Protobuf.DescriptorProto::new(name="Q", field=[
          @Protobuf.FieldDescriptorProto::new(
            name="m",
            number=1,
            label=Optional,
            type_=Message,
            type_name="Missing",
          ),
        ]),
      ]),
    ]),
    "Q.m: expected a fully qualified type name, got Missing",
  )
  assert_eq(
    resolve_error([
      proto3_file("a.proto", [
        @Protobuf.DescriptorProto::new(name="Q", field=[
          @Protobuf.FieldDescriptorProto::new(
            name="m",
            number=1,
            label=Optional,
            type_=Message,
            type_name=".Missing",
          ),
        ]),
      ]),
    ]),
    "Q.m: message Missing is not defined",
  )
  assert_eq(
    resolve_error([
      proto3_file("a.proto", [
        @Protobuf.DescriptorProto::new(name="Q", field=[
          int32_field("x", 1, oneof_index=3),
        ]),
      ]),
    ]),
    "Q.x: invalid oneof index 3",
  )
  assert_eq(
    resolve_error([
      @Protobuf.FileDescriptorProto::new(
        name="e.proto",
        syntax="editions",
        edition=1003,
      ),
    ]),
    "e.proto: edition 1003 is not supported",
  )
  assert_eq(
    resolve_error([
      @Protobuf.FileDescriptorProto::new(name="e.proto", syntax="proto4"),
    ]),
    "e.proto: syntax proto4 is not supported",
  )
  assert_eq(
    resolve_error([
      @Protobuf.FileDescriptorProto::new(name="e.proto", enum_type=[
        @Protobuf.EnumDescriptorProto::new(name="E"),
      ]),
    ]),
    "E: an enum without values",
  )
  // A map with a double key.
  assert_eq(
    resolve_error([
      proto3_file("a.proto", [
        @Protobuf.DescriptorProto::new(
          name="Q",
          field=[
            @Protobuf.FieldDescriptorProto::new(
              name="m",
              number=1,
              label=Repeated,
              type_=Message,
              type_name=".Q.MEntry",
            ),
          ],
          nested_type=[
            @Protobuf.DescriptorProto::new(
              name="MEntry",
              field=[
                @Protobuf.FieldDescriptorProto::new(
                  name="key",
                  number=1,
                  label=Optional,
                  type_=Double,
                ),
                int32_field("value", 2),
              ],
              options=@Protobuf.MessageOptions::new(map_entry=true),
            ),
          ],
        ),
      ]),
    ]),
    "Q.m: expected a string, boolean or integer map key",
  )
}

///|
test "registry lookups" {
  let reg = golden_registry()
  assert_true(reg.get_file("golden.proto") is Some(_))
  assert_true(reg.get_file("nope.proto") is None)
  // Map entries are not messages of the registry.
  assert_true(reg.get_message("golden.Maps.CountsEntry") is None)
  assert_true(reg.get_enum("golden.Color") is Some(_))
  assert_true(reg.get_service("golden.Greeter") is Some(_))
  let ext = reg.find_extension("legacy.Req", 101).unwrap()
  assert_eq(ext.type_name, "legacy.ext_tags")
  assert_true(reg.get_extension("legacy.MSetItem.item") is Some(_))
  let scalars = reg.get_message("golden.Scalars").unwrap()
  assert_eq(scalars.field("s32").map(f => f.number), Some(14))
  assert_eq(scalars.field_by_number(16).map(f => f.name), Some("color"))
  let color = reg.get_enum("golden.Color").unwrap()
  assert_eq(color.value(2).map(v => v.name), Some("GREEN"))
  inspect(scalars.fields[0], content="FieldDescriptor(golden.Scalars.d = 1)")
  inspect(
    reg,
    content="ProtobufRegistry(dep.proto, golden.proto, legacy.proto, ed2023.proto)",
  )
}
