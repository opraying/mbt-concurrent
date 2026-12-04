/// - **Overlay**: builder-values — Effect-v4 `Digest` service and algorithm identifiers over moonbitlang/x hashers.

///|
/// Hash algorithm identifier (Effect `Digest.Algorithm`: `md5`, `sha1`, `sha256`,
/// `sha384`, `sha512`). MD5 and SHA-1 are only for interoperability with legacy
/// formats; they are not collision resistant.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum DigestAlgorithm {
  Md5
  Sha1
  Sha256
  Sha384
  Sha512
}

///|
/// Web Crypto name of the algorithm (`"MD5"`, `"SHA-1"`, `"SHA-256"`, ...).
pub fn DigestAlgorithm::name(self : DigestAlgorithm) -> String {
  match self {
    Md5 => "MD5"
    Sha1 => "SHA-1"
    Sha256 => "SHA-256"
    Sha384 => "SHA-384"
    Sha512 => "SHA-512"
  }
}

///|
/// Output length in bytes (Effect `outputLength`).
pub fn DigestAlgorithm::output_length(self : DigestAlgorithm) -> Int32 {
  match self {
    Md5 => 16
    Sha1 => 20
    Sha256 => 32
    Sha384 => 48
    Sha512 => 64
  }
}

///|
/// Internal block size in bytes (64 for MD5/SHA-1/SHA-256, 128 for SHA-384/SHA-512).
pub fn DigestAlgorithm::block_size(self : DigestAlgorithm) -> Int32 {
  match self {
    Md5 | Sha1 | Sha256 => 64
    Sha384 | Sha512 => 128
  }
}

///|
/// Suffix used to build algorithm names (Effect `Digest.nameSuffix`): `"Md5"`,
/// `"Sha1"`, `"Sha256"`, `"Sha384"`, `"Sha512"`.
pub fn DigestAlgorithm::name_suffix(self : DigestAlgorithm) -> String {
  match self {
    Md5 => "Md5"
    Sha1 => "Sha1"
    Sha256 => "Sha256"
    Sha384 => "Sha384"
    Sha512 => "Sha512"
  }
}

///|
/// MD5 (RFC 1321), with a 16-byte output (Effect `Digest.md5`). MD5 is broken
/// for collision resistance; use it only for interoperability with existing
/// protocols and checksums.
pub fn DigestAlgorithm::md5() -> DigestAlgorithm {
  Md5
}

///|
/// SHA-1, with a 20-byte output (Effect `Digest.sha1`). SHA-1 is broken for
/// collision resistance; use it only for interoperability with existing
/// protocols.
pub fn DigestAlgorithm::sha1() -> DigestAlgorithm {
  Sha1
}

///|
/// SHA-256, with a 32-byte output (Effect `Digest.sha256`).
pub fn DigestAlgorithm::sha256() -> DigestAlgorithm {
  Sha256
}

///|
/// SHA-384, with a 48-byte output (Effect `Digest.sha384`).
pub fn DigestAlgorithm::sha384() -> DigestAlgorithm {
  Sha384
}

///|
/// SHA-512, with a 64-byte output (Effect `Digest.sha512`).
pub fn DigestAlgorithm::sha512() -> DigestAlgorithm {
  Sha512
}

///|
pub impl Show for DigestAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend DigestAlgorithm with Show::{output, to_string}

///|
fn digest_fixed(
  algorithm : DigestAlgorithm,
  data : BytesView,
) -> FixedArray[Byte] {
  match algorithm {
    Md5 => @crypto.md5(data)
    Sha1 => @crypto.sha1(data)
    Sha256 => @crypto.sha256(data)
    Sha384 => @crypto.sha384(data)
    Sha512 => @crypto.sha512(data)
  }
}

///|
/// SHA-1 / SHA-384 as a `CryptoHasher` for `@crypto.hmac` (moonbitlang/x exposes
/// them only as one-shot functions): it buffers the input and hashes on finalize.
priv struct BufferedHasher {
  algorithm : DigestAlgorithm
  buf : Array[Byte]
}

///|
impl @crypto.CryptoHasher for BufferedHasher with fn size(self) {
  self.algorithm.output_length()
}

///|
impl @crypto.CryptoHasher for BufferedHasher with fn block_size(self) {
  self.algorithm.block_size()
}

///|
impl @crypto.CryptoHasher for BufferedHasher with fn reset(self) {
  self.buf.fill(b'\x00')
  self.buf.clear()
}

///|
impl @crypto.CryptoHasher for BufferedHasher with fn update(self, data) {
  for b in data {
    self.buf.push(b)
  }
}

///|
impl @crypto.CryptoHasher for BufferedHasher with fn finalize_into(
  self,
  out,
  offset~,
) {
  let h = digest_fixed(self.algorithm, Bytes::from_array(self.buf))
  h.blit_to(out, len=h.length(), src_offset=0, dst_offset=offset)
}

///|
/// HMAC (RFC 2104) with `algorithm` over moonbitlang/x's generic `hmac`.
fn hmac_fixed(
  algorithm : DigestAlgorithm,
  key : BytesView,
  message : BytesView,
) -> FixedArray[Byte] {
  match algorithm {
    Md5 => abort("HMAC-MD5 is not offered")
    Sha1 => @crypto.hmac({ algorithm: Sha1, buf: [], }, key, message)
    Sha256 => @crypto.hmac(@crypto.SHA256::new(), key, message)
    Sha384 => @crypto.hmac({ algorithm: Sha384, buf: [], }, key, message)
    Sha512 => @crypto.hmac(@crypto.SHA512::new(), key, message)
  }
}

///|
/// Digest service (Effect `Digest`): one-shot hashing with any `DigestAlgorithm`.
pub struct Digest {
  priv digest_fn : (DigestAlgorithm, BytesView) -> Bytes
}

///|
/// The pure-MoonBit `Digest` implementation (Effect `Digest.layerWebCrypto`), backed
/// by the moonbitlang/x hashers on every target.
pub fn Digest::make() -> Digest {
  {
    digest_fn: (algorithm, data) => {
      fixed_to_bytes(digest_fixed(algorithm, data))
    },
  }
}

///|
/// Hash `data` with `algorithm` (Effect `Digest.digest`).
pub fn Digest::digest(
  self : Digest,
  algorithm : DigestAlgorithm,
  data : BytesView,
) -> Bytes {
  (self.digest_fn)(algorithm, data)
}

///|
/// Hash `data` with `algorithm` and return the lowercase hex encoding (Effect
/// `Digest.digestHex`).
pub fn Digest::digest_hex(
  self : Digest,
  algorithm : DigestAlgorithm,
  data : BytesView,
) -> String {
  @hex.encode(self.digest(algorithm, data))
}
