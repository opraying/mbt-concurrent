///|
let cf_test_p256_private_jwk : String =
  #|{"kty":"EC","crv":"P-256","x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU","y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0","d":"jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI","alg":"ES256","use":"sig","kid":"cf-k1"}

///|
let cf_test_p256_public_jwk : String =
  #|{"kty":"EC","crv":"P-256","x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU","y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0","alg":"ES256","use":"sig","kid":"cf-k1"}

///|
fn cf_test_sign_es256(claims : Json, kid~ : String = "cf-k1") -> String {
  let priv_text = cf_test_p256_private_jwk.replace(
    old="\"kid\":\"cf-k1\"",
    new="\"kid\":\"" + kid + "\"",
  )
  let jwk = match @Jose.Jwk::parse(priv_text) {
    Success(k) => k
    _ => abort("failed to parse test JWK")
  }
  let key = match
    @Jose.Jwk::import_private(@Config.Redacted::make(jwk), ES256) {
    Success(k) => k
    _ => abort("failed to import test JWK")
  }
  match @Jose.Jwt::sign(@Schema.Schema::json(), claims, key) {
    Success(tok) => tok.value()
    _ => abort("failed to sign test JWT")
  }
}

///|
fn cf_test_jwks(kids : Array[String]) -> String {
  let items = kids.map(kid => {
    cf_test_p256_public_jwk.replace(
      old="\"kid\":\"cf-k1\"",
      new="\"kid\":\"" + kid + "\"",
    )
  })
  "{\"keys\":[" + items.join(",") + "]}"
}

///|
fn cf_test_clock(start_ms : Int64) -> @Concurrent.Clock {
  @Concurrent.Clock::fake(start_ms~)
}

///|
async test "CfAccess::verify_jwt enforces Exp by default and supports clock_tolerance and max_token_age" {
  let now_sec : Double = 1_700_000_000.0
  let clock = cf_test_clock(1_700_000_000_000L)
  let jwks = cf_test_jwks(["cf-k1"])
  // Token missing exp is rejected by default
  let no_exp = cf_test_sign_es256({
    "iss": "https://team.cloudflareaccess.com",
    "aud": ["app-aud"],
    "sub": "u1",
    "email": "alice@example.test",
  })
  match
    @PlatformCloudflare.CfAccess::verify_jwt(
      no_exp,
      jwks,
      expected_issuer="https://team.cloudflareaccess.com",
      expected_audience="app-aud",
      clock~,
    ) {
    Failure(@PlatformCloudflare.JwtError(_)) => ()
    other =>
      fail("expected missing exp rejection, got: " + Show::to_string(other))
  }
  // Explicitly overriding required_claims=[] permits missing exp
  match
    @PlatformCloudflare.CfAccess::verify_jwt(
      no_exp,
      jwks,
      expected_issuer="https://team.cloudflareaccess.com",
      expected_audience="app-aud",
      clock~,
      required_claims=[],
    ) {
    Success(p) => assert_eq(p.email, "alice@example.test")
    other =>
      fail(
        "expected success with required_claims=[], got: " +
        Show::to_string(other),
      )
  }
  // Expired by 5s: rejected with default 0s tolerance, accepted with 10s clock_tolerance
  let slightly_expired = cf_test_sign_es256({
    "iss": "https://team.cloudflareaccess.com",
    "aud": ["app-aud"],
    "sub": "u1",
    "email": "alice@example.test",
    "exp": now_sec - 5.0,
    "iat": now_sec - 120.0,
  })
  match
    @PlatformCloudflare.CfAccess::verify_jwt(
      slightly_expired,
      jwks,
      expected_issuer="https://team.cloudflareaccess.com",
      expected_audience="app-aud",
      clock~,
    ) {
    Failure(@PlatformCloudflare.JwtError(_)) => ()
    other => fail("expected expired rejection, got: " + Show::to_string(other))
  }
  match
    @PlatformCloudflare.CfAccess::verify_jwt(
      slightly_expired,
      jwks,
      expected_issuer="https://team.cloudflareaccess.com",
      expected_audience="app-aud",
      clock~,
      clock_tolerance=@Concurrent.Duration::seconds(10L),
    ) {
    Success(p) => assert_eq(p.email, "alice@example.test")
    other =>
      fail("expected tolerance acceptance, got: " + Show::to_string(other))
  }
  // max_token_age rejects token whose iat is older than allowed
  let valid_exp_old_iat = cf_test_sign_es256({
    "iss": "https://team.cloudflareaccess.com",
    "aud": ["app-aud"],
    "sub": "u1",
    "email": "alice@example.test",
    "exp": now_sec + 3600.0,
    "iat": now_sec - 600.0,
  })
  match
    @PlatformCloudflare.CfAccess::verify_jwt(
      valid_exp_old_iat,
      jwks,
      expected_issuer="https://team.cloudflareaccess.com",
      expected_audience="app-aud",
      clock~,
      max_token_age=@Concurrent.Duration::seconds(60L),
    ) {
    Failure(@PlatformCloudflare.JwtError(_)) => ()
    other =>
      fail("expected max_token_age rejection, got: " + Show::to_string(other))
  }
}

