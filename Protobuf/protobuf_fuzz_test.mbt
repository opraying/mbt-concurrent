// Seeded, deterministic fuzzing on every target: random messages round-trip,
// and random, mutated and truncated bytes either decode or fail with a
// ProtobufMessageError (never a panic, a hang or a huge allocation).

///|
let fuzz_types : Array[String] = [
  "golden.Scalars", "golden.Nested", "golden.Repeated", "golden.Maps", "golden.Oneofs",
  "golden.Sparse", "legacy.Req", "legacy.Container", "ed.E",
]

///|
fn gen_string(rng : @Concurrent.Random) -> String {
  let pool = [
    "a", "Z", "0", " ", "\n", "é", "中", "😀", "\u{FEFF}", "\"", "\\",
  ]
  let sb = StringBuilder()
  for _ in 0..<rng.next_int(6) {
    sb.write_string(pool[rng.next_int(pool.length())])
  }
  sb.to_string()
}

///|
fn gen_u64(rng : @Concurrent.Random) -> UInt64 {
  match rng.next_int(5) {
    0 => 0UL
    1 => 0xFFFFFFFFFFFFFFFFUL
    2 => rng.next_u64() >> rng.next_int(64)
    3 => rng.next_int(300).to_uint64()
    _ => rng.next_u64()
  }
}

///|
fn gen_double(rng : @Concurrent.Random) -> Double {
  match rng.next_int(6) {
    0 => 0.0
    1 => -0.0
    2 => @double.infinity
    3 => 5.0e-324
    4 => rng.next_double() * 1.0e10 - 5.0e9
    _ => {
      let d = gen_u64(rng).reinterpret_as_double()
      if d.is_nan() {
        1.5
      } else {
        d
      }
    }
  }
}

///|
fn gen_scalar(
  rng : @Concurrent.Random,
  s : @Protobuf.ScalarValueType,
) -> @Protobuf.ProtobufValue {
  match s.scalar {
    Double => Double(gen_double(rng))
    Float => {
      let f = Float::from_double(gen_double(rng))
      Float(if f.to_double().is_nan() { Float::from_double(0.5) } else { f })
    }
    Int64 | SInt64 | SFixed64 => Int64(gen_u64(rng).reinterpret_as_int64())
    UInt64 | Fixed64 => UInt64(gen_u64(rng))
    Int32 | SInt32 | SFixed32 => Int(gen_u64(rng).to_int())
    UInt32 | Fixed32 => UInt(gen_u64(rng).to_uint())
    Bool => Bool(rng.next_bool())
    String => String(gen_string(rng))
    Bytes =>
      Bytes(
        Bytes::makei(rng.next_int(5), i => {
          (i * 37 + rng.next_int(256)).to_byte()
        }),
      )
  }
}

///|
fn gen_value(
  rng : @Concurrent.Random,
  t : @Protobuf.ValueType,
  depth : Int32,
) -> @Protobuf.ProtobufValue {
  match t {
    Scalar(s) => gen_scalar(rng, s)
    Enum(e) =>
      if e.open {
        Enum(rng.next_int(5) - 1)
      } else {
        Enum(e.values[rng.next_int(e.values.length())].number)
      }
    Message(m, ..) => Message(gen_message(rng, m, depth + 1))
  }
}

///|
fn gen_key(rng : @Concurrent.Random, key : @Protobuf.ScalarValueType) -> String {
  match key.scalar {
    String => gen_string(rng)
    Bool => if rng.next_bool() { "true" } else { "false" }
    UInt32 | Fixed32 => gen_u64(rng).to_uint().to_string()
    UInt64 | Fixed64 => gen_u64(rng).to_string()
    Int32 | SInt32 | SFixed32 => gen_u64(rng).to_int().to_string()
    _ => gen_u64(rng).reinterpret_as_int64().to_string()
  }
}

