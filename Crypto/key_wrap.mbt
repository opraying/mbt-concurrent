/// - **Overlay**: builder-values — Effect-v4 `KeyWrap` service (AES-KW, RFC 3394) and the `SecretAlgorithm` / `SecretKey` unions it wraps.

///|
/// Key-wrapping algorithm (Effect `KeyWrap.AesKw`: `aes128Kw`, `aes256Kw`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum KeyWrapAlgorithm {
  Aes128Kw
  Aes256Kw
}

///|
/// Effect name of the algorithm (`"aes128Kw"` or `"aes256Kw"`).
pub fn KeyWrapAlgorithm::name(self : KeyWrapAlgorithm) -> String {
  match self {
    Aes128Kw => "aes128Kw"
    Aes256Kw => "aes256Kw"
  }
}

///|
/// Key length in bytes (16 or 32).
pub fn KeyWrapAlgorithm::key_length(self : KeyWrapAlgorithm) -> Int32 {
  match self {
    Aes128Kw => 16
    Aes256Kw => 32
  }
}

///|
pub impl Show for KeyWrapAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend KeyWrapAlgorithm with Show::{output, to_string}

///|
/// A key-encryption key (Effect `KeyWrap.Key`). Its bytes never appear in `Show` /
/// `Debug` output.
pub struct KeyWrapKey {
  priv algorithm : KeyWrapAlgorithm
  priv bytes : Bytes
}

///|
/// The algorithm this key belongs to.
pub fn KeyWrapKey::algorithm(self : KeyWrapKey) -> KeyWrapAlgorithm {
  self.algorithm
}

///|
/// Export the raw key bytes (Effect `KeyWrap.toBytes`).
pub fn KeyWrapKey::to_bytes(self : KeyWrapKey) -> Bytes {
  self.bytes
}

///|
pub impl Show for KeyWrapKey with fn output(self, logger) {
  redacted_key_output(logger, "KeyWrapKey", self.algorithm.name())
}

///|
pub extend KeyWrapKey with Show::{output, to_string}

///|
pub impl @debug.Debug for KeyWrapKey with fn to_repr(self) {
  @debug.Repr::literal("KeyWrapKey(\{self.algorithm.name()}, <redacted>)")
}

///|
/// Any secret-key algorithm (Effect `KeyFormat.SecretAlgorithm`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum SecretAlgorithm {
  Aead(AeadAlgorithm)
  Cipher(CipherAlgorithm)
  Mac(MacAlgorithm)
  KeyWrap(KeyWrapAlgorithm)
}

///|
/// Effect name of the wrapped algorithm.
pub fn SecretAlgorithm::name(self : SecretAlgorithm) -> String {
  match self {
    Aead(a) => a.name()
    Cipher(a) => a.name()
    Mac(a) => a.name()
    KeyWrap(a) => a.name()
  }
}

///|
pub impl Show for SecretAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend SecretAlgorithm with Show::{output, to_string}

///|
/// Any secret key (Effect `KeyFormat.SecretKey`).
pub(all) enum SecretKey {
  Aead(AeadKey)
  Cipher(CipherKey)
  Mac(MacKey)
  KeyWrap(KeyWrapKey)
}

///|
/// The algorithm of this key.
pub fn SecretKey::algorithm(self : SecretKey) -> SecretAlgorithm {
  match self {
    Aead(k) => Aead(k.algorithm)
    Cipher(k) => Cipher(k.algorithm)
    Mac(k) => Mac(k.algorithm)
    KeyWrap(k) => KeyWrap(k.algorithm)
  }
}

///|
/// Export the raw key bytes.
pub fn SecretKey::to_bytes(self : SecretKey) -> Bytes {
  match self {
    Aead(k) => k.bytes
    Cipher(k) => k.bytes
    Mac(k) => k.bytes
    KeyWrap(k) => k.bytes
  }
}

///|
pub impl Show for SecretKey with fn output(self, logger) {
  match self {
    Aead(k) => Show::output(k, logger)
    Cipher(k) => Show::output(k, logger)
    Mac(k) => Show::output(k, logger)
    KeyWrap(k) => Show::output(k, logger)
  }
}

