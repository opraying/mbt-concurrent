// Regression tests for the second audit pass over Encoding: Base64 trailing
// bits, TOML 64-bit integer range, INI section collisions, CSV UTF-16 record
// sizes, TAR ids above Int32 and negative base-256 times, and streaming JSON
// pointer decoding.

///|
test "Base64: unused trailing bits are ignored like Effect" {
  assert_eq(@Encoding.Base64::decode("QR=="), b"A")
  assert_eq(@Encoding.Base64::decode("QQ=="), b"A")
  assert_eq(@Encoding.Base64::decode("QUJ="), b"AB")
  assert_eq(@Encoding.Base64::decode("QUI="), b"AB")
  assert_eq(@Encoding.Base64::decode("//8="), b"\xff\xff")
  assert_eq(@Encoding.Base64::decode("//9="), b"\xff\xff")
  assert_eq(@Encoding.Base64::decode_lenient("QR"), b"A")
  assert_eq(@Encoding.Base64::decode_lenient("QUJ"), b"AB")
  assert_eq(@Encoding.Base64::decode_lenient("-_9"), b"\xfb\xff")
  assert_eq(@Encoding.Base64Url::decode("QR"), b"A")
  assert_eq(@Encoding.Base64Url::decode("QUJ="), b"AB")
  assert_eq(@Encoding.Base64Url::decode("__9"), b"\xff\xff")
  // Encoding is still canonical, and the other validations still apply.
  assert_eq(@Encoding.Base64::encode(b"A"), "QQ==")
  for bad in ["Q===", "QR=", "Q", "QR=A", "Q R="] {
    let failed = try {
      ignore(@Encoding.Base64::decode(bad))
      false
    } catch {
      _ => true
    }
    assert_true(failed, msg=bad)
  }
}

///|
test "Base64: property, any trailing bits decode like the canonical form" {
  let r = @Testing.check(
    @Testing.Gen::zip(
      @Testing.Gen::array_of(@Testing.Gen::int_between(0, 255), max_len=40),
      @Testing.Gen::int_between(0, 15),
    ),
    fn(case_) {
      let (ints, noise) = case_
      let bytes = Bytes::makei(ints.length(), i => ints[i].to_byte())
      let enc = @Encoding.Base64::encode(bytes)
      let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
      let noisy = if enc.has_suffix("==") {
        let idx = enc.length() - 3
        let v = alphabet.find(enc[idx:idx + 1]).unwrap()
        enc[:idx].to_owned() +
        alphabet[v + noise:v + noise + 1].to_owned() +
        "=="
      } else if enc.has_suffix("=") {
        let idx = enc.length() - 2
        let v = alphabet.find(enc[idx:idx + 1]).unwrap()
        enc[:idx].to_owned() +
        alphabet[v + noise % 4:v + noise % 4 + 1].to_owned() +
        "="
      } else {
        enc
      }
      let decoded = @Encoding.Base64::decode(noisy) catch { _ => return false }
      decoded == bytes
    },
    runs=300,
    seed=3UL,
  )
  assert_true(r.is_passed())
}

///|
fn toml_rejects_input(input : String) -> Bool {
  try {
    ignore(@Encoding.Toml::parse(input))
    false
  } catch {
    e => e.kind() == @Encoding.EncodingErrorKind::Decode
  }
}

///|
test "Toml: integers outside the signed 64-bit range are rejected" {
  let v = @Encoding.Toml::parse(
    "max = 9223372036854775807\nmin = -9223372036854775808\nplus = +9_223_372_036_854_775_807\nhex = 0x7FFF_FFFF_FFFF_FFFF\noct = 0o777\nbin = 0b1010\nsmall = 42\n",
  )
  guard v is Object(m) else { fail("expected a table") }
  assert_eq(m["max"].stringify(), "9223372036854775807")
  assert_eq(m["min"].stringify(), "-9223372036854775808")
  assert_eq(m["plus"].stringify(), "9223372036854775807")
  // Hexadecimal integers beyond 2^53 keep their exact value too.
  assert_eq(m["hex"].stringify(), "9223372036854775807")
  assert_eq(m["oct"], Json::number(511.0))
  assert_eq(m["bin"], Json::number(10.0))
  assert_eq(m["small"], Json::number(42.0))
  for
    bad in [
      "a = 9223372036854775808", "a = -9223372036854775809", "a = 99999999999999999999",
      "a = 0x8000000000000000", "a = 0xFFFFFFFFFFFFFFFFFF", "a = 0o1000000000000000000000",
      "a = [1, 9223372036854775808]", "a = { b = -99999999999999999999 }",
    ] {
    assert_true(toml_rejects_input(bad), msg=bad)
  }
  // Floats keep their full range.
  assert_eq(@Encoding.Toml::parse("f = 1e300"), { "f": 1.0e300 })
}

