/// - **Overlay**: builder-values — Effect-v4 `Jwk` asymmetric keys: RSA, EC and OKP JWK, SPKI and PKCS#8 import and export, key-pair generation, and the RS* / PS* / ES* / EdDSA, RSA-OAEP and ECDH-ES backends of `JwsKey` and `JweKey` over `@Crypto.KeyFormat`.

///|
/// Smallest RSA modulus accepted for any JOSE algorithm (RFC 7518 sections 3.3, 3.5
/// and 4.3; RFC 8725).
pub let min_rsa_modulus_bits : Int32 = 2048

///|
/// The Crypto signature algorithm of an asymmetric JWS algorithm (RFC 7518 section
/// 3; RFC 8037 for EdDSA). PS* use a salt as long as the hash, as JWA requires.
fn signature_algorithm(
  algorithm : JwsAlgorithm,
  modulus_length~ : Int32 = 2048,
) -> @Crypto.SignatureAlgorithm? {
  match algorithm {
    RS256 =>
      Some(@Crypto.SignatureAlgorithm::rsa_pkcs1v15(Sha256, modulus_length~))
    RS384 =>
      Some(@Crypto.SignatureAlgorithm::rsa_pkcs1v15(Sha384, modulus_length~))
    RS512 =>
      Some(@Crypto.SignatureAlgorithm::rsa_pkcs1v15(Sha512, modulus_length~))
    PS256 => Some(@Crypto.SignatureAlgorithm::rsa_pss(Sha256, modulus_length~))
    PS384 => Some(@Crypto.SignatureAlgorithm::rsa_pss(Sha384, modulus_length~))
    PS512 => Some(@Crypto.SignatureAlgorithm::rsa_pss(Sha512, modulus_length~))
    ES256 => Some(@Crypto.SignatureAlgorithm::ecdsa_p256())
    ES384 => Some(@Crypto.SignatureAlgorithm::ecdsa_p384())
    ES512 => Some(@Crypto.SignatureAlgorithm::ecdsa_p521())
    EdDSA => Some(@Crypto.SignatureAlgorithm::ed25519())
    HS256 | HS384 | HS512 | Unsecured => None
  }
}

///|
fn asymmetric_signature(
  algorithm : JwsAlgorithm,
) -> @Crypto.SignatureAlgorithm raise JoseError {
  match signature_algorithm(algorithm) {
    Some(a) => a
    None =>
      invalid_argument(
        "\{algorithm.name()} is not an asymmetric algorithm: use import_secret",
      )
  }
}

///|
/// The Crypto key-agreement algorithm for an ECDH-ES curve name.
fn agreement_algorithm(crv : String) -> @Crypto.KeyAgreementAlgorithm? {
  match crv {
    "P-256" => Some(Ecdh(P256))
    "P-384" => Some(Ecdh(P384))
    "P-521" => Some(Ecdh(P521))
    "X25519" => Some(X25519)
    _ => None
  }
}

///|
fn oaep_algorithm(algorithm : JweKeyAlgorithm) -> @Crypto.RsaOaep? {
  match algorithm {
    RsaOaep => Some(@Crypto.RsaOaep::sha1())
    RsaOaep256 => Some(@Crypto.RsaOaep::sha256())
    _ => None
  }
}

///|
fn is_ecdh(algorithm : JweKeyAlgorithm) -> Bool {
  algorithm is (EcdhEs | EcdhEsA128KW | EcdhEsA256KW)
}

///|
/// The Crypto view of a JWK's key members (JOSE metadata is checked here).
fn crypto_jwk(jwk : Jwk) -> @Crypto.JsonWebKey {
  let s = (name : String) => jwk.string_member(name)
  @Crypto.JsonWebKey::new(
    kty?=s("kty"),
    crv?=s("crv"),
    x?=s("x"),
    y?=s("y"),
    d?=s("d"),
    n?=s("n"),
    e?=s("e"),
    p?=s("p"),
    q?=s("q"),
    dp?=s("dp"),
    dq?=s("dq"),
    qi?=s("qi"),
  )
}

///|
/// A JWK from Crypto key members plus JOSE metadata.
fn jose_jwk(
  key : @Crypto.JsonWebKey,
  kid : String?,
  alg : String,
  use_ : String,
) -> Jwk {
  let members : Map[String, Json] = Map([])
  let put = (name : String, value : String?) => {
    if value is Some(v) {
      members[name] = Json::string(v)
    }
  }
  put("kty", key.kty)
  put("crv", key.crv)
  put("n", key.n)
  put("e", key.e)
  put("x", key.x)
  put("y", key.y)
  put("d", key.d)
  put("p", key.p)
  put("q", key.q)
  put("dp", key.dp)
  put("dq", key.dq)
  put("qi", key.qi)
  put("kid", kid)
  members["alg"] = Json::string(alg)
  members["use"] = Json::string(use_)
  { members, }
}

///|
fn[K : @Crypto.EncodableKey] encode_jwk(
  key : K,
) -> @Crypto.JsonWebKey raise JoseError {
  crypto_get("Could not export the key", @Crypto.KeyFormat::jwk().encode(key))
}

