///|
fn[A, E] w4_http_expect_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
fn[A, E] w4_http_expect_err(out : @Concurrent.Outcome[A, E]) -> E raise {
  match out {
    Failure(e) | FailureWithCleanup(e, _) => e
    _ => fail("expected Failure outcome")
  }
}

///|
#derive(Eq, @debug.Debug)
struct W4UserNotFound {
  user_id : Int32
}

///|
#derive(Eq, @debug.Debug)
struct W4VersionedDoc {
  title : String
  etag : String
  version : Int32
}

///|
#derive(Eq, @debug.Debug)
struct W4DocHeaders {
  etag : String
  version : Int32
}

///|
fn w4_doc_headers_schema() -> @Schema.Schema[W4DocHeaders] {
  @Schema.Schema::struct2(
    @Schema.Field::required("x-etag", @Schema.Schema::string()),
    @Schema.Field::required("x-version", @Schema.Schema::int_from_string()),
    build=(etag, version) => { etag, version, },
    deconstruct=h => (h.etag, h.version),
  )
}

///|
// 1. HttpApiSchema::rebuild_upgrade + is_upgrade + upgrade_protocol
test "wave4: HttpApiSchema::rebuild_upgrade and is_upgrade describe 101 Switching Protocols schemas" {
  let tcp_upgrade = @HttpApi.HttpApiSchema::rebuild_upgrade("tcp")
  assert_true(tcp_upgrade.is_upgrade())
  assert_eq(tcp_upgrade.upgrade_protocol(), Some("tcp"))
  assert_eq(tcp_upgrade.get_status_success(), 101)
  assert_true(tcp_upgrade.is_no_content())
  assert_false(tcp_upgrade.is_with_headers())
  assert_true(tcp_upgrade.get_encode_to_with_headers_parts() is None)

  // Non-upgrade schemas report is_upgrade() == false
  assert_false(
    @HttpApi.HttpApiSchema::as_json(@Schema.Schema::string()).is_upgrade(),
  )
  assert_false(@HttpApi.HttpApiSchema::as_empty().is_upgrade())
  assert_false(@HttpApi.HttpApiSchema::as_text().is_upgrade())
  assert_eq(
    @HttpApi.HttpApiSchema::as_json(@Schema.Schema::string()).upgrade_protocol(),
    None,
  )

  // Upgrade with custom 101 response headers schema validates response headers
  let hdr_schema = @Schema.Schema::record(@Schema.Schema::string())
  let docker_upgrade = @HttpApi.HttpApiSchema::rebuild_upgrade(
    "tcp",
    headers=hdr_schema,
  )
  assert_true(docker_upgrade.is_upgrade())
  assert_true(docker_upgrade.is_with_headers())
  assert_true(docker_upgrade.headers_schema() is Some(_))
  let decoded = docker_upgrade.decode_response_parts(
    b"",
    @Http.Headers::from_input([
      ("content-type", "application/vnd.docker.raw-stream"),
    ]),
  )
  assert_eq(decoded, Ok(()))
}

///|
// 2. HttpApiSchema::is_with_headers_value runtime JSON predicate
test "wave4: HttpApiSchema::is_with_headers_value discriminates encoded WithHeaders pairs" {
  let wh_schema = @HttpApi.HttpApiSchema::as_json(@Schema.Schema::string()).with_typed_headers(
    w4_doc_headers_schema(),
  )
  let wh_val = @HttpApi.HttpApiSchema::with_headers_value("hello", {
    etag: "v1",
    version: 3,
  })
  let encoded = match wh_schema.schema().encode_result(wh_val) {
    Ok(j) => j
    Err(issue) => fail("encode failed: \{issue.format_flat()}")
  }
  assert_true(@HttpApi.HttpApiSchema::is_with_headers_value(encoded))

  // Negative cases
  assert_false(
    @HttpApi.HttpApiSchema::is_with_headers_value(@json.Json::string("hello")),
  )
  assert_false(
    @HttpApi.HttpApiSchema::is_with_headers_value(
      @json.Json::object(Map([("body", @json.Json::string("only-body"))])),
    ),
  )
  assert_false(
    @HttpApi.HttpApiSchema::is_with_headers_value(
      @json.Json::object(
        Map([
          ("body", @json.Json::string("ok")),
          ("headers", @json.Json::string("not-an-object")),
        ]),
      ),
    ),
  )
  assert_false(
    @HttpApi.HttpApiSchema::is_with_headers_value(
      @json.Json::object(Map([("headers", @json.Json::object(Map([])))])),
    ),
  )
}

