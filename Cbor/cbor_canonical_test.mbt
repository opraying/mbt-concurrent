/// Canonical encoding, strict decoding, and hostile-input tests.

///|
fn hex_to_bytes2(hex : String) -> Bytes {
  let b = @utf8.encode(hex)
  let buf = Buffer()
  let mut i = 0
  while i + 1 < b.length() {
    let hi = hex_nibble2(b[i].to_int())
    let lo = hex_nibble2(b[i + 1].to_int())
    buf.write_byte(((hi << 4) | lo).to_byte())
    i += 2
  }
  buf.to_bytes()
}

///|
fn hex_nibble2(c : Int32) -> Int32 {
  if c >= 48 && c <= 57 {
    c - 48
  } else if c >= 97 && c <= 102 {
    c - 97 + 10
  } else {
    abort("invalid hex char")
  }
}

///|
fn bytes_to_hex2(b : Bytes) -> String {
  let buf = Buffer()
  let mut i = 0
  while i < b.length() {
    let v = b[i].to_int()
    buf.write_byte(nibble2((v >> 4) & 15))
    buf.write_byte(nibble2(v & 15))
    i += 1
  }
  @utf8.decode_lossy(buf.to_bytes()[:])
}

///|
fn nibble2(n : Int32) -> Byte {
  if n < 10 {
    (48 + n).to_byte()
  } else {
    (97 + n - 10).to_byte()
  }
}

///|
fn enc_hex(v : @Cbor.CborValue, opts : @Cbor.EncodeOptions) -> String {
  bytes_to_hex2(
    @Cbor.encode(v, opts) catch {
      e => abort("encode failed: \{e.message()}")
    },
  )
}

///|
fn err_kind_of(f : () -> Unit raise @Cbor.CborError) -> @Cbor.CborErrorKind {
  try {
    f()
    abort("expected CborError")
  } catch {
    @Cbor.CborError(kind~, ..) => kind
  }
}

///|
test "uint head boundaries encode minimally" {
  assert_eq(
    enc_hex(@Cbor.CborValue::Unsigned(23UL), @Cbor.EncodeOptions::default()),
    "17",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Unsigned(24UL), @Cbor.EncodeOptions::default()),
    "1818",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Unsigned(255UL), @Cbor.EncodeOptions::default()),
    "18ff",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Unsigned(256UL), @Cbor.EncodeOptions::default()),
    "190100",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Unsigned(65535UL), @Cbor.EncodeOptions::default()),
    "19ffff",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Unsigned(65536UL), @Cbor.EncodeOptions::default()),
    "1a00010000",
  )
  assert_eq(
    enc_hex(
      @Cbor.CborValue::Unsigned(4294967295UL),
      @Cbor.EncodeOptions::default(),
    ),
    "1affffffff",
  )
  assert_eq(
    enc_hex(
      @Cbor.CborValue::Unsigned(4294967296UL),
      @Cbor.EncodeOptions::default(),
    ),
    "1b0000000100000000",
  )
}

///|
test "negint head boundaries encode minimally" {
  assert_eq(
    enc_hex(@Cbor.CborValue::Negative(23UL), @Cbor.EncodeOptions::default()),
    "37",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Negative(24UL), @Cbor.EncodeOptions::default()),
    "3818",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Negative(255UL), @Cbor.EncodeOptions::default()),
    "38ff",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Negative(256UL), @Cbor.EncodeOptions::default()),
    "390100",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Negative(65535UL), @Cbor.EncodeOptions::default()),
    "39ffff",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Negative(65536UL), @Cbor.EncodeOptions::default()),
    "3a00010000",
  )
  assert_eq(
    enc_hex(
      @Cbor.CborValue::Negative(18446744073709551615UL),
      @Cbor.EncodeOptions::default(),
    ),
    "3bffffffffffffffff",
  )
}