///|
pub extend SecretKey with Show::{output, to_string}

///|
/// Import raw bytes as a key of `algorithm` (the per-family `key` functions).
pub fn SecretAlgorithm::import_key(
  self : SecretAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[SecretKey, CryptoError] {
  match self {
    Aead(a) => Aead::key(a, bytes).map(k => SecretKey::Aead(k))
    Cipher(a) => Cipher::key(a, bytes).map(k => SecretKey::Cipher(k))
    Mac(a) => Mac::key(a, bytes).map(k => SecretKey::Mac(k))
    KeyWrap(a) => KeyWrap::key(a, bytes).map(k => SecretKey::KeyWrap(k))
  }
}

///|
/// KeyWrap service (Effect `KeyWrap`): wrap secret keys under a key-encryption key
/// with AES Key Wrap (RFC 3394), whose integrity check rejects tampering on unwrap.
pub struct KeyWrap {
  priv random : SecureRandom
}

///|
/// The pure-MoonBit `KeyWrap` implementation (Effect `KeyWrap.layerWebCrypto`);
/// keys are generated from `random`.
pub fn KeyWrap::make(random : SecureRandom) -> KeyWrap {
  { random, }
}

///|
/// Import raw key-encryption-key bytes (Effect `KeyWrap.key`). Fails with
/// `InvalidKey` unless the length is the algorithm's key length.
pub fn KeyWrap::key(
  algorithm : KeyWrapAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[KeyWrapKey, CryptoError] {
  if bytes.length() != algorithm.key_length() {
    return invalid_key(
      "KeyWrap",
      "key",
      "Expected a \{algorithm.key_length()}-byte key for \{algorithm.name()}, not \{bytes.length()} bytes",
    )
  }
  Success({ algorithm, bytes: bytes.to_owned(), })
}

///|
/// Generate a random key-encryption key (Effect `KeyWrap.generateKey`).
pub fn KeyWrap::generate_key(
  self : KeyWrap,
  algorithm : KeyWrapAlgorithm,
) -> KeyWrapKey {
  { algorithm, bytes: self.random.next_bytes(algorithm.key_length()), }
}

///|
/// Wrap `key` under `wrap_key` (Effect `KeyWrap.wrap`); the result is 8 bytes longer
/// than the key. Fails with `InvalidArgument` unless the key is a multiple of 8
/// bytes and at least 16 bytes long (RFC 3394).
pub fn KeyWrap::wrap(
  _self : KeyWrap,
  wrap_key : KeyWrapKey,
  key : SecretKey,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  let bytes = key.to_bytes()
  if bytes.length() % 8 != 0 || bytes.length() < 16 {
    return invalid_argument(
      "KeyWrap",
      "wrap",
      "AES-KW needs a multiple of 8 bytes and at least 16 bytes, not \{bytes.length()}",
    )
  }
  Success(aes_kw_wrap(wrap_key.bytes, bytes))
}

///|
/// Unwrap `wrapped` into a key of `algorithm` (Effect `KeyWrap.unwrap`). Fails with
/// `DecryptionFailed` when the integrity check fails (wrong key or tampering),
/// `InvalidArgument` for a malformed length, and `InvalidKey` when the unwrapped
/// bytes do not fit `algorithm`.
pub fn KeyWrap::unwrap(
  _self : KeyWrap,
  unwrap_key : KeyWrapKey,
  algorithm : SecretAlgorithm,
  wrapped : BytesView,
) -> @Concurrent.Outcome[SecretKey, CryptoError] {
  if wrapped.length() % 8 != 0 || wrapped.length() < 24 {
    return invalid_argument(
      "KeyWrap",
      "unwrap",
      "AES-KW needs a multiple of 8 bytes and at least 24 bytes, not \{wrapped.length()}",
    )
  }
  match aes_kw_unwrap(unwrap_key.bytes, wrapped) {
    None => decryption_failed("KeyWrap", "unwrap")
    Some(bytes) =>
      match algorithm.import_key(bytes) {
        Failure(e) => crypto_fail("KeyWrap", "unwrap", e.reason())
        other => other
      }
  }
}