///|
// 3. HttpApiSchema::rebuild_with_headers preserves outer status & description while swapping inner codecs
test "wave4: HttpApiSchema::rebuild_with_headers replaces body and headers while preserving outer overrides" {
  let original = @HttpApi.HttpApiSchema::as_json(@Schema.Schema::int())
    .with_typed_headers(
      @Schema.Schema::struct1(
        @Schema.Field::required("x-old", @Schema.Schema::string()),
        build=v => v,
        deconstruct=v => v,
      ),
    )
    .status(201)
    .annotate(description="Created document with headers")

  let rebuilt = original.rebuild_with_headers(
    @HttpApi.HttpApiSchema::as_text(),
    w4_doc_headers_schema(),
  )
  assert_eq(rebuilt.get_status_success(), 201)
  assert_eq(rebuilt.description(), Some("Created document with headers"))
  assert_true(rebuilt.is_with_headers())
  assert_true(rebuilt.get_encode_to_with_headers_parts() is None)

  let val = @HttpApi.HttpApiSchema::with_headers_value("body-text", {
    etag: "abc",
    version: 9,
  })
  let body = match rebuilt.encode_body(val) {
    Ok(b) => b
    Err(issue) => fail(issue.format_flat())
  }
  assert_eq(body.content_type(), Some("text/plain; charset=utf-8"))
  let hdrs = match rebuilt.encode_response_headers(val) {
    Ok(h) => h
    Err(issue) => fail(issue.format_flat())
  }
  assert_eq(hdrs.get("x-etag"), Some("abc"))
  assert_eq(hdrs.get("x-version"), Some("9"))

  let round_tripped = rebuilt.decode_response_parts(
    @utf8.encode("body-text"),
    hdrs,
  )
  assert_eq(round_tripped, Ok(val))
}

///|
// 4. HttpApiSchema::encode_to_with_headers + get_encode_to_with_headers_parts (empty-body domain error)
test "wave4: HttpApiSchema::encode_to_with_headers folds empty body and response headers into opaque domain error" {
  let user_id_headers = @Schema.Schema::struct1(
    @Schema.Field::required("x-user-id", @Schema.Schema::int_from_string()),
    build=id => id,
    deconstruct=id => id,
  )
  let not_found_schema : @HttpApi.HttpApiSchema[W4UserNotFound] = @HttpApi.HttpApiSchema::encode_to_with_headers(
    body=@HttpApi.HttpApiSchema::as_empty(status=404),
    headers=user_id_headers,
    decode=wh => { user_id: wh.headers, },
    encode=err => @HttpApi.HttpApiSchema::with_headers_value((), err.user_id),
    identifier="W4UserNotFound",
  )

  assert_eq(not_found_schema.get_status_error(), 404)
  assert_true(not_found_schema.is_no_content())
  assert_true(not_found_schema.is_with_headers())

  // get_encode_to_with_headers_parts exposes declared body + headers parts
  let parts = match not_found_schema.get_encode_to_with_headers_parts() {
    Some(p) => p
    None => fail("expected EncodeToWithHeadersParts")
  }
  assert_eq(parts.status_code, Some(404))
  assert_true(parts.is_no_content)
  assert_eq(parts.body_encoding, @HttpApi.BodyEncoding::Empty)
  assert_true(parts.headers.schema.stringify().contains("x-user-id"))

  // Underlying Schema encodes to { body, headers } recognized by is_with_headers_value
  let encoded_json = match
    not_found_schema.schema().encode_result({ user_id: 123, }) {
    Ok(j) => j
    Err(issue) => fail(issue.format_flat())
  }
  assert_true(@HttpApi.HttpApiSchema::is_with_headers_value(encoded_json))
  assert_eq(
    not_found_schema.schema().decode_result(encoded_json),
    Ok({ user_id: 123, }),
  )

  // Wire response headers + body round-trip
  let hdrs = match not_found_schema.encode_response_headers({ user_id: 456, }) {
    Ok(h) => h
    Err(issue) => fail(issue.format_flat())
  }
  assert_eq(hdrs.get("x-user-id"), Some("456"))
  assert_eq(
    not_found_schema.decode_response_parts(b"", hdrs),
    Ok({ user_id: 456, }),
  )
}