///|
test "shortest float forms" {
  assert_eq(
    enc_hex(@Cbor.CborValue::Float(1.0), @Cbor.EncodeOptions::default()),
    "f93c00",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Float(-1.0), @Cbor.EncodeOptions::default()),
    "f9bc00",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Float(100000.0), @Cbor.EncodeOptions::default()),
    "fa47c35000",
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Float(1.1), @Cbor.EncodeOptions::default()),
    "fb3ff199999999999a",
  )
  // Without shortest_float, always binary64.
  let opts = { ..@Cbor.EncodeOptions::default(), shortest_float: false, }
  assert_eq(enc_hex(@Cbor.CborValue::Float(1.0), opts), "fb3ff0000000000000")
}

///|
test "core deterministic vs ctap2 key ordering" {
  let m = @Cbor.CborValue::Map([
    (@Cbor.CborValue::Unsigned(100UL), @Cbor.CborValue::Text("hundred")),
    (@Cbor.CborValue::Negative(0UL), @Cbor.CborValue::Text("neg1")),
  ])
  // CoreDeterministic (bytewise lex): 0x1864 (100) < 0x20 (-1).
  assert_eq(
    enc_hex(m, @Cbor.EncodeOptions::deterministic()),
    "a218646768756e6472656420646e656731",
  )
  // Ctap2 (length-first): len(0x20)=1 < len(0x1864)=2, so -1 first.
  assert_eq(
    enc_hex(m, @Cbor.EncodeOptions::ctap2()),
    "a220646e65673118646768756e64726564",
  )
}

///|
test "ctap2 orders short text key before longer int key" {
  let m = @Cbor.CborValue::Map([
    (@Cbor.CborValue::Unsigned(1000UL), @Cbor.CborValue::Unsigned(1UL)),
    (@Cbor.CborValue::Text("a"), @Cbor.CborValue::Unsigned(2UL)),
  ])
  assert_eq(enc_hex(m, @Cbor.EncodeOptions::ctap2()), "a26161021903e801")
  assert_eq(
    enc_hex(m, @Cbor.EncodeOptions::deterministic()),
    "a21903e801616102",
  )
}

///|
test "deterministic encode rejects duplicate keys, default allows" {
  let m = @Cbor.CborValue::Map([
    (@Cbor.CborValue::Unsigned(1UL), @Cbor.CborValue::Unsigned(2UL)),
    (@Cbor.CborValue::Unsigned(1UL), @Cbor.CborValue::Unsigned(3UL)),
  ])
  assert_eq(
    err_kind_of(() => {
      ignore(@Cbor.encode(m, @Cbor.EncodeOptions::deterministic()))
    }),
    @Cbor.CborErrorKind::DuplicateMapKey,
  )
  assert_eq(enc_hex(m, @Cbor.EncodeOptions::default()), "a201020103")
}

///|
test "strict decode rejects overlong heads and unordered maps" {
  // 0x18 0x00: value 0 in 1-byte argument form (non-minimal).
  assert_eq(
    err_kind_of(() => {
      ignore(@Cbor.decode_strict(hex_to_bytes2("1800"), @Cbor.SortMode::None))
    }),
    @Cbor.CborErrorKind::NonCanonicalEncoding,
  )
  // a2 02 00 01 00: keys 2 then 1 (descending under both orderings).
  assert_eq(
    err_kind_of(() => {
      ignore(
        @Cbor.decode_strict(hex_to_bytes2("a202000100"), @Cbor.SortMode::None),
      )
    }),
    @Cbor.CborErrorKind::NonCanonicalEncoding,
  )
  // Duplicate keys under strict decode.
  assert_eq(
    err_kind_of(() => {
      ignore(
        @Cbor.decode_strict(hex_to_bytes2("a201020103"), @Cbor.SortMode::None),
      )
    }),
    @Cbor.CborErrorKind::DuplicateMapKey,
  )
  // Lenient default accepts unordered/duplicate maps.
  let v = @Cbor.decode_default(hex_to_bytes2("a202000100")) catch {
    e => fail("lenient decode failed: \{e.message()}")
  }
  assert_true(
    @Cbor.cbor_equals(
      v,
      @Cbor.CborValue::Map([
        (@Cbor.CborValue::Unsigned(2UL), @Cbor.CborValue::Unsigned(0UL)),
        (@Cbor.CborValue::Unsigned(1UL), @Cbor.CborValue::Unsigned(0UL)),
      ]),
    ),
  )
}

