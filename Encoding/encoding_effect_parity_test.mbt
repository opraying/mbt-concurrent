///|
fn repeat_str(s : String, n : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<n {
    buf.write_string(s)
  }
  buf.to_string()
}

///|
fn split_bytes_chunks(bytes : Bytes, chunk_size : Int32) -> Array[Bytes] {
  let out : Array[Bytes] = []
  let mut i = 0
  while i < bytes.length() {
    let end = if i + chunk_size < bytes.length() {
      i + chunk_size
    } else {
      bytes.length()
    }
    out.push(bytes[i:end].to_owned())
    i = end
  }
  out
}

///|
fn make_ustar_block_with_checksum(
  name : String,
  typeflag : Byte,
  size : Int64,
) -> Bytes {
  let block : FixedArray[Byte] = FixedArray::make(512, b'\x00')
  let name_bytes = @utf8.encode(name)
  for i in 0..<name_bytes.length() {
    if i < 100 {
      block[i] = name_bytes[i]
    }
  }
  // mode = 0000644\0
  let mode_b = b"0000644\x00"
  for i in 0..<8 {
    block[100 + i] = mode_b[i]
  }
  // uid & gid = 0000000\0
  let zero8 = b"0000000\x00"
  for i in 0..<8 {
    block[108 + i] = zero8[i]
    block[116 + i] = zero8[i]
  }
  // size (11 octal digits + NUL)
  let mut cur = size
  for i in 0..<11 {
    block[124 + 10 - i] = (48 + (cur & 7L).to_int()).to_byte()
    cur = cur >> 3
  }
  block[135] = b'\x00'
  // mtime = 00000000000\0
  for i in 0..<11 {
    block[136 + i] = b'0'
  }
  block[147] = b'\x00'
  // checksum placeholder spaces
  for i in 148..<156 {
    block[i] = b' '
  }
  block[156] = typeflag
  // magic "ustar\0" + "00"
  let magic = b"ustar\x0000"
  for i in 0..<8 {
    block[257 + i] = magic[i]
  }
  let mut sum = 0
  for i in 0..<512 {
    sum += block[i].to_int()
  }
  let mut c = sum
  for i in 0..<6 {
    block[148 + 5 - i] = (48 + (c & 7)).to_byte()
    c = c >> 3
  }
  block[154] = b'\x00'
  block[155] = b' '
  Bytes::from_array(block)
}

///|
fn make_pax_record_bytes(key : String, value : String) -> Bytes {
  let payload = " \{key}=\{value}\n"
  let payload_bytes = @utf8.encode(payload)
  let mut total = payload_bytes.length() + 1
  while true {
    let len_str = total.to_string()
    let candidate = len_str.length() + payload_bytes.length()
    if candidate == total {
      return @utf8.encode(len_str + payload)
    }
    total = candidate
  }
  b""
}

// =============================================================================
// Base64 parity tests
// =============================================================================

///|
test "Base64 parity: binary subarrays with and without padding" {
  let bytes : Bytes = b"\x2a\xfb\xff\x80\x2a"
  let vectors = ["", "+w==", "+/8=", "+/+A"]
  for i in 0..<vectors.length() {
    let view = bytes[1:1 + i]
    assert_eq(@Encoding.Base64::encode(view), vectors[i])
    assert_eq(@Encoding.Base64::decode(vectors[i]), view.to_owned())
  }
}

///|
test "Base64 parity: CRLF stripping and emoji UTF-8 decode" {
  assert_eq(@Encoding.Base64::decode("SGVs\r\nbG8="), b"Hello")
  assert_eq(@Encoding.Base64::decode_string("8J+Riw=="), "👋")
  assert_eq(@Encoding.Base64::encode_string("👋"), "8J+Riw==")
}

///|
test "Base64 parity: rejects invalid length, misplaced padding, and invalid chars" {
  let bad_len = try {
    let _ = @Encoding.Base64::decode("abc")
    None
  } catch {
    err => Some(err)
  }
  match bad_len {
    Some(e) => {
      assert_eq(e.kind(), @Encoding.EncodingErrorKind::Decode)
      assert_eq(e.module_name(), "Base64")
    }
    None => fail("expected Base64 decode error for 'abc'")
  }
  for bad in ["ab=c", "!!!!", "A===", "===="] {
    let failed = try {
      let _ = @Encoding.Base64::decode(bad)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Base64", ..) => true
      _ => false
    }
    assert_true(failed)
  }
}

// =============================================================================
// Base64Url parity tests
// =============================================================================

///|
test "Base64Url parity: encodes and decodes padded/unpadded bytes and emoji" {
  assert_eq(@Encoding.Base64Url::encode_string("hello?"), "aGVsbG8_")
  assert_eq(@Encoding.Base64Url::encode(b"\xfb\xff"), "-_8")
  assert_eq(@Encoding.Base64Url::decode("SGVsbG8_"), b"Hello?")
  assert_eq(@Encoding.Base64Url::decode("-_8="), b"\xfb\xff")
  assert_eq(@Encoding.Base64Url::decode_string("8J-Riw"), "👋")
  assert_eq(@Encoding.Base64Url::decode_string("8J-Riw=="), "👋")
}

///|
test "Base64Url parity: rejects standard alphabet and malformed lengths" {
  let bad_alpha = try {
    let _ = @Encoding.Base64Url::decode("+/8=")
    None
  } catch {
    err => Some(err)
  }
  match bad_alpha {
    Some(e) => {
      assert_eq(e.kind(), @Encoding.EncodingErrorKind::Decode)
      assert_eq(e.module_name(), "Base64Url")
    }
    None => fail("expected Base64Url error for '+/8='")
  }
  let bad_len = try {
    let _ = @Encoding.Base64Url::decode("a")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, module_name="Base64Url", ..) => true
    _ => false
  }
  assert_true(bad_len)
}