///|
async test "CfAccess::verify_request enforces HTTPS-only URL, strict 200, and no redirects" {
  let now_sec : Double = 1_700_000_000.0
  let clock = cf_test_clock(1_700_000_000_000L)
  let tok = cf_test_sign_es256({
    "iss": "https://team.cloudflareaccess.com",
    "aud": ["app-aud"],
    "sub": "u1",
    "email": "alice@example.test",
    "exp": now_sec + 3600.0,
  })
  let headers = @Http.Headers::from_input([("cf-access-jwt-assertion", tok)])
  let jwks = cf_test_jwks(["cf-k1"])
  let fetch_calls : Ref[Int32] = { val: 0, }
  let ok_client = @Http.HttpClient::make((req, _scope) => {
    fetch_calls.val += 1
    Success(
      @Http.HttpClientResponse::make(req, 200, body=@Http.HttpBody::text(jwks)),
    )
  })
  // Reject http://, credentials, and fragments without issuing any HTTP request
  for
    bad_url in [
      "http://team.cloudflareaccess.com/cdn-cgi/access/certs", "https://user:pass@team.cloudflareaccess.com/cdn-cgi/access/certs",
      "https://team.cloudflareaccess.com/cdn-cgi/access/certs#frag",
    ] {
    let cfg = @PlatformCloudflare.CfAccessConfig::make(
      expected_issuer="https://team.cloudflareaccess.com",
      expected_audience="app-aud",
      jwks_url=bad_url,
    )
    match
      @PlatformCloudflare.CfAccess::verify_request(
        headers,
        cfg,
        http_client=ok_client,
        clock~,
      ) {
      Failure(@PlatformCloudflare.JwtError(message~)) =>
        assert_true(message.contains("HTTPS"))
      other =>
        fail(
          "expected HTTPS URL error for " +
          bad_url +
          ", got: " +
          Show::to_string(other),
        )
    }
  }
  assert_eq(fetch_calls.val, 0)
  // Strict HTTP 200: 201 is rejected
  let status_201_client = @Http.HttpClient::make((req, _scope) => {
    Success(
      @Http.HttpClientResponse::make(req, 201, body=@Http.HttpBody::text(jwks)),
    )
  })
  let cfg_201 = @PlatformCloudflare.CfAccessConfig::make(
    expected_issuer="https://team.cloudflareaccess.com",
    expected_audience="app-aud",
    jwks_url="https://team.cloudflareaccess.com/cdn-cgi/access/certs",
  )
  match
    @PlatformCloudflare.CfAccess::verify_request(
      headers,
      cfg_201,
      http_client=status_201_client,
      clock~,
    ) {
    Failure(@PlatformCloudflare.JwtError(message~)) =>
      assert_true(message.contains("201"))
    other => fail("expected HTTP 201 rejection, got: " + Show::to_string(other))
  }
  // Redirect detection: response.request.url != configured url is rejected
  let redirect_client = @Http.HttpClient::make((_req, _scope) => {
    let other_req = @Http.HttpClientRequest::get("https://evil.example/certs")
    Success(
      @Http.HttpClientResponse::make(
        other_req,
        200,
        body=@Http.HttpBody::text(jwks),
      ),
    )
  })
  match
    @PlatformCloudflare.CfAccess::verify_request(
      headers,
      cfg_201,
      http_client=redirect_client,
      clock~,
    ) {
    Failure(@PlatformCloudflare.JwtError(message~)) =>
      assert_true(message.contains("another URL"))
    other => fail("expected redirect rejection, got: " + Show::to_string(other))
  }
}

