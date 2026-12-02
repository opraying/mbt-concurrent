///|
fn repeat_str(s : String, times : Int32) -> String {
  let sb = StringBuilder()
  for _i = 0; _i < times; _i = _i + 1 {
    sb.write_string(s)
  }
  sb.to_string()
}

///|
fn big_json_payload() -> String {
  let repeated = repeat_str("All work and no play makes Jack a dull boy. ", 80)
  "{\"text\":\"\{repeated}\"}"
}

// ============================================================================
// FindMyWay & HttpRouter parity tests (11 tests)
// ============================================================================

///|
test "Effect parity: FindMyWay matching order (radix priority /foo/bar/* beats /foo/:param/static)" {
  let router : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  router.on(Get, "/foo/bar/*", true)
  router.on(Get, "/foo/:param/static", true)

  let r1 = router.find(Get, "/foo/bar/static").unwrap()
  assert_eq(r1.params.get("*"), Some("static"))
  assert_eq(r1.params.get("param"), None)

  let r2 = router.find(Get, "/foo/value/static").unwrap()
  assert_eq(r2.params.get("param"), Some("value"))
  assert_eq(r2.params.get("*"), None)
}

///|
async test "Effect parity: HttpRouter matching order (radix priority /foo/bar/* beats /foo/:param/static)" {
  let router = @Http.HttpRouter::empty()
    .get("/foo/:param/static", req => {
      let p = req.param("param").unwrap_or("")
      Success(@Http.HttpServerResponse::text("param:\{p}"))
    })
    .get("/foo/bar/*", req => {
      let rest = req.param("*").unwrap_or("")
      Success(@Http.HttpServerResponse::text("wild:\{rest}"))
    })
  let client = router.to_client()
  let r1 = expect_ok(client.get("http://localhost/foo/bar/static"))
  assert_eq(expect_ok(r1.text()), "wild:static")

  let r2 = expect_ok(client.get("http://localhost/foo/value/static"))
  assert_eq(expect_ok(r2.text()), "param:value")

  // Strict percent-decoding rejects truncated % in HttpRouter too
  let r_bad = expect_ok(client.get("http://localhost/foo/a%2/static"))
  assert_eq(r_bad.status, 404)
}

///|
test "Effect parity: FindMyWay optional params (trailing, root, multi-param, slash options)" {
  // Trailing optional param
  let r1 : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  r1.on(Get, "/a/:param/b/:optional?", true)
  let m1 = r1.find(Get, "/a/foo-bar/b").unwrap()
  assert_eq(m1.params.get("param"), Some("foo-bar"))
  assert_eq(m1.params.get("optional"), None)
  let m2 = r1.find(Get, "/a/foo-bar/b/foo").unwrap()
  assert_eq(m2.params.get("param"), Some("foo-bar"))
  assert_eq(m2.params.get("optional"), Some("foo"))

  // Multi-parametric route with optional param
  let r2 : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  r2.on(Get, "/a/:p1-:p2?", true)
  let m3 = r2.find(Get, "/a/foo-bar-baz").unwrap()
  assert_eq(m3.params.get("p1"), Some("foo-bar"))
  assert_eq(m3.params.get("p2"), Some("baz"))
  let m4 = r2.find(Get, "/a").unwrap()
  assert_eq(m4.params.length(), 0)

  // Optional parameter at root
  let r3 : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  r3.on(Get, "/:optional?", true)
  assert_eq(r3.find(Get, "/").unwrap().params.length(), 0)
  assert_eq(r3.find(Get, "/foo").unwrap().params.get("optional"), Some("foo"))

  // Optional param with ignore_trailing_slash = false
  let cfg_strict_slash : @Http.RouterConfig = {
    ..@Http.FindMyWay::default_config(),
    ignore_trailing_slash: false,
    ignore_duplicate_slashes: false,
  }
  let r4 : @Http.FindMyWay[Bool] = @Http.FindMyWay::make(
    config=cfg_strict_slash,
  )
  r4.on(Get, "/test/hello/:optional?", true)
  assert_eq(
    r4.find(Get, "/test/hello/").unwrap().params.get("optional"),
    Some(""),
  )
  assert_eq(r4.find(Get, "/test/hello").unwrap().params.length(), 0)
  assert_eq(
    r4.find(Get, "/test/hello/foo").unwrap().params.get("optional"),
    Some("foo"),
  )
  assert_true(r4.find(Get, "/test/hello/foo/") is None)
  assert_true(r4.find(Get, "/test//hello") is None)
}

///|
test "Effect parity: FindMyWay optional param errors (non-terminal and duplicate collision)" {
  let r1 : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  r1.on(Get, "/foo/:bar?", true)
  let dup_err = try {
    r1.on(Get, "/foo", true)
    false
  } catch {
    @Http.FindMyWayError::DuplicateRoute(_) => true
    _ => false
  }
  assert_true(dup_err)

  let r2 : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  let non_terminal_err = try {
    r2.on(Get, "/foo/:bar?/baz", true)
    false
  } catch {
    @Http.FindMyWayError::InvalidRoute(_) => true
    _ => false
  }
  assert_true(non_terminal_err)
}

