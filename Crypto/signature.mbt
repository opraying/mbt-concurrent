/// - **Overlay**: builder-values — Effect-v4 `Signature` service: Ed25519, ECDSA (P-256 / P-384 / P-521), RSA-PSS and RSASSA-PKCS1-v1_5 key pairs, signing and verification.

///|
/// A signature algorithm (Effect `Signature.Algorithm`). ECDSA signs with the
/// curve's hash (P-256 / SHA-256, P-384 / SHA-384, P-521 / SHA-512, as JOSE ES256 /
/// ES384 / ES512) and produces raw `r || s` signatures. For RSA,
/// `modulus_length` (bits) is only read by key generation: a decoded or generated
/// key reports its real size. `salt_length` is in bytes.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum SignatureAlgorithm {
  Ed25519
  Ecdsa(EcCurve)
  RsaPss(hash~ : DigestAlgorithm, modulus_length~ : Int32, salt_length~ : Int32)
  RsaPkcs1v15(hash~ : DigestAlgorithm, modulus_length~ : Int32)
}

///|
/// Ed25519 (RFC 8032), with 64-byte signatures (Effect `Signature.ed25519`).
pub fn SignatureAlgorithm::ed25519() -> SignatureAlgorithm {
  Ed25519
}

///|
/// ECDSA on P-256 with SHA-256 (JOSE ES256), 64-byte signatures (Effect
/// `Signature.ecdsaP256`).
pub fn SignatureAlgorithm::ecdsa_p256() -> SignatureAlgorithm {
  Ecdsa(P256)
}

///|
/// ECDSA on P-384 with SHA-384 (JOSE ES384), 96-byte signatures (Effect
/// `Signature.ecdsaP384`).
pub fn SignatureAlgorithm::ecdsa_p384() -> SignatureAlgorithm {
  Ecdsa(P384)
}

///|
/// ECDSA on P-521 with SHA-512 (JOSE ES512), 132-byte signatures (Effect
/// `Signature.ecdsaP521`).
pub fn SignatureAlgorithm::ecdsa_p521() -> SignatureAlgorithm {
  Ecdsa(P521)
}

///|
/// RSA-PSS (RFC 8017) with MGF1 over the same hash (Effect `Signature.rsaPss`).
/// The salt length defaults to the hash output length.
pub fn SignatureAlgorithm::rsa_pss(
  hash : DigestAlgorithm,
  modulus_length~ : Int32,
  salt_length? : Int32,
) -> SignatureAlgorithm {
  RsaPss(
    hash~,
    modulus_length~,
    salt_length=salt_length.unwrap_or(hash.output_length()),
  )
}

///|
/// RSASSA-PKCS1-v1_5 (RFC 8017) (Effect `Signature.rsaPkcs1v15`).
pub fn SignatureAlgorithm::rsa_pkcs1v15(
  hash : DigestAlgorithm,
  modulus_length~ : Int32,
) -> SignatureAlgorithm {
  RsaPkcs1v15(hash~, modulus_length~)
}

///|
/// RSA-PSS with SHA-256 (JOSE PS256), generating 3072-bit keys.
pub fn SignatureAlgorithm::rsa_pss_sha256() -> SignatureAlgorithm {
  SignatureAlgorithm::rsa_pss(Sha256, modulus_length=3072)
}

///|
/// RSA-PSS with SHA-384 (JOSE PS384), generating 3072-bit keys.
pub fn SignatureAlgorithm::rsa_pss_sha384() -> SignatureAlgorithm {
  SignatureAlgorithm::rsa_pss(Sha384, modulus_length=3072)
}

///|
/// RSA-PSS with SHA-512 (JOSE PS512), generating 3072-bit keys.
pub fn SignatureAlgorithm::rsa_pss_sha512() -> SignatureAlgorithm {
  SignatureAlgorithm::rsa_pss(Sha512, modulus_length=3072)
}

///|
/// RSASSA-PKCS1-v1_5 with SHA-256 (JOSE RS256), generating 3072-bit keys.
pub fn SignatureAlgorithm::rsa_pkcs1v15_sha256() -> SignatureAlgorithm {
  RsaPkcs1v15(hash=Sha256, modulus_length=3072)
}

///|
/// RSASSA-PKCS1-v1_5 with SHA-384 (JOSE RS384), generating 3072-bit keys.
pub fn SignatureAlgorithm::rsa_pkcs1v15_sha384() -> SignatureAlgorithm {
  RsaPkcs1v15(hash=Sha384, modulus_length=3072)
}

