///|
fn ji_hex(text : String) -> Bytes {
  let digit = (c : Char) => {
    let v = c.to_int()
    if v >= '0'.to_int() && v <= '9'.to_int() {
      v - '0'.to_int()
    } else {
      v - 'a'.to_int() + 10
    }
  }
  let chars = text.to_array()
  Bytes::makei(chars.length() / 2, i => {
    (digit(chars[2 * i]) * 16 + digit(chars[2 * i + 1])).to_byte()
  })
}

///|
fn ji_label(c : JweImportCase) -> String {
  c.alg + "/" + c.crv
}

///|
/// The token this package emits to the imported SPKI key with a fixed seed.
fn ji_moonbit_token(c : JweImportCase) -> String {
  let public = ok(
    @Jose.Jwk::import_encryption_spki_pem(c.spki_pem, jwe_alg(c.alg)),
  )
  token(
    @Jose.Jwe::encrypt(
      utf8("moonbit to jose npm: " + ji_label(c)),
      public,
      random=@Crypto.SecureRandom::deterministic(seed=7UL),
      encryption=jwe_enc(c.enc),
    ),
  )
}

///|
test "JWE keys imported from jose npm SPKI / PKCS#8 (PEM and DER) decrypt npm tokens" {
  for c in jwe_import_cases {
    let alg = jwe_alg(c.alg)
    let pem_key = ok(
      @Jose.Jwk::import_encryption_pkcs8_pem(
        @Config.Redacted::make(c.pkcs8_pem),
        alg,
        kid="k1",
      ),
    )
    let der_key = ok(
      @Jose.Jwk::import_encryption_pkcs8(
        @Config.Redacted::make(ji_hex(c.pkcs8_der)),
        alg,
      ),
    )
    for key in [pem_key, der_key] {
      let decrypted = ok(@Jose.Jwe::decrypt(c.npm_token, key))
      assert_eq(text_of(decrypted.plaintext), c.plaintext, msg=ji_label(c))
      assert_eq(decrypted.protected_header.enc, jwe_enc(c.enc))
    }
    assert_eq(pem_key.kid(), Some("k1"))
    // the PEM and DER SPKI forms are the same key, and re-export to jose's DER
    let spki_pem = ok(@Jose.Jwk::import_encryption_spki_pem(c.spki_pem, alg))
    let spki_der = ok(
      @Jose.Jwk::import_encryption_spki(ji_hex(c.spki_der), alg),
    )
    assert_eq(
      ok(@Jose.Jwk::export_encryption_spki(spki_pem)),
      ji_hex(c.spki_der),
    )
    assert_eq(
      ok(@Jose.Jwk::export_encryption_spki(spki_der)),
      ji_hex(c.spki_der),
    )
    assert_eq(
      ok(@Jose.Jwk::export_encryption_spki(der_key)),
      ji_hex(c.spki_der),
    )
    assert_eq(
      ok(@Jose.Jwk::export_encryption_spki_pem(spki_der)).trim().to_owned(),
      c.spki_pem.trim().to_owned(),
    )
    // a public key cannot decrypt
    assert_eq(
      label(@Jose.Jwe::decrypt(c.npm_token, spki_der)),
      "fail:InvalidKey",
    )
  }
}

///|
test "JWE tokens to an imported SPKI key decrypt with jose npm (pinned) and here" {
  for c in jwe_import_cases {
    let fresh = ji_moonbit_token(c)
    assert_eq(fresh, c.moonbit_token, msg=ji_label(c))
    let private = ok(
      @Jose.Jwk::import_encryption_pkcs8_pem(
        @Config.Redacted::make(c.pkcs8_pem),
        jwe_alg(c.alg),
      ),
    )
    assert_eq(
      text_of(ok(@Jose.Jwe::decrypt(fresh, private)).plaintext),
      "moonbit to jose npm: " + ji_label(c),
    )
  }
}

///|
test "PKCS#8 export of an imported JWE key round-trips" {
  for c in jwe_import_cases {
    let alg = jwe_alg(c.alg)
    let key = ok(
      @Jose.Jwk::import_encryption_pkcs8_pem(
        @Config.Redacted::make(c.pkcs8_pem),
        alg,
      ),
    )
    let der = ok(@Jose.Jwk::export_encryption_pkcs8(key)).value()
    let again = ok(
      @Jose.Jwk::import_encryption_pkcs8(@Config.Redacted::make(der), alg),
    )
    assert_eq(
      text_of(ok(@Jose.Jwe::decrypt(c.npm_token, again)).plaintext),
      c.plaintext,
    )
    let pem = ok(@Jose.Jwk::export_encryption_pkcs8_pem(key)).value()
    assert_true(pem.has_prefix("-----BEGIN PRIVATE KEY-----"))
    // the public half of a private key exports like the SPKI key
    assert_eq(ok(@Jose.Jwk::export_encryption_spki(again)), ji_hex(c.spki_der))
  }
}

///|
test "JWE key import rejects keys of the wrong family" {
  let rsa = jwe_import_cases[0]
  let p256 = jwe_import_cases[2]
  // an RSA key for ECDH-ES, an EC key for RSA-OAEP
  assert_eq(
    label(@Jose.Jwk::import_encryption_spki_pem(rsa.spki_pem, EcdhEs)),
    "fail:InvalidKey",
  )
  assert_eq(
    label(
      @Jose.Jwk::import_encryption_pkcs8_pem(
        @Config.Redacted::make(p256.pkcs8_pem),
        RsaOaep256,
      ),
    ),
    "fail:InvalidKey",
  )
  // a symmetric algorithm, a private key where a public one is expected
  assert_eq(
    label(@Jose.Jwk::import_encryption_spki_pem(p256.spki_pem, A128KW)),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(@Jose.Jwk::import_encryption_spki_pem(p256.pkcs8_pem, EcdhEs)),
    "fail:InvalidKey",
  )
  assert_eq(
    label(@Jose.Jwk::import_encryption_spki(b"\x30\x00", RsaOaep)),
    "fail:InvalidKey",
  )
  // an imported key keeps the algorithm it was imported for
  let oaep = ok(
    @Jose.Jwk::import_encryption_pkcs8_pem(
      @Config.Redacted::make(rsa.pkcs8_pem),
      RsaOaep256,
    ),
  )
  assert_eq(
    label(@Jose.Jwe::decrypt(rsa.npm_token, oaep)),
    "fail:AlgorithmNotAllowed",
  )
}
