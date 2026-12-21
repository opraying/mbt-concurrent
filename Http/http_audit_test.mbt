///|
test "Http/Url strips tab/newline and percent-encodes query and fragment (WHATWG)" {
  let u = @Http.Url::from_string("http://ex.com/a b?q=x y&r=\"<>'#frag ment")
  assert_eq(u.pathname, "/a%20b")
  assert_eq(u.search, "?q=x%20y&r=%22%3C%3E%27")
  assert_eq(u.hash, "#frag%20ment")
  // CR, LF and TAB are removed anywhere in the input
  let injected = @Http.Url::from_string(
    "http://ex.com/p?q=1\r\nX-Evil: 1\t#h\n",
  )
  assert_eq(injected.search, "?q=1X-Evil:%201")
  assert_eq(injected.hash, "#h")
  assert_false(injected.to_string().contains("\r"))
  assert_false(injected.to_string().contains("\n"))
  // existing escapes are kept (no double encoding) and decode via url_params
  let enc = @Http.Url::from_string("http://ex.com/?q=%20a%2Bb+c")
  assert_eq(enc.search, "?q=%20a%2Bb+c")
  assert_eq(enc.url_params().get_first("q"), Some(" a+b c"))
  // non-ASCII is UTF-8 percent-encoded
  let utf = @Http.Url::from_string("http://ex.com/caf\u{e9}?n=\u{e9}")
  assert_eq(utf.pathname, "/caf%C3%A9")
  assert_eq(utf.search, "?n=%C3%A9")
  // setters encode as well
  let base = @Http.Url::from_string("http://ex.com/")
  assert_eq(base.set_search("a=b c").search, "?a=b%20c")
  assert_eq(base.set_search("?x=\r\n1").search, "?x=1")
  assert_eq(base.set_hash("x y").hash, "#x%20y")
  assert_eq(base.set_pathname("/a\tb").pathname, "/ab")
  // relative resolution encodes the reference as well
  let rel = @Http.Url::from_string(
    "../c d?e f",
    base=@Http.Url::from_string("http://ex.com/a/b/"),
  )
  assert_eq(rel.to_string(), "http://ex.com/a/c%20d?e%20f")
}

///|
test "Http/Url edge cases: ports, IPv6, userinfo, dot segments, opaque schemes" {
  let u = @Http.Url::from_string(
    "HTTP://User:Pa%3Ass@EXAMPLE.com:80/a/./b/../c?x#y",
  )
  assert_eq(u.protocol, "http:")
  assert_eq(u.hostname, "example.com")
  assert_eq(u.port, "")
  assert_eq(u.username, "User")
  assert_eq(u.password, "Pa%3Ass")
  assert_eq(u.pathname, "/a/c")
  assert_eq(u.origin(), "http://example.com")
  let v6 = @Http.Url::from_string("https://[::1]:8443/")
  assert_eq(v6.hostname, "[::1]")
  assert_eq(v6.host(), "[::1]:8443")
  assert_eq(v6.to_string(), "https://[::1]:8443/")
  assert_eq(@Http.Url::from_string("http://h/..").pathname, "/")
  assert_eq(@Http.Url::from_string("http://h").pathname, "/")
  let mail = @Http.Url::from_string("mailto:a@b.c?subject=hi there")
  assert_eq(mail.pathname, "a@b.c")
  assert_eq(mail.search, "?subject=hi%20there")
  for
    bad in [
      "http://h:65536/", "http://h:-1/", "http://[::1/", "http:no-slashes", "http://",
      "http://a b/", "relative/path",
    ] {
    let ok = try @Http.Url::from_string(bad) catch {
      _ => false
    } noraise {
      _ => true
    }
    assert_false(ok)
  }
}

