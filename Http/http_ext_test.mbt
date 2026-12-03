///|
test "Http/Mime lookups for extensions, paths, and media types" {
  assert_eq(@Http.Mime::get_type("index.html"), Some("text/html"))
  assert_eq(@Http.Mime::get_type("/assets/app.MJS"), Some("text/javascript"))
  assert_eq(@Http.Mime::get_type("json"), Some("application/json"))
  assert_eq(@Http.Mime::get_type("/path/without/extension"), None)
  assert_eq(@Http.Mime::get_type(".hidden"), None)
  assert_eq(
    @Http.Mime::get_extension("application/json; charset=utf-8"),
    Some("json"),
  )
  assert_eq(@Http.Mime::get_extension("image/jpeg"), Some("jpg"))
  let jpg_exts = @Http.Mime::get_all_extensions("image/jpeg")
  assert_true(jpg_exts is Some(_))
  assert_true(jpg_exts.unwrap().contains("jpeg"))
  assert_eq(@Http.Mime::get_extension("application/x-does-not-exist"), None)
}

///|
async test "Http/Etag formatting, derivation, and layers" {
  assert_eq(@Http.Etag::Strong("abc").to_string(), "\"abc\"")
  assert_eq(@Http.Etag::Weak("abc").to_string(), "W/\"abc\"")
  let info : @Platform.FileInfo = {
    file_type: File,
    size: 255L,
    mtime: Some(4096L),
    atime: None,
    birthtime: None,
    mode: None,
    uid: None,
    gid: None,
  }
  assert_eq(@Http.Etag::from_file_info(info).to_string(), "\"ff-1000\"")
  assert_eq(
    @Http.Etag::from_file_info(info, weak=true).to_string(),
    "W/\"ff-1000\"",
  )
  let b1 = @Http.Etag::from_bytes(b"hello world"[:])
  let b2 = @Http.Etag::from_bytes(b"hello world"[:])
  let b3 = @Http.Etag::from_bytes(b"hello world!"[:])
  assert_eq(b1, b2)
  assert_true(b1 != b3)
  let (strong_out, _) = @Layer.with_layer(
    (@Http.Etag::layer() : @Layer.Layer[String]),
    fn(ctx) {
      let gen = ctx.get(@Http.EtagGenerator::tag()).unwrap()
      Success(gen.from_file_info(info))
    },
  )
  assert_eq(expect_ok(strong_out), @Http.Etag::Strong("ff-1000"))
  let (weak_out, _) = @Layer.with_layer(
    (@Http.Etag::layer_weak() : @Layer.Layer[String]),
    fn(ctx) {
      let gen = ctx.get(@Http.EtagGenerator::tag()).unwrap()
      Success(gen.from_file_info(info))
    },
  )
  assert_eq(expect_ok(weak_out), @Http.Etag::Weak("ff-1000"))
}

///|
test "Http/ProblemDetails RFC 9457 lenient codec and response" {
  assert_eq(@Http.ProblemDetails::content_type(), "application/problem+json")
  assert_eq(@Http.ProblemDetails::blank_type(), "about:blank")
  let opt_int = @Http.ProblemDetails::optional_member(@Schema.Schema::int())
  assert_eq(opt_int.decode_option(Json::number(42.0)), Some(Some(42)))
  assert_eq(opt_int.decode_option(Json::string("wrong")), Some(None))
  assert_eq(opt_int.decode_option(Json::null()), Some(None))
  let fixed = @Http.ProblemDetails::fixed_member("https://errors.test/rate")
  assert_eq(
    fixed.decode_option(Json::number(123.0)),
    Some("https://errors.test/rate"),
  )
  let raw = @json.parse(
    "{\"status\":404,\"title\":123,\"detail\":\"No such user\",\"traceId\":\"abc-123\"}",
  )
  let decoded = @Http.ProblemDetails::schema().decode(raw)
  assert_eq(decoded.problem_type, "about:blank")
  assert_eq(decoded.status, Some(404))
  // Wrong-type title (number instead of string) is dropped per RFC 9457 §3.1.
  assert_eq(decoded.title, None)
  assert_eq(decoded.detail, Some("No such user"))
  assert_eq(decoded.extensions.get("traceId"), Some(Json::string("abc-123")))
  let resp = decoded.to_response()
  assert_eq(resp.status, 404)
  assert_eq(
    resp.wire_headers().get("content-type"),
    Some("application/problem+json"),
  )
  let default_status_resp = @Http.ProblemDetails::make(detail="boom").to_response()
  assert_eq(default_status_resp.status, 500)
}

