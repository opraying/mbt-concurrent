///|
fn written(f : (@Protobuf.ProtobufWriter) -> Unit) -> String {
  let w = @Protobuf.ProtobufWriter::make()
  f(w)
  to_hex(w.finish())
}

///|
fn reader_error(
  bytes : Bytes,
  f : (@Protobuf.ProtobufReader) -> Unit raise,
) -> String {
  let r = @Protobuf.ProtobufReader::make(bytes)
  try {
    f(r)
    "ok"
  } catch {
    @Protobuf.ProtobufReaderError(message~, ..) => message
    e => "unexpected \{e}"
  }
}

///|
test "canonical vectors from the protobuf encoding guide" {
  // message Test1 { int32 a = 1; } with a = 150
  assert_eq(
    written(w => {
      w.tag(1, Varint)
      w.int32(150)
    }),
    "089601",
  )
  // message Test2 { string b = 2; } with b = "testing"
  assert_eq(
    written(w => {
      w.tag(2, Len)
      w.string("testing")
    }),
    "120774657374696e67",
  )
  // message Test3 { Test1 c = 3; } with c.a = 150
  assert_eq(
    written(w => {
      w.tag(3, Len)
      w.fork()
      w.tag(1, Varint)
      w.int32(150)
      w.join()
    }),
    "1a03089601",
  )
  // message Test4 { string d = 1; repeated int32 e = 6; } with d = "hello",
  // e = [1, 2, 3]
  assert_eq(
    written(w => {
      w.tag(1, Len)
      w.string("hello")
      w.tag(6, Len)
      w.fork()
      w.int32(1)
      w.int32(2)
      w.int32(3)
      w.join()
    }),
    "0a0568656c6c6f3203010203",
  )
  // Packed repeated [3, 270, 86942] in field 4.
  assert_eq(
    written(w => {
      w.tag(4, Len)
      w..fork()..int32(3)..int32(270)..int32(86942).join()
    }),
    "2206038e029ea705",
  )
  // Varints: 1, 150, 300 and the largest uint64.
  assert_eq(written(w => w.uint32(1)), "01")
  assert_eq(written(w => w.uint32(300)), "ac02")
  assert_eq(
    written(w => w.uint64(0xFFFFFFFFFFFFFFFFUL)),
    "ffffffffffffffffff01",
  )
  // Negative int32 and int64 take ten bytes.
  assert_eq(written(w => w.int32(-2)), "feffffffffffffffff01")
  assert_eq(written(w => w.int64(-1L)), "ffffffffffffffffff01")
  // ZigZag: 0, -1, 1, -2, 2147483647, -2147483648.
  assert_eq(written(w => w.sint32(0)), "00")
  assert_eq(written(w => w.sint32(-1)), "01")
  assert_eq(written(w => w.sint32(1)), "02")
  assert_eq(written(w => w.sint32(-2)), "03")
  assert_eq(written(w => w.sint32(2147483647)), "feffffff0f")
  assert_eq(written(w => w.sint32(-2147483647 - 1)), "ffffffff0f")
  assert_eq(
    written(w => w.sint64(-9223372036854775807L - 1L)),
    "ffffffffffffffffff01",
  )
  // Fixed-width values are little-endian.
  assert_eq(written(w => w.fixed32(1)), "01000000")
  assert_eq(written(w => w.sfixed64(-2L)), "feffffffffffffff")
  assert_eq(written(w => w.double(1.5)), "000000000000f83f")
  assert_eq(written(w => w.float(Float::from_double(0.25))), "0000803e")
  // The tag of the largest field number.
  assert_eq(written(w => w.tag(536870911, I32)), "fdffffff0f")
}

