///|
fn[A, E] parity_expect_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
fn[A, E] parity_expect_err(out : @Concurrent.Outcome[A, E]) -> E raise {
  match out {
    Failure(e) | FailureWithCleanup(e, _) => e
    _ => fail("expected Failure outcome")
  }
}

///|
#derive(Eq, @debug.Debug)
struct ParityEvent {
  seq : Int32
  text : String
}

///|
fn parity_event_schema() -> @Schema.Schema[ParityEvent] {
  @Schema.Schema::struct2(
    @Schema.Field::required("seq", @Schema.Schema::int()),
    @Schema.Field::required("text", @Schema.Schema::string()),
    build=(seq, text) => { seq, text, },
    deconstruct=e => (e.seq, e.text),
  ).annotate(identifier="ParityEvent")
}

///|
#derive(Eq, @debug.Debug)
struct ParityStreamErr {
  code : String
  reason : String
}

///|
fn parity_stream_err_schema() -> @Schema.Schema[ParityStreamErr] {
  @Schema.Schema::struct2(
    @Schema.Field::required("code", @Schema.Schema::string()),
    @Schema.Field::required("reason", @Schema.Schema::string()),
    build=(code, reason) => { code, reason, },
    deconstruct=e => (e.code, e.reason),
  ).annotate(identifier="ParityStreamErr")
}

///|
#derive(Eq, @debug.Debug)
struct ParityUploadMeta {
  title : String
  count : Int32
}

///|
fn parity_upload_meta_schema() -> @Schema.Schema[ParityUploadMeta] {
  @Schema.Schema::struct2(
    @Schema.Field::required("title", @Schema.Schema::string()),
    @Schema.Field::required("count", @Schema.Schema::int_from_string()),
    build=(title, count) => { title, count, },
    deconstruct=m => (m.title, m.count),
  )
}

///|
#derive(Eq, @debug.Debug)
struct ParityResponseHeaders {
  x_count : Int32
  x_optional : String?
}

///|
fn parity_response_headers_schema() -> @Schema.Schema[ParityResponseHeaders] {
  @Schema.Schema::struct2(
    @Schema.Field::required("x-count", @Schema.Schema::int_from_string()),
    @Schema.Field::optional("x-optional", @Schema.Schema::string()),
    build=(x_count, x_optional) => { x_count, x_optional, },
    deconstruct=h => (h.x_count, h.x_optional),
  )
}

///|
#derive(Eq, @debug.Debug)
enum ParityMultiErr {
  Missing(String)
  ConflictText(String)
  ProblemDetail(String)
}

///|
fn parity_multi_err_status(err : ParityMultiErr) -> Int32 {
  match err {
    Missing(_) => 404
    ConflictText(_) => 409
    ProblemDetail(_) => 422
  }
}

///|
fn parity_missing_schema() -> @Schema.Schema[ParityMultiErr] {
  @Schema.Schema::struct1(
    @Schema.Field::required("missingId", @Schema.Schema::string()),
    build=id => Missing(id),
    deconstruct=e => {
      match e {
        Missing(id) => id
        ConflictText(s) | ProblemDetail(s) => s
      }
    },
  )
}

///|
fn parity_conflict_text_schema() -> @HttpApi.HttpApiSchema[ParityMultiErr] {
  @HttpApi.HttpApiSchema::as_text_with(
    @Schema.Schema::declare_(
      decode=j => {
        match j {
          String(s) => ConflictText(s)
          _ => fail("expected conflict text")
        }
      },
      encode=e => {
        match e {
          ConflictText(s) => @json.Json::string(s)
          Missing(s) | ProblemDetail(s) => @json.Json::string(s)
        }
      },
      expected="ConflictText",
      json_schema=@json.Json::object(
        Map([("type", @json.Json::string("string"))]),
      ),
    ),
    encode=e => {
      match e {
        ConflictText(s) => "CONFLICT:\{s}"
        Missing(s) | ProblemDetail(s) => s
      }
    },
    decode=raw => {
      if raw.has_prefix("CONFLICT:") {
        Ok(ConflictText(raw[9:].to_owned()))
      } else {
        Err(
          @Schema.Issue::InvalidValue(
            actual=None,
            message="expected CONFLICT: prefix",
          ),
        )
      }
    },
    status=409,
  )
}

///|
fn parity_problem_err_schema() -> @HttpApi.HttpApiSchema[ParityMultiErr] {
  let inner = @Schema.Schema::struct1(
    @Schema.Field::required("detail", @Schema.Schema::string()),
    build=d => ProblemDetail(d),
    deconstruct=e => {
      match e {
        ProblemDetail(d) => d
        Missing(s) | ConflictText(s) => s
      }
    },
  )
  @HttpApi.HttpApiSchema::as_problem(inner, status=422)
}

///|
#derive(Eq, @debug.Debug)
struct ParityRateLimitErr {
  retry_after : Int32
  reason : String
}

///|
fn parity_rate_limit_schema() -> @Schema.Schema[ParityRateLimitErr] {
  @Schema.Schema::struct2(
    @Schema.Field::required("retryAfter", @Schema.Schema::int()),
    @Schema.Field::required("reason", @Schema.Schema::string()),
    build=(retry_after, reason) => { retry_after, reason, },
    deconstruct=e => (e.retry_after, e.reason),
  )
}

///|
#derive(Eq, @debug.Debug)
struct ParityStrictPayload {
  name : String
  age : Int32
}

///|
fn parity_strict_payload_schema() -> @Schema.Schema[ParityStrictPayload] {
  @Schema.Schema::struct2(
    @Schema.Field::required(
      "name",
      @Schema.Schema::string().check(@Schema.is_non_empty()),
    ),
    @Schema.Field::required("age", @Schema.Schema::int()),
    build=(name, age) => { name, age, },
    deconstruct=p => (p.name, p.age),
  )
}