///|
/// RSASSA-PKCS1-v1_5 with SHA-512 (JOSE RS512), generating 3072-bit keys.
pub fn SignatureAlgorithm::rsa_pkcs1v15_sha512() -> SignatureAlgorithm {
  RsaPkcs1v15(hash=Sha512, modulus_length=3072)
}

///|
/// Effect name of the algorithm (`"ed25519"`, `"ecdsaP256"`, `"rsaPssSha256"`,
/// `"rsaPkcs1v15Sha256"`, ...).
pub fn SignatureAlgorithm::name(self : SignatureAlgorithm) -> String {
  match self {
    Ed25519 => "ed25519"
    Ecdsa(P256) => "ecdsaP256"
    Ecdsa(P384) => "ecdsaP384"
    Ecdsa(P521) => "ecdsaP521"
    RsaPss(hash~, ..) => "rsaPss" + hash.name_suffix()
    RsaPkcs1v15(hash~, ..) => "rsaPkcs1v15" + hash.name_suffix()
  }
}

///|
/// The hash the algorithm signs with (None for Ed25519, which hashes internally
/// with SHA-512).
pub fn SignatureAlgorithm::hash(self : SignatureAlgorithm) -> DigestAlgorithm? {
  match self {
    Ed25519 => None
    Ecdsa(c) => Some(c.params().hash)
    RsaPss(hash~, ..) | RsaPkcs1v15(hash~, ..) => Some(hash)
  }
}

///|
fn SignatureAlgorithm::kind(self : SignatureAlgorithm) -> KeyKind {
  match self {
    Ed25519 => Ed25519
    Ecdsa(c) => Ec(c)
    RsaPss(..) | RsaPkcs1v15(..) => Rsa
  }
}

///|
/// The algorithm with an RSA modulus length replaced by a key's real size.
fn SignatureAlgorithm::with_bits(
  self : SignatureAlgorithm,
  bits : Int32,
) -> SignatureAlgorithm {
  match self {
    RsaPss(hash~, salt_length~, ..) =>
      RsaPss(hash~, modulus_length=bits, salt_length~)
    RsaPkcs1v15(hash~, ..) => RsaPkcs1v15(hash~, modulus_length=bits)
    other => other
  }
}

///|
pub impl Show for SignatureAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend SignatureAlgorithm with Show::{output, to_string}

///|
/// A signing key (Effect `Signature.PrivateKey`). Only its algorithm appears in
/// `Show` / `Debug` output.
pub struct SignaturePrivateKey {
  priv algorithm : SignatureAlgorithm
  priv material : PrivMaterial
}

///|
/// A verification key (Effect `Signature.PublicKey`).
pub struct SignaturePublicKey {
  priv algorithm : SignatureAlgorithm
  priv material : PubMaterial
}

///|
/// A private key and its public key (Effect `Signature.KeyPair`).
pub struct SignatureKeyPair {
  private_key : SignaturePrivateKey
  public_key : SignaturePublicKey
}

///|
/// The algorithm this key belongs to (RSA keys report their real modulus length).
pub fn SignaturePrivateKey::algorithm(
  self : SignaturePrivateKey,
) -> SignatureAlgorithm {
  self.algorithm
}

///|
/// The algorithm this key belongs to (RSA keys report their real modulus length).
pub fn SignaturePublicKey::algorithm(
  self : SignaturePublicKey,
) -> SignatureAlgorithm {
  self.algorithm
}

///|
/// Export the stored bytes (Effect `Signature.toBytes`): the 32-byte seed for
/// Ed25519, and PKCS#8 DER for ECDSA and RSA.
pub fn SignaturePrivateKey::to_bytes(self : SignaturePrivateKey) -> Bytes {
  match self.material {
    Ed25519(seed, _) => seed
    other => pkcs8_encode(other)
  }
}

///|
/// Export the stored bytes (Effect `Signature.toBytes`): the 32-byte key for
/// Ed25519, the uncompressed SEC1 point for ECDSA, and SPKI DER for RSA.
pub fn SignaturePublicKey::to_bytes(self : SignaturePublicKey) -> Bytes {
  match self.material {
    Ed25519(p) => p
    Ec(_, p) => p
    other => spki_encode(other)
  }
}

///|
pub impl Show for SignaturePrivateKey with fn output(self, logger) {
  redacted_key_output(logger, "SignaturePrivateKey", self.algorithm.name())
}

///|
pub extend SignaturePrivateKey with Show::{output, to_string}

///|
pub impl @debug.Debug for SignaturePrivateKey with fn to_repr(self) {
  @debug.Repr::literal(
    "SignaturePrivateKey(\{self.algorithm.name()}, <redacted>)",
  )
}

