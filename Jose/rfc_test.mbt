///|
fn rfc_payload() -> Bytes {
  b64d(
    "SXTigJlzIGEgZGFuZ2Vyb3VzIGJ1c2luZXNzLCBGcm9kbywgZ29pbmcgb3V0IHlvdXIgZG9vci4gWW91IHN0ZXAgb250byB0aGUgcm9hZCwgYW5kIGlmIHlvdSBkb24ndCBrZWVwIHlvdXIgZmVldCwgdGhlcmXigJlzIG5vIGtub3dpbmcgd2hlcmUgeW91IG1pZ2h0IGJlIHN3ZXB0IG9mZiB0by4",
  )
}

///|
fn rfc7520_hmac_key() -> @Jose.JwsKey {
  ok(@Jose.Jwk::import_secret(secret(rfc_hskey), HS256))
}

///|
test "RFC 7515 A.1 / RFC 7519 3.1: HS256 JWS and JWT" {
  let key = ok(@Jose.Jwk::import_secret(secret(rfc_a1key), HS256))
  let verified = ok(@Jose.Jws::verify(rfc_a1token, key))
  assert_eq(verified.protected_header.typ, Some("JWT"))
  assert_eq(
    text_of(verified.payload),
    "{\"iss\":\"joe\",\r\n \"exp\":1300819380,\r\n \"http://example.com/is_root\":true}",
  )
  let policy = @Jose.JwtVerifyOptions::make(
    issuer=["joe"],
    typ="JWT",
    clock=fixed_clock(1300819379L),
  )
  let jwt = jwt_ok(
    @Jose.Jwt::verify(@Schema.Schema::json(), rfc_a1token, key, options=policy),
  )
  assert_eq(jwt.registered_claims.exp, Some(1300819380.0))
  guard jwt.claims is Object(claims) else { fail("claims") }
  assert_eq(claims.get("http://example.com/is_root"), Some(Json::boolean(true)))
  let expired = @Jose.JwtVerifyOptions::make(clock=fixed_clock(1300819380L))
  assert_eq(
    jwt_label(
      @Jose.Jwt::verify(
        @Schema.Schema::json(),
        rfc_a1token,
        key,
        options=expired,
      ),
    ),
    "fail:ClaimValidationFailed:exp:expired",
  )
  // a changed signature byte
  let tampered = rfc_a1token.replace(old="dBjftJeZ", new="eBjftJeZ")
  assert_eq(
    label(@Jose.Jws::verify(tampered, key)),
    "fail:SignatureVerificationFailed",
  )
}

///|
test "RFC 7519 6.1: the unsecured JWT verifies only with JwsKey::unsecured" {
  let none = @Jose.JwsKey::unsecured()
  let verified = ok(@Jose.Jws::verify(rfc_unsecured, none))
  assert_eq(verified.protected_header.alg, Unsecured)
  // sign reproduces it
  assert_eq(token(@Jose.Jws::sign(verified.payload, none)), rfc_unsecured)
  let key = ok(@Jose.Jwk::import_secret(secret(rfc_a1key), HS256))
  assert_eq(
    label(@Jose.Jws::verify(rfc_unsecured, key)),
    "fail:AlgorithmNotAllowed",
  )
  assert_eq(
    jwt_label(@Jose.Jwt::verify(@Schema.Schema::json(), rfc_unsecured, key)),
    "fail:AlgorithmNotAllowed",
  )
  // an HS256 token never verifies with the unsecured key
  assert_eq(
    label(@Jose.Jws::verify(rfc_a1token, none)),
    "fail:AlgorithmNotAllowed",
  )
  // a none token with a signature is malformed
  assert_eq(
    label(@Jose.Jws::verify(rfc_unsecured + "AAAA", none)),
    "fail:SignatureVerificationFailed",
  )
}