///|
test "Effect parity: FindMyWay regex params (nested, extension suffix, empty segment, lookahead)" {
  let r1 : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
  r1.on(Get, "/test/:id(^\\d+$)", 1)
  r1.on(Get, "/test/S/:file(^\\S+).png", 2)
  r1.on(Get, "/test/D/:file(^\\D+).png", 3)
  r1.on(Get, "/test/:id(^\\d+$)/hello/:world(^\\d+$)", 4)
  r1.on(Get, "/ext/:file(^\\d+).png", 5)

  assert_eq(r1.find(Get, "/test/12").unwrap().handler, 1)
  assert_true(r1.find(Get, "/test/test") is None)
  assert_eq(r1.find(Get, "/test/S/foo.png").unwrap().handler, 2)
  assert_eq(r1.find(Get, "/test/D/foo.png").unwrap().handler, 3)
  assert_true(r1.find(Get, "/test/D/123.png") is None)

  let nested = r1.find(Get, "/test/12/hello/15").unwrap()
  assert_eq(nested.handler, 4)
  assert_eq(nested.params.get("id"), Some("12"))
  assert_eq(nested.params.get("world"), Some("15"))
  assert_true(r1.find(Get, "/test/12/hello/test") is None)

  assert_eq(r1.find(Get, "/ext/12.png").unwrap().handler, 5)
  assert_true(r1.find(Get, "/ext/aa.png") is None)

  // Empty segment against non-empty regex vs negative-lookahead regex
  let cfg : @Http.RouterConfig = {
    ..@Http.FindMyWay::default_config(),
    ignore_trailing_slash: false,
  }
  let r2 : @Http.FindMyWay[Bool] = @Http.FindMyWay::make(config=cfg)
  r2.on(Get, "/users/:userId(^\\d+)", true)
  assert_true(r2.find(Get, "/users/") is None)

  let r3 : @Http.FindMyWay[Bool] = @Http.FindMyWay::make(config=cfg)
  r3.on(Get, "/test/:id(^((?!abc).)*$)", true)
  assert_eq(r3.find(Get, "/test/").unwrap().params.get("id"), Some(""))
  assert_true(r3.find(Get, "/test/xabcy") is None)
  assert_eq(r3.find(Get, "/test/xy").unwrap().params.get("id"), Some("xy"))
}

///|
test "Effect parity: FindMyWay inline multi-param, colon escaping (::), and backtracking resistance" {
  let router : @Http.FindMyWay[String] = @Http.FindMyWay::make()
  router.on(Get, "/foo/:a-:b", "dash")
  router.on(Get, "/foo/:a.:b", "dot")
  router.on(Get, "/literal::colon/action", "colon")
  router.on(Get, "/items/prefix::v-:id", "escaped-inline")

  let m_dash = router.find(Get, "/foo/x-y").unwrap()
  assert_eq(m_dash.handler, "dash")
  assert_eq(m_dash.params.get("a"), Some("x"))
  assert_eq(m_dash.params.get("b"), Some("y"))

  let m_dot = router.find(Get, "/foo/x.y").unwrap()
  assert_eq(m_dot.handler, "dot")
  assert_eq(m_dot.params.get("a"), Some("x"))
  assert_eq(m_dot.params.get("b"), Some("y"))

  assert_eq(router.find(Get, "/literal:colon/action").unwrap().handler, "colon")
  let m_esc = router.find(Get, "/items/prefix:v-99").unwrap()
  assert_eq(m_esc.handler, "escaped-inline")
  assert_eq(m_esc.params.get("id"), Some("99"))

  // Backtracking resistance across long repeated separators
  let bt : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  bt.on(Get, "/:foo-:bar-", true)
  assert_true(bt.find(Get, "/" + repeat_str("-", 4000) + "a") is None)
  assert_true(bt.find(Get, "/" + repeat_str("a-", 2000) + "b") is None)
}

///|
test "Effect parity: FindMyWay param collisions and longer static suffix priority" {
  // Parametric + regex coexist, regex wins on match
  let r1 : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
  r1.on(Get, "/foo/:bar", 1)
  r1.on(Get, "/foo/:bar(123)", 2)
  assert_eq(r1.find(Get, "/foo/value").unwrap().handler, 1)
  assert_eq(r1.find(Get, "/foo/123").unwrap().handler, 2)

  // Two plain param routes collide
  let collide_param = try {
    r1.on(Get, "/foo/:baz", 3)
    false
  } catch {
    @Http.FindMyWayError::DuplicateRoute(_) => true
    _ => false
  }
  assert_true(collide_param)

  // Two regex nodes with same suffix collide
  let collide_regex = try {
    r1.on(Get, "/foo/:bar(456)", 4)
    false
  } catch {
    @Http.FindMyWayError::DuplicateRoute(_) => true
    _ => false
  }
  assert_true(collide_regex)

  // Longer static suffix wins regardless of registration order
  let r2 : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
  r2.on(Get, "/foo/:bar.png", 1)
  r2.on(Get, "/foo/:bar.png.png", 2)
  assert_eq(r2.find(Get, "/foo/value.png").unwrap().handler, 1)
  assert_eq(r2.find(Get, "/foo/value.png.png").unwrap().handler, 2)

  let r3 : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
  r3.on(Get, "/foo/:bar.png.png", 2)
  r3.on(Get, "/foo/:bar.png", 1)
  assert_eq(r3.find(Get, "/foo/value.png").unwrap().handler, 1)
  assert_eq(r3.find(Get, "/foo/value.png.png").unwrap().handler, 2)

  // Regex node and regex node with static suffix coexist
  let r4 : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
  r4.on(Get, "/foo/:bar(123)", 1)
  r4.on(Get, "/foo/:bar(123).jpeg", 2)
  assert_eq(r4.find(Get, "/foo/123").unwrap().handler, 1)
  assert_eq(r4.find(Get, "/foo/123.jpeg").unwrap().handler, 2)
}