///|
test "Ini: nested sections win over same-named keys in any order" {
  let expected : Json = { "a": { "b": { "x": "1" }, "c": "3" } }
  assert_eq(@Encoding.Ini::parse("[a]\nb = 2\nc = 3\n[a.b]\nx = 1\n"), expected)
  // Before the fix the later shallow section overwrote the nested one.
  assert_eq(@Encoding.Ini::parse("[a.b]\nx = 1\n[a]\nb = 2\nc = 3\n"), expected)
  // A section replaces a root key of the same name.
  assert_eq(@Encoding.Ini::parse("a = 1\n[a]\nb = 2\n"), { "a": { "b": "2" } })
  assert_eq(@Encoding.Ini::parse("a = 1\n[a.b]\nc = 2\n"), {
    "a": { "b": { "c": "2" } },
  })
  // Repeated sections keep merging into one table.
  assert_eq(@Encoding.Ini::parse("[s]\nx = 1\n[t]\n[s]\ny = 2\n"), {
    "s": { "x": "1", "y": "2" },
    "t": {},
  })
}

///|
fn csv_record_size_error(input : String, max : Int32) -> Bool {
  try {
    ignore(@Encoding.Csv::parse_rows(input, max_record_size=max))
    false
  } catch {
    e => e.kind() == @Encoding.CsvErrorKind::RecordSize
  }
}

///|
test "Csv: max_record_size counts UTF-16 code units like Effect" {
  // Two astral characters are four UTF-16 code units.
  assert_true(csv_record_size_error("\u{1F600}\u{1F600}", 3))
  assert_eq(
    @Encoding.Csv::parse_rows("\u{1F600}\u{1F600}", max_record_size=4),
    [["\u{1F600}\u{1F600}"]],
  )
  // Quotes and delimiters count, the record separator does not.
  assert_eq(@Encoding.Csv::parse_rows("\"\u{1F600}\",b\n", max_record_size=6), [
    ["\u{1F600}", "b"],
  ])
  assert_true(csv_record_size_error("\"\u{1F600}\",b\n", 5))
}

///|
async test "Csv: streaming decoder applies the same UTF-16 limit" {
  let res = @Stream.Stream::from_view(["\u{1F600}", "\u{1F600}\n"][:])
    .pipe_through_channel(@Encoding.Csv::decode_string(max_record_size=3))
    .run_collect()
  match res {
    Failure(e) => assert_eq(e.kind(), @Encoding.CsvErrorKind::RecordSize)
    other => fail("expected a RecordSize failure, got \{other}")
  }
}

///|
/// Patch \`len\` bytes at \`offset\` of the first header block and fix its checksum.
fn tar_patch_header(
  archive : Bytes,
  offset : Int32,
  field : Array[Int32],
) -> Bytes {
  let out = FixedArray::makei(archive.length(), i => archive[i])
  for i, b in field {
    out[offset + i] = b.to_byte()
  }
  for i in 148..<156 {
    out[i] = b' '
  }
  let mut sum = 0
  for i in 0..<512 {
    sum += out[i].to_int()
  }
  let digits = FixedArray::make(6, b'0')
  let mut s = sum
  for k in 0..<6 {
    digits[5 - k] = (48 + s % 8).to_byte()
    s = s / 8
  }
  for k in 0..<6 {
    out[148 + k] = digits[k]
  }
  out[154] = b'\x00'
  out[155] = b' '
  Bytes::makei(out.length(), i => out[i])
}

