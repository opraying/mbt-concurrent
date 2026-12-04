/// - **Overlay**: builder-values — Effect-v4 `Kdf` service: HKDF (RFC 5869) and PBKDF2 (RFC 8018) over moonbitlang/x HMAC; Argon2id parameters.

///|
/// Key derivation algorithm (Effect `Kdf.Algorithm`): `Hkdf(hash)`,
/// `Pbkdf2(hash~, iterations~)` or `Argon2id(memory~, passes~, parallelism~)`
/// (`memory` in KiB).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum KdfAlgorithm {
  Hkdf(DigestAlgorithm)
  Pbkdf2(hash~ : DigestAlgorithm, iterations~ : Int32)
  Argon2id(memory~ : Int32, passes~ : Int32, parallelism~ : Int32)
}

///|
/// Effect name of the algorithm (`"hkdfSha256"`, `"pbkdf2Sha256"`, `"argon2id"`).
pub fn KdfAlgorithm::name(self : KdfAlgorithm) -> String {
  match self {
    Hkdf(hash) => "hkdf" + hash.name_suffix()
    Pbkdf2(hash~, ..) => "pbkdf2" + hash.name_suffix()
    Argon2id(..) => "argon2id"
  }
}

///|
/// Builds the HKDF algorithm for a hash (Effect `Kdf.hkdf`).
pub fn KdfAlgorithm::hkdf(hash : DigestAlgorithm) -> KdfAlgorithm {
  Hkdf(hash)
}

///|
/// Builds a PBKDF2 algorithm for a hash and an iteration count (Effect
/// `Kdf.pbkdf2`). Deriving with an iteration count outside 1 to 2^31 - 1
/// fails with `InvalidArgument`.
pub fn KdfAlgorithm::pbkdf2(
  hash~ : DigestAlgorithm,
  iterations~ : Int32,
) -> KdfAlgorithm {
  Pbkdf2(hash~, iterations~)
}

///|
/// HKDF with SHA-1 (Effect `Kdf.hkdfSha1`).
pub fn KdfAlgorithm::hkdf_sha1() -> KdfAlgorithm {
  Hkdf(Sha1)
}

///|
/// HKDF with SHA-256 (Effect `Kdf.hkdfSha256`).
pub fn KdfAlgorithm::hkdf_sha256() -> KdfAlgorithm {
  Hkdf(Sha256)
}

///|
/// HKDF with SHA-384 (Effect `Kdf.hkdfSha384`).
pub fn KdfAlgorithm::hkdf_sha384() -> KdfAlgorithm {
  Hkdf(Sha384)
}

///|
/// HKDF with SHA-512 (Effect `Kdf.hkdfSha512`).
pub fn KdfAlgorithm::hkdf_sha512() -> KdfAlgorithm {
  Hkdf(Sha512)
}

///|
/// PBKDF2-HMAC-SHA256 with 600,000 iterations, OWASP's 2023 recommendation
/// (Effect `Kdf.pbkdf2Sha256`).
pub fn KdfAlgorithm::pbkdf2_sha256() -> KdfAlgorithm {
  Pbkdf2(hash=Sha256, iterations=600_000)
}

///|
/// Argon2id parameters with RFC 9106's second recommended defaults: 64 MiB, 3
/// passes, 4 lanes (Effect `Kdf.argon2id`).
pub fn KdfAlgorithm::argon2id(
  memory~ : Int32 = 65_536,
  passes~ : Int32 = 3,
  parallelism~ : Int32 = 4,
) -> KdfAlgorithm {
  Argon2id(memory~, passes~, parallelism~)
}

///|
pub impl Show for KdfAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend KdfAlgorithm with Show::{output, to_string}

///|
/// Kdf service (Effect `Kdf`): derive key material from a secret.
pub struct Kdf {
  priv argon2id : Bool
}

///|
/// The pure-MoonBit `Kdf` implementation (Effect `Kdf.layerWebCrypto`): HKDF and
/// PBKDF2 with SHA-1/256/384/512. Like Effect's Web Crypto layer it reports
/// `Unsupported` for Argon2id.
pub fn Kdf::make() -> Kdf {
  { argon2id: false, }
}