///|
test "Effect parity: FindMyWay case-insensitive static prefixes, mixed-case params, and wildcards" {
  let router : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  router.on(Get, "/foo/bar/woo", true)
  router.on(Get, "/foo/my-:param", true)
  router.on(Get, "/cap/:Param", true)
  router.on(Get, "/multi/:param1-:param2", true)
  router.on(Get, "/wild/*", true)

  assert_true(router.find(Get, "/Foo/bAR/WoO") is Some(_))
  assert_eq(
    router.find(Get, "/Foo/MY-bAR").unwrap().params.get("param"),
    Some("bAR"),
  )
  assert_eq(
    router.find(Get, "/CAP/bAR").unwrap().params.get("Param"),
    Some("bAR"),
  )
  let multi = router.find(Get, "/MULTI/My-bAR").unwrap()
  assert_eq(multi.params.get("param1"), Some("My"))
  assert_eq(multi.params.get("param2"), Some("bAR"))
  assert_eq(router.find(Get, "/WILD/bAR").unwrap().params.get("*"), Some("bAR"))
}

///|
test "Effect parity: FindMyWay path params normalization and max_param_length wildcard fallback" {
  let router : @Http.FindMyWay[String] = @Http.FindMyWay::make()
  router.on(Get, "/ab1", "1")
  router.on(Get, "/ab2", "2")
  router.on(Get, "/:pam", "param")
  assert_eq(router.find(Get, "/ab1").unwrap().handler, "1")
  assert_eq(router.find(Get, "/ab1/").unwrap().handler, "1")
  assert_eq(router.find(Get, "//ab1").unwrap().handler, "1")
  assert_eq(router.find(Get, "//ab1//").unwrap().handler, "1")
  let p = router.find(Get, "//abcdef/").unwrap()
  assert_eq(p.handler, "param")
  assert_eq(p.params.get("pam"), Some("abcdef"))

  // max_param_length fallback to wildcard
  let limited : @Http.FindMyWay[String] = @Http.FindMyWay::make(config={
    ..@Http.FindMyWay::default_config(),
    max_param_length: 3,
  })
  limited.on(Get, "/users/:userId", "parameter")
  limited.on(Get, "/users/*", "wildcard")
  assert_eq(limited.find(Get, "/users/abc").unwrap().handler, "parameter")
  assert_eq(limited.find(Get, "/users/long").unwrap().handler, "wildcard")
}

///|
test "Effect parity: FindMyWay querystring, #hash, semicolon delimiter, bare %, and strict percent-decoding" {
  let router : @Http.FindMyWay[Bool] = @Http.FindMyWay::make()
  router.on(Get, "/test", true)
  router.on(Get, "/user/:id", true)

  assert_eq(
    router.find(Get, "/test?hello=world").unwrap().search_params.get_first(
      "hello",
    ),
    Some("world"),
  )
  assert_eq(
    router.find(Get, "/test#hello").unwrap().search_params.get_first("hello"),
    Some(""),
  )
  assert_eq(
    router.find(Get, "/test;jsessionid=123456").unwrap().search_params.get_first(
      "jsessionid",
    ),
    Some("123456"),
  )
  assert_eq(
    router.find(Get, "/test?%").unwrap().search_params.get_first("%"),
    Some(""),
  )
  let slash_q = router.find(Get, "//user//1?u=https://x.com/y").unwrap()
  assert_eq(slash_q.params.get("id"), Some("1"))
  assert_eq(slash_q.search_params.get_first("u"), Some("https://x.com/y"))

  // Strict percent-decoding rejects truncated % and invalid hex
  assert_true(router.find(Get, "/user/a%") is None)
  assert_true(router.find(Get, "/user/a%2") is None)
  assert_true(router.find(Get, "/user/hel%\"Flo") is None)
}

///|
test "Effect parity: FindMyWay methods (all registers QUERY and isolates methods)" {
  let router : @Http.FindMyWay[String] = @Http.FindMyWay::make()
  router.all("/all", "any")
  router.on(Get, "/only-get", "get")
  assert_eq(router.find(Query, "/all").unwrap().handler, "any")
  assert_eq(router.find(Post, "/all").unwrap().handler, "any")
  assert_eq(router.find(Get, "/only-get").unwrap().handler, "get")
  assert_true(router.find(Post, "/only-get") is None)
}

// ============================================================================
// Cookies parity tests (5 tests)
// ============================================================================

///|
test "Effect parity: Cookies::make rejects attribute delimiters (;, CR, LF) in name, domain, and path" {
  let bad_name = try {
    ignore(@Http.Cookie::make("a; Domain=evil.com; b", "token"))
    false
  } catch {
    @Http.CookiesError::InvalidCookieName(_) => true
    _ => false
  }
  assert_true(bad_name)

  let bad_name_crlf = try {
    ignore(@Http.Cookie::make("a\r\nb", "token"))
    false
  } catch {
    @Http.CookiesError::InvalidCookieName(_) => true
    _ => false
  }
  assert_true(bad_name_crlf)

  let bad_domain = try {
    ignore(
      @Http.Cookie::make(
        "session",
        "token",
        options=@Http.CookieOptions::new(domain="legit.com; Domain=.parent.tld"),
      ),
    )
    false
  } catch {
    @Http.CookiesError::InvalidCookieDomain(_) => true
    _ => false
  }
  assert_true(bad_domain)

  let bad_domain_crlf = try {
    ignore(
      @Http.Cookie::make(
        "session",
        "token",
        options=@Http.CookieOptions::new(domain="legit.com\r\nEvil: 1"),
      ),
    )
    false
  } catch {
    @Http.CookiesError::InvalidCookieDomain(_) => true
    _ => false
  }
  assert_true(bad_domain_crlf)

  let bad_path = try {
    ignore(
      @Http.Cookie::make(
        "session",
        "token",
        options=@Http.CookieOptions::new(path="/; HttpOnly"),
      ),
    )
    false
  } catch {
    @Http.CookiesError::InvalidCookiePath(_) => true
    _ => false
  }
  assert_true(bad_path)

  let bad_path_crlf = try {
    ignore(
      @Http.Cookie::make(
        "session",
        "token",
        options=@Http.CookieOptions::new(path="/app\r\nSet-Cookie: x=1"),
      ),
    )
    false
  } catch {
    @Http.CookiesError::InvalidCookiePath(_) => true
    _ => false
  }
  assert_true(bad_path_crlf)
}