///|
/// The JWK `kty` and `crv` must be the ones the algorithm uses.
fn check_family(jwk : Jwk, kty : String, crv : String?) -> Unit raise JoseError {
  if jwk.kty() != kty {
    invalid_key("Expected a JWK with kty \{kty}, not \{jwk.kty()}")
  }
  if jwk.crv() != crv {
    invalid_key(
      "Expected a JWK with crv \{crv.unwrap_or("(none)")}, not \{jwk.crv().unwrap_or("(none)")}",
    )
  }
}

///|
fn rsa_bits(algorithm : @Crypto.SignatureAlgorithm) -> Int32? {
  match algorithm {
    RsaPss(modulus_length~, ..) | RsaPkcs1v15(modulus_length~, ..) =>
      Some(modulus_length)
    _ => None
  }
}

///|
fn check_rsa_bits(bits : Int32?) -> Unit raise JoseError {
  match bits {
    Some(n) if n < min_rsa_modulus_bits =>
      invalid_key("RSA keys must have at least \{min_rsa_modulus_bits} bits")
    _ => ()
  }
}

///|
fn signature_public(
  key : @Crypto.PublicKey,
) -> @Crypto.SignaturePublicKey raise JoseError {
  match key {
    Signature(k) => {
      check_rsa_bits(rsa_bits(k.algorithm()))
      k
    }
    _ => invalid_key("Expected a signature key")
  }
}

///|
fn signature_private(
  key : @Crypto.PrivateKey,
) -> @Crypto.SignaturePrivateKey raise JoseError {
  match key {
    Signature(k) => {
      check_rsa_bits(rsa_bits(k.algorithm()))
      k
    }
    _ => invalid_key("Expected a signature key")
  }
}

///|
/// The service that signs with an imported private key. Without `random`, the
/// system source is used; where a target has none, ECDSA falls back to plain RFC
/// 6979 nonces and RSA-PSS to salts from a fixed DRBG (still a valid PSS
/// signature: the salt need not be secret).
fn signer(random : @Crypto.SecureRandom?) -> @Crypto.Signature {
  match random {
    Some(r) => @Crypto.Signature::make(r)
    None =>
      match @Crypto.SecureRandom::system() {
        Success(r) => @Crypto.Signature::make(r)
        _ => @Crypto.Signature::make(no_random(), deterministic_ecdsa=true)
      }
  }
}

///|
fn public_jws_key(
  algorithm : JwsAlgorithm,
  kid : String?,
  key : @Crypto.SignaturePublicKey,
) -> JwsKey {
  { algorithm, kid, material: Verifier(key), }
}

///|
fn private_jws_key(
  algorithm : JwsAlgorithm,
  kid : String?,
  key : @Crypto.SignaturePrivateKey,
  random : @Crypto.SecureRandom?,
) -> JwsKey {
  let service = signer(random)
  {
    algorithm,
    kid,
    material: Signer(service, key, service.public_key_of(key)),
  }
}

///|
fn import_public_raw(
  jwk : Jwk,
  algorithm : JwsAlgorithm,
) -> JwsKey raise JoseError {
  let crypto = asymmetric_signature(algorithm)
  if jwk.is_private() {
    invalid_key("A public JWK cannot contain private members")
  }
  check_metadata(jwk, algorithm.name(), "sig", ["verify"])
  check_family(jwk, algorithm.kty().unwrap_or(""), algorithm.crv())
  let key = match
    @Crypto.KeyFormat::jwk().decode_public(Signature(crypto), crypto_jwk(jwk)) {
    Success(k) => signature_public(k)
    Failure(e) | FailureWithCleanup(e, _) =>
      raise crypto_failure("Invalid public key for \{algorithm.name()}", e)
    _ => invalid_key("Invalid public key for \{algorithm.name()}")
  }
  public_jws_key(algorithm, jwk.kid(), key)
}

///|
/// Imports a public JWK for an asymmetric JWS algorithm (Effect
/// `Jwk.importPublic`): RS256/384/512 and PS256/384/512 need an RSA key of at
/// least 2048 bits, ES256/384/512 an EC key on P-256/P-384/P-521, and EdDSA an
/// Ed25519 OKP key. Any `alg`, `use` or `key_ops` member must allow
/// verification with the algorithm, and private members are rejected. The key
/// verifies; it cannot sign.
pub fn Jwk::import_public(
  jwk : Jwk,
  algorithm : JwsAlgorithm,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  run_jose(() => import_public_raw(jwk, algorithm))
}

///|
/// Imports a private JWK for an asymmetric JWS algorithm (Effect
/// `Jwk.importPrivate`); the key signs and verifies. RSA keys need their CRT
/// members. `random` feeds RSA-PSS salts and hedged ECDSA nonces (default: the
/// system source).
pub fn Jwk::import_private(
  input : @Config.Redacted[Jwk],
  algorithm : JwsAlgorithm,
  random? : @Crypto.SecureRandom,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  run_jose(() => {
    let jwk = input.value()
    let crypto = asymmetric_signature(algorithm)
    if jwk.string_member("d") is None {
      invalid_key("A private JWK must contain d")
    }
    check_metadata(jwk, algorithm.name(), "sig", ["sign"])
    check_family(jwk, algorithm.kty().unwrap_or(""), algorithm.crv())
    let key = match
      @Crypto.KeyFormat::jwk().decode_private(
        Signature(crypto),
        crypto_jwk(jwk),
      ) {
      Success(k) => signature_private(k)
      Failure(e) | FailureWithCleanup(e, _) =>
        raise crypto_failure(
          "Could not import the private JWK for \{algorithm.name()}",
          e,
        )
      _ => invalid_key("Could not import the private JWK")
    }
    private_jws_key(algorithm, jwk.kid(), key, random)
  })
}

