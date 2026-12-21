/// - **Overlay**: unit — RESP2 encode/decode cases for the Redis client.

///|
fn utf(s : String) -> Bytes {
  @utf8.encode(s)
}

///|
fn must_decode(data : Bytes) -> @Redis.RedisValue raise {
  @Redis.decode_value(data) catch {
    e => fail(e.message())
  }
}

///|
fn must_next(r : @Redis.RespReader) -> @Redis.RedisValue? raise {
  r.next() catch {
    e => fail(e.message())
  }
}

///|
test "RESP encodes a PING command" {
  let bytes = @Redis.encode_command(["PING"][:])
  assert_eq(bytes, utf("*1\r\n$4\r\nPING\r\n"))
}

///|
test "RESP encodes a SET command with two arguments" {
  let bytes = @Redis.encode_command(["SET", "k", "v"][:])
  assert_eq(bytes, utf("*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$1\r\nv\r\n"))
}

///|
test "RESP encodes an empty bulk argument" {
  let bytes = @Redis.encode_command(["ECHO", ""][:])
  assert_eq(bytes, utf("*2\r\n$4\r\nECHO\r\n$0\r\n\r\n"))
}

///|
test "RESP decodes simple, error, integer, bulk, null, and array values" {
  assert_eq(must_decode(utf("+OK\r\n")), @Redis.RedisValue::Simple("OK"))
  assert_eq(
    must_decode(utf("-ERR nope\r\n")),
    @Redis.RedisValue::Error("ERR nope"),
  )
  assert_eq(must_decode(utf(":42\r\n")), @Redis.RedisValue::Integer(42L))
  assert_eq(
    must_decode(utf("$6\r\nfoobar\r\n")),
    @Redis.RedisValue::Bulk(utf("foobar")),
  )
  assert_eq(must_decode(utf("$-1\r\n")), @Redis.RedisValue::Null)
  assert_eq(must_decode(utf("*-1\r\n")), @Redis.RedisValue::Null)
  assert_eq(must_decode(utf("*0\r\n")), @Redis.RedisValue::Array([]))
  assert_eq(
    must_decode(utf("*2\r\n$3\r\nfoo\r\n:7\r\n")),
    @Redis.RedisValue::Array([
      @Redis.RedisValue::Bulk(utf("foo")),
      @Redis.RedisValue::Integer(7L),
    ]),
  )
}

///|
test "RespReader assembles a value from split chunks" {
  let r = @Redis.RespReader::new()
  r.feed(utf("$6\r\nfoo"))
  assert_eq(must_next(r), None)
  r.feed(utf("bar\r\n"))
  assert_eq(must_next(r), Some(@Redis.RedisValue::Bulk(utf("foobar"))))
  assert_eq(must_next(r), None)
}

///|
test "RespReader can parse several values from one buffer" {
  let r = @Redis.RespReader::new()
  r.feed(utf("+OK\r\n:1\r\n$3\r\nabc\r\n"))
  assert_eq(must_next(r), Some(@Redis.RedisValue::Simple("OK")))
  assert_eq(must_next(r), Some(@Redis.RedisValue::Integer(1L)))
  assert_eq(must_next(r), Some(@Redis.RedisValue::Bulk(utf("abc"))))
}

///|
test "incomplete or trailing RESP values fail decode_value" {
  try {
    ignore(@Redis.decode_value(utf("+OK")))
    fail("expected incomplete RESP to fail")
  } catch {
    _ => ()
  }
  try {
    ignore(@Redis.decode_value(utf("+OK\r\n+again\r\n")))
    fail("expected trailing RESP to fail")
  } catch {
    _ => ()
  }
}

///|
test "RedisValue helpers read strings, integers, arrays, and null" {
  assert_eq(@Redis.RedisValue::Simple("OK").as_string(), Some("OK"))
  assert_eq(@Redis.RedisValue::Bulk(utf("x")).as_string(), Some("x"))
  assert_eq(@Redis.RedisValue::Integer(9L).as_integer(), Some(9L))
  assert_eq(@Redis.RedisValue::Null.is_null(), true)
  assert_eq(
    @Redis.RedisValue::Array([@Redis.RedisValue::Integer(1L)])
    .as_array()
    .unwrap()
    .length(),
    1,
  )
}

///|
test "RESP rejects a negative bulk or array length other than -1" {
  try {
    ignore(@Redis.decode_value(utf("$-2\r\n")))
    fail("expected invalid bulk length to fail")
  } catch {
    _ => ()
  }
  try {
    ignore(@Redis.decode_value(utf("*-2\r\n")))
    fail("expected invalid array length to fail")
  } catch {
    _ => ()
  }
}

///|
test "RespReader rejects RESP lines exceeding max_size" {
  let r1 = @Redis.RespReader::new(max_size=4)
  r1.feed(utf("+abcd\r\n"))
  assert_eq(must_next(r1), Some(@Redis.RedisValue::Simple("abcd")))

  let r2 = @Redis.RespReader::new(max_size=4)
  r2.feed(utf("+abcde\r\n"))
  try {
    ignore(r2.next())
    fail("expected oversized RESP line to fail")
  } catch {
    _ => ()
  }

  let r3 = @Redis.RespReader::new(max_size=4)
  r3.feed(utf("+abcde"))
  try {
    ignore(r3.next())
    fail("expected oversized unterminated RESP line to fail")
  } catch {
    _ => ()
  }
}

///|
test "RESP rejects deeply nested arrays exceeding max depth" {
  let buf = @buffer.Buffer()
  for _ in 0..<140 {
    buf.write_string_utf8("*1\r\n")
  }
  buf.write_string_utf8(":1\r\n")
  try {
    ignore(@Redis.decode_value(buf.to_bytes()))
    fail("expected deeply nested RESP array to fail")
  } catch {
    _ => ()
  }
}
