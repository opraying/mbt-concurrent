///|
async test "algorithm confusion: an RSA public key used as an HMAC secret is refused" {
  let (public_text, _, spki, _) = npm_key("rsa")
  // the public JWK is not an oct key
  assert_eq(
    label(@Jose.Jwk::import_secret(secret(public_text), HS256)),
    "fail:InvalidKey",
  )
  // the classic attack: HMAC over the public key's PEM text, alg HS256
  let forged = token(
    @Jose.Jws::sign(
      utf8("{\"sub\":\"admin\"}"),
      hmac_key(HS256, b64u_text(spki)),
    ),
  )
  let rs256 = verify_key(RS256, public_text)
  assert_eq(label(@Jose.Jws::verify(forged, rs256)), "fail:AlgorithmNotAllowed")
  let jwks = @Jose.Jwks::make_local(
    ok(@Jose.KeySet::parse("{\"keys\":[" + public_text + "]}")),
  )
  assert_eq(
    label(@Jose.Jws::verify_with_key_set(forged, jwks, [RS256])),
    "fail:AlgorithmNotAllowed",
  )
  assert_eq(
    label(@Jose.Jws::verify_with_key_set(forged, jwks, [HS256])),
    "fail:InvalidArgument",
  )
  // and a JWT verifier with the RSA key refuses it too
  assert_eq(
    jwt_label(
      @Jose.Jwt::verify(
        @Schema.Schema::json(),
        forged,
        rs256,
        options=@Jose.JwtVerifyOptions::make(clock=fixed_clock(1700000000L)),
      ),
    ),
    "fail:AlgorithmNotAllowed",
  )
}

///|
fn b64u_text(text : String) -> String {
  b64u_bytes(utf8(text))
}

///|
test "algorithm confusion: tokens are bound to the key's algorithm and family" {
  let (rsa_public, rsa_private, _, _) = npm_key("rsa")
  let (p256_public, _, _, _) = npm_key("p256")
  let (ed_public, _, _, _) = npm_key("ed")
  let rs256 = sign_key(RS256, rsa_private)
  let signed = token(@Jose.Jws::sign(b"x", rs256))
  // the same RSA key imported for PS256 or RS512 does not accept an RS256 token
  for other in [@Jose.JwsAlgorithm::PS256, RS512] {
    assert_eq(
      label(@Jose.Jws::verify(signed, verify_key(other, rsa_public))),
      "fail:AlgorithmNotAllowed",
    )
  }
  // a token whose alg is rewritten to PS256 fails the signature check
  let parts = signed.split(".").collect()
  let rewritten = "eyJhbGciOiJQUzI1NiJ9." +
    parts[1].to_owned() +
    "." +
    parts[2].to_owned()
  assert_eq(
    label(@Jose.Jws::verify(rewritten, verify_key(PS256, rsa_public))),
    "fail:SignatureVerificationFailed",
  )
  // family and curve must fit the algorithm
  for
    case in [
      (@Jose.JwsAlgorithm::ES256, rsa_public),
      (RS256, p256_public),
      (ES384, p256_public),
      (EdDSA, p256_public),
      (ES256, ed_public),
    ] {
    let (algorithm, text) = case
    assert_eq(
      (algorithm, label(@Jose.Jwk::import_public(public_jwk(text), algorithm))),
      (algorithm, "fail:InvalidKey"),
    )
  }
  // symmetric algorithms cannot import asymmetric keys, and vice versa
  assert_eq(
    label(@Jose.Jwk::import_public(public_jwk(rsa_public), HS256)),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(@Jose.Jwk::import_secret(oct("A".repeat(42) + "A"), RS256)),
    "fail:InvalidKey",
  )
  // alg, use and key_ops metadata must allow the operation
  let pinned = rsa_public.replace(old="{", new="{\"alg\":\"RS512\",")
  assert_eq(
    label(@Jose.Jwk::import_public(jwk(pinned), RS256)),
    "fail:InvalidKey",
  )
  let enc_use = rsa_public.replace(old="{", new="{\"use\":\"enc\",")
  assert_eq(
    label(@Jose.Jwk::import_public(jwk(enc_use), RS256)),
    "fail:InvalidKey",
  )
  let sign_only = rsa_public.replace(old="{", new="{\"key_ops\":[\"sign\"],")
  assert_eq(
    label(@Jose.Jwk::import_public(jwk(sign_only), RS256)),
    "fail:InvalidKey",
  )
}