///|
test "reader reads canonical vectors" {
  let r = @Protobuf.ProtobufReader::make(b"\x08\x96\x01")
  let tag = r.tag()
  assert_eq(@Protobuf.ProtobufReader::field_number(tag), 1)
  assert_eq(@Protobuf.ProtobufReader::wire_type(tag), Varint)
  assert_eq(r.int32(), 150)
  assert_true(r.is_done())
  assert_eq(r.offset(), 3)
  let r = @Protobuf.ProtobufReader::make(
    hex(["feffffffffffffffff01ffffffff0f"]),
  )
  assert_eq(r.int32(), -2)
  assert_eq(r.sint32(), -2147483647 - 1)
  let r = @Protobuf.ProtobufReader::make(hex(["ffffffffffffffffff01"]))
  assert_eq(r.uint64(), 0xFFFFFFFFFFFFFFFFUL)
  let r = @Protobuf.ProtobufReader::make(hex(["ffffffffffffffffff01"]))
  assert_eq(r.sint64(), -9223372036854775807L - 1L)
  // 64-bit values keep every bit, on every target.
  let r = @Protobuf.ProtobufReader::make(hex(["8180808080808080800101"]))
  assert_eq(r.uint64(), 0x8000000000000001UL)
  assert_eq(r.bool(), true)
  // int32 and uint32 varints of up to ten bytes truncate to 32 bits.
  let r = @Protobuf.ProtobufReader::make(hex(["ffffffff1f"]))
  assert_eq(r.uint32(), 0xFFFFFFFFU)
  let r = @Protobuf.ProtobufReader::make(
    hex(["000000000000f83ffeffffffffffffff0000803e"]),
  )
  assert_eq(r.double(), 1.5)
  assert_eq(r.sfixed64(), -2L)
  assert_eq(r.float(), Float::from_double(0.25))
}

///|
test "reader strings, bytes and views" {
  let w = @Protobuf.ProtobufWriter::make()
  w.string("héllo 😀")
  w.bytes(b"\x00\xff")
  w.string("")
  let bytes = w.finish()
  let r = @Protobuf.ProtobufReader::make(bytes)
  assert_eq(r.string(), "héllo 😀")
  let view = r.bytes_view()
  assert_eq(view.to_owned(), b"\x00\xff")
  assert_eq(r.string(), "")
  // Lone surrogates are written as U+FFFD.
  let w = @Protobuf.ProtobufWriter::make()
  let lone = StringBuilder()
  lone.write_char('a')
  lone.write_char((0xD800).unsafe_to_char())
  lone.write_char('b')
  w.string(lone.to_string())
  assert_eq(to_hex(w.finish()), "0561efbfbd62")
  // Invalid UTF-8 fails, or is replaced when validation is off.
  let bad = b"\x03a\xffb"
  assert_eq(
    reader_error(bad, r => ignore(r.string())),
    "Expected valid UTF-8 at offset 1",
  )
  let r = @Protobuf.ProtobufReader::make(bad)
  assert_eq(r.string(validate_utf8=false), "a\u{FFFD}b")
  // A byte order mark is kept.
  let r = @Protobuf.ProtobufReader::make(b"\x03\xef\xbb\xbf")
  assert_eq(r.string(), "\u{FEFF}")
}

///|
test "reader of a view reports offsets relative to the view" {
  let bytes = b"\xff\xff\x08\x96\x01"
  let r = @Protobuf.ProtobufReader::make(bytes[2:])
  assert_eq(r.tag(), 8)
  assert_eq(r.uint32(), 150)
  assert_eq(r.offset(), 3)
  assert_true(r.is_done())
}

///|
test "delimited readers are bounded" {
  let w = @Protobuf.ProtobufWriter::make()
  w.tag(1, Len)
  w.fork()
  w.tag(1, Varint)
  w.uint32(7)
  w.join()
  w.tag(2, Varint)
  w.uint32(9)
  let r = @Protobuf.ProtobufReader::make(w.finish())
  ignore(r.tag())
  let child = r.delimited()
  assert_eq(r.offset(), 4)
  assert_eq(child.offset(), 2)
  ignore(child.tag())
  assert_eq(child.uint32(), 7)
  assert_true(child.is_done())
  // The child cannot read past its payload.
  assert_eq(
    reader_error(b"\x01\x08\x01", r => {
      let c = r.delimited()
      ignore(c.tag())
      ignore(c.uint32())
    }),
    "Expected a complete value at offset 2",
  )
  ignore(r.tag())
  assert_eq(r.uint32(), 9)
}