///|
test "Http/Url property: to_string is a fixed point of from_string (300 runs)" {
  let pool : Array[Char] = [
    'a', 'Z', '0', '/', '.', '?', '#', '=', '&', '%', ' ', '"', '<', '>', '\'', '\u{60}',
    '{', '|', '\u{e9}', '\t', '\n', '+', ':', '@', '!', '~',
  ]
  let gen = @Testing.Gen::string_of(@Testing.Gen::one_of(pool[:]), max_len=24)
  let report = @Testing.check(
    gen,
    tail => {
      let first = @Http.Url::from_string("http://h.example/" + tail) catch {
        _ => return true
      }
      let text = first.to_string()
      let again = @Http.Url::from_string(text) catch { _ => return false }
      again == first &&
      again.to_string() == text &&
      !text.contains(" ") &&
      !text.contains("\n") &&
      !text.contains("\t") &&
      !text.contains("\"")
    },
    runs=300,
    seed=0x0A11_D17UL,
  )
  assert_true(report.is_passed())
}

///|
test "Http/Cookies Expires accepts RFC 6265 date forms (Netscape, RFC 850, asctime)" {
  let expected = @Http.Headers::parse_http_date("Wed, 21 Oct 2015 07:28:00 GMT")
  for
    form in [
      "Wed, 21 Oct 2015 07:28:00 GMT", "Wed, 21-Oct-2015 07:28:00 GMT", "Wednesday, 21-Oct-15 07:28:00 GMT",
      "Wed Oct 21 07:28:00 2015", "21 October 2015 07:28:00", "Wed, 21 Oct 2015 7:28:0 GMT",
    ] {
    let c = @Http.Cookie::parse_set_cookie("id=1; Expires=\{form}").unwrap()
    assert_eq(c.options.unwrap().expires, Some(expected))
  }
  // invalid dates are ignored, not misparsed
  for
    bad in [
      "Wed, 31 Feb 2015 07:28:00 GMT", "garbage", "Wed, 21 Oct 2015 25:00:00 GMT",
      "Wed, 21 Oct 1500 07:28:00 GMT", "21 Oct 2015",
    ] {
    let c = @Http.Cookie::parse_set_cookie("id=1; Expires=\{bad}").unwrap()
    assert_eq(c.options, None)
  }
}

///|
test "Http/Cookies property: format_http_date round-trips through Set-Cookie Expires (200 runs)" {
  let gen = @Testing.Gen::int_between(0, 2000000000)
  let report = @Testing.check(
    gen,
    secs => {
      let ms = secs.to_int64() * 1000L
      let header = "a=b; Expires=\{@Http.Headers::format_http_date(ms)}"
      match @Http.Cookie::parse_set_cookie(header) {
        Some(c) => c.options.unwrap().expires == Some(ms)
        None => false
      }
    },
    runs=200,
    seed=0xC00C_1E5UL,
  )
  assert_true(report.is_passed())
}

///|
test "Http/Cookies parse_set_cookie attribute edge cases" {
  // no '=' in the name-value pair: ignored
  assert_eq(@Http.Cookie::parse_set_cookie("novalue; Path=/"), None)
  // empty value is allowed, attributes are case-insensitive
  let c = @Http.Cookie::parse_set_cookie(
    "sid=; PATH=/app; DOMAIN=.Example.COM; MAX-AGE=-5; SAMESITE=strict; httponly; SECURE",
  ).unwrap()
  assert_eq(c.value, "")
  let o = c.options.unwrap()
  assert_eq(o.path, Some("/app"))
  // Like Effect: the leading dot is dropped but the case kept, and a negative
  // Max-Age stays negative.
  assert_eq(o.domain, Some("Example.COM"))
  assert_eq(o.max_age, Some(@Concurrent.Duration::seconds(5L).negate()))
  assert_eq(o.same_site, Some(Strict))
  assert_true(o.http_only && o.secure)
  // a relative Path is ignored (default path applies)
  let rel = @Http.Cookie::parse_set_cookie("a=b; Path=relative").unwrap()
  assert_eq(rel.options, None)
  // percent-escapes in the value are decoded, quotes kept verbatim
  let q = @Http.Cookie::parse_set_cookie("a=\"x%20y\"").unwrap()
  assert_eq(q.value, "\"x y\"")
  // serialize never emits attribute delimiters from the value
  let made = @Http.Cookie::make("k", "v; Path=/evil\r\n")
  assert_false(made.serialize().contains(";"))
}