///|
test "Tar: GNU base-256 uid above Int32 and negative mtime decode" {
  let base = @Encoding.Tar::encode_bytes([@Encoding.Tar::file("a.txt", b"x")])
  // uid field (offset 108, 8 bytes) = 4294967294 in base-256.
  let uid_field = [0x80, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFE]
  // mtime field (offset 136, 12 bytes) = -2 in two's complement base-256.
  let mtime_field = [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFE,
  ]
  let patched = tar_patch_header(
    tar_patch_header(base, 108, uid_field),
    136,
    mtime_field,
  )
  let entries = @Encoding.Tar::decode_bytes(patched)
  assert_eq(entries.length(), 1)
  let h = entries[0].header
  assert_eq(h.uid, -1)
  assert_eq(h.pax.get("uid"), Some("4294967294"))
  assert_eq(h.gid, 0)
  assert_eq(h.mtime_secs, -2L)
  assert_eq(entries[0].content, Some(b"x"))
  // Re-encoding preserves both the exact uid and the pre-1970 time.
  let again = @Encoding.Tar::decode_bytes(
    @Encoding.Tar::encode_bytes([
      { header: h, content: entries[0].content, body: entries[0].body, },
    ]),
  )
  assert_eq(again[0].header.uid, -1)
  assert_eq(again[0].header.pax.get("uid"), Some("4294967294"))
  assert_eq(again[0].header.mtime_secs, -2L)
  // Negative base-256 values are still rejected for unsigned fields.
  let neg_uid = tar_patch_header(base, 108, [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
  ])
  let rejected = try {
    ignore(@Encoding.Tar::decode_bytes(neg_uid))
    false
  } catch {
    e => e.kind() == @Encoding.TarErrorKind::InvalidHeader
  }
  assert_true(rejected)
}

///|
test "Tar: PAX ids above Int32 round-trip and negative ids are rejected" {
  let big = @Encoding.Tar::file(
    "big",
    b"",
    uid=-1,
    gid=-1,
    pax=Map::from_array([("uid", "5000000000"), ("gid", "4294967295")]),
  )
  let back = @Encoding.Tar::decode_bytes(@Encoding.Tar::encode_bytes([big]))
  assert_eq(back[0].header.uid, -1)
  assert_eq(back[0].header.gid, -1)
  assert_eq(back[0].header.pax.get("uid"), Some("5000000000"))
  assert_eq(back[0].header.pax.get("gid"), Some("4294967295"))
  // Ids that fit Int32 are reported directly, even above the 7-digit octal field.
  let mid = @Encoding.Tar::file("mid", b"", uid=2147483647, gid=3000000)
  let mid_back = @Encoding.Tar::decode_bytes(@Encoding.Tar::encode_bytes([mid]))
  assert_eq(mid_back[0].header.uid, 2147483647)
  assert_eq(mid_back[0].header.gid, 3000000)
  assert_eq(mid_back[0].header.pax.get("uid"), None)
  // An explicit header id wins over a stale PAX record.
  let stale = @Encoding.Tar::file(
    "stale",
    b"",
    uid=1000,
    pax=Map::from_array([("uid", "5000000000")]),
  )
  let stale_back = @Encoding.Tar::decode_bytes(
    @Encoding.Tar::encode_bytes([stale]),
  )
  assert_eq(stale_back[0].header.uid, 1000)
  assert_eq(stale_back[0].header.pax.get("uid"), None)
  // A negative id without its exact PAX value used to produce an archive the
  // decoder rejects ("uid=-5"); it is now an encode error.
  for
    entry in [
      @Encoding.Tar::file("neg", b"", uid=-5),
      @Encoding.Tar::directory("negdir/", gid=-1),
      @Encoding.Tar::file(
        "badpax",
        b"",
        uid=-1,
        pax=Map::from_array([("uid", "x")]),
      ),
    ] {
    let failed = try {
      ignore(@Encoding.Tar::encode_bytes([entry]))
      false
    } catch {
      e => e.kind() == @Encoding.TarErrorKind::InvalidHeader
    }
    assert_true(failed, msg=entry.header.path)
  }
}

///|
test "JsonArray pointer: max_depth is per value, not the whole document" {
  let doc = "{\"a\":{\"b\":{\"items\":[[1],[2]]}}}"
  assert_eq(
    @Encoding.JsonArray::parse_string(doc, pointer="/a/b/items", max_depth=1),
    [[1], [2]],
  )
  let too_deep = try {
    ignore(
      @Encoding.JsonArray::parse_string(doc, pointer="/a/b/items", max_depth=0),
    )
    ""
  } catch {
    e => e.message()
  }
  assert_true(too_deep.contains("exceeded max_depth"), msg=too_deep)
  // Values outside the selected array are limited too.
  let outside = try {
    ignore(
      @Encoding.JsonArray::parse_string(
        "{\"skip\":[[[1]]],\"items\":[1]}",
        pointer="/items",
        max_depth=2,
      ),
    )
    ""
  } catch {
    e => e.message()
  }
  assert_true(
    outside.contains("Value outside the selected array at \"/skip\""),
    msg=outside,
  )
}

