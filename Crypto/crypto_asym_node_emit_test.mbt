///|
fn nx_hexs(b : Bytes) -> String {
  @hex.encode(b)
}

///|
/// Everything the MoonBit side produces for Node to check, from a fixed seed.
fn nx_moonbit_rows() -> String raise {
  let rows = []
  let random = @Crypto.SecureRandom::deterministic(seed=20261203)
  let signer = @Crypto.Signature::make(random)
  let ka = @Crypto.KeyAgreement::make(random)
  let kw = @Crypto.KeyWrap::make(random)
  let spki = @Crypto.KeyFormat::spki()
  let pkcs8 = @Crypto.KeyFormat::pkcs8()
  let jwk_text = (k : @Crypto.Key) => {
    let j : @Crypto.JsonWebKey = nx_ok(
      "jwk",
      @Crypto.KeyFormat::jwk().encode(k),
    )
    @json.ToJson::to_json(j).stringify()
  }
  // Signatures over keys generated here.
  for
    alg in [
      @Crypto.SignatureAlgorithm::Ed25519,
      Ecdsa(P256),
      Ecdsa(P384),
      Ecdsa(P521),
      @Crypto.SignatureAlgorithm::rsa_pkcs1v15(Sha256, modulus_length=2048),
    ] {
    let pair = nx_ok("generate \{alg}", signer.generate_key_pair(alg))
    let msg = @utf8.encode("moonbit \{alg.name()} message")
    let sig = nx_ok("sign", signer.sign(pair.private_key, msg))
    rows.push(
      [
        "sign",
        alg.name(),
        nx_hexs(nx_ok("spki", spki.encode(pair.public_key))),
        nx_hexs(nx_ok("pkcs8", pkcs8.encode(pair.private_key))),
        jwk_text(Private(Signature(pair.private_key))),
        nx_hexs(msg),
        nx_hexs(sig),
      ].join("|"),
    )
  }
  // RSA-PSS with Node's key.
  let pss = nx_row("rsa_pss")[0]
  let pss_alg = @Crypto.SignatureAlgorithm::rsa_pss(
    Sha256,
    modulus_length=2048,
    salt_length=32,
  )
  let pss_key = nx_sig_private(pkcs8, pss_alg, wp_hex(pss[1]))
  let pss_msg = @utf8.encode("moonbit rsa-pss message")
  rows.push(
    [
      "pss",
      nx_hexs(pss_msg),
      nx_hexs(nx_ok("pss sign", signer.sign(pss_key, pss_msg))),
    ].join("|"),
  )
  // Key agreement against Node's key A.
  let x = nx_row("x25519")[0]
  let peers = [(@Crypto.KeyAgreementAlgorithm::X25519, wp_hex(x[2]))]
  for r in nx_row("ecdh") {
    let alg = @Crypto.KeyAgreementAlgorithm::Ecdh(nx_curve(r[1]))
    let a = nx_ka_private(
      alg,
      pkcs8.decode_private(KeyAgreement(alg), wp_hex(r[2])),
    )
    peers.push((alg, nx_ok("spki", spki.encode(ka.public_key_of(a)))))
  }
  for peer in peers {
    let (alg, peer_spki) = peer
    let pair = ka.generate_key_pair(alg)
    let shared = nx_ok(
      "derive",
      ka.derive_shared_secret(pair.private_key, nx_ka_public(alg, peer_spki)),
    )
    rows.push(
      [
        "agree",
        alg.name(),
        nx_hexs(nx_ok("spki", spki.encode(pair.public_key))),
        nx_hexs(nx_ok("pkcs8", pkcs8.encode(pair.private_key))),
        jwk_text(Private(KeyAgreement(pair.private_key))),
        nx_hexs(shared),
      ].join("|"),
    )
  }
  // RSA-OAEP wrap to Node's key.
  let oaep = nx_row("rsa_oaep")[0]
  guard nx_ok(
      "oaep spki",
      spki.decode_public(KeyWrap(@Crypto.RsaOaep::sha256()), wp_hex(oaep[2])),
    )
    is KeyWrap(oaep_pub) else {
    fail("oaep role")
  }
  let secret = nx_ok(
    "secret",
    @Crypto.SecretAlgorithm::Aead(Aes256Gcm).import_key(
      nx_ok("bytes", random.random_bytes(32)),
    ),
  )
  rows.push(
    [
      "oaep",
      nx_hexs(secret.to_bytes()),
      nx_hexs(nx_ok("wrap", kw.wrap(oaep_pub, secret))),
    ].join("|"),
  )
  rows.join("\n")
}

///|
test "moonbit outputs are exactly the ones Node webcrypto verified" {
  let got = nx_moonbit_rows()
  let expected = moonbit_webcrypto_rows
  let got_rows = got.split("\n").to_array()
  for i, row in expected.split("\n").to_array() {
    if got_rows[i] != row {
      fail(
        "moonbit_webcrypto_rows line \{i + 1} differs; regenerate and re-verify with Node",
      )
    }
  }
  assert_eq(got_rows.length(), expected.split("\n").to_array().length())
}