///|
async test "Http/HttpStaticServer conditional requests: If-Modified-Since, If-Unmodified-Since, If-Range, weak If-None-Match" {
  let fs = @Platform.FileSystem::memory()
  ignore(expect_ok(fs.make_directory("/www", recursive=true)))
  ignore(expect_ok(fs.write_file_string("/www/a.txt", "0123456789")))
  let client = @Http.HttpStaticServer::make(root="/www", fs)
    .to_router()
    .to_client()
  let full = expect_ok(client.get("/a.txt"))
  assert_eq(full.status, 200)
  assert_eq(full.headers.get("accept-ranges"), Some("bytes"))
  let etag = full.headers.get("etag").unwrap()
  let hdr = (pairs : Array[(String, String)]) => {
    @Http.Headers::from_input(pairs[:])
  }
  // weak comparison for If-None-Match, also inside a list, and "*"
  let weak = if etag.has_prefix("W/") { etag } else { "W/" + etag }
  for inm in [weak, "\"nope\", \{etag}", "*"] {
    let r = expect_ok(
      client.get("/a.txt", headers=hdr([("if-none-match", inm)])),
    )
    assert_eq(r.status, 304)
    assert_eq(expect_ok(r.bytes()), b"")
  }
  // If-None-Match takes precedence over If-Modified-Since
  let r_prec = expect_ok(
    client.get(
      "/a.txt",
      headers=hdr([
        ("if-none-match", "\"other\""),
        ("if-modified-since", "Fri, 01 Jan 2100 00:00:00 GMT"),
      ]),
    ),
  )
  assert_eq(r_prec.status, 200)
  match full.headers.get("last-modified") {
    Some(lm) => {
      // not modified since its own Last-Modified -> 304
      let r304 = expect_ok(
        client.get("/a.txt", headers=hdr([("if-modified-since", lm)])),
      )
      assert_eq(r304.status, 304)
      // modified after an old date -> 412 for If-Unmodified-Since
      let r412 = expect_ok(
        client.get(
          "/a.txt",
          headers=hdr([("if-unmodified-since", "Thu, 01 Jan 1970 00:00:01 GMT")]),
        ),
      )
      assert_eq(r412.status, 412)
    }
    None => ()
  }
  // If-Range with a matching strong ETag -> 206, otherwise the full body
  let ranged = expect_ok(
    client.get(
      "/a.txt",
      headers=hdr([("range", "bytes=2-4"), ("if-range", etag)]),
    ),
  )
  if etag.has_prefix("\"") {
    assert_eq(ranged.status, 206)
    assert_eq(expect_ok(ranged.text()), "234")
  }
  let stale = expect_ok(
    client.get(
      "/a.txt",
      headers=hdr([("range", "bytes=2-4"), ("if-range", "\"stale\"")]),
    ),
  )
  assert_eq(stale.status, 200)
  assert_eq(expect_ok(stale.text()), "0123456789")
  // suffix and open-ended ranges, multi-range falls back to the full body
  let suffix = expect_ok(
    client.get("/a.txt", headers=hdr([("range", "bytes=-3")])),
  )
  assert_eq(suffix.status, 206)
  assert_eq(suffix.headers.get("content-range"), Some("bytes 7-9/10"))
  assert_eq(expect_ok(suffix.text()), "789")
  let open = expect_ok(
    client.get("/a.txt", headers=hdr([("range", "bytes=8-")])),
  )
  assert_eq(expect_ok(open.text()), "89")
  let clamp = expect_ok(
    client.get("/a.txt", headers=hdr([("range", "bytes=5-999")])),
  )
  assert_eq(clamp.headers.get("content-range"), Some("bytes 5-9/10"))
  let multi = expect_ok(
    client.get("/a.txt", headers=hdr([("range", "bytes=0-1,3-4")])),
  )
  assert_eq(multi.status, 200)
  let unsat = expect_ok(
    client.get("/a.txt", headers=hdr([("range", "bytes=-0")])),
  )
  assert_eq(unsat.status, 416)
  assert_eq(unsat.headers.get("content-range"), Some("bytes */10"))
  // non-GET/HEAD methods are not served
  let post = expect_ok(client.post("/a.txt"))
  assert_eq(post.status, 404)
}