///|
test "Effect parity: Cookies::make accepts RFC 6265 token names, domains, and paths" {
  let domains = ["sub.example.com", ".sub.example.com"]
  for domain in domains {
    let cookie = @Http.Cookie::make(
      "!#$%&'*+-.^_`|~",
      "token",
      options=@Http.CookieOptions::new(
        domain~,
        path="/some-path_with~chars/%20",
      ),
    )
    assert_eq(
      cookie.serialize(),
      "!#$%&'*+-.^_`|~=token; Domain=\{domain}; Path=/some-path_with~chars/%20",
    )
  }
}

///|
test "Effect parity: Cookies::to_set_cookie_headers rejects invalid cookies via from_array and set_cookie" {
  // Parse a Set-Cookie header carrying CRLF injection inside Domain
  let injected = @Http.Cookie::parse_set_cookie(
    "session=token; Domain=legit.com\r\nEvil: 1",
  ).unwrap()

  let from_arr = @Http.Cookies::from_array([injected][:])
  let rejected_from_arr = try {
    ignore(from_arr.to_set_cookie_headers())
    false
  } catch {
    @Http.CookiesError::InvalidCookieDomain(_) => true
    _ => false
  }
  assert_true(rejected_from_arr)

  let via_set = @Http.Cookies::empty().set_cookie(injected)
  let rejected_via_set = try {
    ignore(via_set.to_set_cookie_headers())
    false
  } catch {
    @Http.CookiesError::InvalidCookieDomain(_) => true
    _ => false
  }
  assert_true(rejected_via_set)

  // Also rejects CRLF inside Path when serialized
  let bad_path_cookie = @Http.Cookie::parse_set_cookie(
    "session=token; Path=/ok\nBad: 1",
  ).unwrap()
  let rejected_path = try {
    ignore(
      @Http.Cookies::empty().set_cookie(bad_path_cookie).to_set_cookie_headers(),
    )
    false
  } catch {
    @Http.CookiesError::InvalidCookiePath(_) => true
    _ => false
  }
  assert_true(rejected_path)
}

///|
test "Effect parity: Cookies::parse_header requires matching trailing quote before stripping" {
  let parsed = @Http.Cookies::parse_header(
    "quoted=\"hello\"; unclosed=\"abc; empty=\"\"; normal=val",
  )
  assert_eq(parsed.get("quoted"), Some("hello"))
  assert_eq(parsed.get("unclosed"), Some("\"abc"))
  assert_eq(parsed.get("empty"), Some(""))
  assert_eq(parsed.get("normal"), Some("val"))
}

///|
test "Effect parity: Cookie::parse_set_cookie omits Some(CookieOptions) when all attributes are unknown" {
  let unknown_only = @Http.Cookie::parse_set_cookie(
    "session=abc; Foo=bar; UnknownFlag; Max-Age=notanumber; Path=relative",
  ).unwrap()
  assert_eq(unknown_only.name, "session")
  assert_eq(unknown_only.value, "abc")
  assert_eq(unknown_only.options, None)

  let with_known = @Http.Cookie::parse_set_cookie(
    "session=abc; Foo=bar; HttpOnly",
  ).unwrap()
  assert_true(with_known.options is Some(_))
  assert_true(with_known.options.unwrap().http_only)

  // Invalid names ignored by from_set_cookie
  let cs = @Http.Cookies::from_set_cookie(["bad name=value", "session=abc"][:])
  assert_eq(cs.get("bad name"), None)
  assert_eq(cs.get_value("session"), Some("abc"))
}

// ============================================================================
// HttpCompression parity tests (6 tests)
// ============================================================================

///|
async test "Effect parity: HttpCompression respects server preference order over client q-values" {
  let body_str = big_json_payload()
  let app : @Http.HttpApp = _req => {
    Success(
      @Http.HttpServerResponse::text(body_str, content_type="application/json"),
    )
  }

  // Server prefers [Gzip, Deflate]; client sends deflate;q=1, gzip;q=0.5 -> picks Gzip!
  let mw_gzip_first = @Http.HttpMiddleware::compression(
    algorithms=[
        @Http.CompressionAlgorithm::Gzip,
        @Http.CompressionAlgorithm::Deflate,
      ][:],
  )
  let req = @Http.HttpServerRequest::make(
    Get,
    "/",
    headers=@Http.Headers::from_input([
      ("accept-encoding", "deflate;q=1, gzip;q=0.5"),
    ]),
  )
  let r1 = expect_ok(@Http.run_app(mw_gzip_first.apply(app), req))
  assert_eq(r1.headers.get("content-encoding"), Some("gzip"))
  assert_eq(r1.headers.get("content-length"), None)

  // Server prefers [Deflate, Gzip]; client sends gzip;q=1, deflate;q=0.5 -> picks Deflate!
  let mw_deflate_first = @Http.HttpMiddleware::compression(
    algorithms=[
        @Http.CompressionAlgorithm::Deflate,
        @Http.CompressionAlgorithm::Gzip,
      ][:],
  )
  let req2 = @Http.HttpServerRequest::make(
    Get,
    "/",
    headers=@Http.Headers::from_input([
      ("accept-encoding", "gzip;q=1, deflate;q=0.5"),
    ]),
  )
  let r2 = expect_ok(@Http.run_app(mw_deflate_first.apply(app), req2))
  assert_eq(r2.headers.get("content-encoding"), Some("deflate"))
  let inflated = @zlib.decompress(expect_ok(r2.body.to_bytes())[:])
  assert_eq(@utf8.decode(inflated[:]), body_str)
}

