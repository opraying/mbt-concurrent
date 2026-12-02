///|
fn[T] nx_ok(
  label : String,
  o : @Concurrent.Outcome[T, @Crypto.CryptoError],
) -> T raise {
  match o {
    Success(v) => v
    Failure(e) => fail("\{label}: \{e}")
    _ => fail("\{label}: not a success")
  }
}

///|
fn nx_jwk(s : StringView) -> @Crypto.JsonWebKey raise {
  @json.from_json(@json.parse(s))
}

///|
fn nx_text(s : StringView) -> String raise {
  @utf8.decode(wp_hex(s))
}

///|
fn nx_curve(s : StringView) -> @Crypto.EcCurve raise {
  match s {
    "P-256" => P256
    "P-384" => P384
    "P-521" => P521
    _ => fail("unknown curve \{s}")
  }
}

///|
fn nx_sig_private(
  format : @Crypto.KeyFormat[Bytes],
  algorithm : @Crypto.SignatureAlgorithm,
  der : Bytes,
) -> @Crypto.SignaturePrivateKey raise {
  match
    nx_ok(
      "\{format.name()} private",
      format.decode_private(Signature(algorithm), der),
    ) {
    Signature(k) => k
    _ => fail("not a signature key")
  }
}

///|
fn nx_sig_public(
  algorithm : @Crypto.SignatureAlgorithm,
  der : Bytes,
) -> @Crypto.SignaturePublicKey raise {
  match
    nx_ok(
      "spki public",
      @Crypto.KeyFormat::spki().decode_public(Signature(algorithm), der),
    ) {
    Signature(k) => k
    _ => fail("not a signature key")
  }
}

///|
fn nx_ka_private(
  algorithm : @Crypto.KeyAgreementAlgorithm,
  decoded : @Concurrent.Outcome[@Crypto.PrivateKey, @Crypto.CryptoError],
) -> @Crypto.KeyAgreementPrivateKey raise {
  match nx_ok("\{algorithm} private", decoded) {
    KeyAgreement(k) => k
    _ => fail("not a key agreement key")
  }
}

///|
fn nx_ka_public(
  algorithm : @Crypto.KeyAgreementAlgorithm,
  der : Bytes,
) -> @Crypto.KeyAgreementPublicKey raise {
  match
    nx_ok(
      "spki public",
      @Crypto.KeyFormat::spki().decode_public(KeyAgreement(algorithm), der),
    ) {
    KeyAgreement(k) => k
    _ => fail("not a key agreement key")
  }
}

///|
/// The JWK members that carry key material must match Node's export exactly.
fn nx_same_jwk(
  ours : @Crypto.JsonWebKey,
  node : @Crypto.JsonWebKey,
) -> Unit raise {
  assert_eq(ours.kty, node.kty)
  assert_eq(ours.crv, node.crv)
  assert_eq(ours.x, node.x)
  assert_eq(ours.y, node.y)
  assert_eq(ours.d, node.d)
  assert_eq(ours.n, node.n)
  assert_eq(ours.e, node.e)
  assert_eq(ours.p, node.p)
  assert_eq(ours.q, node.q)
  assert_eq(ours.dp, node.dp)
  assert_eq(ours.dq, node.dq)
  assert_eq(ours.qi, node.qi)
}

///|
fn nx_row(kind : String) -> Array[Array[StringView]] {
  wp_rows(node_webcrypto_rows).filter(r => r[0] == kind)
}

///|
test "node webcrypto ed25519 keys and signatures" {
  let rows = nx_row("ed25519")
  assert_eq(rows.length(), 1)
  let r = rows[0]
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  let alg = @Crypto.SignatureAlgorithm::Ed25519
  let sk = nx_sig_private(@Crypto.KeyFormat::pkcs8(), alg, wp_hex(r[1]))
  let pk = nx_sig_public(alg, wp_hex(r[2]))
  let msg = wp_hex(r[4])
  // Ed25519 is deterministic: our signature is byte-identical to Node's.
  assert_eq(nx_ok("sign", signer.sign(sk, msg)), wp_hex(r[5]))
  assert_true(nx_ok("verify", signer.verify(pk, wp_hex(r[5]), msg)))
  assert_eq(signer.public_key_of(sk).to_bytes(), pk.to_bytes())
  // Re-encoding gives Node's exact DER, PEM and JWK.
  assert_eq(nx_ok("pkcs8", @Crypto.KeyFormat::pkcs8().encode(sk)), wp_hex(r[1]))
  assert_eq(nx_ok("spki", @Crypto.KeyFormat::spki().encode(pk)), wp_hex(r[2]))
  assert_eq(
    nx_ok("pem", @Crypto.KeyFormat::pkcs8().pem().encode(sk)),
    nx_text(r[6]),
  )
  let jwk = nx_jwk(r[3])
  nx_same_jwk(nx_ok("jwk", @Crypto.KeyFormat::jwk().encode(sk)), jwk)
  guard nx_ok(
      "jwk private",
      @Crypto.KeyFormat::jwk().decode_private(Signature(alg), jwk),
    )
    is Signature(from_jwk) else {
    fail("jwk role")
  }
  assert_eq(from_jwk.to_bytes(), sk.to_bytes())
  guard nx_ok(
      "pem private",
      @Crypto.KeyFormat::pkcs8()
      .pem()
      .decode_private(Signature(alg), nx_text(r[6])),
    )
    is Signature(from_pem) else {
    fail("pem role")
  }
  assert_eq(from_pem.to_bytes(), sk.to_bytes())
}