///|
test "asymmetric key import refuses weak, private-as-public and public-as-private keys" {
  let (weak_public, weak_private) = weak_rsa
  assert_eq(
    label(@Jose.Jwk::import_public(jwk(weak_public), RS256)),
    "fail:InvalidKey",
  )
  assert_eq(
    label(@Jose.Jwk::import_private(secret(weak_private), PS256)),
    "fail:InvalidKey",
  )
  assert_eq(
    label(@Jose.Jwk::import_encryption_public(jwk(weak_public), RsaOaep)),
    "fail:InvalidKey",
  )
  let (p256_public, p256_private, _, _) = npm_key("p256")
  assert_eq(
    label(@Jose.Jwk::import_public(jwk(p256_private), ES256)),
    "fail:InvalidKey",
  )
  assert_eq(
    label(@Jose.Jwk::import_private(secret(p256_public), ES256)),
    "fail:InvalidKey",
  )
  // a point not on the curve
  let off_curve = p256_public.replace(
    old=p256_public[p256_public.find("\"y\":\"").unwrap() + 5:p256_public
    .find("\"y\":\"")
    .unwrap() +
    6].to_owned(),
    new="A",
  )
  if off_curve != p256_public {
    assert_eq(
      label(@Jose.Jwk::import_public(jwk(off_curve), ES256)),
      "fail:InvalidKey",
    )
  }
  // a public key cannot sign
  let verifier = verify_key(ES256, p256_public)
  assert_eq(label(@Jose.Jws::sign(b"x", verifier)), "fail:InvalidKey")
  // SPKI of another family
  let (_, _, rsa_spki, _) = npm_key("rsa")
  assert_eq(
    label(@Jose.Jwk::import_spki_pem(rsa_spki, ES256)),
    "fail:InvalidKey",
  )
  assert_eq(
    label(@Jose.Jwk::import_spki(b"\x30\x00", EdDSA)),
    "fail:InvalidKey",
  )
}

///|
test "malformed asymmetric signatures fail verification" {
  let (_, private_text, _, _) = npm_key("p256")
  let signer = sign_key(ES256, private_text, random=seeded_random(2))
  let signed = token(@Jose.Jws::sign(b"x", signer))
  let parts = signed.split(".").collect()
  let head = parts[0].to_owned() + "." + parts[1].to_owned() + "."
  let signature = b64d(parts[2].to_owned())
  // truncated, zero, DER-length and flipped signatures
  let flipped = Bytes::makei(signature.length(), i => {
    if i == 5 {
      signature[i] ^ b'\x01'
    } else {
      signature[i]
    }
  })
  for
    bad in [
      b64u_bytes(signature[0:63].to_owned()),
      b64u_bytes(Bytes::make(64, b'\x00')),
      b64u_bytes(Bytes::make(72, b'\x01')),
      b64u_bytes(flipped),
      "",
    ] {
    assert_eq(
      label(@Jose.Jws::verify(head + bad, signer)),
      "fail:SignatureVerificationFailed",
    )
  }
}

///|
fn b64u_bytes(bytes : Bytes) -> String {
  let out = StringBuilder()
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
  let mut i = 0
  while i < bytes.length() {
    let b0 = bytes[i].to_int()
    let b1 = if i + 1 < bytes.length() { bytes[i + 1].to_int() } else { 0 }
    let b2 = if i + 2 < bytes.length() { bytes[i + 2].to_int() } else { 0 }
    let n = (b0 << 16) | (b1 << 8) | b2
    let chars = if i + 2 < bytes.length() {
      4
    } else if i + 1 < bytes.length() {
      3
    } else {
      2
    }
    for j in 0..<chars {
      out.write_char(alphabet.get_char((n >> (18 - 6 * j)) & 63).unwrap())
    }
    i += 3
  }
  out.to_string()
}