///|
async test "Http/HttpServerRespondable converts respondable values and errors" {
  let pd = @Http.ProblemDetails::make(status=422, title="Invalid")
  let resp = @Http.HttpServerRespondable::to_response(pd)
  assert_eq(resp.status, 422)
  let fallback = @Http.HttpServerResponse::text("fallback", status=500)
  let resp2 = @Http.HttpServerRespondable::to_response_or_else(
    @Http.HttpServerError::RouteNotFound(method_=Get, url="/missing"),
    fallback,
  )
  assert_eq(resp2.status, 404)
  let resp3 = @Http.HttpServerRespondable::to_response_or_else_defect(
    @Http.MultipartError::MultipartError(reason=FileTooLarge, message="too big"),
    fallback,
  )
  assert_eq(resp3.status, 413)
  let schema_err_resp = @Http.HttpServerRespondable::error_to_response(
    @Schema.SchemaError::SchemaError(@Schema.Issue::MissingKey),
    fallback,
  )
  assert_eq(schema_err_resp.status, 400)
}

///|
async test "Http/HttpIncomingMessage, HttpServerRequest, and HttpClientResponse Schema decoders" {
  let user_schema = @Schema.Schema::struct2(
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("age", @Schema.Schema::int()),
    build=(name, age) => (name, age),
    deconstruct=u => u,
  )
  let hdr_schema = @Schema.Schema::struct1(
    @Schema.Field::required("x-api-key", @Schema.Schema::string()),
    build=k => k,
    deconstruct=k => k,
  )
  let params_schema = @Schema.Schema::struct2(
    @Schema.Field::required("q", @Schema.Schema::string()),
    @Schema.Field::required("page", @Schema.Schema::int_from_string()),
    build=(q, page) => (q, page),
    deconstruct=p => p,
  )
  let req = @Http.HttpServerRequest::make(
    Post,
    "/search?q=moonbit&page=3",
    headers=@Http.Headers::from_input([
      ("x-api-key", "secret-123"),
      ("authorization", "Bearer top-secret"),
      ("cookie", "session=abc123"),
    ]),
    body=@Http.HttpBody::json(@json.parse("{\"name\":\"Ada\",\"age\":37}")),
    remote_address="10.0.0.1",
  )
  let user = expect_ok(
    @Http.HttpIncomingMessage::schema_body_json(req, user_schema),
  )
  assert_eq(user, ("Ada", 37))
  let req_user = expect_ok(req.schema_body_json(user_schema))
  assert_eq(req_user, ("Ada", 37))
  assert_eq(
    @Http.HttpIncomingMessage::schema_headers(req, hdr_schema),
    Ok("secret-123"),
  )
  assert_eq(req.schema_headers(hdr_schema), "secret-123")
  assert_eq(req.schema_search_params(params_schema), ("moonbit", 3))
  let cookie_schema = @Schema.Schema::struct1(
    @Schema.Field::required("session", @Schema.Schema::string()),
    build=s => s,
    deconstruct=s => s,
  )
  assert_eq(req.schema_cookies(cookie_schema), "abc123")
  let inspected = @Http.HttpIncomingMessage::inspect(req, extra=[
    ("kind", Json::string("server-request")),
  ])
  assert_true(inspected.stringify().contains("<redacted>"))
  assert_false(inspected.stringify().contains("top-secret"))

  // Form-encoded body + HttpClientResponse schema decoders + match_status
  let form_req = @Http.HttpClientRequest::post(
    "https://api.test/submit",
    body=@Http.HttpBody::url_params(
      @Http.UrlParams::make([("q", "hello"), ("page", "2")]),
    ),
  )
  let form_server_req = @Http.HttpServerRequest::from_client_request(form_req)
  assert_eq(
    expect_ok(form_server_req.schema_body_url_params(params_schema)),
    ("hello", 2),
  )
  let client_resp = @Http.HttpClientResponse::make(
    form_req,
    201,
    headers=@Http.Headers::from_input([("x-api-key", "resp-key")]),
    body=@Http.HttpBody::json(@json.parse("{\"name\":\"Bob\",\"age\":40}")),
  )
  assert_eq(expect_ok(client_resp.schema_body_json(user_schema)), ("Bob", 40))
  assert_eq(client_resp.schema_headers(hdr_schema), "resp-key")
  let matched = client_resp.match_status(
    cases=[(201, _ => "created")],
    on_2xx=_ => "ok",
    or_else=_ => "other",
  )
  assert_eq(matched, "created")
  let matched_class = @Http.HttpClientResponse::make(form_req, 404).match_status(
    on_4xx=_ => "client-err",
    or_else=_ => "other",
  )
  assert_eq(matched_class, "client-err")
  let form_resp = @Http.HttpClientResponse::make(
    form_req,
    200,
    body=@Http.HttpBody::url_params(
      @Http.UrlParams::make([("q", "world"), ("page", "9")]),
    ),
  )
  assert_eq(
    expect_ok(form_resp.schema_body_url_params(params_schema)),
    ("world", 9),
  )
}