///|
test "RFC 7520 4.4: HS256 compact, general and flattened serializations" {
  let key = rfc7520_hmac_key()
  assert_eq(rfc_payloadtext, text_of(rfc_payload()))
  assert_eq(token(@Jose.Jws::sign(rfc_payload(), key)), rfc_f34)
  assert_eq(
    token(@Jose.Jws::sign_general(rfc_payload(), [@Jose.JwsSigner::make(key)])),
    rfc_f35,
  )
  assert_eq(token(@Jose.Jws::sign_flattened(rfc_payload(), key)), rfc_f36)
  assert_eq(ok(@Jose.Jws::verify(rfc_f34, key)).payload, rfc_payload())
  for document in [rfc_f35, rfc_f36] {
    let verified = ok(@Jose.Jws::verify_json(document, key))
    assert_eq(verified.payload, rfc_payload())
    assert_eq(verified.signature_index, 0)
    assert_eq(
      verified.protected_header.kid,
      Some("018c0ae5-4d9b-471b-bfd6-eef314bc7037"),
    )
  }
}

///|
test "RFC 7520 4.6: protected and unprotected header parameters" {
  let kid = "018c0ae5-4d9b-471b-bfd6-eef314bc7037"
  let bare = hmac_key(HS256, "hJtXIZ2uSN5kbQfbtTNWbpdmhkV8FJG-Onbc6mxCcYg")
  assert_eq(
    token(
      @Jose.Jws::sign_flattened(rfc_payload(), bare, unprotected=[
        ("kid", Json::string(kid)),
      ]),
    ),
    rfc_f50,
  )
  assert_eq(
    token(
      @Jose.Jws::sign_general(rfc_payload(), [
        @Jose.JwsSigner::make(bare, unprotected=[("kid", Json::string(kid))]),
      ]),
    ),
    rfc_f49,
  )
  for document in [rfc_f49, rfc_f50] {
    let verified = ok(@Jose.Jws::verify_json(document, rfc7520_hmac_key()))
    assert_eq(verified.unprotected_header.get("kid"), Some(Json::string(kid)))
    assert_eq(verified.protected_header.kid, None)
  }
}

///|
test "RFC 7520 4.7: an alg only in the unprotected header is refused" {
  for document in [rfc_f54, rfc_f55] {
    assert_eq(
      label(@Jose.Jws::verify_json(document, rfc7520_hmac_key())),
      "fail:InvalidToken",
    )
  }
}

///|
test "RFC 7520 4.8: the HS256 signature of a multi-signature JWS verifies" {
  let verified = ok(@Jose.Jws::verify_json(rfc_f71, rfc7520_hmac_key()))
  assert_eq(verified.signature_index, 1)
  assert_eq(verified.payload, rfc_payload())
  // the RS256 signature is skipped, the unprotected-alg ES512 one is never used
  let other = hmac_key(
    HS256,
    "AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow",
  )
  assert_eq(
    label(@Jose.Jws::verify_json(rfc_f71, other)),
    "fail:SignatureVerificationFailed",
  )
  let hs512 = hmac_key(
    HS512,
    "AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow",
  )
  assert_eq(
    label(@Jose.Jws::verify_json(rfc_f71, hs512)),
    "fail:AlgorithmNotAllowed",
  )
}

///|
test "RFC 7520 5.3: PBES2-HS512+A256KW with A128CBC-HS256" {
  let key = ok(
    @Jose.JweKey::from_password(
      @Config.Redacted::make(rfc_password96),
      Pbes2Hs512A256KW,
    ),
  )
  let decrypted = ok(@Jose.Jwe::decrypt(rfc_f105, key))
  assert_eq(text_of(decrypted.plaintext), rfc_p105)
  assert_eq(decrypted.protected_header.cty, Some("jwk-set+json"))
  assert_eq(decrypted.protected_header.enc, A128CbcHs256)
  // p2c 8192 is above a lower bound
  assert_eq(
    label(@Jose.Jwe::decrypt(rfc_f105, key, max_pbes2_count=8191)),
    "fail:InvalidToken",
  )
  let wrong = ok(
    @Jose.JweKey::from_password(
      @Config.Redacted::make("entrap_o-peter_long-credit_tun"),
      Pbes2Hs512A256KW,
    ),
  )
  assert_eq(label(@Jose.Jwe::decrypt(rfc_f105, wrong)), "fail:DecryptionFailed")
  // the plaintext is a JWK set of secret keys
  guard @json.parse(rfc_p105) is Object(set) &&
    set.get("keys") is Some(Array(keys)) else {
    fail("not a JWK set")
  }
  assert_eq(keys.length(), 3)
  for entry in keys {
    assert_true(ok(@Jose.Jwk::from_json(entry)).is_private())
  }
}

