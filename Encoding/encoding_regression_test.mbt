///|
/// Regression tests for bugs fixed in the Encoding package.

///|
test "regression: Sse encoder strips CR/LF from event and CR/LF/NUL from id" {
  let enc = @Encoding.Sse::encoder()
  let wire = enc.write(
    Event({
      event: "evil\n\ndata: x",
      id: Some("1\ndata: pwned\u{0}"),
      data: "real",
    }),
  )
  assert_eq(wire, "id: 1data: pwned\nevent: evildata: x\ndata: real\n\n")
  let parsed : Array[@Encoding.SseAnyEvent] = []
  let p = @Encoding.Sse::make_parser(ev => parsed.push(ev))
  assert_true(p.feed(wire) is None)
  assert_eq(parsed, [
    Event({ event: "evildata: x", id: Some("1data: pwned"), data: "real", }),
  ])
  // An infinite retry is not written as "retry: 0" (immediate reconnect).
  assert_eq(
    enc.write(
      Retry({ duration: @Concurrent.Duration::infinity(), last_event_id: None, }),
    ),
    "retry: Infinity\n\n",
  )
}

///|
test "regression: Sse dispatches an event completed within the chunk at the size limit" {
  let out : Array[@Encoding.SseAnyEvent] = []
  let p = @Encoding.Sse::make_parser(ev => out.push(ev), max_event_size=10)
  assert_true(p.feed("data: 0123456789\n\n") is None)
  assert_eq(out, [Event({ event: "message", id: None, data: "0123456789", })])
}

///|
async test "regression: Csv streaming emits records parsed before a syntax error" {
  let got = @Stream.Stream::from_view(["a\nb\"c\n"][:])
    .pipe_through_channel(@Encoding.Csv::decode_string())
    .run_collect()
  match got {
    Failure(e) => assert_eq(e.kind(), Syntax)
    _ => fail("expected failure")
  }
  let rows : Array[Array[String]] = []
  let res = @Stream.Stream::from_view(["x,y\n", "a\nb\"c\n"][:])
    .pipe_through_channel(@Encoding.Csv::decode_string())
    .run_for_each(r => {
      rows.push(r)
      Success(())
    })
  assert_true(res is Failure(_))
  assert_eq(rows, [["x", "y"], ["a"]])
}

///|
async test "regression: Csv single empty cell and leading BOM cell round trip" {
  let rows = [["a"], [""], ["\u{feff}id", "x"], ["b"]]
  let text = @Encoding.Csv::format_rows(rows[:])
  assert_eq(text, "a\r\n\"\"\r\n\"\u{feff}id\",x\r\nb\r\n")
  assert_eq(@Encoding.Csv::parse_rows(text), rows)
  assert_eq(@Encoding.Csv::parse_rows(text, ignore_empty_lines=true), rows)
  // decode_schema (bytes) and decode_schema_string agree: rows are not re-serialized.
  let schema = @Schema.Schema::array(@Schema.Schema::string())
  let input = "a\n\"\"\nb\n"
  let from_bytes = @Stream.Stream::succeed(@utf8.encode(input))
    .pipe_through_channel(
      @Encoding.Csv::decode_schema(schema, ignore_empty_lines=true),
    )
    .run_collect()
  let from_string = @Stream.Stream::succeed(input)
    .pipe_through_channel(
      @Encoding.Csv::decode_schema_string(schema, ignore_empty_lines=true),
    )
    .run_collect()
  assert_eq(from_bytes, @Concurrent.Outcome::Success([["a"], [""], ["b"]]))
  assert_eq(from_bytes, from_string)
  let pair = @Schema.Schema::struct2(
    @Schema.Field::required("\u{feff}id", @Schema.Schema::string()),
    @Schema.Field::required("x", @Schema.Schema::string()),
    build=(a, b) => (a, b),
    deconstruct=p => p,
  )
  let bom_header = @Stream.Stream::succeed(
      @utf8.encode("\"\u{feff}id\",x\n1,2\n"),
    )
    .pipe_through_channel(@Encoding.Csv::decode_schema(pair, headers=true))
    .run_collect()
  assert_eq(bom_header, @Concurrent.Outcome::Success([("1", "2")]))
}

///|
test "regression: Json5 rejects leading zeros and digit escapes, accepts Unicode spaces" {
  for s in ["01", "-01", "00.5", "'\\1'", "'\\01'"] {
    let rejected = try {
      let _ = @Encoding.Json5::parse(s)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, ..) => true
      _ => false
    }
    assert_true(rejected, msg=s)
  }
  assert_eq(@Encoding.Json5::parse("[0, -0.5, 0.0, 0e1, '\\0']"), [
    0, -0.5, 0, 0, "\u{0}",
  ])
  assert_eq(@Encoding.Json5::parse("[true\u{a0}]"), [true])
  assert_eq(@Encoding.Json5::parse("{a\u{3000}:\u{2003}1}"), { "a": 1 })
  assert_eq(@Encoding.Json5::parse("'a\\\u{2028}b'"), @json.Json::string("ab"))
}

///|
test "regression: JsonArray pointer array indices follow RFC 6901" {
  assert_eq(@Encoding.JsonArray::parse_string("[[1],[2,3]]", pointer="/1"), [
    2, 3,
  ])
  for tok in ["/01", "/+1", "/0x1", "/1_0", "/-0", "/ 1"] {
    let rejected = try {
      let _ = @Encoding.JsonArray::parse_string("[[1],[2,3]]", pointer=tok)
      false
    } catch {
      @Encoding.JsonArrayError(kind=Pointer, ..) => true
      _ => false
    }
    assert_true(rejected, msg=tok)
  }
}

///|
test "regression: SchemaBinary encode_many failure does not desync the dictionary" {
  let schema = @Schema.Schema::array(@Schema.Schema::non_empty_string())
  let enc = @Encoding.SchemaBinary::encoder(schema, dictionary=true)
  let failed = try {
    let _ = enc.encode_many([["x"], [""]][:])
    false
  } catch {
    @Encoding.EncodingError(kind=Encode, ..) => true
    _ => false
  }
  assert_true(failed)
  let parser = @Encoding.SchemaBinary::parser(schema, dictionary=true)
  assert_eq(parser.feed(enc.encode(["y"])), [["y"]])
  assert_eq(parser.feed(enc.encode(["x", "y"])), [["x", "y"]])
  assert_eq(parser.feed(enc.encode(["x"])), [["x"]])
  parser.end()
}

///|
test "regression: SchemaBinary parser stays linear on large frames fed byte by byte" {
  let big = String::make(65536, 'a')
  let codec = @Encoding.SchemaBinary::to_codec(@Schema.Schema::string())
  let frame = codec.encode(big)
  let parser = @Encoding.SchemaBinary::parser(@Schema.Schema::string())
  let got : Array[String] = []
  for i in 0..<frame.length() {
    for v in parser.feed(frame[i:i + 1]) {
      got.push(v)
    }
  }
  parser.end()
  assert_eq(got, [big])
  // The size limit is still enforced as soon as the header is known.
  let small = @Encoding.SchemaBinary::parser(
    @Schema.Schema::string(),
    max_frame_size=1024,
  )
  let rejected = try {
    let _ = small.feed(frame[0:8])
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(rejected)
}