///|
test "node webcrypto x25519 shared secret" {
  let r = nx_row("x25519")[0]
  let alg = @Crypto.KeyAgreementAlgorithm::X25519
  let ka = @Crypto.KeyAgreement::make(@Crypto.SecureRandom::deterministic())
  let a = nx_ka_private(
    alg,
    @Crypto.KeyFormat::pkcs8().decode_private(KeyAgreement(alg), wp_hex(r[1])),
  )
  let b = nx_ka_private(
    alg,
    @Crypto.KeyFormat::pkcs8().decode_private(KeyAgreement(alg), wp_hex(r[3])),
  )
  let a_pub = nx_ka_public(alg, wp_hex(r[2]))
  let b_pub = nx_ka_public(alg, wp_hex(r[4]))
  let shared = wp_hex(r[5])
  assert_eq(nx_ok("a.b", ka.derive_shared_secret(a, b_pub)), shared)
  assert_eq(nx_ok("b.a", ka.derive_shared_secret(b, a_pub)), shared)
  assert_eq(nx_ok("pkcs8", @Crypto.KeyFormat::pkcs8().encode(a)), wp_hex(r[1]))
  assert_eq(
    nx_ok("spki", @Crypto.KeyFormat::spki().encode(b_pub)),
    wp_hex(r[4]),
  )
  let jwk = nx_jwk(r[6])
  nx_same_jwk(nx_ok("jwk", @Crypto.KeyFormat::jwk().encode(a)), jwk)
  let from_jwk = nx_ka_private(
    alg,
    @Crypto.KeyFormat::jwk().decode_private(KeyAgreement(alg), jwk),
  )
  assert_eq(
    nx_ok("jwk derive", ka.derive_shared_secret(from_jwk, b_pub)),
    shared,
  )
}

///|
test "node webcrypto ecdsa keys and signatures" {
  let rows = nx_row("ecdsa")
  assert_eq(rows.length(), 3)
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  for r in rows {
    let alg = @Crypto.SignatureAlgorithm::Ecdsa(nx_curve(r[1]))
    let sk = nx_sig_private(@Crypto.KeyFormat::pkcs8(), alg, wp_hex(r[2]))
    let pk = nx_sig_public(alg, wp_hex(r[3]))
    let msg = wp_hex(r[5])
    assert_true(nx_ok("verify node sig", signer.verify(pk, wp_hex(r[6]), msg)))
    let ours = nx_ok("sign", signer.sign(sk, msg))
    assert_true(nx_ok("verify own sig", signer.verify(pk, ours, msg)))
    assert_eq(signer.public_key_of(sk).to_bytes(), pk.to_bytes())
    assert_eq(
      nx_ok("pkcs8", @Crypto.KeyFormat::pkcs8().encode(sk)),
      wp_hex(r[2]),
    )
    assert_eq(nx_ok("spki", @Crypto.KeyFormat::spki().encode(pk)), wp_hex(r[3]))
    // Raw uncompressed point, SEC1 PEM and an SPKI holding the compressed point.
    let raw = nx_ok("raw", @Crypto.Signature::public_key(alg, wp_hex(r[8])))
    assert_eq(raw.to_bytes(), pk.to_bytes())
    guard nx_ok(
        "sec1 pem",
        @Crypto.KeyFormat::sec1()
        .pem()
        .decode_private(Signature(alg), nx_text(r[7])),
      )
      is Signature(from_sec1) else {
      fail("sec1 role")
    }
    assert_eq(from_sec1.to_bytes(), sk.to_bytes())
    let compressed = nx_sig_public(alg, wp_hex(r[9]))
    assert_eq(compressed.to_bytes(), pk.to_bytes())
    let jwk = nx_jwk(r[4])
    nx_same_jwk(nx_ok("jwk", @Crypto.KeyFormat::jwk().encode(sk)), jwk)
    guard nx_ok(
        "jwk private",
        @Crypto.KeyFormat::jwk().decode_private(Signature(alg), jwk),
      )
      is Signature(from_jwk) else {
      fail("jwk role")
    }
    assert_eq(from_jwk.to_bytes(), sk.to_bytes())
  }
}

