///|
fn[T] as_failure_tag(o : @Concurrent.Outcome[T, @Crypto.CryptoError]) -> String {
  match o {
    Failure(e) => e.reason().tag()
    Success(_) => "success"
    _ => "other"
  }
}

///|
/// Encode, decode under the same algorithm, encode again: both encodings match.
fn[D : Eq] as_round_trip_private(
  format : @Crypto.KeyFormat[D],
  key : @Crypto.PrivateKey,
) -> Unit raise {
  let encoded = nx_ok("\{format.name()} encode \{key}", format.encode(key))
  let decoded = nx_ok(
    "\{format.name()} decode \{key}",
    format.decode_private(key.algorithm(), encoded),
  )
  assert_eq(decoded.algorithm(), key.algorithm())
  let again = nx_ok("\{format.name()} re-encode", format.encode(decoded))
  assert_true(again == encoded)
}

///|
fn[D : Eq] as_round_trip_public(
  format : @Crypto.KeyFormat[D],
  key : @Crypto.PublicKey,
) -> Unit raise {
  let encoded = nx_ok("\{format.name()} encode \{key}", format.encode(key))
  let decoded = nx_ok(
    "\{format.name()} decode \{key}",
    format.decode_public(key.algorithm(), encoded),
  )
  assert_eq(decoded.algorithm(), key.algorithm())
  let again = nx_ok("\{format.name()} re-encode", format.encode(decoded))
  assert_true(again == encoded)
}

///|
/// One key pair of every asymmetric family (RSA at 1024 bits to keep tests fast).
fn as_all_pairs() -> Array[(@Crypto.PrivateKey, @Crypto.PublicKey)] raise {
  let random = @Crypto.SecureRandom::deterministic(seed=7)
  let signer = @Crypto.Signature::make(random)
  let ka = @Crypto.KeyAgreement::make(random)
  let kw = @Crypto.KeyWrap::make(random)
  let out : Array[(@Crypto.PrivateKey, @Crypto.PublicKey)] = []
  for
    alg in [
      @Crypto.SignatureAlgorithm::Ed25519,
      Ecdsa(P256),
      Ecdsa(P384),
      Ecdsa(P521),
      @Crypto.SignatureAlgorithm::rsa_pss(Sha256, modulus_length=1024),
    ] {
    let pair = nx_ok("generate", signer.generate_key_pair(alg))
    out.push((Signature(pair.private_key), Signature(pair.public_key)))
  }
  for
    alg in [
      @Crypto.KeyAgreementAlgorithm::X25519,
      Ecdh(P256),
      Ecdh(P384),
      Ecdh(P521),
    ] {
    let pair = ka.generate_key_pair(alg)
    out.push((KeyAgreement(pair.private_key), KeyAgreement(pair.public_key)))
  }
  let oaep = nx_ok(
    "generate oaep",
    kw.generate_key_pair(@Crypto.RsaOaep::new(Sha256, modulus_length=1024)),
  )
  out.push((KeyWrap(oaep.private_key), KeyWrap(oaep.public_key)))
  out
}