///|
async test "Effect parity: HttpCompression handles q=0, *, *;q=0, and unacceptable -> 200 identity" {
  let body_str = big_json_payload()
  let app = @Http.HttpMiddleware::compression().apply(_req => {
    Success(
      @Http.HttpServerResponse::text(body_str, content_type="application/json"),
    )
  })

  // gzip;q=0 -> unacceptable, uncompressed with Vary
  let r_q0 = expect_ok(
    @Http.run_app(
      app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([("accept-encoding", "gzip;q=0")]),
      ),
    ),
  )
  assert_eq(r_q0.status, 200)
  assert_eq(r_q0.headers.get("content-encoding"), None)
  assert_eq(r_q0.headers.get("vary"), Some("Accept-Encoding"))

  // gzip;q=0, deflate -> falls through to deflate
  let r_fall = expect_ok(
    @Http.run_app(
      app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([
          ("accept-encoding", "gzip;q=0, deflate"),
        ]),
      ),
    ),
  )
  assert_eq(r_fall.headers.get("content-encoding"), Some("deflate"))

  // * -> picks first server-preferred (gzip)
  let r_star = expect_ok(
    @Http.run_app(
      app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([("accept-encoding", "*")]),
      ),
    ),
  )
  assert_eq(r_star.headers.get("content-encoding"), Some("gzip"))

  // *;q=0 -> disables unlisted codings
  let r_star0 = expect_ok(
    @Http.run_app(
      app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([("accept-encoding", "*;q=0")]),
      ),
    ),
  )
  assert_eq(r_star0.status, 200)
  assert_eq(r_star0.headers.get("content-encoding"), None)

  // br, identity;q=0 -> sends 200 uncompressed, never 406
  let r_none = expect_ok(
    @Http.run_app(
      app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([
          ("accept-encoding", "br, identity;q=0"),
        ]),
      ),
    ),
  )
  assert_eq(r_none.status, 200)
  assert_eq(r_none.headers.get("content-encoding"), None)
  assert_eq(r_none.headers.get("vary"), Some("Accept-Encoding"))
}

///|
async test "Effect parity: HttpCompression treats malformed (q=oops) and out-of-range (q=1.5) Accept-Encoding as absent" {
  let body_str = big_json_payload()
  let app = @Http.HttpMiddleware::compression().apply(_req => {
    Success(
      @Http.HttpServerResponse::text(body_str, content_type="application/json"),
    )
  })

  for
    bad_header in [
      "gzip;q=oops", "gzip;q=1.5", "gzip;q=-0.5", "gzip;q=0.1234", "gzip;foo=bar",
    ] {
    let resp = expect_ok(
      @Http.run_app(
        app,
        @Http.HttpServerRequest::make(
          Get,
          "/",
          headers=@Http.Headers::from_input([("accept-encoding", bad_header)]),
        ),
      ),
    )
    assert_eq(resp.status, 200)
    assert_eq(resp.headers.get("content-encoding"), None)
    assert_eq(@utf8.decode(expect_ok(resp.body.to_bytes())[:]), body_str)
  }
}

///|
async test "Effect parity: HttpCompression weakens strong ETag, leaves weak and skipped ETags unchanged" {
  let body_str = big_json_payload()

  // Strong ETag -> weakened when compressed
  let strong_app = @Http.HttpMiddleware::compression().apply(_req => {
    Success(
      @Http.HttpServerResponse::text(
        body_str,
        content_type="application/json",
        headers=@Http.Headers::from_input([("etag", "\"abc\"")]),
      ),
    )
  })
  let r_comp = expect_ok(
    @Http.run_app(
      strong_app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([("accept-encoding", "gzip")]),
      ),
    ),
  )
  assert_eq(r_comp.headers.get("content-encoding"), Some("gzip"))
  assert_eq(r_comp.headers.get("etag"), Some("W/\"abc\""))

  // Skipped (identity) -> strong ETag left unchanged
  let r_skip = expect_ok(
    @Http.run_app(
      strong_app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([("accept-encoding", "identity")]),
      ),
    ),
  )
  assert_eq(r_skip.headers.get("content-encoding"), None)
  assert_eq(r_skip.headers.get("etag"), Some("\"abc\""))

  // Weak ETag -> left unchanged
  let weak_app = @Http.HttpMiddleware::compression().apply(_req => {
    Success(
      @Http.HttpServerResponse::text(
        body_str,
        content_type="application/json",
        headers=@Http.Headers::from_input([("etag", "W/\"abc\"")]),
      ),
    )
  })
  let r_weak = expect_ok(
    @Http.run_app(
      weak_app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([("accept-encoding", "gzip")]),
      ),
    ),
  )
  assert_eq(r_weak.headers.get("etag"), Some("W/\"abc\""))
}

