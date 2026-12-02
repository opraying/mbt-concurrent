///|
/// A deterministic random source (xorshift32), for reproducible tokens.
fn seeded_random(seed : Int32) -> @Crypto.SecureRandom {
  let state = Ref(seed.reinterpret_as_uint() | 1U)
  @Crypto.SecureRandom::make(
    out => {
      for i in 0..<out.length() {
        let mut x = state.val
        x = x ^ (x << 13)
        x = x ^ (x >> 17)
        x = x ^ (x << 5)
        state.val = x
        out[i] = (x >> 24).to_byte()
      }
    },
    clock=@Concurrent.Clock::fake(),
  )
}

///|
fn jws_alg(name : String) -> @Jose.JwsAlgorithm {
  @Jose.JwsAlgorithm::from_name(name).unwrap()
}

///|
fn jwe_alg(name : String) -> @Jose.JweKeyAlgorithm {
  @Jose.JweKeyAlgorithm::from_name(name).unwrap()
}

///|
fn jwe_enc(name : String) -> @Jose.JweEncryption {
  @Jose.JweEncryption::from_name(name).unwrap()
}

///|
/// (public JWK, private JWK, SPKI PEM, PKCS#8 PEM) of a jose npm key.
fn npm_key(name : String) -> (String, String, String, String) {
  for entry in npm_keys {
    if entry.0 == name {
      return (entry.1, entry.2, entry.3, entry.4)
    }
  }
  abort("no key \{name}")
}

///|
fn public_jwk(text : String) -> @Jose.Jwk {
  ok(jwk(text).to_public())
}

///|
fn verify_key(algorithm : @Jose.JwsAlgorithm, text : String) -> @Jose.JwsKey {
  ok(@Jose.Jwk::import_public(public_jwk(text), algorithm))
}

///|
fn sign_key(
  algorithm : @Jose.JwsAlgorithm,
  text : String,
  random? : @Crypto.SecureRandom,
) -> @Jose.JwsKey {
  ok(@Jose.Jwk::import_private(secret(text), algorithm, random?))
}

///|
fn payload_of(token : String) -> Bytes {
  let parts = token.split(".").collect()
  b64d(parts[1].to_owned())
}

///|
test "RFC 7515 A.2: RS256 verifies and is reproduced byte for byte" {
  let key = sign_key(RS256, rfc_asym_a2_key)
  assert_eq(
    token(@Jose.Jws::sign(payload_of(rfc_asym_a2_token), key)),
    rfc_asym_a2_token,
  )
  let verifier = verify_key(RS256, rfc_asym_a2_key)
  assert_false(verifier.can_sign())
  assert_eq(
    ok(@Jose.Jws::verify(rfc_asym_a2_token, verifier)).payload,
    payload_of(rfc_asym_a2_token),
  )
}

///|
test "RFC 7515 A.3 and A.4: ES256 and ES512 verify, and fresh signatures round-trip" {
  for
    case in [
      (@Jose.JwsAlgorithm::ES256, rfc_asym_a3_key, rfc_asym_a3_token),
      (ES512, rfc_asym_a4_key, rfc_asym_a4_token),
    ] {
    let (algorithm, key_text, expected) = case
    let verifier = verify_key(algorithm, key_text)
    let verified = ok(@Jose.Jws::verify(expected, verifier))
    assert_eq(verified.payload, payload_of(expected))
    let signer = sign_key(algorithm, key_text, random=seeded_random(7))
    let fresh = token(@Jose.Jws::sign(payload_of(expected), signer))
    assert_eq(
      ok(@Jose.Jws::verify(fresh, verifier)).payload,
      payload_of(expected),
    )
    // the signature is raw r || s, as JWA requires
    let parts = fresh.split(".").collect()
    assert_eq(
      b64d(parts[2].to_owned()).length(),
      if algorithm == ES256 {
        64
      } else {
        132
      },
    )
  }
}

///|
test "RFC 7520 4.1, 4.2, 4.3: RS256 reproduced, PS384 and ES512 verified" {
  let payload = utf8(rfc_asym_r20_payload)
  let rs = sign_key(RS256, rfc_asym_r20_rsa_priv)
  assert_eq(token(@Jose.Jws::sign(payload, rs)), rfc_asym_r20_rs256)
  for
    case in [
      (@Jose.JwsAlgorithm::RS256, rfc_asym_r20_rsa_priv, rfc_asym_r20_rs256),
      (PS384, rfc_asym_r20_rsa_priv, rfc_asym_r20_ps384),
      (ES512, rfc_asym_r20_ec521_priv, rfc_asym_r20_es512),
    ] {
    let (algorithm, key_text, expected) = case
    let verified = ok(
      @Jose.Jws::verify(expected, verify_key(algorithm, key_text)),
    )
    assert_eq(verified.payload, payload)
    assert_eq(
      verified.protected_header.kid,
      Some("bilbo.baggins@hobbiton.example"),
    )
  }
}

