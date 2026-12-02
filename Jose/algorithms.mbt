/// - **Overlay**: builder-values — the JOSE algorithm registry: JWS, JWE key-management and content-encryption identifiers with their key types and backend availability.

///|
/// A JWS algorithm (RFC 7518 section 3.1; Effect `Jwk.Algorithm`).
///
/// Every algorithm Effect names is listed, so code written against this enum does
/// not change when a backend lands. `is_supported` says whether one is available:
/// today the HMAC algorithms; the RSA, RSA-PSS, ECDSA and EdDSA ones are pending
/// asymmetric support in `Crypto`. `Unsecured` is `"none"` (RFC 7519 section 6):
/// it is only accepted with the key from `JwsKey::unsecured`.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum JwsAlgorithm {
  HS256
  HS384
  HS512
  RS256
  RS384
  RS512
  PS256
  PS384
  PS512
  ES256
  ES384
  ES512
  EdDSA
  Unsecured
}

///|
/// Every registered JWS algorithm, in registry order.
pub fn JwsAlgorithm::all() -> Array[JwsAlgorithm] {
  [
    HS256,
    HS384,
    HS512,
    RS256,
    RS384,
    RS512,
    PS256,
    PS384,
    PS512,
    ES256,
    ES384,
    ES512,
    EdDSA,
    Unsecured,
  ]
}

///|
/// The registered `alg` value (`"HS256"`, ..., `"EdDSA"`, `"none"`).
pub fn JwsAlgorithm::name(self : JwsAlgorithm) -> String {
  match self {
    HS256 => "HS256"
    HS384 => "HS384"
    HS512 => "HS512"
    RS256 => "RS256"
    RS384 => "RS384"
    RS512 => "RS512"
    PS256 => "PS256"
    PS384 => "PS384"
    PS512 => "PS512"
    ES256 => "ES256"
    ES384 => "ES384"
    ES512 => "ES512"
    EdDSA => "EdDSA"
    Unsecured => "none"
  }
}

///|
/// Looks up an `alg` value. Names are case-sensitive.
pub fn JwsAlgorithm::from_name(name : StringView) -> JwsAlgorithm? {
  let name = name.to_owned()
  for alg in JwsAlgorithm::all() {
    if alg.name() == name {
      return Some(alg)
    }
  }
  None
}

///|
/// The JWK `kty` a key for this algorithm must have (`"oct"`, `"RSA"`, `"EC"` or
/// `"OKP"`); `None` for `Unsecured`.
pub fn JwsAlgorithm::kty(self : JwsAlgorithm) -> String? {
  match self {
    HS256 | HS384 | HS512 => Some("oct")
    RS256 | RS384 | RS512 | PS256 | PS384 | PS512 => Some("RSA")
    ES256 | ES384 | ES512 => Some("EC")
    EdDSA => Some("OKP")
    Unsecured => None
  }
}

///|
/// The JWK `crv` a key for this algorithm must have, if any (`"P-256"`, `"P-384"`,
/// `"P-521"` or `"Ed25519"`).
pub fn JwsAlgorithm::crv(self : JwsAlgorithm) -> String? {
  match self {
    ES256 => Some("P-256")
    ES384 => Some("P-384")
    ES512 => Some("P-521")
    EdDSA => Some("Ed25519")
    _ => None
  }
}

///|
/// Whether this is an asymmetric signature algorithm (Effect
/// `Jwk.AsymmetricAlgorithm`).
pub fn JwsAlgorithm::is_asymmetric(self : JwsAlgorithm) -> Bool {
  match self {
    HS256 | HS384 | HS512 | Unsecured => false
    _ => true
  }
}

///|
/// Whether a backend for this algorithm is available today.
pub fn JwsAlgorithm::is_supported(self : JwsAlgorithm) -> Bool {
  match self {
    HS256 | HS384 | HS512 | Unsecured => true
    _ => false
  }
}

///|
pub impl Show for JwsAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend JwsAlgorithm with Show::{output, to_string}

///|
/// The HMAC of an `HS*` algorithm.
fn JwsAlgorithm::hmac(self : JwsAlgorithm) -> @Crypto.MacAlgorithm? {
  match self {
    HS256 => Some(HmacSha256)
    HS384 => Some(HmacSha384)
    HS512 => Some(HmacSha512)
    _ => None
  }
}

///|
/// A JWE key-management algorithm (RFC 7518 section 4).
///
/// `is_supported` says whether a backend is available: today `dir`, AES Key Wrap,
/// AES-GCM key wrap and PBES2; RSA-OAEP and ECDH-ES are pending asymmetric support in
/// `Crypto`. `RSA1_5` is deliberately absent (RFC 8725 section 3.2), as are the
/// AES-192 variants, which `Crypto` does not provide.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum JweKeyAlgorithm {
  Dir
  A128KW
  A256KW
  A128GCMKW
  A256GCMKW
  Pbes2Hs256A128KW
  Pbes2Hs512A256KW
  RsaOaep
  RsaOaep256
  EcdhEs
  EcdhEsA128KW
  EcdhEsA256KW
}