///|
async test "Http/HttpStaticServer directory redirect cannot become a protocol-relative open redirect" {
  let fs = @Platform.FileSystem::memory()
  ignore(expect_ok(fs.make_directory("/www/evil.example", recursive=true)))
  ignore(expect_ok(fs.make_directory("/www/docs", recursive=true)))
  ignore(expect_ok(fs.write_file_string("/www/docs/index.html", "docs")))
  let app = @Http.HttpStaticServer::make(root="/www", fs).to_http_app()
  let r = expect_ok(app(@Http.HttpServerRequest::make(Get, "//evil.example")))
  assert_eq(r.status, 301)
  let location = r.headers.get("location").unwrap()
  assert_eq(location, "/evil.example/")
  assert_false(location.has_prefix("//"))
  // the normal directory redirect keeps the query string
  let d = expect_ok(app(@Http.HttpServerRequest::make(Get, "/docs?x=1")))
  assert_eq(d.status, 301)
  assert_eq(d.headers.get("location"), Some("/docs/?x=1"))
  let idx = expect_ok(app(@Http.HttpServerRequest::make(Get, "/docs/")))
  assert_eq(idx.status, 200)
  // traversal attempts with backslashes and encoded NUL are rejected
  for evil in ["/docs\\..\\..\\etc", "/docs/%00", "/%5c..%5c"] {
    let x = app(@Http.HttpServerRequest::make(Get, evil))
    assert_true(x is Failure(RouteNotFound(..)))
  }
}

///|
test "Http/FindMyWay precedence: static > param > wildcard, method-specific > all" {
  let r : @Http.FindMyWay[String] = @Http.FindMyWay::make()
  r.on(Get, "/users/me", "static")
  r.on(Get, "/users/:id", "param")
  r.on(Get, "/users/*", "wild")
  r.all("/users/:id", "all-param")
  assert_eq(r.find(Get, "/users/me").unwrap().handler, "static")
  let p = r.find(Get, "/users/42").unwrap()
  assert_eq(p.handler, "param")
  assert_eq(p.params.get("id"), Some("42"))
  assert_eq(r.find(Get, "/users/a/b").unwrap().handler, "wild")
  assert_eq(r.find(Get, "/users/a/b").unwrap().params.get("*"), Some("a/b"))
  assert_eq(r.find(Post, "/users/42").unwrap().handler, "all-param")
  assert_eq(r.find(Post, "/users/a/b").map(x => x.handler), None)
  // percent-encoded params are decoded
  assert_eq(r.find(Get, "/users/a%20b").unwrap().params.get("id"), Some("a b"))
}

///|
test "Http/FindMyWay trailing slash, duplicate slashes and case: default vs strict config" {
  let lenient : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
  lenient.on(Get, "/Docs/Intro", 1)
  assert_eq(lenient.find(Get, "/docs/intro/").map(x => x.handler), Some(1))
  assert_eq(lenient.find(Get, "//docs///intro").map(x => x.handler), Some(1))
  assert_eq(
    lenient.find(Get, "/DOCS/INTRO?x=1").unwrap().search_params.get_first("x"),
    Some("1"),
  )
  assert_eq(
    lenient.find(Get, "/docs/intro;jsessionid=1").map(x => x.handler),
    Some(1),
  )
  let strict : @Http.FindMyWay[Int32] = @Http.FindMyWay::make(
    config=@Http.FindMyWay::strict_config(),
  )
  strict.on(Get, "/Docs/Intro", 1)
  assert_eq(strict.find(Get, "/Docs/Intro").map(x => x.handler), Some(1))
  assert_eq(strict.find(Get, "/docs/intro").map(x => x.handler), None)
  assert_eq(strict.find(Get, "/Docs/Intro/").map(x => x.handler), None)
  assert_eq(strict.find(Get, "/Docs//Intro").map(x => x.handler), None)
  assert_eq(strict.find(Get, "/Docs/Intro;x").map(x => x.handler), None)
  // a registered trailing-slash route is distinct in strict mode
  strict.on(Get, "/Docs/Intro/", 2)
  assert_eq(strict.find(Get, "/Docs/Intro/").map(x => x.handler), Some(2))
}