///|
pub impl Show for SignaturePublicKey with fn output(self, logger) {
  redacted_key_output(logger, "SignaturePublicKey", self.algorithm.name())
}

///|
pub extend SignaturePublicKey with Show::{output, to_string}

///|
pub impl @debug.Debug for SignaturePublicKey with fn to_repr(self) {
  @debug.Repr::literal(
    "SignaturePublicKey(\{self.algorithm.name()}, <redacted>)",
  )
}

///|
/// Signature service (Effect `Signature`): key-pair generation, signing,
/// verification and public-key derivation, in pure MoonBit on every target.
///
/// Ed25519 signatures are deterministic. ECDSA nonces follow RFC 6979 with 32
/// fresh random bytes mixed in as additional input (hedged signatures: a broken
/// random source cannot leak the key, and a fault cannot repeat a nonce); pass
/// `deterministic_ecdsa=true` to `make` for plain RFC 6979. RSA-PSS salts come
/// from the `SecureRandom`.
pub struct Signature {
  priv random : SecureRandom
  priv deterministic_ecdsa : Bool
}

///|
/// The pure-MoonBit `Signature` implementation (Effect `Signature.layerWebCrypto`).
/// Keys, ECDSA hedging bytes and PSS salts come from `random`, so a
/// `SecureRandom::deterministic` source reproduces every key and signature.
pub fn Signature::make(
  random : SecureRandom,
  deterministic_ecdsa~ : Bool = false,
) -> Signature {
  { random, deterministic_ecdsa, }
}