///|
async test "Http/HttpStaticServer serves files, 304 ETag, ranges, SPA, and rejects path traversal" {
  let fs = @Platform.FileSystem::memory()
  ignore(expect_ok(fs.make_directory("/public", recursive=true)))
  ignore(expect_ok(fs.make_directory("/public/sub", recursive=true)))
  ignore(expect_ok(fs.write_file_string("/public/index.html", "<h1>Home</h1>")))
  ignore(
    expect_ok(fs.write_file_string("/public/app.js", "console.log('ok');")),
  )
  ignore(expect_ok(fs.write_file_string("/secret.txt", "TOP SECRET")))
  let server = @Http.HttpStaticServer::make(
    root="/public",
    fs,
    cache_control="public, max-age=60",
    spa=true,
  )
  let client = server.to_router().to_client()

  // Root serves index.html with MIME type, ETag, and Cache-Control
  let home = expect_ok(client.get("/"))
  assert_eq(home.status, 200)
  assert_eq(home.headers.get("content-type"), Some("text/html"))
  assert_eq(home.headers.get("cache-control"), Some("public, max-age=60"))
  assert_eq(expect_ok(home.text()), "<h1>Home</h1>")
  let etag = home.headers.get("etag").unwrap()

  // Conditional If-None-Match -> 304 Not Modified with empty body
  let not_mod = expect_ok(
    client.get(
      "/",
      headers=@Http.Headers::from_input([("if-none-match", etag)]),
    ),
  )
  assert_eq(not_mod.status, 304)
  assert_eq(not_mod.headers.get("etag"), Some(etag))
  assert_eq(expect_ok(not_mod.bytes()), b"")

  // Conditional If-Match mismatch -> 412 Precondition Failed
  let precond = expect_ok(
    client.get(
      "/app.js",
      headers=@Http.Headers::from_input([("if-match", "\"wrong\"")]),
    ),
  )
  assert_eq(precond.status, 412)

  // Byte range request -> 206 Partial Content
  let partial = expect_ok(
    client.get(
      "/app.js",
      headers=@Http.Headers::from_input([("range", "bytes=0-6")]),
    ),
  )
  assert_eq(partial.status, 206)
  assert_eq(partial.headers.get("content-range"), Some("bytes 0-6/18"))
  assert_eq(expect_ok(partial.text()), "console")

  // Unsatisfiable range -> 416
  let bad_range = expect_ok(
    client.get(
      "/app.js",
      headers=@Http.Headers::from_input([("range", "bytes=999-1000")]),
    ),
  )
  assert_eq(bad_range.status, 416)

  // Strict path-traversal rejection -> 404 (never serves /secret.txt!)
  for
    evil in [
      "/../secret.txt", "/%2e%2e/secret.txt", "/sub/../../secret.txt", "/%2e%2e%2fsecret.txt",
      "/app.js%00.txt",
    ] {
    let r = expect_ok(client.get(evil))
    assert_eq(r.status, 404)
  }

  // SPA fallback for HTML routes without extension
  let spa_resp = expect_ok(
    client.get(
      "/dashboard/settings",
      headers=@Http.Headers::from_input([("accept", "text/html")]),
    ),
  )
  assert_eq(spa_resp.status, 200)
  assert_eq(expect_ok(spa_resp.text()), "<h1>Home</h1>")

  // Missing asset with extension returns 404 even with SPA enabled
  let missing_js = expect_ok(
    client.get(
      "/missing.js",
      headers=@Http.Headers::from_input([("accept", "text/html")]),
    ),
  )
  assert_eq(missing_js.status, 404)

  // Prefix mount and HttpServer::layer_services
  let prefixed = server.to_router(prefix="/static").to_client()
  let js_resp = expect_ok(prefixed.get("/static/app.js"))
  assert_eq(js_resp.status, 200)
  assert_eq(js_resp.headers.get("content-type"), Some("text/javascript"))
  let (svc_out, _) = @Layer.with_layer(
    (@Http.HttpServer::layer_services(fs~) : @Layer.Layer[String]),
    ctx => {
      let platform = ctx.get(@Http.HttpPlatform::tag()).unwrap()
      match platform.file_response("/public/app.js") {
        Success(r) => Success(r.status)
        _ => Failure("file_response failed")
      }
    },
  )
  assert_eq(expect_ok(svc_out), 200)
}

