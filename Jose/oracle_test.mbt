///|
fn fixture_jwe_key(
  algorithm : @Jose.JweKeyAlgorithm,
  encryption : @Jose.JweEncryption,
  key : String,
) -> @Jose.JweKey {
  match algorithm {
    Dir => ok(@Jose.Jwk::import_encryption_secret(oct(key), Dir, encryption~))
    Pbes2Hs256A128KW | Pbes2Hs512A256KW =>
      ok(@Jose.JweKey::from_password(@Config.Redacted::make(key), algorithm))
    _ => ok(@Jose.Jwk::import_encryption_secret(oct(key), algorithm))
  }
}

///|
test "Jwe decrypts jose npm tokens and reproduces them byte for byte (7 algorithms x 4 encryptions)" {
  assert_eq(npm_jwe_fixtures.length(), 28)
  for fixture in npm_jwe_fixtures {
    let (algorithm, encryption, key_text, draws, expected) = fixture
    let key = fixture_jwe_key(algorithm, encryption, key_text)
    let decrypted = ok(@Jose.Jwe::decrypt(expected, key))
    assert_eq(text_of(decrypted.plaintext), npm_jwe_plaintext)
    assert_eq(decrypted.protected_header.alg, algorithm)
    assert_eq(decrypted.protected_header.enc, encryption)
    let produced = token(
      @Jose.Jwe::encrypt(
        utf8(npm_jwe_plaintext),
        key,
        random=queued_random(draws),
        encryption~,
        pbes2_count=1000,
      ),
    )
    assert_eq(
      (algorithm, encryption, produced),
      (algorithm, encryption, expected),
    )
  }
}

///|
test "Jws and Jwt HMAC tokens match jose npm and Effect byte for byte" {
  let payload = utf8("{\"sub\":\"alice\",\"n\":1}")
  let claims = object([("sub", Json::string("alice")), ("n", Json::number(1.0))])
  for fixture in hmac_fixtures {
    let (algorithm, k, npm_jws, npm_jwt, effect_jws, effect_jwt) = fixture
    let kid = "k-" + algorithm.name()
    let key = hmac_key(algorithm, k, kid~)
    // compact JWS: npm jose CompactSign and Effect Jws.sign agree with us
    assert_eq(token(@Jose.Jws::sign(payload, key)), npm_jws)
    assert_eq(effect_jws, npm_jws)
    let verified = ok(@Jose.Jws::verify(npm_jws, key))
    assert_eq(verified.payload, payload)
    assert_eq(verified.protected_header.kid, Some(kid))
    assert_eq(verified.protected_header.alg, algorithm)
    // Effect Jwt.sign with typ JWT
    let signed = jwt_token(
      @Jose.Jwt::sign(
        @Schema.Schema::json(),
        claims,
        key,
        header=@Jose.JoseHeader::make(typ="JWT"),
      ),
    )
    assert_eq(signed, effect_jwt)
    let options = @Jose.JwtVerifyOptions::make(
      typ="JWT",
      subject="alice",
      clock=fixed_clock(1700000000L),
    )
    let decoded = jwt_ok(
      @Jose.Jwt::verify(@Schema.Schema::json(), effect_jwt, key, options~),
    )
    assert_eq(decoded.claims, claims)
    // npm jose SignJWT: aud array, iss, iat/nbf/exp
    let policy = @Jose.JwtVerifyOptions::make(
      issuer=["https://issuer.example"],
      audience=["web"],
      required_claims=[Exp, Iat, Nbf],
      clock=fixed_clock(1700000001L),
    )
    let npm = jwt_ok(
      @Jose.Jwt::verify(@Schema.Schema::json(), npm_jwt, key, options=policy),
    )
    assert_eq(npm.registered_claims.aud, Some(["api", "web"]))
    assert_eq(npm.registered_claims.exp, Some(1700003600.0))
    assert_eq(npm.registered_claims.iss, Some("https://issuer.example"))
    let late = @Jose.JwtVerifyOptions::make(clock=fixed_clock(1700003600L))
    assert_eq(
      jwt_label(
        @Jose.Jwt::verify(@Schema.Schema::json(), npm_jwt, key, options=late),
      ),
      "fail:ClaimValidationFailed:exp:expired",
    )
  }
}

///|
test "Jwk thumbprints match jose npm for RSA, EC, OKP and oct keys" {
  for fixture in thumbprint_fixtures {
    let (text, s256, s384, s512, uri) = fixture
    let key = jwk(text)
    assert_eq(ok(key.thumbprint()), s256)
    assert_eq(ok(key.thumbprint(hash=Sha384)), s384)
    assert_eq(ok(key.thumbprint(hash=Sha512)), s512)
    assert_eq(ok(key.thumbprint_uri()), uri)
  }
}

///|
test "Jwe and Jwt dir tokens match Effect Jwe.encrypt and Jwt.encrypt" {
  let (k, iv, jwe, jwt) = effect_jwe_fixture
  let key = ok(@Jose.Jwk::import_encryption_secret(oct(k, kid="enc-1"), Dir))
  assert_eq(key.encryption(), Some(A256GCM))
  let decrypted = ok(@Jose.Jwe::decrypt(jwe, key))
  assert_eq(text_of(decrypted.plaintext), "effect jwe")
  assert_eq(decrypted.protected_header.kid, Some("enc-1"))
  assert_eq(
    token(
      @Jose.Jwe::encrypt(utf8("effect jwe"), key, random=queued_random([iv])),
    ),
    jwe,
  )
  let claims = object([("sub", Json::string("bob")), ("n", Json::number(2.0))])
  let opened = jwt_ok(
    @Jose.Jwt::decrypt(
      @Schema.Schema::json(),
      jwt,
      key,
      options=@Jose.JwtVerifyOptions::make(subject="bob", clock=fixed_clock(0L)),
    ),
  )
  assert_eq(opened.claims, claims)
  assert_eq(
    jwt_token(
      @Jose.Jwt::encrypt(
        @Schema.Schema::json(),
        claims,
        key,
        random=queued_random([iv]),
      ),
    ),
    jwt,
  )
}

///|
test "Jwt claim validation agrees with Effect Jwt.verify on every rule" {
  let key = hmac_key(HS256, effect_claim_key)
  let fixtures = effect_claim_fixtures(fixed_clock(1700000000L))
  assert_eq(fixtures.length(), 29)
  for fixture in fixtures {
    let (name, jwt, options, expected) = fixture
    let actual = jwt_label(
      @Jose.Jwt::verify(@Schema.Schema::json(), jwt, key, options~),
    )
    assert_eq((name, actual), (name, expected))
  }
}
