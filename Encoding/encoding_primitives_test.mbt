///|
test "EncodingError: constructors, accessors, Show" {
  let d = @Encoding.EncodingError::decode(
    module_name="Base64",
    "bad char",
    offset=3,
  )
  assert_eq(d.kind(), @Encoding.EncodingErrorKind::Decode)
  assert_eq(d.module_name(), "Base64")
  assert_eq(d.message(), "bad char")
  assert_eq(d.offset(), Some(3))
  assert_true(d.to_string().contains("Base64.Decode at 3"))

  let e = @Encoding.EncodingError::encode(module_name="SchemaBinary", "invalid")
  assert_eq(e.kind(), @Encoding.EncodingErrorKind::Encode)
  assert_eq(e.offset(), None)
  assert_true("\{e}".contains("SchemaBinary.Encode"))
}

///|
test "Base64: encode, encode_unpadded, decode, decode_lenient, decode_string" {
  assert_eq(@Encoding.Base64::encode_string("hello"), "aGVsbG8=")
  assert_eq(@Encoding.Base64::encode(b"Hello"), "SGVsbG8=")
  assert_eq(@Encoding.Base64::encode_unpadded_string("hello"), "aGVsbG8")
  assert_eq(@Encoding.Base64::decode("SGVsbG8="), b"Hello")
  assert_eq(@Encoding.Base64::decode_string("aGVsbG8="), "hello")
  // CRLF ignored in standard decode
  assert_eq(@Encoding.Base64::decode_string("aGVs\r\nbG8="), "hello")
  // Lenient accepts unpadded, URL-safe and CR/LF (Effect: other whitespace
  // is rejected)
  assert_eq(@Encoding.Base64::decode_lenient("aGVs\r\nbG8"), b"hello")
  let spaced : Bytes? = Some(@Encoding.Base64::decode_lenient("  aGVsbG8 \n")) catch {
    _ => None
  }
  assert_eq(spaced, None)
  assert_eq(@Encoding.Base64::decode_lenient("aGVsbG8_"), b"hello?")
  // Invalid length / misplaced '=' rejected
  let bad_len = try {
    let _ = @Encoding.Base64::decode("abc")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(bad_len)
  let bad_pad = try {
    let _ = @Encoding.Base64::decode("a=VsbG8=")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(bad_pad)
}

///|
test "Base64Url: encode, encode_padded, decode, decode_string" {
  assert_eq(@Encoding.Base64Url::encode_string("hello?"), "aGVsbG8_")
  assert_eq(@Encoding.Base64Url::encode_padded_string("fo"), "Zm8=")
  assert_eq(@Encoding.Base64Url::encode_string("fo"), "Zm8")
  assert_eq(@Encoding.Base64Url::decode_string("aGVsbG8_"), "hello?")
  assert_eq(@Encoding.Base64Url::decode_string("Zm8="), "fo")
  assert_eq(@Encoding.Base64Url::decode_string("Zm8"), "fo")
  // '+' and '/' rejected in Base64Url
  let rejected = try {
    let _ = @Encoding.Base64Url::decode("aGVsbG8/")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "Hex: encode, decode, decode_string, random" {
  assert_eq(@Encoding.Hex::encode_string("hello"), "68656c6c6f")
  assert_eq(@Encoding.Hex::encode(b"Hello"), "48656c6c6f")
  assert_eq(@Encoding.Hex::decode("48656C6C6F"), b"Hello")
  assert_eq(@Encoding.Hex::decode_string("68656c6c6f"), "hello")

  let rng1 = @Concurrent.Random::seeded(12345UL)
  let rng2 = @Concurrent.Random::seeded(12345UL)
  let h1 = @Encoding.Hex::random(32, rng=rng1)
  let h2 = @Encoding.Hex::random(32, rng=rng2)
  assert_eq(h1.length(), 32)
  assert_eq(h1, h2)
  assert_eq(@Encoding.Hex::random(0, rng=rng1), "")
  let decoded = @Encoding.Hex::decode(h1)
  assert_eq(decoded.length(), 16)

  let bad_odd = try {
    let _ = @Encoding.Hex::decode("abc")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(bad_odd)
}

///|
test "Property round-trips via Testing::check for Base64, Base64Url, Hex" {
  let gen = @Testing.Gen::ascii_string(max_len=64)
  let r1 = @Testing.check(
    gen,
    fn(s) {
      let b64 = @Encoding.Base64::encode_string(s)
      let dec = @Encoding.Base64::decode_string(b64) catch { _ => return false }
      dec == s
    },
    runs=50,
    seed=42UL,
  )
  assert_true(r1.is_passed())

  let r2 = @Testing.check(
    gen,
    fn(s) {
      let b64u = @Encoding.Base64Url::encode_string(s)
      let dec = @Encoding.Base64Url::decode_string(b64u) catch {
        _ => return false
      }
      dec == s
    },
    runs=50,
    seed=43UL,
  )
  assert_true(r2.is_passed())

  let r3 = @Testing.check(
    gen,
    fn(s) {
      let hx = @Encoding.Hex::encode_string(s)
      let dec = @Encoding.Hex::decode_string(hx) catch { _ => return false }
      dec == s
    },
    runs=50,
    seed=44UL,
  )
  assert_true(r3.is_passed())
}

///|
test "SchemaBinary: codec, strict, direct, fingerprint, dictionary, streaming parser, primitives" {
  let person_schema : @Schema.Schema[(String, Int32, Double, Bool)] = @Schema.Schema::struct4(
    @Schema.Field::required(
      "name",
      @Encoding.SchemaBinary::field_id(@Schema.Schema::string(), 1),
    ),
    @Schema.Field::required("age", @Encoding.SchemaBinary::int32()),
    @Schema.Field::required("score", @Schema.Schema::double()),
    @Schema.Field::required("active", @Schema.Schema::bool()),
    build=(n, a, s, b) => (n, a, s, b),
    deconstruct=p => p,
  )
  let codec = @Encoding.SchemaBinary::to_codec(person_schema)
  let alice = ("Alice", 36, 98.5, true)
  let frame = codec.encode(alice)
  assert_eq(codec.decode(frame), alice)

  // Deterministic encoding check
  assert_eq(codec.encode(alice), frame)

  // Direct codec roundtrip
  let direct = @Encoding.SchemaBinary::to_codec_direct(person_schema)
  assert_eq(direct.decode(direct.encode(alice)), alice)

  // Strict codec rejects unknown fields
  let wide_schema = @Schema.Schema::struct2(
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("extra", @Schema.Schema::int()),
    build=(n, e) => (n, e),
    deconstruct=p => p,
  )
  let narrow_schema = @Schema.Schema::struct1(
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=n => n,
    deconstruct=n => n,
  )
  let wide_bytes = @Encoding.SchemaBinary::encode_unknown_sync(
    wide_schema,
    ("Bob", 99),
  )
  // Default codec ignores extra key
  assert_eq(
    @Encoding.SchemaBinary::to_codec(narrow_schema).decode(wide_bytes),
    "Bob",
  )
  // Strict codec rejects extra key
  let strict_failed = try {
    let _ = @Encoding.SchemaBinary::to_codec_strict(narrow_schema).decode(
      wide_bytes,
    )
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(strict_failed)

  // Fingerprint mismatch rejected
  let fp_bytes = @Encoding.SchemaBinary::to_codec(
    person_schema,
    fingerprint=true,
  ).encode(alice)
  assert_eq(
    @Encoding.SchemaBinary::to_codec(person_schema, fingerprint=true).decode(
      fp_bytes,
    ),
    alice,
  )
  let fp_mismatch = try {
    let _ = @Encoding.SchemaBinary::to_codec(narrow_schema, fingerprint=true).decode(
      fp_bytes,
    )
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(fp_mismatch)

  // Connection-scoped dictionary compression + byte-by-byte streaming parser
  let enc = @Encoding.SchemaBinary::encoder(person_schema, dictionary=true)
  let batch = [
    ("repeated-username-value", 1, 1.25, true),
    ("repeated-username-value", -42, 0.0, false),
    ("repeated-username-value", 100000, -3.5, true),
  ]
  let dict_stream = enc.encode_many(batch[:])
  let plain_stream = @Encoding.SchemaBinary::encode_many_unknown_sync(
    person_schema,
    batch[:],
  )
  assert_true(dict_stream.length() < plain_stream.length())

  let parser = @Encoding.SchemaBinary::parser(person_schema, dictionary=true)
  let decoded : Array[(String, Int32, Double, Bool)] = []
  for i in 0..<dict_stream.length() {
    for item in parser.feed(dict_stream[i:i + 1]) {
      decoded.push(item)
    }
  }
  parser.end()
  assert_eq(decoded, batch)

  // Primitive uint32 / int64 / uint64 schemas
  let u32_codec = @Encoding.SchemaBinary::to_codec(
    @Encoding.SchemaBinary::uint32(),
  )
  assert_eq(u32_codec.decode(u32_codec.encode(4294967295L)), 4294967295L)
  let i64_codec = @Encoding.SchemaBinary::to_codec(
    @Encoding.SchemaBinary::int64(),
  )
  assert_eq(i64_codec.decode(i64_codec.encode(-9000000000L)), -9000000000L)
  let u64_codec = @Encoding.SchemaBinary::to_codec(
    @Encoding.SchemaBinary::uint64(),
  )
  let big = @bigint.BigInt::from_int(123456789)
  assert_eq(u64_codec.decode(u64_codec.encode(big)), big)
}

///|
async test "SchemaBinary: streaming encode, decode, and duplex channels" {
  let schema = @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("msg", @Schema.Schema::string()),
    build=(i, m) => (i, m),
    deconstruct=p => p,
  )
  let loopback : @Stream.Channel[
    Bytes,
    Bytes,
    @Encoding.EncodingError,
    @Encoding.EncodingError,
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[Bytes, @Encoding.EncodingError, Unit] noraise {
      upstream.next()
    }
  })
  let duplex = @Encoding.SchemaBinary::duplex(
    loopback,
    input_schema=schema,
    output_schema=schema,
    dictionary=true,
  )
  let input = [(1, "hello"), (2, "hello"), (3, "world")]
  let out = @Stream.Stream::from_view(input[:])
    .pipe_through_channel(duplex)
    .run_collect()
  assert_eq(out, @Concurrent.Outcome::Success(input))
}
