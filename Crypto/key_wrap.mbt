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
/// AES-128 Key Wrap (RFC 3394), with a 16-byte key (Effect `KeyWrap.aes128Kw`).
pub fn KeyWrapAlgorithm::aes128_kw() -> KeyWrapAlgorithm {
  Aes128Kw
}

///|
/// AES-256 Key Wrap (RFC 3394), with a 32-byte key (Effect `KeyWrap.aes256Kw`).
pub fn KeyWrapAlgorithm::aes256_kw() -> KeyWrapAlgorithm {
  Aes256Kw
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
/// A key that wraps (Effect `KeyWrap.WrapKey`): an AES-KW `KeyWrapKey` or an
/// RSA-OAEP `KeyWrapPublicKey`. Implemented only by those two types.
pub trait WrapKey {
  fn wrap_secret(Self, KeyWrap, SecretKey) -> @Concurrent.Outcome[
    Bytes,
    CryptoError,
  ]
}

///|
/// A key that unwraps (Effect `KeyWrap.UnwrapKey`): an AES-KW `KeyWrapKey` or an
/// RSA-OAEP `KeyWrapPrivateKey`. Implemented only by those two types. The
/// `KeyWrap` service is passed in so RSA-OAEP can seed its blinding factor from
/// the service's `SecureRandom`.
pub trait UnwrapKey {
  fn unwrap_secret(Self, KeyWrap, SecretAlgorithm, BytesView) -> @Concurrent.Outcome[
    SecretKey,
    CryptoError,
  ]
}

///|
/// Wrap `key` under `wrap_key` (Effect `KeyWrap.wrap`): AES-KW (the result is 8
/// bytes longer than the key) or RSA-OAEP (the result is as long as the modulus).
/// Fails with `InvalidArgument` when AES-KW cannot take the key (a multiple of 8
/// bytes, at least 16) or the key does not fit the RSA-OAEP modulus.
pub fn[K : WrapKey] KeyWrap::wrap(
  self : KeyWrap,
  wrap_key : K,
  key : SecretKey,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  wrap_key.wrap_secret(self, key)
}

///|
/// Unwrap `wrapped` into a key of `algorithm` (Effect `KeyWrap.unwrap`). Fails with
/// `DecryptionFailed` when the integrity check fails (wrong key or tampering),
/// `InvalidArgument` for a malformed AES-KW length, and `InvalidKey` when the
/// unwrapped bytes do not fit `algorithm`.
pub fn[K : UnwrapKey] KeyWrap::unwrap(
  self : KeyWrap,
  unwrap_key : K,
  algorithm : SecretAlgorithm,
  wrapped : BytesView,
) -> @Concurrent.Outcome[SecretKey, CryptoError] {
  unwrap_key.unwrap_secret(self, algorithm, wrapped)
}

///|
fn import_unwrapped(
  algorithm : SecretAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[SecretKey, CryptoError] {
  match algorithm.import_key(bytes) {
    Failure(e) => crypto_fail("KeyWrap", "unwrap", e.reason())
    other => other
  }
}

///|
pub impl WrapKey for KeyWrapKey with fn wrap_secret(self, _keywrap, key) {
  let bytes = key.to_bytes()
  if bytes.length() % 8 != 0 || bytes.length() < 16 {
    return invalid_argument(
      "KeyWrap",
      "wrap",
      "AES-KW needs a multiple of 8 bytes and at least 16 bytes, not \{bytes.length()}",
    )
  }
  Success(aes_kw_wrap(self.bytes, bytes))
}

///|
pub impl UnwrapKey for KeyWrapKey with fn unwrap_secret(
  self,
  _keywrap,
  algorithm,
  wrapped,
) {
  if wrapped.length() % 8 != 0 || wrapped.length() < 24 {
    return invalid_argument(
      "KeyWrap",
      "unwrap",
      "AES-KW needs a multiple of 8 bytes and at least 24 bytes, not \{wrapped.length()}",
    )
  }
  match aes_kw_unwrap(self.bytes, wrapped) {
    None => decryption_failed("KeyWrap", "unwrap")
    Some(bytes) => import_unwrapped(algorithm, bytes)
  }
}

///|
/// RSA-OAEP (RFC 8017) with MGF1 over the same hash and no label (Effect
/// `KeyWrap.RsaOaep`). `modulus_length` (bits) is only read by key generation; a
/// decoded or generated key reports its real size.
#derive(Eq, Hash, @debug.Debug)
pub(all) struct RsaOaep {
  hash : DigestAlgorithm
  modulus_length : Int32
}

///|
/// RSA-OAEP for a hash and modulus length in bits (Effect `KeyWrap.rsaOaep`).
pub fn RsaOaep::new(hash : DigestAlgorithm, modulus_length~ : Int32) -> RsaOaep {
  { hash, modulus_length, }
}

///|
/// RSA-OAEP with SHA-256 (JOSE RSA-OAEP-256), generating 3072-bit keys (Effect
/// `KeyWrap.rsaOaepSha256`, the default).
pub fn RsaOaep::sha256() -> RsaOaep {
  { hash: Sha256, modulus_length: 3072, }
}

///|
/// RSA-OAEP with SHA-1 (JOSE RSA-OAEP), generating 3072-bit keys (Effect
/// `KeyWrap.rsaOaepSha1`); only for interoperability, prefer `sha256`.
pub fn RsaOaep::sha1() -> RsaOaep {
  { hash: Sha1, modulus_length: 3072, }
}

///|
/// Effect name of the algorithm (`"rsaOaepSha256"`, ...).
pub fn RsaOaep::name(self : RsaOaep) -> String {
  "rsaOaep" + self.hash.name_suffix()
}

///|
pub impl Show for RsaOaep with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend RsaOaep with Show::{output, to_string}

///|
/// An RSA-OAEP private key, which unwraps (Effect `KeyWrap.PrivateKey`). Only its
/// algorithm appears in `Show` / `Debug` output.
pub struct KeyWrapPrivateKey {
  priv algorithm : RsaOaep
  priv key : RsaPrivate
}

///|
/// An RSA-OAEP public key, which wraps (Effect `KeyWrap.PublicKey`).
pub struct KeyWrapPublicKey {
  priv algorithm : RsaOaep
  priv key : RsaPublic
}

///|
/// An RSA-OAEP private key and its public key (Effect `KeyWrap.KeyPair`).
pub struct KeyWrapKeyPair {
  private_key : KeyWrapPrivateKey
  public_key : KeyWrapPublicKey
}

///|
/// The algorithm this key belongs to (with the key's real modulus length).
pub fn KeyWrapPrivateKey::algorithm(self : KeyWrapPrivateKey) -> RsaOaep {
  self.algorithm
}

///|
/// The algorithm this key belongs to (with the key's real modulus length).
pub fn KeyWrapPublicKey::algorithm(self : KeyWrapPublicKey) -> RsaOaep {
  self.algorithm
}

///|
/// Export the key as PKCS#8 DER (Effect `KeyWrap.toBytes`).
pub fn KeyWrapPrivateKey::to_bytes(self : KeyWrapPrivateKey) -> Bytes {
  pkcs8_encode(Rsa(self.key))
}

///|
/// Export the key as SPKI DER (Effect `KeyWrap.toBytes`).
pub fn KeyWrapPublicKey::to_bytes(self : KeyWrapPublicKey) -> Bytes {
  spki_encode(Rsa(self.key))
}

///|
pub impl Show for KeyWrapPrivateKey with fn output(self, logger) {
  redacted_key_output(logger, "KeyWrapPrivateKey", self.algorithm.name())
}

///|
pub extend KeyWrapPrivateKey with Show::{output, to_string}

///|
pub impl @debug.Debug for KeyWrapPrivateKey with fn to_repr(self) {
  @debug.Repr::literal(
    "KeyWrapPrivateKey(\{self.algorithm.name()}, <redacted>)",
  )
}

///|
pub impl Show for KeyWrapPublicKey with fn output(self, logger) {
  redacted_key_output(logger, "KeyWrapPublicKey", self.algorithm.name())
}

///|
pub extend KeyWrapPublicKey with Show::{output, to_string}

///|
pub impl @debug.Debug for KeyWrapPublicKey with fn to_repr(self) {
  @debug.Repr::literal("KeyWrapPublicKey(\{self.algorithm.name()}, <redacted>)")
}

///|
fn KeyWrapPrivateKey::public(self : KeyWrapPrivateKey) -> KeyWrapPublicKey {
  { algorithm: self.algorithm, key: self.key.public, }
}

///|
/// The public key of an RSA-OAEP private key (like `KeyAgreement::public_key_of`
/// and `Signature::public_key_of`; Effect's KeyWrap has no counterpart).
pub fn KeyWrap::public_key_of(
  _self : KeyWrap,
  private_key : KeyWrapPrivateKey,
) -> KeyWrapPublicKey {
  private_key.public()
}

///|
/// Generate an RSA-OAEP key pair with e = 65537 (Effect
/// `KeyWrap.generateKeyPair`). `modulus_length` must be a multiple of 8 from 1024
/// to 16384 bits (`InvalidArgument` otherwise).
pub fn KeyWrap::generate_key_pair(
  self : KeyWrap,
  algorithm : RsaOaep,
) -> @Concurrent.Outcome[KeyWrapKeyPair, CryptoError] {
  if check_modulus_length(algorithm.modulus_length) is Some(e) {
    return invalid_argument("KeyWrap", "generateKeyPair", e)
  }
  let key = rsa_generate(algorithm.modulus_length, self.random)
  let private_key = KeyWrapPrivateKey::{ algorithm, key, }
  Success({ private_key, public_key: private_key.public(), })
}

///|
fn oaep_hash_problem(op : String, hash : DigestAlgorithm) -> CryptoError? {
  if hash is Md5 {
    Some(
      CryptoError(
        module_name="KeyWrap",
        method_name=op,
        reason=Unsupported(description="RSA-OAEP does not support MD5"),
      ),
    )
  } else {
    None
  }
}

///|
pub impl WrapKey for KeyWrapPublicKey with fn wrap_secret(self, keywrap, key) {
  let hash = self.algorithm.hash
  if oaep_hash_problem("wrap", hash) is Some(e) {
    return Failure(e)
  }
  let bytes = key.to_bytes()
  let max = rsa_oaep_max(self.key, hash)
  if bytes.length() > max {
    return invalid_argument(
      "KeyWrap",
      "wrap",
      "A \{self.key.bits}-bit RSA-OAEP key with \{hash.name()} wraps at most \{max} bytes, not \{bytes.length()}",
    )
  }
  let seed = keywrap.random.next_bytes(hash.output_length())
  match rsa_oaep_encrypt(self.key, hash, bytes, seed) {
    Some(c) => Success(c)
    None => invalid_argument("KeyWrap", "wrap", "RSA-OAEP encryption failed")
  }
}

///|
pub impl UnwrapKey for KeyWrapPrivateKey with fn unwrap_secret(
  self,
  keywrap,
  algorithm,
  wrapped,
) {
  if oaep_hash_problem("unwrap", self.algorithm.hash) is Some(e) {
    return Failure(e)
  }
  // keywrap.random seeds the RSA blinding factor
  match
    rsa_oaep_decrypt(self.key, self.algorithm.hash, wrapped, keywrap.random) {
    None => decryption_failed("KeyWrap", "unwrap")
    Some(bytes) => import_unwrapped(algorithm, bytes)
  }
}
