/// - **Overlay**: builder-values — Effect-v4 `KeyFormat`: SPKI, PKCS#8, JWK and PEM for every asymmetric family, import-only PKCS#1 and SEC1, and JWK secret keys.

///|
let oid_ed25519 : Bytes = b"\x06\x03\x2b\x65\x70"

///|
let oid_x25519 : Bytes = b"\x06\x03\x2b\x65\x6e"

///|
let oid_ec_public_key : Bytes = b"\x06\x07\x2a\x86\x48\xce\x3d\x02\x01"

///|
let oid_rsa_encryption : Bytes = b"\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01"

///|
fn curve_oid(curve : EcCurve) -> Bytes {
  match curve {
    P256 => b"\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07"
    P384 => b"\x06\x05\x2b\x81\x04\x00\x22"
    P521 => b"\x06\x05\x2b\x81\x04\x00\x23"
  }
}

///|
/// The AlgorithmIdentifier of a key kind (RFC 8410, RFC 5480, RFC 8017).
fn algorithm_identifier(kind : KeyKind) -> Bytes {
  match kind {
    Ed25519 => der_seq([oid_ed25519])
    X25519 => der_seq([oid_x25519])
    Ec(c) => der_seq([oid_ec_public_key, curve_oid(c)])
    Rsa => der_seq([oid_rsa_encryption, b"\x05\x00"])
  }
}

///|
fn der_octets(content : BytesView) -> Bytes {
  der_tlv(der_octet_string, content)
}

///|
fn rsa_public_der(k : RsaPublic) -> Bytes {
  der_seq([der_int(k.n), der_int(k.e)])
}

///|
/// SubjectPublicKeyInfo DER (RFC 5280) of public key material.
fn spki_encode(m : PubMaterial) -> Bytes {
  let content = match m {
    Ed25519(p) | X25519(p) => p
    Ec(_, p) => p
    Rsa(k) => rsa_public_der(k)
  }
  der_seq([algorithm_identifier(m.kind()), der_bit_string_of(content)])
}

///|
/// PKCS#8 PrivateKeyInfo DER (RFC 5208) of private key material. EC keys carry
/// their public point (RFC 5915), as Web Crypto writes them.
fn pkcs8_encode(m : PrivMaterial) -> Bytes {
  let inner = match m {
    Ed25519(seed, _) => der_octets(seed)
    X25519(k, _) => der_octets(k)
    Ec(_, d, point) =>
      der_seq([
        der_tlv(der_integer, b"\x01"),
        der_octets(d),
        der_tlv(0xa1, der_bit_string_of(point)),
      ])
    Rsa(k) =>
      der_seq([
        der_tlv(der_integer, b"\x00"),
        der_int(k.public.n),
        der_int(k.public.e),
        der_int(k.d),
        der_int(k.p),
        der_int(k.q),
        der_int(k.dp),
        der_int(k.dq),
        der_int(k.qinv),
      ])
  }
  der_seq([
    der_tlv(der_integer, b"\x00"),
    algorithm_identifier(m.kind()),
    der_octets(inner),
  ])
}

///|
fn malformed(what : String) -> CryptoErrorReason {
  InvalidKey(description="Malformed \{what}")
}

///|
/// Check that an AlgorithmIdentifier names `kind`.
fn check_algorithm(algid : Tlv, kind : KeyKind) -> CryptoErrorReason? {
  let wrong = Some(InvalidKey(description="Expected a \{kind.label()} key"))
  guard algid.tag == der_sequence && der_children(algid.body) is Some(parts) else {
    return Some(malformed("AlgorithmIdentifier"))
  }
  if parts.length() == 0 || parts[0].tag != der_oid {
    return Some(malformed("AlgorithmIdentifier"))
  }
  let oid = der_tlv(der_oid, parts[0].body)
  match kind {
    Ed25519 =>
      if oid != oid_ed25519 || parts.length() != 1 {
        wrong
      } else {
        None
      }
    X25519 =>
      if oid != oid_x25519 || parts.length() != 1 {
        wrong
      } else {
        None
      }
    Ec(c) =>
      if oid != oid_ec_public_key ||
        parts.length() != 2 ||
        parts[1].tag != der_oid ||
        der_tlv(der_oid, parts[1].body) != curve_oid(c) {
        wrong
      } else {
        None
      }
    Rsa =>
      if oid != oid_rsa_encryption ||
        parts.length() > 2 ||
        (
          parts.length() == 2 &&
          (parts[1].tag != der_null || parts[1].body.length() != 0)
        ) {
        wrong
      } else {
        None
      }
  }
}

///|
fn rsa_public_parse(der : BytesView) -> Result[RsaPublic, CryptoErrorReason] {
  guard der_only(der, der_sequence) is Some(body) &&
    der_children(body) is Some(parts) &&
    parts.length() == 2 &&
    der_uint(parts[0]) is Some(n) &&
    der_uint(parts[1]) is Some(e) else {
    return Err(malformed("RSAPublicKey"))
  }
  RsaPublic::new(n, e).map_err(e => InvalidKey(description=e))
}