///|
fn[D] decode_public_with(
  format : @Crypto.KeyFormat[D],
  data : D,
  algorithm : JwsAlgorithm,
  kid : String?,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  run_jose(() => {
    let crypto = asymmetric_signature(algorithm)
    let key = crypto_get(
      "Invalid public key for \{algorithm.name()}",
      format.decode_public(Signature(crypto), data),
    )
    public_jws_key(algorithm, kid, signature_public(key))
  })
}

///|
fn[D] decode_private_with(
  format : @Crypto.KeyFormat[D],
  data : D,
  algorithm : JwsAlgorithm,
  kid : String?,
  random : @Crypto.SecureRandom?,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  run_jose(() => {
    let crypto = asymmetric_signature(algorithm)
    let key = crypto_get(
      "Could not import the PKCS#8 key for \{algorithm.name()}",
      format.decode_private(Signature(crypto), data),
    )
    private_jws_key(algorithm, kid, signature_private(key), random)
  })
}

///|
/// Imports an SPKI (DER) public key for an asymmetric JWS algorithm (Effect
/// `Jwk.importSpki`). The key's family must fit the algorithm.
pub fn Jwk::import_spki(
  der : BytesView,
  algorithm : JwsAlgorithm,
  kid? : String,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  decode_public_with(@Crypto.KeyFormat::spki(), der.to_owned(), algorithm, kid)
}

///|
/// Imports a PEM `PUBLIC KEY` (SPKI) for an asymmetric JWS algorithm (Effect
/// `Jwk.importSpki` with PEM text).
pub fn Jwk::import_spki_pem(
  pem : String,
  algorithm : JwsAlgorithm,
  kid? : String,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  decode_public_with(
    @Crypto.KeyFormat::pem(@Crypto.KeyFormat::spki()),
    pem,
    algorithm,
    kid,
  )
}

///|
/// Imports a redacted PKCS#8 (DER) private key for an asymmetric JWS algorithm
/// (Effect `Jwk.importPkcs8`). See `import_private` for `random`.
pub fn Jwk::import_pkcs8(
  input : @Config.Redacted[Bytes],
  algorithm : JwsAlgorithm,
  kid? : String,
  random? : @Crypto.SecureRandom,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  decode_private_with(
    @Crypto.KeyFormat::pkcs8(),
    input.value(),
    algorithm,
    kid,
    random,
  )
}

///|
/// Imports a redacted PEM `PRIVATE KEY` (PKCS#8) for an asymmetric JWS algorithm
/// (Effect `Jwk.importPkcs8` with PEM text).
pub fn Jwk::import_pkcs8_pem(
  input : @Config.Redacted[String],
  algorithm : JwsAlgorithm,
  kid? : String,
  random? : @Crypto.SecureRandom,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  decode_private_with(
    @Crypto.KeyFormat::pem(@Crypto.KeyFormat::pkcs8()),
    input.value(),
    algorithm,
    kid,
    random,
  )
}

///|
fn asymmetric_public(
  key : JwsKey,
) -> @Crypto.SignaturePublicKey raise JoseError {
  match key.material {
    Verifier(public) | Signer(_, _, public) => public
    _ => invalid_key("\{key.algorithm.name()} keys are not asymmetric")
  }
}

///|
fn asymmetric_private(
  key : JwsKey,
) -> @Crypto.SignaturePrivateKey raise JoseError {
  match key.material {
    Signer(_, private, _) => private
    _ => invalid_key("Expected a private key")
  }
}

///|
/// The public JWK of an asymmetric key, with its `kid`, `alg` and `use: "sig"`
/// (Effect `Jwk.exportPublic`). A private key exports its public half.
pub fn Jwk::export_public(key : JwsKey) -> @Concurrent.Outcome[Jwk, JoseError] {
  run_jose(() => {
    jose_jwk(
      encode_jwk(asymmetric_public(key)),
      key.kid,
      key.algorithm.name(),
      "sig",
    )
  })
}

///|
/// The redacted private JWK of a private asymmetric key, with its `kid`, `alg`
/// and `use: "sig"` (Effect `Jwk.exportPrivate`).
pub fn Jwk::export_private(
  key : JwsKey,
) -> @Concurrent.Outcome[@Config.Redacted[Jwk], JoseError] {
  run_jose(() => {
    let jwk = jose_jwk(
      encode_jwk(asymmetric_private(key)),
      key.kid,
      key.algorithm.name(),
      "sig",
    )
    @Config.Redacted::make(jwk, label="jwk")
  })
}

