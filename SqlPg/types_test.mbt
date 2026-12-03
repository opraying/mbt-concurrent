///|
fn h(s : String) -> Bytes {
  hex_to_bytes(s)
}

///|
/// Binary vectors produced by the server itself (numeric_send, float4send,
/// timestamptz_send, date_send, array_send, uuid_send, jsonb_send on postgres:17).
test "binary decoding matches PostgreSQL *_send output" {
  let numerics = [
    ("0", "0000000000000000"),
    ("1", "00010000000000000001"),
    ("-1", "00010000400000000001"),
    (
      "12345678901234567890.000123", "000700040000000604d2162e23340d801ed2000108fc",
    ),
    ("0.0001", "0001ffff000000040001"),
    ("-0.5", "0001ffff400000011388"),
    ("10000", "00010001000000000001"),
    ("99999999.99999999", "0004000100000008270f270f270f270f"),
    ("NaN", "00000000c0000000"),
    ("Infinity", "00000000d0000020"),
    ("-Infinity", "00000000f0000020"),
    ("1.000", "00010000000000030001"),
    ("0.00000000001234", "0002fffd0000000e000c0d48"),
  ]
  for v in numerics {
    assert_eq(@SqlPg.decode_binary(@SqlPg.OID_NUMERIC, h(v.1)), Numeric(v.0))
  }
  let f4 = (s : String) => @SqlPg.decode_binary(@SqlPg.OID_FLOAT4, h(s))
  assert_eq(f4("3fc00000"), Double(1.5))
  assert_eq(f4("7f7fffff"), Double(340282346638528859811704183484516925440.0))
  assert_eq(f4("00000001"), Double(1.401298464324817e-45))
  assert_eq(f4("7f800000"), Double(@double.infinity))
  guard f4("7fc00000") is Double(nan) && nan.is_nan() else { fail("NaN") }
  guard f4("80000000") is Double(z) && z == 0.0 else { fail("-0") }
  let tz = (s : String) => @SqlPg.decode_binary(@SqlPg.OID_TIMESTAMPTZ, h(s))
  assert_eq(tz("0000000000000000"), Timestamptz(946684800000000L))
  assert_eq(tz("fffca2fec4c82000"), Timestamptz(0L))
  assert_eq(
    tz("fff4d6f032198320"),
    Timestamptz(@Sql.parse_timestamp("1900-06-15 12:30:00.5+00").unwrap()),
  )
  assert_eq(tz("7fffffffffffffff"), Timestamptz(@int64.MAX_VALUE))
  assert_eq(tz("8000000000000000"), Timestamptz(@int64.MIN_VALUE))
  let date = (s : String) => @SqlPg.decode_binary(@SqlPg.OID_DATE, h(s))
  assert_eq(date("00000000"), Date(10957))
  assert_eq(date("ffffd533"), Date(0))
  assert_eq(date("fff4da8b"), Date(@Sql.parse_date("0001-01-01 BC").unwrap()))
  assert_eq(date("7fffffff"), Date(@int.MAX_VALUE))
  assert_eq(
    @SqlPg.decode_binary(1007, h("000000000000000000000017")),
    Array([]),
  )
  assert_eq(
    @SqlPg.decode_binary(
      1007,
      h(
        "00000001000000010000001700000003000000010000000400000001ffffffff00000004fffffffd",
      ),
    ),
    Array([Int(1L), Null, Int(-3L)]),
  )
  assert_eq(
    @SqlPg.decode_binary(
      1007,
      h(
        "000000020000000000000017000000020000000100000002000000010000000400000001000000040000000200000004000000030000000400000004",
      ),
    ),
    Array([Array([Int(1L), Int(2L)]), Array([Int(3L), Int(4L)])]),
  )
  assert_eq(
    @SqlPg.decode_binary(
      1009,
      h(
        "000000010000000100000019000000030000000100000003612c6200000003782279ffffffff",
      ),
    ),
    Array([Text("a,b"), Text("x\"y"), Null]),
  )
  assert_eq(
    @SqlPg.decode_binary(@SqlPg.OID_UUID, h("a0eebc999c0b4ef8bb6d6bb9bd380a11")),
    Uuid("a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"),
  )
  assert_eq(
    @SqlPg.decode_binary(
      @SqlPg.OID_JSONB,
      h("017b2261223a205b312c20747275655d7d"),
    ),
    Json({ "a": [1, true] }),
  )
}

