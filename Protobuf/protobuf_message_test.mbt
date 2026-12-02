///|
fn m(
  fields : Array[(String, @Protobuf.ProtobufValue)],
) -> @Protobuf.ProtobufMessage {
  @Protobuf.ProtobufMessage::of(fields)
}

///|
test "encode errors match Effect" {
  let scalars = golden_message("golden.Scalars")
  assert_encode_error(
    scalars,
    m([("i32", Int64(2147483648L))]),
    "i32: Expected an integer for an int32, got 2147483648",
  )
  assert_encode_error(
    scalars,
    m([("u32", Int(-1))]),
    "u32: Expected a non-negative integer for a uint32, got -1",
  )
  assert_encode_error(
    scalars,
    m([("u64", Int64(-1L))]),
    "u64: Expected a uint64 in range, got -1",
  )
  assert_encode_error(
    scalars,
    m([("i64", UInt64(9223372036854775808UL))]),
    "i64: Expected an int64 in range, got 9223372036854775808",
  )
  assert_encode_error(
    scalars,
    m([("i64", String("99999999999999999999"))]),
    "i64: Expected an int64 in range, got \"99999999999999999999\"",
  )
  assert_encode_error(
    scalars,
    m([("i64", String("1.5"))]),
    "i64: Expected an integer or decimal string for an int64, got \"1.5\"",
  )
  assert_encode_error(
    scalars,
    m([("s", Int(5))]),
    "s: Expected a string, got 5",
  )
  assert_encode_error(
    scalars,
    m([("f", Double(1.0e39))]),
    "f: Expected a number in the range of a float, got 1e+39",
  )
  assert_encode_error(
    golden_message("golden.Repeated"),
    m([("packed_i32", List([Int(1), Int(2), Int64(2147483648L)]))]),
    "packed_i32[2]: Expected an integer for an int32, got 2147483648",
  )
  assert_encode_error(
    golden_message("golden.Oneofs"),
    m([("choice", Oneof("nope", Int(1)))]),
    "choice: Expected a case of oneof choice, got \"nope\"",
  )
  let maps = golden_message("golden.Maps")
  assert_encode_error(
    maps,
    m([("flags", Map({ "maybe": String("x") }))]),
    "flags.maybe: Expected a boolean key, got \"maybe\"",
  )
  assert_encode_error(
    maps,
    m([("by_id", Map({ "1.5": Message(m([("name", String("x"))])) }))]),
    "by_id[\"1.5\"]: Expected an integer key for an int64, got \"1.5\"",
  )
  assert_encode_error(
    maps,
    m([("counts", Map({ "a b": String("x") }))]),
    "counts[\"a b\"]: Expected an integer for an int32, got \"x\"",
  )
  let req = golden_message("legacy.Req")
  assert_encode_error(
    req,
    m([("id", Int(1)), ("kind", Enum(7))]),
    "kind: Expected a value of legacy.Kind, got 7",
  )
  assert_encode_error(
    req,
    m([("label", String("x"))]),
    "id: Expected a value for required field id",
  )
  assert_encode_error(
    golden_message("legacy.Container"),
    m([
      (
        "reqs",
        List([
          Message(m([("id", Int(1))])),
          Message(m([("label", String("y"))])),
        ]),
      ),
    ]),
    "reqs[1].id: Expected a value for required field id",
  )
  assert_encode_error(
    golden_message("golden.Nested"),
    m([("child", Int(1))]),
    "child: Expected a message for golden.Nested, got 1",
  )
}

///|
test "encoding accepts lossless integer variants" {
  let scalars = golden_message("golden.Scalars")
  let a = m([
    ("i64", String("-9007199254740993")),
    ("u64", UInt(7)),
    ("i32", Int64(-5L)),
    ("u32", UInt64(4294967295UL)),
    ("f", Double(0.5)),
    ("color", Int(2)),
  ]).encode(scalars)
  let b = m([
    ("i64", Int64(-9007199254740993L)),
    ("u64", UInt64(7UL)),
    ("i32", Int(-5)),
    ("u32", UInt(4294967295U)),
    ("f", Float(Float::from_double(0.5))),
    ("color", Enum(2)),
  ]).encode(scalars)
  assert_eq(a, b)
  // Implicit zero values are not written, but -0.0 is.
  assert_eq(
    m([("i32", Int(0)), ("s", String("")), ("d", Double(0.0))]).encode(scalars),
    b"",
  )
  assert_eq(
    to_hex(m([("d", Double(-0.0))]).encode(scalars)),
    "090000000000000080",
  )
}