///|
async test "CfAccess::verify_request enforces streaming body cap and max_keys" {
  let now_sec : Double = 1_700_000_000.0
  let clock = cf_test_clock(1_700_000_000_000L)
  let tok = cf_test_sign_es256({
    "iss": "https://team.cloudflareaccess.com",
    "aud": ["app-aud"],
    "sub": "u1",
    "email": "alice@example.test",
    "exp": now_sec + 3600.0,
  })
  let headers = @Http.Headers::from_input([("cf-access-jwt-assertion", tok)])
  // Streaming body cap: stops pulling chunks once max_response_bytes is exceeded
  let pulled : Ref[Int32] = { val: 0, }
  let big_client = @Http.HttpClient::make((req, _scope) => {
    let s : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::unfold_async(
      0,
      (i : Int32) => {
        pulled.val += 1
        if i >= 100 {
          @Concurrent.Outcome::Success(None)
        } else {
          @Concurrent.Outcome::Success(Some((Bytes::make(64, b'a'), i + 1)))
        }
      },
    )
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        body=@Http.HttpBody::stream(s, content_type="application/json"),
      ),
    )
  })
  let cfg_small = @PlatformCloudflare.CfAccessConfig::make(
    expected_issuer="https://team.cloudflareaccess.com",
    expected_audience="app-aud",
    jwks_url="https://team.cloudflareaccess.com/cdn-cgi/access/certs",
    max_response_bytes=100,
  )
  match
    @PlatformCloudflare.CfAccess::verify_request(
      headers,
      cfg_small,
      http_client=big_client,
      clock~,
    ) {
    Failure(@PlatformCloudflare.JwtError(message~)) =>
      assert_true(message.contains("exceeds 100 bytes"))
    other =>
      fail("expected oversized JWKS rejection, got: " + Show::to_string(other))
  }
  assert_true(pulled.val < 10)
  // max_keys cap
  let three_keys = cf_test_jwks(["cf-k1", "cf-k2", "cf-k3"])
  let keys_client = @Http.HttpClient::make((req, _scope) => {
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        body=@Http.HttpBody::text(three_keys),
      ),
    )
  })
  let cfg_max_keys = @PlatformCloudflare.CfAccessConfig::make(
    expected_issuer="https://team.cloudflareaccess.com",
    expected_audience="app-aud",
    jwks_url="https://team.cloudflareaccess.com/cdn-cgi/access/certs",
    max_keys=2,
  )
  match
    @PlatformCloudflare.CfAccess::verify_request(
      headers,
      cfg_max_keys,
      http_client=keys_client,
      clock~,
    ) {
    Failure(@PlatformCloudflare.JwtError(message~)) =>
      assert_true(message.contains("more than 2 keys"))
    other => fail("expected max_keys rejection, got: " + Show::to_string(other))
  }
}