///|
/// Decode SubjectPublicKeyInfo DER as a key of `kind`. EC keys may use compressed
/// points.
fn spki_decode(
  der : BytesView,
  kind : KeyKind,
) -> Result[PubMaterial, CryptoErrorReason] {
  guard der_only(der, der_sequence) is Some(body) &&
    der_children(body) is Some(parts) &&
    parts.length() == 2 &&
    der_bits(parts[1]) is Some(key) else {
    return Err(malformed("SubjectPublicKeyInfo"))
  }
  if check_algorithm(parts[0], kind) is Some(problem) {
    return Err(problem)
  }
  match kind {
    Ed25519 | X25519 => {
      if key.length() != 32 {
        return Err(
          InvalidKey(
            description="Expected a 32-byte \{kind.label()} public key",
          ),
        )
      }
      Ok(
        if kind == Ed25519 {
          Ed25519(key.to_owned())
        } else {
          X25519(key.to_owned())
        },
      )
    }
    Ec(c) =>
      ec_public_material(c, key, allow_compressed=true).map_err(e => {
        InvalidKey(description=e)
      })
    Rsa => rsa_public_parse(key).map(k => PubMaterial::Rsa(k))
  }
}

///|
/// RSAPrivateKey DER (RFC 8017 A.1.2), two-prime keys only.
fn rsa_private_parse(
  der : BytesView,
) -> Result[PrivMaterial, CryptoErrorReason] {
  guard der_only(der, der_sequence) is Some(body) &&
    der_children(body) is Some(parts) &&
    parts.length() >= 9 &&
    der_uint(parts[0]) is Some(version) else {
    return Err(malformed("RSAPrivateKey"))
  }
  if version != b"\x00" || parts.length() != 9 {
    return Err(
      if version == b"\x01" {
        Unsupported(description="Multi-prime RSA keys are not supported")
      } else {
        malformed("RSAPrivateKey")
      },
    )
  }
  let values = []
  for i in 1..<9 {
    guard der_uint(parts[i]) is Some(v) else {
      return Err(malformed("RSAPrivateKey"))
    }
    values.push(v)
  }
  let public = match RsaPublic::new(values[0], values[1]) {
    Ok(k) => k
    Err(e) => return Err(InvalidKey(description=e))
  }
  match
    RsaPrivate::new(
      public,
      d=values[2],
      p=values[3],
      q=values[4],
      dp=values[5],
      dq=values[6],
      qinv=values[7],
    ) {
    Ok(k) => Ok(Rsa(k))
    Err(e) => Err(InvalidKey(description=e))
  }
}

///|
/// ECPrivateKey DER (RFC 5915) for `curve`. Parameters, when present, must name the
/// curve; a public point, when present, must match the private scalar (it is
/// recomputed when absent).
fn sec1_parse(
  der : BytesView,
  curve : EcCurve,
) -> Result[PrivMaterial, CryptoErrorReason] {
  guard der_only(der, der_sequence) is Some(body) &&
    der_children(body) is Some(parts) &&
    parts.length() >= 2 &&
    der_uint(parts[0]) is Some(version) &&
    version == b"\x01" &&
    parts[1].tag == der_octet_string else {
    return Err(malformed("SEC1 ECPrivateKey"))
  }
  let mut point : BytesView? = None
  for i in 2..<parts.length() {
    let part = parts[i]
    if part.tag == 0xa0 {
      guard der_only(part.body, der_oid) is Some(oid) else {
        return Err(malformed("SEC1 ECPrivateKey"))
      }
      if der_tlv(der_oid, oid) != curve_oid(curve) {
        return Err(InvalidKey(description="Expected a \{curve.name()} key"))
      }
    } else if part.tag == 0xa1 {
      guard der_next(part.body) is Some((bits, rest)) &&
        rest.length() == 0 &&
        der_bits(bits) is Some(p) else {
        return Err(malformed("SEC1 ECPrivateKey"))
      }
      point = Some(p)
    } else {
      return Err(malformed("SEC1 ECPrivateKey"))
    }
  }
  if parts[1].body.length() == 0 {
    return Err(malformed("SEC1 ECPrivateKey"))
  }
  ec_private_material(curve, parts[1].body, point).map_err(e => {
    InvalidKey(description=e)
  })
}

///|
/// Decode PKCS#8 (RFC 5208, or RFC 5958 version 2) DER as a key of `kind`. An
/// embedded public key must match the private key.
fn pkcs8_decode(
  der : BytesView,
  kind : KeyKind,
) -> Result[PrivMaterial, CryptoErrorReason] {
  guard der_only(der, der_sequence) is Some(body) &&
    der_children(body) is Some(parts) &&
    parts.length() >= 3 &&
    der_uint(parts[0]) is Some(version) &&
    (version == b"\x00" || version == b"\x01") &&
    parts[2].tag == der_octet_string else {
    return Err(malformed("PKCS#8 PrivateKeyInfo"))
  }
  if check_algorithm(parts[1], kind) is Some(problem) {
    return Err(problem)
  }
  // Optional [0] attributes and [1] public key (OneAsymmetricKey).
  let mut public : BytesView? = None
  for i in 3..<parts.length() {
    let part = parts[i]
    if part.tag == 0xa0 && i == 3 {
      ()
    } else if part.tag == 0x81 &&
      part.body.length() > 0 &&
      part.body[0] == b'\x00' {
      public = Some(part.body[1:])
    } else {
      return Err(malformed("PKCS#8 PrivateKeyInfo"))
    }
  }
  let key = parts[2].body
  let material = match kind {
    Ed25519 | X25519 => {
      guard der_only(key, der_octet_string) is Some(seed) && seed.length() == 32 else {
        return Err(
          InvalidKey(
            description="Expected a 32-byte \{kind.label()} private key",
          ),
        )
      }
      if kind == Ed25519 {
        ed25519_private_material(seed)
      } else {
        x25519_private_material(seed)
      }
    }
    Ec(c) =>
      match sec1_parse(key, c) {
        Ok(m) => m
        Err(e) => return Err(e)
      }
    Rsa =>
      match rsa_private_parse(key) {
        Ok(m) => m
        Err(e) => return Err(e)
      }
  }
  match (public, material) {
    (Some(p), Ed25519(_, derived)) | (Some(p), X25519(_, derived)) =>
      if p != derived[:] {
        return Err(
          InvalidKey(
            description="The public key does not match the private key",
          ),
        )
      }
    _ => ()
  }
  Ok(material)
}