///|
test "RFC 7520 5.6, 5.7, 5.8: dir+A128GCM, A256GCMKW+A128CBC-HS256, A128KW+A128GCM" {
  let dir = ok(@Jose.Jwk::import_encryption_secret(secret(rfc_f130), Dir))
  assert_eq(dir.encryption(), Some(A128GCM))
  let gcmkw = ok(
    @Jose.Jwk::import_encryption_secret(secret(rfc_f138), A256GCMKW),
  )
  let kw = ok(@Jose.Jwk::import_encryption_secret(secret(rfc_f151), A128KW))
  for case in [(rfc_f136, dir), (rfc_f148, gcmkw), (rfc_f159, kw)] {
    let (jwe, key) = case
    let decrypted = ok(@Jose.Jwe::decrypt(jwe, key))
    assert_eq(text_of(decrypted.plaintext), rfc_plain72)
    assert_eq(decrypted.protected_header.kid, key.kid())
  }
  // keys are not interchangeable
  assert_eq(label(@Jose.Jwe::decrypt(rfc_f136, kw)), "fail:AlgorithmNotAllowed")
  assert_eq(
    label(@Jose.Jwe::decrypt(rfc_f159, gcmkw)),
    "fail:AlgorithmNotAllowed",
  )
  // the RFC dir key names A128GCM: it cannot be used for another encryption
  assert_eq(
    label(
      @Jose.Jwk::import_encryption_secret(
        secret(rfc_f130),
        Dir,
        encryption=A256GCM,
      ),
    ),
    "fail:InvalidKey",
  )
}

///|
test "RFC 7520 5.9: compressed content (zip) is refused" {
  let kw = ok(@Jose.Jwk::import_encryption_secret(secret(rfc_f151), A128KW))
  assert_eq(label(@Jose.Jwe::decrypt(rfc_f170, kw)), "fail:InvalidToken")
}

///|
test "RFC 7516 A.3: A128KW with A128CBC-HS256, decrypted and reproduced" {
  let key = ok(
    @Jose.Jwk::import_encryption_secret(oct("GawgguFyGrWKav7AX4VKUg"), A128KW),
  )
  let decrypted = ok(@Jose.Jwe::decrypt(rfc_a3token, key))
  assert_eq(text_of(decrypted.plaintext), rfc_a3plain)
  assert_eq(
    token(
      @Jose.Jwe::encrypt(
        utf8(rfc_a3plain),
        key,
        random=queued_random([rfc_a3cek, rfc_a3iv]),
        encryption=A128CbcHs256,
      ),
    ),
    rfc_a3token,
  )
}

///|
test "RFC 7517 C: PBES2-HS256+A128KW encrypted private JWK" {
  let key = ok(
    @Jose.JweKey::from_password(
      @Config.Redacted::make("Thus from my lips, by yours, my sin is purged."),
      Pbes2Hs256A128KW,
    ),
  )
  let decrypted = ok(@Jose.Jwe::decrypt(rfc_c9token, key))
  assert_eq(text_of(decrypted.plaintext), rfc_c9plain)
  assert_eq(decrypted.protected_header.cty, Some("jwk+json"))
  let private_key = jwk(rfc_c9plain)
  assert_eq(private_key.kid(), Some("juliet@capulet.lit"))
  assert_true(private_key.is_private())
  let public_key = ok(private_key.to_public())
  assert_false(public_key.is_private())
  assert_eq(public_key.get("d"), None)
  assert_eq(ok(public_key.thumbprint()), ok(private_key.thumbprint()))
}