///|
test "Http/FindMyWay regex params, multi-param segments, max_param_length and registration errors" {
  let r : @Http.FindMyWay[String] = @Http.FindMyWay::make()
  r.on(Get, "/files/:name(^\\d+$).png", "num-png")
  r.on(Get, "/files/:name.:ext", "name-ext")
  r.on(Get, "/geo/:lat-:lng", "geo")
  let png = r.find(Get, "/files/123.png").unwrap()
  assert_eq(png.handler, "num-png")
  assert_eq(png.params.get("name"), Some("123"))
  let txt = r.find(Get, "/files/abc.txt").unwrap()
  assert_eq(txt.handler, "name-ext")
  assert_eq(txt.params.get("ext"), Some("txt"))
  let geo = r.find(Get, "/geo/10-20").unwrap()
  assert_eq(geo.params.get("lat"), Some("10"))
  assert_eq(geo.params.get("lng"), Some("20"))
  // max_param_length rejects long params
  let small : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
  small.on(Get, "/p/:id", 1)
  assert_eq(small.find(Get, "/p/" + "x".repeat(101)).map(x => x.handler), None)
  assert_eq(
    small.find(Get, "/p/" + "x".repeat(100)).map(x => x.handler),
    Some(1),
  )
  // registration errors
  let dup : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
  dup.on(Get, "/a/:x", 1)
  let dup_err = try dup.on(Get, "/a/:y", 2) catch {
    DuplicateRoute(_) => true
    _ => false
  } noraise {
    _ => false
  }
  assert_true(dup_err)
  for bad in ["/a/*/b", "/a/:x?/b", "/a/:x(\\d+", "/a/:x([)", "/a/:(\\d+)"] {
    let invalid = try dup.on(Get, bad, 3) catch {
      InvalidRoute(_) => true
      _ => false
    } noraise {
      _ => false
    }
    assert_true(invalid)
  }
}

///|
async test "Http/HttpRouter HEAD falls back to GET routes (Effect HttpRouter) and omits the body" {
  let router = @Http.HttpRouter::empty()
    .get("/doc", _req => Success(@Http.HttpServerResponse::text("body!")))
    .head("/explicit", _req => {
      Success(@Http.HttpServerResponse::empty(status=204))
    })
    .get("/explicit", _req => Success(@Http.HttpServerResponse::text("get")))
  let client = router.to_client()
  let head = expect_ok(client.head("/doc"))
  assert_eq(head.status, 200)
  assert_eq(head.headers.get("content-type"), Some("text/plain"))
  assert_eq(expect_ok(head.bytes()), b"")
  // an explicit HEAD route wins over the GET fallback
  assert_eq(expect_ok(client.head("/explicit")).status, 204)
  // other methods do not fall back
  assert_eq(expect_ok(client.post("/doc")).status, 404)
  assert_eq(expect_ok(client.head("/missing")).status, 404)
}

///|
fn audit_multipart(
  content_type : String,
  wire : String,
  max_total_size? : Int64,
) -> (Array[(String, String?, String)], Array[@Http.MultipartParseError], Bool) {
  let fields : Array[(String, String?, String)] = []
  let errors : Array[@Http.MultipartParseError] = []
  let done : Ref[Bool] = { val: false, }
  let parser = @Http.MultipartParser::make(
    headers=@Http.Headers::from_input([("content-type", content_type)][:]),
    on_field=(info, bytes) => {
      fields.push(
        (
          info.name,
          info.filename,
          @Http.MultipartParser::decode_field(info, bytes),
        ),
      )
    },
    on_file=info => {
      let buf = StringBuilder()
      fn(chunk : Bytes?) {
        match chunk {
          Some(c) => buf.write_string(@utf8.decode_lossy(c))
          None => fields.push((info.name, info.filename, buf.to_string()))
        }
      }
    },
    on_error=e => errors.push(e),
    on_done=() => done.val = true,
    max_total_size?,
  )
  parser.write(@utf8.encode(wire)[:])
  parser.end()
  (fields, errors, done.val)
}