///|
/// A JSON Web Key (RFC 7517) with the members Web Crypto uses (Effect
/// `KeyFormat.JsonWebKey`). `use_` is the JWK `use` member. Build one with
/// struct-update syntax from `JsonWebKey::new()`, and convert with `to_json` /
/// `@json.from_json`.
#derive(Eq)
pub(all) struct JsonWebKey {
  kty : String?
  crv : String?
  alg : String?
  use_ : String?
  key_ops : Array[String]?
  ext : Bool?
  x : String?
  y : String?
  d : String?
  n : String?
  e : String?
  p : String?
  q : String?
  dp : String?
  dq : String?
  qi : String?
  k : String?
}

///|
/// A JWK with the given members; every member defaults to absent.
pub fn JsonWebKey::new(
  kty? : String,
  crv? : String,
  alg? : String,
  use_? : String,
  key_ops? : ArrayView[String],
  ext? : Bool,
  x? : String,
  y? : String,
  d? : String,
  n? : String,
  e? : String,
  p? : String,
  q? : String,
  dp? : String,
  dq? : String,
  qi? : String,
  k? : String,
) -> JsonWebKey {
  let key_ops = match key_ops {
    Some(ops) => Some(ops.to_owned())
    None => None
  }
  { kty, crv, alg, use_, key_ops, ext, x, y, d, n, e, p, q, dp, dq, qi, k, }
}

///|
pub impl ToJson for JsonWebKey with fn to_json(self) {
  let obj : Map[String, Json] = Map([])
  let put = fn(name : String, v : String?) {
    if v is Some(s) {
      obj[name] = Json::string(s)
    }
  }
  put("kty", self.kty)
  put("crv", self.crv)
  put("alg", self.alg)
  put("use", self.use_)
  if self.key_ops is Some(ops) {
    obj["key_ops"] = Json::array(ops.map(s => Json::string(s)))
  }
  if self.ext is Some(b) {
    obj["ext"] = Json::boolean(b)
  }
  put("x", self.x)
  put("y", self.y)
  put("d", self.d)
  put("n", self.n)
  put("e", self.e)
  put("p", self.p)
  put("q", self.q)
  put("dp", self.dp)
  put("dq", self.dq)
  put("qi", self.qi)
  put("k", self.k)
  Json::object(obj)
}

///|
pub impl @json.FromJson for JsonWebKey with fn from_json(json, path) {
  guard json is Object(obj) else {
    raise @json.JsonDecodeError((path, "Expected a JWK object"))
  }
  let str = fn(name : String) raise @json.JsonDecodeError {
    match obj.get(name) {
      None => None
      Some(String(s)) => Some(s)
      Some(_) =>
        raise @json.JsonDecodeError(
          (path.add_key(name), "Expected the JWK member \{name} to be a string"),
        )
    }
  }
  let key_ops = match obj.get("key_ops") {
    None => None
    Some(Array(items)) => {
      let out = []
      for item in items {
        guard item is String(s) else {
          raise @json.JsonDecodeError(
            (path.add_key("key_ops"), "Expected key_ops to hold strings"),
          )
        }
        out.push(s)
      }
      Some(out)
    }
    Some(_) =>
      raise @json.JsonDecodeError(
        (path.add_key("key_ops"), "Expected key_ops to be an array"),
      )
  }
  let ext = match obj.get("ext") {
    None => None
    Some(True) => Some(true)
    Some(False) => Some(false)
    Some(_) =>
      raise @json.JsonDecodeError(
        (path.add_key("ext"), "Expected ext to be a boolean"),
      )
  }
  {
    kty: str("kty"),
    crv: str("crv"),
    alg: str("alg"),
    use_: str("use"),
    key_ops,
    ext,
    x: str("x"),
    y: str("y"),
    d: str("d"),
    n: str("n"),
    e: str("e"),
    p: str("p"),
    q: str("q"),
    dp: str("dp"),
    dq: str("dq"),
    qi: str("qi"),
    k: str("k"),
  }
}

///|
/// JOSE parameters of an algorithm: `kty`, `crv` and the accepted `alg` values.
priv struct Jose {
  kty : String
  crv : String?
  algs : Array[String]
}