///|
async test "Http/MultipartParser 1-byte streaming and Multipart persistence + Schema" {
  let form = @Http.FormData::empty()
    .append_field("title", "Quarterly Report")
    .append_field("meta", "{\"version\":2}")
    .append_file(
      "attachment",
      "report.txt",
      b"hello multipart file!",
      content_type="text/plain",
    )
  let (ct, encoded) = form.encode(boundary="testBoundary99")
  let headers = @Http.Headers::from_input([("content-type", ct)])

  // Low-level MultipartParser fed 1 byte at a time
  let fields : Array[(String, String)] = []
  let files : Array[(String, String, Bytes)] = []
  let done_flag : Ref[Bool] = { val: false, }
  let err_flag : Ref[@Http.MultipartParseError?] = { val: None, }
  let parser = @Http.MultipartParser::make(
    headers~,
    on_field=(info, bytes) => {
      fields.push(
        (info.name, @Http.MultipartParser::decode_field(info, bytes[:])),
      )
    },
    on_file=info => {
      let chunks : Array[Byte] = []
      chunk => {
        match chunk {
          Some(b) =>
            for x in b {
              chunks.push(x)
            }
          None =>
            files.push(
              (
                info.name,
                info.filename.unwrap_or(""),
                Bytes::from_array(chunks[:]),
              ),
            )
        }
      }
    },
    on_error=e => err_flag.val = Some(e),
    on_done=() => done_flag.val = true,
  )
  for i = 0; i < encoded.length(); i = i + 1 {
    parser.write(encoded[i:i + 1])
  }
  parser.end()
  assert_eq(err_flag.val, None)
  assert_true(done_flag.val)
  assert_eq(fields, [("title", "Quarterly Report"), ("meta", "{\"version\":2}")])
  assert_eq(files, [("attachment", "report.txt", b"hello multipart file!")])

  // High-level Multipart::to_persisted over in-memory FileSystem + AsyncScope
  let fs = @Platform.FileSystem::memory()
  let scope = @Async.AsyncScope::new()
  let req = @Http.HttpServerRequest::make(
    Post,
    "/upload",
    body=@Http.HttpBody::form_data(form, boundary="testBoundary99"),
  )
  let persisted = expect_ok(req.multipart_persisted(fs, scope))
  assert_eq(persisted.get_field("title"), Some("Quarterly Report"))
  let persisted_files = persisted.get_files("attachment")
  assert_eq(persisted_files.length(), 1)
  assert_eq(persisted_files[0].name, "report.txt")
  let on_disk = expect_ok(fs.read_file(persisted_files[0].path))
  assert_eq(on_disk, b"hello multipart file!")

  // Schema decoding on persisted multipart + JSON field
  let meta_schema = @Schema.Schema::struct1(
    @Schema.Field::required("version", @Schema.Schema::int()),
    build=v => v,
    deconstruct=v => v,
  )
  assert_eq(@Http.Multipart::schema_json(meta_schema, persisted, "meta"), Ok(2))
  let persisted_schema = @Schema.Schema::struct2(
    @Schema.Field::required("title", @Schema.Schema::string()),
    @Schema.Field::required(
      "attachment",
      @Http.Multipart::persisted_file_schema().array(),
    ),
    build=(title, att) => (title, att.length()),
    deconstruct=_ => ("", []),
  )
  assert_eq(
    @Http.Multipart::schema_persisted(persisted_schema, persisted),
    Ok(("Quarterly Report", 1)),
  )

  // Closing the scope cleans up the persisted temp file!
  let saved_path = persisted_files[0].path
  ignore(scope.close_sequential(Succeeded, 5000))
  assert_eq(expect_ok(fs.exists(saved_path)), false)

  // Limit enforcement: max_parts = 1 fails with TooManyParts
  let limited_req = @Http.HttpServerRequest::make(
    Post,
    "/upload",
    body=@Http.HttpBody::form_data(form, boundary="testBoundary99"),
  )
  let limited_res = limited_req
    .multipart(limits=@Http.MultipartLimits::new(max_parts=1))
    .run_collect()
  match limited_res {
    Failure(@Http.MultipartError::MultipartError(reason=TooManyParts, ..)) => ()
    _ => fail("expected TooManyParts")
  }
}