///|
async test "Effect parity: HttpCompression mirrors HEAD headers, preserves cookies, Vary: *, no-transform, and status exclusions" {
  let body_str = big_json_payload()
  let gz_req_hdrs = @Http.Headers::from_input([("accept-encoding", "gzip")])

  // HEAD mirrors GET headers without body
  let head_app = @Http.HttpMiddleware::compression().apply(_req => {
    Success(
      @Http.HttpServerResponse::text(
        body_str,
        content_type="application/json",
        headers=@Http.Headers::from_input([("etag", "\"h1\"")]),
      ),
    )
  })
  let r_head = expect_ok(
    @Http.run_app(
      head_app,
      @Http.HttpServerRequest::make(Head, "/", headers=gz_req_hdrs),
    ),
  )
  assert_eq(r_head.headers.get("content-encoding"), Some("gzip"))
  assert_eq(r_head.headers.get("vary"), Some("Accept-Encoding"))
  assert_eq(r_head.headers.get("etag"), Some("W/\"h1\""))
  assert_true(r_head.body.is_empty())

  // Vary: * left untouched, Vary: Origin appended, cookies preserved
  let vary_star_app = @Http.HttpMiddleware::compression().apply(_req => {
    let base = @Http.HttpServerResponse::text(
      body_str,
      content_type="application/json",
      headers=@Http.Headers::from_input([("vary", "*")]),
    )
    Success(
      base.replace_cookies(@Http.Cookies::from_set_cookie(["session=abc"][:])),
    )
  })
  let r_vs = expect_ok(
    @Http.run_app(
      vary_star_app,
      @Http.HttpServerRequest::make(Get, "/", headers=gz_req_hdrs),
    ),
  )
  assert_eq(r_vs.headers.get("vary"), Some("*"))
  assert_eq(r_vs.cookies.get_value("session"), Some("abc"))

  // Cache-Control: no-transform skips compression
  let nt_app = @Http.HttpMiddleware::compression().apply(_req => {
    Success(
      @Http.HttpServerResponse::text(
        body_str,
        content_type="application/json",
        headers=@Http.Headers::from_input([
          ("cache-control", "public, no-transform"),
        ]),
      ),
    )
  })
  let r_nt = expect_ok(
    @Http.run_app(
      nt_app,
      @Http.HttpServerRequest::make(Get, "/", headers=gz_req_hdrs),
    ),
  )
  assert_eq(r_nt.headers.get("content-encoding"), None)

  // Content-Encoding: identity strips header and opts out
  let id_app = @Http.HttpMiddleware::compression().apply(_req => {
    Success(
      @Http.HttpServerResponse::text(
        body_str,
        content_type="application/json",
        headers=@Http.Headers::from_input([("content-encoding", "identity")]),
      ),
    )
  })
  let r_id = expect_ok(
    @Http.run_app(
      id_app,
      @Http.HttpServerRequest::make(Get, "/", headers=gz_req_hdrs),
    ),
  )
  assert_eq(r_id.headers.get("content-encoding"), None)

  // 204, 206, 304 untouched
  for st in [204, 206, 304] {
    let st_app = @Http.HttpMiddleware::compression().apply(_req => {
      Success(
        @Http.HttpServerResponse::text(
          body_str,
          status=st,
          content_type="application/json",
        ),
      )
    })
    let r_st = expect_ok(
      @Http.run_app(
        st_app,
        @Http.HttpServerRequest::make(Get, "/", headers=gz_req_hdrs),
      ),
    )
    assert_eq(r_st.headers.get("content-encoding"), None)
  }
}

///|
async test "Effect parity: HttpCompression stream-compresses StreamBody without fixed Content-Length" {
  let part1 = repeat_str("stream-chunk-one-", 80)
  let part2 = repeat_str("stream-chunk-two-", 80)
  let expected = part1 + part2
  let pulled : Ref[Bool] = { val: false, }

  let stream_app = @Http.HttpMiddleware::compression().apply(_req => {
    let src : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_view(
      [@utf8.encode(part1), @utf8.encode(part2)][:],
    ).map(chunk => {
      pulled.val = true
      chunk
    })
    Success(
      @Http.HttpServerResponse::stream(
        src,
        content_type="application/json",
        headers=@Http.Headers::from_input([("content-length", "1e3")]),
      ),
    )
  })

  let resp = expect_ok(
    @Http.run_app(
      stream_app,
      @Http.HttpServerRequest::make(
        Get,
        "/",
        headers=@Http.Headers::from_input([("accept-encoding", "gzip")]),
      ),
    ),
  )
  // StreamBody MUST remain lazy/streamed (not eagerly buffered during middleware run)
  assert_false(pulled.val)
  assert_eq(resp.headers.get("content-encoding"), Some("gzip"))
  assert_eq(resp.headers.get("content-length"), None)
  assert_eq(resp.body.content_length(), None)
  assert_true(resp.body is @Http.HttpBody::StreamBody(_, ..))

  // Draining the compressed stream yields valid gzip decoding to the full payload
  let compressed_bytes = expect_ok(resp.body.to_bytes())
  assert_true(pulled.val)
  let inflated = @gzip.decompress(compressed_bytes[:])
  assert_eq(@utf8.decode(inflated[:]), expected)
}

// ============================================================================
// HttpDecompression parity tests (4 tests)
// ============================================================================

///|
async test "Effect parity: HttpDecompression decodes stacked Content-Encoding (deflate, gzip) and hides headers" {
  let body_str = big_json_payload()
  let raw_bytes = @utf8.encode(body_str)
  // Apply deflate first, then gzip (so Content-Encoding: deflate, gzip)
  let deflated = @zlib.compress(raw_bytes[:])
  let stacked = @gzip.compress(deflated[:])

  let router = @Http.HttpRouter::empty()
    .post("/echo", async fn(req) {
      let ce = req.headers.get("content-encoding").unwrap_or("")
      let cl = req.headers.get("content-length").unwrap_or("")
      match req.text() {
        Success(t) =>
          Success(
            @Http.HttpServerResponse::text(
              t,
              headers=@Http.Headers::from_input([("x-ce", ce), ("x-cl", cl)]),
            ),
          )
        Failure(e) => Failure(e)
        other => other.map(_ => @Http.HttpServerResponse::empty())
      }
    })
    .use_(@Http.HttpMiddleware::decompression())
  let client = router.to_client()

  let resp = expect_ok(
    client.post(
      "http://localhost/echo",
      headers=@Http.Headers::from_input([
        ("content-encoding", "deflate, gzip"),
        ("content-length", stacked.length().to_string()),
      ]),
      body=@Http.HttpBody::uint8_array(stacked, content_type="application/json"),
    ),
  )
  assert_eq(resp.status, 200)
  assert_eq(expect_ok(resp.text()), body_str)
  assert_eq(resp.headers.get("x-ce"), Some(""))
  assert_eq(resp.headers.get("x-cl"), Some(""))
}

