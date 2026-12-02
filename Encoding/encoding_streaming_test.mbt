///|
test "Csv: RFC 4180 sync parse_rows, parse_objects, format_rows, format_objects" {
  let raw = "name,note,age\r\nAlice,\"hello, \"\"world\"\"\",30\r\nBob,\"line1\nline2\",25\r\n"
  let rows = @Encoding.Csv::parse_rows(raw)
  assert_eq(rows.length(), 3)
  assert_eq(rows[0], ["name", "note", "age"])
  assert_eq(rows[1], ["Alice", "hello, \"world\"", "30"])
  assert_eq(rows[2], ["Bob", "line1\nline2", "25"])

  let formatted = @Encoding.Csv::format_rows(rows[:])
  assert_eq(@Encoding.Csv::parse_rows(formatted), rows)

  let objs = @Encoding.Csv::parse_objects(raw)
  assert_eq(objs.length(), 2)
  assert_eq(objs[0].get("name"), Some("Alice"))
  assert_eq(objs[0].get("note"), Some("hello, \"world\""))
  assert_eq(objs[1].get("age"), Some("25"))

  let roundtrip_obj_csv = @Encoding.Csv::format_objects(
    objs[:],
    ["name", "note", "age"][:],
  )
  assert_eq(@Encoding.Csv::parse_objects(roundtrip_obj_csv), objs)

  // Unclosed quote raises CsvError
  let unclosed = try {
    let _ = @Encoding.Csv::parse_rows("a,\"unclosed")
    false
  } catch {
    @Encoding.CsvError(kind=Syntax, ..) => true
    _ => false
  }
  assert_true(unclosed)
}

///|
async test "Csv: streaming decode/encode, custom delimiter, byte chunks, and Schema" {
  let chunks = [b"a;b\r", b"\n\"x;", b"y\";1\r\n"]
  let decoded = @Stream.Stream::from_view(chunks[:])
    .pipe_through_channel(@Encoding.Csv::decode(delimiter=';'))
    .run_collect()
  assert_eq(decoded, @Concurrent.Outcome::Success([["a", "b"], ["x;y", "1"]]))

  let row_schema = @Schema.Schema::struct2(
    @Schema.Field::required("user", @Schema.Schema::string()),
    @Schema.Field::required("role", @Schema.Schema::string()),
    build=(u, r) => (u, r),
    deconstruct=p => p,
  )
  let records = [("ada", "admin"), ("grace", "dev")]
  let encoded_bytes = @Stream.Stream::from_view(records[:])
    .pipe_through_channel(
      @Encoding.Csv::encode_schema(
        row_schema,
        columns=["user", "role"][:],
        headers=true,
      ),
    )
    .mk_bytes()
  let bytes = encoded_bytes.value_option().unwrap()
  let decoded_records = @Stream.Stream::succeed(bytes)
    .pipe_through_channel(
      @Encoding.Csv::decode_schema(row_schema, headers=true),
    )
    .run_collect()
  assert_eq(decoded_records, @Concurrent.Outcome::Success(records))
}

///|
async test "Ndjson: encode/decode strings, bytes, schema, and duplex" {
  let items : Array[@json.Json] = [
    @json.Json::number(1.0),
    @json.Json::string("hi"),
    @json.Json::boolean(true),
  ]
  let text = @Encoding.Ndjson::stringify_all(items[:])
  assert_eq(@Encoding.Ndjson::parse_all(text), items)

  // Split UTF-8 bytes mid-line and mid-character
  let chunks = [b"{\"k\":", b"1}\n\n{\"k\":2}"]
  let res = @Stream.Stream::from_view(chunks[:])
    .pipe_through_channel(@Encoding.Ndjson::decode(ignore_empty_lines=true))
    .run_collect()
  match res {
    Success(xs) => assert_eq(xs.length(), 2)
    other => fail("unexpected Ndjson decode outcome: \{other}")
  }

  let pair_schema = @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("tag", @Schema.Schema::string()),
    build=(i, t) => (i, t),
    deconstruct=p => p,
  )
  let echo_str : @Stream.Channel[
    String,
    String,
    @Encoding.NdjsonError,
    @Encoding.NdjsonError,
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    async fn() -> @Stream.ChannelStep[String, @Encoding.NdjsonError, Unit] noraise {
      upstream.next()
    }
  })
  let duplex = @Encoding.Ndjson::duplex_schema_string(
    echo_str,
    input_schema=pair_schema,
    output_schema=pair_schema,
  )
  let vals = [(1, "alpha"), (2, "beta")]
  let out = @Stream.Stream::from_view(vals[:])
    .pipe_through_channel(duplex)
    .run_collect()
  assert_eq(out, @Concurrent.Outcome::Success(vals))

  // Line limit error check
  let too_big = @Stream.Stream::succeed("{\"x\":\"abcdef\"}\n")
    .pipe_through_channel(@Encoding.Ndjson::decode_string(max_line_bytes=5))
    .run_collect()
  assert_true(too_big.is_failure())
}