///|
test "KeyFormat round-trips every key type through SPKI, PKCS#8, PEM and JWK" {
  let pairs = as_all_pairs()
  assert_eq(pairs.length(), 10)
  for pair in pairs {
    let (sk, pk) = pair
    as_round_trip_private(@Crypto.KeyFormat::pkcs8(), sk)
    as_round_trip_private(@Crypto.KeyFormat::pkcs8().pem(), sk)
    as_round_trip_private(@Crypto.KeyFormat::jwk(), sk)
    as_round_trip_public(@Crypto.KeyFormat::spki(), pk)
    as_round_trip_public(@Crypto.KeyFormat::spki().pem(), pk)
    as_round_trip_public(@Crypto.KeyFormat::jwk(), pk)
    // The PEM armour uses the RFC 7468 labels.
    let pem = nx_ok("pem", @Crypto.KeyFormat::pkcs8().pem().encode(sk))
    assert_true(pem.has_prefix("-----BEGIN PRIVATE KEY-----\n"))
    let pub_pem = nx_ok("pem", @Crypto.KeyFormat::spki().pem().encode(pk))
    assert_true(pub_pem.has_prefix("-----BEGIN PUBLIC KEY-----\n"))
    // Roles and algorithms are checked on decode.
    let der = nx_ok("pkcs8", @Crypto.KeyFormat::pkcs8().encode(sk))
    let spki = nx_ok("spki", @Crypto.KeyFormat::spki().encode(pk))
    assert_eq(
      as_failure_tag(
        @Crypto.KeyFormat::spki().decode_public(pk.algorithm(), der),
      ),
      "InvalidKey",
    )
    assert_eq(
      as_failure_tag(
        @Crypto.KeyFormat::pkcs8().decode_private(sk.algorithm(), spki),
      ),
      "InvalidKey",
    )
    // Like Effect, a public JWK must not carry the private member d.
    let jwk = nx_ok("jwk", @Crypto.KeyFormat::jwk().encode(sk))
    assert_eq(
      as_failure_tag(
        @Crypto.KeyFormat::jwk().decode_public(pk.algorithm(), jwk),
      ),
      "InvalidKey",
    )
    let public_jwk : @Crypto.JsonWebKey = nx_ok(
      "jwk",
      @Crypto.KeyFormat::jwk().encode(pk),
    )
    assert_eq(public_jwk.d, None)
    assert_eq(public_jwk.kty, jwk.kty)
    // Writing a private key as SPKI, or a public key as PKCS#8, is refused.
    assert_eq(
      as_failure_tag(@Crypto.KeyFormat::spki().encode(sk)),
      "InvalidKey",
    )
    assert_eq(
      as_failure_tag(@Crypto.KeyFormat::pkcs8().encode(pk)),
      "InvalidKey",
    )
  }
}

///|
/// Algorithms that share one key encoding.
fn as_material(a : @Crypto.AsymmetricAlgorithm) -> String {
  match a {
    Signature(Ed25519) => "ed25519"
    KeyAgreement(X25519) => "x25519"
    Signature(Ecdsa(c)) | KeyAgreement(Ecdh(c)) => "ec \{c}"
    _ => "rsa"
  }
}

///|
test "KeyFormat rejects keys of another algorithm" {
  let pairs = as_all_pairs()
  for i, a in pairs {
    let spki = nx_ok("spki", @Crypto.KeyFormat::spki().encode(a.1))
    let pkcs8 = nx_ok("pkcs8", @Crypto.KeyFormat::pkcs8().encode(a.0))
    let jwk = nx_ok("jwk", @Crypto.KeyFormat::jwk().encode(a.0))
    for j, b in pairs {
      let other = b.1.algorithm()
      // Same key material under another name of the same family is fine
      // (RSA keys serve PSS, PKCS#1 v1.5 and OAEP; EC keys serve ECDSA and ECDH).
      if i == j || as_material(a.1.algorithm()) == as_material(other) {
        continue
      }
      assert_eq(
        as_failure_tag(@Crypto.KeyFormat::spki().decode_public(other, spki)),
        "InvalidKey",
      )
      assert_eq(
        as_failure_tag(@Crypto.KeyFormat::pkcs8().decode_private(other, pkcs8)),
        "InvalidKey",
      )
      assert_eq(
        as_failure_tag(@Crypto.KeyFormat::jwk().decode_private(other, jwk)),
        "InvalidKey",
      )
    }
  }
}

///|
test "KeyFormat reads PKCS#1 and SEC1 but does not write them" {
  let pairs = as_all_pairs()
  let (rsa_sk, _) = pairs[4]
  let (ec_sk, _) = pairs[1]
  assert_eq(
    as_failure_tag(@Crypto.KeyFormat::pkcs1().encode(rsa_sk)),
    "InvalidKey",
  )
  assert_eq(
    as_failure_tag(@Crypto.KeyFormat::sec1().encode(ec_sk)),
    "InvalidKey",
  )
  // Node's "pkcs1" PEM export of an RSA key (RSA PRIVATE KEY) is read directly;
  // SEC1 (EC PRIVATE KEY) is covered by the Node ECDSA fixtures.
  let r = nx_row("rsa_pkcs1")[0]
  let alg = @Crypto.SignatureAlgorithm::rsa_pkcs1v15(
    Sha256,
    modulus_length=2048,
  )
  let from_pkcs1 = nx_ok(
    "pkcs1",
    @Crypto.KeyFormat::pkcs1()
    .pem()
    .decode_private(Signature(alg), nx_text(r[6])),
  )
  assert_eq(from_pkcs1.algorithm(), Signature(alg))
  // A PKCS#1 private key read as SPKI or as the wrong PEM label fails.
  assert_eq(
    as_failure_tag(
      @Crypto.KeyFormat::pkcs8()
      .pem()
      .decode_private(Signature(alg), nx_text(r[6])),
    ),
    "InvalidKey",
  )
}