///|
test "RFC 7638 3.1 and RFC 9278: JWK thumbprint and thumbprint URI" {
  let key = jwk(
    "{\"kty\":\"RSA\",\"n\":\"0vx7agoebGcQSuuPiLJXZptN9nndrQmbXEps2aiAFbWhM78LhWx4cbbfAAtVT86zwu1RK7aPFFxuhDR1L6tSoc_BJECPebWKRXjBZCiFV4n3oknjhMstn64tZ_2W-5JsGY4Hc5n9yBXArwl93lqt7_RN5w6Cf0h4QyQ5v-65YGjQR0_FDW2QvzqY368QQMicAtaSqzs8KJZgnYb9c7d0zgdAZHzu6qMQvRL5hajrn1n91CbOpbISD08qNLyrdkt-bFTWhAI4vMQFh6WeZu0fM4lFd2NcRwr3XPksINHaQ-G_xBniIqbw0Ls1jF44-csFCur-kEgU8awapJzKnqDKgw\",\"e\":\"AQAB\",\"alg\":\"RS256\",\"kid\":\"2011-04-29\"}",
  )
  assert_eq(ok(key.thumbprint()), "NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
  assert_eq(
    ok(key.thumbprint_uri()),
    "urn:ietf:params:oauth:jwk-thumbprint:sha-256:NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs",
  )
  assert_eq(label(key.thumbprint(hash=Sha1)), "fail:InvalidArgument")
}

///|
test "RFC 7517 A.1, A.2, A.3: JWK and JWK set examples" {
  let ec_public = "{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4\",\"y\":\"4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM\",\"use\":\"enc\",\"kid\":\"1\"}"
  let rsa_public = "{\"kty\":\"RSA\",\"n\":\"0vx7agoebGcQSuuPiLJXZptN9nndrQmbXEps2aiAFbWhM78LhWx4cbbfAAtVT86zwu1RK7aPFFxuhDR1L6tSoc_BJECPebWKRXjBZCiFV4n3oknjhMstn64tZ_2W-5JsGY4Hc5n9yBXArwl93lqt7_RN5w6Cf0h4QyQ5v-65YGjQR0_FDW2QvzqY368QQMicAtaSqzs8KJZgnYb9c7d0zgdAZHzu6qMQvRL5hajrn1n91CbOpbISD08qNLyrdkt-bFTWhAI4vMQFh6WeZu0fM4lFd2NcRwr3XPksINHaQ-G_xBniIqbw0Ls1jF44-csFCur-kEgU8awapJzKnqDKgw\",\"e\":\"AQAB\",\"alg\":\"RS256\",\"kid\":\"2011-04-29\"}"
  let set = ok(@Jose.KeySet::parse("{\"keys\":[\{ec_public},\{rsa_public}]}"))
  assert_eq(set.keys().length(), 2)
  assert_eq(set.keys()[0].crv(), Some("P-256"))
  assert_eq(set.keys()[1].alg(), Some("RS256"))
  assert_eq(set.stringify(), "{\"keys\":[\{ec_public},\{rsa_public}]}")
  // A.2: the private EC key; a set with private keys is refused
  let ec_private = "{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4\",\"y\":\"4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM\",\"d\":\"870MB6gfuTJ4HtUnUvYMyJpr5eUZNP4Bk43bVdj3eAE\",\"use\":\"enc\",\"kid\":\"1\"}"
  let private_key = jwk(ec_private)
  assert_true(private_key.is_private())
  assert_eq(ok(private_key.to_public()).stringify(), ec_public)
  assert_eq(
    label(@Jose.KeySet::parse("{\"keys\":[\{ec_private}]}")),
    "fail:InvalidKey",
  )
  // A.3: symmetric keys
  let aes = jwk(
    "{\"kty\":\"oct\",\"alg\":\"A128KW\",\"k\":\"GawgguFyGrWKav7AX4VKUg\"}",
  )
  assert_eq(aes.kty(), "oct")
  assert_true(aes.is_private())
  assert_eq(label(aes.to_public()), "fail:InvalidKey")
  let hmac = jwk(
    "{\"kty\":\"oct\",\"k\":\"AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow\",\"kid\":\"HMAC key used in JWS spec Appendix A.1 example\"}",
  )
  assert_eq(hmac.kid(), Some("HMAC key used in JWS spec Appendix A.1 example"))
  // a secret key prints redacted
  assert_false(hmac.to_string().contains("AyM1"))
}
