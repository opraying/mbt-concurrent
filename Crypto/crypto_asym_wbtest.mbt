///|
fn hx(s : String) -> Bytes {
  @hex.decode(s) catch {
    _ => abort("bad hex")
  }
}

///|
fn to_hex(b : BytesView) -> String {
  @hex.encode(b)
}

///|
test "x25519 rfc7748 vectors" {
  assert_eq(
    to_hex(
      x25519(
        hx("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4"),
        hx("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c"),
      ),
    ),
    "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552",
  )
  assert_eq(
    to_hex(
      x25519_public(
        hx("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"),
      ),
    ),
    "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
  )
}

///|
test "ed25519 rfc8032 vectors 1 and 2" {
  let seed = hx(
    "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
  )
  let public = ed25519_public(seed)
  assert_eq(
    to_hex(public),
    "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
  )
  let sig = ed25519_sign(seed, public, b"")
  assert_eq(
    to_hex(sig),
    "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
  )
  assert_true(ed25519_verify(public, b"", sig))
  assert_false(ed25519_verify(public, b"x", sig))
  let seed2 = hx(
    "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
  )
  let pub2 = ed25519_public(seed2)
  assert_eq(
    to_hex(pub2),
    "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
  )
  assert_eq(
    to_hex(ed25519_sign(seed2, pub2, hx("72"))),
    "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00",
  )
}

///|
test "p256 rfc6979 deterministic ecdsa" {
  let c = P256.params()
  let d = c
    .scalar_limbs(
      hx("c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721"),
    )
    .unwrap()
  assert_eq(
    to_hex(c.public_of(d)),
    "04" +
    "60fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb6" +
    "7903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299",
  )
  let sig = c.ecdsa_sign(d, b"sample", b"")
  assert_eq(
    to_hex(sig),
    "efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716" +
    "f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8",
  )
  let q = c.decode_point(c.public_of(d)).unwrap()
  assert_true(c.ecdsa_verify(q, sig, b"sample"))
  assert_false(c.ecdsa_verify(q, sig, b"samplf"))
}

///|
test "p384 and p521 sign verify and ecdh round trip" {
  for curve in [P384, P521] {
    let c = curve.params()
    let random = SecureRandom::deterministic(seed=7UL)
    let d1 = c.random_scalar(random)
    let d2 = c.random_scalar(random)
    let q1 = c.decode_point(c.public_of(d1)).unwrap()
    let q2 = c.decode_point(c.public_of(d2)).unwrap()
    let sig = c.ecdsa_sign(d1, b"hello", b"extra")
    assert_true(c.ecdsa_verify(q1, sig, b"hello"))
    assert_false(c.ecdsa_verify(q2, sig, b"hello"))
    assert_eq(c.ecdh(d1, q2), c.ecdh(d2, q1))
  }
}

///|
test "rsa generate sign verify oaep" {
  let random = SecureRandom::deterministic(seed=3UL)
  let key = rsa_generate(1024, random)
  assert_eq(key.public.bits, 1024)
  let sig = rsa_pkcs1_sign(key, Sha256, b"msg", random).unwrap()
  assert_true(rsa_pkcs1_verify(key.public, Sha256, sig, b"msg"))
  assert_false(rsa_pkcs1_verify(key.public, Sha256, sig, b"msh"))
  let salt = random.next_bytes(32)
  let pss = rsa_pss_sign(key, Sha256, salt, b"msg", random).unwrap()
  assert_true(rsa_pss_verify(key.public, Sha256, 32, pss, b"msg"))
  assert_false(rsa_pss_verify(key.public, Sha256, 31, pss, b"msg"))
  let ct = rsa_oaep_encrypt(
    key.public,
    Sha256,
    b"secret",
    random.next_bytes(32),
  ).unwrap()
  assert_eq(rsa_oaep_decrypt(key, Sha256, ct, random), Some(b"secret"))
}

///|
test "rsa private operations are blinded with a fresh secret factor" {
  let random = SecureRandom::deterministic(seed=5UL)
  let key = rsa_generate(1024, random)
  let pub_ = key.public
  let mont = pub_.mont
  let (blind, unblind) = key.blinding(b"input", random)
  // blind = r^e and unblind = r^-1, so blind * unblind^e = 1 (mod n)
  let check = mont.mul(blind, mont.pow_public(unblind, pub_.e))
  assert_eq(limbs_eq(check, mont.one), 1U)
  // a new draw of the service random, or another input, gives another factor
  let (_, unblind2) = key.blinding(b"input", random)
  let (_, unblind3) = key.blinding(
    b"other",
    SecureRandom::deterministic(seed=5UL),
  )
  assert_eq(limbs_eq(unblind, unblind2), 0U)
  assert_eq(limbs_eq(unblind, unblind3), 0U)
  // the factor is keyed by the private exponent: the same random and input
  // under another key give an unrelated factor
  let other = rsa_generate(1024, SecureRandom::deterministic(seed=6UL))
  let (_, u_same) = key.blinding(b"x", SecureRandom::deterministic(seed=9UL))
  let (_, u_other) = other.blinding(b"x", SecureRandom::deterministic(seed=9UL))
  assert_false(
    limbs_to_be(u_same, pub_.size()) == limbs_to_be(u_other, pub_.size()),
  )
  // blinded results equal the plain CRT result for many inputs and draws
  for i in 0..<16 {
    let c = random.next_bytes(pub_.size())
    let cl = limbs_from_be(c, mont.k)
    if limbs_lt(cl, mont.n) == 0U {
      continue
    }
    let plain = limbs_to_be(key.crt(cl), pub_.size())
    assert_eq(
      key.apply(c, SecureRandom::deterministic(seed=i.to_uint64())),
      Some(plain),
    )
  }
  // inputs not below n are still rejected
  assert_eq(key.apply(pub_.n, random), None)
}
