///|
fn ab_sig_bench(
  it : @bench.T,
  signer : @Crypto.Signature,
  name : String,
  private_key : @Crypto.SignaturePrivateKey,
  public_key : @Crypto.SignaturePublicKey,
) -> Unit raise {
  let msg = b"benchmark message for the signature service"
  let sig = nx_ok("sign", signer.sign(private_key, msg))
  it.bench(name="\{name} sign", fn() { it.keep(signer.sign(private_key, msg)) })
  it.bench(name="\{name} verify", fn() {
    it.keep(signer.verify(public_key, sig, msg))
  })
}

///|
test "bench Signature sign/verify" (it : @bench.T) {
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  for
    alg in [
      @Crypto.SignatureAlgorithm::Ed25519,
      Ecdsa(P256),
      Ecdsa(P384),
      Ecdsa(P521),
    ] {
    let pair = nx_ok("generate", signer.generate_key_pair(alg))
    ab_sig_bench(it, signer, alg.name(), pair.private_key, pair.public_key)
  }
  // RSA-2048 with the Node fixture key (key generation is not benchmarked).
  let r = nx_row("rsa_pkcs1")[0]
  for
    alg in [
      @Crypto.SignatureAlgorithm::rsa_pkcs1v15(Sha256, modulus_length=2048),
      @Crypto.SignatureAlgorithm::rsa_pss(Sha256, modulus_length=2048),
    ] {
    let sk = nx_sig_private(@Crypto.KeyFormat::pkcs8(), alg, wp_hex(r[1]))
    ab_sig_bench(it, signer, alg.name() + " 2048", sk, signer.public_key_of(sk))
  }
}

///|
test "bench KeyAgreement derive" (it : @bench.T) {
  let ka = @Crypto.KeyAgreement::make(@Crypto.SecureRandom::deterministic())
  for
    alg in [
      @Crypto.KeyAgreementAlgorithm::X25519,
      Ecdh(P256),
      Ecdh(P384),
      Ecdh(P521),
    ] {
    let a = ka.generate_key_pair(alg)
    let b = ka.generate_key_pair(alg)
    it.bench(name="\{alg.name()} derive", fn() {
      it.keep(ka.derive_shared_secret(a.private_key, b.public_key))
    })
    it.bench(name="\{alg.name()} generate", fn() {
      it.keep(ka.generate_key_pair(alg))
    })
  }
}