///|
/// The SPKI DER of an asymmetric key's public half (Effect `Jwk.exportSpki`).
pub fn Jwk::export_spki(key : JwsKey) -> @Concurrent.Outcome[Bytes, JoseError] {
  run_jose(() => {
    crypto_get(
      "Could not export the SPKI key",
      @Crypto.KeyFormat::spki().encode(asymmetric_public(key)),
    )
  })
}

///|
/// The PEM `PUBLIC KEY` of an asymmetric key's public half (Effect
/// `Jwk.exportSpki` with `format: "pem"`).
pub fn Jwk::export_spki_pem(
  key : JwsKey,
) -> @Concurrent.Outcome[String, JoseError] {
  run_jose(() => {
    crypto_get(
      "Could not export the SPKI key",
      @Crypto.KeyFormat::pem(@Crypto.KeyFormat::spki()).encode(
        asymmetric_public(key),
      ),
    )
  })
}

///|
/// The redacted PKCS#8 DER of a private asymmetric key (Effect
/// `Jwk.exportPkcs8`).
pub fn Jwk::export_pkcs8(
  key : JwsKey,
) -> @Concurrent.Outcome[@Config.Redacted[Bytes], JoseError] {
  run_jose(() => {
    let der = crypto_get(
      "Could not export the PKCS#8 key",
      @Crypto.KeyFormat::pkcs8().encode(asymmetric_private(key)),
    )
    @Config.Redacted::make(der, label="pkcs8")
  })
}

///|
/// The redacted PEM `PRIVATE KEY` of a private asymmetric key (Effect
/// `Jwk.exportPkcs8` with `format: "pem"`).
pub fn Jwk::export_pkcs8_pem(
  key : JwsKey,
) -> @Concurrent.Outcome[@Config.Redacted[String], JoseError] {
  run_jose(() => {
    let pem = crypto_get(
      "Could not export the PKCS#8 key",
      @Crypto.KeyFormat::pem(@Crypto.KeyFormat::pkcs8()).encode(
        asymmetric_private(key),
      ),
    )
    @Config.Redacted::make(pem, label="pkcs8")
  })
}

///|
/// A generated public JWK and its redacted private JWK (Effect `Jwk.KeyPair`).
pub struct JwkKeyPair {
  public_key : Jwk
  private_key : @Config.Redacted[Jwk]
}

///|
fn check_modulus_option(modulus_length : Int32) -> Unit raise JoseError {
  if modulus_length < min_rsa_modulus_bits || modulus_length % 8 != 0 {
    invalid_argument(
      "modulus_length must be a multiple of 8 of at least \{min_rsa_modulus_bits}",
    )
  }
}

///|
/// Generates a key pair for an asymmetric JWS algorithm and returns both halves
/// as JWKs carrying `alg`, `use: "sig"` and the optional `kid` (Effect
/// `Jwk.generateKeyPair`). RSA moduli default to 2048 bits and must be at least
/// that.
pub fn Jwk::generate_key_pair(
  algorithm : JwsAlgorithm,
  random~ : @Crypto.SecureRandom,
  kid? : String,
  modulus_length~ : Int32 = 2048,
) -> @Concurrent.Outcome[JwkKeyPair, JoseError] {
  run_jose(() => {
    check_modulus_option(modulus_length)
    guard signature_algorithm(algorithm, modulus_length~) is Some(crypto) else {
      invalid_argument(
        "generate_key_pair needs an asymmetric algorithm, not \{algorithm.name()}",
      )
    }
    let pair = crypto_get(
      "Could not generate a \{algorithm.name()} key pair",
      @Crypto.Signature::make(random).generate_key_pair(crypto),
    )
    let alg = algorithm.name()
    {
      public_key: jose_jwk(encode_jwk(pair.public_key), kid, alg, "sig"),
      private_key: @Config.Redacted::make(
        jose_jwk(encode_jwk(pair.private_key), kid, alg, "sig"),
        label="jwk",
      ),
    }
  })
}

// ---------------------------------------------------------------------------
// JWE: RSA-OAEP and ECDH-ES

///|
/// The JWK family an asymmetric JWE algorithm accepts: RSA for RSA-OAEP, and EC
/// (P-256 / P-384 / P-521) or OKP (X25519) for ECDH-ES.
fn encryption_family(
  algorithm : JweKeyAlgorithm,
  jwk : Jwk,
) -> @Crypto.AsymmetricAlgorithm raise JoseError {
  match oaep_algorithm(algorithm) {
    Some(oaep) => {
      check_family(jwk, "RSA", None)
      return KeyWrap(oaep)
    }
    None => ()
  }
  if !is_ecdh(algorithm) {
    invalid_argument(
      "\{algorithm.name()} is not an asymmetric algorithm: use import_encryption_secret",
    )
  }
  match (jwk.kty(), jwk.crv()) {
    ("EC", Some("P-256" | "P-384" | "P-521" as crv))
    | ("OKP", Some("X25519" as crv)) =>
      KeyAgreement(agreement_algorithm(crv).unwrap())
    _ =>
      invalid_key(
        "\{algorithm.name()} needs an EC P-256 / P-384 / P-521 or OKP X25519 key",
      )
  }
}