///|
async test "Http/HttpMiddleware compression & decompression and HttpClientRequest::compress_body" {
  let payload = StringBuilder()
  for _i = 0; _i < 120; _i = _i + 1 {
    payload.write_string("compressible-http-payload-")
  }
  let big_text = payload.to_string()
  let router = @Http.HttpRouter::empty()
    .post("/echo", async fn(req) {
      match req.text() {
        Success(t) => Success(@Http.HttpServerResponse::text(t))
        Failure(e) => Failure(e)
        other => other.map(_ => @Http.HttpServerResponse::empty())
      }
    })
    .use_(@Http.HttpMiddleware::decompression())
    .use_(@Http.HttpMiddleware::compression(min_size=64))
  let client = router.to_client()

  // Client compresses body with gzip, server decompresses, then compresses response with gzip
  let raw_req = @Http.HttpClientRequest::post(
    "/echo",
    headers=@Http.Headers::from_input([("accept-encoding", "gzip, deflate")]),
    body=@Http.HttpBody::text(big_text),
  )
  let gz_req = expect_ok(raw_req.compress_body(algorithm=Gzip))
  assert_eq(gz_req.headers.get("content-encoding"), Some("gzip"))
  let resp = expect_ok(client.execute(gz_req))
  assert_eq(resp.status, 200)
  assert_eq(resp.headers.get("content-encoding"), Some("gzip"))
  assert_eq(resp.headers.get("vary"), Some("Accept-Encoding"))
  let resp_bytes = expect_ok(resp.bytes())
  assert_true(resp_bytes.length() < big_text.length())
  let inflated = @gzip.decompress(resp_bytes[:])
  assert_eq(@utf8.decode(inflated[:]), big_text)

  // Deflate negotiation when gzip is rejected with q=0
  let def_req = expect_ok(
    @Http.HttpClientRequest::post(
      "/echo",
      headers=@Http.Headers::from_input([
        ("accept-encoding", "gzip;q=0, deflate;q=0.9"),
      ]),
      body=@Http.HttpBody::text(big_text),
    ).compress_body(algorithm=Deflate),
  )
  let def_resp = expect_ok(client.execute(def_req))
  assert_eq(def_resp.headers.get("content-encoding"), Some("deflate"))
  let def_bytes = expect_ok(def_resp.bytes())
  assert_eq(@utf8.decode(@zlib.decompress(def_bytes[:])[:]), big_text)

  // Unsupported Content-Encoding -> 415
  let bad_ce = expect_ok(
    client.post(
      "/echo",
      headers=@Http.Headers::from_input([("content-encoding", "lz4")]),
      body=@Http.HttpBody::text("data"),
    ),
  )
  assert_eq(bad_ce.status, 415)
  assert_eq(bad_ce.headers.get("accept-encoding"), Some("gzip, deflate"))

  // Tiny body below min_size is not compressed, but Vary: Accept-Encoding is still set
  let tiny = expect_ok(
    client.post(
      "/echo",
      headers=@Http.Headers::from_input([("accept-encoding", "gzip")]),
      body=@Http.HttpBody::text("tiny"),
    ),
  )
  assert_eq(tiny.headers.get("content-encoding"), None)
  assert_eq(tiny.headers.get("vary"), Some("Accept-Encoding"))
  assert_eq(expect_ok(tiny.text()), "tiny")
}

