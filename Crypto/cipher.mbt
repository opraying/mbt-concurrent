/// - **Overlay**: builder-values — Effect-v4 `Cipher` service: unauthenticated AES-128/256 in CTR and CBC (PKCS#7) modes.

///|
/// Unauthenticated cipher algorithm (Effect `Cipher.Algorithm`: `aes128Ctr`,
/// `aes256Ctr`, `aes128Cbc`, `aes256Cbc`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum CipherAlgorithm {
  Aes128Ctr
  Aes256Ctr
  Aes128Cbc
  Aes256Cbc
}

///|
/// Effect name of the algorithm (`"aes128Ctr"`, ...).
pub fn CipherAlgorithm::name(self : CipherAlgorithm) -> String {
  match self {
    Aes128Ctr => "aes128Ctr"
    Aes256Ctr => "aes256Ctr"
    Aes128Cbc => "aes128Cbc"
    Aes256Cbc => "aes256Cbc"
  }
}

///|
/// Web Crypto mode name (`"AES-CTR"` or `"AES-CBC"`).
pub fn CipherAlgorithm::mode(self : CipherAlgorithm) -> String {
  match self {
    Aes128Ctr | Aes256Ctr => "AES-CTR"
    Aes128Cbc | Aes256Cbc => "AES-CBC"
  }
}

///|
/// Key length in bytes (16 or 32).
pub fn CipherAlgorithm::key_length(self : CipherAlgorithm) -> Int32 {
  match self {
    Aes128Ctr | Aes128Cbc => 16
    Aes256Ctr | Aes256Cbc => 32
  }
}

///|
/// AES-128-CTR, with a 16-byte key (Effect `Cipher.aes128Ctr`). The 16-byte
/// `iv` is the initial counter block (the whole 128-bit block is the counter).
pub fn CipherAlgorithm::aes128_ctr() -> CipherAlgorithm {
  Aes128Ctr
}

///|
/// AES-256-CTR, with a 32-byte key (Effect `Cipher.aes256Ctr`). The 16-byte
/// `iv` is the initial counter block (the whole 128-bit block is the counter).
pub fn CipherAlgorithm::aes256_ctr() -> CipherAlgorithm {
  Aes256Ctr
}

///|
/// AES-128-CBC, with a 16-byte key and PKCS#7 padding (Effect
/// `Cipher.aes128Cbc`).
pub fn CipherAlgorithm::aes128_cbc() -> CipherAlgorithm {
  Aes128Cbc
}

///|
/// AES-256-CBC, with a 32-byte key and PKCS#7 padding (Effect
/// `Cipher.aes256Cbc`).
pub fn CipherAlgorithm::aes256_cbc() -> CipherAlgorithm {
  Aes256Cbc
}

///|
pub impl Show for CipherAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend CipherAlgorithm with Show::{output, to_string}

///|
/// A cipher key (Effect `Cipher.Key`). Its bytes never appear in `Show` / `Debug`
/// output.
pub struct CipherKey {
  priv algorithm : CipherAlgorithm
  priv bytes : Bytes
}

///|
/// The algorithm this key belongs to.
pub fn CipherKey::algorithm(self : CipherKey) -> CipherAlgorithm {
  self.algorithm
}

///|
/// Export the raw key bytes (Effect `Cipher.toBytes`).
pub fn CipherKey::to_bytes(self : CipherKey) -> Bytes {
  self.bytes
}

///|
pub impl Show for CipherKey with fn output(self, logger) {
  redacted_key_output(logger, "CipherKey", self.algorithm.name())
}

///|
pub extend CipherKey with Show::{output, to_string}

///|
pub impl @debug.Debug for CipherKey with fn to_repr(self) {
  @debug.Repr::literal("CipherKey(\{self.algorithm.name()}, <redacted>)")
}

///|
/// Cipher service (Effect `Cipher`): AES-CTR and AES-CBC for interoperability with
/// existing formats. These modes do not authenticate: prefer `Aead`, or add a
/// `Mac` over the IV and ciphertext (encrypt-then-MAC) and verify it before
/// decrypting, since CBC padding errors are otherwise a decryption oracle.
pub struct Cipher {
  priv random : SecureRandom
}

///|
/// The pure-MoonBit `Cipher` implementation (Effect `Cipher.layerWebCrypto`); keys
/// are generated from `random`.
pub fn Cipher::make(random : SecureRandom) -> Cipher {
  { random, }
}

///|
/// Import raw key bytes (Effect `Cipher.key`). Fails with `InvalidKey` unless the
/// length is the algorithm's key length.
pub fn Cipher::key(
  algorithm : CipherAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[CipherKey, CryptoError] {
  if bytes.length() != algorithm.key_length() {
    return invalid_key(
      "Cipher",
      "key",
      "Expected a \{algorithm.key_length()}-byte key for \{algorithm.name()}, not \{bytes.length()} bytes",
    )
  }
  Success({ algorithm, bytes: bytes.to_owned(), })
}

///|
/// Generate a random key (Effect `Cipher.generateKey`).
pub fn Cipher::generate_key(
  self : Cipher,
  algorithm : CipherAlgorithm,
) -> CipherKey {
  { algorithm, bytes: self.random.next_bytes(algorithm.key_length()), }
}

///|
/// Encrypt `plaintext` (Effect `Cipher.encrypt`). `iv` is the 16-byte initial
/// counter block for CTR (the whole block is a big-endian counter, Web Crypto
/// `length: 128`) or the IV for CBC (PKCS#7 padding is added). Fails with
/// `InvalidArgument` unless `iv` has 16 bytes.
pub fn Cipher::encrypt(
  _self : Cipher,
  key : CipherKey,
  plaintext : BytesView,
  iv~ : BytesView,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  if iv.length() != 16 {
    return invalid_argument(
      "Cipher", "encrypt", "IVs must contain exactly 16 bytes",
    )
  }
  match key.algorithm {
    Aes128Ctr | Aes256Ctr =>
      Success(
        fixed_to_bytes(
          aes_ctr_xor(key.bytes, iv.to_fixedarray(), plaintext, false),
        ),
      )
    Aes128Cbc | Aes256Cbc => Success(aes_cbc_seal(key.bytes, iv, plaintext))
  }
}

///|
/// Decrypt `ciphertext` (Effect `Cipher.decrypt`). For CBC, fails with
/// `DecryptionFailed` when the length is not a non-zero multiple of 16 or the
/// PKCS#7 padding is invalid; both cases report the same error. Fails with
/// `InvalidArgument` unless `iv` has 16 bytes.
pub fn Cipher::decrypt(
  _self : Cipher,
  key : CipherKey,
  ciphertext : BytesView,
  iv~ : BytesView,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  if iv.length() != 16 {
    return invalid_argument(
      "Cipher", "decrypt", "IVs must contain exactly 16 bytes",
    )
  }
  match key.algorithm {
    Aes128Ctr | Aes256Ctr =>
      Success(
        fixed_to_bytes(
          aes_ctr_xor(key.bytes, iv.to_fixedarray(), ciphertext, false),
        ),
      )
    Aes128Cbc | Aes256Cbc => {
      if ciphertext.length() == 0 || ciphertext.length() % 16 != 0 {
        return decryption_failed("Cipher", "decrypt")
      }
      match aes_cbc_open(key.bytes, iv, ciphertext) {
        Some(plaintext) => Success(plaintext)
        None => decryption_failed("Cipher", "decrypt")
      }
    }
  }
}