///|
test "unknown fields are kept, optional, and written last" {
  let scalars = golden_message("golden.Scalars")
  let bytes = hex(["4a0173f80605"])
  let decoded = @Protobuf.ProtobufMessage::decode(scalars, bytes)
  assert_eq(decoded.unknown_fields(), Some(b"\xf8\x06\x05"))
  assert_eq(decoded.encode(scalars), bytes)
  assert_eq(
    to_hex(decoded.encode(scalars, write_unknown_fields=false)),
    "4a0173",
  )
  let dropped = @Protobuf.ProtobufMessage::decode(
    scalars,
    bytes,
    read_unknown_fields=false,
  )
  assert_eq(dropped.unknown_fields(), None)
  // Decoded bytes are owned copies.
  let mut copy = decoded.copy()
  copy.set_unknown_fields(None)
  assert_true(decoded.unknown_fields() is Some(_))
  copy = copy.copy()
  copy.remove("s")
  assert_true(decoded.contains("s"))
}

///|
test "max_depth bounds nested messages and groups" {
  let nested = golden_message("golden.Nested")
  // child { child { child {} } }: depth 3.
  let bytes = hex(["1a041a021a00"])
  ignore(@Protobuf.ProtobufMessage::decode(nested, bytes, max_depth=3))
  match
    (Ok(@Protobuf.ProtobufMessage::decode(nested, bytes, max_depth=2)) catch {
      e => Err(e)
    }) {
    Err(@Protobuf.ProtobufMessageError(message~, path~)) => {
      assert_eq(
        message, "child.child.child: Expected messages nested at most 2 deep",
      )
      assert_eq(path, [Key("child"), Key("child"), Key("child")])
    }
    Ok(_) => fail("expected a depth error")
  }
  // The default depth stops a deep chain without exhausting the stack.
  let w = @Protobuf.ProtobufWriter::make()
  for _ in 0..<150 {
    w.tag(3, Len)
    w.fork()
  }
  for _ in 0..<150 {
    w.join()
  }
  let deep = w.finish()
  let error = try {
    ignore(@Protobuf.ProtobufMessage::decode(nested, deep))
    ""
  } catch {
    @Protobuf.ProtobufMessageError(message~, ..) => message
  }
  assert_true(error.has_suffix("Expected messages nested at most 100 deep"))
  // Encoding is bounded too.
  let mut value = m([])
  for _ in 0..<5 {
    value = m([("child", Message(value))])
  }
  let error = try {
    ignore(value.encode(nested, max_depth=3))
    ""
  } catch {
    @Protobuf.ProtobufMessageError(message~, ..) => message
  }
  assert_eq(
    error, "child.child.child.child: Expected messages nested at most 3 deep",
  )
  // A negative depth is an error.
  let error = try {
    ignore(@Protobuf.ProtobufMessage::decode(nested, b"", max_depth=-1))
    ""
  } catch {
    @Protobuf.ProtobufMessageError(message~, ..) => message
  }
  assert_eq(error, "Expected max_depth to be a non-negative integer")
}