///|
test "strict ctap2 accepts length-first order that core rejects" {
  // a2 20 00 1864 00: keys -1 (1 byte) then 100 (2 bytes) — CTAP2 order.
  let raw = hex_to_bytes2("a22000186400")
  ignore(
    @Cbor.decode_strict(raw, @Cbor.SortMode::Ctap2) catch {
      e => fail("ctap2 strict should accept: \{e.message()}")
    },
  )
  assert_eq(
    err_kind_of(() => {
      ignore(@Cbor.decode_strict(raw, @Cbor.SortMode::CoreDeterministic))
    }),
    @Cbor.CborErrorKind::NonCanonicalEncoding,
  )
}

///|
test "hostile inputs raise typed errors" {
  let cases : Array[(String, @Cbor.CborErrorKind)] = [
    ("ff", @Cbor.CborErrorKind::UnexpectedBreak),
    ("1c", @Cbor.CborErrorKind::InvalidAdditionalInfo),
    ("f818", @Cbor.CborErrorKind::InvalidSimpleValue),
    ("8201", @Cbor.CborErrorKind::UnexpectedEof),
    ("9bffffffffffffffff", @Cbor.CborErrorKind::MaxElementsExceeded),
    ("62c328", @Cbor.CborErrorKind::InvalidUtf8),
    ("5f5f01ff", @Cbor.CborErrorKind::InvalidIndefiniteChunk),
  ]
  for (hex, kind) in cases {
    assert_eq(
      err_kind_of(() => ignore(@Cbor.decode_default(hex_to_bytes2(hex)))),
      kind,
    )
  }
  // Trailing bytes after a complete item.
  assert_eq(
    err_kind_of(() => ignore(@Cbor.decode_default(hex_to_bytes2("0001")))),
    @Cbor.CborErrorKind::TrailingBytes,
  )
}

///|
test "depth limit enforced and configurable" {
  let deep = Buffer()
  let mut i = 0
  while i < 40 {
    deep.write_byte((0x81).to_byte())
    i += 1
  }
  deep.write_byte((0x00).to_byte())
  assert_eq(
    err_kind_of(() => ignore(@Cbor.decode_default(deep.to_bytes()))),
    @Cbor.CborErrorKind::MaxDepthExceeded,
  )
  let opts = { ..@Cbor.DecodeOptions::default(), max_depth: 64, }
  ignore(
    @Cbor.decode(deep.to_bytes(), opts) catch {
      e => fail("depth 64 should accept 40 levels: \{e.message()}")
    },
  )
}

///|
test "indefinite strings decode and re-encode definite" {
  let v = @Cbor.decode_default(hex_to_bytes2("5f42010243030405ff")) catch {
    e => fail("indef bytes failed: \{e.message()}")
  }
  assert_true(
    @Cbor.cbor_equals(v, @Cbor.CborValue::Bytes(hex_to_bytes2("0102030405"))),
  )
  assert_eq(
    bytes_to_hex2(
      @Cbor.encode_default(v) catch {
        e => fail("re-encode failed: \{e.message()}")
      },
    ),
    "450102030405",
  )
  let t = @Cbor.decode_default(hex_to_bytes2("7f657374726561646d696e67ff")) catch {
    e => fail("indef text failed: \{e.message()}")
  }
  assert_true(@Cbor.cbor_equals(t, @Cbor.CborValue::Text("streaming")))
}

