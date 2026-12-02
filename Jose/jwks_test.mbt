///|
let ec_sig : String = "{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4\",\"y\":\"4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM\",\"kid\":\"ec-1\",\"use\":\"sig\",\"alg\":\"ES256\"}"

///|
let rsa_any : String = "{\"kty\":\"RSA\",\"n\":\"0vx7agoebGcQSuuPiLJXZptN9nndrQmbXEps2aiAFbWhM78LhWx4cbbfAAtVT86zwu1RK7aPFFxuhDR1L6tSoc_BJECPebWKRXjBZCiFV4n3oknjhMstn64tZ_2W-5JsGY4Hc5n9yBXArwl93lqt7_RN5w6Cf0h4QyQ5v-65YGjQR0_FDW2QvzqY368QQMicAtaSqzs8KJZgnYb9c7d0zgdAZHzu6qMQvRL5hajrn1n91CbOpbISD08qNLyrdkt-bFTWhAI4vMQFh6WeZu0fM4lFd2NcRwr3XPksINHaQ-G_xBniIqbw0Ls1jF44-csFCur-kEgU8awapJzKnqDKgw\",\"e\":\"AQAB\",\"kid\":\"rsa-1\"}"

///|
let ed_sig : String = "{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"x\":\"11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo\",\"kid\":\"ed-1\"}"

///|
fn with_kid(text : String, kid : String) -> String {
  text.replace(old="\"kid\":\"", new="\"kid\":\"" + kid)
}

///|
fn key_set(keys : Array[String]) -> String {
  "{\"keys\":[" + keys.join(",") + "]}"
}

///|
fn selection(
  algorithm : @Jose.JwsAlgorithm,
  kid? : String,
) -> @Jose.JwkSelection {
  @Jose.JwkSelection::make(algorithm, kid?)
}

///|
fn[A] kid_of(out : @Concurrent.Outcome[@Jose.Jwk, A]) -> String {
  match out {
    Success(key) => key.kid().unwrap_or("-")
    _ => "none"
  }
}

///|
test "KeySet::select follows the algorithm family, curve, kid, alg, use and key_ops" {
  let set = ok(@Jose.KeySet::parse(key_set([ec_sig, rsa_any, ed_sig])))
  assert_eq(kid_of(set.select(selection(ES256))), "ec-1")
  assert_eq(kid_of(set.select(selection(ES256, kid="ec-1"))), "ec-1")
  assert_eq(label(set.select(selection(ES256, kid="ec-2"))), "fail:KeyNotFound")
  assert_eq(kid_of(set.select(selection(RS256))), "rsa-1")
  assert_eq(kid_of(set.select(selection(PS512))), "rsa-1")
  assert_eq(kid_of(set.select(selection(EdDSA))), "ed-1")
  // P-256 key, P-384 algorithm
  assert_eq(label(set.select(selection(ES384))), "fail:KeyNotFound")
  // symmetric algorithms never select from a key set
  assert_eq(label(set.select(selection(HS256))), "fail:KeyNotFound")
  // alg ES256 on the key: not for another algorithm of the family
  let pinned = ok(
    @Jose.KeySet::parse(
      key_set([rsa_any.replace(old="\"kid\"", new="\"alg\":\"RS512\",\"kid\"")]),
    ),
  )
  assert_eq(label(pinned.select(selection(RS256))), "fail:KeyNotFound")
  assert_eq(kid_of(pinned.select(selection(RS512))), "rsa-1")
  // use enc and key_ops without verify are excluded
  let enc = ok(
    @Jose.KeySet::parse(key_set([ec_sig.replace(old="\"sig\"", new="\"enc\"")])),
  )
  assert_eq(label(enc.select(selection(ES256))), "fail:KeyNotFound")
  let ops = ok(
    @Jose.KeySet::parse(
      key_set([
        rsa_any.replace(old="\"kid\"", new="\"key_ops\":[\"encrypt\"],\"kid\""),
      ]),
    ),
  )
  assert_eq(label(ops.select(selection(RS256))), "fail:KeyNotFound")
  // two candidates without a kid are ambiguous; the kid disambiguates
  let two = ok(@Jose.KeySet::parse(key_set([rsa_any, with_kid(rsa_any, "b-")])))
  assert_eq(label(two.select(selection(RS256))), "fail:AmbiguousKey")
  assert_eq(kid_of(two.select(selection(RS256, kid="b-rsa-1"))), "b-rsa-1")
  // keys of unknown curves are kept but never selected
  let x448 = ok(
    @Jose.KeySet::parse(key_set([ed_sig.replace(old="Ed25519", new="Ed448")])),
  )
  assert_eq(x448.keys().length(), 1)
  assert_eq(label(x448.select(selection(EdDSA))), "fail:KeyNotFound")
}