///|
test "node webcrypto ecdh shared secrets" {
  let rows = nx_row("ecdh")
  assert_eq(rows.length(), 3)
  let ka = @Crypto.KeyAgreement::make(@Crypto.SecureRandom::deterministic())
  for r in rows {
    let alg = @Crypto.KeyAgreementAlgorithm::Ecdh(nx_curve(r[1]))
    let a = nx_ka_private(
      alg,
      @Crypto.KeyFormat::pkcs8().decode_private(KeyAgreement(alg), wp_hex(r[2])),
    )
    let b_pub = nx_ka_public(alg, wp_hex(r[3]))
    let shared = wp_hex(r[4])
    assert_eq(nx_ok("derive", ka.derive_shared_secret(a, b_pub)), shared)
    let from_jwk = nx_ka_private(
      alg,
      @Crypto.KeyFormat::jwk().decode_private(KeyAgreement(alg), nx_jwk(r[5])),
    )
    assert_eq(
      nx_ok("jwk derive", ka.derive_shared_secret(from_jwk, b_pub)),
      shared,
    )
    assert_eq(
      nx_ok("pkcs8", @Crypto.KeyFormat::pkcs8().encode(a)),
      wp_hex(r[2]),
    )
  }
}

///|
test "node webcrypto rsa pkcs1 v1.5 keys and signatures" {
  let r = nx_row("rsa_pkcs1")[0]
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  let alg = @Crypto.SignatureAlgorithm::rsa_pkcs1v15(
    Sha256,
    modulus_length=2048,
  )
  let sk = nx_sig_private(@Crypto.KeyFormat::pkcs8(), alg, wp_hex(r[1]))
  let pk = nx_sig_public(alg, wp_hex(r[2]))
  let msg = wp_hex(r[4])
  // PKCS#1 v1.5 is deterministic: byte-identical to Node's signature.
  assert_eq(nx_ok("sign", signer.sign(sk, msg)), wp_hex(r[5]))
  assert_true(nx_ok("verify", signer.verify(pk, wp_hex(r[5]), msg)))
  assert_eq(nx_ok("pkcs8", @Crypto.KeyFormat::pkcs8().encode(sk)), wp_hex(r[1]))
  assert_eq(nx_ok("spki", @Crypto.KeyFormat::spki().encode(pk)), wp_hex(r[2]))
  assert_eq(
    nx_ok("spki pem", @Crypto.KeyFormat::spki().pem().encode(pk)),
    nx_text(r[7]),
  )
  guard nx_ok(
      "pkcs1 pem",
      @Crypto.KeyFormat::pkcs1()
      .pem()
      .decode_private(Signature(alg), nx_text(r[6])),
    )
    is Signature(from_pkcs1) else {
    fail("pkcs1 role")
  }
  assert_eq(from_pkcs1.to_bytes(), sk.to_bytes())
  let jwk = nx_jwk(r[3])
  nx_same_jwk(nx_ok("jwk", @Crypto.KeyFormat::jwk().encode(sk)), jwk)
  guard nx_ok(
      "jwk private",
      @Crypto.KeyFormat::jwk().decode_private(Signature(alg), jwk),
    )
    is Signature(from_jwk) else {
    fail("jwk role")
  }
  assert_eq(nx_ok("jwk sign", signer.sign(from_jwk, msg)), wp_hex(r[5]))
}

///|
test "node webcrypto rsa pss signature" {
  let r = nx_row("rsa_pss")[0]
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  let alg = @Crypto.SignatureAlgorithm::rsa_pss(
    Sha256,
    modulus_length=2048,
    salt_length=wp_int(r[3]),
  )
  let sk = nx_sig_private(@Crypto.KeyFormat::pkcs8(), alg, wp_hex(r[1]))
  let pk = nx_sig_public(alg, wp_hex(r[2]))
  let msg = wp_hex(r[4])
  assert_true(nx_ok("verify node sig", signer.verify(pk, wp_hex(r[5]), msg)))
  let ours = nx_ok("sign", signer.sign(sk, msg))
  assert_true(nx_ok("verify own sig", signer.verify(pk, ours, msg)))
}

///|
test "node webcrypto rsa oaep unwrap" {
  let r = nx_row("rsa_oaep")[0]
  let alg = @Crypto.RsaOaep::sha256()
  guard nx_ok(
      "pkcs8",
      @Crypto.KeyFormat::pkcs8().decode_private(KeyWrap(alg), wp_hex(r[1])),
    )
    is KeyWrap(sk) else {
    fail("pkcs8 role")
  }
  guard nx_ok(
      "spki",
      @Crypto.KeyFormat::spki().decode_public(KeyWrap(alg), wp_hex(r[2])),
    )
    is KeyWrap(pk) else {
    fail("spki role")
  }
  let kw = @Crypto.KeyWrap::make(@Crypto.SecureRandom::deterministic())
  let secret = nx_ok("unwrap", kw.unwrap(sk, Aead(Aes256Gcm), wp_hex(r[4])))
  assert_eq(secret.to_bytes(), wp_hex(r[3]))
  // Our own wrap of the same secret unwraps to it again.
  let wrapped = nx_ok("wrap", kw.wrap(pk, secret))
  assert_eq(wrapped.length(), 256)
  assert_eq(
    nx_ok("unwrap own", kw.unwrap(sk, Aead(Aes256Gcm), wrapped)).to_bytes(),
    wp_hex(r[3]),
  )
}