///|
test "KeyFormat JWK secrets and malformed input" {
  let secret = nx_ok(
    "import",
    @Crypto.SecretAlgorithm::Mac(HmacSha256).import_key(
      Bytes::make(32, b'\x2a'),
    ),
  )
  let jwk : @Crypto.JsonWebKey = nx_ok(
    "jwk",
    @Crypto.KeyFormat::jwk().encode(secret),
  )
  assert_eq(jwk.kty, Some("oct"))
  // Like Effect, written secret JWKs carry only kty and k.
  assert_eq(jwk.alg, None)
  assert_eq(jwk.k, Some("KioqKioqKioqKioqKioqKioqKioqKioqKioqKioqKio"))
  let back = nx_ok(
    "decode",
    @Crypto.KeyFormat::jwk().decode_secret(Mac(HmacSha256), jwk),
  )
  assert_eq(back.to_bytes(), secret.to_bytes())
  // Secrets are JWK only.
  assert_eq(
    as_failure_tag(@Crypto.KeyFormat::pkcs8().encode(secret)),
    "InvalidKey",
  )
  assert_eq(
    as_failure_tag(
      @Crypto.KeyFormat::pkcs8().decode_secret(Mac(HmacSha256), b"\x30\x00"),
    ),
    "InvalidKey",
  )
  // Malformed JWKs: wrong kty, bad base64url, missing members.
  let ed = @Crypto.AsymmetricAlgorithm::Signature(Ed25519)
  for
    bad in [
      @Crypto.JsonWebKey::new(kty="EC", crv="Ed25519", x="AAAA"),
      @Crypto.JsonWebKey::new(kty="OKP", crv="Ed25519", x="not base64url!"),
      @Crypto.JsonWebKey::new(kty="OKP", crv="Ed25519"),
      @Crypto.JsonWebKey::new(kty="OKP", crv="X25519", x="AAAA"),
      @Crypto.JsonWebKey::new(kty="OKP", crv="Ed25519", x="AAAA"),
    ] {
    assert_eq(
      as_failure_tag(@Crypto.KeyFormat::jwk().decode_public(ed, bad)),
      "InvalidKey",
    )
  }
  // Malformed DER and PEM.
  for bad in [b"", b"\x30", b"\x30\x03\x02\x01\x00", b"\x04\x00"] {
    assert_eq(
      as_failure_tag(@Crypto.KeyFormat::spki().decode_public(ed, bad)),
      "InvalidKey",
    )
  }
  for
    bad in [
      "", "-----BEGIN PUBLIC KEY-----\nAAAA\n", "-----BEGIN PUBLIC KEY-----\n!!!!\n-----END PUBLIC KEY-----\n",
      "-----BEGIN RSA PUBLIC KEY-----\nMAA=\n-----END RSA PUBLIC KEY-----\n",
    ] {
    assert_eq(
      as_failure_tag(@Crypto.KeyFormat::spki().pem().decode_public(ed, bad)),
      "InvalidKey",
    )
  }
  // JWK json round trip keeps "use" under its JSON name.
  let with_use = @Crypto.JsonWebKey::new(kty="oct", k="AAAA", use_="enc")
  let json = @json.ToJson::to_json(with_use).stringify()
  assert_true(json.contains("\"use\":\"enc\""))
  let parsed : @Crypto.JsonWebKey = @json.from_json(@json.parse(json))
  assert_true(parsed == with_use)
}