///|
async test "CfAccess::verify_request enforces kid-miss cooldown, singleflight, and Interrupted propagation" {
  let clock = cf_test_clock(1_700_000_000_000L)
  let now_sec : Double = 1_700_000_000.0
  let unknown_tok = cf_test_sign_es256(
    {
      "iss": "https://team.cloudflareaccess.com",
      "aud": ["app-aud"],
      "sub": "u1",
      "email": "alice@example.test",
      "exp": now_sec + 3600.0,
    },
    kid="unknown-kid",
  )
  let unknown_headers = @Http.Headers::from_input([
    ("cf-access-jwt-assertion", unknown_tok),
  ])
  let jwks = cf_test_jwks(["cf-k1"])
  let fetches : Ref[Int32] = { val: 0, }
  let client = @Http.HttpClient::make((req, _scope) => {
    fetches.val += 1
    Success(
      @Http.HttpClientResponse::make(req, 200, body=@Http.HttpBody::text(jwks)),
    )
  })
  let cfg = @PlatformCloudflare.CfAccessConfig::make(
    expected_issuer="https://team.cloudflareaccess.com",
    expected_audience="app-aud",
    jwks_url="https://team.cloudflareaccess.com/cdn-cgi/access/certs",
    cooldown=@Concurrent.Duration::seconds(30L),
  )
  // Initial fetch caches JWKS in memory
  assert_true(
    @PlatformCloudflare.CfAccess::verify_request(
      unknown_headers,
      cfg,
      http_client=client,
      clock~,
    )
    is Failure(@PlatformCloudflare.JwtError(_)),
  )
  assert_eq(fetches.val, 1)
  // Subsequent unknown-kid requests within 30s cooldown do NOT trigger HTTP fetches
  clock.advance_ms(10_000L)
  assert_true(
    @PlatformCloudflare.CfAccess::verify_request(
      unknown_headers,
      cfg,
      http_client=client,
      clock~,
    )
    is Failure(@PlatformCloudflare.JwtError(_)),
  )
  assert_eq(fetches.val, 1)
  // Advancing past 30s cooldown allows another refetch
  clock.advance_ms(25_000L)
  assert_true(
    @PlatformCloudflare.CfAccess::verify_request(
      unknown_headers,
      cfg,
      http_client=client,
      clock~,
    )
    is Failure(@PlatformCloudflare.JwtError(_)),
  )
  assert_eq(fetches.val, 2)

  // Singleflight: two concurrent requests on empty KV share 1 outbound HTTP fetch
  let valid_tok = cf_test_sign_es256(
    {
      "iss": "https://team.cloudflareaccess.com",
      "aud": ["app-aud"],
      "sub": "u1",
      "email": "alice@example.test",
      "exp": now_sec + 3600.0,
    },
    kid="cf-k1",
  )
  let valid_headers = @Http.Headers::from_input([
    ("cf-access-jwt-assertion", valid_tok),
  ])
  let sf_fetches : Ref[Int32] = { val: 0, }
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let sf_client = @Http.HttpClient::make((req, _scope) => {
    sf_fetches.val += 1
    ignore(started.succeed(()))
    ignore(gate.wait())
    Success(
      @Http.HttpClientResponse::make(req, 200, body=@Http.HttpBody::text(jwks)),
    )
  })
  let sf_cfg = @PlatformCloudflare.CfAccessConfig::make(
    expected_issuer="https://team.cloudflareaccess.com",
    expected_audience="app-aud",
    jwks_url="https://team.cloudflareaccess.com/cdn-cgi/access/certs",
  )
  let r1 : Ref[
    @Concurrent.Outcome[
      @PlatformCloudflare.CfAccessPrincipal,
      @PlatformCloudflare.CfError,
    ]?,
  ] = { val: None, }
  let r2 : Ref[
    @Concurrent.Outcome[
      @PlatformCloudflare.CfAccessPrincipal,
      @PlatformCloudflare.CfError,
    ]?,
  ] = { val: None, }
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      r1.val = Some(
        @PlatformCloudflare.CfAccess::verify_request(
          valid_headers,
          sf_cfg,
          http_client=sf_client,
          clock~,
        ),
      )
    })
    ignore(started.wait())
    g.spawn_bg(() => {
      r2.val = Some(
        @PlatformCloudflare.CfAccess::verify_request(
          valid_headers,
          sf_cfg,
          http_client=sf_client,
          clock~,
        ),
      )
    })
    @async.pause()
    ignore(gate.succeed(()))
  })
  assert_eq(sf_fetches.val, 1)
  assert_true(r1.val is Some(Success(_)))
  assert_true(r2.val is Some(Success(_)))

  // Interrupted propagation: HTTP client returning Interrupted is not swallowed into JwtError
  let int_client = @Http.HttpClient::make((_req, _scope) => {
    Interrupted(@Concurrent.CancelReason::UserRequested("cancelled"))
  })
  let int_cfg = @PlatformCloudflare.CfAccessConfig::make(
    expected_issuer="https://team.cloudflareaccess.com",
    expected_audience="app-aud",
    jwks_url="https://team.cloudflareaccess.com/cdn-cgi/access/certs",
  )
  match
    @PlatformCloudflare.CfAccess::verify_request(
      valid_headers,
      int_cfg,
      http_client=int_client,
      clock~,
    ) {
    Interrupted(_) => ()
    other =>
      fail("expected Interrupted propagation, got: " + Show::to_string(other))
  }
}