///|
test "KeySet refuses private, symmetric and malformed keys" {
  for
    text in [
      key_set(["{\"kty\":\"oct\",\"k\":\"AAAA\"}"]),
      key_set([
        ec_sig.replace(
          old="\"kid\"",
          new="\"d\":\"870MB6gfuTJ4HtUnUvYMyJpr5eUZNP4Bk43bVdj3eAE\",\"kid\"",
        ),
      ]),
      "{\"keys\":{}}",
      "{\"keys\":[1]}",
      "[]",
      "{\"keys\":[],\"keys\":[]}",
      key_set([ec_sig.replace(old="\"crv\":\"P-256\",", new="")]),
    ] {
    assert_eq(
      (text, label(@Jose.KeySet::parse(text))),
      (text, "fail:InvalidKey"),
    )
  }
}

///|
async test "Jwks local: selection errors, and asymmetric keys import" {
  let jwks = @Jose.Jwks::make_local(
    ok(@Jose.KeySet::parse(key_set([ec_sig, rsa_any]))),
  )
  assert_eq(label(jwks.resolve(selection(ES512))), "fail:KeyNotFound")
  let imported = ok(jwks.resolve(selection(ES256, kid="ec-1")))
  assert_eq(imported.algorithm(), ES256)
  assert_eq(imported.kid(), Some("ec-1"))
  assert_false(imported.can_sign())
  // verify_with_key_set checks the algorithm list before resolving anything
  let es256 = "eyJhbGciOiJFUzI1NiIsImtpZCI6ImVjLTEifQ.e30." + "A".repeat(86)
  assert_eq(
    label(@Jose.Jws::verify_with_key_set(es256, jwks, [])),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(@Jose.Jws::verify_with_key_set(es256, jwks, [HS256])),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(@Jose.Jws::verify_with_key_set(es256, jwks, [RS256])),
    "fail:AlgorithmNotAllowed",
  )
  assert_eq(
    label(@Jose.Jws::verify_with_key_set(es256, jwks, [ES256])),
    "fail:SignatureVerificationFailed",
  )
  // an HMAC token cannot be verified with a key set (algorithm confusion)
  let hs = token(@Jose.Jws::sign(b"{}", hmac_key(HS256, "A".repeat(43))))
  assert_eq(
    label(@Jose.Jws::verify_with_key_set(hs, jwks, [RS256])),
    "fail:AlgorithmNotAllowed",
  )
  // a resolve function that raises becomes a defect, not a crash
  let failing = @Jose.Jwks::make(_ => fail("boom"))
  assert_true(failing.resolve(selection(RS256)) is Defect(_))
}

///|
/// A fake JWKS endpoint.
struct Endpoint {
  mut body : String
  mut status : Int32
  mut served_url : String?
  gate : Ref[@Async.Deferred[Unit, Unit]?]
  calls : Ref[Int32]
}

///|
let jwks_url : String = "https://issuer.example/.well-known/jwks.json"

///|
fn endpoint(body : String) -> Endpoint {
  { body, status: 200, served_url: None, gate: Ref(None), calls: Ref(0), }
}

///|
fn Endpoint::client(self : Endpoint) -> @Http.HttpClient {
  @Http.HttpClient::make(async fn(req, _scope) {
    self.calls.val += 1
    if self.gate.val is Some(gate) {
      if gate.wait() is ExitFailure(_) {
        return @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
      }
    }
    let request = match self.served_url {
      Some(url) => @Http.HttpClientRequest::get(url)
      None => req
    }
    @Concurrent.Outcome::Success(
      @Http.HttpClientResponse::make(
        request,
        self.status,
        body=@Http.HttpBody::text(self.body, content_type="application/json"),
      ),
    )
  })
}