///|
// 1. SSE buffered codec round-trip
async test "parity: as_stream_sse buffered codec uses real SSE framing" {
  let sse_schema = @HttpApi.HttpApiSchema::as_stream_sse(parity_event_schema())
  let ev : ParityEvent = { seq: 1, text: "hello", }
  let body = match sse_schema.encode_body(ev) {
    Ok(b) => b
    Err(issue) => fail("encode failed: \{issue.format_flat()}")
  }
  assert_eq(body.content_type(), Some("text/event-stream"))
  let raw_bytes = parity_expect_ok(body.to_bytes())
  let wire = @utf8.decode(raw_bytes)
  assert_true(wire.has_prefix("data: "))
  assert_true(wire.has_suffix("\n\n"))
  assert_eq(sse_schema.decode_body(raw_bytes), Ok(ev))

  let ep = @HttpApi.HttpApiEndpoint::get("singleEvent", "/event").add_success_schema(
    sse_schema,
  )
  let api = @HttpApi.HttpApi::make("SseApi").add(
    @HttpApi.HttpApiGroup::make("sse").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle(ep, fn(_req) {
    Success({ seq: 7, text: "world", })
  })
  let client = @HttpApi.HttpApiTest::make(builder)
  let decoded = parity_expect_ok(client.call_empty(ep))
  assert_eq(decoded, { seq: 7, text: "world", })
}

///|
// 2. SSE streaming endpoint emits multiple framed events
async test "parity: SSE handle_stream + call_stream_empty streams multiple typed events" {
  let ep = @HttpApi.HttpApiEndpoint::get("events", "/events")
    .add_success_schema(
      @HttpApi.HttpApiSchema::as_stream_sse(parity_event_schema()),
    )
    .add_error(parity_stream_err_schema(), status=500)
  let api = @HttpApi.HttpApi::make("SseStreamApi").add(
    @HttpApi.HttpApiGroup::make("stream").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle_stream(ep, fn(_req) {
    let items : Array[ParityEvent] = [
      { seq: 1, text: "alpha", },
      { seq: 2, text: "beta", },
      { seq: 3, text: "gamma", },
    ]
    Success(@Stream.Stream::from_array(items[:]))
  })

  // Verify raw HTTP content-type and framing
  let raw_client = builder.to_router().to_client()
  let raw_resp = parity_expect_ok(
    raw_client.get("http://localhost:3000/events"),
  )
  assert_eq(raw_resp.status, 200)
  assert_eq(raw_resp.headers.get("content-type"), Some("text/event-stream"))
  let raw_text = parity_expect_ok(raw_resp.text())
  assert_true(raw_text.contains("data: {\"seq\":1,\"text\":\"alpha\"}\n\n"))
  assert_true(raw_text.contains("data: {\"seq\":3,\"text\":\"gamma\"}\n\n"))

  // Verify typed streaming client
  let api_client = @HttpApi.HttpApiTest::make(builder)
  let stream = parity_expect_ok(api_client.call_stream_empty(ep))
  let collected = parity_expect_ok(stream.run_collect())
  assert_eq(collected, [
    { seq: 1, text: "alpha", },
    { seq: 2, text: "beta", },
    { seq: 3, text: "gamma", },
  ])
}

///|
// 3. SSE mid-stream failure emits event: effect/http-api/stream/failure and decodes typed ApiError
async test "parity: SSE mid-stream failure emits effect/http-api/stream/failure frame" {
  let ep = @HttpApi.HttpApiEndpoint::get("events", "/events")
    .add_success_schema(
      @HttpApi.HttpApiSchema::as_stream_sse(parity_event_schema()),
    )
    .add_error(parity_stream_err_schema(), status=500)
  let api = @HttpApi.HttpApi::make("SseFailApi").add(
    @HttpApi.HttpApiGroup::make("stream").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle_stream(ep, fn(_req) {
    let ok_part : @Stream.Stream[ParityEvent, ParityStreamErr] = @Stream.Stream::from_array([
        { seq: 1, text: "before-fail", },
      ],
    )
    let fail_part : @Stream.Stream[ParityEvent, ParityStreamErr] = @Stream.Stream::fail({
        code: "E_PIPE",
        reason: "upstream reset",
      },
    )
    Success(ok_part.concat(fail_part))
  })

  // Raw wire check for reserved failure event name
  let raw_client = builder.to_router().to_client()
  let raw_resp = parity_expect_ok(
    raw_client.get("http://localhost:3000/events"),
  )
  assert_eq(raw_resp.status, 200)
  let raw_text = parity_expect_ok(raw_resp.text())
  assert_true(
    raw_text.contains("event: effect/http-api/stream/failure\ndata: "),
  )
  assert_true(raw_text.contains("E_PIPE"))

  // Typed client receives preceding item then halts with typed ApiError
  let api_client = @HttpApi.HttpApiTest::make(builder)
  let stream = parity_expect_ok(api_client.call_stream_empty(ep))
  let seen : Array[ParityEvent] = []
  let run_out = stream.run_for_each(fn(ev) {
    seen.push(ev)
    Success(())
  })
  assert_eq(seen, [{ seq: 1, text: "before-fail", }])
  let client_err = parity_expect_err(run_out)
  assert_eq(
    client_err,
    ApiError(status=200, error={ code: "E_PIPE", reason: "upstream reset", }),
  )
}

///|
// 4. SSE immediate stream failure starts with reserved failure event frame
async test "parity: SSE immediate stream failure starts with effect/http-api/stream/failure" {
  let ep = @HttpApi.HttpApiEndpoint::get("failNow", "/fail-now")
    .add_success_schema(
      @HttpApi.HttpApiSchema::as_stream_sse(parity_event_schema()),
    )
    .add_error(parity_stream_err_schema(), status=500)
  let api = @HttpApi.HttpApi::make("SseImmFail").add(
    @HttpApi.HttpApiGroup::make("stream").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle_stream(ep, fn(_req) {
    Success(
      @Stream.Stream::fail({ code: "E_INIT", reason: "immediate failure", }),
    )
  })
  let raw_client = builder.to_router().to_client()
  let raw_resp = parity_expect_ok(
    raw_client.get("http://localhost:3000/fail-now"),
  )
  let text = parity_expect_ok(raw_resp.text())
  assert_true(text.has_prefix("event: effect/http-api/stream/failure\ndata: "))
  let api_client = @HttpApi.HttpApiTest::make(builder)
  let stream = parity_expect_ok(api_client.call_stream_empty(ep))
  let err = parity_expect_err(stream.run_collect())
  assert_eq(
    err,
    ApiError(status=200, error={ code: "E_INIT", reason: "immediate failure", }),
  )
}

///|
// 5. NDJSON streaming response round-trip
async test "parity: NDJSON handle_stream + call_stream round-trip" {
  let ep = @HttpApi.HttpApiEndpoint::get("ndjson", "/items.ndjson").add_success_schema(
    @HttpApi.HttpApiSchema::as_stream_ndjson(parity_event_schema()),
  )
  let api = @HttpApi.HttpApi::make("NdjsonApi").add(
    @HttpApi.HttpApiGroup::make("items").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).group("items", fn(g) {
    g.handle_stream(ep, fn(_req) {
      let xs : Array[ParityEvent] = [
        { seq: 10, text: "first", },
        { seq: 20, text: "second", },
      ]
      Success(@Stream.Stream::from_array(xs[:]))
    })
  })
  let raw_client = builder.to_router().to_client()
  let raw_resp = parity_expect_ok(
    raw_client.get("http://localhost:3000/items.ndjson"),
  )
  assert_eq(raw_resp.headers.get("content-type"), Some("application/x-ndjson"))
  let raw_text = parity_expect_ok(raw_resp.text())
  assert_eq(
    raw_text, "{\"seq\":10,\"text\":\"first\"}\n{\"seq\":20,\"text\":\"second\"}\n",
  )

  let api_client = @HttpApi.HttpApiTest::make(builder)
  let stream = parity_expect_ok(api_client.call_stream_empty(ep))
  let items = parity_expect_ok(stream.run_collect())
  assert_eq(items, [{ seq: 10, text: "first", }, { seq: 20, text: "second", }])
}

///|
// 6. NDJSON streaming request payload round-trip
async test "parity: NDJSON call_with_payload_stream + handle_payload_stream" {
  let ep = @HttpApi.HttpApiEndpoint::post("ingest", "/ingest")
    .set_payload_schema(
      @HttpApi.HttpApiSchema::as_stream_ndjson(parity_event_schema()),
    )
    .add_success(@Schema.Schema::int())
  let api = @HttpApi.HttpApi::make("IngestApi").add(
    @HttpApi.HttpApiGroup::make("ingest").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle_payload_stream(ep, async fn(
    req,
  ) {
    match req.payload.run_collect() {
      Success(items) => {
        let mut sum = 0
        for it in items {
          sum += it.seq
        }
        Success(sum)
      }
      Failure(derr) | FailureWithCleanup(derr, _) =>
        Failure(@HttpApi.HttpApiError::bad_request(message=derr.message))
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  })
  let api_client = @HttpApi.HttpApiTest::make(builder)
  let payload_stream : @Stream.Stream[ParityEvent, @HttpApi.HttpApiDecodeError] = @Stream.Stream::from_array([
      { seq: 5, text: "a", },
      { seq: 15, text: "b", },
      { seq: 22, text: "c", },
    ],
  )
  let total = parity_expect_ok(
    api_client.call_with_payload_stream(
      ep,
      path=(),
      url_params=(),
      headers=(),
      payload_stream~,
    ),
  )
  assert_eq(total, 42)
}

///|
// 7. Uint8Array streaming response and request round-trip
async test "parity: as_stream_uint8_array bidirectional byte chunk streaming" {
  let download_ep = @HttpApi.HttpApiEndpoint::get("download", "/download").add_success_schema(
    @HttpApi.HttpApiSchema::as_stream_uint8_array(
      content_type="application/custom-binary",
    ),
  )
  let upload_ep = @HttpApi.HttpApiEndpoint::post("uploadStream", "/upload")
    .set_payload_schema(@HttpApi.HttpApiSchema::as_stream_uint8_array())
    .add_success(@Schema.Schema::int())
  let api = @HttpApi.HttpApi::make("BinStreamApi").add(
    @HttpApi.HttpApiGroup::make("bin").add(download_ep).add(upload_ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api)
    .handle_stream(download_ep, fn(_req) {
      Success(@Stream.Stream::from_array([b"\x01\x02", b"\x03\x04\x05"]))
    })
    .handle_payload_stream(upload_ep, async fn(req) {
      match req.payload.run_collect() {
        Success(chunks) => {
          let mut n = 0
          for c in chunks {
            n += c.length()
          }
          Success(n)
        }
        Failure(e) | FailureWithCleanup(e, _) =>
          Failure(@HttpApi.HttpApiError::bad_request(message=e.message))
        Defect(d) => Defect(d)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      }
    })

  let client = @HttpApi.HttpApiTest::make(builder)
  let stream = parity_expect_ok(client.call_stream_empty(download_ep))
  let chunks = parity_expect_ok(stream.run_collect())
  assert_eq(chunks, [b"\x01\x02", b"\x03\x04\x05"])

  let up_stream : @Stream.Stream[Bytes, @HttpApi.HttpApiDecodeError] = @Stream.Stream::from_array([
      b"hello ", b"world",
    ],
  )
  let byte_count = parity_expect_ok(
    client.call_with_payload_stream(
      upload_ep,
      path=(),
      url_params=(),
      headers=(),
      payload_stream=up_stream,
    ),
  )
  assert_eq(byte_count, 11)
}

///|
// 8. Multipart boundary encode/decode for typed struct and binary FormData
async test "parity: as_multipart, as_multipart_stream, and as_multipart_form_data round-trip" {
  let struct_ep = @HttpApi.HttpApiEndpoint::post("meta", "/upload-meta")
    .set_payload_schema(
      @HttpApi.HttpApiSchema::as_multipart(parity_upload_meta_schema()),
    )
    .add_success(@Schema.Schema::string())
  let stream_ep = @HttpApi.HttpApiEndpoint::post("metaStream", "/upload-stream")
    .set_payload_schema(
      @HttpApi.HttpApiSchema::as_multipart_stream(parity_upload_meta_schema()),
    )
    .add_success(@Schema.Schema::string())
  let file_ep = @HttpApi.HttpApiEndpoint::post("fileForm", "/upload-file")
    .set_payload_schema(@HttpApi.HttpApiSchema::as_multipart_form_data())
    .add_success_schema(@HttpApi.HttpApiSchema::as_multipart_form_data())

  let api = @HttpApi.HttpApi::make("MultipartApi").add(
    @HttpApi.HttpApiGroup::make("uploads")
    .add(struct_ep)
    .add(stream_ep)
    .add(file_ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api)
    .handle(struct_ep, fn(req) {
      let ct = req.request.headers.get("content-type").unwrap_or("")
      if !ct.contains("multipart/form-data; boundary=") {
        return Failure(
          @HttpApi.HttpApiError::bad_request(message="missing boundary"),
        )
      }
      Success("\{req.payload.title}:\{req.payload.count}")
    })
    .handle(stream_ep, fn(req) {
      Success("stream:\{req.payload.title}:\{req.payload.count}")
    })
    .handle(file_ep, fn(req) { Success(req.payload) })

  let client = @HttpApi.HttpApiTest::make(builder)
  let r1 = parity_expect_ok(
    client.call_with_payload(struct_ep, { title: "report", count: 3, }),
  )
  assert_eq(r1, "report:3")

  let r2 = parity_expect_ok(
    client.call_with_payload(stream_ep, { title: "batch", count: 9, }),
  )
  assert_eq(r2, "stream:batch:9")

  let form = @Http.FormData::empty()
    .append_field("owner", "alice")
    .append_file(
      "doc",
      "payload.bin",
      b"\x00\xDE\xAD\xBE\xEF",
      content_type="application/octet-stream",
    )
  let echoed = parity_expect_ok(client.call_with_payload(file_ep, form))
  assert_eq(echoed.entries.length(), 2)
  assert_eq(
    echoed.entries[0],
    @Http.FormDataEntry::TextField(
      name="owner",
      value="alice",
      content_type=Some("text/plain"),
    ),
  )
  assert_eq(
    echoed.entries[1],
    @Http.FormDataEntry::FileField(
      name="doc",
      filename="payload.bin",
      content_type="application/octet-stream",
      data=b"\x00\xDE\xAD\xBE\xEF",
    ),
  )
}

///|
// 9. with_typed_headers server encoding + client extraction round-trip (optional omitted)
async test "parity: with_typed_headers encodes headers on server, omits None, decodes on client" {
  let success_s = @HttpApi.HttpApiSchema::as_json(
    @Schema.Schema::string(),
    status=201,
  ).with_typed_headers(parity_response_headers_schema())
  assert_true(success_s.is_with_headers())
  assert_eq(success_s.get_status_success(), 201)

  let ep = @HttpApi.HttpApiEndpoint::get("withHdrs", "/with-hdrs").add_success_schema(
    success_s,
  )
  let api = @HttpApi.HttpApi::make("HdrsApi").add(
    @HttpApi.HttpApiGroup::make("hdrs").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle(ep, fn(_req) {
    Success(
      @HttpApi.HttpApiSchema::with_headers_value("ok", {
        x_count: 2,
        x_optional: None,
      }),
    )
  })

  // Check raw wire headers: x-count present, x-optional omitted
  let raw_client = builder.to_router().to_client()
  let raw_resp = parity_expect_ok(
    raw_client.get("http://localhost:3000/with-hdrs"),
  )
  assert_eq(raw_resp.status, 201)
  assert_eq(raw_resp.headers.get("x-count"), Some("2"))
  assert_eq(raw_resp.headers.get("x-optional"), None)

  // Typed client decodes body + typed headers
  let api_client = @HttpApi.HttpApiTest::make(builder)
  let decoded = parity_expect_ok(api_client.call_empty(ep))
  assert_eq(decoded, { body: "ok", headers: { x_count: 2, x_optional: None, }, })
}

///|
// 10. with_typed_headers client validation rejects invalid/missing response header
async test "parity: with_typed_headers client fails with DecodeError(ResponseHeaders) on bad header" {
  let success_s = @HttpApi.HttpApiSchema::as_json(@Schema.Schema::string()).with_typed_headers(
    parity_response_headers_schema(),
  )
  let ep = @HttpApi.HttpApiEndpoint::get("badHdr", "/bad-hdr").add_success_schema(
    success_s,
  )
  let api = @HttpApi.HttpApi::make("BadHdrApi").add(
    @HttpApi.HttpApiGroup::make("hdrs").add(ep),
  )
  // Server raw handler returns non-numeric x-count header
  let builder = @HttpApi.HttpApiBuilder::make(api).handle_raw(ep, fn(_req) {
    Success(
      @Http.HttpServerResponse::json(@json.Json::string("ok")).set_header(
        "x-count", "not-an-int",
      ),
    )
  })
  let api_client = @HttpApi.HttpApiTest::make(builder)
  let err = parity_expect_err(api_client.call_empty(ep))
  match err {
    DecodeError(status=200, error=derr) =>
      assert_eq(derr.location, @HttpApi.HttpApiDecodeLocation::ResponseHeaders)
    other => fail("expected DecodeError(ResponseHeaders), got: \{other}")
  }
}

///|
// 11. with_typed_headers server header encoding failure returns 500
async test "parity: with_typed_headers server header encoding error responds with 500" {
  let strict_hdr_schema = @Schema.Schema::struct1(
    @Schema.Field::required(
      "x-token",
      @Schema.Schema::string().check(@Schema.is_min_length(5)),
    ),
    build=v => v,
    deconstruct=v => v,
  )
  let success_s = @HttpApi.HttpApiSchema::as_json(@Schema.Schema::string()).with_typed_headers(
    strict_hdr_schema,
  )
  let ep = @HttpApi.HttpApiEndpoint::get("encFail", "/enc-fail").add_success_schema(
    success_s,
  )
  let api = @HttpApi.HttpApi::make("EncFailApi").add(
    @HttpApi.HttpApiGroup::make("hdrs").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api)
    .with_decode_error_handler(e => e.to_response())
    .handle(ep, fn(_req) {
      // "ab" violates min_length(5) on encode
      Success(@HttpApi.HttpApiSchema::with_headers_value("ok", "ab"))
    })
  let raw_client = builder.to_router().to_client()
  let resp = parity_expect_ok(raw_client.get("http://localhost:3000/enc-fail"))
  assert_eq(resp.status, 500)
  let body_json = parity_expect_ok(resp.json())
  match @HttpApi.HttpApiDecodeError::from_json(body_json) {
    Some(derr) => assert_eq(derr.location, ResponseHeaders)
    None => fail("expected ResponseHeaders decode error")
  }
}

///|
// 12. with_headers(Map) runtime validation on handle_raw and client decode
async test "parity: with_headers(Map) validates headers at runtime on server and client" {
  let map_hdr_schema : @Schema.Schema[Map[String, String]] = @Schema.Schema::declare_(
    decode=j => {
      match j {
        Object(obj) =>
          match obj.get("x-trace-id") {
            Some(String(v)) if !v.is_empty() => Map([("x-trace-id", v)])
            _ => fail("missing x-trace-id response header")
          }
        _ => fail("expected headers object")
      }
    },
    encode=m => {
      let out : Map[String, @json.Json] = Map([])
      for k, v in m {
        out[k] = @json.Json::string(v)
      }
      @json.Json::object(out)
    },
    expected="TraceHeaders",
    json_schema=@json.Json::object(
      Map([
        ("type", @json.Json::string("object")),
        (
          "properties",
          @json.Json::object(
            Map([
              (
                "x-trace-id",
                @json.Json::object(
                  Map([("type", @json.Json::string("string"))]),
                ),
              ),
            ]),
          ),
        ),
      ]),
    ),
  )
  let ep = @HttpApi.HttpApiEndpoint::get("traced", "/traced").add_success_schema(
    @HttpApi.HttpApiSchema::as_json(@Schema.Schema::string()).with_headers(
      map_hdr_schema,
    ),
  )
  let api = @HttpApi.HttpApi::make("MapHdrApi").add(
    @HttpApi.HttpApiGroup::make("ops").add(ep),
  )
  let ok_builder = @HttpApi.HttpApiBuilder::make(api).handle_raw(ep, fn(_req) {
    Success(
      @Http.HttpServerResponse::json(@json.Json::string("done")).set_header(
        "x-trace-id", "trace-99",
      ),
    )
  })
  let raw_resp = parity_expect_ok(
    ok_builder.to_router().to_client().get("http://localhost:3000/traced"),
  )
  assert_eq(raw_resp.status, 200)
  assert_eq(
    @HttpApi.HttpApiClient::decode_response_headers(ep, raw_resp),
    Ok(Map([("x-trace-id", "trace-99")])),
  )
  assert_eq(
    parity_expect_ok(@HttpApi.HttpApiTest::make(ok_builder).call_empty(ep)),
    "done",
  )

  // Missing required header triggers 500 on handle_raw server
  let bad_builder = @HttpApi.HttpApiBuilder::make(api).handle_raw(ep, fn(_req) {
    Success(@Http.HttpServerResponse::json(@json.Json::string("done")))
  })
  let bad_resp = parity_expect_ok(
    bad_builder.to_router().to_client().get("http://localhost:3000/traced"),
  )
  assert_eq(bad_resp.status, 500)
}

///|
// 13. Multi-status per-endpoint error schemas dispatch by HTTP status code
async test "parity: multi-status endpoint errors dispatch by status (404 JSON, 409 text, 422 problem+json)" {
  let id_schema = @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::string()),
    build=s => s,
    deconstruct=s => s,
  )
  let ep = @HttpApi.HttpApiEndpoint::get("item", "/items/:id")
    .set_path(id_schema)
    .add_success(@Schema.Schema::string())
    .add_error(
      parity_missing_schema(),
      status=404,
      status_of=parity_multi_err_status,
      description="Missing item",
    )
    .add_error_schema_for_status(
      parity_conflict_text_schema(),
      description="Conflict text",
    )
    .add_error_schema_for_status(
      parity_problem_err_schema(),
      description="Unprocessable problem",
    )

  let api = @HttpApi.HttpApi::make("MultiErrApi").add(
    @HttpApi.HttpApiGroup::make("items").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle(ep, fn(req) {
    match req.path {
      "ok" => Success("found")
      "404" => Failure(Missing("item-404"))
      "409" => Failure(ConflictText("already-exists"))
      "422" => Failure(ProblemDetail("invalid state"))
      _ => Success("other")
    }
  })

  let raw = builder.to_router().to_client()
  let r409 = parity_expect_ok(raw.get("http://localhost:3000/items/409"))
  assert_eq(r409.status, 409)
  assert_eq(r409.headers.get("content-type"), Some("text/plain"))
  assert_eq(parity_expect_ok(r409.text()), "CONFLICT:already-exists")

  let r422 = parity_expect_ok(raw.get("http://localhost:3000/items/422"))
  assert_eq(r422.status, 422)
  assert_eq(r422.headers.get("content-type"), Some("application/problem+json"))

  let client = @HttpApi.HttpApiTest::make(builder)
  assert_eq(parity_expect_ok(client.call_with_path(ep, "ok")), "found")
  assert_eq(
    parity_expect_err(client.call_with_path(ep, "404")),
    ApiError(status=404, error=Missing("item-404")),
  )
  assert_eq(
    parity_expect_err(client.call_with_path(ep, "409")),
    ApiError(status=409, error=ConflictText("already-exists")),
  )
  assert_eq(
    parity_expect_err(client.call_with_path(ep, "422")),
    ApiError(status=422, error=ProblemDetail("invalid state")),
  )
}

///|
// 14. Multi-status error with with_typed_headers encodes and decodes error headers
async test "parity: error schema with_typed_headers round-trips error body and headers" {
  let err_hdrs_schema = @Schema.Schema::struct1(
    @Schema.Field::required("retry-after", @Schema.Schema::int_from_string()),
    build=s => s,
    deconstruct=s => s,
  )
  let err_schema = @HttpApi.HttpApiSchema::as_json(
    @Schema.Schema::string(),
    status=429,
  ).with_typed_headers(err_hdrs_schema)
  let ep = @HttpApi.HttpApiEndpoint::get("limited", "/limited")
    .add_success(@Schema.Schema::string())
    .add_error_schema(err_schema)
  let api = @HttpApi.HttpApi::make("ErrHdrApi").add(
    @HttpApi.HttpApiGroup::make("ops").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle(ep, fn(_req) {
    Failure(@HttpApi.HttpApiSchema::with_headers_value("slow down", 60))
  })
  let client = @HttpApi.HttpApiTest::make(builder)
  let err = parity_expect_err(client.call_empty(ep))
  assert_eq(
    err,
    ApiError(status=429, error={ body: "slow down", headers: 60, }),
  )
}

///|
// 15. group.add_error runtime encode/decode fallback & schema validation
async test "parity: group.add_error runtime encode and decode fallback" {
  let ep = @HttpApi.HttpApiEndpoint::get("work", "/work").add_success(
    @Schema.Schema::string(),
  )
  let group = @HttpApi.HttpApiGroup::make("jobs")
    .add(ep)
    .add_error(
      parity_rate_limit_schema(),
      status=429,
      description="Rate limited",
    )
  let api = @HttpApi.HttpApi::make("GroupErrApi").add(group)

  let rate_body = parity_rate_limit_schema().encode({
    retry_after: 30,
    reason: "burst",
  })
  let ok_builder = @HttpApi.HttpApiBuilder::make(api).group("jobs", fn(g) {
    g.handle(ep, fn(_req) {
      Failure(
        @HttpApi.HttpApiError::Custom(
          status=429,
          tag="RateLimited",
          message="burst",
          body=Some(rate_body),
        ),
      )
    })
  })
  let client = @HttpApi.HttpApiTest::make(ok_builder)
  let err = parity_expect_err(client.call_empty(ep, group_id="jobs"))
  match err {
    ApiError(status=429, error=Custom(status=429, body=Some(j), ..)) => {
      let decoded = parity_rate_limit_schema().decode(j)
      assert_eq(decoded, { retry_after: 30, reason: "burst", })
    }
    other => fail("expected group-error ApiError(429), got: \{other}")
  }

  // Malformed 429 body fails group schema validation on client with DecodeError(429)
  let bad_builder = @HttpApi.HttpApiBuilder::make(api).group("jobs", fn(g) {
    g.handle_raw(ep, fn(_req) {
      Success(
        @Http.HttpServerResponse::json(
          { "retryAfter": "not-an-int", "reason": "bad" },
          status=429,
        ),
      )
    })
  })
  let bad_err = parity_expect_err(
    @HttpApi.HttpApiTest::make(bad_builder).call_empty(ep, group_id="jobs"),
  )
  match bad_err {
    DecodeError(status=429, ..) => ()
    other =>
      fail("expected DecodeError(429) for malformed group error, got: \{other}")
  }
}

///|
// 16. api.add_error runtime encode/decode fallback across groups
async test "parity: api.add_error runtime encode and decode fallback" {
  let maint_schema = @Schema.Schema::struct1(
    @Schema.Field::required("window", @Schema.Schema::string()),
    build=w => w,
    deconstruct=w => w,
  )
  let ep = @HttpApi.HttpApiEndpoint::get("ping", "/ping").add_success(
    @Schema.Schema::string(),
  )
  let api = @HttpApi.HttpApi::make("ApiErrApi")
    .add(@HttpApi.HttpApiGroup::make("health").add(ep))
    .add_error(maint_schema, status=503, description="Maintenance")

  let maint_body = maint_schema.encode("02:00-03:00Z")
  let builder = @HttpApi.HttpApiBuilder::make(api).handle(ep, fn(_req) {
    Failure(
      @HttpApi.HttpApiError::Custom(
        status=503,
        tag="Maintenance",
        message="down",
        body=Some(maint_body),
      ),
    )
  })
  let client = @HttpApi.HttpApiTest::make(builder)
  let err = parity_expect_err(client.call_empty(ep))
  match err {
    ApiError(status=503, error=Custom(status=503, body=Some(j), ..)) =>
      assert_eq(maint_schema.decode(j), "02:00-03:00Z")
    other => fail("expected API-level ApiError(503), got: \{other}")
  }
}

///|
// 17. API ParseOptions propagate through HttpApiGroupBuilder::handle (excess properties & errors mode)
async test "parity: API ParseOptions (on_excess_property=Error, errors=First/All) propagate through group builders" {
  let ep = @HttpApi.HttpApiEndpoint::post("create", "/create")
    .set_payload(parity_strict_payload_schema())
    .add_success(@Schema.Schema::string())

  let strict_api = @HttpApi.HttpApi::make("StrictApi")
    .add(@HttpApi.HttpApiGroup::make("items").add(ep))
    .with_parse_options({
      errors: @Schema.Errors::All,
      on_excess_property: @Schema.OnExcessProperty::Reject,
    })

  let strict_builder = @HttpApi.HttpApiBuilder::make(strict_api)
    .with_decode_error_handler(e => e.to_response())
    .group("items", fn(g) {
      g.handle(ep, fn(req) { Success(req.payload.name) })
    })
  let raw_strict = strict_builder.to_router().to_client()
  // Excess property "extra" must be rejected with 400
  let excess_resp = parity_expect_ok(
    raw_strict.post(
      "http://localhost:3000/create",
      body=@Http.HttpBody::json({ "name": "alice", "age": 30, "extra": true }),
    ),
  )
  assert_eq(excess_resp.status, 400)

  // Both fields invalid under Errors::All -> multiple issues reported
  let multi_bad = parity_expect_ok(
    raw_strict.post(
      "http://localhost:3000/create",
      body=@Http.HttpBody::json({ "name": "", "age": "bad" }),
    ),
  )
  assert_eq(multi_bad.status, 400)
  match
    @HttpApi.HttpApiDecodeError::from_json(parity_expect_ok(multi_bad.json())) {
    Some(derr) => assert_true(derr.issues.length() >= 2)
    None => fail("expected decode error JSON")
  }

  // Under Errors::First -> at most 1 issue reported
  let first_api = @HttpApi.HttpApi::make("FirstApi")
    .add(@HttpApi.HttpApiGroup::make("items").add(ep))
    .with_parse_options({
      errors: @Schema.Errors::First,
      on_excess_property: @Schema.OnExcessProperty::Ignore,
    })
  let first_builder = @HttpApi.HttpApiBuilder::make(first_api)
    .with_decode_error_handler(e => e.to_response())
    .group("items", fn(g) {
      g.handle(ep, fn(req) { Success(req.payload.name) })
    })
  let first_bad = parity_expect_ok(
    first_builder
    .to_router()
    .to_client()
    .post(
      "http://localhost:3000/create",
      body=@Http.HttpBody::json({ "name": "", "age": "bad" }),
    ),
  )
  assert_eq(first_bad.status, 400)
  match
    @HttpApi.HttpApiDecodeError::from_json(parity_expect_ok(first_bad.json())) {
    Some(derr) => assert_eq(derr.issues.length(), 1)
    None => fail("expected decode error JSON")
  }
}

///|
// 18. Endpoint-level with_parse_options overrides API ParseOptions
async test "parity: endpoint with_parse_options overrides API-level ParseOptions" {
  let lenient_ep = @HttpApi.HttpApiEndpoint::post("lenient", "/lenient")
    .set_payload(parity_strict_payload_schema())
    .add_success(@Schema.Schema::string())
    .with_parse_options({
      errors: @Schema.Errors::All,
      on_excess_property: @Schema.OnExcessProperty::Ignore,
    })
  let strict_ep = @HttpApi.HttpApiEndpoint::post("strict", "/strict")
    .set_payload(parity_strict_payload_schema())
    .add_success(@Schema.Schema::string())

  let api = @HttpApi.HttpApi::make("OverrideApi")
    .add(@HttpApi.HttpApiGroup::make("g").add(lenient_ep).add(strict_ep))
    .with_parse_options({
      errors: @Schema.Errors::All,
      on_excess_property: @Schema.OnExcessProperty::Reject,
    })

  let builder = @HttpApi.HttpApiBuilder::make(api).group("g", fn(g) {
    g
    .handle(lenient_ep, fn(req) { Success(req.payload.name) })
    .handle(strict_ep, fn(req) { Success(req.payload.name) })
  })
  let raw = builder.to_router().to_client()
  let r_lenient = parity_expect_ok(
    raw.post(
      "http://localhost:3000/lenient",
      body=@Http.HttpBody::json({ "name": "ok", "age": 1, "extra": "ignored" }),
    ),
  )
  assert_eq(r_lenient.status, 200)
  let r_strict = parity_expect_ok(
    raw.post(
      "http://localhost:3000/strict",
      body=@Http.HttpBody::json({ "name": "ok", "age": 1, "extra": "rejected" }),
    ),
  )
  assert_eq(r_strict.status, 400)
}

///|
// 19. with_decode_error_handler propagates through group handle and handle_raw regardless of registration order
async test "parity: with_decode_error_handler propagates through HttpApiGroupBuilder handle and handle_raw" {
  let ep_typed = @HttpApi.HttpApiEndpoint::post("typed", "/typed")
    .set_payload(parity_strict_payload_schema())
    .add_success(@Schema.Schema::string())
  let ep_raw = @HttpApi.HttpApiEndpoint::post("raw", "/raw")
    .set_payload(parity_strict_payload_schema())
    .add_success(@Schema.Schema::string())
  let api = @HttpApi.HttpApi::make("DecodeHandlerApi").add(
    @HttpApi.HttpApiGroup::make("g").add(ep_typed).add(ep_raw),
  )

  // Register .group(...) BEFORE .with_decode_error_handler(...)
  let builder = @HttpApi.HttpApiBuilder::make(api)
    .group("g", fn(g) {
      g
      .handle(ep_typed, fn(req) { Success(req.payload.name) })
      .handle_raw(ep_raw, fn(req) {
        Success(@Http.HttpServerResponse::text(req.payload.name))
      })
    })
    .with_decode_error_handler(fn(err) {
      @Http.HttpServerResponse::text(
        "CUSTOM:\{err.location.to_string()}",
        status=422,
      )
    })

  let raw = builder.to_router().to_client()
  let r1 = parity_expect_ok(
    raw.post(
      "http://localhost:3000/typed",
      body=@Http.HttpBody::json({ "name": "", "age": "bad" }),
    ),
  )
  assert_eq(r1.status, 422)
  assert_eq(parity_expect_ok(r1.text()), "CUSTOM:Payload")

  let r2 = parity_expect_ok(
    raw.post(
      "http://localhost:3000/raw",
      body=@Http.HttpBody::json({ "name": "", "age": "bad" }),
    ),
  )
  assert_eq(r2.status, 422)
  assert_eq(parity_expect_ok(r2.text()), "CUSTOM:Payload")
}

///|
// 20. HttpApiDecodeError status codes for all 6 locations
test "parity: HttpApiDecodeError maps request locations to 400 and response locations to 500" {
  let req_locs : Array[@HttpApi.HttpApiDecodeLocation] = [
    Path,
    Query,
    Headers,
    Payload,
  ]
  for loc in req_locs {
    let err = @HttpApi.HttpApiDecodeError::new(loc, "bad input")
    assert_eq(err.status(), 400)
    assert_eq(err.to_response().status, 400)
  }
  let resp_locs : Array[@HttpApi.HttpApiDecodeLocation] = [
    Body,
    ResponseHeaders,
  ]
  for loc in resp_locs {
    let err = @HttpApi.HttpApiDecodeError::new(loc, "encode fail")
    assert_eq(err.status(), 500)
    assert_eq(err.to_response().status, 500)
  }
}

///|
// 21. Security Bearer & custom HTTP scheme edge cases (case-insensitive, multi-space, malformed)
test "parity: HttpApiSecurity bearer and custom HTTP scheme edge cases" {
  let bearer = @HttpApi.HttpApiSecurity::bearer()
  let token_scheme = @HttpApi.HttpApiSecurity::http(scheme="Token")
  let make_req = fn(auth : String) {
    @Http.HttpServerRequest::make(
      Get,
      "/",
      headers=@Http.Headers::from_input([("authorization", auth)]),
    )
  }

  // Case-insensitive scheme match
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(bearer, make_req("bEaReR abc123")),
    Some(@HttpApi.SecurityCredential::token("abc123")),
  )
  // Multiple spaces before token
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(
      bearer,
      make_req("Bearer   abc123"),
    ),
    Some(@HttpApi.SecurityCredential::token("abc123")),
  )
  // Custom HTTP scheme
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(
      token_scheme,
      make_req("Token abc123"),
    ),
    Some(@HttpApi.SecurityCredential::token("abc123")),
  )
  // Mismatched scheme and malformed header without separator rejected
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(bearer, make_req("Basic abc123")),
    None,
  )
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(bearer, make_req("Bearerabc123")),
    None,
  )
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(bearer, make_req("Bearer   ")),
    None,
  )
}

///|
// 22. Security Basic auth edge cases (colons in password, mismatched scheme, missing colon, invalid base64)
test "parity: HttpApiSecurity Basic auth colon-splitting and rejection edge cases" {
  let basic = @HttpApi.HttpApiSecurity::basic()
  let make_req = fn(auth : String) {
    @Http.HttpServerRequest::make(
      Get,
      "/",
      headers=@Http.Headers::from_input([("authorization", auth)]),
    )
  }

  let with_colons = @base64.encode(@utf8.encode("alice:secret:with:colons"))
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(
      basic,
      make_req("Basic \{with_colons}"),
    ),
    Some(@HttpApi.SecurityCredential::basic("alice", "secret:with:colons")),
  )

  // Empty password allowed after colon
  let empty_pw = @base64.encode(@utf8.encode("alice:"))
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(
      basic,
      make_req("basic \{empty_pw}"),
    ),
    Some(@HttpApi.SecurityCredential::basic("alice", "")),
  )

  // Different scheme rejected
  let valid_b64 = @base64.encode(@utf8.encode("alice:secret"))
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(
      basic,
      make_req("Bearer \{valid_b64}"),
    ),
    None,
  )

  // Missing colon rejected
  let no_colon = @base64.encode(@utf8.encode("alicesecret"))
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(
      basic,
      make_req("Basic \{no_colon}"),
    ),
    None,
  )

  // Invalid base64 rejected
  assert_eq(
    @HttpApi.HttpApiBuilder::security_decode(basic, make_req("Basic !!!notb64")),
    None,
  )
}