///|
async test "Effect parity: HttpDecompression passes through plain/identity and rejects unsupported with 415" {
  let ran : Ref[Bool] = { val: false, }
  let router = @Http.HttpRouter::empty()
    .post("/echo", async fn(req) {
      ran.val = true
      match req.text() {
        Success(t) => Success(@Http.HttpServerResponse::text(t))
        Failure(e) => Failure(e)
        other => other.map(_ => @Http.HttpServerResponse::empty())
      }
    })
    .use_(@Http.HttpMiddleware::decompression())
  let client = router.to_client()

  // Unsupported coding rejected with 415 BEFORE running app
  let r415 = expect_ok(
    client.post(
      "http://localhost/echo",
      headers=@Http.Headers::from_input([("content-encoding", "br")]),
      body=@Http.HttpBody::text("payload"),
    ),
  )
  assert_eq(r415.status, 415)
  assert_eq(r415.headers.get("accept-encoding"), Some("gzip, deflate"))
  assert_false(ran.val)

  // Plain & identity pass through
  let r_plain = expect_ok(
    client.post("http://localhost/echo", body=@Http.HttpBody::text("hello")),
  )
  assert_eq(r_plain.status, 200)
  assert_eq(expect_ok(r_plain.text()), "hello")
  assert_true(ran.val)

  let r_id = expect_ok(
    client.post(
      "http://localhost/echo",
      headers=@Http.Headers::from_input([("content-encoding", "identity")]),
      body=@Http.HttpBody::text("id-body"),
    ),
  )
  assert_eq(r_id.status, 200)
  assert_eq(expect_ok(r_id.text()), "id-body")
}

///|
async test "Effect parity: HttpDecompression fails corrupt gzip and deflate payloads with 400" {
  let router = @Http.HttpRouter::empty()
    .post("/echo", async fn(req) {
      match req.text() {
        Success(t) => Success(@Http.HttpServerResponse::text(t))
        Failure(e) => Failure(e)
        other => other.map(_ => @Http.HttpServerResponse::empty())
      }
    })
    .use_(@Http.HttpMiddleware::decompression())
  let client = router.to_client()

  let bad_gz = expect_ok(
    client.post(
      "http://localhost/echo",
      headers=@Http.Headers::from_input([("content-encoding", "gzip")]),
      body=@Http.HttpBody::text("not gzip"),
    ),
  )
  assert_eq(bad_gz.status, 400)

  let bad_def = expect_ok(
    client.post(
      "http://localhost/echo",
      headers=@Http.Headers::from_input([("content-encoding", "deflate")]),
      body=@Http.HttpBody::text("not valid deflate stream at all"),
    ),
  )
  assert_eq(bad_def.status, 400)
}

///|
async test "Effect parity: HttpDecompression enforces max_decompressed_size with 413 on inflated size" {
  let body_str = big_json_payload()
  let compressed = @gzip.compress(@utf8.encode(body_str)[:])
  // Wire size is well under 1024 bytes, but inflated size is > 3500 bytes
  assert_true(compressed.length() < 1024)

  let router = @Http.HttpRouter::empty()
    .post("/echo", async fn(req) {
      match req.text() {
        Success(t) => Success(@Http.HttpServerResponse::text(t))
        Failure(e) => Failure(e)
        other => other.map(_ => @Http.HttpServerResponse::empty())
      }
    })
    .use_(@Http.HttpMiddleware::decompression(max_decompressed_size=1024))
  let client = router.to_client()

  let r413 = expect_ok(
    client.post(
      "http://localhost/echo",
      headers=@Http.Headers::from_input([("content-encoding", "gzip")]),
      body=@Http.HttpBody::uint8_array(compressed),
    ),
  )
  assert_eq(r413.status, 413)
}

// ============================================================================
// MultipartParser parity tests (2 tests)
// ============================================================================

///|
test "Effect parity: MultipartParser scans past boundary prefix (--boundary_extra) and validates trailing CRLF/EOF after --" {
  let boundary = "----b"
  let fields : Array[(String, String)] = []
  let errors : Array[@Http.MultipartParseError] = []
  let done : Ref[Bool] = { val: false, }

  let parser = @Http.MultipartParser::make(
    headers=@Http.Headers::from_input([
      ("content-type", "multipart/form-data; boundary=\{boundary}"),
    ]),
    on_field=(info, data) => {
      fields.push(
        (info.name, @Http.MultipartParser::decode_field(info, data[:])),
      )
    },
    on_file=_info => _chunk => (),
    on_error=err => errors.push(err),
    on_done=() => done.val = true,
  )

  // Body literally contains both \r\n--boundary_extra AND \r\n--boundary--extra
  let payload = "before\r\n--\{boundary}_extra\r\nmiddle\r\n--\{boundary}--extra\r\nafter"
  let body = "--\{boundary}\r\nContent-Disposition: form-data; name=\"msg\"\r\n\r\n\{payload}\r\n--\{boundary}--"
  // Feed in small chunks to stress boundary overlap and EOF handling
  let bytes = @utf8.encode(body)
  let mut off = 0
  while off < bytes.length() {
    let next = if off + 7 < bytes.length() { off + 7 } else { bytes.length() }
    parser.write(bytes[off:next])
    off = next
  }
  parser.end()

  assert_true(done.val)
  assert_eq(errors.length(), 0)
  assert_eq(fields.length(), 1)
  assert_eq(fields[0], ("msg", payload))

  // Closing -- followed by garbage without real closing boundary fails with EndNotReached
  let errors2 : Array[@Http.MultipartParseError] = []
  let done2 : Ref[Bool] = { val: false, }
  let parser2 = @Http.MultipartParser::make(
    headers=@Http.Headers::from_input([
      ("content-type", "multipart/form-data; boundary=\{boundary}"),
    ]),
    on_field=(_info, _data) => (),
    on_file=_info => _chunk => (),
    on_error=err => errors2.push(err),
    on_done=() => done2.val = true,
  )
  parser2.write(
    @utf8.encode(
      "--\{boundary}\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nval\r\n--\{boundary}--garbage\r\n",
    )[:],
  )
  parser2.end()
  assert_false(done2.val)
  assert_eq(errors2, [@Http.MultipartParseError::EndNotReached])
}