///|
fn remote(
  ep : Endpoint,
  tc : @Concurrent.TestClock,
  max_response_bytes? : Int32,
  max_keys? : Int32,
  filter? : (Map[String, Json]) -> Bool,
) -> @Jose.RemoteKeySet {
  ok(
    @Jose.RemoteKeySet::make(
      @Jose.JwksRemoteOptions::make(
        jwks_url,
        max_response_bytes?,
        max_keys?,
        filter?,
      ),
      ep.client(),
      clock=@Async.AsyncClock::from_test_clock(tc),
    ),
  )
}

///|
async test "RemoteKeySet caches for time_to_live and refetches after it" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let ep = endpoint(key_set([ec_sig, rsa_any]))
  let set = remote(ep, tc)
  assert_eq(set.fetch_count(), 0)
  assert_eq(kid_of(set.resolve_jwk(selection(ES256))), "ec-1")
  assert_eq(kid_of(set.resolve_jwk(selection(RS256))), "rsa-1")
  assert_eq(set.fetch_count(), 1)
  ignore(tc.adjust(600_000L - 1L))
  assert_eq(kid_of(set.resolve_jwk(selection(ES256))), "ec-1")
  assert_eq(set.fetch_count(), 1)
  // expired: the rotated set replaces it
  ep.body = key_set([with_kid(ec_sig, "new-")])
  ignore(tc.adjust(1L))
  assert_eq(kid_of(set.resolve_jwk(selection(ES256))), "new-ec-1")
  assert_eq(set.fetch_count(), 2)
  assert_eq(ep.calls.val, 2)
}

///|
async test "RemoteKeySet refetches for an unknown kid at most once per cooldown" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let ep = endpoint(key_set([ec_sig]))
  let set = remote(ep, tc)
  assert_eq(kid_of(set.resolve_jwk(selection(ES256, kid="ec-1"))), "ec-1")
  // a rotated-in key right after a fetch: no new request yet
  ep.body = key_set([ec_sig, with_kid(ec_sig, "r-")])
  assert_eq(
    label(set.resolve_jwk(selection(ES256, kid="r-ec-1"))),
    "fail:KeyNotFound",
  )
  assert_eq(set.fetch_count(), 1)
  ignore(tc.adjust(30_000L))
  assert_eq(kid_of(set.resolve_jwk(selection(ES256, kid="r-ec-1"))), "r-ec-1")
  assert_eq(set.fetch_count(), 2)
  // unknown kids cannot drive one request per token
  for i in 0..<5 {
    assert_eq(
      label(set.resolve_jwk(selection(ES256, kid="unknown-\{i}"))),
      "fail:KeyNotFound",
    )
  }
  assert_eq(set.fetch_count(), 2)
}

///|
async test "RemoteKeySet failures last a cooldown and never fall back to a stale set" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let ep = endpoint(key_set([ec_sig]))
  ep.status = 503
  let set = remote(ep, tc)
  assert_eq(label(set.resolve_jwk(selection(ES256))), "fail:KeySetUnavailable")
  assert_eq(label(set.resolve_jwk(selection(ES256))), "fail:KeySetUnavailable")
  assert_eq(set.fetch_count(), 1)
  ignore(tc.adjust(30_000L))
  ep.status = 200
  assert_eq(kid_of(set.resolve_jwk(selection(ES256))), "ec-1")
  assert_eq(set.fetch_count(), 2)
  // the set expires while the endpoint is down: no stale fallback
  ep.status = 500
  ignore(tc.adjust(600_000L))
  assert_eq(label(set.resolve_jwk(selection(ES256))), "fail:KeySetUnavailable")
  assert_eq(set.fetch_count(), 3)
}

///|
async test "RemoteKeySet shares one request between concurrent callers" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let ep = endpoint(key_set([ec_sig, rsa_any]))
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  ep.gate.val = Some(gate)
  let set = remote(ep, tc)
  let results : Array[String] = []
  @async.with_task_group(group => {
    for algorithm in ([ES256, RS256, ES256] : Array[@Jose.JwsAlgorithm]) {
      group.spawn_bg(() => {
        results.push(kid_of(set.resolve_jwk(selection(algorithm))))
      })
    }
    for _ in 0..<8 {
      @async.pause()
    }
    assert_eq(ep.calls.val, 1)
    ignore(gate.succeed(()))
  })
  results.sort()
  assert_eq(results, ["ec-1", "ec-1", "rsa-1"])
  assert_eq(set.fetch_count(), 1)
}