///|
test "JsonArray pointer: max_element_size bounds skipped values and keys" {
  let skipped = try {
    ignore(
      @Encoding.JsonArray::parse_string(
        "{\"skip\":\"0123456789\",\"items\":[1]}",
        pointer="/items",
        max_element_size=8,
      ),
    )
    None
  } catch {
    e => Some(e)
  }
  assert_eq(
    skipped.map(e => e.kind()),
    Some(@Encoding.JsonArrayErrorKind::Limit),
  )
  assert_eq(skipped.map(e => e.offset()), Some(Some(8)))
  let long_key = try {
    ignore(
      @Encoding.JsonArray::parse_string(
        "{\"a-very-long-key\":1,\"items\":[1]}",
        pointer="/items",
        max_element_size=8,
      ),
    )
    ""
  } catch {
    e => e.message()
  }
  assert_true(long_key.has_prefix("Key in \"\""), msg=long_key)
  assert_eq(
    @Encoding.JsonArray::parse_string(
      "{\"s\":\"0123\",\"it\":[\"abc\",2]}",
      pointer="/it",
      max_element_size=6,
    ),
    ["abc", 2],
  )
}

///|
test "JsonArray pointer: structural and pointer errors" {
  let kind_of = fn(
    text : String,
    pointer : String,
  ) -> @Encoding.JsonArrayErrorKind? {
    try {
      ignore(@Encoding.JsonArray::parse_string(text, pointer~))
      None
    } catch {
      e => Some(e.kind())
    }
  }
  assert_eq(kind_of("{\"a\":[1],\"a\":[2]}", "/a"), Some(Pointer))
  assert_eq(kind_of("{\"a\":{\"x\":1}}", "/a"), Some(Pointer))
  assert_eq(kind_of("{\"a\":1}", "/a/b"), Some(Pointer))
  assert_eq(kind_of("[[1]]", "/1"), Some(Pointer))
  assert_eq(kind_of("[[1]]", "/x"), Some(Pointer))
  assert_eq(kind_of("{\"a\":[1]} x", "/a"), Some(Syntax))
  assert_eq(kind_of("{\"a\":[1]", "/a"), Some(Syntax))
  assert_eq(kind_of("{\"a\":[1,]}", "/a"), Some(Syntax))
  assert_eq(kind_of("{\"b\":tru,\"a\":[1]}", "/a"), Some(Syntax))
  assert_eq(kind_of("", "/a"), Some(Syntax))
  // The first occurrence of a key not on the pointer may repeat freely.
  assert_eq(
    @Encoding.JsonArray::parse_string(
      "\u{feff}{\"x\":1,\"x\":2,\"a\":[3]}",
      pointer="/a",
    ),
    [3],
  )
  // An empty target array and escaped keys.
  assert_eq(@Encoding.JsonArray::parse_string("{\"a\":[]}", pointer="/a"), [])
  assert_eq(
    @Encoding.JsonArray::parse_string("{\"k\\\"q\":[true]}", pointer="/k\"q"),
    [true],
  )
}

///|
async test "JsonArray pointer: elements stream before the document ends" {
  // The upstream fails after two elements: the elements are emitted first
  // instead of being buffered until the end of the document.
  let res = @Stream.Stream::from_view(
      ["{\"meta\":{\"n\":1},\"items\":[1,", "2,"][:],
    )
    .concat(
      @Stream.Stream::fail(
        @Encoding.JsonArrayError(kind=Syntax, message="cut", offset=None),
      ),
    )
    .pipe_through_channel(@Encoding.JsonArray::decode_string(pointer="/items"))
    .take(2)
    .run_collect()
  assert_eq(res, @Concurrent.Outcome::Success([1, 2]))
}

///|
async test "JsonArray pointer: chunked decode equals parse_string at every chunk size" {
  let doc = "{\"before\":{\"x\":[1,{\"y\":\"a,]}\"}]},\"data\":{\"items\":[1,\"two\",{\"three\":[3]},null,-4.5e1,\"\\u00e9\\\"\"]},\"after\":true}"
  let expected = @Encoding.JsonArray::parse_string(doc, pointer="/data/items")
  assert_eq(expected.length(), 6)
  for size in 1..<=17 {
    let chunks : Array[String] = []
    let mut pos = 0
    while pos < doc.length() {
      let end = if pos + size > doc.length() {
        doc.length()
      } else {
        pos + size
      }
      chunks.push(doc[pos:end].to_owned())
      pos = end
    }
    let res = @Stream.Stream::from_view(chunks[:])
      .pipe_through_channel(
        @Encoding.JsonArray::decode_string(pointer="/data/items"),
      )
      .run_collect()
    assert_eq(
      res,
      @Concurrent.Outcome::Success(expected),
      msg="chunk size \{size}",
    )
  }
}