///|
async test "Http/HttpClient Resilience circuit breaker and rate limiter" {
  let test_clock = @Concurrent.TestClock::new(start_ms=1000L)
  let clock = test_clock.as_clock()
  let calls : Ref[Int32] = { val: 0, }
  let failing_client = @Http.HttpClient::make((req, _scope) => {
    calls.val = calls.val + 1
    if calls.val <= 2 {
      Success(@Http.HttpClientResponse::make(req, 503))
    } else {
      Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          body=@Http.HttpBody::text("ok"),
        ),
      )
    }
  })
  let breaker = @Resilience.CircuitBreaker::make(
    max_failures=2,
    reset_timeout=@Concurrent.Duration::seconds(5L),
    clock~,
  )
  let cb_client = failing_client.with_circuit_breaker(breaker, clock~)
  // First two 503 responses trip the breaker open
  assert_eq(expect_ok(cb_client.get("https://svc.test/a")).status, 503)
  assert_eq(expect_ok(cb_client.get("https://svc.test/a")).status, 503)
  assert_true(breaker.is_open())
  // Third call rejected immediately without invoking backend
  match cb_client.get("https://svc.test/a") {
    Failure(@Http.HttpClientError::TransportError(description~, ..)) =>
      assert_true(description.contains("circuit breaker open"))
    _ => fail("expected circuit breaker open TransportError")
  }
  assert_eq(calls.val, 2)
  // Advance clock past reset_timeout -> half-open probe succeeds and closes breaker
  ignore(test_clock.adjust(6000L))
  let recovered = expect_ok(cb_client.get("https://svc.test/a"))
  assert_eq(recovered.status, 200)
  assert_true(breaker.is_closed())

  // Classifier check: 429 is ignored, 404 is success, 502 is failure
  let dummy_req = @Http.HttpClientRequest::get("https://svc.test/")
  assert_eq(
    @Http.HttpClient::circuit_breaker_classifier(
      Success(@Http.HttpClientResponse::make(dummy_req, 429)),
    ),
    @Resilience.BreakerOutcome::RecordIgnored,
  )
  assert_eq(
    @Http.HttpClient::circuit_breaker_classifier(
      Success(@Http.HttpClientResponse::make(dummy_req, 404)),
    ),
    @Resilience.BreakerOutcome::RecordSuccess,
  )
  assert_eq(
    @Http.HttpClient::circuit_breaker_classifier(
      Success(
        @Http.HttpClientResponse::make(
          dummy_req,
          502,
          headers=@Http.Headers::from_input([("retry-after", "3")]),
        ),
      ),
    ),
    @Resilience.BreakerOutcome::RecordFailure(retry_after_ms=Some(3000L)),
  )

  // Rate limiter in Fail mode rejects calls above burst capacity
  let limiter = @Resilience.RateLimiter::fixed_window(
    limit=2,
    window=@Concurrent.Duration::seconds(10L),
    clock~,
  )
  let rl_client = @Http.HttpClient::make((req, _scope) => {
    Success(@Http.HttpClientResponse::make(req, 200))
  }).with_rate_limiter(limiter, on_exceeded=Fail)
  assert_eq(expect_ok(rl_client.get("https://api.test/1")).status, 200)
  assert_eq(expect_ok(rl_client.get("https://api.test/2")).status, 200)
  match rl_client.get("https://api.test/3") {
    Failure(@Http.HttpClientError::RateLimiterError(error~, ..)) =>
      assert_eq(error.limit, 2)
    _ => fail("expected RateLimiterError")
  }
  // fails_with=HttpClientError reports a TransportError (Effect failsWith)
  let transport_client = @Http.HttpClient::make((req, _scope) => {
    Success(@Http.HttpClientResponse::make(req, 200))
  }).with_rate_limiter(
    @Resilience.RateLimiter::fixed_window(
      limit=1,
      window=@Concurrent.Duration::seconds(10L),
      clock~,
    ),
    on_exceeded=Fail,
    fails_with=HttpClientError,
  )
  assert_eq(expect_ok(transport_client.get("https://api.test/1")).status, 200)
  match transport_client.get("https://api.test/2") {
    Failure(@Http.HttpClientError::TransportError(description~, ..)) =>
      assert_true(description.contains("rate limit exceeded"))
    _ => fail("expected rate limit exceeded TransportError")
  }
}

