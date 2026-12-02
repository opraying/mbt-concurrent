/// - **Overlay**: builder-values — Effect-v4 `Jwk`: JSON Web Keys (RFC 7517) with parsing, serialization, RFC 7638 / RFC 9278 thumbprints, and the algorithm-bound `JwsKey` / `JweKey` the other modules use.

///|
/// Members that make a JWK private or symmetric.
let private_member_names : Array[String] = [
  "d", "p", "q", "dp", "dq", "qi", "oth", "k",
]

///|
/// A JSON Web Key (RFC 7517): a validated JSON object whose `kty` and key members
/// have the right shape. Keys of unknown types are kept, but cannot be imported or
/// selected.
///
/// `Show` prints public keys and only the `kty` and `kid` of private or secret
/// ones; `to_json` and `stringify` always give the whole key.
#derive(Eq)
pub struct Jwk {
  priv members : Map[String, Json]
}

///|
fn check_b64_member(
  members : Map[String, Json],
  name : String,
  required : Bool,
) -> Unit raise JoseError {
  match members.get(name) {
    None => if required { invalid_key("The JWK is missing its \{name} member") }
    Some(String(s)) if s.length() > 0 && is_canonical_segment(s) => ()
    Some(_) => invalid_key("The JWK \{name} member must be canonical base64url")
  }
}

///|
/// Validates the shape of a JWK object.
fn validate_jwk(members : Map[String, Json]) -> Jwk raise JoseError {
  guard members.get("kty") is Some(String(kty)) else {
    invalid_key("Expected a JWK with a string kty member")
  }
  for name in ["kid", "alg", "use", "crv"] {
    if optional_string(members, name) is Err(_) {
      invalid_key("The JWK \{name} member must be a string")
    }
  }
  match members.get("key_ops") {
    None => ()
    Some(Array(items)) => {
      let seen : Array[String] = []
      for item in items {
        guard item is String(op) && !seen.contains(op) else {
          invalid_key("The JWK key_ops member must list distinct strings")
        }
        seen.push(op)
      }
    }
    Some(_) => invalid_key("The JWK key_ops member must be an array")
  }
  let checks : Array[(String, Bool)] = match kty {
    "oct" => [("k", true)]
    "RSA" => {
      if members.contains("oth") {
        invalid_key("RSA JWKs with more than two primes are not supported")
      }
      let private = ["d", "p", "q", "dp", "dq", "qi"]
        .iter()
        .any(name => members.contains(name))
      [
        ("n", true),
        ("e", true),
        ("d", private),
        ("p", private),
        ("q", private),
        ("dp", private),
        ("dq", private),
        ("qi", private),
      ]
    }
    "EC" => [("x", true), ("y", true), ("d", false)]
    "OKP" => [("x", true), ("d", false)]
    _ => []
  }
  if (kty == "EC" || kty == "OKP") && !(members.get("crv") is Some(String(_))) {
    invalid_key("An \{kty} JWK needs a crv member")
  }
  if kty != "oct" && members.contains("k") {
    invalid_key("Only an oct JWK can have a k member")
  }
  for check in checks {
    check_b64_member(members, check.0, check.1)
  }
  { members: members.copy(), }
}

///|
/// Read a JWK from a JSON value (RFC 7517 section 4). Fails with `InvalidKey` when
/// `kty` is missing, a metadata member has the wrong type, `key_ops` repeats an
/// operation, or a key member of a known key type is missing or not canonical
/// base64url. RSA private keys need all their CRT members.
pub fn Jwk::from_json(json : Json) -> @Concurrent.Outcome[Jwk, JoseError] {
  run_jose(() => jwk_from_json(json))
}

///|
fn jwk_from_json(json : Json) -> Jwk raise JoseError {
  match json {
    Object(members) => validate_jwk(members)
    _ => invalid_key("A JWK must be a JSON object")
  }
}

///|
/// Parse a JWK from JSON text (see `from_json`). Duplicate member names are rejected.
pub fn Jwk::parse(text : StringView) -> @Concurrent.Outcome[Jwk, JoseError] {
  run_jose(() => {
    match parse_json_object_text(text) {
      Some(members) => validate_jwk(members)
      None =>
        invalid_key("A JWK must be a JSON object without duplicate members")
    }
  })
}

///|
/// The JWK as a JSON object, private members included.
pub fn Jwk::to_json(self : Jwk) -> Json {
  Json::object(self.members.copy())
}

