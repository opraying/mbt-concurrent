///|
/// RFC 4648 section 10 test vectors and conformance edge cases.
test "RFC 4648 section 10 vectors: Base64, Base64Url, Hex" {
  let vectors : Array[(String, String, String)] = [
    ("", "", ""),
    ("f", "Zg==", "66"),
    ("fo", "Zm8=", "666f"),
    ("foo", "Zm9v", "666f6f"),
    ("foob", "Zm9vYg==", "666f6f62"),
    ("fooba", "Zm9vYmE=", "666f6f6261"),
    ("foobar", "Zm9vYmFy", "666f6f626172"),
  ]
  for v in vectors {
    let (plain, b64, hex) = v
    assert_eq(@Encoding.Base64::encode_string(plain), b64)
    assert_eq(@Encoding.Base64::decode_string(b64), plain)
    assert_eq(@Encoding.Base64::decode_lenient(b64), @utf8.encode(plain))
    let unpadded = b64.trim_end(chars="=").to_owned()
    assert_eq(@Encoding.Base64::encode_unpadded_string(plain), unpadded)
    assert_eq(@Encoding.Base64::decode_lenient(unpadded), @utf8.encode(plain))
    assert_eq(@Encoding.Base64Url::encode_string(plain), unpadded)
    assert_eq(@Encoding.Base64Url::encode_padded_string(plain), b64)
    assert_eq(@Encoding.Base64Url::decode_string(b64), plain)
    assert_eq(@Encoding.Base64Url::decode_string(unpadded), plain)
    assert_eq(@Encoding.Hex::encode_string(plain), hex)
    assert_eq(@Encoding.Hex::decode_string(hex), plain)
    assert_eq(@Encoding.Hex::decode_string(hex.to_upper()), plain)
  }
}

///|
test "Base64 alphabets differ only in 62/63 for every byte value" {
  let all = Bytes::makei(256, i => i.to_byte())
  let std = @Encoding.Base64::encode(all)
  let url = @Encoding.Base64Url::encode_padded(all)
  assert_true(std.contains("+") && std.contains("/"))
  assert_false(url.contains("+") || url.contains("/"))
  assert_eq(
    url.replace_all(old="-", new="+").replace_all(old="_", new="/"),
    std,
  )
  assert_eq(@Encoding.Base64::decode(std), all)
  assert_eq(@Encoding.Base64Url::decode(url), all)
  assert_eq(@Encoding.Base64::decode_lenient(url), all)
  assert_eq(@Encoding.Hex::decode(@Encoding.Hex::encode(all)), all)
  assert_eq(@Encoding.Hex::encode(b"\x00\xff\x10"), "00ff10")
}