///|
test "extensions match Effect's vectors" {
  let reg = golden_registry()
  let vectors = golden_extension_vectors()
  let req = golden_message("legacy.Req")
  let ext_num = reg.get_extension("legacy.ext_num").unwrap()
  let ext_tags = reg.get_extension("legacy.ext_tags").unwrap()
  let ext_kind = reg.get_extension("legacy.ext_kind").unwrap()
  let mut msg = @Protobuf.ProtobufMessage::decode(req, b"\x08\x01")
  assert_eq(msg.get_extension(ext_num), None)
  assert_eq(msg.get_extension(ext_tags), Some(List([])))
  msg = msg.set_extension(ext_num, Some(Int(42)))
  msg = msg.set_extension(ext_tags, Some(List([String("a"), String("b")])))
  msg = msg.set_extension(ext_kind, Some(Enum(2)))
  assert_eq(msg.encode(req), vectors["set_three"])
  assert_eq(msg.get_extension(ext_num), Some(Int(42)))
  assert_eq(msg.get_extension(ext_tags), Some(List([String("a"), String("b")])))
  assert_eq(msg.get_extension(ext_kind), Some(Enum(2)))
  msg = msg.set_extension(ext_num, Some(Int(7)))
  assert_eq(msg.encode(req), vectors["replace_num"])
  msg = msg.set_extension(ext_tags, None)
  assert_eq(msg.encode(req), vectors["clear_tags"])
  // Reading Effect's bytes back.
  let decoded = @Protobuf.ProtobufMessage::decode(req, vectors["clear_tags"])
  assert_eq(decoded.get_extension(ext_num), Some(Int(7)))
  assert_eq(decoded.get_extension(ext_kind), Some(Enum(2)))
  // An invalid extension value fails with its path.
  let error = try {
    ignore(msg.set_extension(ext_num, Some(String("x"))))
    ""
  } catch {
    @Protobuf.ProtobufMessageError(message~, ..) => message
  }
  assert_eq(error, "ext_num: Expected an integer for an int32, got \"x\"")
}

///|
test "closed enum numbers of an extension stay unknown" {
  let reg = golden_registry()
  let req = golden_message("legacy.Req")
  let ext_kind = reg.get_extension("legacy.ext_kind").unwrap()
  // ext_kind = 9 (unknown to the closed enum), then 2.
  let msg = @Protobuf.ProtobufMessage::decode(req, hex(["0801b00609b00602"]))
  assert_eq(msg.get_extension(ext_kind), Some(Enum(2)))
  let cleared = msg.set_extension(ext_kind, None)
  assert_eq(cleared.unknown_fields(), Some(hex(["b00609"])))
  assert_eq(cleared.get_extension(ext_kind), None)
}

///|
test "MessageSet extensions match Effect" {
  let reg = golden_registry()
  let vectors = golden_extension_vectors()
  let mset = golden_message("legacy.MSet")
  let item = reg.get_extension("legacy.MSetItem.item").unwrap()
  let msg = @Protobuf.ProtobufMessage::new().set_extension(
    item,
    Some(Message(m([("s", String("hello"))]))),
  )
  assert_eq(msg.encode(mset), vectors["message_set"])
  let back = @Protobuf.ProtobufMessage::decode(mset, vectors["message_set"])
  assert_eq(
    back.get_extension(item),
    Some(Message(m([("s", String("hello"))]))),
  )
  // An item and a plain length-delimited occurrence merge.
  let merged = @Protobuf.ProtobufMessage::decode(
    mset,
    vectors["message_set_merge"],
  )
  assert_eq(merged.get_extension(item), Some(Message(m([("s", String("b"))]))))
  // A zero type id is malformed.
  let error = try {
    ignore(
      @Protobuf.ProtobufMessage::decode(mset, hex(["0b10001a000c"])).get_extension(
        item,
      ),
    )
    ""
  } catch {
    @Protobuf.ProtobufMessageError(message~, ..) => message
  }
  assert_eq(error, "Expected a nonzero MessageSet type id")
}

///|
test "message values: accessors and display" {
  let msg = m([("a", Int(1)), ("b", String("x\n"))])
  assert_eq(msg.size(), 2)
  let keys = []
  for k, _ in msg.iter() {
    keys.push(k)
  }
  assert_eq(keys, ["a", "b"])
  msg.set("c", List([Bool(true), Bytes(b"\x01\xff")]))
  msg.remove("a")
  inspect(msg, content="{b: \"x\\n\", c: [true, Bytes(01ff)]}")
  inspect(
    @Protobuf.ProtobufValue::Oneof("n", Map({ "k": UInt64(1UL) })),
    content="Oneof(n, Map{\"k\": UInt64(1)})",
  )
  assert_true(
    m([("a", Int(1)), ("b", Int(2))]) == m([("b", Int(2)), ("a", Int(1))]),
  )
  assert_false(m([("a", Int(1))]) == m([("a", Int64(1L))]))
}