///|
test "binary decoding rejects malformed input" {
  assert_true(
    raises(() => ignore(@SqlPg.decode_binary(@SqlPg.OID_INT4, b"\x00\x01"))),
  )
  assert_true(
    raises(() => {
      ignore(
        @SqlPg.decode_binary(
          @SqlPg.OID_NUMERIC,
          b"\x00\x05\x00\x00\x00\x00\x00\x00",
        ),
      )
    }),
  )
  assert_true(
    raises(() => ignore(@SqlPg.decode_binary(@SqlPg.OID_JSONB, b"\x02{}"))),
  )
  // An array claiming more elements than it carries.
  assert_true(
    raises(() => {
      ignore(
        @SqlPg.decode_binary(
          1007,
          h("00000001000000000000001700000005000000010000000400000001"),
        ),
      )
    }),
  )
}

///|
test "text decoding covers PostgreSQL output formats" {
  assert_eq(@SqlPg.decode_text(@SqlPg.OID_BOOL, "t"), Bool(true))
  assert_eq(
    @SqlPg.decode_text(@SqlPg.OID_INT8, "-9223372036854775808"),
    Int(@int64.MIN_VALUE),
  )
  assert_eq(
    @SqlPg.decode_text(@SqlPg.OID_FLOAT8, "-Infinity"),
    Double(@double.neg_infinity),
  )
  assert_eq(@SqlPg.decode_text(@SqlPg.OID_BYTEA, "\\x00ff"), Bytes(b"\x00\xff"))
  assert_eq(
    @SqlPg.decode_text(@SqlPg.OID_BYTEA, "a\\\\b\\001"),
    Bytes(b"a\\b\x01"),
  )
  assert_eq(
    @SqlPg.decode_text(@SqlPg.OID_TIMESTAMPTZ, "1970-01-01 02:00:00+02"),
    Timestamptz(0L),
  )
  assert_eq(
    @SqlPg.decode_text(@SqlPg.OID_TIMESTAMP, "infinity"),
    Timestamp(@int64.MAX_VALUE),
  )
  assert_eq(
    @SqlPg.decode_text(@SqlPg.OID_DATE, "-infinity"),
    Date(@int.MIN_VALUE),
  )
  assert_eq(@SqlPg.decode_text(@SqlPg.OID_TIME, "00:00:01.25"), Time(1250000L))
  assert_eq(
    @SqlPg.decode_text(1009, "{\"a,b\",\"x\\\"y\",NULL,plain}"),
    Array([Text("a,b"), Text("x\"y"), Null, Text("plain")]),
  )
  assert_eq(
    @SqlPg.decode_text(1007, "[0:1]={{1,2},{3,4}}"),
    Array([Array([Int(1L), Int(2L)]), Array([Int(3L), Int(4L)])]),
  )
  assert_eq(@SqlPg.decode_text(1007, "{}"), Array([]))
  assert_eq(@SqlPg.decode_text(1009, "{\"NULL\"}"), Array([Text("NULL")]))
  assert_eq(@SqlPg.decode_text(9999, "custom"), Text("custom"))
  assert_true(raises(() => ignore(@SqlPg.decode_text(@SqlPg.OID_INT4, "x"))))
  assert_true(raises(() => ignore(@SqlPg.decode_text(1007, "{1,2"))))
}

///|
test "text parameters encode arrays, bytes, JSON and temporal values" {
  let enc = @SqlPg.encode_param_text
  assert_eq(enc(Null), None)
  assert_eq(enc(Bool(true)), Some("t"))
  assert_eq(enc(Bytes(b"\x00\xab")), Some("\\x00ab"))
  assert_eq(enc(Json({ "a": 1 })), Some("{\"a\":1}"))
  assert_eq(enc(Double(@double.not_a_number)), Some("NaN"))
  assert_eq(enc(Timestamptz(0L)), Some("1970-01-01T00:00:00Z"))
  assert_eq(enc(Date(@int.MAX_VALUE)), Some("infinity"))
  assert_eq(
    enc(Array([Text("a\"b"), Null, Text("c\\d"), Array([Int(1L)])])),
    Some("{\"a\\\"b\",NULL,\"c\\\\d\",{\"1\"}}"),
  )
  // Round trip through the text array parser.
  let v : @Sql.SqlValue = Array([Text("x,y"), Text("q\"z"), Null])
  assert_eq(@SqlPg.decode_text(1009, enc(v).unwrap()), v)
}

///|
test "preferred result formats" {
  assert_eq(@SqlPg.preferred_format(@SqlPg.OID_INT4), 1)
  assert_eq(@SqlPg.preferred_format(@SqlPg.OID_FLOAT4), 0)
  assert_eq(@SqlPg.preferred_format(1021), 0)
  assert_eq(@SqlPg.preferred_format(1007), 1)
  assert_eq(@SqlPg.preferred_format(600), 0) // point
}