///|
fn check_oaep_bits(key : @Crypto.KeyWrapPublicKey) -> Unit raise JoseError {
  check_rsa_bits(Some(key.algorithm().modulus_length))
}

///|
fn asymmetric_jwe_operations(
  algorithm : JweKeyAlgorithm,
  private : Bool,
) -> Array[String] {
  match (is_ecdh(algorithm), private) {
    (true, true) => ["deriveBits"]
    (true, false) => []
    (false, true) => ["unwrapKey"]
    (false, false) => ["wrapKey"]
  }
}

///|
/// Like `check_metadata`, but an ECDH key's `key_ops` may say `deriveKey`
/// instead of `deriveBits`.
fn check_jwe_metadata(
  jwk : Jwk,
  algorithm : JweKeyAlgorithm,
  private : Bool,
) -> Unit raise JoseError {
  let ops = asymmetric_jwe_operations(algorithm, private)
  if is_ecdh(algorithm) &&
    private &&
    jwk.key_ops() is Some(listed) &&
    listed.contains("deriveKey") {
    check_metadata(jwk, algorithm.name(), "enc", [])
  } else {
    check_metadata(jwk, algorithm.name(), "enc", ops)
  }
}

///|
fn jwe_public_material(
  key : @Crypto.PublicKey,
) -> JweKeyMaterial raise JoseError {
  match key {
    KeyWrap(k) => {
      check_oaep_bits(k)
      OaepPublic(k)
    }
    KeyAgreement(k) => AgreementPublic(k)
    _ => invalid_key("Expected an encryption key")
  }
}

///|
fn jwe_private_material(
  key : @Crypto.PrivateKey,
  jwk : Jwk,
  family : @Crypto.AsymmetricAlgorithm,
) -> JweKeyMaterial raise JoseError {
  match key {
    KeyWrap(k) => {
      check_rsa_bits(Some(k.algorithm().modulus_length))
      let public_jwk = crypto_jwk(jwk)
      let public = crypto_get(
        "Invalid public key for RSA-OAEP",
        @Crypto.KeyFormat::jwk().decode_public(family, {
          ..public_jwk,
          d: None,
          p: None,
          q: None,
          dp: None,
          dq: None,
          qi: None,
        }),
      )
      guard public is KeyWrap(public) else {
        invalid_key("Expected an RSA key")
      }
      OaepPrivate(k, public)
    }
    KeyAgreement(k) =>
      AgreementPrivate(
        k,
        @Crypto.KeyAgreement::make(no_random()).public_key_of(k),
      )
    _ => invalid_key("Expected an encryption key")
  }
}

///|
/// Imports a public JWK for an asymmetric JWE algorithm: RSA-OAEP / RSA-OAEP-256
/// need an RSA key of at least 2048 bits; ECDH-ES and ECDH-ES+A128KW / +A256KW an
/// EC P-256 / P-384 / P-521 or OKP X25519 key. The key encrypts; it cannot decrypt.
/// `encryption`, when given, restricts the content encryption. Any `alg`,
/// `use` or `key_ops` member must allow the algorithm (`use: "enc"`, `key_ops`
/// `wrapKey` for RSA-OAEP).
pub fn Jwk::import_encryption_public(
  jwk : Jwk,
  algorithm : JweKeyAlgorithm,
  encryption? : JweEncryption,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  run_jose(() => {
    if jwk.is_private() {
      invalid_key("A public JWK cannot contain private members")
    }
    let family = encryption_family(algorithm, jwk)
    check_jwe_metadata(jwk, algorithm, false)
    let key = crypto_get(
      "Invalid public key for \{algorithm.name()}",
      @Crypto.KeyFormat::jwk().decode_public(family, crypto_jwk(jwk)),
    )
    {
      algorithm,
      encryption,
      kid: jwk.kid(),
      material: jwe_public_material(key),
    }
  })
}

///|
/// Imports a private JWK for an asymmetric JWE algorithm (see
/// `import_encryption_public`); the key decrypts, and encrypts to itself.
/// `key_ops`, when present, must allow `unwrapKey` (RSA-OAEP) or `deriveBits`
/// / `deriveKey` (ECDH-ES).
pub fn Jwk::import_encryption_private(
  input : @Config.Redacted[Jwk],
  algorithm : JweKeyAlgorithm,
  encryption? : JweEncryption,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  run_jose(() => {
    let jwk = input.value()
    if jwk.string_member("d") is None {
      invalid_key("A private JWK must contain d")
    }
    let family = encryption_family(algorithm, jwk)
    check_jwe_metadata(jwk, algorithm, true)
    let key = crypto_get(
      "Could not import the private JWK for \{algorithm.name()}",
      @Crypto.KeyFormat::jwk().decode_private(family, crypto_jwk(jwk)),
    )
    {
      algorithm,
      encryption,
      kid: jwk.kid(),
      material: jwe_private_material(key, jwk, family),
    }
  })
}