///|
test "Base64Url parity: rejects malformed padding" {
  for
    input in [
      "SGVsbG8_=", "SGVsbG8_==", "AAAA=", "AAAA==", "AAA==", "A===", "AA=A", "====",
      "=", "==",
    ] {
    let rejected = try {
      let _ = @Encoding.Base64Url::decode(input)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Base64Url", ..) => true
      _ => false
    }
    assert_true(rejected)
  }
}

// =============================================================================
// Hex parity tests
// =============================================================================

///|
test "Hex parity: encodes lowercase, decodes mixed case and emoji UTF-8" {
  assert_eq(@Encoding.Hex::encode_string("hello"), "68656c6c6f")
  assert_eq(@Encoding.Hex::encode(b"Hello"), "48656c6c6f")
  assert_eq(@Encoding.Hex::decode("48656C6c6F"), b"Hello")
  assert_eq(@Encoding.Hex::decode_string("f09f918b"), "👋")
}

///|
test "Hex parity: rejects odd lengths and non-hex chars, generates lowercase hex" {
  let odd = try {
    let _ = @Encoding.Hex::decode("abc")
    None
  } catch {
    err => Some(err)
  }
  match odd {
    Some(e) => {
      assert_eq(e.kind(), @Encoding.EncodingErrorKind::Decode)
      assert_eq(e.module_name(), "Hex")
    }
    None => fail("expected Hex error for odd length")
  }
  let bad = try {
    let _ = @Encoding.Hex::decode("zz")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, module_name="Hex", ..) => true
    _ => false
  }
  assert_true(bad)
  for n in [0, 8, 16, 32] {
    let s = @Encoding.Hex::random(n, rng=@Concurrent.Random::seeded(99UL))
    assert_eq(s.length(), n)
    for ch in s {
      assert_true((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))
    }
  }
}

// =============================================================================
// Ini parity tests
// =============================================================================