///|
// 23. Cookie multi-value extraction + optional security middleware runtime behavior
async test "parity: Cookie security multi-cookie parsing and optional security middleware" {
  let cookie_sec = @HttpApi.HttpApiSecurity::cookie(key="session")
  let req = @Http.HttpServerRequest::make(
    Get,
    "/",
    headers=@Http.Headers::from_input([
      ("cookie", "theme=dark; session=tok-xyz; lang=en"),
    ]),
  )
  assert_eq(
    cookie_sec.decode_security(req),
    Some(@HttpApi.SecurityCredential::token("tok-xyz")),
  )

  let user_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "parity/OptUser",
  )
  let opt_mw = @HttpApi.HttpApiMiddleware::security_tag(
    "optCookie",
    cookie_sec,
    user_tag,
    fn(cred, _req) {
      match cred.as_token() {
        Some(t) if t.value() == "good-sess" => Success("alice")
        _ => Failure(@HttpApi.HttpApiError::unauthorized(message="bad session"))
      }
    },
    optional=true,
  )
  let whoami = @HttpApi.HttpApiEndpoint::get("whoami", "/whoami")
    .add_success(@Schema.Schema::string())
    .middleware(opt_mw)
  let api = @HttpApi.HttpApi::make("OptAuthApi").add(
    @HttpApi.HttpApiGroup::make("auth").add(whoami),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle(whoami, fn(req) {
    Success(req.context.get(user_tag).unwrap_or("anonymous"))
  })
  let client = @HttpApi.HttpApiTest::make(builder)

  // Anonymous request succeeds with fallback
  assert_eq(parity_expect_ok(client.call_empty(whoami)), "anonymous")
  // Valid cookie authenticates
  let authed = client.with_api_key(cookie_sec, "good-sess")
  assert_eq(parity_expect_ok(authed.call_empty(whoami)), "alice")
  // Invalid cookie still fails with 401
  let bad = client.with_api_key(cookie_sec, "wrong-sess")
  assert_eq(parity_expect_err(bad.call_empty(whoami)).status(), Some(401))
}

