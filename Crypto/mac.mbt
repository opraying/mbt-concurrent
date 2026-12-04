/// - **Overlay**: builder-values — Effect-v4 `Mac` service: HMAC-SHA1/256/384/512 keys, signing and constant-time verification.

///|
/// HMAC algorithm identifier (Effect `Mac.Algorithm`: `hmacSha1`, `hmacSha256`,
/// `hmacSha384`, `hmacSha512`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum MacAlgorithm {
  HmacSha1
  HmacSha256
  HmacSha384
  HmacSha512
}

///|
/// Effect name of the algorithm (`"hmacSha256"`, ...).
pub fn MacAlgorithm::name(self : MacAlgorithm) -> String {
  "hmac" + self.hash().name_suffix()
}

///|
/// The underlying hash (Effect `algorithm.hash`).
pub fn MacAlgorithm::hash(self : MacAlgorithm) -> DigestAlgorithm {
  match self {
    HmacSha1 => Sha1
    HmacSha256 => Sha256
    HmacSha384 => Sha384
    HmacSha512 => Sha512
  }
}

///|
/// Tag length in bytes (the hash output length).
pub fn MacAlgorithm::tag_length(self : MacAlgorithm) -> Int32 {
  self.hash().output_length()
}

///|
/// HMAC with SHA-1, with a 20-byte tag (Effect `Mac.hmacSha1`). HMAC-SHA-1 is
/// still secure as a MAC, but use it only for interoperability with existing
/// protocols.
pub fn MacAlgorithm::hmac_sha1() -> MacAlgorithm {
  HmacSha1
}

///|
/// HMAC with SHA-256, with a 32-byte tag (Effect `Mac.hmacSha256`).
pub fn MacAlgorithm::hmac_sha256() -> MacAlgorithm {
  HmacSha256
}

///|
/// HMAC with SHA-384, with a 48-byte tag (Effect `Mac.hmacSha384`).
pub fn MacAlgorithm::hmac_sha384() -> MacAlgorithm {
  HmacSha384
}

///|
/// HMAC with SHA-512, with a 64-byte tag (Effect `Mac.hmacSha512`).
pub fn MacAlgorithm::hmac_sha512() -> MacAlgorithm {
  HmacSha512
}

///|
pub impl Show for MacAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend MacAlgorithm with Show::{output, to_string}

///|
/// An HMAC key (Effect `Mac.Key`). Its bytes never appear in `Show` / `Debug` output.
pub struct MacKey {
  priv algorithm : MacAlgorithm
  priv bytes : Bytes
}

///|
/// The algorithm this key belongs to.
pub fn MacKey::algorithm(self : MacKey) -> MacAlgorithm {
  self.algorithm
}

///|
/// Export the raw key bytes (Effect `Mac.toBytes`).
pub fn MacKey::to_bytes(self : MacKey) -> Bytes {
  self.bytes
}

///|
pub impl Show for MacKey with fn output(self, logger) {
  redacted_key_output(logger, "MacKey", self.algorithm.name())
}

///|
pub extend MacKey with Show::{output, to_string}

///|
pub impl @debug.Debug for MacKey with fn to_repr(self) {
  @debug.Repr::literal("MacKey(\{self.algorithm.name()}, <redacted>)")
}

///|
/// Mac service (Effect `Mac`): key generation, HMAC signing and constant-time
/// verification.
pub struct Mac {
  priv random : SecureRandom
}

///|
/// The pure-MoonBit `Mac` implementation (Effect `Mac.layerWebCrypto`); keys are
/// generated from `random`.
pub fn Mac::make(random : SecureRandom) -> Mac {
  { random, }
}

///|
/// Import raw key bytes (Effect `Mac.key`). Any non-empty length is accepted, as in
/// RFC 2104; keys shorter than the hash output weaken the MAC.
pub fn Mac::key(
  algorithm : MacAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[MacKey, CryptoError] {
  if bytes.length() == 0 {
    return invalid_key("Mac", "key", "An HMAC key cannot be empty")
  }
  Success({ algorithm, bytes: bytes.to_owned(), })
}

///|
/// Generate a random key of the hash's block size, as Web Crypto does (Effect
/// `Mac.generateKey`).
pub fn Mac::generate_key(self : Mac, algorithm : MacAlgorithm) -> MacKey {
  { algorithm, bytes: self.random.next_bytes(algorithm.hash().block_size()), }
}

///|
/// Compute the HMAC tag of `data` (Effect `Mac.sign`).
pub fn Mac::sign(_self : Mac, key : MacKey, data : BytesView) -> Bytes {
  fixed_to_bytes(hmac_fixed(key.algorithm.hash(), key.bytes, data))
}

///|
/// Check `tag` against the HMAC of `data` in constant time (Effect `Mac.verify`).
/// Tags of any other length are rejected.
pub fn Mac::verify(
  _self : Mac,
  key : MacKey,
  tag : BytesView,
  data : BytesView,
) -> Bool {
  let expected = hmac_fixed(key.algorithm.hash(), key.bytes, data)
  ct_equal(fixed_to_bytes(expected), tag)
}

///|
/// Compare two byte strings in constant time (Effect `Mac.timingSafeEqual`): the
/// running time depends only on the lengths. Different lengths compare unequal.
pub fn Mac::timing_safe_equal(a : BytesView, b : BytesView) -> Bool {
  ct_equal(a, b)
}