///|
/// Build an Ed25519 private key from its 32-byte seed (Effect
/// `Signature.privateKey`). Fails with `InvalidKey` for another length (pass the
/// first 32 bytes of a 64-byte libsodium key) and for algorithms without a raw
/// private form (ECDSA and RSA: use `KeyFormat`).
pub fn Signature::private_key(
  algorithm : SignatureAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[SignaturePrivateKey, CryptoError] {
  match algorithm {
    Ed25519 => {
      if bytes.length() != 32 {
        return invalid_key(
          "Signature",
          "privateKey",
          "Expected a 32-byte Ed25519 private key, not \{bytes.length()} bytes",
        )
      }
      Success({ algorithm, material: ed25519_private_material(bytes), })
    }
    _ =>
      invalid_key(
        "Signature",
        "privateKey",
        "\{algorithm.name()} private keys have no raw form; decode them with KeyFormat",
      )
  }
}

///|
/// Build a public key from its raw form (Effect `Signature.publicKey`): 32 bytes for
/// Ed25519 or an uncompressed SEC1 point for ECDSA. Fails with `InvalidKey` for a
/// wrong length, a compressed point, a point off the curve, and RSA (use
/// `KeyFormat`).
pub fn Signature::public_key(
  algorithm : SignatureAlgorithm,
  bytes : BytesView,
) -> @Concurrent.Outcome[SignaturePublicKey, CryptoError] {
  match algorithm {
    Ed25519 => {
      if bytes.length() != 32 {
        return invalid_key(
          "Signature",
          "publicKey",
          "Expected a 32-byte Ed25519 public key, not \{bytes.length()} bytes",
        )
      }
      Success({ algorithm, material: Ed25519(bytes.to_owned()), })
    }
    Ecdsa(curve) =>
      match ec_public_material(curve, bytes, allow_compressed=false) {
        Ok(material) => Success({ algorithm, material, })
        Err(e) => invalid_key("Signature", "publicKey", e)
      }
    _ =>
      invalid_key(
        "Signature", "publicKey", "RSA public keys have no raw form; decode them with KeyFormat",
      )
  }
}

///|
/// Generate a key pair (Effect `Signature.generateKeyPair`). RSA keys use
/// e = 65537 and the algorithm's `modulus_length`, which must be a multiple of 8
/// from 1024 to 16384 bits (`InvalidArgument` otherwise); generating large RSA keys
/// takes a while.
pub fn Signature::generate_key_pair(
  self : Signature,
  algorithm : SignatureAlgorithm,
) -> @Concurrent.Outcome[SignatureKeyPair, CryptoError] {
  let bits = match algorithm {
    RsaPss(modulus_length~, ..) | RsaPkcs1v15(modulus_length~, ..) => {
      if check_modulus_length(modulus_length) is Some(e) {
        return invalid_argument("Signature", "generateKeyPair", e)
      }
      modulus_length
    }
    _ => 0
  }
  let material = generate_material(algorithm.kind(), self.random, bits)
  let private_key = SignaturePrivateKey::{ algorithm, material, }
  Success({ private_key, public_key: private_key.public(), })
}

///|
fn SignaturePrivateKey::public(
  self : SignaturePrivateKey,
) -> SignaturePublicKey {
  { algorithm: self.algorithm, material: self.material.public(), }
}

///|
/// The public key of a private key (Effect `Signature.publicKeyOf`).
pub fn Signature::public_key_of(
  _self : Signature,
  private_key : SignaturePrivateKey,
) -> SignaturePublicKey {
  private_key.public()
}

///|
fn rsa_signature_problem(
  op : String,
  algorithm : SignatureAlgorithm,
  key : RsaPublic,
) -> CryptoError? {
  guard algorithm.hash() is Some(hash) else { return None }
  if digest_info_prefix(hash) is None {
    return Some(
      CryptoError(
        module_name="Signature",
        method_name=op,
        reason=Unsupported(
          description="RSA signatures do not support \{hash.name()}",
        ),
      ),
    )
  }
  match algorithm {
    RsaPss(salt_length~, ..) => {
      let problem = if salt_length < 0 {
        Some("PSS salt length must be a non-negative integer")
      } else if hash.output_length() + salt_length + 2 > (key.bits + 6) / 8 {
        Some(
          "A \{salt_length}-byte PSS salt does not fit a \{key.bits}-bit key with \{hash.name()}",
        )
      } else {
        None
      }
      problem.map(description => {
        CryptoError(
          module_name="Signature",
          method_name=op,
          reason=InvalidArgument(description~),
        )
      })
    }
    _ => None
  }
}

///|
/// Sign `data` (Effect `Signature.sign`). ECDSA signatures are raw `r || s`, each
/// half padded to the curve's coordinate size. Fails with `InvalidArgument` when
/// an RSA key is too small for the hash (and PSS salt).
pub fn Signature::sign(
  self : Signature,
  private_key : SignaturePrivateKey,
  data : BytesView,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  let algorithm = private_key.algorithm
  match private_key.material {
    Ed25519(seed, public) => Success(ed25519_sign(seed, public, data))
    Ec(curve, d, _) => {
      let c = curve.params()
      let extra = if self.deterministic_ecdsa {
        b""
      } else {
        self.random.next_bytes(32)
      }
      Success(c.ecdsa_sign(limbs_from_be(d, c.n.k), data, extra))
    }
    Rsa(key) => {
      if rsa_signature_problem("sign", algorithm, key.public) is Some(e) {
        return Failure(e)
      }
      let signed = match algorithm {
        RsaPss(hash~, salt_length~, ..) =>
          rsa_pss_sign(
            key,
            hash,
            self.random.next_bytes(salt_length),
            data,
            self.random,
          )
        RsaPkcs1v15(hash~, ..) => rsa_pkcs1_sign(key, hash, data, self.random)
        _ => None
      }
      match signed {
        Some(s) => Success(s)
        None =>
          invalid_argument(
            "Signature",
            "sign",
            "The \{key.public.bits}-bit RSA key is too small for \{algorithm.name()}",
          )
      }
    }
    X25519(_, _) => invalid_key("Signature", "sign", "X25519 keys cannot sign")
  }
}

///|
/// Check `signature` against `data` (Effect `Signature.verify`). Any problem with
/// the signature bytes (wrong length, out-of-range `r` / `s` / `S`, bad padding)
/// returns `false`; only an unusable RSA-PSS salt length or hash fails.
pub fn Signature::verify(
  _self : Signature,
  public_key : SignaturePublicKey,
  signature : BytesView,
  data : BytesView,
) -> @Concurrent.Outcome[Bool, CryptoError] {
  let algorithm = public_key.algorithm
  match public_key.material {
    Ed25519(p) => Success(ed25519_verify(p, data, signature))
    Ec(curve, point) => {
      let c = curve.params()
      match c.decode_point(point) {
        Some(q) => Success(c.ecdsa_verify(q, signature, data))
        None => invalid_key("Signature", "verify", "Invalid public point")
      }
    }
    Rsa(key) => {
      if rsa_signature_problem("verify", algorithm, key) is Some(e) {
        return Failure(e)
      }
      match algorithm {
        RsaPss(hash~, salt_length~, ..) =>
          Success(rsa_pss_verify(key, hash, salt_length, signature, data))
        RsaPkcs1v15(hash~, ..) =>
          Success(rsa_pkcs1_verify(key, hash, signature, data))
        _ => Success(false)
      }
    }
    X25519(_) => invalid_key("Signature", "verify", "X25519 keys cannot verify")
  }
}
