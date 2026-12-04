/// - **Overlay**: builder-values — Effect-v4 `Aead` service: AES-128/256-GCM, ChaCha20-Poly1305 and XChaCha20-Poly1305 keys, encryption and authenticated decryption.

///|
/// Authenticated-encryption algorithm (Effect `Aead.Algorithm`: `aes128Gcm`,
/// `aes256Gcm`, `chacha20Poly1305`, `xchacha20Poly1305`). Every algorithm appends
/// a 16-byte tag to the ciphertext.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum AeadAlgorithm {
  Aes128Gcm
  Aes256Gcm
  ChaCha20Poly1305
  XChaCha20Poly1305
}

///|
/// Effect name of the algorithm (`"aes256Gcm"`, `"chacha20Poly1305"`, ...).
pub fn AeadAlgorithm::name(self : AeadAlgorithm) -> String {
  match self {
    Aes128Gcm => "aes128Gcm"
    Aes256Gcm => "aes256Gcm"
    ChaCha20Poly1305 => "chacha20Poly1305"
    XChaCha20Poly1305 => "xchacha20Poly1305"
  }
}

///|
/// Key length in bytes (16 or 32).
pub fn AeadAlgorithm::key_length(self : AeadAlgorithm) -> Int32 {
  match self {
    Aes128Gcm => 16
    _ => 32
  }
}

///|
/// Nonce length in bytes (12, or 24 for XChaCha20-Poly1305).
pub fn AeadAlgorithm::nonce_length(self : AeadAlgorithm) -> Int32 {
  match self {
    XChaCha20Poly1305 => 24
    _ => 12
  }
}

///|
/// Authentication tag length in bytes (always 16).
pub fn AeadAlgorithm::tag_length(_self : AeadAlgorithm) -> Int32 {
  16
}

///|
/// AES-128-GCM, with a 16-byte key and a 12-byte nonce (Effect `Aead.aes128Gcm`).
pub fn AeadAlgorithm::aes128_gcm() -> AeadAlgorithm {
  Aes128Gcm
}

///|
/// AES-256-GCM, with a 32-byte key and a 12-byte nonce (Effect `Aead.aes256Gcm`).
pub fn AeadAlgorithm::aes256_gcm() -> AeadAlgorithm {
  Aes256Gcm
}

///|
/// ChaCha20-Poly1305 (RFC 8439), with a 32-byte key and a 12-byte nonce
/// (Effect `Aead.chacha20Poly1305`).
pub fn AeadAlgorithm::chacha20_poly1305() -> AeadAlgorithm {
  ChaCha20Poly1305
}

///|
/// XChaCha20-Poly1305 (draft-irtf-cfrg-xchacha-03), with a 32-byte key and a
/// 24-byte nonce (Effect `Aead.xchacha20Poly1305`).
pub fn AeadAlgorithm::xchacha20_poly1305() -> AeadAlgorithm {
  XChaCha20Poly1305
}

///|
pub impl Show for AeadAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend AeadAlgorithm with Show::{output, to_string}

///|
/// An AEAD key (Effect `Aead.Key`). Its bytes never appear in `Show` / `Debug` output.
pub struct AeadKey {
  priv algorithm : AeadAlgorithm
  priv bytes : Bytes
}

///|
/// The algorithm this key belongs to.
pub fn AeadKey::algorithm(self : AeadKey) -> AeadAlgorithm {
  self.algorithm
}

///|
/// Export the raw key bytes (Effect `Aead.toBytes`).
pub fn AeadKey::to_bytes(self : AeadKey) -> Bytes {
  self.bytes
}

///|
pub impl Show for AeadKey with fn output(self, logger) {
  redacted_key_output(logger, "AeadKey", self.algorithm.name())
}

///|
pub extend AeadKey with Show::{output, to_string}

///|
pub impl @debug.Debug for AeadKey with fn to_repr(self) {
  @debug.Repr::literal("AeadKey(\{self.algorithm.name()}, <redacted>)")
}

///|
/// Aead service (Effect `Aead`): key generation, encryption and authenticated
/// decryption. Never reuse a nonce with the same key: for AES-GCM and
/// ChaCha20-Poly1305 a repeat reveals the XOR of the plaintexts and lets an attacker
/// forge tags. Random 12-byte nonces are safe for about 2^32 messages per key;
/// XChaCha20-Poly1305's 24-byte nonces can always be random.
pub struct Aead {
  priv random : SecureRandom
}