///|
/// Every registered key-management algorithm, in registry order.
pub fn JweKeyAlgorithm::all() -> Array[JweKeyAlgorithm] {
  [
    Dir,
    A128KW,
    A256KW,
    A128GCMKW,
    A256GCMKW,
    Pbes2Hs256A128KW,
    Pbes2Hs512A256KW,
    RsaOaep,
    RsaOaep256,
    EcdhEs,
    EcdhEsA128KW,
    EcdhEsA256KW,
  ]
}

///|
/// The registered `alg` value (`"dir"`, `"A128KW"`, `"PBES2-HS256+A128KW"`, ...).
pub fn JweKeyAlgorithm::name(self : JweKeyAlgorithm) -> String {
  match self {
    Dir => "dir"
    A128KW => "A128KW"
    A256KW => "A256KW"
    A128GCMKW => "A128GCMKW"
    A256GCMKW => "A256GCMKW"
    Pbes2Hs256A128KW => "PBES2-HS256+A128KW"
    Pbes2Hs512A256KW => "PBES2-HS512+A256KW"
    RsaOaep => "RSA-OAEP"
    RsaOaep256 => "RSA-OAEP-256"
    EcdhEs => "ECDH-ES"
    EcdhEsA128KW => "ECDH-ES+A128KW"
    EcdhEsA256KW => "ECDH-ES+A256KW"
  }
}

///|
/// Looks up an `alg` value. Names are case-sensitive.
pub fn JweKeyAlgorithm::from_name(name : StringView) -> JweKeyAlgorithm? {
  let name = name.to_owned()
  for alg in JweKeyAlgorithm::all() {
    if alg.name() == name {
      return Some(alg)
    }
  }
  None
}

///|
/// The JWK `kty` a key for this algorithm must have (`"oct"`, `"RSA"` or `"EC"`).
pub fn JweKeyAlgorithm::kty(self : JweKeyAlgorithm) -> String {
  match self {
    RsaOaep | RsaOaep256 => "RSA"
    EcdhEs | EcdhEsA128KW | EcdhEsA256KW => "EC"
    _ => "oct"
  }
}

///|
/// Whether a backend for this algorithm is available today.
pub fn JweKeyAlgorithm::is_supported(self : JweKeyAlgorithm) -> Bool {
  match self {
    RsaOaep | RsaOaep256 | EcdhEs | EcdhEsA128KW | EcdhEsA256KW => false
    _ => true
  }
}

///|
pub impl Show for JweKeyAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend JweKeyAlgorithm with Show::{output, to_string}

///|
/// The fixed key length in bytes of a symmetric key-wrapping algorithm.
fn JweKeyAlgorithm::kek_length(self : JweKeyAlgorithm) -> Int32? {
  match self {
    A128KW | A128GCMKW => Some(16)
    A256KW | A256GCMKW => Some(32)
    _ => None
  }
}

///|
/// A JWE content-encryption algorithm (RFC 7518 section 5). All are supported.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum JweEncryption {
  A128GCM
  A256GCM
  A128CbcHs256
  A256CbcHs512
}

///|
/// Every supported content-encryption algorithm, in registry order.
pub fn JweEncryption::all() -> Array[JweEncryption] {
  [A128GCM, A256GCM, A128CbcHs256, A256CbcHs512]
}

///|
/// The registered `enc` value (`"A128GCM"`, `"A256GCM"`, `"A128CBC-HS256"`,
/// `"A256CBC-HS512"`).
pub fn JweEncryption::name(self : JweEncryption) -> String {
  match self {
    A128GCM => "A128GCM"
    A256GCM => "A256GCM"
    A128CbcHs256 => "A128CBC-HS256"
    A256CbcHs512 => "A256CBC-HS512"
  }
}

///|
/// Looks up an `enc` value. Names are case-sensitive.
pub fn JweEncryption::from_name(name : StringView) -> JweEncryption? {
  let name = name.to_owned()
  for enc in JweEncryption::all() {
    if enc.name() == name {
      return Some(enc)
    }
  }
  None
}

///|
/// Content-encryption key length in bytes (16, 32, 32 or 64).
pub fn JweEncryption::cek_length(self : JweEncryption) -> Int32 {
  match self {
    A128GCM => 16
    A256GCM | A128CbcHs256 => 32
    A256CbcHs512 => 64
  }
}

///|
/// Initialization vector length in bytes (12 for GCM, 16 for CBC).
pub fn JweEncryption::iv_length(self : JweEncryption) -> Int32 {
  match self {
    A128GCM | A256GCM => 12
    A128CbcHs256 | A256CbcHs512 => 16
  }
}

///|
/// Authentication tag length in bytes (16, or 32 for A256CBC-HS512).
pub fn JweEncryption::tag_length(self : JweEncryption) -> Int32 {
  match self {
    A256CbcHs512 => 32
    _ => 16
  }
}

///|
pub impl Show for JweEncryption with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend JweEncryption with Show::{output, to_string}