///|
async test "JsonArray: streaming root, JSON Pointer, Schema, and limits" {
  // Stream root array split across tiny chunks including strings with brackets
  let chunks = ["[", "1, ", "\"a[b]\", ", "{\"x\":[2,3]}", "]"]
  let res = @Stream.Stream::from_view(chunks[:])
    .pipe_through_channel(@Encoding.JsonArray::decode_string())
    .run_collect()
  match res {
    Success(xs) => {
      assert_eq(xs.length(), 3)
      assert_eq(xs[0], @json.Json::number(1.0))
      assert_eq(xs[1], @json.Json::string("a[b]"))
    }
    other => fail("unexpected JsonArray outcome: \{other}")
  }

  // RFC 6901 pointer into nested object with escaped slash (~1)
  let nested = "{\"data/v1\":{\"items\":[10,20,30]}}"
  let ptr_items = @Encoding.JsonArray::parse_string(
    nested,
    pointer="/data~1v1/items",
  )
  assert_eq(ptr_items.length(), 3)
  assert_eq(ptr_items[2], @json.Json::number(30.0))

  // Schema encode_schema -> decode_schema roundtrip
  let item_schema = @Schema.Schema::struct2(
    @Schema.Field::required("k", @Schema.Schema::string()),
    @Schema.Field::required("v", @Schema.Schema::int()),
    build=(k, v) => (k, v),
    deconstruct=p => p,
  )
  let data = [("one", 1), ("two", 2)]
  let encoded = @Stream.Stream::from_view(data[:])
    .pipe_through_channel(@Encoding.JsonArray::encode_schema(item_schema))
    .mk_bytes()
    .value_option()
    .unwrap()
  let roundtrip = @Stream.Stream::succeed(encoded)
    .pipe_through_channel(@Encoding.JsonArray::decode_schema(item_schema))
    .run_collect()
  assert_eq(roundtrip, @Concurrent.Outcome::Success(data))

  // Empty array stream encodes to "[]"
  let empty_str = @Stream.Stream::empty()
    .pipe_through_channel(@Encoding.JsonArray::encode_string())
    .mk_string()
    .value_option()
    .unwrap()
  assert_eq(empty_str, "[]")
}