///|
/// The pure-MoonBit `Aead` implementation (Effect `Aead.layerWebCrypto`) for every
/// algorithm on every target; keys are generated from `random`.
pub fn Aead::make(random : SecureRandom) -> Aead {
  { random, }
}

///|
/// Import raw key bytes (Effect `Aead.key`). Fails with `InvalidKey` unless the
/// length is the algorithm's key length.
pub fn Aead::key(
  algorithm : AeadAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[AeadKey, CryptoError] {
  if bytes.length() != algorithm.key_length() {
    return invalid_key(
      "Aead",
      "key",
      "Expected a \{algorithm.key_length()}-byte key for \{algorithm.name()}, not \{bytes.length()} bytes",
    )
  }
  Success({ algorithm, bytes: bytes.to_owned(), })
}

///|
/// Generate a random key (Effect `Aead.generateKey`).
pub fn Aead::generate_key(self : Aead, algorithm : AeadAlgorithm) -> AeadKey {
  { algorithm, bytes: self.random.next_bytes(algorithm.key_length()), }
}

///|
/// Encrypt and authenticate `plaintext` and `aad` (Effect `Aead.encrypt`); returns
/// ciphertext || 16-byte tag. Fails with `InvalidArgument` for a nonce of the wrong
/// length or AES-GCM plaintext over 2^36 - 32 bytes.
pub fn Aead::encrypt(
  _self : Aead,
  key : AeadKey,
  plaintext : BytesView,
  nonce~ : BytesView,
  aad? : BytesView,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  let algorithm = key.algorithm
  if nonce.length() != algorithm.nonce_length() {
    return invalid_argument(
      "Aead",
      "encrypt",
      "\{algorithm.name()} nonces must contain exactly \{algorithm.nonce_length()} bytes",
    )
  }
  let aad = match aad {
    Some(a) => a
    None => b""[:]
  }
  match algorithm {
    Aes128Gcm | Aes256Gcm => {
      // GCM limits the plaintext to 2^39 - 256 bits.
      if plaintext.length().to_int64() > 0xFFFFFFFE0L {
        return invalid_argument(
          "Aead", "encrypt", "AES-GCM plaintext cannot exceed 2^36 - 32 bytes",
        )
      }
      Success(aes_gcm_seal(key.bytes, nonce, plaintext, aad))
    }
    ChaCha20Poly1305 =>
      Success(chacha20_poly1305_seal(key.bytes, nonce, plaintext, aad))
    XChaCha20Poly1305 =>
      Success(xchacha20_poly1305_seal(key.bytes, nonce, plaintext, aad))
  }
}

///|
/// Verify and decrypt ciphertext || tag (Effect `Aead.decrypt`). The tag is checked
/// in constant time before any plaintext is released. Fails with `DecryptionFailed`
/// for any tampering, a wrong key, nonce or `aad`, or input shorter than the tag,
/// and with `InvalidArgument` for a nonce of the wrong length.
pub fn Aead::decrypt(
  _self : Aead,
  key : AeadKey,
  ciphertext : BytesView,
  nonce~ : BytesView,
  aad? : BytesView,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  let algorithm = key.algorithm
  if nonce.length() != algorithm.nonce_length() {
    return invalid_argument(
      "Aead",
      "decrypt",
      "\{algorithm.name()} nonces must contain exactly \{algorithm.nonce_length()} bytes",
    )
  }
  if ciphertext.length() < 16 {
    return decryption_failed("Aead", "decrypt")
  }
  let aad = match aad {
    Some(a) => a
    None => b""[:]
  }
  let opened = match algorithm {
    Aes128Gcm | Aes256Gcm => aes_gcm_open(key.bytes, nonce, ciphertext, aad)
    ChaCha20Poly1305 =>
      chacha20_poly1305_open(key.bytes, nonce, ciphertext, aad)
    XChaCha20Poly1305 =>
      xchacha20_poly1305_open(key.bytes, nonce, ciphertext, aad)
  }
  match opened {
    Some(plaintext) => Success(plaintext)
    None => decryption_failed("Aead", "decrypt")
  }
}