///|
test "asymmetric JWE: algorithm binding, epk validation and tampering" {
  let (rsa_public, rsa_private, _, _) = npm_key("rsaEnc")
  let (p256_public, p256_private, _, _) = npm_key("ecdh256")
  let (p384_public, _, _, _) = npm_key("ecdh384")
  let oaep_public = ok(
    @Jose.Jwk::import_encryption_public(public_jwk(rsa_public), RsaOaep256),
  )
  let oaep_private = ok(
    @Jose.Jwk::import_encryption_private(secret(rsa_private), RsaOaep256),
  )
  let boxed = token(
    @Jose.Jwe::encrypt(utf8("secret"), oaep_public, random=seeded_random(8)),
  )
  // RSA-OAEP (SHA-1) key for an RSA-OAEP-256 token
  let sha1 = ok(
    @Jose.Jwk::import_encryption_private(secret(rsa_private), RsaOaep),
  )
  assert_eq(label(@Jose.Jwe::decrypt(boxed, sha1)), "fail:AlgorithmNotAllowed")
  // a tampered encrypted key fails decryption
  let parts = boxed.split(".").collect()
  let encrypted_key = b64d(parts[1].to_owned())
  let tampered_key = Bytes::makei(encrypted_key.length(), i => {
    if i == 9 {
      encrypted_key[i] ^ b'\x80'
    } else {
      encrypted_key[i]
    }
  })
  let tampered = [
    parts[0].to_owned(),
    b64u_bytes(tampered_key),
    parts[2].to_owned(),
    parts[3].to_owned(),
    parts[4].to_owned(),
  ].join(".")
  assert_eq(
    label(@Jose.Jwe::decrypt(tampered, oaep_private)),
    "fail:DecryptionFailed",
  )
  // RSA keys cannot do ECDH-ES and EC keys cannot do RSA-OAEP
  assert_eq(
    label(@Jose.Jwk::import_encryption_public(public_jwk(rsa_public), EcdhEs)),
    "fail:InvalidKey",
  )
  assert_eq(
    label(@Jose.Jwk::import_encryption_public(public_jwk(p256_public), RsaOaep)),
    "fail:InvalidKey",
  )
  // symmetric algorithms refuse asymmetric imports
  assert_eq(
    label(@Jose.Jwk::import_encryption_public(public_jwk(p256_public), A128KW)),
    "fail:InvalidArgument",
  )
  // ECDH-ES: the epk must be a public key on the recipient's curve
  let ecdh_private = ok(
    @Jose.Jwk::import_encryption_private(secret(p256_private), EcdhEs),
  )
  let p384_epk = public_jwk(p384_public).stringify()
  for
    epk in [
      p384_epk, "{\"kty\":\"EC\",\"crv\":\"P-256\"}", "\"x\"", p256_private,
    ] {
    let header = "{\"alg\":\"ECDH-ES\",\"enc\":\"A128GCM\",\"epk\":" + epk + "}"
    let forged = b64u_text(header) +
      "..AAAAAAAAAAAAAAAA.AAAA.AAAAAAAAAAAAAAAAAAAAAA"
    assert_eq(
      (epk, label(@Jose.Jwe::decrypt(forged, ecdh_private))),
      (epk, "fail:InvalidToken"),
    )
  }
  // a missing epk
  let no_epk = b64u_text("{\"alg\":\"ECDH-ES\",\"enc\":\"A128GCM\"}") +
    "..AAAAAAAAAAAAAAAA.AAAA.AAAAAAAAAAAAAAAAAAAAAA"
  assert_eq(
    label(@Jose.Jwe::decrypt(no_epk, ecdh_private)),
    "fail:InvalidToken",
  )
  // an ECDH-ES+A128KW key does not accept an ECDH-ES token
  let kw = ok(
    @Jose.Jwk::import_encryption_private(secret(p256_private), EcdhEsA128KW),
  )
  let direct = token(
    @Jose.Jwe::encrypt(
      utf8("x"),
      ok(@Jose.Jwk::import_encryption_public(public_jwk(p256_public), EcdhEs)),
      random=seeded_random(3),
    ),
  )
  assert_eq(label(@Jose.Jwe::decrypt(direct, kw)), "fail:AlgorithmNotAllowed")
  assert_eq(
    text_of(ok(@Jose.Jwe::decrypt(direct, ecdh_private)).plaintext),
    "x",
  )
  // the epk cannot be set through the header
  assert_eq(
    label(
      @Jose.Jwe::encrypt(
        utf8("x"),
        oaep_public,
        random=seeded_random(3),
        header=@Jose.JoseHeader::make(extra=[("epk", Json::string("x"))]),
      ),
    ),
    "fail:InvalidArgument",
  )
}