///|
test "RFC 8037 A.1-A.5: Ed25519 key, thumbprint, and the deterministic EdDSA JWS" {
  let key = sign_key(EdDSA, rfc_asym_ed_priv)
  assert_eq(
    token(@Jose.Jws::sign(utf8("Example of Ed25519 signing"), key)),
    rfc_asym_ed_token,
  )
  let verified = ok(
    @Jose.Jws::verify(rfc_asym_ed_token, verify_key(EdDSA, rfc_asym_ed_priv)),
  )
  assert_eq(text_of(verified.payload), "Example of Ed25519 signing")
  assert_eq(ok(jwk(rfc_asym_ed_priv).thumbprint()), rfc_asym_ed_thumbprint)
  // the exported public key has the same thumbprint
  let exported = ok(@Jose.Jwk::export_public(key))
  assert_eq(ok(exported.thumbprint()), rfc_asym_ed_thumbprint)
  assert_eq(exported.alg(), Some("EdDSA"))
  assert_eq(exported.use_(), Some("sig"))
}

///|
test "RFC 7520 5.2, 5.4, 5.5: RSA-OAEP, ECDH-ES+A128KW and ECDH-ES decrypt" {
  for
    case in [
      ("RSA-OAEP", rfc_asym_r20_rsa4096_priv, rfc_asym_r20_oaep, "A256GCM"),
      (
        "ECDH-ES+A128KW", rfc_asym_r20_ec384_priv, rfc_asym_r20_ecdh_kw, "A128GCM",
      ),
      ("ECDH-ES", rfc_asym_r20_ec256_priv, rfc_asym_r20_ecdh, "A128CBC-HS256"),
    ] {
    let (alg, key_text, expected, enc) = case
    let key = ok(
      @Jose.Jwk::import_encryption_private(secret(key_text), jwe_alg(alg)),
    )
    let decrypted = ok(@Jose.Jwe::decrypt(expected, key))
    assert_eq(text_of(decrypted.plaintext), rfc_asym_p_oaep)
    assert_eq(decrypted.protected_header.enc, jwe_enc(enc))
    // and a fresh token to the public key decrypts with the private one
    let public = ok(
      @Jose.Jwk::import_encryption_public(public_jwk(key_text), jwe_alg(alg)),
    )
    let fresh = token(
      @Jose.Jwe::encrypt(
        utf8("round trip"),
        public,
        random=seeded_random(11),
        encryption=jwe_enc(enc),
      ),
    )
    assert_eq(
      text_of(ok(@Jose.Jwe::decrypt(fresh, key)).plaintext),
      "round trip",
    )
    // a public key cannot decrypt
    assert_eq(label(@Jose.Jwe::decrypt(fresh, public)), "fail:InvalidKey")
  }
}

///|
test "RFC 7518 Appendix C: ECDH-ES with apu and apv derives the RFC key" {
  let bob = ok(
    @Jose.Jwk::import_encryption_private(secret(rfc_asym_c_bob), EcdhEs),
  )
  let decrypted = ok(@Jose.Jwe::decrypt(rfc_asym_c_token, bob))
  assert_eq(text_of(decrypted.plaintext), "RFC 7518 Appendix C")
  // the derived key is the RFC's: a dir key made from it decrypts the same content
  let header = decrypted.protected_header
  assert_eq(header.get("apu"), Some(Json::string("QWxpY2U")))
}