///|
test "Http/MultipartParser edge cases: quoted boundary, LF-only, preamble/epilogue, RFC 5987 filename*" {
  let (f1, e1, d1) = audit_multipart(
    "multipart/form-data; boundary=\"a b\"",
    "preamble text\r\n--a b\r\nContent-Disposition: form-data; name=\"x\"\r\n\r\n1\r\n" +
    "--a b\r\nContent-Disposition: form-data; name=\"up\"; filename*=UTF-8''na%C3%AFve.txt\r\n" +
    "Content-Type: text/plain\r\n\r\nfile body\r\n--a b--\r\nepilogue ignored",
  )
  assert_eq(e1, [])
  assert_true(d1)
  assert_eq(f1, [("x", None, "1"), ("up", Some("na\u{ef}ve.txt"), "file body")])
  // bare LF line endings are tolerated after the boundary and in part
  // headers (the delimiter itself must still be CRLF "--" boundary, RFC 2046)
  let (f2, e2, d2) = audit_multipart(
    "multipart/form-data; boundary=zz", "--zz\nContent-Disposition: form-data; name=\"k\"\n\nv\r\n--zz--\n",
  )
  assert_eq(e2, [])
  assert_true(d2)
  assert_eq(f2, [("k", None, "v")])
  // a boundary-like line inside the content is data, not a delimiter
  let (f3, _, _) = audit_multipart(
    "multipart/form-data; boundary=zz", "--zz\r\nContent-Disposition: form-data; name=\"k\"\r\n\r\nline\r\n--zzz not a boundary\r\n--zz--",
  )
  assert_eq(f3, [("k", None, "line\r\n--zzz not a boundary")])
}

///|
test "Http/MultipartParser error paths: no boundary, missing name, truncated input, size limit" {
  let (_, e1, _) = audit_multipart("text/plain", "--x--")
  assert_eq(e1, [InvalidBoundary])
  let (_, e2, _) = audit_multipart("multipart/form-data", "--x--")
  assert_eq(e2, [InvalidBoundary])
  let (_, e3, _) = audit_multipart(
    "multipart/form-data; boundary=b", "--b\r\nContent-Disposition: form-data\r\n\r\nv\r\n--b--",
  )
  assert_eq(e3, [InvalidDisposition])
  // a part with headers but no Content-Disposition is a field with an empty
  // key and no error (Effect 4.2.0 MultipartParser)
  let (f4, e4, d4) = audit_multipart(
    "multipart/form-data; boundary=b", "--b\r\nX-No-Disposition: 1\r\n\r\nv\r\n--b--",
  )
  assert_eq(e4, [])
  assert_true(d4)
  assert_eq(f4, [("", None, "v")])
  let (_, e5, d5) = audit_multipart(
    "multipart/form-data; boundary=b", "--b\r\nContent-Disposition: form-data; name=\"k\"\r\n\r\nunterminated",
  )
  assert_eq(e5, [EndNotReached])
  assert_false(d5)
  let (_, e6, _) = audit_multipart(
    "multipart/form-data; boundary=b",
    "--b\r\nContent-Disposition: form-data; name=\"k\"\r\n\r\n" +
    "x".repeat(64) +
    "\r\n--b--",
    max_total_size=32L,
  )
  assert_eq(e6, [ReachedLimit(MaxTotalSize)])
}