///|
/// The public JWK of an asymmetric JWE key, with its `kid`, `alg` and
/// `use: "enc"`.
pub fn Jwk::export_encryption_public(
  key : JweKey,
) -> @Concurrent.Outcome[Jwk, JoseError] {
  run_jose(() => {
    let encoded = match key.material {
      OaepPublic(k) | OaepPrivate(_, k) => encode_jwk(k)
      AgreementPublic(k) | AgreementPrivate(_, k) => encode_jwk(k)
      _ => invalid_key("\{key.algorithm.name()} keys are not asymmetric")
    }
    jose_jwk(encoded, key.kid, key.algorithm.name(), "enc")
  })
}

///|
/// The redacted private JWK of a private asymmetric JWE key.
pub fn Jwk::export_encryption_private(
  key : JweKey,
) -> @Concurrent.Outcome[@Config.Redacted[Jwk], JoseError] {
  run_jose(() => {
    let encoded = match key.material {
      OaepPrivate(k, _) => encode_jwk(k)
      AgreementPrivate(k, _) => encode_jwk(k)
      _ => invalid_key("Expected a private key")
    }
    @Config.Redacted::make(
      jose_jwk(encoded, key.kid, key.algorithm.name(), "enc"),
      label="jwk",
    )
  })
}

///|
/// Generates a key pair for an asymmetric JWE algorithm as JWKs carrying `alg`,
/// `use: "enc"` and the optional `kid`. RSA-OAEP moduli default to 2048 bits;
/// ECDH-ES keys use `curve` ("P-256" by default, "P-384", "P-521" or "X25519").
pub fn Jwk::generate_encryption_key_pair(
  algorithm : JweKeyAlgorithm,
  random~ : @Crypto.SecureRandom,
  kid? : String,
  modulus_length~ : Int32 = 2048,
  curve~ : String = "P-256",
) -> @Concurrent.Outcome[JwkKeyPair, JoseError] {
  run_jose(() => {
    let alg = algorithm.name()
    let (public_jwk, private_jwk) = match oaep_algorithm(algorithm) {
      Some(oaep) => {
        check_modulus_option(modulus_length)
        let pair = crypto_get(
          "Could not generate a \{alg} key pair",
          @Crypto.KeyWrap::make(random).generate_key_pair(
            @Crypto.RsaOaep::new(oaep.hash, modulus_length~),
          ),
        )
        (encode_jwk(pair.public_key), encode_jwk(pair.private_key))
      }
      None => {
        if !is_ecdh(algorithm) {
          invalid_argument(
            "generate_encryption_key_pair needs RSA-OAEP or ECDH-ES, not \{alg}",
          )
        }
        guard agreement_algorithm(curve) is Some(crypto) else {
          invalid_argument("curve must be P-256, P-384, P-521 or X25519")
        }
        let pair = @Crypto.KeyAgreement::make(random).generate_key_pair(crypto)
        (encode_jwk(pair.public_key), encode_jwk(pair.private_key))
      }
    }
    {
      public_key: jose_jwk(public_jwk, kid, alg, "enc"),
      private_key: @Config.Redacted::make(
        jose_jwk(private_jwk, kid, alg, "enc"),
        label="jwk",
      ),
    }
  })
}

///|
fn be32(n : Int32) -> Bytes {
  Bytes::makei(4, i => ((n >> (24 - 8 * i)) & 0xff).to_byte())
}

///|
/// The Concat KDF of RFC 7518 section 4.6.2 (NIST SP 800-56A, SHA-256):
/// `keydatalen` bytes from the shared secret `z`, with AlgorithmID, PartyUInfo
/// and PartyVInfo length-prefixed and SuppPubInfo the key length in bits.
fn concat_kdf(
  z : BytesView,
  keydatalen : Int32,
  algorithm_id : String,
  apu : BytesView,
  apv : BytesView,
) -> Bytes {
  let id = utf8(algorithm_id)
  let other = bytes_concat([
    be32(id.length())[:],
    id[:],
    be32(apu.length())[:],
    apu,
    be32(apv.length())[:],
    apv,
    be32(keydatalen * 8)[:],
  ])
  let digest = @Crypto.Digest::make()
  let out = Buffer()
  let mut counter = 1
  while out.length() < keydatalen {
    out.write_bytesview(
      digest.digest(Sha256, bytes_concat([be32(counter)[:], z, other[:]])),
    )
    counter += 1
  }
  out.to_bytes()[0:keydatalen].to_owned()
}

///|
/// The ECDH-ES key: the content key for direct agreement, or the AES-KW key for
/// ECDH-ES+A128KW / +A256KW.
fn ecdh_key_bytes(
  algorithm : JweKeyAlgorithm,
  enc : JweEncryption,
  z : BytesView,
  apu : BytesView,
  apv : BytesView,
) -> Bytes {
  match algorithm {
    EcdhEsA128KW => concat_kdf(z, 16, algorithm.name(), apu, apv)
    EcdhEsA256KW => concat_kdf(z, 32, algorithm.name(), apu, apv)
    _ => concat_kdf(z, enc.cek_length(), enc.name(), apu, apv)
  }
}

///|
fn shared_secret(
  private : @Crypto.KeyAgreementPrivateKey,
  public : @Crypto.KeyAgreementPublicKey,
) -> Bytes raise JoseError {
  match
    @Crypto.KeyAgreement::make(no_random()).derive_shared_secret(
      private, public,
    ) {
    Success(z) => z
    _ => raise_reason(DecryptionFailed)
  }
}

