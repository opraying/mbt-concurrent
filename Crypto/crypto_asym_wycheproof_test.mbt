///|
/// Run a grouped vector table: `G|...` lines set the group, `T|...` lines are
/// checked by `check`, which returns whether the vector behaved as expected.
fn aw_run_grouped(
  name : String,
  data : String,
  check : (Array[StringView], Array[StringView]) -> Bool,
) -> Unit raise {
  let failed = []
  let mut total = 0
  let mut group : Array[StringView] = []
  for row in wp_rows(data) {
    if row[0] == "G" {
      group = row
    } else {
      total += 1
      if !check(group, row) {
        failed.push(row[1].to_owned())
      }
    }
  }
  wp_report(name, total, failed)
}

///|
/// valid: must pass; invalid: must fail; acceptable: either.
fn aw_expect(result : StringView, passed : Bool) -> Bool {
  match result {
    "valid" => passed
    "invalid" => !passed
    _ => true
  }
}

///|
test "wycheproof ed25519" {
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  aw_run_grouped("ed25519", wycheproof_ed25519, (g, t) => {
    guard @Crypto.Signature::public_key(Ed25519, wp_hex(g[1])) is Success(pk) else {
      return false
    }
    let ok = signer.verify(pk, wp_hex(t[3]), wp_hex(t[2])) is Success(true)
    aw_expect(t[4], ok)
  })
}

///|
test "wycheproof x25519" {
  let ka = @Crypto.KeyAgreement::make(@Crypto.SecureRandom::deterministic())
  let failed = []
  let rows = wp_rows(wycheproof_x25519)
  for t in rows {
    guard @Crypto.KeyAgreement::private_key(X25519, wp_hex(t[2])) is Success(sk) &&
      @Crypto.KeyAgreement::public_key(X25519, wp_hex(t[1])) is Success(pk) else {
      failed.push(t[0].to_owned())
      continue
    }
    let shared = wp_hex(t[3])
    let ok = match ka.derive_shared_secret(sk, pk) {
      Success(s) => s == shared
      // Only an all-zero secret (a low-order peer) is refused.
      Failure(e) =>
        e.reason() is InvalidKey(..) && shared == Bytes::make(32, b'\x00')
      _ => false
    }
    if !aw_expect(t[4], ok) ||
      (t[4] == "acceptable" && !ok && shared != Bytes::make(32, b'\x00')) {
      failed.push(t[0].to_owned())
    }
  }
  wp_report("x25519", rows.length(), failed)
}

///|
fn aw_ecdsa(
  name : String,
  curve : @Crypto.EcCurve,
  data : String,
) -> Unit raise {
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  let algorithm = @Crypto.SignatureAlgorithm::Ecdsa(curve)
  aw_run_grouped(name, data, (g, t) => {
    guard @Crypto.Signature::public_key(algorithm, wp_hex(g[1])) is Success(pk) else {
      return false
    }
    // The SPKI form decodes to the same key.
    guard @Crypto.KeyFormat::spki().decode_public(
        Signature(algorithm),
        wp_hex(g[2]),
      )
      is Success(Signature(from_der)) &&
      from_der.to_bytes() == pk.to_bytes() else {
      return false
    }
    let ok = signer.verify(pk, wp_hex(t[3]), wp_hex(t[2])) is Success(true)
    aw_expect(t[4], ok)
  })
}

///|
test "wycheproof ecdsa p256 p1363" {
  aw_ecdsa("ecdsa p256", P256, wycheproof_ecdsa_p256)
}

///|
test "wycheproof ecdsa p384 p1363" {
  aw_ecdsa("ecdsa p384", P384, wycheproof_ecdsa_p384)
}

///|
test "wycheproof ecdsa p521 p1363" {
  aw_ecdsa("ecdsa p521", P521, wycheproof_ecdsa_p521)
}

///|
test "wycheproof rsa pkcs1 v1.5 2048 sha256" {
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  let algorithm = @Crypto.SignatureAlgorithm::rsa_pkcs1v15(
    Sha256,
    modulus_length=2048,
  )
  aw_run_grouped("rsa pkcs1", wycheproof_rsa_pkcs1_2048_sha256, (g, t) => {
    guard @Crypto.KeyFormat::spki().decode_public(
        Signature(algorithm),
        wp_hex(g[1]),
      )
      is Success(Signature(pk)) else {
      return false
    }
    let ok = signer.verify(pk, wp_hex(t[3]), wp_hex(t[2])) is Success(true)
    aw_expect(t[4], ok)
  })
}

///|
fn aw_pss(name : String, data : String) -> Unit raise {
  let signer = @Crypto.Signature::make(@Crypto.SecureRandom::deterministic())
  aw_run_grouped(name, data, (g, t) => {
    let algorithm = @Crypto.SignatureAlgorithm::rsa_pss(
      Sha256,
      modulus_length=2048,
      salt_length=wp_int(g[2]),
    )
    guard @Crypto.KeyFormat::spki().decode_public(
        Signature(algorithm),
        wp_hex(g[1]),
      )
      is Success(Signature(pk)) else {
      return false
    }
    let ok = signer.verify(pk, wp_hex(t[3]), wp_hex(t[2])) is Success(true)
    aw_expect(t[4], ok)
  })
}

///|
test "wycheproof rsa pss 2048 sha256 salt 32" {
  aw_pss("rsa pss 32", wycheproof_rsa_pss_2048_sha256_32)
}

///|
test "wycheproof rsa pss 2048 sha256 salt 0" {
  aw_pss("rsa pss 0", wycheproof_rsa_pss_2048_sha256_0)
}