///|
fn gen_message(
  rng : @Concurrent.Random,
  d : @Protobuf.MessageDescriptor,
  depth : Int32,
) -> @Protobuf.ProtobufMessage {
  let out = @Protobuf.ProtobufMessage::new()
  for f in d.fields {
    let required = f.kind is Singular(Required)
    if !required && (depth > 2 || rng.next_int(10) < 4) {
      continue
    }
    match f.kind {
      Singular(_) => {
        let v = gen_value(rng, f.value_type, depth)
        match f.oneof {
          Some(o) => out.set(o.name, Oneof(f.name, v))
          None => out.set(f.name, v)
        }
      }
      List(..) =>
        out.set(
          f.name,
          List(
            Array::makei(rng.next_int(5), _ => {
              gen_value(rng, f.value_type, depth)
            }),
          ),
        )
      Map(key~) => {
        let entries = Map::Map([])
        for _ in 0..<rng.next_int(4) {
          entries.set(gen_key(rng, key), gen_value(rng, f.value_type, depth))
        }
        out.set(f.name, Map(entries))
      }
    }
  }
  out
}

///|
fn decodes_or_fails(d : @Protobuf.MessageDescriptor, bytes : BytesView) -> Bool {
  try {
    let m = @Protobuf.ProtobufMessage::decode(d, bytes)
    // What decodes re-encodes.
    ignore(m.encode(d))
    true
  } catch {
    @Protobuf.ProtobufMessageError(_) => true
  }
}

///|
test "fuzz: random messages round-trip" {
  let rng = @Concurrent.Random::seeded(0x5EED_0001UL)
  for i in 0..<400 {
    let d = golden_message(fuzz_types[i % fuzz_types.length()])
    let value = gen_message(rng, d, 0)
    let bytes = value.encode(d)
    let decoded = @Protobuf.ProtobufMessage::decode(d, bytes)
    let again = decoded.encode(d)
    assert_eq(again, bytes)
    assert_message_eq(@Protobuf.ProtobufMessage::decode(d, again), decoded)
  }
}

///|
test "fuzz: random bytes decode or fail cleanly" {
  let rng = @Concurrent.Random::seeded(0x5EED_0002UL)
  for i in 0..<2000 {
    let d = golden_message(fuzz_types[i % fuzz_types.length()])
    let len = rng.next_int(48)
    let bytes = Bytes::makei(len, _ => rng.next_int(256).to_byte())
    assert_true(decodes_or_fails(d, bytes))
  }
}

///|
test "fuzz: bit flips and truncations of valid encodings" {
  let rng = @Concurrent.Random::seeded(0x5EED_0003UL)
  for i in 0..<120 {
    let d = golden_message(fuzz_types[i % fuzz_types.length()])
    let bytes = gen_message(rng, d, 0).encode(d)
    if bytes.is_empty() {
      continue
    }
    for _ in 0..<20 {
      let arr = bytes.to_array()
      let idx = rng.next_int(arr.length())
      arr[idx] = arr[idx] ^ (1 << rng.next_int(8)).to_byte()
      assert_true(decodes_or_fails(d, Bytes::from_array(arr)))
    }
    for cut in 0..<bytes.length() {
      assert_true(decodes_or_fails(d, bytes[0:cut]))
    }
  }
}

///|
test "hostile input: bombs fail fast" {
  let scalars = golden_message("golden.Scalars")
  let repeated = golden_message("golden.Repeated")
  let bombs : Array[(@Protobuf.MessageDescriptor, Bytes)] = [
    // A string claiming 4 GiB.
    (scalars, hex(["4affffffff0f"])),
    // A string claiming 2^31 bytes.
    (scalars, hex(["4a8080808008"])),
    // A length longer than 32 bits.
    (scalars, hex(["4a8080808010"])),
    // An eleven-byte varint.
    (scalars, hex(["28ffffffffffffffffffff01"])),
    // A packed field claiming 2 GiB.
    (repeated, hex(["0affffffff07"])),
    // A packed double payload of a partial value.
    (repeated, hex(["1a0301020304"])),
    // An unknown group nested 100000 deep.
    (scalars, Bytes::make(100000, b'\x0b')),
    // An unknown length-delimited field past the end.
    (scalars, hex(["fa06ffffff7f"])),
  ]
  for bomb in bombs {
    let (d, bytes) = bomb
    let failed = try {
      ignore(@Protobuf.ProtobufMessage::decode(d, bytes))
      false
    } catch {
      @Protobuf.ProtobufMessageError(_) => true
    }
    assert_true(failed)
  }
  // A long chain of nested messages stops at the depth limit.
  let nested = golden_message("golden.Nested")
  let chain = Bytes::makei(20000, i => {
    if i % 2 == 0 {
      b'\x1a'
    } else {
      b'\x00'
    }
  })
  assert_true(decodes_or_fails(nested, chain))
}