///|
let ecdh_algs : Array[String] = [
  "ECDH-ES", "ECDH-ES+A128KW", "ECDH-ES+A192KW", "ECDH-ES+A256KW",
]

///|
fn hash_bits(hash : DigestAlgorithm) -> String {
  match hash {
    Md5 => "MD5"
    Sha1 => "1"
    Sha256 => "256"
    Sha384 => "384"
    Sha512 => "512"
  }
}

///|
fn AsymmetricAlgorithm::jose(self : AsymmetricAlgorithm) -> Jose {
  match self {
    Signature(Ed25519) =>
      { kty: "OKP", crv: Some("Ed25519"), algs: ["EdDSA", "Ed25519"], }
    KeyAgreement(X25519) =>
      { kty: "OKP", crv: Some("X25519"), algs: ecdh_algs, }
    Signature(Ecdsa(c)) =>
      {
        kty: "EC",
        crv: Some(c.name()),
        algs: ["ES" + hash_bits(c.params().hash)],
      }
    KeyAgreement(Ecdh(c)) =>
      { kty: "EC", crv: Some(c.name()), algs: ecdh_algs, }
    Signature(RsaPss(hash~, ..)) =>
      { kty: "RSA", crv: None, algs: ["PS" + hash_bits(hash)], }
    Signature(RsaPkcs1v15(hash~, ..)) =>
      { kty: "RSA", crv: None, algs: ["RS" + hash_bits(hash)], }
    KeyWrap(oaep) =>
      {
        kty: "RSA",
        crv: None,
        algs: [
          if oaep.hash is Sha1 {
            "RSA-OAEP"
          } else {
            "RSA-OAEP-" + hash_bits(oaep.hash)
          },
        ],
      }
  }
}

///|
fn secret_jose_alg(algorithm : SecretAlgorithm) -> String {
  match algorithm {
    Aead(Aes128Gcm) => "A128GCM"
    Aead(Aes256Gcm) => "A256GCM"
    Aead(ChaCha20Poly1305) => "C20P"
    Aead(XChaCha20Poly1305) => "XC20P"
    Cipher(Aes128Ctr) => "A128CTR"
    Cipher(Aes256Ctr) => "A256CTR"
    Cipher(Aes128Cbc) => "A128CBC"
    Cipher(Aes256Cbc) => "A256CBC"
    Mac(HmacSha1) => "HS1"
    Mac(HmacSha256) => "HS256"
    Mac(HmacSha384) => "HS384"
    Mac(HmacSha512) => "HS512"
    KeyWrap(Aes128Kw) => "A128KW"
    KeyWrap(Aes256Kw) => "A256KW"
  }
}

///|
/// Check `kty`, `crv` and `alg` against the expected JOSE parameters.
fn check_jose(
  jwk : JsonWebKey,
  kty : String,
  crv : String?,
  algs : Array[String],
) -> String? {
  if jwk.kty is Some(t) && t != kty {
    return Some("Expected a JWK with kty \{kty}, not \{t}")
  }
  if jwk.crv is Some(c) && Some(c) != crv {
    return Some(
      match crv {
        Some(want) => "Expected a JWK with crv \{want}, not \{c}"
        None => "Expected a JWK without crv, not \{c}"
      },
    )
  }
  if jwk.alg is Some(a) && !algs.contains(a) {
    return Some("Expected a JWK with alg \{algs.join(" or ")}, not \{a}")
  }
  None
}

///|
priv suberror KeyProblem {
  KeyProblem(String)
}

///|
fn jwk_member(
  jwk_value : String?,
  name : String,
  len? : Int32,
) -> Bytes raise KeyProblem {
  guard jwk_value is Some(text) else {
    raise KeyProblem("The JWK must contain \{name}")
  }
  guard base64url_decode(text) is Some(bytes) else {
    raise KeyProblem("The JWK \{name} member is not valid base64url")
  }
  match len {
    Some(n) if bytes.length() != n =>
      raise KeyProblem(
        "The JWK \{name} member must be \{n} bytes, not \{bytes.length()}",
      )
    _ => bytes
  }
}

///|
fn[T] lift(r : Result[T, String]) -> T raise KeyProblem {
  match r {
    Ok(v) => v
    Err(e) => raise KeyProblem(e)
  }
}