///|
async test "Sse: WHATWG parser, encoder, retry, decode_data_schema, encode_schema" {
  let seen : Array[@Encoding.SseAnyEvent] = []
  let parser = @Encoding.Sse::make_parser(ev => seen.push(ev))
  let err1 = parser.feed(
    "\u{feff}: keep-alive\r\nid: 42\revent: update\ndata: line1\ndata: line2\n\nretry: 1500\n\n",
  )
  assert_eq(err1, None)
  assert_eq(seen.length(), 2)
  assert_eq(
    seen[0],
    @Encoding.SseAnyEvent::Event({
      event: "update",
      id: Some("42"),
      data: "line1\nline2",
    }),
  )
  assert_eq(
    seen[1],
    @Encoding.SseAnyEvent::Retry({
      duration: @Concurrent.Duration::millis(1500L),
      last_event_id: Some("42"),
    }),
  )

  // Encoder round-trip through Sse::decode
  let enc = @Encoding.Sse::encoder()
  let wire = enc.write(seen[0])
  let decoded = @Stream.Stream::from_view(
      [wire[:8].to_owned(), wire[8:].to_owned()][:],
    )
    .pipe_through_channel(@Encoding.Sse::decode())
    .run_collect()
  assert_eq(
    decoded,
    @Concurrent.Outcome::Success([
      { event: "update", id: Some("42"), data: "line1\nline2", },
    ]),
  )

  // decode_data_schema parses JSON inside data: lines
  let payload_schema = @Schema.Schema::struct2(
    @Schema.Field::required("seq", @Schema.Schema::int()),
    @Schema.Field::required("ok", @Schema.Schema::bool()),
    build=(s, o) => (s, o),
    deconstruct=p => p,
  )
  let sse_json = "data: {\"seq\":1,\"ok\":true}\n\ndata: {\"seq\":2,\"ok\":false}\n\n"
  let payloads = @Stream.Stream::succeed(sse_json)
    .pipe_through_channel(@Encoding.Sse::decode_data_schema(payload_schema))
    .run_collect()
  assert_eq(payloads, @Concurrent.Outcome::Success([(1, true), (2, false)]))

  // max_event_size enforcement: like Effect, the limit applies to the pending
  // (not yet dispatched) event at the end of the chunk.
  let small_parser = @Encoding.Sse::make_parser(_ => (), max_event_size=8)
  assert_true(small_parser.feed("data: 123456789\n") is Some(_))

  // dispatch_empty_named_events + encode_schema / decode_schema
  let empty_seen : Array[@Encoding.SseAnyEvent] = []
  let p2 = @Encoding.Sse::make_parser(
    ev => empty_seen.push(ev),
    dispatch_empty_named_events=true,
  )
  assert_eq(p2.feed("event: complete\n\n"), None)
  assert_eq(empty_seen, [
    @Encoding.SseAnyEvent::Event({ event: "complete", id: None, data: "", }),
  ])

  let ev_schema : @Schema.Schema[(String, String)] = @Schema.Schema::struct2(
    @Schema.Field::required("event", @Schema.Schema::string()),
    @Schema.Field::required("data", @Schema.Schema::string()),
    build=(e, d) => (e, d),
    deconstruct=p => p,
  )
  let sse_wire = @Stream.Stream::from_view([("ping", "ok")][:])
    .pipe_through_channel(@Encoding.Sse::encode_schema(ev_schema))
    .mk_string()
    .value_option()
    .unwrap()
  let dec_ev = @Stream.Stream::succeed(sse_wire)
    .pipe_through_channel(@Encoding.Sse::decode_schema(ev_schema))
    .run_collect()
  assert_eq(dec_ev, @Concurrent.Outcome::Success([("ping", "ok")]))
}

///|
async test "Streaming UTF-8 multi-byte chunk splitting across Csv, Ndjson, JsonArray" {
  // UTF-8 multi-byte emoji "🎉" = F0 9F 8E 89 split across 1-byte chunks
  let emoji_csv = @utf8.encode("k,v\nhello,🎉\n")
  let byte_chunks : Array[Bytes] = []
  for i in 0..<emoji_csv.length() {
    byte_chunks.push(emoji_csv[i:i + 1].to_owned())
  }
  let rows = @Stream.Stream::from_view(byte_chunks[:])
    .pipe_through_channel(@Encoding.Csv::decode())
    .run_collect()
  assert_eq(rows, @Concurrent.Outcome::Success([["k", "v"], ["hello", "🎉"]]))

  let emoji_ndjson = @utf8.encode("{\"msg\":\"🎉\"}\n")
  let nd_chunks : Array[Bytes] = []
  for i in 0..<emoji_ndjson.length() {
    nd_chunks.push(emoji_ndjson[i:i + 1].to_owned())
  }
  let nd_out = @Stream.Stream::from_view(nd_chunks[:])
    .pipe_through_channel(@Encoding.Ndjson::decode())
    .run_collect()
    .value_option()
    .unwrap()
  assert_eq(nd_out.length(), 1)

  let emoji_arr = @utf8.encode("[\"🎉\",42]")
  let arr_chunks : Array[Bytes] = []
  for i in 0..<emoji_arr.length() {
    arr_chunks.push(emoji_arr[i:i + 1].to_owned())
  }
  let arr_out = @Stream.Stream::from_view(arr_chunks[:])
    .pipe_through_channel(@Encoding.JsonArray::decode())
    .run_collect()
  assert_eq(
    arr_out,
    @Concurrent.Outcome::Success([
      @json.Json::string("🎉"),
      @json.Json::number(42.0),
    ]),
  )

  // JsonArray max_depth and max_element_size enforcement
  let depth_err = try {
    let _ = @Encoding.JsonArray::parse_string("[[[1]]]", max_depth=1)
    false
  } catch {
    @Encoding.JsonArrayError(kind=Limit, ..) => true
    _ => false
  }
  assert_true(depth_err)
}