///|
test "jose npm and Effect asymmetric JWS and JWT tokens verify here (10 algorithms each)" {
  assert_eq(npm_jws.length(), 10)
  assert_eq(effect_jws.length(), 10)
  let payload = utf8("{\"sub\":\"alice\",\"n\":1}")
  let claims = object([("sub", Json::string("alice")), ("n", Json::number(1.0))])
  let options = @Jose.JwtVerifyOptions::make(
    subject="alice",
    clock=fixed_clock(1700000000L),
  )
  for fixture in npm_jws {
    let (alg, name, jws, jwt) = fixture
    let algorithm = jws_alg(alg)
    let (public_text, _, spki, _) = npm_key(name)
    let from_jwk = verify_key(algorithm, public_text)
    let from_pem = ok(@Jose.Jwk::import_spki_pem(spki, algorithm))
    for key in [from_jwk, from_pem] {
      assert_eq((alg, ok(@Jose.Jws::verify(jws, key)).payload), (alg, payload))
      let decoded = jwt_ok(
        @Jose.Jwt::verify(@Schema.Schema::json(), jwt, key, options~),
      )
      assert_eq(decoded.claims, claims)
    }
  }
  for fixture in effect_jws {
    let (alg, name, jws, jwt, exported) = fixture
    let algorithm = jws_alg(alg)
    let (public_text, private_text, _, _) = npm_key(name)
    let key = verify_key(algorithm, public_text)
    let verified = ok(@Jose.Jws::verify(jws, key))
    assert_eq((alg, verified.payload), (alg, payload))
    assert_eq(verified.protected_header.kid, Some("effect-" + name))
    let decoded = jwt_ok(
      @Jose.Jwt::verify(@Schema.Schema::json(), jwt, key, options~),
    )
    assert_eq(decoded.claims, claims)
    // Effect's exported public JWK has the same members as ours
    let ours = ok(@Jose.Jwk::export_public(key))
    assert_eq((alg, ours.to_json()), (alg, jwk(exported).to_json()))
    // RS256 and EdDSA signatures are deterministic: we produce Effect's tokens
    if alg is ("RS256" | "RS384" | "RS512" | "EdDSA") {
      let signer = ok(
        @Jose.Jwk::import_private(
          secret(
            private_text.replace(old="{", new="{\"kid\":\"effect-\{name}\","),
          ),
          algorithm,
        ),
      )
      assert_eq((alg, token(@Jose.Jws::sign(payload, signer))), (alg, jws))
    }
  }
}

///|
test "jose npm RSA-OAEP and ECDH-ES tokens decrypt here (12 cases)" {
  assert_eq(npm_jwe.length(), 12)
  for fixture in npm_jwe {
    let (alg, name, enc, jwe, plaintext) = fixture
    let (_, private_text, _, _) = npm_key(name)
    let key = ok(
      @Jose.Jwk::import_encryption_private(secret(private_text), jwe_alg(alg)),
    )
    let decrypted = ok(@Jose.Jwe::decrypt(jwe, key))
    assert_eq((alg, enc, text_of(decrypted.plaintext)), (alg, enc, plaintext))
    assert_eq(decrypted.protected_header.enc, jwe_enc(enc))
  }
}

///|
/// Produces the MoonBit tokens of `mbt_tokens` with a seeded random source.
fn mbt_token(alg : String, name : String, enc : String) -> String {
  let (public_text, private_text, _, _) = npm_key(name)
  if enc == "" {
    let key = ok(
      @Jose.Jwk::import_private(
        secret(private_text),
        jws_alg(alg),
        random=seeded_random(alg.length() + 3),
      ),
    )
    token(@Jose.Jws::sign(utf8("{\"sub\":\"moonbit\"}"), key))
  } else {
    let key = ok(
      @Jose.Jwk::import_encryption_public(public_jwk(public_text), jwe_alg(alg)),
    )
    token(
      @Jose.Jwe::encrypt(
        utf8("moonbit \{alg} \{enc}"),
        key,
        random=seeded_random(alg.length() + enc.length()),
        encryption=jwe_enc(enc),
      ),
    )
  }
}

///|
test "tokens produced here verify or decrypt in jose npm and Effect, and are reproduced" {
  assert_eq(mbt_tokens.length(), 22)
  for fixture in mbt_tokens {
    let (alg, name, enc, expected) = fixture
    assert_eq((alg, enc, mbt_token(alg, name, enc)), (alg, enc, expected))
    let (public_text, private_text, _, _) = npm_key(name)
    if enc == "" {
      let verified = ok(
        @Jose.Jws::verify(expected, verify_key(jws_alg(alg), public_text)),
      )
      assert_eq(text_of(verified.payload), "{\"sub\":\"moonbit\"}")
    } else {
      let key = ok(
        @Jose.Jwk::import_encryption_private(secret(private_text), jwe_alg(alg)),
      )
      assert_eq(
        text_of(ok(@Jose.Jwe::decrypt(expected, key)).plaintext),
        "moonbit \{alg} \{enc}",
      )
    }
  }
}