///|
test "Http/HttpClientError accessors, request/response classification and redaction" {
  let t : @Http.HttpClientError = TransportError(
    method_=Get,
    url="http://h/x?sig=secret&a=1",
    description="boom",
  )
  assert_eq(t.status(), None)
  assert_true(t.is_request_error())
  assert_eq(t.http_method(), Get)
  assert_false(t.message().contains("secret"))
  assert_true(t.message().has_prefix("Transport: boom (GET "))
  let s : @Http.HttpClientError = StatusCodeError(
    method_=Post,
    url="http://h/y",
    status=503,
    headers=@Http.Headers::from_input([("x-api-key", "k")][:]),
    description="bad",
  )
  assert_eq(s.status(), Some(503))
  assert_false(s.is_request_error())
  assert_true(@Http.HttpClient::is_transient_error(s))
  assert_true(@Http.HttpClient::is_transient_error(t))
  let d : @Http.HttpClientError = DecodeError(
    method_=Get,
    url="http://h",
    status=200,
    description="json",
  )
  assert_false(@Http.HttpClient::is_transient_error(d))
  match @Http.HttpClientError::add_failure_redacted_names(s, ["x-api-key"][:]) {
    StatusCodeError(headers~, ..) =>
      assert_eq(headers.get("x-api-key"), Some("<redacted>"))
    _ => fail("variant changed")
  }
  match @Http.HttpClientError::add_failure_redacted_names(t, ["a"][:]) {
    TransportError(url~, ..) => assert_true(url.contains("a=REDACTED"))
    _ => fail("variant changed")
  }
}

///|
async test "Http/HttpServerRequest body: a failed or consumed stream is never re-read as an empty body" {
  let failing : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::fail(
    StreamError("connection reset"),
  )
  let req = @Http.HttpServerRequest::make(
    Post,
    "/u",
    body=@Http.HttpBody::stream(failing),
  )
  assert_true(req.bytes() is Failure(_))
  // the second read reports the same failure (it used to succeed with b"")
  assert_true(req.bytes() is Failure(_))
  assert_true(req.text() is Failure(_))
  // a body consumed through stream() cannot be read again as bytes
  let chunks : Array[Bytes] = [b"ab", b"c"]
  let req2 = @Http.HttpServerRequest::make(
    Post,
    "/u",
    body=@Http.HttpBody::stream(@Stream.Stream::from_view(chunks[:])),
  )
  assert_eq(expect_ok(req2.stream().run_collect()).length(), 2)
  assert_true(req2.bytes() is Failure(_))
  // buffered bodies stay readable any number of times
  let req3 = @Http.HttpServerRequest::make(
    Post,
    "/u",
    body=@Http.HttpBody::stream(@Stream.Stream::from_view(chunks[:])),
  )
  assert_eq(expect_ok(req3.bytes()), b"abc")
  assert_eq(expect_ok(req3.text()), "abc")
  assert_eq(expect_ok(req3.stream().run_collect()), [b"abc"])
}

///|
async test "Http/HttpClient::follow_redirects method rewriting, credential stripping, and streamed bodies" {
  let seen : Array[(String, String, Bool, Bool)] = []
  let mock = @Http.HttpClient::make((req, _scope) => {
    let url = req.url_string()
    seen.push(
      (
        req.http_method.to_string(),
        url,
        req.headers.has("authorization"),
        !req.body.is_empty(),
      ),
    )
    let redirect = fn(
      status : Int32,
      location : String,
    ) -> @Concurrent.Outcome[@Http.HttpClientResponse, @Http.HttpClientError] {
      @Concurrent.Outcome::Success(
        @Http.HttpClientResponse::make(
          req,
          status,
          headers=@Http.Headers::from_input([("location", location)][:]),
        ),
      )
    }
    if url.has_suffix("/307") {
      redirect(307, "/final")
    } else if url.has_suffix("/303") {
      redirect(303, "/final")
    } else if url.has_suffix("/cross") {
      redirect(302, "http://other.example/final")
    } else if url.has_suffix("/loop") {
      redirect(302, "/loop")
    } else {
      Success(@Http.HttpClientResponse::make(req, 200))
    }
  }).follow_redirects(max_redirects=3)
  // 307 keeps method and (buffered) body
  let r1 = expect_ok(
    mock.execute(
      @Http.HttpClientRequest::post("http://a.example/307").body_text("x"),
    ),
  )
  assert_eq(r1.status, 200)
  assert_eq(seen[1], ("POST", "http://a.example/final", false, true))
  // 303 turns POST into GET without a body
  seen.clear()
  let _ = expect_ok(
    mock.execute(
      @Http.HttpClientRequest::post("http://a.example/303").body_text("x"),
    ),
  )
  assert_eq(seen[1], ("GET", "http://a.example/final", false, false))
  // cross-origin redirect drops Authorization
  seen.clear()
  let _ = expect_ok(
    mock.execute(
      @Http.HttpClientRequest::get("http://a.example/cross").bearer_token("t"),
    ),
  )
  assert_eq(seen[0].2, true)
  assert_eq(seen[1], ("GET", "http://other.example/final", false, false))
  // a streamed body cannot be replayed: the 307 is returned, not followed
  seen.clear()
  let chunks : Array[Bytes] = [b"s"]
  let r4 = expect_ok(
    mock.execute(
      @Http.HttpClientRequest::put("http://a.example/307").body_stream(
        @Stream.Stream::from_view(chunks[:]),
      ),
    ),
  )
  assert_eq(r4.status, 307)
  assert_eq(seen.length(), 1)
  // max_redirects bounds loops and returns the last redirect response
  seen.clear()
  let r5 = expect_ok(mock.get("http://a.example/loop"))
  assert_eq(r5.status, 302)
  assert_eq(seen.length(), 4)
}