///|
async test "RemoteKeySet times out a hanging endpoint" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let ep = endpoint(key_set([ec_sig]))
  ep.gate.val = Some(@Async.Deferred::new())
  let set = remote(ep, tc)
  let result : Ref[String] = Ref("pending")
  @async.with_task_group(group => {
    group.spawn_bg(() => result.val = label(set.resolve_jwk(selection(ES256))))
    for _ in 0..<8 {
      @async.pause()
    }
    assert_eq(result.val, "pending")
    ignore(tc.adjust(5_000L))
    for _ in 0..<8 {
      @async.pause()
    }
  })
  assert_eq(result.val, "fail:KeySetUnavailable")
  // the failure starts a cooldown
  ep.gate.val = None
  assert_eq(label(set.resolve_jwk(selection(ES256))), "fail:KeySetUnavailable")
  ignore(tc.adjust(30_000L))
  assert_eq(kid_of(set.resolve_jwk(selection(ES256))), "ec-1")
}

///|
async test "RemoteKeySet bounds and validates the response" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let big = key_set([ec_sig, rsa_any])
  let cases : Array[(String, Endpoint, @Jose.RemoteKeySet)] = []
  let add = (name : String, ep : Endpoint, set : @Jose.RemoteKeySet) => {
    cases.push((name, ep, set))
  }
  let ep1 = endpoint(big)
  add("too large", ep1, remote(ep1, tc, max_response_bytes=big.length() - 1))
  let ep2 = endpoint(big)
  add("too many keys", ep2, remote(ep2, tc, max_keys=1))
  let ep3 = endpoint("{\"keys\":[")
  add("not JSON", ep3, remote(ep3, tc))
  let ep4 = endpoint("{\"keys\":[],\"keys\":[]}")
  add("duplicate members", ep4, remote(ep4, tc))
  let ep5 = endpoint(key_set(["{\"kty\":\"oct\",\"k\":\"AAAA\"}"]))
  add("secret key", ep5, remote(ep5, tc))
  let ep6 = endpoint(big)
  ep6.served_url = Some("https://evil.example/jwks.json")
  add("redirected", ep6, remote(ep6, tc))
  let ep7 = endpoint(big)
  ep7.status = 301
  add("status 301", ep7, remote(ep7, tc))
  for case in cases {
    let (name, _, set) = case
    assert_eq(
      (name, label(set.resolve_jwk(selection(ES256)))),
      (name, "fail:KeySetUnavailable"),
    )
  }
  // exactly at the limit is fine
  let ep8 = endpoint(big)
  let exact = remote(ep8, tc, max_response_bytes=big.length(), max_keys=2)
  assert_eq(kid_of(exact.resolve_jwk(selection(ES256))), "ec-1")
  // the filter sees raw key objects before validation
  let ep9 = endpoint(
    key_set([ec_sig, rsa_any, "{\"kty\":\"oct\",\"k\":\"AAAA\"}"]),
  )
  let filtered = remote(ep9, tc, filter=key => {
    key.get("kty") == Some(Json::string("EC"))
  })
  assert_eq(kid_of(filtered.resolve_jwk(selection(ES256))), "ec-1")
  assert_eq(label(filtered.resolve_jwk(selection(RS256))), "fail:KeyNotFound")
}

///|
async test "RemoteKeySet::close fails later resolutions" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let ep = endpoint(key_set([ec_sig]))
  let set = remote(ep, tc)
  assert_eq(kid_of(set.resolve_jwk(selection(ES256))), "ec-1")
  set.close()
  assert_eq(label(set.resolve_jwk(selection(ES256))), "fail:KeySetUnavailable")
  assert_eq(
    label(set.to_jwks().resolve(selection(ES256))),
    "fail:KeySetUnavailable",
  )
  assert_eq(set.fetch_count(), 1)
}