///|
test "Signature service errors and tamper detection" {
  let random = @Crypto.SecureRandom::deterministic(seed=11)
  let signer = @Crypto.Signature::make(random)
  let msg = b"message"
  for
    alg in [
      @Crypto.SignatureAlgorithm::Ed25519,
      Ecdsa(P256),
      @Crypto.SignatureAlgorithm::rsa_pkcs1v15(Sha256, modulus_length=1024),
    ] {
    let pair = nx_ok("generate", signer.generate_key_pair(alg))
    let sig = nx_ok("sign", signer.sign(pair.private_key, msg))
    assert_eq(signer.verify(pair.public_key, sig, msg), Success(true))
    assert_eq(signer.verify(pair.public_key, sig, b"messagf"), Success(false))
    let tampered = sig.to_fixedarray()
    tampered[tampered.length() / 2] = tampered[tampered.length() / 2] ^ 1
    assert_eq(
      signer.verify(pair.public_key, Bytes::from_array(tampered), msg),
      Success(false),
    )
    assert_eq(signer.verify(pair.public_key, b"", msg), Success(false))
    // Keys never render their bytes.
    let shown = "\{pair.private_key} \{pair.public_key}"
    assert_false(shown.contains(@hex.encode(pair.public_key.to_bytes())))
  }
  // Hedged ECDSA differs per call; deterministic ECDSA (RFC 6979) repeats.
  let ec = nx_ok("generate", signer.generate_key_pair(Ecdsa(P256)))
  assert_not_eq(
    nx_ok("sign", signer.sign(ec.private_key, msg)),
    nx_ok("sign", signer.sign(ec.private_key, msg)),
  )
  let det = @Crypto.Signature::make(random, deterministic_ecdsa=true)
  assert_eq(
    nx_ok("sign", det.sign(ec.private_key, msg)),
    nx_ok("sign", det.sign(ec.private_key, msg)),
  )
  // Argument checks.
  assert_eq(
    as_failure_tag(
      signer.generate_key_pair(
        @Crypto.SignatureAlgorithm::rsa_pss(Sha256, modulus_length=1000),
      ),
    ),
    "InvalidArgument",
  )
  assert_eq(
    as_failure_tag(@Crypto.Signature::public_key(Ed25519, b"short")),
    "InvalidKey",
  )
  assert_eq(
    as_failure_tag(
      @Crypto.Signature::public_key(Ecdsa(P256), Bytes::make(65, b'\x04')),
    ),
    "InvalidKey",
  )
  assert_eq(
    as_failure_tag(
      @Crypto.Signature::private_key(Ed25519, Bytes::make(31, b'\x00')),
    ),
    "InvalidKey",
  )
  // An MD5 RSA signature is refused as unsupported.
  let rsa = nx_ok(
    "generate",
    signer.generate_key_pair(
      @Crypto.SignatureAlgorithm::rsa_pkcs1v15(Sha256, modulus_length=1024),
    ),
  )
  let md5_key = nx_ok(
    "pkcs8",
    @Crypto.KeyFormat::pkcs8().decode_private(
      Signature(
        @Crypto.SignatureAlgorithm::rsa_pkcs1v15(Md5, modulus_length=1024),
      ),
      nx_ok("encode", @Crypto.KeyFormat::pkcs8().encode(rsa.private_key)),
    ),
  )
  guard md5_key is Signature(md5_key) else { fail("role") }
  assert_eq(as_failure_tag(signer.sign(md5_key, msg)), "Unsupported")
  // A PSS salt too long for the modulus is an argument error.
  let pss_key = nx_ok(
    "pkcs8",
    @Crypto.KeyFormat::pkcs8().decode_private(
      Signature(
        @Crypto.SignatureAlgorithm::rsa_pss(
          Sha512,
          modulus_length=1024,
          salt_length=100,
        ),
      ),
      nx_ok("encode", @Crypto.KeyFormat::pkcs8().encode(rsa.private_key)),
    ),
  )
  guard pss_key is Signature(pss_key) else { fail("role") }
  assert_eq(as_failure_tag(signer.sign(pss_key, msg)), "InvalidArgument")
}