///|
/// The ephemeral public key of an ECDH-ES header: a public JWK of the recipient's
/// curve.
fn ephemeral_key(
  header : Map[String, Json],
  recipient : @Crypto.KeyAgreementPublicKey,
) -> @Crypto.KeyAgreementPublicKey raise JoseError {
  guard header.get("epk") is Some(Object(members)) else {
    invalid_token("The epk header parameter is missing or not an object")
  }
  let epk = validate_jwk(members) catch {
    _ => invalid_token("The epk header parameter is not a valid JWK")
  }
  if epk.is_private() {
    invalid_token("The epk header parameter cannot contain private members")
  }
  let algorithm = recipient.algorithm()
  let expected = match algorithm {
    X25519 => ("OKP", "X25519")
    Ecdh(c) => ("EC", c.name())
  }
  if epk.kty() != expected.0 || epk.crv() != Some(expected.1) {
    invalid_token("The epk curve does not match the key")
  }
  match
    @Crypto.KeyFormat::jwk().decode_public(
      KeyAgreement(algorithm),
      crypto_jwk(epk),
    ) {
    Success(KeyAgreement(k)) => k
    _ => invalid_token("The epk header parameter is not a valid public key")
  }
}

///|
/// An optional base64url header parameter (`apu`, `apv`).
fn optional_header_bytes(
  header : Map[String, Json],
  name : String,
) -> Bytes raise JoseError {
  match header.get(name) {
    None => b""
    Some(String(text)) =>
      match decode_segment(text) {
        Some(bytes) => bytes
        None => invalid_token("The \{name} header parameter is not base64url")
      }
    Some(_) => invalid_token("The \{name} header parameter must be a string")
  }
}

///|
/// The Crypto key families an asymmetric JWE algorithm accepts: RSA-OAEP with
/// its hash, or ECDH on P-256 / P-384 / P-521 / X25519 (the key itself says
/// which curve).
fn encryption_candidates(
  algorithm : JweKeyAlgorithm,
) -> Array[@Crypto.AsymmetricAlgorithm] raise JoseError {
  match oaep_algorithm(algorithm) {
    Some(oaep) => [KeyWrap(oaep)]
    None => {
      if !is_ecdh(algorithm) {
        invalid_argument(
          "\{algorithm.name()} is not an asymmetric algorithm: use import_encryption_secret",
        )
      }
      [
        KeyAgreement(Ecdh(P256)),
        KeyAgreement(Ecdh(P384)),
        KeyAgreement(Ecdh(P521)),
        KeyAgreement(X25519),
      ]
    }
  }
}

///|
/// Decode with the first candidate family that accepts the key; the error of
/// the last attempt explains a key that fits none.
fn[D, K] decode_encryption_key(
  algorithm : JweKeyAlgorithm,
  description : String,
  decode : (@Crypto.AsymmetricAlgorithm, D) -> @Concurrent.Outcome[
    K,
    @Crypto.CryptoError,
  ],
  data : D,
) -> K raise JoseError {
  let mut last : @Crypto.CryptoError? = None
  for family in encryption_candidates(algorithm) {
    match decode(family, data) {
      Success(key) => return key
      Failure(e) | FailureWithCleanup(e, _) => last = Some(e)
      _ => ()
    }
  }
  match last {
    Some(e) => raise crypto_failure(description, e)
    None => invalid_key(description)
  }
}

///|
fn[D] decode_encryption_public_with(
  format : @Crypto.KeyFormat[D],
  data : D,
  algorithm : JweKeyAlgorithm,
  encryption : JweEncryption?,
  kid : String?,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  run_jose(() => {
    let key = decode_encryption_key(
      algorithm,
      "Invalid public key for \{algorithm.name()}",
      (family, d) => format.decode_public(family, d),
      data,
    )
    { algorithm, encryption, kid, material: jwe_public_material(key), }
  })
}

///|
fn[D] decode_encryption_private_with(
  format : @Crypto.KeyFormat[D],
  data : D,
  algorithm : JweKeyAlgorithm,
  encryption : JweEncryption?,
  kid : String?,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  run_jose(() => {
    let key = decode_encryption_key(
      algorithm,
      "Could not import the private key for \{algorithm.name()}",
      (family, d) => format.decode_private(family, d),
      data,
    )
    let material = match key {
      KeyWrap(k) => {
        check_rsa_bits(Some(k.algorithm().modulus_length))
        OaepPrivate(k, @Crypto.KeyWrap::make(no_random()).public_key_of(k))
      }
      KeyAgreement(k) =>
        AgreementPrivate(
          k,
          @Crypto.KeyAgreement::make(no_random()).public_key_of(k),
        )
      _ => invalid_key("Expected an encryption key")
    }
    { algorithm, encryption, kid, material, }
  })
}