///|
/// Decode the key material of a JWK as a key of `kind`.
fn jwk_decode(
  jwk : JsonWebKey,
  kind : KeyKind,
  private : Bool,
) -> (PrivMaterial?, PubMaterial) raise KeyProblem {
  if private && jwk.d is None {
    raise KeyProblem("A private JWK must contain d")
  }
  if !private && jwk.d is Some(_) {
    raise KeyProblem("A public JWK cannot contain d")
  }
  match kind {
    Ed25519 | X25519 => {
      let x = jwk_member(jwk.x, "x", len=32)
      if !private {
        return (
          None,
          if kind == Ed25519 {
            PubMaterial::Ed25519(x)
          } else {
            PubMaterial::X25519(x)
          },
        )
      }
      let d = jwk_member(jwk.d, "d", len=32)
      let m = if kind == Ed25519 {
        ed25519_private_material(d)
      } else {
        x25519_private_material(d)
      }
      match m.public() {
        Ed25519(p) | X25519(p) =>
          if p != x {
            raise KeyProblem("The JWK x member does not match d")
          }
        _ => ()
      }
      (Some(m), m.public())
    }
    Ec(c) => {
      let size = c.coordinate_size()
      let x = jwk_member(jwk.x, "x", len=size)
      let y = jwk_member(jwk.y, "y", len=size)
      let point = bytes_concat([b"\x04", x, y])
      if !private {
        return (
          None,
          lift(ec_public_material(c, point, allow_compressed=false)),
        )
      }
      let d = jwk_member(jwk.d, "d", len=size)
      let m = lift(ec_private_material(c, d, Some(point[:])))
      (Some(m), m.public())
    }
    Rsa => {
      let n = jwk_member(jwk.n, "n")
      let e = jwk_member(jwk.e, "e")
      let public = lift(RsaPublic::new(n, e))
      if !private {
        return (None, Rsa(public))
      }
      let d = jwk_member(jwk.d, "d")
      let p = jwk_member(jwk.p, "p")
      let q = jwk_member(jwk.q, "q")
      let dp = jwk_member(jwk.dp, "dp")
      let dq = jwk_member(jwk.dq, "dq")
      let qi = jwk_member(jwk.qi, "qi")
      let k = lift(RsaPrivate::new(public, d~, p~, q~, dp~, dq~, qinv=qi))
      (Some(Rsa(k)), Rsa(public))
    }
  }
}

///|
fn jwk_encode_public(m : PubMaterial) -> JsonWebKey {
  match m {
    Ed25519(p) =>
      {
        ..JsonWebKey::new(),
        kty: Some("OKP"),
        crv: Some("Ed25519"),
        x: Some(base64url_encode(p)),
      }
    X25519(p) =>
      {
        ..JsonWebKey::new(),
        kty: Some("OKP"),
        crv: Some("X25519"),
        x: Some(base64url_encode(p)),
      }
    Ec(c, point) => {
      let size = c.coordinate_size()
      {
        ..JsonWebKey::new(),
        kty: Some("EC"),
        crv: Some(c.name()),
        x: Some(base64url_encode(point[1:1 + size])),
        y: Some(base64url_encode(point[1 + size:])),
      }
    }
    Rsa(k) =>
      {
        ..JsonWebKey::new(),
        kty: Some("RSA"),
        n: Some(base64url_encode(k.n)),
        e: Some(base64url_encode(k.e)),
      }
  }
}

///|
fn jwk_encode_private(m : PrivMaterial) -> JsonWebKey {
  let public = jwk_encode_public(m.public())
  match m {
    Ed25519(seed, _) => { ..public, d: Some(base64url_encode(seed)), }
    X25519(k, _) => { ..public, d: Some(base64url_encode(k)), }
    Ec(_, d, _) => { ..public, d: Some(base64url_encode(d)), }
    Rsa(k) =>
      {
        ..public,
        d: Some(base64url_encode(k.d)),
        p: Some(base64url_encode(k.p)),
        q: Some(base64url_encode(k.q)),
        dp: Some(base64url_encode(k.dp)),
        dq: Some(base64url_encode(k.dq)),
        qi: Some(base64url_encode(k.qinv)),
      }
  }
}

///|
/// Any asymmetric algorithm whose keys `KeyFormat` reads and writes (Effect
/// `KeyFormat.AsymmetricAlgorithm`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum AsymmetricAlgorithm {
  Signature(SignatureAlgorithm)
  KeyAgreement(KeyAgreementAlgorithm)
  KeyWrap(RsaOaep)
}

///|
/// Effect name of the wrapped algorithm.
pub fn AsymmetricAlgorithm::name(self : AsymmetricAlgorithm) -> String {
  match self {
    Signature(a) => a.name()
    KeyAgreement(a) => a.name()
    KeyWrap(a) => a.name()
  }
}

///|
fn AsymmetricAlgorithm::kind(self : AsymmetricAlgorithm) -> KeyKind {
  match self {
    Signature(a) => a.kind()
    KeyAgreement(a) => a.kind()
    KeyWrap(_) => Rsa
  }
}

///|
pub impl Show for AsymmetricAlgorithm with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend AsymmetricAlgorithm with Show::{output, to_string}

///|
/// Any public key (Effect `KeyFormat.PublicKey`).
pub(all) enum PublicKey {
  Signature(SignaturePublicKey)
  KeyAgreement(KeyAgreementPublicKey)
  KeyWrap(KeyWrapPublicKey)
}

///|
/// Any private key (Effect `KeyFormat.PrivateKey`).
pub(all) enum PrivateKey {
  Signature(SignaturePrivateKey)
  KeyAgreement(KeyAgreementPrivateKey)
  KeyWrap(KeyWrapPrivateKey)
}

///|
/// Any key `KeyFormat` can write (Effect `KeyFormat.Key`).
pub(all) enum Key {
  Public(PublicKey)
  Private(PrivateKey)
  Secret(SecretKey)
}

///|
/// The algorithm of this key.
pub fn PublicKey::algorithm(self : PublicKey) -> AsymmetricAlgorithm {
  match self {
    Signature(k) => Signature(k.algorithm)
    KeyAgreement(k) => KeyAgreement(k.algorithm)
    KeyWrap(k) => KeyWrap(k.algorithm)
  }
}