///|
// 24. Colon action suffix paths in OpenAPI (/:id:wait -> /{id}:wait, /offers:resolve -> /offers:resolve)
test "parity: OpenApi preserves colon action suffixes in path templates and parameters" {
  let id_schema = @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::string()),
    build=s => s,
    deconstruct=s => s,
  )
  let wait_ep = @HttpApi.HttpApiEndpoint::post("wait", "/operations/:id:wait")
    .set_path(id_schema)
    .add_success(@Schema.Schema::string())
  let resolve_ep = @HttpApi.HttpApiEndpoint::post("resolve", "/offers:resolve").add_success(
    @Schema.Schema::string(),
  )
  let api = @HttpApi.HttpApi::make("ActionApi").add(
    @HttpApi.HttpApiGroup::make("ops").add(wait_ep).add(resolve_ep),
  )
  let spec = @HttpApi.OpenApi::from_api_json(api)
  match spec {
    Object(root) =>
      match root.get("paths") {
        Some(Object(paths)) => {
          assert_true(paths.contains("/operations/{id}:wait"))
          assert_false(paths.contains("/operations/{id:wait}"))
          assert_true(paths.contains("/offers:resolve"))
          match paths.get("/operations/{id}:wait") {
            Some(Object(item)) =>
              match item.get("post") {
                Some(Object(op)) =>
                  match op.get("parameters") {
                    Some(Array(params)) => {
                      assert_eq(params.length(), 1)
                      match params[0] {
                        Object(p) => {
                          assert_eq(
                            p.get("name"),
                            Some(@json.Json::string("id")),
                          )
                          assert_eq(
                            p.get("in"),
                            Some(@json.Json::string("path")),
                          )
                          assert_eq(
                            p.get("required"),
                            Some(@json.Json::boolean(true)),
                          )
                        }
                        _ => fail("expected param object")
                      }
                    }
                    _ => fail("expected parameters array")
                  }
                _ => fail("expected post operation")
              }
            _ => fail("missing /operations/{id}:wait")
          }
          match paths.get("/offers:resolve") {
            Some(Object(item)) =>
              match item.get("post") {
                Some(Object(op)) =>
                  assert_eq(op.get("parameters"), Some(@json.Json::array([])))
                _ => fail("expected post operation")
              }
            _ => fail("missing /offers:resolve")
          }
        }
        _ => fail("missing paths")
      }
    _ => fail("expected OpenAPI object")
  }
}