///|
/// The JWK as compact JSON text, private members included.
pub fn Jwk::stringify(self : Jwk) -> String {
  self.to_json().stringify()
}

///|
/// The key type (`"oct"`, `"RSA"`, `"EC"`, `"OKP"`, or another registered value).
pub fn Jwk::kty(self : Jwk) -> String {
  match self.members.get("kty") {
    Some(String(s)) => s
    _ => ""
  }
}

///|
fn Jwk::string_member(self : Jwk, name : String) -> String? {
  match self.members.get(name) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
/// The key id (`kid`), if any.
pub fn Jwk::kid(self : Jwk) -> String? {
  self.string_member("kid")
}

///|
/// The intended algorithm (`alg`), if any.
pub fn Jwk::alg(self : Jwk) -> String? {
  self.string_member("alg")
}

///|
/// The intended use (`use`: `"sig"` or `"enc"`), if any.
pub fn Jwk::use_(self : Jwk) -> String? {
  self.string_member("use")
}

///|
/// The curve (`crv`) of an `EC` or `OKP` key, if any.
pub fn Jwk::crv(self : Jwk) -> String? {
  self.string_member("crv")
}

///|
/// The permitted operations (`key_ops`), if any.
pub fn Jwk::key_ops(self : Jwk) -> Array[String]? {
  match self.members.get("key_ops") {
    Some(Array(items)) =>
      Some(
        items.filter_map(item => {
          match item {
            String(s) => Some(s)
            _ => None
          }
        }),
      )
    _ => None
  }
}

///|
/// Any member, including private ones and parameters such as `x5c`.
pub fn Jwk::get(self : Jwk, name : String) -> Json? {
  self.members.get(name)
}

///|
/// Whether the JWK holds private or symmetric key material.
pub fn Jwk::is_private(self : Jwk) -> Bool {
  private_member_names.iter().any(name => self.members.contains(name))
}

///|
/// The public JWK of an asymmetric key: the key without its private members. Fails
/// with `InvalidKey` for an `oct` key, which has no public form.
pub fn Jwk::to_public(self : Jwk) -> @Concurrent.Outcome[Jwk, JoseError] {
  if self.kty() == "oct" {
    return jose_fail(
      InvalidKey(description="A symmetric JWK has no public form"),
    )
  }
  let members = self.members.copy()
  for name in private_member_names {
    members.remove(name)
  }
  Success({ members, })
}

///|
pub impl Show for Jwk with fn output(self, logger) {
  if self.is_private() {
    logger.write_string("Jwk(kty=")
    logger.write_string(self.kty())
    match self.kid() {
      Some(kid) => {
        logger.write_string(", kid=")
        logger.write_string(kid)
      }
      None => ()
    }
    logger.write_string(", <redacted>)")
  } else {
    logger.write_string("Jwk(")
    logger.write_string(self.stringify())
    logger.write_string(")")
  }
}

///|
pub extend Jwk with Show::{output, to_string}

///|
/// The required members of a key type, in lexicographic order (RFC 7638 section 3.2).
fn thumbprint_members(kty : String) -> Array[String]? {
  match kty {
    "RSA" => Some(["e", "kty", "n"])
    "EC" => Some(["crv", "kty", "x", "y"])
    "OKP" => Some(["crv", "kty", "x"])
    "oct" => Some(["k", "kty"])
    _ => None
  }
}

///|
fn thumbprint_hash_name(hash : @Crypto.DigestAlgorithm) -> String? {
  match hash {
    Sha256 => Some("sha-256")
    Sha384 => Some("sha-384")
    Sha512 => Some("sha-512")
    _ => None
  }
}

///|
/// The RFC 7638 JWK thumbprint, as unpadded base64url (Effect `Jwk.thumbprint`).
///
/// Only the required members are hashed, so metadata does not affect the result
/// and a private key has the same thumbprint as its public key. SHA-256 is the
/// default; SHA-384 and SHA-512 are also accepted. A secret key's thumbprint is a
/// hash of the secret, so treat it as sensitive.
pub fn Jwk::thumbprint(
  self : Jwk,
  hash~ : @Crypto.DigestAlgorithm = Sha256,
) -> @Concurrent.Outcome[String, JoseError] {
  run_jose(() => {
    if thumbprint_hash_name(hash) is None {
      invalid_argument("JWK thumbprints require SHA-256, SHA-384, or SHA-512")
    }
    guard thumbprint_members(self.kty()) is Some(names) else {
      invalid_key("Unsupported JWK key type for a thumbprint")
    }
    let required : Map[String, Json] = Map([])
    for name in names {
      guard self.members.get(name) is Some(String(value)) && value.length() > 0 else {
        invalid_key("Expected a JWK with canonical base64url key members")
      }
      required[name] = Json::string(value)
    }
    let digest = @Crypto.Digest::make().digest(
      hash,
      utf8(Json::object(required).stringify()),
    )
    b64u(digest)
  })
}

///|
/// The RFC 9278 JWK thumbprint URI
/// (`urn:ietf:params:oauth:jwk-thumbprint:sha-256:<thumbprint>`; Effect
/// `Jwk.thumbprintUri`).
pub fn Jwk::thumbprint_uri(
  self : Jwk,
  hash~ : @Crypto.DigestAlgorithm = Sha256,
) -> @Concurrent.Outcome[String, JoseError] {
  self
  .thumbprint(hash~)
  .map(value => {
    let name = thumbprint_hash_name(hash).unwrap_or("sha-256")
    "urn:ietf:params:oauth:jwk-thumbprint:\{name}:\{value}"
  })
}

///|
/// `alg`, `use` and `key_ops` must allow `algorithm` and every operation.
fn check_metadata(
  jwk : Jwk,
  algorithm : String,
  use_ : String,
  operations : ArrayView[String],
) -> Unit raise JoseError {
  match jwk.alg() {
    Some(alg) if alg != algorithm =>
      invalid_key("The JWK is for \{alg}, not \{algorithm}")
    _ => ()
  }
  match jwk.use_() {
    Some(u) if u != use_ => invalid_key("The JWK use is \{u}, not \{use_}")
    _ => ()
  }
  if jwk.key_ops() is Some(ops) {
    for op in operations {
      if !ops.contains(op) {
        invalid_key(
          "The JWK key_ops must allow \{operations.iter().join(" and ")}",
        )
      }
    }
  }
}

///|
/// The decoded `k` of an `oct` JWK.
fn secret_bytes(jwk : Jwk) -> Bytes raise JoseError {
  if jwk.kty() == "oct" &&
    jwk.string_member("k") is Some(k) &&
    decode_segment(k) is Some(bytes) {
    return bytes
  }
  invalid_key("Expected an oct JWK with a base64url k member")
}

///|
/// How a `JwsKey` signs and verifies. New backends add variants here.
priv enum JwsKeyMaterial {
  Hmac(@Crypto.MacKey)
  Verifier(@Crypto.SignaturePublicKey)
  Signer(
    @Crypto.Signature,
    @Crypto.SignaturePrivateKey,
    @Crypto.SignaturePublicKey,
  )
  Unsecured
}

///|
/// A key bound to one JWS algorithm (Effect `Jwk.SigningKey` /
/// `Jwk.VerificationKey`). The algorithm comes from the key, never from a token:
/// `Jws::verify` rejects a token whose `alg` differs.
pub struct JwsKey {
  priv algorithm : JwsAlgorithm
  priv kid : String?
  priv material : JwsKeyMaterial
}

///|
/// The algorithm this key signs and verifies with.
pub fn JwsKey::algorithm(self : JwsKey) -> JwsAlgorithm {
  self.algorithm
}

///|
/// The key id written into signed headers by default.
pub fn JwsKey::kid(self : JwsKey) -> String? {
  self.kid
}

///|
/// Whether this key can sign (a public key can only verify).
pub fn JwsKey::can_sign(self : JwsKey) -> Bool {
  match self.material {
    Hmac(_) | Signer(_, _, _) | Unsecured => true
    Verifier(_) => false
  }
}

///|
/// The key for Unsecured JWS (`alg: "none"`, RFC 7515 appendix A.5; RFC 7519
/// section 6). Signing with it produces an empty signature, and it verifies only
/// tokens with `alg: "none"` and an empty signature. Every other key rejects
/// `"none"`, so using this key is the explicit opt-in. Such tokens are not
/// authenticated: never use them across a trust boundary.
pub fn JwsKey::unsecured() -> JwsKey {
  { algorithm: Unsecured, kid: None, material: Unsecured, }
}

///|
pub impl Show for JwsKey with fn output(self, logger) {
  logger.write_string("JwsKey(")
  logger.write_string(self.algorithm.name())
  match self.kid {
    Some(kid) => {
      logger.write_string(", kid=")
      logger.write_string(kid)
    }
    None => ()
  }
  logger.write_string(", <redacted>)")
}

///|
pub extend JwsKey with Show::{output, to_string}

///|
/// Signs `input` with the key's algorithm.
fn JwsKey::sign_bytes(
  self : JwsKey,
  input : BytesView,
) -> Bytes raise JoseError {
  match self.material {
    Hmac(key) => @Crypto.Mac::make(no_random()).sign(key, input)
    Signer(service, key, _) =>
      crypto_get(
        "Could not sign with \{self.algorithm.name()}",
        service.sign(key, input),
      )
    Verifier(_) => invalid_key("A public key cannot sign")
    Unsecured => b""
  }
}

///|
/// Checks `signature` over `input` in constant time.
fn JwsKey::verify_bytes(
  self : JwsKey,
  signature : BytesView,
  input : BytesView,
) -> Bool {
  match self.material {
    Hmac(key) => @Crypto.Mac::make(no_random()).verify(key, signature, input)
    Verifier(key) | Signer(_, _, key) =>
      @Crypto.Signature::make(no_random()).verify(key, signature, input)
      is Success(true)
    Unsecured => signature.length() == 0
  }
}

///|
/// Imports a public JWK for an asymmetric algorithm (used by key sets).
fn import_verification_key(
  jwk : Jwk,
  algorithm : JwsAlgorithm,
) -> JwsKey raise JoseError {
  if !algorithm.is_asymmetric() {
    raise_reason(AlgorithmNotAllowed)
  }
  import_public_raw(jwk, algorithm)
}

///|
/// Imports an `oct` JWK for HMAC signatures (Effect `Jwk.importSecret`).
///
/// HS256, HS384 and HS512 keys need at least 32, 48 and 64 bytes (RFC 7518 section
/// 3.2). Any `alg`, `use` or `key_ops` member must allow the algorithm, and
/// `key_ops` must allow both `sign` and `verify`. For encryption keys use
/// `import_encryption_secret`.
pub fn Jwk::import_secret(
  input : @Config.Redacted[Jwk],
  algorithm : JwsAlgorithm,
) -> @Concurrent.Outcome[JwsKey, JoseError] {
  run_jose(() => {
    let jwk = input.value()
    guard algorithm.hmac() is Some(mac) else {
      match algorithm {
        Unsecured =>
          invalid_argument("Use JwsKey::unsecured for alg none, not a JWK")
        _ =>
          invalid_key(
            "\{algorithm.name()} needs an asymmetric key, not a secret JWK",
          )
      }
    }
    check_metadata(jwk, algorithm.name(), "sig", ["sign", "verify"])
    let bytes = secret_bytes(jwk)
    let length = mac.tag_length()
    if bytes.length() < length {
      invalid_key("\{algorithm.name()} keys must have at least \{length} bytes")
    }
    let key = crypto_get(
      "Could not import the \{algorithm.name()} key",
      @Crypto.Mac::key(mac, bytes),
    )
    { algorithm, kid: jwk.kid(), material: Hmac(key), }
  })
}

///|
/// Generates a redacted secret JWK for an HMAC algorithm carrying its `alg`,
/// `use: "sig"` and optional `kid` (Effect `Jwk.generateSecret`). HS256, HS384 and
/// HS512 keys contain 32, 48 and 64 random bytes.
pub fn Jwk::generate_secret(
  algorithm : JwsAlgorithm,
  random~ : @Crypto.SecureRandom,
  kid? : String,
) -> @Concurrent.Outcome[@Config.Redacted[Jwk], JoseError] {
  run_jose(() => {
    guard algorithm.hmac() is Some(mac) else {
      invalid_argument(
        "generate_secret needs an HMAC algorithm, not \{algorithm.name()}",
      )
    }
    generate_oct(mac.tag_length(), algorithm.name(), "sig", random, kid)
  })
}

///|
fn generate_oct(
  length : Int32,
  alg : String,
  use_ : String,
  random : @Crypto.SecureRandom,
  kid : String?,
) -> @Config.Redacted[Jwk] raise JoseError {
  let bytes = crypto_get(
    "Could not generate a key",
    random.random_bytes(length),
  )
  let members : Map[String, Json] = {
    "kty": "oct",
    "k": Json::string(b64u(bytes)),
    "alg": Json::string(alg),
    "use": Json::string(use_),
  }
  match kid {
    Some(kid) => members["kid"] = Json::string(kid)
    None => ()
  }
  @Config.Redacted::make({ members, }, label="jwk")
}

///|
/// How a `JweKey` manages content-encryption keys. New backends add variants here.
priv enum JweKeyMaterial {
  Direct(Bytes)
  AesKw(@Crypto.KeyWrapKey)
  AesGcmKw(@Crypto.AeadKey)
  Password(Bytes)
  OaepPublic(@Crypto.KeyWrapPublicKey)
  OaepPrivate(@Crypto.KeyWrapPrivateKey, @Crypto.KeyWrapPublicKey)
  AgreementPublic(@Crypto.KeyAgreementPublicKey)
  AgreementPrivate(
    @Crypto.KeyAgreementPrivateKey,
    @Crypto.KeyAgreementPublicKey,
  )
}

///|
/// A key bound to one JWE key-management algorithm and, for `dir`, to one content
/// encryption. `Jwe::decrypt` rejects a token whose `alg` (or, for `dir`, `enc`)
/// differs from the key's.
pub struct JweKey {
  priv algorithm : JweKeyAlgorithm
  priv encryption : JweEncryption?
  priv kid : String?
  priv material : JweKeyMaterial
}

///|
/// The key-management algorithm of this key.
pub fn JweKey::algorithm(self : JweKey) -> JweKeyAlgorithm {
  self.algorithm
}

///|
/// The content encryption this key is bound to, if any (always set for `dir`).
pub fn JweKey::encryption(self : JweKey) -> JweEncryption? {
  self.encryption
}

///|
/// The key id written into encrypted headers by default.
pub fn JweKey::kid(self : JweKey) -> String? {
  self.kid
}

///|
pub impl Show for JweKey with fn output(self, logger) {
  logger.write_string("JweKey(")
  logger.write_string(self.algorithm.name())
  match self.encryption {
    Some(enc) => {
      logger.write_string("/")
      logger.write_string(enc.name())
    }
    None => ()
  }
  match self.kid {
    Some(kid) => {
      logger.write_string(", kid=")
      logger.write_string(kid)
    }
    None => ()
  }
  logger.write_string(", <redacted>)")
}

///|
pub extend JweKey with Show::{output, to_string}

///|
/// The `key_ops` a symmetric JWE key must allow.
fn jwe_operations(algorithm : JweKeyAlgorithm) -> Array[String] {
  match algorithm {
    Dir => ["encrypt", "decrypt"]
    Pbes2Hs256A128KW | Pbes2Hs512A256KW => ["deriveKey"]
    _ => ["wrapKey", "unwrapKey"]
  }
}

///|
/// Builds a symmetric `JweKey` from raw bytes.
fn make_jwe_key(
  algorithm : JweKeyAlgorithm,
  encryption : JweEncryption?,
  kid : String?,
  bytes : Bytes,
) -> JweKey raise JoseError {
  let name = algorithm.name()
  let material : JweKeyMaterial = match algorithm {
    Dir => {
      guard encryption is Some(enc) else {
        invalid_argument("A dir key needs its content encryption")
      }
      if bytes.length() != enc.cek_length() {
        invalid_key(
          "dir keys for \{enc.name()} must have exactly \{enc.cek_length()} bytes",
        )
      }
      Direct(bytes)
    }
    A128KW | A256KW => {
      let kw : @Crypto.KeyWrapAlgorithm = if algorithm == A128KW {
        Aes128Kw
      } else {
        Aes256Kw
      }
      if bytes.length() != kw.key_length() {
        invalid_key("\{name} keys must have exactly \{kw.key_length()} bytes")
      }
      AesKw(
        crypto_get(
          "Could not import the \{name} key",
          @Crypto.KeyWrap::key(kw, bytes),
        ),
      )
    }
    A128GCMKW | A256GCMKW => {
      let aead : @Crypto.AeadAlgorithm = if algorithm == A128GCMKW {
        Aes128Gcm
      } else {
        Aes256Gcm
      }
      if bytes.length() != aead.key_length() {
        invalid_key("\{name} keys must have exactly \{aead.key_length()} bytes")
      }
      AesGcmKw(
        crypto_get(
          "Could not import the \{name} key",
          @Crypto.Aead::key(aead, bytes),
        ),
      )
    }
    Pbes2Hs256A128KW | Pbes2Hs512A256KW => {
      if bytes.length() == 0 {
        invalid_key("A PBES2 password cannot be empty")
      }
      Password(bytes)
    }
    _ => invalid_key("\{name} needs an asymmetric key, not a secret")
  }
  { algorithm, encryption, kid, material, }
}

///|
/// Imports an `oct` JWK for a symmetric JWE key-management algorithm: `dir`,
/// `A128KW` / `A256KW`, `A128GCMKW` / `A256GCMKW`, or PBES2 (where `k` is the
/// password).
///
/// A `dir` key is bound to one content encryption: `encryption`, else the one the
/// JWK `alg` names (as in RFC 7520 section 5.6), else A256GCM (Effect's only
/// `dir` encryption); it must have exactly that key length. Key-wrapping keys need
/// exactly 16 or 32 bytes, and for them `encryption`, when given, restricts the
/// content encryption the key accepts. Any `alg`, `use` or `key_ops` member must
/// allow the algorithm (`alg` is the algorithm, or for `dir` also the
/// encryption; `use: "enc"`; `key_ops` `encrypt`+`decrypt` for `dir`,
/// `wrapKey`+`unwrapKey` for key wrapping, `deriveKey` for PBES2).
pub fn Jwk::import_encryption_secret(
  input : @Config.Redacted[Jwk],
  algorithm : JweKeyAlgorithm,
  encryption? : JweEncryption,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  run_jose(() => {
    let jwk = input.value()
    if algorithm.kty() != "oct" {
      invalid_key(
        "\{algorithm.name()} needs an asymmetric key, not a secret JWK",
      )
    }
    let named = match jwk.alg() {
      Some(alg) => JweEncryption::from_name(alg)
      None => None
    }
    let (expected_alg, encryption) = match (algorithm, named) {
      // RFC 7520 section 5.6 labels a dir key with its content encryption.
      (Dir, Some(enc)) => {
        if encryption is Some(given) && given != enc {
          invalid_key("The JWK is for \{enc.name()}, not \{given.name()}")
        }
        (enc.name(), Some(enc))
      }
      (Dir, None) => ("dir", Some(encryption.unwrap_or(A256GCM)))
      _ => (algorithm.name(), encryption)
    }
    check_metadata(jwk, expected_alg, "enc", jwe_operations(algorithm))
    make_jwe_key(algorithm, encryption, jwk.kid(), secret_bytes(jwk))
  })
}

///|
/// Generates a redacted secret JWK for a symmetric JWE key-management algorithm
/// carrying its `alg`, `use: "enc"` and optional `kid`. `dir` keys get the key
/// length of `encryption` (default A256GCM); key-wrapping keys get 16 or 32 bytes;
/// PBES2 keys get a 32-byte random password.
pub fn Jwk::generate_encryption_secret(
  algorithm : JweKeyAlgorithm,
  random~ : @Crypto.SecureRandom,
  encryption? : JweEncryption,
  kid? : String,
) -> @Concurrent.Outcome[@Config.Redacted[Jwk], JoseError] {
  run_jose(() => {
    let length = match algorithm {
      Dir => encryption.unwrap_or(A256GCM).cek_length()
      Pbes2Hs256A128KW | Pbes2Hs512A256KW => 32
      _ =>
        match algorithm.kek_length() {
          Some(n) => n
          None =>
            invalid_argument(
              "\{algorithm.name()} needs an asymmetric key pair, not a secret",
            )
        }
    }
    generate_oct(length, algorithm.name(), "enc", random, kid)
  })
}

///|
/// A PBES2 key from a password (RFC 7518 section 4.8). Fails with `InvalidArgument`
/// unless `algorithm` is a PBES2 algorithm, and `InvalidKey` for an empty password.
/// Long random passphrases matter: PBES2 only slows down guessing.
pub fn JweKey::from_password(
  password : @Config.Redacted[String],
  algorithm : JweKeyAlgorithm,
  kid? : String,
) -> @Concurrent.Outcome[JweKey, JoseError] {
  run_jose(() => {
    match algorithm {
      Pbes2Hs256A128KW | Pbes2Hs512A256KW =>
        make_jwe_key(algorithm, None, kid, utf8(password.value()))
      _ =>
        invalid_argument(
          "from_password needs a PBES2 algorithm, not \{algorithm.name()}",
        )
    }
  })
}