///|
/// The algorithm of this key.
pub fn PrivateKey::algorithm(self : PrivateKey) -> AsymmetricAlgorithm {
  match self {
    Signature(k) => Signature(k.algorithm)
    KeyAgreement(k) => KeyAgreement(k.algorithm)
    KeyWrap(k) => KeyWrap(k.algorithm)
  }
}

///|
fn PublicKey::material(self : PublicKey) -> PubMaterial {
  match self {
    Signature(k) => k.material
    KeyAgreement(k) => k.material
    KeyWrap(k) => Rsa(k.key)
  }
}

///|
fn PrivateKey::material(self : PrivateKey) -> PrivMaterial {
  match self {
    Signature(k) => k.material
    KeyAgreement(k) => k.material
    KeyWrap(k) => Rsa(k.key)
  }
}

///|
pub impl Show for PublicKey with fn output(self, logger) {
  match self {
    Signature(k) => Show::output(k, logger)
    KeyAgreement(k) => Show::output(k, logger)
    KeyWrap(k) => Show::output(k, logger)
  }
}

///|
pub extend PublicKey with Show::{output, to_string}

///|
pub impl Show for PrivateKey with fn output(self, logger) {
  match self {
    Signature(k) => Show::output(k, logger)
    KeyAgreement(k) => Show::output(k, logger)
    KeyWrap(k) => Show::output(k, logger)
  }
}

///|
pub extend PrivateKey with Show::{output, to_string}

///|
/// A key `KeyFormat::encode` accepts: every family key type and the `PublicKey`,
/// `PrivateKey`, `SecretKey` and `Key` unions.
pub trait EncodableKey {
  fn to_key(Self) -> Key
}

///|
pub impl EncodableKey for Key with fn to_key(self) {
  self
}

///|
pub impl EncodableKey for PublicKey with fn to_key(self) {
  Public(self)
}

///|
pub impl EncodableKey for PrivateKey with fn to_key(self) {
  Private(self)
}

///|
pub impl EncodableKey for SecretKey with fn to_key(self) {
  Secret(self)
}

///|
pub impl EncodableKey for SignaturePublicKey with fn to_key(self) {
  Public(Signature(self))
}

///|
pub impl EncodableKey for SignaturePrivateKey with fn to_key(self) {
  Private(Signature(self))
}

///|
pub impl EncodableKey for KeyAgreementPublicKey with fn to_key(self) {
  Public(KeyAgreement(self))
}

///|
pub impl EncodableKey for KeyAgreementPrivateKey with fn to_key(self) {
  Private(KeyAgreement(self))
}

///|
pub impl EncodableKey for KeyWrapPublicKey with fn to_key(self) {
  Public(KeyWrap(self))
}

///|
pub impl EncodableKey for KeyWrapPrivateKey with fn to_key(self) {
  Private(KeyWrap(self))
}

///|
pub impl EncodableKey for AeadKey with fn to_key(self) {
  Secret(Aead(self))
}

///|
pub impl EncodableKey for CipherKey with fn to_key(self) {
  Secret(Cipher(self))
}

///|
pub impl EncodableKey for MacKey with fn to_key(self) {
  Secret(Mac(self))
}

///|
pub impl EncodableKey for KeyWrapKey with fn to_key(self) {
  Secret(KeyWrap(self))
}

///|
priv enum FormatKind {
  Spki
  Pkcs8
  Pkcs1
  Sec1
  Jwk
}

///|
fn FormatKind::label(self : FormatKind) -> String {
  match self {
    Spki => "PUBLIC KEY"
    Pkcs8 => "PRIVATE KEY"
    Pkcs1 => "RSA PRIVATE KEY"
    Sec1 => "EC PRIVATE KEY"
    Jwk => "JWK"
  }
}

///|
fn FormatKind::name(self : FormatKind) -> String {
  match self {
    Spki => "SPKI"
    Pkcs8 => "PKCS#8"
    Pkcs1 => "PKCS#1"
    Sec1 => "SEC1"
    Jwk => "JWK"
  }
}

///|
priv enum KeyInput {
  Der(Bytes)
  Jwk(JsonWebKey)
}

///|
/// A key format whose encoded data has type `D` (Effect `KeyFormat.Format`):
/// `Bytes` for DER (`spki`, `pkcs8`, `pkcs1`, `sec1`), `String` for their `pem`
/// forms, and `JsonWebKey` for `jwk`.
pub struct KeyFormat[D] {
  priv kind : FormatKind
  priv pem : Bool
  priv read : (D) -> Result[KeyInput, String]
  priv write : (Key) -> @Concurrent.Outcome[D, CryptoError]
}

///|
fn KeyFormat::der(kind : FormatKind) -> KeyFormat[Bytes] {
  {
    kind,
    pem: false,
    read: d => Ok(Der(d)),
    write: key => encode_der(kind, key),
  }
}

///|
/// SubjectPublicKeyInfo DER (RFC 5280), for public keys (Effect `KeyFormat.spki`).
/// Decoding accepts compressed EC points.
pub fn KeyFormat::spki() -> KeyFormat[Bytes] {
  KeyFormat::der(Spki)
}