///|
// 25. Colon action suffix paths end-to-end runtime dispatch and url_builder
async test "parity: colon action suffix paths route and decode cleanly end-to-end" {
  let id_schema = @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::string()),
    build=s => s,
    deconstruct=s => s,
  )
  let wait_ep = @HttpApi.HttpApiEndpoint::post("wait", "/operations/:id:wait")
    .set_path(id_schema)
    .add_success(@Schema.Schema::string())
  let cancel_ep = @HttpApi.HttpApiEndpoint::post(
      "cancel", "/operations/:id:cancel",
    )
    .set_path(id_schema)
    .add_success(@Schema.Schema::string())
  let resolve_ep = @HttpApi.HttpApiEndpoint::post("resolve", "/offers:resolve").add_success(
    @Schema.Schema::string(),
  )

  let api = @HttpApi.HttpApi::make("ColonRuntimeApi").add(
    @HttpApi.HttpApiGroup::make("ops")
    .add(wait_ep)
    .add(cancel_ep)
    .add(resolve_ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api)
    .handle(wait_ep, fn(req) { Success("wait:\{req.path}") })
    .handle(cancel_ep, fn(req) { Success("cancel:\{req.path}") })
    .handle(resolve_ep, fn(_req) { Success("resolved") })

  let client = @HttpApi.HttpApiTest::make(builder)
  assert_eq(
    client.url_builder(wait_ep, path="op-42", url_params=()),
    Ok("http://localhost:3000/operations/op-42:wait"),
  )
  assert_eq(
    client.url_builder(resolve_ep, path=(), url_params=()),
    Ok("http://localhost:3000/offers:resolve"),
  )
  assert_eq(
    parity_expect_ok(client.call_with_path(wait_ep, "op-42")),
    "wait:op-42",
  )
  assert_eq(
    parity_expect_ok(client.call_with_path(cancel_ep, "op-42")),
    "cancel:op-42",
  )
  assert_eq(parity_expect_ok(client.call_empty(resolve_ep)), "resolved")

  // Non-matching suffix returns 404
  let raw = builder.to_router().to_client()
  let miss = parity_expect_ok(
    raw.post("http://localhost:3000/operations/op-42:unknown"),
  )
  assert_eq(miss.status, 404)
}