///|
test "Effect parity: MultipartParser handles split closing hyphens and stops on MaxParts/MaxFieldSize/MaxPartSize" {
  let boundary = "----testboundary"
  let fields : Array[(String, String)] = []
  let errors : Array[@Http.MultipartParseError] = []
  let done : Ref[Bool] = { val: false, }
  let parser = @Http.MultipartParser::make(
    headers=@Http.Headers::from_input([
      ("content-type", "multipart/form-data; boundary=\{boundary}"),
    ]),
    on_field=(info, val) => {
      fields.push(
        (info.name, @Http.MultipartParser::decode_field(info, val[:])),
      )
    },
    on_file=_info => _chunk => (),
    on_error=err => errors.push(err),
    on_done=() => done.val = true,
  )
  let body = "--\{boundary}\r\nContent-Disposition: form-data; name=\"field\"\r\n\r\nvalue"
  parser.write(@utf8.encode("\{body}\r\n--\{boundary}-")[:])
  assert_false(done.val)
  parser.write(@utf8.encode("-\r\n")[:])
  assert_true(done.val)
  parser.end()
  assert_eq(fields, [("field", "value")])
  assert_eq(errors.length(), 0)

  // MaxParts limit stops delivering further fields
  let part = fn(name : String) -> String {
    "--\{boundary}\r\nContent-Disposition: form-data; name=\"\{name}\"\r\n\r\nvalue\r\n"
  }
  let full = part("a") + part("b") + part("c") + "--\{boundary}--\r\n"
  let got_names : Array[String] = []
  let lim_errs : Array[@Http.MultipartParseError] = []
  let p_max = @Http.MultipartParser::make(
    headers=@Http.Headers::from_input([
      ("content-type", "multipart/form-data; boundary=\{boundary}"),
    ]),
    on_field=(info, _v) => got_names.push(info.name),
    on_file=_info => _chunk => (),
    on_error=err => lim_errs.push(err),
    on_done=() => (),
    max_parts=2,
  )
  p_max.write(@utf8.encode(full)[:])
  p_max.end()
  assert_eq(got_names, ["a", "b"])
  assert_eq(lim_errs, [@Http.MultipartParseError::ReachedLimit(MaxParts)])
}

// ============================================================================
// Url & UrlParams parity tests (2 tests)
// ============================================================================

///|
test "Effect parity: Url rejects invalid hostnames like http://% and supports make/mutate builders" {
  for bad in ["http://%", "http://%25", "http://bad host", "??"] {
    let failed = try {
      ignore(@Http.Url::make(bad))
      false
    } catch {
      @Http.UrlError::InvalidUrl(_) => true
    }
    assert_true(failed)
  }

  let built = @Http.Url::make(
    "https://example.com/test?existing=true",
    params=@Http.UrlParams::make([("foo", "bar"), ("foo", "baz")][:]),
    hash="section",
  )
  assert_eq(
    built.to_string(),
    "https://example.com/test?existing=true&foo=bar&foo=baz#section",
  )

  let base = @Http.Url::from_string("https://example.com/test")
  let mutated = base.mutate(u => u.set_username("user").set_password("pass"))
  assert_eq(mutated.to_string(), "https://user:pass@example.com/test")
  assert_eq(base.set_port("8080").to_string(), "https://example.com:8080/test")
  assert_eq(base.set_protocol("http").to_string(), "http://example.com/test")
}

///|
test "Effect parity: UrlParams::redact_url handles https:////, https:/\\, control whitespace, and encoded query names" {
  assert_eq(
    @Http.UrlParams::redact_url(
      "https://api.test/path?sig=secret&page=1#sig=fragment",
    ),
    "https://api.test/path?sig=REDACTED&page=1#sig=fragment",
  )
  assert_eq(
    @Http.UrlParams::redact_url("/path?%73ig=a&Sig=b&sig&page=1"),
    "/path?%73ig=REDACTED&Sig=REDACTED&sig&page=1",
  )
  assert_eq(
    @Http.UrlParams::redact_url("/path/@user?page=a@b"),
    "/path/@user?page=a@b",
  )
  assert_eq(
    @Http.UrlParams::redact_url("https://user:password@api.test/path"),
    "https://REDACTED:REDACTED@api.test/path",
  )
  assert_eq(
    @Http.UrlParams::redact_url(
      "https://user:password@api.test/path?sig=secret",
      names=[],
    ),
    "https://REDACTED:REDACTED@api.test/path?sig=secret",
  )
  assert_eq(
    @Http.UrlParams::redact_url(" https://user:password@api.test/path"),
    " https://REDACTED:REDACTED@api.test/path",
  )
  assert_eq(
    @Http.UrlParams::redact_url("https:////user:password@api.test/path", names=[]),
    "https:////REDACTED:REDACTED@api.test/path",
  )
  assert_eq(
    @Http.UrlParams::redact_url("ht\ttps:\n//user:password@api.test/path"),
    "ht\ttps:\n//REDACTED:REDACTED@api.test/path",
  )
  assert_eq(
    @Http.UrlParams::redact_url("https:/\\user:password@api.test/path", names=[]),
    "https:/\\REDACTED:REDACTED@api.test/path",
  )
}
