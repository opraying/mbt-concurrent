/// - **Overlay**: builder-values — Effect-v4 `KeyAgreement` service: X25519 and ECDH (P-256 / P-384 / P-521) key pairs and shared secrets.

///|
/// A key agreement algorithm (Effect `KeyAgreement.Algorithm`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum KeyAgreementAlgorithm {
  X25519
  Ecdh(EcCurve)
}

///|
/// X25519 (RFC 7748), with 32-byte shared secrets (Effect `KeyAgreement.x25519`).
pub fn KeyAgreementAlgorithm::x25519() -> KeyAgreementAlgorithm {
  X25519
}

///|
/// ECDH on P-256, with 32-byte shared secrets (Effect `KeyAgreement.ecdhP256`).
pub fn KeyAgreementAlgorithm::ecdh_p256() -> KeyAgreementAlgorithm {
  Ecdh(P256)
}

///|
/// ECDH on P-384, with 48-byte shared secrets (Effect `KeyAgreement.ecdhP384`).
pub fn KeyAgreementAlgorithm::ecdh_p384() -> KeyAgreementAlgorithm {
  Ecdh(P384)
}

///|
/// ECDH on P-521, with 66-byte shared secrets (Effect `KeyAgreement.ecdhP521`).
pub fn KeyAgreementAlgorithm::ecdh_p521() -> KeyAgreementAlgorithm {
  Ecdh(P521)
}

///|
/// Effect name of the algorithm (`"x25519"`, `"ecdhP256"`, ...).
pub fn KeyAgreementAlgorithm::name(self : KeyAgreementAlgorithm) -> String {
  match self {
    X25519 => "x25519"
    Ecdh(P256) => "ecdhP256"
    Ecdh(P384) => "ecdhP384"
    Ecdh(P521) => "ecdhP521"
  }
}

///|
/// Shared secret length in bytes (32, or the curve's coordinate size).
pub fn KeyAgreementAlgorithm::secret_length(
  self : KeyAgreementAlgorithm,
) -> Int32 {
  match self {
    X25519 => 32
    Ecdh(c) => c.coordinate_size()
  }
}

///|
fn KeyAgreementAlgorithm::kind(self : KeyAgreementAlgorithm) -> KeyKind {
  match self {
    X25519 => X25519
    Ecdh(c) => Ec(c)
  }
}

///|
pub impl Show for KeyAgreementAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend KeyAgreementAlgorithm with Show::{output, to_string}

///|
/// A key agreement private key (Effect `KeyAgreement.PrivateKey`). Only its
/// algorithm appears in `Show` / `Debug` output.
pub struct KeyAgreementPrivateKey {
  priv algorithm : KeyAgreementAlgorithm
  priv material : PrivMaterial
}

///|
/// A key agreement public key (Effect `KeyAgreement.PublicKey`).
pub struct KeyAgreementPublicKey {
  priv algorithm : KeyAgreementAlgorithm
  priv material : PubMaterial
}

///|
/// A private key and its public key (Effect `KeyAgreement.KeyPair`).
pub struct KeyAgreementKeyPair {
  private_key : KeyAgreementPrivateKey
  public_key : KeyAgreementPublicKey
}

///|
/// The algorithm this key belongs to.
pub fn KeyAgreementPrivateKey::algorithm(
  self : KeyAgreementPrivateKey,
) -> KeyAgreementAlgorithm {
  self.algorithm
}

///|
/// The algorithm this key belongs to.
pub fn KeyAgreementPublicKey::algorithm(
  self : KeyAgreementPublicKey,
) -> KeyAgreementAlgorithm {
  self.algorithm
}

///|
/// Export the stored bytes (Effect `KeyAgreement.toBytes`): the raw 32-byte key for
/// X25519, PKCS#8 DER for ECDH.
pub fn KeyAgreementPrivateKey::to_bytes(self : KeyAgreementPrivateKey) -> Bytes {
  match self.material {
    X25519(k, _) => k
    other => pkcs8_encode(other)
  }
}

///|
/// Export the stored bytes (Effect `KeyAgreement.toBytes`): the raw 32-byte key for
/// X25519, the uncompressed SEC1 point for ECDH.
pub fn KeyAgreementPublicKey::to_bytes(self : KeyAgreementPublicKey) -> Bytes {
  match self.material {
    X25519(p) => p
    Ec(_, p) => p
    other => spki_encode(other)
  }
}

///|
pub impl Show for KeyAgreementPrivateKey with fn output(self, logger) {
  redacted_key_output(logger, "KeyAgreementPrivateKey", self.algorithm.name())
}

///|
pub extend KeyAgreementPrivateKey with Show::{output, to_string}

///|
pub impl @debug.Debug for KeyAgreementPrivateKey with fn to_repr(self) {
  @debug.Repr::literal(
    "KeyAgreementPrivateKey(\{self.algorithm.name()}, <redacted>)",
  )
}

///|
pub impl Show for KeyAgreementPublicKey with fn output(self, logger) {
  redacted_key_output(logger, "KeyAgreementPublicKey", self.algorithm.name())
}

///|
pub extend KeyAgreementPublicKey with Show::{output, to_string}