///|
// 26. OpenAPI emits empty "security": [] on root and unprotected operations
// (Effect OpenApi.fromApi always writes both)
test "parity: OpenApi emits empty security arrays when no security applies" {
  let public_ep = @HttpApi.HttpApiEndpoint::get("health", "/health").add_success(
    @Schema.Schema::string(),
  )
  let api = @HttpApi.HttpApi::make("PublicApi").add(
    @HttpApi.HttpApiGroup::make("ops").add(public_ep),
  )
  let spec = @HttpApi.OpenApi::from_api_json(api)
  match spec {
    Object(root) => {
      assert_eq(root.get("security"), Some(Json::array([])))
      match root.get("paths") {
        Some(Object(paths)) =>
          match paths.get("/health") {
            Some(Object(item)) =>
              match item.get("get") {
                Some(Object(op)) =>
                  assert_eq(op.get("security"), Some(Json::array([])))
                _ => fail("expected get op")
              }
            _ => fail("expected /health")
          }
        _ => fail("expected paths")
      }
    }
    _ => fail("expected object")
  }
}

///|
// 27. OpenAPI emits {} for optional security middleware and combines stacked AND/OR
test "parity: OpenApi emits {} for optional security middleware and AND/OR stacked security" {
  let bearer = @HttpApi.HttpApiSecurity::bearer()
  let api_key = @HttpApi.HttpApiSecurity::api_key(key="x-api-key")
  let opt_bearer = @HttpApi.HttpApiMiddleware::security(
    "optBearer",
    [bearer],
    fn(_cred, _req) { Success(@Layer.Context::empty()) },
    optional=true,
  )
  let req_key = @HttpApi.HttpApiMiddleware::security(
    "reqKey",
    [api_key],
    fn(_cred, _req) { Success(@Layer.Context::empty()) },
    optional=false,
  )
  let ep_opt = @HttpApi.HttpApiEndpoint::get("optOnly", "/opt")
    .add_success(@Schema.Schema::string())
    .middleware(opt_bearer)
  let ep_stacked = @HttpApi.HttpApiEndpoint::get("stacked", "/stacked")
    .add_success(@Schema.Schema::string())
    .middleware(req_key)
    .middleware(opt_bearer)

  let api = @HttpApi.HttpApi::make("OptSecApi").add(
    @HttpApi.HttpApiGroup::make("sec").add(ep_opt).add(ep_stacked),
  )
  let spec = @HttpApi.OpenApi::from_api_json(api)
  match spec {
    Object(root) =>
      match root.get("paths") {
        Some(Object(paths)) => {
          // Single optional middleware -> [{"bearer": []}, {}]
          match paths.get("/opt") {
            Some(Object(item)) =>
              match item.get("get") {
                Some(Object(op)) =>
                  assert_eq(
                    op.get("security"),
                    Some(
                      @json.Json::array([
                        @json.Json::object(
                          Map([("bearer", @json.Json::array([]))]),
                        ),
                        @json.Json::object(Map([])),
                      ]),
                    ),
                  )
                _ => fail("expected get op")
              }
            _ => fail("expected /opt")
          }
          // Stacked required + optional -> [{"x-api-key": [], "bearer": []}, {"x-api-key": []}]
          match paths.get("/stacked") {
            Some(Object(item)) =>
              match item.get("get") {
                Some(Object(op)) =>
                  assert_eq(
                    op.get("security"),
                    Some(
                      @json.Json::array([
                        @json.Json::object(
                          Map([
                            ("x-api-key", @json.Json::array([])),
                            ("bearer", @json.Json::array([])),
                          ]),
                        ),
                        @json.Json::object(
                          Map([("x-api-key", @json.Json::array([]))]),
                        ),
                      ]),
                    ),
                  )
                _ => fail("expected get op")
              }
            _ => fail("expected /stacked")
          }
        }
        _ => fail("expected paths")
      }
    _ => fail("expected object")
  }
}