///|
fn enc_decode_fails(f : () -> Bytes raise @Encoding.EncodingError) -> Bool {
  try {
    let _ = f()
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
}

///|
test "Base64/Base64Url/Hex reject malformed input without aborting" {
  let bad_std = [
    "Zg=", "Zg===", "Z===", "=Zg=", "Zm9v=", "Zm 9v", "Zm9-", "Zm9_", "Zm\u{e9}v",
    "Zg==Zg==", "====",
  ]
  for s in bad_std {
    assert_true(enc_decode_fails(() => @Encoding.Base64::decode(s)), msg=s)
  }
  let bad_url = [
    "Z", "Zm9v+", "Zm9/", "Zg=", "Zg=a", "Zm8==", "Zm9vY===", "====",
  ]
  for s in bad_url {
    assert_true(enc_decode_fails(() => @Encoding.Base64Url::decode(s)), msg=s)
  }
  let bad_lenient = ["Z", "Zg===", "Zg=a", "Zm9v!", "Zm9vY"]
  for s in bad_lenient {
    assert_true(
      enc_decode_fails(() => @Encoding.Base64::decode_lenient(s)),
      msg=s,
    )
  }
  let bad_hex = ["0", "0g", "zz", " 00", "0x00", "\u{ff10}0"]
  for s in bad_hex {
    assert_true(enc_decode_fails(() => @Encoding.Hex::decode(s)), msg=s)
  }
  // Invalid UTF-8 payloads surface as decode errors from *_string helpers.
  let bad_utf8 = try {
    let _ = @Encoding.Base64::decode_string("/w==")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(bad_utf8)
  let bad_hex_utf8 = try {
    let _ = @Encoding.Hex::decode_string("c3")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(bad_hex_utf8)
}

///|
test "Base64 family: property round trip over arbitrary byte strings" {
  let gen = @Testing.Gen::array_of(
    @Testing.Gen::int_between(0, 255),
    max_len=96,
  )
  let r = @Testing.check(
    gen,
    fn(xs) {
      let bytes = Bytes::makei(xs.length(), i => xs[i].to_byte())
      let ok_std = (@Encoding.Base64::decode(@Encoding.Base64::encode(bytes)) catch {
          _ => return false
        }) ==
        bytes
      let ok_lenient = (@Encoding.Base64::decode_lenient(
          @Encoding.Base64::encode_unpadded(bytes),
        ) catch {
          _ => return false
        }) ==
        bytes
      let ok_url = (@Encoding.Base64Url::decode(
          @Encoding.Base64Url::encode(bytes),
        ) catch {
          _ => return false
        }) ==
        bytes
      let ok_url_padded = (@Encoding.Base64Url::decode(
          @Encoding.Base64Url::encode_padded(bytes),
        ) catch {
          _ => return false
        }) ==
        bytes
      let ok_hex = (@Encoding.Hex::decode(@Encoding.Hex::encode(bytes)) catch {
          _ => return false
        }) ==
        bytes
      let len_ok = @Encoding.Base64::encode(bytes).length() ==
        (bytes.length() + 2) / 3 * 4
      ok_std && ok_lenient && ok_url && ok_url_padded && ok_hex && len_ok
    },
    runs=200,
    seed=7UL,
  )
  assert_true(r.is_passed())
}

///|
fn csv_rows_gen() -> @Testing.Gen[Array[Array[String]]] {
  let cell = @Testing.Gen::string_of(
    @Testing.Gen::one_of(
      ['a', 'Z', ' ', ',', '"', '\n', '\r', ';', '\u{e9}', '\u{1F600}'][:],
    ),
    max_len=6,
  )
  let row = @Testing.Gen::non_empty_array_of(cell, max_len=4)
  @Testing.Gen::array_of(row, max_len=6)
}

///|
test "Csv: RFC 4180 conformance vectors" {
  // Final record without line break, CRLF/LF/CR terminators, empty fields.
  assert_eq(@Encoding.Csv::parse_rows("a,b\r\nc,d"), [["a", "b"], ["c", "d"]])
  assert_eq(@Encoding.Csv::parse_rows("a,b\nc,d\n"), [["a", "b"], ["c", "d"]])
  assert_eq(@Encoding.Csv::parse_rows("a,b\rc,d\r"), [["a", "b"], ["c", "d"]])
  assert_eq(@Encoding.Csv::parse_rows(",,\r\n"), [["", "", ""]])
  assert_eq(@Encoding.Csv::parse_rows("a,\r\n"), [["a", ""]])
  assert_eq(@Encoding.Csv::parse_rows("\"\",\"\""), [["", ""]])
  // Quoted fields may contain delimiters, doubled quotes, CR, LF and CRLF.
  assert_eq(
    @Encoding.Csv::parse_rows("\"a,b\",\"c\"\"d\",\"e\r\nf\",\"g\rh\"\r\n"),
    [["a,b", "c\"d", "e\r\nf", "g\rh"]],
  )
  // Spaces are part of a field (RFC 4180 section 2.4).
  assert_eq(@Encoding.Csv::parse_rows(" a , b "), [[" a ", " b "]])
  // A leading BOM is skipped; an empty document has no records.
  assert_eq(@Encoding.Csv::parse_rows("\u{feff}x,y"), [["x", "y"]])
  assert_eq(@Encoding.Csv::parse_rows(""), [])
  // Empty lines are records with one empty field unless ignored.
  assert_eq(@Encoding.Csv::parse_rows("a\n\nb\n"), [["a"], [""], ["b"]])
  assert_eq(
    @Encoding.Csv::parse_rows("a\n\r\n\nb\n", ignore_empty_lines=true),
    [["a"], ["b"]],
  )
  // Custom delimiter, including tab.
  assert_eq(@Encoding.Csv::parse_rows("a\tb,c\n", delimiter='\t'), [
    ["a", "b,c"],
  ])
  // Formatting quotes exactly the cells that need it and uses CRLF by default.
  assert_eq(
    @Encoding.Csv::format_rows([["a", "b,c", "d\"e", "f\ng", ""]][:]),
    "a,\"b,c\",\"d\"\"e\",\"f\ng\",\r\n",
  )
  assert_eq(
    @Encoding.Csv::format_rows([["a;b", "c,d"]][:], delimiter=';', newline="\n"),
    "\"a;b\";c,d\n",
  )
}

///|
test "Csv: malformed input reports kind, record and line" {
  let cases : Array[(String, @Encoding.CsvErrorKind)] = [
    ("a,\"b", Syntax),
    ("a\"b,c", Syntax),
    ("\"a\"b,c", Syntax),
    ("x\n\"a\" ,b", Syntax),
  ]
  for c in cases {
    let (input, kind) = c
    let got = try {
      let _ = @Encoding.Csv::parse_rows(input)
      None
    } catch {
      @Encoding.CsvError(_) as e => Some(e)
    }
    match got {
      Some(e) => assert_eq(e.kind(), kind)
      None => fail("expected CsvError for \{input}")
    }
  }
  let e = try {
    let _ = @Encoding.Csv::parse_rows("ok\n\"open\nstill open")
    None
  } catch {
    @Encoding.CsvError(_) as e => Some(e)
  }
  let e = e.unwrap()
  assert_eq(e.kind(), Syntax)
  assert_eq(e.record(), 2)
  // Record size limit.
  let too_big = try {
    let _ = @Encoding.Csv::parse_rows("abcdef\n", max_record_size=3)
    false
  } catch {
    @Encoding.CsvError(kind=RecordSize, ..) => true
    _ => false
  }
  assert_true(too_big)
  // Invalid delimiter and duplicate headers.
  let bad_delim = try {
    let _ = @Encoding.Csv::parse_rows("a", delimiter='"')
    false
  } catch {
    @Encoding.CsvError(kind=Syntax, ..) => true
    _ => false
  }
  assert_true(bad_delim)
  let dup = try {
    let _ = @Encoding.Csv::parse_objects("a,a\n1,2\n")
    false
  } catch {
    @Encoding.CsvError(kind=Header, ..) => true
    _ => false
  }
  assert_true(dup)
  let ragged = try {
    let _ = @Encoding.Csv::parse_objects("a,b\n1\n")
    false
  } catch {
    @Encoding.CsvError(kind=Header, ..) => true
    _ => false
  }
  assert_true(ragged)
}

///|
test "Csv: property format_rows/parse_rows round trip" {
  let r = @Testing.check(
    csv_rows_gen(),
    fn(rows) {
      let text = @Encoding.Csv::format_rows(rows[:])
      let lf = @Encoding.Csv::format_rows(rows[:], newline="\n")
      let semi = @Encoding.Csv::format_rows(rows[:], delimiter=';')
      (@Encoding.Csv::parse_rows(text) catch { _ => return false }) == rows &&
      (@Encoding.Csv::parse_rows(lf) catch { _ => return false }) == rows &&
      (@Encoding.Csv::parse_rows(semi, delimiter=';') catch {
        _ => return false
      }) ==
      rows
    },
    runs=300,
    seed=11UL,
  )
  assert_true(r.is_passed())
}

///|
async test "Csv: streaming decode is invariant under every chunk split" {
  let text = "h1,h2\r\n\"a,\r\n\"\"q\"\"\",b\r\n\u{e9}t\u{1F600},\"\"\r\nlast,row"
  let expected = @Encoding.Csv::parse_rows(text)
  let bytes = @utf8.encode(text)
  for cut in 0..<=bytes.length() {
    let chunks = [bytes[:cut].to_owned(), bytes[cut:].to_owned()]
    let got = @Stream.Stream::from_view(chunks[:])
      .pipe_through_channel(@Encoding.Csv::decode())
      .run_collect()
    assert_eq(
      got,
      @Concurrent.Outcome::Success(expected),
      msg="byte cut \{cut}",
    )
  }
  let chars = text.to_array()
  for cut in 0..<=chars.length() {
    let chunks = [
      String::from_array(chars[:cut]),
      String::from_array(chars[cut:]),
    ]
    let got = @Stream.Stream::from_view(chunks[:])
      .pipe_through_channel(@Encoding.Csv::decode_string())
      .run_collect()
    assert_eq(
      got,
      @Concurrent.Outcome::Success(expected),
      msg="char cut \{cut}",
    )
  }
  // Invalid UTF-8 fails the byte decoder with InvalidUtf8.
  let bad = @Stream.Stream::from_view([b"a,\xff\n"][:])
    .pipe_through_channel(@Encoding.Csv::decode())
    .run_collect()
  match bad {
    Failure(_) => ()
    other => fail("expected failure, got \{@debug.to_string(other)}")
  }
}

///|
test "Ndjson: line terminators, BOM, blank lines and error reasons" {
  let parsed = @Encoding.Ndjson::parse_all("\u{feff}{\"a\":1}\r\n[2]\n\"s\"\r3")
  assert_eq(parsed.length(), 4)
  assert_eq(parsed[0], { "a": 1 })
  assert_eq(parsed[3], @json.Json::number(3.0))
  assert_eq(@Encoding.Ndjson::parse_all(""), [])
  assert_eq(
    @Encoding.Ndjson::parse_all("1\n \t\n2\n", ignore_empty_lines=true).length(),
    2,
  )
  let blank = try {
    let _ = @Encoding.Ndjson::parse_all("1\n\n2\n")
    None
  } catch {
    @Encoding.NdjsonError(_) as e => Some(e)
  }
  assert_eq(blank.unwrap().reason(), Some(InvalidJson))
  let unterminated = try {
    let _ = @Encoding.Ndjson::parse_all("1\n{\"a\":")
    None
  } catch {
    @Encoding.NdjsonError(_) as e => Some(e)
  }
  let e = unterminated.unwrap()
  assert_eq(e.kind(), Unpack)
  assert_true(e.unterminated())
  // Stringify escapes embedded newlines so every value stays on one line.
  let vals : Array[@json.Json] = [
    @json.Json::string("line1\nline2\r"),
    { "k": [1, "\u{2028}"] },
  ]
  let text = @Encoding.Ndjson::stringify_all(vals[:])
  assert_eq(text.split("\n").filter(s => !s.is_empty()).count(), 2)
  assert_eq(@Encoding.Ndjson::parse_all(text), vals)
}

///|
async test "Ndjson: byte decoder handles split CRLF, invalid UTF-8 and limits" {
  let chunks = [b"{\"a\":1}\r", b"\n{\"b\":\"\xc3", b"\xa9\"}\r\n"]
  let got = @Stream.Stream::from_view(chunks[:])
    .pipe_through_channel(@Encoding.Ndjson::decode())
    .run_collect()
  match got {
    Success(xs) => {
      assert_eq(xs.length(), 2)
      assert_eq(xs[1], { "b": "\u{e9}" })
    }
    other => fail("unexpected \{@debug.to_string(other)}")
  }
  let bad_utf8 = @Stream.Stream::from_view([b"\"\xff\"\n"][:])
    .pipe_through_channel(@Encoding.Ndjson::decode())
    .run_collect()
  match bad_utf8 {
    Failure(e) =>
      assert_eq(e.reason(), Some(@Encoding.NdjsonErrorReason::InvalidUtf8))
    other => fail("expected InvalidUtf8, got \{@debug.to_string(other)}")
  }
  let unterminated = @Stream.Stream::from_view(["1\n", "{"][:])
    .pipe_through_channel(@Encoding.Ndjson::decode_string())
    .run_collect()
  match unterminated {
    Failure(e) => assert_true(e.unterminated())
    other =>
      fail("expected unterminated failure, got \{@debug.to_string(other)}")
  }
}

///|
fn jget(v : @json.Json, key : String) -> @json.Json {
  match v {
    Object(obj) => obj.get(key).unwrap()
    _ => abort("not an object")
  }
}

///|
fn sse_collect(
  chunks : ArrayView[String],
) -> Array[@Encoding.SseAnyEvent] raise {
  let out : Array[@Encoding.SseAnyEvent] = []
  let parser = @Encoding.Sse::make_parser(ev => out.push(ev))
  for c in chunks {
    assert_true(parser.feed(c) is None)
  }
  out
}

///|
fn sse_ev(
  data : String,
  event~ : String = "message",
  id? : String,
) -> @Encoding.SseAnyEvent {
  Event({ event, id, data, })
}

///|
test "Sse: WHATWG HTML 9.2.6 examples" {
  // Example 1: multi-line data joined with LF.
  assert_eq(sse_collect(["data: YHOO\ndata: +2\ndata: 10\n\n"][:]), [
    sse_ev("YHOO\n+2\n10"),
  ])
  // Example 2: comments, ids, an id with no value resets to empty,
  // and only one leading space is stripped.
  assert_eq(
    sse_collect(
      [
        ": test stream\n\ndata: first event\nid: 1\n\ndata:second event\nid\n\ndata:  third event\n\n",
      ][:],
    ),
    [
      sse_ev("first event", id="1"),
      sse_ev("second event", id=""),
      sse_ev(" third event", id=""),
    ],
  )
  // Example 3: bare "data" fields; an incomplete trailing event is not dispatched.
  assert_eq(sse_collect(["data\n\ndata\ndata\n\ndata:"][:]), [
    sse_ev(""),
    sse_ev("\n"),
  ])
  // Example 4: "data:test" and "data: test" are equivalent.
  assert_eq(sse_collect(["data:test\n\ndata: test\n\n"][:]), [
    sse_ev("test"),
    sse_ev("test"),
  ])
}

///|
test "Sse: line endings, BOM, unknown fields, ids and retry" {
  // CR, LF and CRLF terminators, including a CRLF split across chunks.
  assert_eq(sse_collect(["data: a\r", "\ndata: b\r\r"][:]), [sse_ev("a\nb")])
  assert_eq(sse_collect(["data: a\rdata: b\n\r\n"][:]), [sse_ev("a\nb")])
  // Only a leading U+FEFF of the stream is stripped.
  assert_eq(sse_collect(["\u{feff}data: x\n\n"][:]), [sse_ev("x")])
  assert_eq(sse_collect(["", "\u{feff}data: x\n\n"][:]), [sse_ev("x")])
  assert_eq(sse_collect(["data: x\n\n", "\u{feff}data: y\n\n"][:]), [
    sse_ev("x"),
  ])
  // Event names, unknown fields and empty event names.
  assert_eq(
    sse_collect(["event: add\nfoo: bar\ndata: 1\n\nevent:\ndata: 2\n\n"][:]),
    [sse_ev("1", event="add"), sse_ev("2")],
  )
  // Event type does not leak into the next event when no data was dispatched.
  assert_eq(sse_collect(["event: x\n\ndata: 2\n\n"][:]), [sse_ev("2")])
  // An id containing NUL is ignored; the last event id persists across events.
  assert_eq(sse_collect(["id: 7\ndata: a\n\nid: b\u{0}c\ndata: b\n\n"][:]), [
    sse_ev("a", id="7"),
    sse_ev("b", id="7"),
  ])
  // retry accepts only ASCII digits.
  let retries = sse_collect(["retry: 1500\nretry: 15x\nretry: -1\nretry:\n"][:])
  assert_eq(retries.length(), 1)
  match retries[0] {
    Retry(r) => assert_eq(r.duration, @Concurrent.Duration::millis(1500L))
    _ => fail("expected retry")
  }
  // Field names are case sensitive.
  assert_eq(sse_collect(["Data: x\n\n"][:]), [])
}

///|
test "Sse: every chunk split yields the same events" {
  let text = "\u{feff}id: 1\r\nevent: e\r\ndata: \u{1F600}\r\ndata\r\n\r\n: c\rdata:z\n\n"
  let expected = sse_collect([text][:])
  assert_eq(expected.length(), 2)
  let chars = text.to_array()
  for cut in 0..<=chars.length() {
    let got = sse_collect(
      [String::from_array(chars[:cut]), String::from_array(chars[cut:])][:],
    )
    assert_eq(got, expected, msg="cut \{cut}")
  }
}

///|
test "Sse: encoder output re-parses to the same event" {
  let enc = @Encoding.Sse::encoder()
  let events : Array[@Encoding.SseEvent] = [
    { event: "message", id: None, data: "", },
    { event: "update", id: Some("42"), data: "a\nb\r\nc\rd", },
    { event: "message", id: Some(""), data: " leading space", },
  ]
  for e in events {
    let wire = enc.write(Event(e))
    let parsed = sse_collect([wire][:])
    let expected_data = e.data
      .replace_all(old="\r\n", new="\n")
      .replace_all(old="\r", new="\n")
    assert_eq(parsed, [Event({ ..e, data: expected_data, })], msg=wire)
  }
  assert_eq(
    enc.write(
      Retry({
        duration: @Concurrent.Duration::millis(250L),
        last_event_id: None,
      }),
    ),
    "retry: 250\n\n",
  )
}

///|
test "Sse: max_event_size bounds both pending lines and data" {
  let out : Array[@Encoding.SseAnyEvent] = []
  let parser = @Encoding.Sse::make_parser(ev => out.push(ev), max_event_size=8)
  match parser.feed("data: 0123456789") {
    Some(e) => assert_true(e.reason() is EventTooLarge(8))
    None => fail("expected EventTooLarge for an unterminated line")
  }
  // The parser was reset and can be reused.
  assert_true(parser.feed("data: ok\n\n") is None)
  assert_eq(out, [sse_ev("ok")])
  match parser.feed("data: 1234\ndata: 5678\n") {
    Some(e) => assert_true(e.reason() is EventTooLarge(8))
    None => fail("expected EventTooLarge for accumulated data")
  }
}

///|
test "Json5: spec features and rejections" {
  let doc =
    #|// comment
    #|{
    #|  unquoted: 'single \'quoted\'',
    #|  "dq": "line\
    #| continued",
    #|  hex: 0xFF, neg_hex: -0x10,
    #|  lead: .5, trail: 5., plus: +1,
    #|  exp: 1e3,
    #|  /* block */ arr: [1, 2,],
    #|  $id_1: null,
    #|  esc: '\x41\u0042\t',
    #|}
  let v = @Encoding.Json5::parse(doc)
  assert_eq(jget(v, "unquoted"), @json.Json::string("single 'quoted'"))
  assert_eq(jget(v, "dq"), @json.Json::string("line continued"))
  assert_eq(jget(v, "hex"), @json.Json::number(255.0))
  assert_eq(jget(v, "neg_hex"), @json.Json::number(-16.0))
  assert_eq(jget(v, "lead"), @json.Json::number(0.5))
  assert_eq(jget(v, "trail"), @json.Json::number(5.0))
  assert_eq(jget(v, "plus"), @json.Json::number(1.0))
  assert_eq(jget(v, "exp"), @json.Json::number(1000.0))
  assert_eq(jget(v, "arr"), [1, 2])
  assert_eq(jget(v, "$id_1"), @json.Json::null())
  assert_eq(jget(v, "esc"), @json.Json::string("AB\t"))
  match @Encoding.Json5::parse("[Infinity, -Infinity, NaN]") {
    Array([Number(a, ..), Number(b, ..), Number(c, ..)]) => {
      assert_true(a > 0.0 && a == a + 1.0)
      assert_true(b < 0.0 && b == b - 1.0)
      assert_true(c != c)
    }
    other => fail("unexpected \{@debug.to_string(other)}")
  }
  let bad = [
    "{a:1", "[1,,2]", "{,}", "[01]", "'unterminated", "{a b: 1}", "1 2", "", "{\"a\":1}}",
    "/* open", "[1,]x", "-01", "00.5", "'\\1'", "'\\01'",
  ]
  for s in bad {
    let failed = try {
      let _ = @Encoding.Json5::parse(s)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, ..) => true
      _ => false
    }
    assert_true(failed, msg=s)
  }
}

///|
test "Jsonc: comments, trailing commas and strings containing comment markers" {
  let v = @Encoding.Jsonc::parse(
    "\u{feff}{ // c\n \"url\": \"http://x/*y*/\", /* b */ \"a\": [1, 2,], }",
    allow_trailing_commas=true,
  )
  assert_eq(v, { "url": "http://x/*y*/", "a": [1, 2] })
  let strict = try {
    let _ = @Encoding.Jsonc::parse("[1,]", allow_trailing_commas=false)
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(strict)
  for s in ["{\"a\":1 /* open", "[1 // x", "{'a':1}", "[1 2]"] {
    let failed = try {
      let _ = @Encoding.Jsonc::parse(s)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, ..) => true
      _ => false
    }
    assert_true(failed, msg=s)
  }
}

///|
test "Ini: sections, arrays, primitives, comments" {
  let v = @Encoding.Ini::parse(
    "; comment\nroot = 1\n# hash\n[server.http]\nhost = example.com\nenabled = true\nlist[] = a\nlist[] = b\nnothing = null\n",
  )
  assert_eq(jget(v, "root"), @json.Json::string("1"))
  let http = jget(jget(v, "server"), "http")
  assert_eq(jget(http, "host"), @json.Json::string("example.com"))
  assert_eq(jget(http, "enabled"), @json.Json::boolean(true))
  assert_eq(jget(http, "list"), ["a", "b"])
  assert_eq(jget(http, "nothing"), @json.Json::null())
}