///|
test "KeyAgreement errors" {
  let ka = @Crypto.KeyAgreement::make(
    @Crypto.SecureRandom::deterministic(seed=3),
  )
  let x = ka.generate_key_pair(X25519)
  let p = ka.generate_key_pair(Ecdh(P256))
  let q = ka.generate_key_pair(Ecdh(P384))
  assert_eq(
    as_failure_tag(ka.derive_shared_secret(x.private_key, p.public_key)),
    "InvalidKey",
  )
  assert_eq(
    as_failure_tag(ka.derive_shared_secret(p.private_key, q.public_key)),
    "InvalidKey",
  )
  // A low-order X25519 peer gives an all-zero secret, which is refused.
  let zero_peer = nx_ok(
    "public",
    @Crypto.KeyAgreement::public_key(X25519, Bytes::make(32, b'\x00')),
  )
  assert_eq(
    as_failure_tag(ka.derive_shared_secret(x.private_key, zero_peer)),
    "InvalidKey",
  )
  // Points off the curve are rejected when the key is built.
  let off_curve = Bytes::makei(65, i => if i == 0 { b'\x04' } else { b'\x01' })
  assert_eq(
    as_failure_tag(@Crypto.KeyAgreement::public_key(Ecdh(P256), off_curve)),
    "InvalidKey",
  )
  assert_eq(x.private_key.algorithm().secret_length(), 32)
  assert_eq(
    nx_ok(
      "ab",
      ka.derive_shared_secret(p.private_key, ka.public_key_of(p.private_key)),
    ).length(),
    32,
  )
}

///|
test "KeyWrap with RSA-OAEP" {
  let random = @Crypto.SecureRandom::deterministic(seed=5)
  let kw = @Crypto.KeyWrap::make(random)
  let pair = nx_ok(
    "generate",
    kw.generate_key_pair(@Crypto.RsaOaep::new(Sha256, modulus_length=1024)),
  )
  let secret = nx_ok(
    "import",
    @Crypto.SecretAlgorithm::Aead(Aes128Gcm).import_key(
      Bytes::make(16, b'\x07'),
    ),
  )
  let wrapped = nx_ok("wrap", kw.wrap(pair.public_key, secret))
  assert_eq(wrapped.length(), 128)
  // OAEP is randomised.
  assert_not_eq(wrapped, nx_ok("wrap", kw.wrap(pair.public_key, secret)))
  let back = nx_ok(
    "unwrap",
    kw.unwrap(pair.private_key, Aead(Aes128Gcm), wrapped),
  )
  assert_eq(back.to_bytes(), secret.to_bytes())
  // Tampering and the wrong algorithm both fail without saying why.
  let tampered = wrapped.to_fixedarray()
  tampered[5] = tampered[5] ^ 0x80
  assert_eq(
    as_failure_tag(
      kw.unwrap(pair.private_key, Aead(Aes128Gcm), Bytes::from_array(tampered)),
    ),
    "DecryptionFailed",
  )
  assert_eq(
    as_failure_tag(kw.unwrap(pair.private_key, Aead(Aes256Gcm), wrapped)),
    "InvalidKey",
  )
  assert_eq(
    as_failure_tag(
      kw.generate_key_pair(@Crypto.RsaOaep::new(Sha256, modulus_length=512)),
    ),
    "InvalidArgument",
  )
  assert_eq(@Crypto.RsaOaep::sha1().name(), "rsaOaepSha1")
  assert_false(
    "\{pair.private_key}".contains(@hex.encode(pair.public_key.to_bytes())),
  )
}

///|
test "SecureRandom::system draws from the platform" {
  match @Crypto.SecureRandom::system() {
    Success(r) => {
      let a = nx_ok("bytes", r.random_bytes(32))
      let b = nx_ok("bytes", r.random_bytes(32))
      assert_eq(a.length(), 32)
      assert_not_eq(a, b)
      // Enough output to cross the 64 KiB reseed interval stays unique.
      let seen = Map([])
      for _ in 0..<200 {
        let block = nx_ok("bytes", r.random_bytes(512))
        assert_true(seen.get(block) is None)
        seen.set(block, true)
      }
      assert_eq(r.uuid_v4().length(), 36)
    }
    Failure(e) => assert_true(e.reason() is Unsupported(..))
    _ => fail("unexpected outcome")
  }
}