///|
async test "Http/Template, HttpEffect scope transfer, FindMyWay, Cookies::merge_into_array, and misc Wave 2 gaps" {
  // Template safe HTML rendering & streaming
  let parts : Array[@Http.TemplatePart[String]] = [
    Raw("<div>"),
    Text("<script>alert(1)</script>"),
    Opt(Some(" & friends")),
    Opt(None),
    Async(() => Success("<b>ok</b>")),
    Stream(@Stream.Stream::from_view(["!", "?"])),
    Raw("</div>"),
  ]
  let html = expect_ok(@Http.Template::make(parts[:], escape_html=true))
  assert_eq(
    html, "<div>&lt;script&gt;alert(1)&lt;/script&gt; &amp; friends&lt;b&gt;ok&lt;/b&gt;!?</div>",
  )
  let streamed = expect_ok(
    @Http.Template::stream(parts[:], escape_html=true).mk_string(),
  )
  assert_eq(streamed, html)
  let html_stream_resp = @Http.HttpServerResponse::html_stream(
    @Stream.Stream::from_view(["<p>", "hi", "</p>"]),
  )
  assert_eq(
    html_stream_resp.wire_headers().get("content-type"),
    Some("text/html"),
  )
  assert_eq(
    @utf8.decode(expect_ok(html_stream_resp.body.to_bytes())[:]),
    "<p>hi</p>",
  )

  // HttpEffect: pre-response handlers + scopeTransferToStream
  let closed : Ref[Bool] = { val: false, }
  let req_scope = @Http.RequestScope::new()
  ignore(
    req_scope.scope.add_finalizer("test-resource", _status => {
      closed.val = true
      Ok(())
    }),
  )
  let ctx = @Layer.Context::make(@Http.RequestScope::tag(), req_scope)
  @Http.HttpEffect::append_pre_response_handler_unsafe(ctx, (_req, resp) => {
    Success(resp.set_header("x-pre", "applied"))
  })
  let handled_resp : Ref[@Http.HttpServerResponse?] = { val: None, }
  let stream_app : @Http.HttpApp = _req => {
    let resp = @Http.HttpServerResponse::stream(
      @Stream.Stream::from_view([b"chunk1", b"chunk2"]),
    )
    Success(@Http.HttpEffect::scope_transfer_to_stream(resp, req_scope))
  }
  ignore(
    expect_ok(
      @Http.HttpEffect::to_handled(
        stream_app,
        @Http.HttpServerRequest::make(Get, "/stream"),
        (_req, resp) => {
          handled_resp.val = Some(resp)
          Success(resp)
        },
        request_scope=req_scope,
      ),
    ),
  )
  // Scope MUST still be open until the transferred stream is drained!
  assert_false(closed.val)
  let final_resp = handled_resp.val.unwrap()
  assert_eq(final_resp.headers.get("x-pre"), Some("applied"))
  assert_eq(expect_ok(final_resp.body.to_bytes()), b"chunk1chunk2")
  assert_true(closed.val)

  // FindMyWay default vs strict config
  let strict = @Http.FindMyWay::make(config=@Http.FindMyWay::strict_config())
  strict.on(Get, "/Users/:id", "user-handler")
  assert_true(strict.has(Get, "/Users/42"))
  assert_false(strict.has(Get, "/users/42"))
  assert_false(strict.has(Get, "/Users/42/"))
  let found = strict.find(Get, "/Users/42?tab=bio").unwrap()
  assert_eq(found.handler, "user-handler")
  assert_eq(found.params.get("id"), Some("42"))
  assert_eq(found.search_params.get_first("tab"), Some("bio"))

  // Cookies::merge_into_array
  let c1 = @Http.Cookies::from_set_cookie([
    "sid=v1; Path=/app; Max-Age=60", "bad=1; Domain=evil.com",
  ])
  let jar1 = @Http.Cookies::merge_into_array(
    [],
    "https://example.com/app/home",
    c1,
    1000L,
  )
  assert_eq(jar1.length(), 1)
  assert_eq(jar1[0].name, "sid")
  assert_eq(jar1[0].value, "v1")
  let c_expire = @Http.Cookies::from_set_cookie(["sid=; Path=/app; Max-Age=0"])
  let jar2 = @Http.Cookies::merge_into_array(
    jar1[:],
    "https://example.com/app/home",
    c_expire,
    2000L,
  )
  assert_eq(jar2.length(), 0)

  // Logger disable + tracer disable for URLs + searchParamsParser + prefixRoute
  assert_eq(
    @Http.HttpRouter::prefix_route("/api/v1", "/users"),
    "/api/v1/users",
  )
  let logged : Ref[Int32] = { val: 0, }
  let test_logger = @Observe.Logger::make(fn(_entry) {
    logged.val = logged.val + 1
  })
  let quiet_router = @Http.HttpRouter::empty()
    .get("/health", _req => Success(@Http.HttpServerResponse::text("ok")))
    .disable_logger()
    .use_(@Http.HttpMiddleware::logger(test_logger))
  assert_eq(expect_ok(quiet_router.to_client().get("/health")).status, 200)
  assert_eq(logged.val, 0)
  let (tracer_disabled_out, _) = @Layer.with_layer(
    (
      @Http.HttpMiddleware::layer_tracer_disabled_for_urls([
        "/health", "/metrics/*",
      ]) : @Layer.Layer[String]),
    fn(ctx) {
      let r1 = @Http.HttpServerRequest::make(Get, "/health")
      let r2 = @Http.HttpServerRequest::make(Get, "/metrics/cpu")
      let r3 = @Http.HttpServerRequest::make(Get, "/api/users")
      Success(
        (
          @Http.HttpMiddleware::is_tracer_disabled_unsafe(ctx, r1),
          @Http.HttpMiddleware::is_tracer_disabled_unsafe(ctx, r2),
          @Http.HttpMiddleware::is_tracer_disabled_unsafe(ctx, r3),
        ),
      )
    },
  )
  assert_eq(expect_ok(tracer_disabled_out), (true, true, false))

  // HttpClientError redaction + upgrade + FetchHttpClient::layer + HttpServer::with_log_address
  let err_raw = @Http.HttpClientError::StatusCodeError(
    method_=Get,
    url="https://api.test/data?custom_secret=xyz&ok=1",
    status=401,
    headers=@Http.Headers::from_input([("x-custom-secret", "shh")]),
    description="unauthorized",
  )
  let err_red = @Http.HttpClientError::add_failure_redacted_names(err_raw, [
    "custom_secret", "x-custom-secret",
  ])
  assert_false(err_red.message().contains("xyz"))
  let upg_req = @Http.HttpClientRequest::get("https://api.test/ws").upgrade()
  assert_eq(upg_req.headers.get("upgrade"), Some("websocket"))
  let (fetch_out, _) = @Layer.with_layer(
    (@Http.FetchHttpClient::layer() : @Layer.Layer[String]),
    fn(ctx) { Success(ctx.has(@Http.HttpClient::tag())) },
  )
  assert_eq(expect_ok(fetch_out), true)
  let log_msgs : Array[String] = []
  let srv_logger = @Observe.Logger::make(fn(entry) {
    log_msgs.push(entry.message)
  })
  let mock_srv = @Http.HttpServer::make({ host: "127.0.0.1", port: 8080, }, (
    _app,
    _scope,
  ) => Success(()))
  assert_eq(
    mock_srv.address_formatted_with(addr => "url=\{addr}"),
    "url=http://127.0.0.1:8080",
  )
  let (srv_layer_out, _) = @Layer.with_layer(
    @Http.HttpServer::with_log_address(
      (@Http.HttpServer::layer(mock_srv) : @Layer.Layer[String]),
      srv_logger,
    ),
    fn(ctx) { Success(ctx.has(@Http.HttpServer::tag())) },
  )
  assert_eq(expect_ok(srv_layer_out), true)
  assert_true(log_msgs.length() >= 1 && log_msgs[0].contains("127.0.0.1:8080"))
}