///|
/// PKCS#8 PrivateKeyInfo DER (RFC 5208), for private keys (Effect
/// `KeyFormat.pkcs8`).
pub fn KeyFormat::pkcs8() -> KeyFormat[Bytes] {
  KeyFormat::der(Pkcs8)
}

///|
/// PKCS#1 RSAPrivateKey DER (RFC 8017), read only (Effect `KeyFormat.pkcs1`).
pub fn KeyFormat::pkcs1() -> KeyFormat[Bytes] {
  KeyFormat::der(Pkcs1)
}

///|
/// SEC1 ECPrivateKey DER (RFC 5915), read only (Effect `KeyFormat.sec1`). Curve
/// parameters, when present, must match the algorithm's curve.
pub fn KeyFormat::sec1() -> KeyFormat[Bytes] {
  KeyFormat::der(Sec1)
}

///|
/// JSON Web Key (RFC 7517) for every role (Effect `KeyFormat.jwk`). `kty`, `crv`
/// and `alg` must match the algorithm when present; written JWKs contain only
/// `kty`, `crv` and the key material.
pub fn KeyFormat::jwk() -> KeyFormat[JsonWebKey] {
  {
    kind: Jwk,
    pem: false,
    read: j => Ok(Jwk(j)),
    write: key => encode_jwk(key),
  }
}

///|
/// PEM (RFC 7468) text over a DER format (Effect `KeyFormat.pem`). Reading accepts
/// exactly one block labelled `PUBLIC KEY`, `PRIVATE KEY`, `RSA PRIVATE KEY` or
/// `EC PRIVATE KEY` to match the format; writing uses 64-column lines.
pub fn KeyFormat::pem(self : KeyFormat[Bytes]) -> KeyFormat[String] {
  let label = self.kind.label()
  let inner = self
  {
    kind: self.kind,
    pem: true,
    read: text => pem_decode(label, text).map(d => KeyInput::Der(d)),
    write: key => (inner.write)(key).map(der => pem_encode(label, der)),
  }
}

///|
/// The format's name: `"SPKI"`, `"PKCS#8"`, `"PKCS#1"`, `"SEC1"` or `"JWK"`, with
/// a `"PEM "` prefix for PEM forms.
pub fn[D] KeyFormat::name(self : KeyFormat[D]) -> String {
  (if self.pem { "PEM " } else { "" }) + self.kind.name()
}

///|
fn encode_der(
  kind : FormatKind,
  key : Key,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  match (kind, key) {
    (Spki, Public(k)) => Success(spki_encode(k.material()))
    (Pkcs8, Private(k)) => Success(pkcs8_encode(k.material()))
    (Pkcs1, _) | (Sec1, _) =>
      invalid_key(
        "KeyFormat",
        "encode",
        "\{kind.name()} keys cannot be written",
      )
    (_, Secret(_)) =>
      invalid_key("KeyFormat", "encode", "Secret keys are only written as JWK")
    (Spki, _) =>
      invalid_key("KeyFormat", "encode", "SPKI holds public keys only")
    _ => invalid_key("KeyFormat", "encode", "PKCS#8 holds private keys only")
  }
}

///|
fn encode_jwk(key : Key) -> @Concurrent.Outcome[JsonWebKey, CryptoError] {
  match key {
    Public(k) => Success(jwk_encode_public(k.material()))
    Private(k) => Success(jwk_encode_private(k.material()))
    Secret(k) =>
      Success({
        ..JsonWebKey::new(),
        kty: Some("oct"),
        k: Some(base64url_encode(k.to_bytes())),
      })
  }
}

///|
/// Read `data` as a public key of `algorithm` (Effect `KeyFormat.decodePublic`).
/// The format must hold public keys: `spki`, `jwk` or `pem(spki)`. Malformed data,
/// a key of another algorithm or curve, or a JWK with `d` fails with `InvalidKey`.
pub fn[D] KeyFormat::decode_public(
  self : KeyFormat[D],
  algorithm : AsymmetricAlgorithm,
  data : D,
) -> @Concurrent.Outcome[PublicKey, CryptoError] {
  let op = "decodePublic"
  let kind = algorithm.kind()
  let input = match (self.read)(data) {
    Ok(i) => i
    Err(e) => return invalid_key("KeyFormat", op, e)
  }
  let material : PubMaterial = match (self.kind, input) {
    (Spki, Der(der)) =>
      match spki_decode(der, kind) {
        Ok(m) => m
        Err(reason) => return crypto_fail("KeyFormat", op, reason)
      }
    (Jwk, Jwk(jwk)) => {
      let jose = algorithm.jose()
      if check_jose(jwk, jose.kty, jose.crv, jose.algs) is Some(e) {
        return invalid_key("KeyFormat", op, e)
      }
      jwk_decode(jwk, kind, false).1 catch {
        KeyProblem(e) => return invalid_key("KeyFormat", op, e)
      }
    }
    _ =>
      return invalid_key(
        "KeyFormat",
        op,
        "\{self.kind.name()} does not hold public keys",
      )
  }
  Success(public_key_of_material(algorithm, material))
}