///|
test "Ini parity: sections, arrays, and scalar values" {
  let doc = "\nenabled=true\nmissing=null\nname=effect\ntag[]=one\ntag[]=two\n\n[database.pool]\nsize=10\n"
  let parsed = @Encoding.Ini::parse(doc)
  match parsed {
    Object(root) => {
      assert_eq(root.get("enabled"), Some(@json.Json::boolean(true)))
      assert_eq(root.get("missing"), Some(@json.Json::null()))
      assert_eq(root.get("name"), Some(@json.Json::string("effect")))
      assert_eq(
        root.get("tag"),
        Some(
          @json.Json::array([
            @json.Json::string("one"),
            @json.Json::string("two"),
          ]),
        ),
      )
      match root.get("database") {
        Some(Object(db)) =>
          match db.get("pool") {
            Some(Object(pool)) =>
              assert_eq(pool.get("size"), Some(@json.Json::string("10")))
            other =>
              fail("expected pool object, got \{@debug.to_string(other)}")
          }
        other =>
          fail("expected database object, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected object, got \{@debug.to_string(other)}")
  }
}

///|
test "Ini parity: quoted values, comments, escaped section dots, and quoted dot sections" {
  let doc = "\nplain=value ; comment\nquoted=\"value # retained\"\n[a\\.b]\nkey=yes\n[\"c.d\"]\nval=ok\n['e.f']\nval=single\n[nested.\"g.h\"]\nx=1\n"
  match @Encoding.Ini::parse(doc) {
    Object(root) => {
      assert_eq(root.get("plain"), Some(@json.Json::string("value")))
      assert_eq(
        root.get("quoted"),
        Some(@json.Json::string("value # retained")),
      )
      match root.get("a.b") {
        Some(Object(ab)) =>
          assert_eq(ab.get("key"), Some(@json.Json::string("yes")))
        other => fail("expected a.b object, got \{@debug.to_string(other)}")
      }
      match root.get("c.d") {
        Some(Object(cd)) =>
          assert_eq(cd.get("val"), Some(@json.Json::string("ok")))
        other => fail("expected c.d object, got \{@debug.to_string(other)}")
      }
      match root.get("e.f") {
        Some(Object(ef)) =>
          assert_eq(ef.get("val"), Some(@json.Json::string("single")))
        other => fail("expected e.f object, got \{@debug.to_string(other)}")
      }
      match root.get("nested") {
        Some(Object(n)) =>
          match n.get("g.h") {
            Some(Object(gh)) =>
              assert_eq(gh.get("x"), Some(@json.Json::string("1")))
            other => fail("expected g.h object, got \{@debug.to_string(other)}")
          }
        other => fail("expected nested object, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected object, got \{@debug.to_string(other)}")
  }
}

///|
test "Ini parity: trailing backslashes in unquoted values and section names" {
  let doc = "only = \\\n[C:\\]\nkey = yes"
  match @Encoding.Ini::parse(doc) {
    Object(root) => {
      assert_eq(root.get("only"), Some(@json.Json::string("\\")))
      match root.get("C:\\") {
        Some(Object(sec)) =>
          assert_eq(sec.get("key"), Some(@json.Json::string("yes")))
        other => fail("expected C:\\ object, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected object, got \{@debug.to_string(other)}")
  }
}

///|
test "Ini parity: non-BMP emoji UTF-16 safety in keys, values, and quoted sections" {
  let doc = "👋 = \"🎉 # keep\" # inline comment\n[\"🚀.🌟\"]\na👋b = '🔥'\n"
  match @Encoding.Ini::parse(doc) {
    Object(root) => {
      assert_eq(root.get("👋"), Some(@json.Json::string("🎉 # keep")))
      match root.get("🚀.🌟") {
        Some(Object(sec)) =>
          assert_eq(sec.get("a👋b"), Some(@json.Json::string("🔥")))
        other => fail("expected emoji section, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected object, got \{@debug.to_string(other)}")
  }
}

// =============================================================================
// Ndjson parity tests
// =============================================================================

///|
async test "Ndjson parity: decode handles leading BOM, chunk-split CRLF, and bare CR" {
  let bom_first = Buffer()
  bom_first.write_bytesview(b"\xef\xbb\xbf")
  bom_first.write_bytesview(@utf8.encode("1\r"))
  let chunks = [
    bom_first.to_bytes(),
    @utf8.encode("\n2\r"),
    @utf8.encode("3\n"),
  ]
  let values = @Stream.Stream::from_view(chunks[:])
    .pipe_through_channel(@Encoding.Ndjson::decode())
    .run_collect()
  assert_eq(
    values,
    @Concurrent.Outcome::Success([
      @json.Json::number(1.0),
      @json.Json::number(2.0),
      @json.Json::number(3.0),
    ]),
  )

  // Split UTF-8 BOM across chunks
  let split_bom = [b"\xef", b"\xbb\xbf42\r", b"\n99"]
  let values2 = @Stream.Stream::from_view(split_bom[:])
    .pipe_through_channel(@Encoding.Ndjson::decode())
    .run_collect()
  assert_eq(
    values2,
    @Concurrent.Outcome::Success([
      @json.Json::number(42.0),
      @json.Json::number(99.0),
    ]),
  )

  // Sync parse_all with BOM, CRLF, and bare CR
  let sync_vals = @Encoding.Ndjson::parse_all("\u{feff}1\r\n2\r3\n")
  assert_eq(sync_vals, [
    @json.Json::number(1.0),
    @json.Json::number(2.0),
    @json.Json::number(3.0),
  ])
}

///|
async test "Ndjson parity: decode fails over max_line_bytes in UTF-8 bytes before reading upstream" {
  let collected : Array[@json.Json] = []
  let upstream : @Stream.Stream[Bytes, @Encoding.NdjsonError] = @Stream.Stream::succeed(
    @utf8.encode("\"é\"\r\n\"éé"),
  ).concat(
    @Stream.Stream::fail(
      @Encoding.NdjsonError(
        kind=Unpack,
        reason=Some(InvalidJson),
        unterminated=false,
        message="read past the oversized line",
      ),
    ),
  )
  let outcome = upstream
    .pipe_through_channel(@Encoding.Ndjson::decode(max_line_bytes=4))
    .run_for_each(fn(v) {
      collected.push(v)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(collected, [@json.Json::string("é")])
  match outcome {
    Failure(err) =>
      assert_eq(err.reason(), Some(@Encoding.NdjsonErrorReason::LineTooLarge))
    other => fail("expected LineTooLarge failure, got \{other}")
  }
}

///|
async test "Ndjson parity: decode_string handles BOM, split CRLF, bare CR, and UTF-8 byte limit" {
  let values = @Stream.Stream::from_view(["\u{feff}1\r", "\n2\r", "3\n"][:])
    .pipe_through_channel(@Encoding.Ndjson::decode_string())
    .run_collect()
  assert_eq(
    values,
    @Concurrent.Outcome::Success([
      @json.Json::number(1.0),
      @json.Json::number(2.0),
      @json.Json::number(3.0),
    ]),
  )

  // "é" is 4 UTF-8 bytes (fits max_line_bytes=4), "\"éé" is 5 UTF-8 bytes (3 chars, exceeds 4!)
  let seen : Array[@json.Json] = []
  let res = @Stream.Stream::succeed("\"é\"\r\n\"éé")
    .pipe_through_channel(@Encoding.Ndjson::decode_string(max_line_bytes=4))
    .run_for_each(fn(v) {
      seen.push(v)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(seen, [@json.Json::string("é")])
  match res {
    Failure(err) =>
      assert_eq(err.reason(), Some(@Encoding.NdjsonErrorReason::LineTooLarge))
    other => fail("expected LineTooLarge failure, got \{other}")
  }
}

///|
async test "Ndjson parity: decode_schema across byte chunks and InvalidUtf8/InvalidJson errors" {
  let schema = @Schema.Schema::struct1(
    @Schema.Field::required("foo", @Schema.Schema::string()),
    build=s => s,
    deconstruct=s => s,
  )
  let raw = @utf8.encode("{\"foo\":\"bar\"}\n")
  let decoded = @Stream.Stream::from_view(split_bytes_chunks(raw, 3)[:])
    .pipe_through_channel(@Encoding.Ndjson::decode_schema(schema))
    .run_collect()
  assert_eq(decoded, @Concurrent.Outcome::Success(["bar"]))

  // Invalid UTF-8 line
  let bad_utf8 = @Stream.Stream::succeed(b"\xff\xfe\n")
    .pipe_through_channel(@Encoding.Ndjson::decode())
    .run_collect()
  match bad_utf8 {
    Failure(err) =>
      assert_eq(err.reason(), Some(@Encoding.NdjsonErrorReason::InvalidUtf8))
    other => fail("expected InvalidUtf8, got \{other}")
  }

  // Unterminated invalid JSON line sets unterminated=true
  let bad_json = @Stream.Stream::succeed("{\"a\":")
    .pipe_through_channel(@Encoding.Ndjson::decode_string())
    .run_collect()
  match bad_json {
    Failure(err) => {
      assert_eq(err.reason(), Some(@Encoding.NdjsonErrorReason::InvalidJson))
      assert_true(err.unterminated())
    }
    other => fail("expected InvalidJson, got \{other}")
  }
}

// =============================================================================
// Sse parity tests
// =============================================================================

///|
test "Sse parity: mixed CRLF/LF, chunk-split CRLF, and retained last_event_id" {
  let ev1 : Array[@Encoding.SseAnyEvent] = []
  let p1 = @Encoding.Sse::make_parser(e => ev1.push(e))
  assert_eq(p1.feed("data: first\r\ndata: second\n\n"), None)
  assert_eq(ev1, [
    @Encoding.SseAnyEvent::Event({
      event: "message",
      id: None,
      data: "first\nsecond",
    }),
  ])

  let ev2 : Array[@Encoding.SseAnyEvent] = []
  let p2 = @Encoding.Sse::make_parser(e => ev2.push(e))
  assert_eq(p2.feed("data: fir"), None)
  assert_eq(p2.feed("st\r"), None)
  assert_eq(p2.feed("\ndata: second\n\n"), None)
  assert_eq(ev2, [
    @Encoding.SseAnyEvent::Event({
      event: "message",
      id: None,
      data: "first\nsecond",
    }),
  ])

  let ev3 : Array[@Encoding.SseAnyEvent] = []
  let p3 = @Encoding.Sse::make_parser(e => ev3.push(e))
  assert_eq(p3.feed("id: 1\ndata: first\n\ndata: second\n\n"), None)
  assert_eq(ev3, [
    @Encoding.SseAnyEvent::Event({
      event: "message",
      id: Some("1"),
      data: "first",
    }),
    @Encoding.SseAnyEvent::Event({
      event: "message",
      id: Some("1"),
      data: "second",
    }),
  ])
}

///|
test "Sse parity: encoder round-trips empty data, CR/CRLF/LF trailing newline, and non-BMP emoji" {
  let enc = @Encoding.Sse::encoder()

  // Empty data round-trip
  let empty_ev : @Encoding.SseAnyEvent = Event({
    event: "message",
    id: None,
    data: "",
  })
  let out1 : Array[@Encoding.SseAnyEvent] = []
  assert_eq(
    @Encoding.Sse::make_parser(e => out1.push(e)).feed(enc.write(empty_ev)),
    None,
  )
  assert_eq(out1, [empty_ev])

  // CR, CRLF, LF and trailing empty line
  let mixed_ev : @Encoding.SseAnyEvent = Event({
    event: "message",
    id: None,
    data: "10%\r50%\r\ndone\n",
  })
  let out2 : Array[@Encoding.SseAnyEvent] = []
  assert_eq(
    @Encoding.Sse::make_parser(e => out2.push(e)).feed(enc.write(mixed_ev)),
    None,
  )
  assert_eq(out2, [
    @Encoding.SseAnyEvent::Event({
      event: "message",
      id: None,
      data: "10%\n50%\ndone\n",
    }),
  ])

  // Non-BMP emoji in encoder and parser (including emoji before ':' in unknown field)
  let emoji_ev : @Encoding.SseAnyEvent = Event({
    event: "🚀",
    id: Some("🌟"),
    data: "👋\n🎉\r\n🚀",
  })
  let out3 : Array[@Encoding.SseAnyEvent] = []
  let wire = enc.write(emoji_ev)
  let p3 = @Encoding.Sse::make_parser(e => out3.push(e))
  assert_eq(p3.feed("👋: ignored\n" + wire), None)
  assert_eq(out3, [
    @Encoding.SseAnyEvent::Event({
      event: "🚀",
      id: Some("🌟"),
      data: "👋\n🎉\n🚀",
    }),
  ])
}

///|
test "Sse parity: strips leading BOM after empty chunk, empty event defaults to message, ignores bad retry" {
  let events : Array[@Encoding.SseAnyEvent] = []
  let parser = @Encoding.Sse::make_parser(e => events.push(e))
  assert_eq(parser.feed(""), None)
  assert_eq(parser.feed("\u{feff}data: ok\n\n"), None)
  assert_eq(parser.feed("event:\ndata: msg\n\n"), None)
  assert_eq(events, [
    @Encoding.SseAnyEvent::Event({ event: "message", id: None, data: "ok", }),
    @Encoding.SseAnyEvent::Event({ event: "message", id: None, data: "msg", }),
  ])

  let retries : Array[@Encoding.SseAnyEvent] = []
  for bad in ["123x", "+123", "-123", "1.5"] {
    let p = @Encoding.Sse::make_parser(e => retries.push(e))
    assert_eq(p.feed("retry: \{bad}\n"), None)
  }
  assert_eq(retries, [])
}

///|
test "Sse parity: long line split across 7-char chunks" {
  let events : Array[@Encoding.SseAnyEvent] = []
  let parser = @Encoding.Sse::make_parser(e => events.push(e))
  let value = repeat_str("x", 2000)
  let input = "event: big\ndata: \{value}\n\n"
  let mut i = 0
  while i < input.length() {
    let end = if i + 7 < input.length() { i + 7 } else { input.length() }
    assert_eq(parser.feed(input[i:end]), None)
    i = end
  }
  assert_eq(events, [
    @Encoding.SseAnyEvent::Event({ event: "big", id: None, data: value, }),
  ])
}

///|
test "Sse parity: discards rest of chunk when on_event calls reset()" {
  let data_seen : Array[String] = []
  let parser_ref : Ref[@Encoding.SseParser?] = Ref(None)
  let parser = @Encoding.Sse::make_parser(fn(ev) {
    match ev {
      Event(e) => {
        data_seen.push(e.data)
        if e.data == "a" {
          match parser_ref.val {
            Some(p) => p.reset()
            None => ()
          }
        }
      }
      Retry(_) => ()
    }
  })
  parser_ref.val = Some(parser)
  assert_eq(parser.feed("data: a\n\ndata: b\n\n"), None)
  assert_eq(parser.feed("data: fresh\n\n"), None)
  assert_eq(data_seen, ["a", "fresh"])
}

///|
async test "Sse parity: max_event_size counts payload + pending line, resets BOM state on EventTooLarge" {
  // 1. Unterminated line exceeding max_event_size
  let err1 = @Stream.Stream::succeed("12345")
    .pipe_through_channel(@Encoding.Sse::decode(max_event_size=4))
    .run_collect()
  match err1 {
    Failure(e) =>
      assert_eq(e.reason(), @Encoding.SseErrorReason::EventTooLarge(4))
    other => fail("expected EventTooLarge(4), got \{other}")
  }

  // 2. Fragmented pending lines + buffered payload exceeding max_event_size=10 and recovering with BOM
  let events : Array[@Encoding.SseAnyEvent] = []
  let parser = @Encoding.Sse::make_parser(
    e => events.push(e),
    max_event_size=10,
  )
  assert_eq(parser.feed("data: a\n"), None)
  assert_eq(parser.feed("data:"), None)
  assert_eq(parser.feed(" bc"), None)
  match parser.feed("d") {
    Some(e) =>
      assert_eq(e.reason(), @Encoding.SseErrorReason::EventTooLarge(10))
    None => fail("expected EventTooLarge(10)")
  }
  assert_eq(parser.feed("\u{feff}data: x\n\n"), None)
  assert_eq(events, [
    @Encoding.SseAnyEvent::Event({ event: "message", id: None, data: "x", }),
  ])

  // 3. Buffered payload exceeding max_event_size=3
  let err3 = @Stream.Stream::from_view(["data: a\n", "data: b\n"][:])
    .pipe_through_channel(@Encoding.Sse::decode(max_event_size=3))
    .run_collect()
  match err3 {
    Failure(e) =>
      assert_eq(e.reason(), @Encoding.SseErrorReason::EventTooLarge(3))
    other => fail("expected EventTooLarge(3), got \{other}")
  }

  // 4. Pending state just under max_event_size=10 succeeds
  let ok = @Stream.Stream::from_view(["data: a\ndata: b", "\n\n"][:])
    .pipe_through_channel(@Encoding.Sse::decode(max_event_size=10))
    .run_collect()
  assert_eq(
    ok,
    @Concurrent.Outcome::Success([{ event: "message", id: None, data: "a\nb", }]),
  )
}

// =============================================================================
// JsonArray parity tests
// =============================================================================

///|
async test "JsonArray parity: agrees across chunk splits for valid and invalid arrays" {
  let valid = [
    " \t\r\n[] ", "[1, -2.5e+3, true, false, null]", "[\"[]{},:\\\"\", \"\\\\\"]",
    "[{\"a\": [1, {\"b\": \"]}\"}]}, [[], {}]]", "\r\n[1,\r\n2\r]\n",
  ]
  for input in valid {
    let expected = @Encoding.JsonArray::parse_string(input)
    let single_chars : Array[String] = []
    for ch in input {
      single_chars.push(ch.to_string())
    }
    let decoded = @Stream.Stream::from_view(single_chars[:])
      .pipe_through_channel(@Encoding.JsonArray::decode_string())
      .run_collect()
    assert_eq(decoded, @Concurrent.Outcome::Success(expected))
  }
  for bad in ["", "[1,]", "[1 2]", "[1", "[1]]", "[1]x"] {
    let res = @Stream.Stream::succeed(bad)
      .pipe_through_channel(@Encoding.JsonArray::decode_string())
      .run_collect()
    match res {
      Failure(e) => assert_eq(e.kind(), @Encoding.JsonArrayErrorKind::Syntax)
      other => fail("expected Syntax error for '\{bad}', got \{other}")
    }
  }
}

///|
async test "JsonArray parity: strips leading BOM and decodes UTF-8 split at every byte" {
  let bom_res = @Stream.Stream::from_view(["\u{feff}", "[1]"][:])
    .pipe_through_channel(@Encoding.JsonArray::decode_string())
    .run_collect()
  assert_eq(bom_res, @Concurrent.Outcome::Success([@json.Json::number(1.0)]))

  let encoded = @utf8.encode(
    "\u{feff}[\"é\", \"😀\", {\"ключ\": \"値\"}]",
  )
  let expected_obj : Map[String, @json.Json] = Map([
    ("ключ", @json.Json::string("値")),
  ])
  let expected : Array[@json.Json] = [
    @json.Json::string("é"),
    @json.Json::string("😀"),
    @json.Json::object(expected_obj),
  ]
  for i in 0..<=encoded.length() {
    let res = @Stream.Stream::from_view(
        [encoded[:i].to_owned(), encoded[i:].to_owned()][:],
      )
      .pipe_through_channel(@Encoding.JsonArray::decode())
      .run_collect()
    assert_eq(res, @Concurrent.Outcome::Success(expected))
  }
}

///|
async test "JsonArray parity: RFC 6901 pointer selection, escaping, and pointer errors" {
  let cases : Array[(String, String, Array[@json.Json])] = [
    (
      "{\"before\": 0, \"items\": [1, 2], \"after\": null}",
      "/items",
      [@json.Json::number(1.0), @json.Json::number(2.0)],
    ),
    ("{\"a\": [0, {\"b\": [3]}]}", "/a/1/b", [@json.Json::number(3.0)]),
    ("{\"a/b\": {\"m~n\": [true]}}", "/a~1b/m~0n", [@json.Json::boolean(true)]),
  ]
  for c in cases {
    let (text, pointer, expected) = c
    let res = @Stream.Stream::succeed(text)
      .pipe_through_channel(@Encoding.JsonArray::decode_string(pointer~))
      .run_collect()
    assert_eq(res, @Concurrent.Outcome::Success(expected))
  }
  for
    bad in [
      ("{\"a\": []}", "/b"),
      ("{\"a\": {}}", "/a"),
      ("{\"a\": 1}", "/a/b"),
    ] {
    let (text, pointer) = bad
    let res = @Stream.Stream::succeed(text)
      .pipe_through_channel(@Encoding.JsonArray::decode_string(pointer~))
      .run_collect()
    match res {
      Failure(e) => assert_eq(e.kind(), @Encoding.JsonArrayErrorKind::Pointer)
      other => fail("expected Pointer error for \{pointer}, got \{other}")
    }
  }
}

///|
async test "JsonArray parity: max_depth/max_element_size limits and Schema decode/encode" {
  let ok = @Stream.Stream::succeed("[[1], \"abc\"]")
    .pipe_through_channel(
      @Encoding.JsonArray::decode_string(max_depth=1, max_element_size=5),
    )
    .run_collect()
  assert_true(ok.is_success())

  let too_big = @Stream.Stream::succeed("[\"abcde\"]")
    .pipe_through_channel(
      @Encoding.JsonArray::decode_string(max_element_size=6),
    )
    .run_collect()
  match too_big {
    Failure(e) => assert_eq(e.kind(), @Encoding.JsonArrayErrorKind::Limit)
    other => fail("expected Limit error, got \{other}")
  }

  let item_schema = @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=(i, n) => (i, n),
    deconstruct=p => p,
  )
  let bad_schema = @Stream.Stream::succeed(
      "[{\"id\":\"wrong\",\"name\":\"a\"}]",
    )
    .pipe_through_channel(
      @Encoding.JsonArray::decode_schema_string(item_schema),
    )
    .run_collect()
  match bad_schema {
    Failure(e) => assert_eq(e.kind(), @Encoding.JsonArrayErrorKind::Schema)
    other => fail("expected Schema error, got \{other}")
  }
}

// =============================================================================
// Tar parity tests
// =============================================================================

///|
async test "Tar parity: UStar prefix split, PAX long path, uid=3_000_000, non-ASCII gname, custom pax" {
  let prefix_path = repeat_str("a", 120) + "/" + repeat_str("b", 90) + ".txt"
  let pax_path = repeat_str("c", 300) + ".txt"
  let custom_pax : Map[String, String] = Map([("SCHILY.xattr.user.k", "v")])

  // Single UStar-prefix entry should NOT emit a PAX header (512 header + 512 body + 1024 EOF = 2048 bytes)
  let ustar_only = @Encoding.Tar::encode_bytes(
    [@Encoding.Tar::file_string(prefix_path, "x")][:],
  )
  assert_eq(ustar_only.length(), 2048)

  let input = [
    @Encoding.Tar::file_string(prefix_path, "x"),
    @Encoding.Tar::file_string(pax_path, "y"),
    @Encoding.Tar::file_string(
      "ids",
      "",
      uid=3000000,
      gid=3500000,
      uname="älice",
      gname="grüppe",
      mtime_secs=1704164645L,
      pax=custom_pax,
    ),
  ]
  let archive = @Stream.Stream::from_view(input[:])
    .pipe_through_channel(@Encoding.Tar::encode())
    .mk_bytes()
    .value_option()
    .unwrap()

  let decoded : Array[(@Encoding.TarHeader, Bytes)] = []
  let res = @Stream.Stream::from_view(split_bytes_chunks(archive, 13)[:])
    .pipe_through_channel(@Encoding.Tar::decode())
    .run_for_each(async fn(entry) {
      match entry.body.mk_bytes() {
        Success(body) => {
          decoded.push((entry.header, body))
          @Concurrent.Outcome::Success(())
        }
        other =>
          match other {
            Failure(err) => @Concurrent.Outcome::Failure(err)
            _ => @Concurrent.Outcome::Success(())
          }
      }
    })
  assert_true(res.is_success())
  assert_eq(decoded.length(), 3)
  assert_eq(decoded[0].0, input[0].header)
  assert_eq(decoded[0].1, b"x")
  assert_eq(decoded[1].0, input[1].header)
  assert_eq(decoded[1].1, b"y")
  assert_eq(decoded[2].0, input[2].header)
  assert_eq(decoded[2].0.uid, 3000000)
  assert_eq(decoded[2].0.gid, 3500000)
  assert_eq(decoded[2].0.uname, "älice")
  assert_eq(decoded[2].0.gname, "grüppe")
  assert_eq(decoded[2].0.mtime_secs, 1704164645L)
  assert_eq(decoded[2].0.pax, custom_pax)
  assert_eq(decoded[2].1, b"")
}

///|
async test "Tar parity: incremental decode emits entry and body bytes before archive EOF" {
  let payload = repeat_str("z", 2000)
  let archive = @Encoding.Tar::encode_bytes(
    [@Encoding.Tar::file_string("f", payload)][:],
  )
  let pull_count = Ref(0)
  let source : @Stream.Stream[Bytes, @Encoding.TarError] = @Stream.Stream::from_pull(fn(
      _s,
      _g,
    ) {
      @Stream.Pull::new(fn() -> @Stream.PullStep[Bytes, @Encoding.TarError] {
        let step = pull_count.val
        pull_count.val = step + 1
        if step == 0 {
          Emit([archive[:512 + 100].to_owned()])
        } else if step == 1 {
          Emit([archive[512 + 100:].to_owned()])
        } else {
          End
        }
      })
    },
  )
  let outcome = source
    .pipe_through_channel(@Encoding.Tar::decode())
    .with_pull(async fn(pull_entries) {
      match pull_entries.next() {
        Emit(entries) => {
          assert_eq(entries.length(), 1)
          assert_eq(entries[0].header.path, "f")
          assert_eq(entries[0].header.size, 2000L)
          // Entry arrived on pull 1 BEFORE the rest of the archive or EOF!
          assert_eq(pull_count.val, 1)
          let body_res = entries[0].body.with_pull(async fn(pull_body) {
            match pull_body.next() {
              Emit(first_chunks) => {
                let first_buf = Buffer()
                for c in first_chunks {
                  first_buf.write_bytesview(c)
                }
                let first_bytes = first_buf.to_bytes()
                assert_eq(first_bytes.length(), 100)
                assert_eq(@utf8.decode_lossy(first_bytes), repeat_str("z", 100))
                // Still on pull 1!
                assert_eq(pull_count.val, 1)
              }
              other => fail("expected first body chunk, got \{other}")
            }
            let mut rest = 0
            while true {
              match pull_body.next() {
                Emit(chunks) =>
                  for c in chunks {
                    rest += c.length()
                  }
                End => break
                Halt(cause) => fail("unexpected halt reading body: \{cause}")
              }
            }
            assert_eq(rest, 1900)
            @Concurrent.Outcome::Success(())
          })
          body_res
        }
        _ => fail("expected entry emission")
      }
    })
  assert_true(outcome.is_success())
}

///|
async test "Tar parity: skips unread bodies across chunk sizes and fails stale body with BodyConsumed" {
  let archive = @Encoding.Tar::encode_bytes(
    [
      @Encoding.Tar::file_string("a", repeat_str("a", 1000)),
      @Encoding.Tar::file_string("b", repeat_str("b", 700)),
    ][:],
  )
  // Skipping unread bodies works in both 1-byte and full-archive chunks
  for chunk_size in [1, archive.length()] {
    let first_bytes : Array[Byte] = []
    let res = @Stream.Stream::from_view(
        split_bytes_chunks(archive, chunk_size)[:],
      )
      .pipe_through_channel(@Encoding.Tar::decode())
      .run_for_each(async fn(entry) {
        match entry.body.take(1).mk_bytes() {
          Success(b) => {
            first_bytes.push(b[0])
            @Concurrent.Outcome::Success(())
          }
          Failure(err) => @Concurrent.Outcome::Failure(err)
          _ => @Concurrent.Outcome::Success(())
        }
      })
    assert_true(res.is_success())
    assert_eq(first_bytes, [b'a', b'b'])
  }

  // Pulling a stale entry body after advancing to next entry yields BodyConsumed
  let stale_archive = @Encoding.Tar::encode_bytes(
    [@Encoding.Tar::file_string("a", "a"), @Encoding.Tar::file_string("b", "b")][:],
  )
  let stale_res = @Stream.Stream::from_view(
      split_bytes_chunks(stale_archive, 512)[:],
    )
    .pipe_through_channel(@Encoding.Tar::decode())
    .with_pull(async fn(pull) {
      let entry_a = match pull.next() {
        Emit(xs) => xs[0]
        _ => fail("expected entry a")
      }
      // Advance to entry b without draining a.body
      match pull.next() {
        Emit(xs) => assert_eq(xs[0].header.path, "b")
        _ => fail("expected entry b")
      }
      match entry_a.body.run_drain() {
        Failure(err) => {
          assert_eq(err.kind(), @Encoding.TarErrorKind::BodyConsumed)
          @Concurrent.Outcome::Success(())
        }
        other => fail("expected BodyConsumed, got \{other}")
      }
    })
  assert_true(stale_res.is_success())
}

///|
async test "Tar parity: BOM preservation, PAX byte rec_len with newline/size override, and truncated/corrupt errors" {
  // Keeps leading BOM in PAX path, link_target, and PAX keys
  let bom_name = "\u{feff}/etc/passwd"
  let bom_pax : Map[String, String] = Map([("\u{feff}path", "other")])
  let bom_arc = @Encoding.Tar::encode_bytes(
    [@Encoding.Tar::symlink(bom_name, bom_name, pax=bom_pax)][:],
  )
  let bom_dec = @Encoding.Tar::decode_bytes(bom_arc)
  assert_eq(bom_dec.length(), 1)
  assert_eq(bom_dec[0].header.path, bom_name)
  assert_eq(bom_dec[0].header.link_target, Some(bom_name))
  assert_eq(bom_dec[0].header.pax, bom_pax)

  // PAX record with embedded newline + explicit size override (ustar size = 0, PAX size = 5)
  let pax_data = Buffer()
  pax_data.write_bytesview(make_pax_record_bytes("comment", "line1\nline2"))
  pax_data.write_bytesview(make_pax_record_bytes("size", "5"))
  let pax_bytes = pax_data.to_bytes()
  let hand_arc = Buffer()
  hand_arc.write_bytesview(
    make_ustar_block_with_checksum(
      "PaxHeaders.0/f",
      b'x',
      pax_bytes.length().to_int64(),
    ),
  )
  hand_arc.write_bytesview(pax_bytes)
  let pax_pad = (512 - pax_bytes.length() % 512) % 512
  for _ in 0..<pax_pad {
    hand_arc.write_byte(b'\x00')
  }
  hand_arc.write_bytesview(make_ustar_block_with_checksum("f.txt", b'0', 0L))
  hand_arc.write_bytesview(b"hello")
  for _ in 0..<507 {
    hand_arc.write_byte(b'\x00')
  }
  for _ in 0..<1024 {
    hand_arc.write_byte(b'\x00')
  }
  let hand_dec = @Encoding.Tar::decode_bytes(hand_arc.to_bytes())
  assert_eq(hand_dec.length(), 1)
  assert_eq(hand_dec[0].header.size, 5L)
  assert_eq(hand_dec[0].header.pax.get("comment"), Some("line1\nline2"))
  assert_eq(hand_dec[0].content, Some(b"hello"))

  // Truncated body fails with Truncated
  let full = @Encoding.Tar::encode_bytes(
    [@Encoding.Tar::file_string("a", repeat_str("a", 600))][:],
  )
  let trunc_err = @Stream.Stream::succeed(full[:512 + 300].to_owned())
    .pipe_through_channel(@Encoding.Tar::decode())
    .run_for_each(async fn(e) {
      match e.body.run_drain() {
        Success(_) => @Concurrent.Outcome::Success(())
        Failure(err) => @Concurrent.Outcome::Failure(err)
        _ => @Concurrent.Outcome::Success(())
      }
    })
  match trunc_err {
    Failure(e) => assert_eq(e.kind(), @Encoding.TarErrorKind::Truncated)
    other => fail("expected Truncated, got \{other}")
  }
}

///|
async test "Tar parity: rejects GNU sparse typeflag 'S' and PAX GNU.sparse.* with Unsupported" {
  // 1. GNU sparse typeflag 'S'
  let sparse_gnu = Buffer()
  sparse_gnu.write_bytesview(
    make_ustar_block_with_checksum("sparse.bin", b'S', 0L),
  )
  for _ in 0..<1024 {
    sparse_gnu.write_byte(b'\x00')
  }
  let res1 = @Stream.Stream::succeed(sparse_gnu.to_bytes())
    .pipe_through_channel(@Encoding.Tar::decode())
    .run_collect()
  match res1 {
    Failure(e) => assert_eq(e.kind(), @Encoding.TarErrorKind::Unsupported)
    _ => fail("expected Unsupported for GNU sparse 'S'")
  }

  // 2. PAX GNU.sparse.major
  let pax_sparse = make_pax_record_bytes("GNU.sparse.major", "1")
  let sparse_pax = Buffer()
  sparse_pax.write_bytesview(
    make_ustar_block_with_checksum(
      "PaxHeaders.0/sparse",
      b'x',
      pax_sparse.length().to_int64(),
    ),
  )
  sparse_pax.write_bytesview(pax_sparse)
  let pad = (512 - pax_sparse.length() % 512) % 512
  for _ in 0..<pad {
    sparse_pax.write_byte(b'\x00')
  }
  sparse_pax.write_bytesview(
    make_ustar_block_with_checksum("sparse.bin", b'0', 0L),
  )
  for _ in 0..<1024 {
    sparse_pax.write_byte(b'\x00')
  }
  let res2 = @Stream.Stream::succeed(sparse_pax.to_bytes())
    .pipe_through_channel(@Encoding.Tar::decode())
    .run_collect()
  match res2 {
    Failure(e) => assert_eq(e.kind(), @Encoding.TarErrorKind::Unsupported)
    _ => fail("expected Unsupported for PAX GNU.sparse.*")
  }
}

// =============================================================================
// Zip parity tests
// =============================================================================

///|
async test "Zip parity: 7-byte and full-chunk round-trip with Store, Deflate, Unicode, and file_stream" {
  let big_arr : FixedArray[Byte] = FixedArray::make(20000, b'\x00')
  for i in 0..<20000 {
    big_arr[i] = (i * i % 251).to_byte()
  }
  let big = Bytes::from_array(big_arr)
  let hello100 = repeat_str("hello\n", 100)
  let input = [
    @Encoding.Zip::directory("dir"),
    @Encoding.Zip::file_string("dir/a.txt", hello100),
    @Encoding.Zip::file("stored.bin", big, zip_method=Store),
    @Encoding.Zip::file_string("empty.txt", ""),
    @Encoding.Zip::file_string("ünïcødé/文件.txt", "unicode"),
    @Encoding.Zip::file_stream(
      "stream.bin",
      @Stream.Stream::from_view(
        [big[:7000].to_owned(), big[7000:].to_owned()][:],
      ),
      size=big.length().to_int64(),
    ),
    @Encoding.Zip::file_stream(
      "stream-stored.bin",
      @Stream.Stream::from_view([big[:5].to_owned(), big[5:].to_owned()][:]),
      zip_method=Store,
      size=big.length().to_int64(),
    ),
  ]
  let archive = @Stream.Stream::from_view(input[:])
    .pipe_through_channel(@Encoding.Zip::encode())
    .mk_bytes()
    .value_option()
    .unwrap()

  for chunk_size in [7, archive.length()] {
    let decoded = @Stream.Stream::from_view(
        split_bytes_chunks(archive, chunk_size)[:],
      )
      .pipe_through_channel(@Encoding.Zip::decode())
      .run_collect()
      .value_option()
      .unwrap()
    assert_eq(decoded.length(), 7)
    assert_eq(decoded[0].header.path, "dir/")
    assert_eq(decoded[0].header.entry_type, @Encoding.ZipEntryType::Directory)
    assert_eq(decoded[1].header.path, "dir/a.txt")
    assert_eq(decoded[1].header.zip_method, @Encoding.ZipMethod::Deflate)
    assert_eq(decoded[1].content, Some(@utf8.encode(hello100)))
    assert_eq(decoded[2].header.path, "stored.bin")
    assert_eq(decoded[2].header.zip_method, @Encoding.ZipMethod::Store)
    assert_eq(decoded[2].content, Some(big))
    assert_eq(decoded[3].header.path, "empty.txt")
    assert_eq(decoded[3].content, Some(b""))
    assert_eq(decoded[4].header.path, "ünïcødé/文件.txt")
    assert_eq(decoded[4].content, Some(b"unicode"))
    assert_eq(decoded[5].header.path, "stream.bin")
    assert_eq(decoded[5].content, Some(big))
    assert_eq(decoded[6].header.path, "stream-stored.bin")
    assert_eq(decoded[6].header.zip_method, @Encoding.ZipMethod::Store)
    assert_eq(decoded[6].content, Some(big))
  }
}

///|
async test "Zip parity: rejects empty entry path, truncated archive, and size mismatch" {
  let empty_path_err = try {
    let _ = @Encoding.Zip::encode_bytes(
      [@Encoding.Zip::file_string("", "x")][:],
    )
    false
  } catch {
    @Encoding.ZipError(kind=InvalidHeader, ..) => true
    _ => false
  }
  assert_true(empty_path_err)

  let valid = @Encoding.Zip::encode_bytes(
    [@Encoding.Zip::file_string("a.txt", "hello world")][:],
  )
  let trunc_res = @Stream.Stream::succeed(valid[:valid.length() / 2].to_owned())
    .pipe_through_channel(@Encoding.Zip::decode())
    .run_collect()
  assert_true(trunc_res.is_failure())

  let mismatch = @Encoding.Zip::file_stream(
    "bad.txt",
    @Stream.Stream::succeed(b"abc"),
    size=10L,
  )
  let mismatch_res = @Stream.Stream::succeed(mismatch)
    .pipe_through_channel(@Encoding.Zip::encode())
    .mk_bytes()
  match mismatch_res {
    Failure(e) => assert_eq(e.kind(), @Encoding.ZipErrorKind::SizeMismatch)
    other => fail("expected SizeMismatch, got \{other}")
  }
}