///|
/// Derive `length` bytes from `secret` (Effect `Kdf.derive`;
/// `derive` is a MoonBit keyword). `info` only applies
/// to HKDF. Fails with `InvalidArgument` for an MD5 hash, an out-of-range length
/// (HKDF: 1..255*hash length; PBKDF2: 1..2^29-1) or iteration count (`< 1`).
pub fn Kdf::derive_key(
  self : Kdf,
  algorithm : KdfAlgorithm,
  secret : BytesView,
  salt~ : BytesView,
  length~ : Int32,
  info? : BytesView,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  let fail = (description : String) => {
    invalid_argument("Kdf", "derive", description)
  }
  match (algorithm, info) {
    (Hkdf(_), _) | (_, None) => ()
    _ => return fail("info only applies to HKDF")
  }
  match algorithm {
    Hkdf(hash) => {
      if hash == Md5 {
        return fail("Hkdf needs a SHA hash, not MD5")
      }
      let max_length = 255 * hash.output_length()
      if length < 1 || length > max_length {
        return fail(
          "length must be between 1 and \{max_length} bytes for \{algorithm.name()}",
        )
      }
      let info = match info {
        Some(i) => i
        None => b""[:]
      }
      Success(hkdf(hash, secret, salt, info, length))
    }
    Pbkdf2(hash~, iterations~) => {
      if hash == Md5 {
        return fail("Pbkdf2 needs a SHA hash, not MD5")
      }
      if iterations < 1 {
        return fail("iterations must be between 1 and 2^31 - 1")
      }
      if length < 1 || length > 0x1fff_ffff {
        return fail("length must be between 1 and 2^29 - 1 bytes")
      }
      Success(pbkdf2(hash, secret, salt, iterations, length))
    }
    Argon2id(..) =>
      if self.argon2id {
        crypto_fail("Kdf", "derive", Unsupported(description="argon2id"))
      } else {
        crypto_fail(
          "Kdf",
          "derive",
          Unsupported(description="Kdf.make does not provide argon2id"),
        )
      }
  }
}

///|
/// HKDF (RFC 5869): extract with `salt` (an empty salt equals hash-length zeros
/// under HMAC), then expand with `info`. `length <= 255 * hash length`.
fn hkdf(
  hash : DigestAlgorithm,
  ikm : BytesView,
  salt : BytesView,
  info : BytesView,
  length : Int32,
) -> Bytes {
  let prk = fixed_to_bytes(hmac_fixed(hash, salt, ikm))
  let hlen = hash.output_length()
  let out = FixedArray::make(length, b'\x00')
  let block = FixedArray::make(hlen + info.length() + 1, b'\x00')
  let mut prev_len = 0
  let mut off = 0
  let mut counter = 1
  while off < length {
    // block = T(i-1) || info || i
    block.blit_from_bytesview(prev_len, info)
    block[prev_len + info.length()] = counter.to_byte()
    let input = Bytes::makei(prev_len + info.length() + 1, i => block[i])
    let t = hmac_fixed(hash, prk, input)
    let take = @cmp.minimum(hlen, length - off)
    t.blit_to(out, len=take, dst_offset=off)
    t.blit_to(block, len=hlen)
    t.fill(b'\x00')
    prev_len = hlen
    off += take
    counter += 1
  }
  block.fill(b'\x00')
  Bytes::makei(length, i => out[i])
}

///|
/// PBKDF2 (RFC 8018 section 5.2) with HMAC-`hash` as the PRF.
fn pbkdf2(
  hash : DigestAlgorithm,
  password : BytesView,
  salt : BytesView,
  iterations : Int32,
  length : Int32,
) -> Bytes {
  // HMAC hashes keys longer than a block; doing it once keeps every iteration cheap.
  let key = if password.length() > hash.block_size() {
    fixed_to_bytes(digest_fixed(hash, password))
  } else {
    password.to_owned()
  }
  let hlen = hash.output_length()
  let out = FixedArray::make(length, b'\x00')
  let salt_block = FixedArray::make(salt.length() + 4, b'\x00')
  salt_block.blit_from_bytesview(0, salt)
  let t = FixedArray::make(hlen, b'\x00')
  let mut off = 0
  let mut index = 1
  while off < length {
    let n = salt.length()
    salt_block[n] = ((index >> 24) & 0xff).to_byte()
    salt_block[n + 1] = ((index >> 16) & 0xff).to_byte()
    salt_block[n + 2] = ((index >> 8) & 0xff).to_byte()
    salt_block[n + 3] = (index & 0xff).to_byte()
    let mut u = hmac_fixed(hash, key, fixed_to_bytes(salt_block))
    u.blit_to(t, len=hlen)
    for _ in 1..<iterations {
      u = hmac_fixed(hash, key, fixed_to_bytes(u))
      for j in 0..<hlen {
        t[j] = t[j] ^ u[j]
      }
    }
    let take = @cmp.minimum(hlen, length - off)
    t.blit_to(out, len=take, dst_offset=off)
    off += take
    index += 1
  }
  t.fill(b'\x00')
  Bytes::makei(length, i => out[i])
}