///|
// 28. OpenAPI disambiguates colliding securitySchemes names across distinct middlewares
test "parity: OpenApi disambiguates colliding securitySchemes names and deduplicates identical schemes" {
  let header_auth_a = @HttpApi.HttpApiMiddleware::security(
    "HeaderAuthA",
    [@HttpApi.HttpApiSecurity::api_key(key="x-api-key", name="auth")],
    fn(_c, _r) { Success(@Layer.Context::empty()) },
  )
  let header_auth_b = @HttpApi.HttpApiMiddleware::security(
    "HeaderAuthB",
    [@HttpApi.HttpApiSecurity::api_key(key="x-api-key", name="auth")],
    fn(_c, _r) { Success(@Layer.Context::empty()) },
  )
  let query_auth = @HttpApi.HttpApiMiddleware::security(
    "QueryAuth",
    [
      @HttpApi.HttpApiSecurity::api_key(
        key="api_key",
        location=Query,
        name="auth",
      ),
    ],
    fn(_c, _r) { Success(@Layer.Context::empty()) },
  )

  let ep1 = @HttpApi.HttpApiEndpoint::get("first", "/first")
    .add_success(@Schema.Schema::string())
    .middleware(header_auth_a)
  let ep2 = @HttpApi.HttpApiEndpoint::get("second", "/second")
    .add_success(@Schema.Schema::string())
    .middleware(header_auth_b)
  let ep3 = @HttpApi.HttpApiEndpoint::get("third", "/third")
    .add_success(@Schema.Schema::string())
    .middleware(query_auth)

  let api = @HttpApi.HttpApi::make("SecCollisionApi").add(
    @HttpApi.HttpApiGroup::make("test").add(ep1).add(ep2).add(ep3),
  )
  let spec = @HttpApi.OpenApi::from_api_json(api)
  match spec {
    Object(root) => {
      // components.securitySchemes must contain both "auth" (header) and "QueryAuth_auth" (query),
      // while HeaderAuthA and HeaderAuthB share "auth" without duplication
      match root.get("components") {
        Some(Object(comp)) =>
          match comp.get("securitySchemes") {
            Some(Object(schemes)) => {
              assert_eq(schemes.length(), 2)
              assert_true(schemes.contains("auth"))
              assert_true(schemes.contains("QueryAuth_auth"))
              assert_eq(
                schemes.get("auth"),
                Some(
                  @json.Json::object(
                    Map([
                      ("type", @json.Json::string("apiKey")),
                      ("name", @json.Json::string("x-api-key")),
                      ("in", @json.Json::string("header")),
                    ]),
                  ),
                ),
              )
              assert_eq(
                schemes.get("QueryAuth_auth"),
                Some(
                  @json.Json::object(
                    Map([
                      ("type", @json.Json::string("apiKey")),
                      ("name", @json.Json::string("api_key")),
                      ("in", @json.Json::string("query")),
                    ]),
                  ),
                ),
              )
            }
            _ => fail("missing securitySchemes")
          }
        _ => fail("missing components")
      }
      // /first and /second reference "auth"; /third references "QueryAuth_auth"
      match root.get("paths") {
        Some(Object(paths)) => {
          match paths.get("/first") {
            Some(Object(item)) =>
              match item.get("get") {
                Some(Object(op)) =>
                  assert_eq(
                    op.get("security"),
                    Some(
                      @json.Json::array([
                        @json.Json::object(
                          Map([("auth", @json.Json::array([]))]),
                        ),
                      ]),
                    ),
                  )
                _ => fail("missing get")
              }
            _ => fail("missing /first")
          }
          match paths.get("/second") {
            Some(Object(item)) =>
              match item.get("get") {
                Some(Object(op)) =>
                  assert_eq(
                    op.get("security"),
                    Some(
                      @json.Json::array([
                        @json.Json::object(
                          Map([("auth", @json.Json::array([]))]),
                        ),
                      ]),
                    ),
                  )
                _ => fail("missing get")
              }
            _ => fail("missing /second")
          }
          match paths.get("/third") {
            Some(Object(item)) =>
              match item.get("get") {
                Some(Object(op)) =>
                  assert_eq(
                    op.get("security"),
                    Some(
                      @json.Json::array([
                        @json.Json::object(
                          Map([("QueryAuth_auth", @json.Json::array([]))]),
                        ),
                      ]),
                    ),
                  )
                _ => fail("missing get")
              }
            _ => fail("missing /third")
          }
        }
        _ => fail("missing paths")
      }
    }
    _ => fail("expected object")
  }
}