///|
test "standard tag content validation" {
  // Tag 0 with valid RFC 3339 (RFC 8949 example).
  let ok = @Cbor.decode_default(
    hex_to_bytes2("c074323031332d30332d32315432303a30343a30305a"),
  ) catch {
    e => fail("tag0 valid failed: \{e.message()}")
  }
  assert_true(
    @Cbor.cbor_equals(
      ok,
      @Cbor.CborValue::Tag(0UL, @Cbor.CborValue::Text("2013-03-21T20:04:00Z")),
    ),
  )
  // Tag 0 with garbage text.
  assert_eq(
    err_kind_of(() => {
      ignore(@Cbor.decode_default(hex_to_bytes2("c06a6e6f742d612d64617465")))
    }),
    @Cbor.CborErrorKind::UnsupportedValue,
  )
  // Tag 1 with NaN epoch.
  assert_eq(
    err_kind_of(() => ignore(@Cbor.decode_default(hex_to_bytes2("c1f97e00")))),
    @Cbor.CborErrorKind::UnsupportedValue,
  )
}

///|
test "preferred bignum serialization in deterministic modes" {
  let v = @Cbor.CborValue::Tag(
    2UL,
    @Cbor.CborValue::Bytes(hex_to_bytes2("0001")),
  )
  assert_eq(enc_hex(v, @Cbor.EncodeOptions::deterministic()), "01")
  assert_eq(enc_hex(v, @Cbor.EncodeOptions::default()), "c2420001")
}

///|
test "decode_prefix splits COSE-like key from trailing extensions" {
  let cose_bytes = @Cbor.encode_default(
    @Cbor.CborValue::Map([
      (@Cbor.CborValue::Unsigned(1UL), @Cbor.CborValue::Unsigned(2UL)),
      (@Cbor.CborValue::Unsigned(3UL), @Cbor.CborValue::Negative(7UL)),
    ]),
  ) catch {
    e => fail("encode cose failed: \{e.message()}")
  }
  let buf = Buffer()
  buf.write_bytesview(cose_bytes[:])
  buf.write_byte((0xA0).to_byte()) // empty extensions map follows
  let all = buf.to_bytes()
  let (first, consumed) = @Cbor.decode_prefix_at(
    all,
    0,
    @Cbor.DecodeOptions::default(),
  ) catch {
    e => fail("prefix decode failed: \{e.message()}")
  }
  assert_eq(consumed, cose_bytes.length())
  let (ext, consumed2) = @Cbor.decode_prefix_at(
    all,
    consumed,
    @Cbor.DecodeOptions::default(),
  ) catch {
    e => fail("extension decode failed: \{e.message()}")
  }
  assert_eq(consumed2, 1)
  assert_true(@Cbor.cbor_equals(ext, @Cbor.CborValue::Map([])))
  ignore(first)
}

///|
test "diagnostic notation basics" {
  let v = @Cbor.decode_default(hex_to_bytes2("a20102616103")) catch {
    e => fail("decode failed: \{e.message()}")
  }
  assert_eq(@Cbor.to_diagnostic(v), "{1: 2, \"a\": 3}")
  let f = @Cbor.decode_default(hex_to_bytes2("f93e00")) catch {
    e => fail("decode failed: \{e.message()}")
  }
  assert_eq(@Cbor.to_diagnostic(f), "1.5")
  assert_eq(@Cbor.to_diagnostic(@Cbor.CborValue::Float(1.0)), "1.0")
  assert_eq(
    @Cbor.to_diagnostic(
      @Cbor.CborValue::Tag(1UL, @Cbor.CborValue::Unsigned(0UL)),
    ),
    "1(0)",
  )
}

///|
test "invalid simple values rejected at encode" {
  assert_eq(
    err_kind_of(() => ignore(@Cbor.encode_default(@Cbor.CborValue::Simple(24)))),
    @Cbor.CborErrorKind::InvalidSimpleValue,
  )
  assert_eq(
    enc_hex(@Cbor.CborValue::Simple(32), @Cbor.EncodeOptions::default()),
    "f820",
  )
}