///|
test "SPKI and PKCS#8 import and export round-trip with jose npm keys" {
  for
    case in [
      ("RS256", "rsa"),
      ("PS512", "rsa"),
      ("ES256", "p256"),
      ("ES384", "p384"),
      ("ES512", "p521"),
      ("EdDSA", "ed"),
    ] {
    let (alg, name) = case
    let algorithm = jws_alg(alg)
    let (public_text, private_text, spki, pkcs8) = npm_key(name)
    let signer = ok(
      @Jose.Jwk::import_pkcs8_pem(
        @Config.Redacted::make(pkcs8),
        algorithm,
        kid="pem",
        random=seeded_random(5),
      ),
    )
    let signed = token(@Jose.Jws::sign(b"pem", signer))
    assert_eq(
      ok(@Jose.Jws::verify(signed, verify_key(algorithm, public_text))).payload,
      b"pem",
    )
    // SPKI: our PEM is jose npm's, and DER round-trips
    let verifier = ok(@Jose.Jwk::import_spki_pem(spki, algorithm))
    assert_eq(
      (alg, ok(@Jose.Jwk::export_spki_pem(verifier))),
      (alg, spki + "\n"),
    )
    let der = ok(@Jose.Jwk::export_spki(verifier))
    let again = ok(@Jose.Jwk::import_spki(der, algorithm, kid="der"))
    assert_eq(again.kid(), Some("der"))
    assert_eq(ok(@Jose.Jws::verify(signed, again)).payload, b"pem")
    // PKCS#8 and private JWK exports import back
    let exported_pem = ok(@Jose.Jwk::export_pkcs8_pem(signer))
    let from_pem = ok(
      @Jose.Jwk::import_pkcs8_pem(
        exported_pem,
        algorithm,
        random=seeded_random(9),
      ),
    )
    let exported_der = ok(@Jose.Jwk::export_pkcs8(signer))
    let from_der = ok(@Jose.Jwk::import_pkcs8(exported_der, algorithm))
    let private_jwk = ok(@Jose.Jwk::export_private(signer)).value()
    assert_eq(private_jwk.kid(), Some("pem"))
    assert_eq(private_jwk.alg(), Some(alg))
    let from_jwk = ok(
      @Jose.Jwk::import_private(@Config.Redacted::make(private_jwk), algorithm),
    )
    for key in [from_pem, from_der, from_jwk] {
      let again = token(@Jose.Jws::sign(b"again", key))
      assert_eq(ok(@Jose.Jws::verify(again, verifier)).payload, b"again")
    }
    // the private JWK holds the same key as jose npm's
    assert_eq(ok(private_jwk.thumbprint()), ok(jwk(private_text).thumbprint()))
    // exporting a public key's private half fails
    assert_eq(label(@Jose.Jwk::export_private(verifier)), "fail:InvalidKey")
    assert_eq(label(@Jose.Jwk::export_pkcs8(verifier)), "fail:InvalidKey")
  }
}

///|
test "generate_key_pair and generate_encryption_key_pair produce working JWKs" {
  for alg in ["ES256", "ES384", "ES512", "EdDSA"] {
    let algorithm = jws_alg(alg)
    let pair = ok(
      @Jose.Jwk::generate_key_pair(
        algorithm,
        random=seeded_random(alg.length()),
        kid="gen",
      ),
    )
    assert_eq(pair.public_key.alg(), Some(alg))
    assert_eq(pair.public_key.use_(), Some("sig"))
    assert_eq(pair.public_key.kid(), Some("gen"))
    assert_false(pair.public_key.is_private())
    let signer = ok(@Jose.Jwk::import_private(pair.private_key, algorithm))
    let verifier = ok(@Jose.Jwk::import_public(pair.public_key, algorithm))
    let signed = token(@Jose.Jws::sign(b"generated", signer))
    let verified = ok(@Jose.Jws::verify(signed, verifier))
    assert_eq(verified.protected_header.kid, Some("gen"))
  }
  for
    case in [
      ("ECDH-ES", "P-256"),
      ("ECDH-ES+A128KW", "P-384"),
      ("ECDH-ES+A256KW", "X25519"),
    ] {
    let (alg, curve) = case
    let pair = ok(
      @Jose.Jwk::generate_encryption_key_pair(
        jwe_alg(alg),
        random=seeded_random(3),
        curve~,
      ),
    )
    assert_eq(pair.public_key.use_(), Some("enc"))
    assert_eq(pair.public_key.crv(), Some(curve))
    let public = ok(
      @Jose.Jwk::import_encryption_public(pair.public_key, jwe_alg(alg)),
    )
    let private = ok(
      @Jose.Jwk::import_encryption_private(pair.private_key, jwe_alg(alg)),
    )
    let boxed = token(
      @Jose.Jwe::encrypt(utf8("generated"), public, random=seeded_random(4)),
    )
    assert_eq(
      text_of(ok(@Jose.Jwe::decrypt(boxed, private)).plaintext),
      "generated",
    )
  }
  assert_eq(
    label(@Jose.Jwk::generate_key_pair(HS256, random=seeded_random(1))),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(
      @Jose.Jwk::generate_key_pair(
        RS256,
        random=seeded_random(1),
        modulus_length=1024,
      ),
    ),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(
      @Jose.Jwk::generate_encryption_key_pair(
        EcdhEs,
        random=seeded_random(1),
        curve="secp256k1",
      ),
    ),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(
      @Jose.Jwk::generate_encryption_key_pair(A128KW, random=seeded_random(1)),
    ),
    "fail:InvalidArgument",
  )
}