///|
fn make_label(
  url : String,
  ttl? : @Concurrent.Duration,
  max_keys? : Int32,
  timeout? : @Concurrent.Duration,
) -> String {
  label(
    @Jose.RemoteKeySet::make(
      @Jose.JwksRemoteOptions::make(url, time_to_live?=ttl, max_keys?, timeout?),
      endpoint("{}").client(),
    ),
  )
}

///|
test "RemoteKeySet::make validates its options" {
  assert_eq(make_label(jwks_url), "ok")
  for
    url in [
      "http://issuer.example/jwks.json", "https://user:pw@issuer.example/jwks.json",
      "https://issuer.example/jwks.json#frag", "file:///etc/passwd", "not a url",
    ] {
    assert_eq((url, make_label(url)), (url, "fail:InvalidArgument"))
  }
  assert_eq(
    make_label(jwks_url, ttl=@Concurrent.Duration::zero()),
    "fail:InvalidArgument",
  )
  assert_eq(
    make_label(jwks_url, timeout=@Concurrent.Duration::infinity()),
    "fail:InvalidArgument",
  )
  assert_eq(make_label(jwks_url, max_keys=0), "fail:InvalidArgument")
}

///|
async test "Jwks::layer_remote reads the HttpClient from the context and closes the set" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let ep = endpoint(key_set([ec_sig]))
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let options = @Jose.JwksRemoteOptions::make(jwks_url)
  let layer = @Jose.Jwks::layer_remote(options, clock~).provide(
    @Layer.Layer::succeed(@Http.HttpClient::tag(), ep.client()),
  )
  let (out, _) = @Layer.with_layer(layer, async fn(context) {
    guard context.get(@Jose.Jwks::tag()) is Some(jwks) else {
      return @Concurrent.Outcome::Success("missing")
    }
    @Concurrent.Outcome::Success(label(jwks.resolve(selection(ES256))))
  })
  // the key is found and imported
  assert_eq(out, Success("ok"))
  assert_eq(ep.calls.val, 1)
  // without an HttpClient the layer fails
  let (missing, _) = @Layer.with_layer(
    @Jose.Jwks::layer_remote(options, clock~),
    fn(_) { @Concurrent.Outcome::Success(()) },
  )
  guard missing is Failure(e) else { fail("expected a failure") }
  assert_eq(e.reason().tag(), "InvalidArgument")
}

///|
async test "remote JWKS verifies jose npm and Effect tokens for every asymmetric algorithm" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  // the npm public keys, published under the kids the tokens carry
  let published : Array[String] = []
  for name in ["rsa", "p256", "p384", "p521", "ed"] {
    let (public_text, _, _, _) = npm_key(name)
    published.push(
      public_text.replace(old="{", new="{\"kid\":\"npm-\{name}\","),
    )
    published.push(
      public_text.replace(old="{", new="{\"kid\":\"effect-\{name}\","),
    )
  }
  let ep = endpoint(key_set(published))
  let jwks = remote(ep, tc).to_jwks()
  let all = @Jose.JwsAlgorithm::all().filter(a => a.is_asymmetric())
  for fixture in npm_jws {
    let (alg, _, jws, _) = fixture
    let verified = ok(@Jose.Jws::verify_with_key_set(jws, jwks, all))
    assert_eq(verified.protected_header.alg, jws_alg(alg))
    assert_eq(text_of(verified.payload), "{\"sub\":\"alice\",\"n\":1}")
  }
  for fixture in effect_jws {
    let (alg, _, _, jwt, _) = fixture
    let decoded = jwt_ok(
      @Jose.Jwt::verify_with_key_set(
        @Schema.Schema::json(),
        jwt,
        jwks,
        [jws_alg(alg)],
        options=@Jose.JwtVerifyOptions::make(clock=fixed_clock(1700000000L)),
      ),
    )
    assert_eq(decoded.protected_header.alg, jws_alg(alg))
  }
  // one fetch served every token
  assert_eq(ep.calls.val, 1)
  // a token whose alg is outside the allowlist is refused before any lookup
  let (_, _, es256, _) = npm_jws[6]
  assert_eq(
    label(@Jose.Jws::verify_with_key_set(es256, jwks, [RS256, EdDSA])),
    "fail:AlgorithmNotAllowed",
  )
}