///|
// 5. HttpApiSchema::encode_to_with_headers end-to-end through HttpApiBuilder + HttpApiClient (success + error)
async test "wave4: HttpApiSchema::encode_to_with_headers works end-to-end for success and error responses" {
  let doc_schema : @HttpApi.HttpApiSchema[W4VersionedDoc] = @HttpApi.HttpApiSchema::encode_to_with_headers(
    body=@HttpApi.HttpApiSchema::as_json(
      @Schema.Schema::struct1(
        @Schema.Field::required("title", @Schema.Schema::string()),
        build=t => t,
        deconstruct=t => t,
      ),
      status=200,
    ),
    headers=w4_doc_headers_schema(),
    decode=wh => {
      title: wh.body,
      etag: wh.headers.etag,
      version: wh.headers.version,
    },
    encode=doc => {
      @HttpApi.HttpApiSchema::with_headers_value(doc.title, {
        etag: doc.etag,
        version: doc.version,
      })
    },
    identifier="W4VersionedDoc",
  )
  let not_found_schema : @HttpApi.HttpApiSchema[W4UserNotFound] = @HttpApi.HttpApiSchema::encode_to_with_headers(
    body=@HttpApi.HttpApiSchema::as_empty(status=404),
    headers=@Schema.Schema::struct1(
      @Schema.Field::required("x-user-id", @Schema.Schema::int_from_string()),
      build=id => id,
      deconstruct=id => id,
    ),
    decode=wh => { user_id: wh.headers, },
    encode=err => @HttpApi.HttpApiSchema::with_headers_value((), err.user_id),
    identifier="W4UserNotFound",
  )

  let ep = @HttpApi.HttpApiEndpoint::get("getDoc", "/docs/:id")
    .set_path(
      @Schema.Schema::struct1(
        @Schema.Field::required("id", @Schema.Schema::int_from_string()),
        build=id => id,
        deconstruct=id => id,
      ),
    )
    .add_success_schema(doc_schema)
    .add_error_schema(not_found_schema)
  let api = @HttpApi.HttpApi::make("W4DocsApi").add(
    @HttpApi.HttpApiGroup::make("docs").add(ep),
  )
  let builder = @HttpApi.HttpApiBuilder::make(api).handle(ep, fn(req) {
    if req.path == 0 {
      Failure({ user_id: 0, })
    } else {
      Success({
        title: "Doc #\{req.path}",
        etag: "etag-\{req.path}",
        version: req.path * 10,
      })
    }
  })

  // Raw HTTP check verifies wire headers + JSON body
  let raw_client = builder.to_router().to_client()
  let raw_ok = w4_http_expect_ok(raw_client.get("http://localhost:3000/docs/7"))
  assert_eq(raw_ok.status, 200)
  assert_eq(raw_ok.headers.get("x-etag"), Some("etag-7"))
  assert_eq(raw_ok.headers.get("x-version"), Some("70"))
  assert_eq(w4_http_expect_ok(raw_ok.text()), "{\"title\":\"Doc #7\"}")

  // Typed client decodes both success and error cleanly into opaque domain types
  let client = @HttpApi.HttpApiTest::make(builder)
  let ok_doc = w4_http_expect_ok(client.call_with_path(ep, 7))
  assert_eq(ok_doc, { title: "Doc #7", etag: "etag-7", version: 70, })

  let api_err = w4_http_expect_err(client.call_with_path(ep, 0))
  assert_eq(
    api_err,
    @HttpApi.HttpApiClientError::ApiError(status=404, error={ user_id: 0, }),
  )
}

///|
// 6. get_encode_to_with_headers_parts returns None for plain/WithHeaders and survives annotate/status
test "wave4: HttpApiSchema::get_encode_to_with_headers_parts returns None for non-encodeToWithHeaders and survives annotate/status" {
  let plain = @HttpApi.HttpApiSchema::as_json(@Schema.Schema::string())
  assert_true(plain.get_encode_to_with_headers_parts() is None)
  assert_true(
    plain
    .with_headers(@Schema.Schema::record(@Schema.Schema::string()))
    .get_encode_to_with_headers_parts()
    is None,
  )
  assert_true(
    plain
    .with_typed_headers(w4_doc_headers_schema())
    .get_encode_to_with_headers_parts()
    is None,
  )

  let encoded_schema = @HttpApi.HttpApiSchema::encode_to_with_headers(
      body=@HttpApi.HttpApiSchema::as_json(@Schema.Schema::string()),
      headers=w4_doc_headers_schema(),
      decode=wh => {
        title: wh.body,
        etag: wh.headers.etag,
        version: wh.headers.version,
      },
      encode=doc => {
        @HttpApi.HttpApiSchema::with_headers_value(doc.title, {
          etag: doc.etag,
          version: doc.version,
        })
      },
    )
    .annotate(description="Annotated encoded doc")
    .status(202)
  assert_eq(encoded_schema.get_status_success(), 202)
  assert_eq(encoded_schema.description(), Some("Annotated encoded doc"))
  assert_true(encoded_schema.get_encode_to_with_headers_parts() is Some(_))
}

///|
// 7. OpenAPI 3.1 emission includes declared response headers from encode_to_with_headers
test "wave4: OpenApi emits response headers for encode_to_with_headers endpoints" {
  let ep = @HttpApi.HttpApiEndpoint::get("statusCheck", "/status").add_success_schema(
    @HttpApi.HttpApiSchema::encode_to_with_headers(
      body=@HttpApi.HttpApiSchema::as_json(@Schema.Schema::string(), status=200),
      headers=w4_doc_headers_schema(),
      decode=wh => {
        title: wh.body,
        etag: wh.headers.etag,
        version: wh.headers.version,
      },
      encode=doc => {
        @HttpApi.HttpApiSchema::with_headers_value(doc.title, {
          etag: doc.etag,
          version: doc.version,
        })
      },
    ),
  )
  let api = @HttpApi.HttpApi::make("W4OpenApi").add(
    @HttpApi.HttpApiGroup::make("ops").add(ep),
  )
  let spec_str = @HttpApi.OpenApi::from_api_json(api).stringify()
  assert_true(spec_str.contains("\"x-etag\""))
  assert_true(spec_str.contains("\"x-version\""))
}