///|
test "fork and join widen long length prefixes" {
  for n in [0, 1, 127, 128, 300, 16383, 16384, 70000] {
    let w = @Protobuf.ProtobufWriter::make()
    w.tag(1, Len)
    w.fork()
    for _ in 0..<n {
      w.raw(b"\x2a")
    }
    w.join()
    w.uint32(5)
    let r = @Protobuf.ProtobufReader::make(w.finish())
    ignore(r.tag())
    let payload = r.bytes_view()
    assert_eq(payload.length(), n)
    assert_true(payload.iter().all(b => b == b'\x2a'))
    assert_eq(r.uint32(), 5)
    assert_true(r.is_done())
  }
  // Nested forks.
  let w = @Protobuf.ProtobufWriter::make()
  w.fork()
  w.fork()
  for _ in 0..<200 {
    w.raw(b"\x01")
  }
  w.join()
  w.join()
  let bytes = w.finish()
  assert_eq(bytes.length(), 204)
  assert_eq(to_hex(bytes[0:4]), "ca01c801")
  // finish resets the writer.
  let w = @Protobuf.ProtobufWriter::make()
  w.uint32(1)
  assert_eq(w.length(), 1)
  ignore(w.finish())
  assert_eq(w.length(), 0)
  w.uint32(2)
  assert_eq(to_hex(w.finish()), "02")
}

///|
test "malformed input fails with Effect's messages" {
  assert_eq(
    reader_error(b"\x08\x96", r => {
      ignore(r.tag())
      ignore(r.int32())
    }),
    "Expected a complete value at offset 2",
  )
  // Eleven bytes.
  assert_eq(
    reader_error(hex(["ffffffffffffffffffff01"]), r => ignore(r.uint64())),
    "Expected a varint of at most 10 bytes at offset 10",
  )
  assert_eq(
    reader_error(hex(["ffffffffffffffffffff01"]), r => ignore(r.uint32())),
    "Expected a varint of at most 10 bytes at offset 10",
  )
  // A length past 32 bits is rejected rather than truncated.
  assert_eq(
    reader_error(hex(["ffffffff1f"]), r => ignore(r.bytes())),
    "Expected a varint of at most 32 bits at offset 5",
  )
  // A length past the end, even a huge one, allocates nothing.
  assert_eq(
    reader_error(hex(["ffffffff0f00"]), r => ignore(r.bytes())),
    "Expected a complete value at offset 5",
  )
  assert_eq(
    reader_error(b"\x00", r => ignore(r.tag())),
    "Expected a tag with a nonzero field number and a wire type up to 5 at offset 1",
  )
  assert_eq(
    reader_error(b"\x0f", r => ignore(r.tag())),
    "Expected a tag with a nonzero field number and a wire type up to 5 at offset 1",
  )
  assert_eq(
    reader_error(b"\x01\x02\x03", r => ignore(r.fixed32())),
    "Expected a complete value at offset 0",
  )
  assert_eq(
    reader_error(b"\x01\x02\x03\x04\x05\x06\x07", r => ignore(r.double())),
    "Expected a complete value at offset 0",
  )
}

///|
test "skip handles every wire type and bounds groups" {
  let w = @Protobuf.ProtobufWriter::make()
  w.tag(1, Varint)
  w.int64(-1L)
  w.tag(2, I64)
  w.fixed64(1)
  w.tag(3, Len)
  w.string("abc")
  w.tag(4, I32)
  w.fixed32(1)
  w.tag(5, StartGroup)
  w.tag(6, StartGroup)
  w.tag(7, Varint)
  w.uint32(1)
  w.tag(6, EndGroup)
  w.tag(5, EndGroup)
  w.tag(9, Varint)
  w.uint32(99)
  let r = @Protobuf.ProtobufReader::make(w.finish())
  for _ in 0..<5 {
    r.skip(r.tag())
  }
  ignore(r.tag())
  assert_eq(r.uint32(), 99)
  // A depth of zero rejects groups.
  assert_eq(
    reader_error(b"\x2b\x2c", r => r.skip(r.tag(), max_depth=0)),
    "Expected groups nested at most 0 deep at offset 1",
  )
  // A mismatched end group.
  assert_eq(
    reader_error(b"\x2b\x34", r => r.skip(r.tag())),
    "Expected an end group tag for field 5 at offset 2",
  )
  assert_eq(
    reader_error(b"\x2c", r => r.skip(r.tag())),
    "Expected a start group tag before the end group tag of field 5 at offset 1",
  )
  // A group bomb: 100000 nested start tags, bounded without recursion.
  let bomb = Bytes::make(100000, b'\x0b')
  assert_eq(
    reader_error(bomb, r => r.skip(r.tag())),
    "Expected groups nested at most 512 deep at offset 513",
  )
}

///|
test "wire types" {
  for n in 0..<6 {
    let w = @Protobuf.WireType::from_int(n).unwrap()
    assert_eq(w.to_int(), n)
  }
  assert_eq(@Protobuf.WireType::from_int(6), None)
  inspect(@Protobuf.WireType::StartGroup, content="StartGroup")
}