///|
pub impl @debug.Debug for KeyAgreementPublicKey with fn to_repr(self) {
  @debug.Repr::literal(
    "KeyAgreementPublicKey(\{self.algorithm.name()}, <redacted>)",
  )
}

///|
/// KeyAgreement service (Effect `KeyAgreement`): key-pair generation, shared
/// secrets and public-key derivation. Shared secrets are raw curve output: pass
/// them through `Kdf` (HKDF) before using them as keys.
pub struct KeyAgreement {
  priv random : SecureRandom
}

///|
/// The pure-MoonBit `KeyAgreement` implementation (Effect
/// `KeyAgreement.layerWebCrypto`); private keys come from `random`.
pub fn KeyAgreement::make(random : SecureRandom) -> KeyAgreement {
  { random, }
}

///|
/// Build an X25519 private key from its 32 bytes (Effect
/// `KeyAgreement.privateKey`). Fails with `InvalidKey` for another length and for
/// ECDH, whose private keys have no raw form (use `KeyFormat`).
pub fn KeyAgreement::private_key(
  algorithm : KeyAgreementAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[KeyAgreementPrivateKey, CryptoError] {
  match algorithm {
    X25519 => {
      if bytes.length() != 32 {
        return invalid_key(
          "KeyAgreement",
          "privateKey",
          "Expected a 32-byte X25519 private key, not \{bytes.length()} bytes",
        )
      }
      Success({ algorithm, material: x25519_private_material(bytes), })
    }
    Ecdh(_) =>
      invalid_key(
        "KeyAgreement",
        "privateKey",
        "\{algorithm.name()} private keys have no raw form; decode them with KeyFormat",
      )
  }
}

///|
/// Build a public key from its raw form (Effect `KeyAgreement.publicKey`): 32 bytes
/// for X25519, or an uncompressed SEC1 point for ECDH. Fails with `InvalidKey` for
/// a wrong length, a compressed point or a point off the curve.
pub fn KeyAgreement::public_key(
  algorithm : KeyAgreementAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[KeyAgreementPublicKey, CryptoError] {
  match algorithm {
    X25519 => {
      if bytes.length() != 32 {
        return invalid_key(
          "KeyAgreement",
          "publicKey",
          "Expected a 32-byte X25519 public key, not \{bytes.length()} bytes",
        )
      }
      Success({ algorithm, material: X25519(bytes.to_owned()), })
    }
    Ecdh(curve) =>
      match ec_public_material(curve, bytes, allow_compressed=false) {
        Ok(material) => Success({ algorithm, material, })
        Err(e) => invalid_key("KeyAgreement", "publicKey", e)
      }
  }
}

///|
/// Generate a key pair (Effect `KeyAgreement.generateKeyPair`).
pub fn KeyAgreement::generate_key_pair(
  self : KeyAgreement,
  algorithm : KeyAgreementAlgorithm,
) -> KeyAgreementKeyPair {
  let material = generate_material(algorithm.kind(), self.random, 0)
  let private_key = KeyAgreementPrivateKey::{ algorithm, material, }
  { private_key, public_key: private_key.public(), }
}

///|
fn KeyAgreementPrivateKey::public(
  self : KeyAgreementPrivateKey,
) -> KeyAgreementPublicKey {
  { algorithm: self.algorithm, material: self.material.public(), }
}

///|
/// The public key of a private key (Effect `KeyAgreement.publicKeyOf`).
pub fn KeyAgreement::public_key_of(
  _self : KeyAgreement,
  private_key : KeyAgreementPrivateKey,
) -> KeyAgreementPublicKey {
  private_key.public()
}

///|
/// The secret shared by `private_key` and the peer's `public_key` (Effect
/// `KeyAgreement.deriveSharedSecret`). Fails with `InvalidKey` when the keys
/// belong to different algorithms, and when an X25519 peer key has low order,
/// which makes the secret all zeros (RFC 7748 6.1).
pub fn KeyAgreement::derive_shared_secret(
  _self : KeyAgreement,
  private_key : KeyAgreementPrivateKey,
  public_key : KeyAgreementPublicKey,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  if private_key.algorithm != public_key.algorithm {
    return invalid_key(
      "KeyAgreement",
      "deriveSharedSecret",
      "Expected a \{private_key.algorithm.name()} public key, not \{public_key.algorithm.name()}",
    )
  }
  match (private_key.material, public_key.material) {
    (X25519(k, _), X25519(peer)) => {
      let secret = x25519(k, peer)
      if ct_equal(secret, Bytes::make(32, b'\x00')) {
        return invalid_key(
          "KeyAgreement", "deriveSharedSecret", "X25519 shared secret must not be all zeros",
        )
      }
      Success(secret)
    }
    (Ec(curve, d, _), Ec(_, point)) => {
      let c = curve.params()
      guard c.decode_point(point) is Some(q) else {
        return invalid_key(
          "KeyAgreement", "deriveSharedSecret", "Invalid peer public key",
        )
      }
      match c.ecdh(limbs_from_be(d, c.n.k), q) {
        Some(secret) => Success(secret)
        None =>
          invalid_key(
            "KeyAgreement", "deriveSharedSecret", "Invalid peer public key",
          )
      }
    }
    _ =>
      invalid_key(
        "KeyAgreement", "deriveSharedSecret", "Mismatched key material",
      )
  }
}