///|
test "Http matches Effect on header-name case, form decoding, HTTP dates and cookies" {
  // Header names are lowercased like JavaScript's toLowerCase (Unicode, Final_Sigma).
  let h = @Http.Headers::from_input([
    ("ÄÖ-ΧΑΟΣ", "1"),
    ("ΟΔΟΣ Σ", "2"),
    ("İx", "3"),
    ("ΣΑΣ.Σ", "4"),
  ])
  assert_eq(h.to_array().map(p => p.0), [
    "äö-χαος", "οδος σ", "i\u{307}x", "σασ.ς",
  ])
  assert_eq(h.get("äÖ-χαοσ"), None)
  assert_eq(h.get("ÄÖ-ΧΑΟΣ"), Some("1"))
  // URLSearchParams decoding: malformed '%' kept, invalid UTF-8 becomes U+FFFD.
  let p = @Http.UrlParams::from_string("%E0%A4%A=1&x=%F0%9F%98&ok=%C3%A9+b%")
  assert_eq(p.to_array(), [
    ("\u{FFFD}%A", "1"),
    ("x", "\u{FFFD}"),
    ("ok", "é b%"),
  ])
  // HTTP dates need the exact separators of the RFC 9110 layouts.
  assert_eq(
    @Http.Headers::parse_http_date("sun, 06 nov 1994 08:49:37 gmt"),
    784111777000L,
  )
  assert_eq(
    @Http.Headers::parse_http_date("Sun Nov  6 08:49:37 1994"),
    784111777000L,
  )
  assert_eq(
    @Http.Headers::parse_http_date("Sunday, 06-Nov-94 08:49:37 GMT"),
    784111777000L,
  )
  let double_space = try {
    ignore(@Http.Headers::parse_http_date("Sun,  06 Nov 1994 08:49:37 GMT"))
    false
  } catch {
    _ => true
  }
  assert_true(double_space)
  // Cookie domains may hold anything but control characters and ';'.
  let c = @Http.Cookie::make_cookie("n", "v", options={
    ..@Http.CookieOptions::new(),
    domain: Some("bad domain"),
  })
  assert_eq(c.serialize(), "n=v; Domain=bad domain")
  let semi = try {
    ignore(
      @Http.Cookie::make_cookie("n", "v", options={
        ..@Http.CookieOptions::new(),
        domain: Some("a;b"),
      }),
    )
    false
  } catch {
    _ => true
  }
  assert_true(semi)
  let neg = @Http.Cookies::from_set_cookie(["m=1; Max-Age=-5"])
  assert_eq(neg.to_set_cookie_headers(), ["m=1; Max-Age=-5"])
}