///|
fn public_key_of_material(
  algorithm : AsymmetricAlgorithm,
  material : PubMaterial,
) -> PublicKey {
  let bits = match material {
    Rsa(k) => k.bits
    _ => 0
  }
  match (algorithm, material) {
    (Signature(a), m) =>
      Signature({ algorithm: a.with_bits(bits), material: m, })
    (KeyAgreement(a), m) => KeyAgreement({ algorithm: a, material: m, })
    (KeyWrap(a), Rsa(k)) =>
      KeyWrap({ algorithm: { ..a, modulus_length: bits, }, key: k, })
    (KeyWrap(_), _) => abort("RSA-OAEP keys always hold RSA material")
  }
}

///|
/// Read `data` as a private key of `algorithm` (Effect `KeyFormat.decodePrivate`).
/// The format must hold private keys: `pkcs8`, `jwk`, `pkcs1` (RSA), `sec1` (EC) or
/// their PEM forms. Malformed data, a key of another algorithm or curve, a JWK
/// without `d`, or inconsistent key parts (an RSA factorisation, an embedded public
/// key or JWK `x` / `y` that does not match) fail with `InvalidKey`. Multi-prime RSA
/// keys fail with `Unsupported`.
pub fn[D] KeyFormat::decode_private(
  self : KeyFormat[D],
  algorithm : AsymmetricAlgorithm,
  data : D,
) -> @Concurrent.Outcome[PrivateKey, CryptoError] {
  let op = "decodePrivate"
  let kind = algorithm.kind()
  let input = match (self.read)(data) {
    Ok(i) => i
    Err(e) => return invalid_key("KeyFormat", op, e)
  }
  let decoded : Result[PrivMaterial, CryptoErrorReason] = match
    (self.kind, input) {
    (Pkcs8, Der(der)) => pkcs8_decode(der, kind)
    (Pkcs1, Der(der)) =>
      if kind == Rsa {
        rsa_private_parse(der)
      } else {
        Err(InvalidKey(description="PKCS#1 holds RSA private keys only"))
      }
    (Sec1, Der(der)) =>
      match kind {
        Ec(c) => sec1_parse(der, c)
        _ => Err(InvalidKey(description="SEC1 holds EC private keys only"))
      }
    (Jwk, Jwk(jwk)) => {
      let jose = algorithm.jose()
      match check_jose(jwk, jose.kty, jose.crv, jose.algs) {
        Some(e) => Err(InvalidKey(description=e))
        None =>
          try jwk_decode(jwk, kind, true) catch {
            KeyProblem(e) => Err(InvalidKey(description=e))
          } noraise {
            (Some(m), _) => Ok(m)
            (None, _) =>
              Err(InvalidKey(description="A private JWK must contain d"))
          }
      }
    }
    _ =>
      Err(
        InvalidKey(description="\{self.kind.name()} does not hold private keys"),
      )
  }
  match decoded {
    Err(reason) => crypto_fail("KeyFormat", op, reason)
    Ok(material) => {
      let bits = match material {
        Rsa(k) => k.public.bits
        _ => 0
      }
      Success(
        match (algorithm, material) {
          (Signature(a), m) =>
            Signature({ algorithm: a.with_bits(bits), material: m, })
          (KeyAgreement(a), m) => KeyAgreement({ algorithm: a, material: m, })
          (KeyWrap(a), Rsa(k)) =>
            KeyWrap({ algorithm: { ..a, modulus_length: bits, }, key: k, })
          (KeyWrap(_), _) => abort("RSA-OAEP keys always hold RSA material")
        },
      )
    }
  }
}

///|
/// Read a secret key of `algorithm` from a JWK (Effect `KeyFormat.decodeSecret`).
/// `kty` must be `oct` and `alg` must match the algorithm when present; the key
/// bytes go through the family's raw constructor, so a wrong length fails with
/// `InvalidKey`. Other formats fail with `InvalidKey`.
pub fn[D] KeyFormat::decode_secret(
  self : KeyFormat[D],
  algorithm : SecretAlgorithm,
  data : D,
) -> @Concurrent.Outcome[SecretKey, CryptoError] {
  let op = "decodeSecret"
  let input = match (self.read)(data) {
    Ok(i) => i
    Err(e) => return invalid_key("KeyFormat", op, e)
  }
  guard input is Jwk(jwk) else {
    return invalid_key("KeyFormat", op, "Secret keys are only read from JWK")
  }
  if check_jose(jwk, "oct", None, [secret_jose_alg(algorithm)]) is Some(e) {
    return invalid_key("KeyFormat", op, e)
  }
  guard jwk.k is Some(text) else {
    return invalid_key("KeyFormat", op, "A secret JWK must contain k")
  }
  guard base64url_decode(text) is Some(bytes) else {
    return invalid_key(
      "KeyFormat", op, "The JWK k member is not valid base64url",
    )
  }
  match algorithm.import_key(bytes) {
    Failure(e) => crypto_fail("KeyFormat", op, e.reason())
    other => other
  }
}

///|
/// Write `key` in this format (Effect `KeyFormat.encode`): `spki` for public keys,
/// `pkcs8` for private keys, `jwk` for every role, and the PEM forms of SPKI and
/// PKCS#8. PKCS#1 and SEC1 cannot be written, and a role the format does not hold
/// fails with `InvalidKey`.
pub fn[D, K : EncodableKey] KeyFormat::encode(
  self : KeyFormat[D],
  key : K,
) -> @Concurrent.Outcome[D, CryptoError] {
  (self.write)(key.to_key())
}