///|
/// Imports an SPKI (DER) public key for an asymmetric JWE algorithm (jose
/// `importSPKI`): RSA-OAEP / RSA-OAEP-256 need an RSA key of at least 2048
/// bits; the ECDH-ES algorithms take an EC P-256 / P-384 / P-521 or X25519 key,
/// whichever curve the key names. The key encrypts; it cannot decrypt.
/// `encryption`, when given, restricts the content encryption.
pub fn Jwk::import_encryption_spki(
  der : BytesView,
  algorithm : JweKeyAlgorithm,
  encryption? : JweEncryption,
  kid? : String,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  decode_encryption_public_with(
    @Crypto.KeyFormat::spki(),
    der.to_owned(),
    algorithm,
    encryption,
    kid,
  )
}

///|
/// Imports a PEM `PUBLIC KEY` (SPKI) for an asymmetric JWE algorithm (see
/// `import_encryption_spki`).
pub fn Jwk::import_encryption_spki_pem(
  pem : String,
  algorithm : JweKeyAlgorithm,
  encryption? : JweEncryption,
  kid? : String,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  decode_encryption_public_with(
    @Crypto.KeyFormat::pem(@Crypto.KeyFormat::spki()),
    pem,
    algorithm,
    encryption,
    kid,
  )
}

///|
/// Imports a redacted PKCS#8 (DER) private key for an asymmetric JWE algorithm
/// (jose `importPKCS8`; families as in `import_encryption_spki`). The key
/// decrypts, and encrypts to itself.
pub fn Jwk::import_encryption_pkcs8(
  input : @Config.Redacted[Bytes],
  algorithm : JweKeyAlgorithm,
  encryption? : JweEncryption,
  kid? : String,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  decode_encryption_private_with(
    @Crypto.KeyFormat::pkcs8(),
    input.value(),
    algorithm,
    encryption,
    kid,
  )
}

///|
/// Imports a redacted PEM `PRIVATE KEY` (PKCS#8) for an asymmetric JWE
/// algorithm (see `import_encryption_pkcs8`).
pub fn Jwk::import_encryption_pkcs8_pem(
  input : @Config.Redacted[String],
  algorithm : JweKeyAlgorithm,
  encryption? : JweEncryption,
  kid? : String,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  decode_encryption_private_with(
    @Crypto.KeyFormat::pem(@Crypto.KeyFormat::pkcs8()),
    input.value(),
    algorithm,
    encryption,
    kid,
  )
}

///|
fn jwe_public_crypto_key(key : JweKey) -> @Crypto.Key raise JoseError {
  match key.material {
    OaepPublic(k) | OaepPrivate(_, k) => Public(KeyWrap(k))
    AgreementPublic(k) | AgreementPrivate(_, k) => Public(KeyAgreement(k))
    _ => invalid_key("\{key.algorithm.name()} keys are not asymmetric")
  }
}

///|
fn jwe_private_crypto_key(key : JweKey) -> @Crypto.Key raise JoseError {
  match key.material {
    OaepPrivate(k, _) => Private(KeyWrap(k))
    AgreementPrivate(k, _) => Private(KeyAgreement(k))
    _ => invalid_key("Expected a private key")
  }
}

///|
/// The SPKI (DER) public key of an asymmetric JWE key (jose `exportSPKI`); a
/// private key exports its public half.
pub fn Jwk::export_encryption_spki(
  key : JweKey,
) -> @Concurrent.Outcome[Bytes, JoseError] {
  run_jose(() => {
    crypto_get(
      "Could not export the SPKI key",
      @Crypto.KeyFormat::spki().encode(jwe_public_crypto_key(key)),
    )
  })
}

///|
/// The PEM `PUBLIC KEY` of an asymmetric JWE key (see `export_encryption_spki`).
pub fn Jwk::export_encryption_spki_pem(
  key : JweKey,
) -> @Concurrent.Outcome[String, JoseError] {
  run_jose(() => {
    crypto_get(
      "Could not export the SPKI key",
      @Crypto.KeyFormat::pem(@Crypto.KeyFormat::spki()).encode(
        jwe_public_crypto_key(key),
      ),
    )
  })
}

///|
/// The redacted PKCS#8 (DER) private key of a private asymmetric JWE key (jose
/// `exportPKCS8`).
pub fn Jwk::export_encryption_pkcs8(
  key : JweKey,
) -> @Concurrent.Outcome[@Config.Redacted[Bytes], JoseError] {
  run_jose(() => {
    @Config.Redacted::make(
      crypto_get(
        "Could not export the PKCS#8 key",
        @Crypto.KeyFormat::pkcs8().encode(jwe_private_crypto_key(key)),
      ),
      label="pkcs8",
    )
  })
}

///|
/// The redacted PEM `PRIVATE KEY` of a private asymmetric JWE key (see
/// `export_encryption_pkcs8`).
pub fn Jwk::export_encryption_pkcs8_pem(
  key : JweKey,
) -> @Concurrent.Outcome[@Config.Redacted[String], JoseError] {
  run_jose(() => {
    @Config.Redacted::make(
      crypto_get(
        "Could not export the PKCS#8 key",
        @Crypto.KeyFormat::pem(@Crypto.KeyFormat::pkcs8()).encode(
          jwe_private_crypto_key(key),
        ),
      ),
      label="pkcs8",
    )
  })
}
