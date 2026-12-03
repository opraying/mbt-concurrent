/// - **Overlay**: builder-values — Effect-v4 `Jwe`: compact JSON Web Encryption (RFC 7516) with `dir`, AES Key Wrap, AES-GCM key wrap and PBES2 key management, and A128GCM / A256GCM / A128CBC-HS256 / A256CBC-HS512 content encryption.

///|
/// A JWE protected header (Effect `Jwe.ProtectedHeader`). It is authenticated only
/// after decryption succeeds.
pub struct JweProtectedHeader {
  alg : JweKeyAlgorithm
  enc : JweEncryption
  kid : String?
  typ : String?
  cty : String?
  crit : Array[String]
  members : Map[String, Json]
}

///|
/// A parameter of the header by name.
pub fn JweProtectedHeader::get(
  self : JweProtectedHeader,
  name : String,
) -> Json? {
  self.members.get(name)
}

///|
/// The protected header, plaintext and key of a decrypted JWE (Effect
/// `Jwe.Decrypted`).
pub struct JweDecrypted {
  protected_header : JweProtectedHeader
  plaintext : Bytes
  key : JweKey
}

///|
/// PBES2 iteration count used by `Jwe::encrypt` unless `pbes2_count` is given.
pub let default_pbes2_count : Int32 = 10_000

///|
/// Largest PBES2 iteration count `Jwe::decrypt` accepts unless `max_pbes2_count`
/// is given; it bounds the work an attacker-chosen `p2c` can cause.
pub let default_max_pbes2_count : Int32 = 10_000

///|
/// The fewest PBES2 iterations `Jwe::encrypt` uses (RFC 7518 section 4.8.1.2).
let min_pbes2_count : Int32 = 1000

///|
fn random_bytes(
  random : @Crypto.SecureRandom,
  n : Int32,
) -> Bytes raise JoseError {
  crypto_get("Could not generate random bytes", random.random_bytes(n))
}

///|
/// The HMAC tag of A128CBC-HS256 / A256CBC-HS512 (RFC 7518 section 5.2.2.1),
/// truncated to half the content key.
fn cbc_hmac_tag(
  enc : JweEncryption,
  mac_key : BytesView,
  aad : BytesView,
  iv : BytesView,
  ciphertext : BytesView,
) -> Bytes raise JoseError {
  let mac : @Crypto.MacAlgorithm = if enc == A128CbcHs256 {
    HmacSha256
  } else {
    HmacSha512
  }
  let key = crypto_get(
    "Could not use the content key",
    @Crypto.Mac::key(mac, mac_key),
  )
  let al = be64(aad.length().to_int64() * 8L)
  let full = @Crypto.Mac::make(no_random()).sign(
    key,
    bytes_concat([aad, iv, ciphertext, al[:]]),
  )
  full[0:enc.tag_length()].to_owned()
}

///|
fn cbc_algorithm(enc : JweEncryption) -> @Crypto.CipherAlgorithm {
  if enc == A128CbcHs256 {
    Aes128Cbc
  } else {
    Aes256Cbc
  }
}

///|
fn gcm_algorithm(enc : JweEncryption) -> @Crypto.AeadAlgorithm {
  if enc == A128GCM {
    Aes128Gcm
  } else {
    Aes256Gcm
  }
}

///|
/// Encrypts with the content-encryption algorithm; returns ciphertext and tag.
fn content_encrypt(
  enc : JweEncryption,
  cek : Bytes,
  iv : Bytes,
  plaintext : BytesView,
  aad : BytesView,
) -> (Bytes, Bytes) raise JoseError {
  match enc {
    A128GCM | A256GCM => {
      let key = crypto_get(
        "Could not use the content key",
        @Crypto.Aead::key(gcm_algorithm(enc), cek),
      )
      let boxed = crypto_get(
        "Could not encrypt with the key",
        @Crypto.Aead::make(no_random()).encrypt(key, plaintext, nonce=iv, aad~),
      )
      let n = boxed.length() - 16
      (boxed[0:n].to_owned(), boxed[n:].to_owned())
    }
    A128CbcHs256 | A256CbcHs512 => {
      let half = cek.length() / 2
      let key = crypto_get(
        "Could not use the content key",
        @Crypto.Cipher::key(cbc_algorithm(enc), cek[half:]),
      )
      let ciphertext = crypto_get(
        "Could not encrypt with the key",
        @Crypto.Cipher::make(no_random()).encrypt(key, plaintext, iv~),
      )
      (ciphertext, cbc_hmac_tag(enc, cek[0:half], aad, iv, ciphertext))
    }
  }
}

///|
/// Authenticates and decrypts. Every authentication or padding failure is the same
/// `DecryptionFailed`.
fn content_decrypt(
  enc : JweEncryption,
  cek : Bytes,
  iv : BytesView,
  ciphertext : BytesView,
  tag : BytesView,
  aad : BytesView,
) -> Bytes raise JoseError {
  match enc {
    A128GCM | A256GCM => {
      let key = crypto_get(
        "Could not use the content key",
        @Crypto.Aead::key(gcm_algorithm(enc), cek),
      )
      match
        @Crypto.Aead::make(no_random()).decrypt(
          key,
          bytes_concat([ciphertext, tag]),
          nonce=iv,
          aad~,
        ) {
        Success(plaintext) => plaintext
        _ => raise_reason(DecryptionFailed)
      }
    }
    A128CbcHs256 | A256CbcHs512 => {
      let half = cek.length() / 2
      let expected = cbc_hmac_tag(enc, cek[0:half], aad, iv, ciphertext)
      // Encrypt-then-MAC: the tag is checked, in constant time, before any
      // padding is looked at, so padding errors are no oracle.
      if !@Crypto.Mac::timing_safe_equal(expected, tag) {
        raise_reason(DecryptionFailed)
      }
      let key = crypto_get(
        "Could not use the content key",
        @Crypto.Cipher::key(cbc_algorithm(enc), cek[half:]),
      )
      match @Crypto.Cipher::make(no_random()).decrypt(key, ciphertext, iv~) {
        Success(plaintext) => plaintext
        _ => raise_reason(DecryptionFailed)
      }
    }
  }
}

///|
/// The PBES2 hash and AES-KW algorithm (RFC 7518 section 4.8).
fn pbes2_parts(
  algorithm : JweKeyAlgorithm,
) -> (@Crypto.DigestAlgorithm, @Crypto.KeyWrapAlgorithm) {
  if algorithm == Pbes2Hs256A128KW {
    (Sha256, Aes128Kw)
  } else {
    (Sha512, Aes256Kw)
  }
}

///|
/// Derives the PBES2 key-encryption key: PBKDF2 over the password with salt
/// `UTF8(alg) || 0x00 || p2s`.
fn pbes2_kek(
  algorithm : JweKeyAlgorithm,
  password : Bytes,
  salt_input : BytesView,
  count : Int32,
) -> @Crypto.KeyWrapKey raise JoseError {
  let (hash, kw) = pbes2_parts(algorithm)
  let salt = bytes_concat([utf8(algorithm.name())[:], b"\x00"[:], salt_input])
  let derived = crypto_get(
    "Could not derive the PBES2 key",
    @Crypto.Kdf::make().derive_key(
      Pbkdf2(hash~, iterations=count),
      password,
      salt~,
      length=kw.key_length(),
    ),
  )
  crypto_get(
    "Could not derive the PBES2 key",
    @Crypto.KeyWrap::key(kw, derived),
  )
}

///|
/// AES-KW wraps a content key of any supported length.
fn aes_kw_wrap(kek : @Crypto.KeyWrapKey, cek : Bytes) -> Bytes raise JoseError {
  let as_key = crypto_get(
    "Could not wrap the key",
    @Crypto.Mac::key(HmacSha256, cek),
  )
  crypto_get(
    "Could not wrap the key",
    @Crypto.KeyWrap::make(no_random()).wrap(kek, Mac(as_key)),
  )
}

///|
fn aes_kw_unwrap(
  kek : @Crypto.KeyWrapKey,
  wrapped : BytesView,
) -> Bytes raise JoseError {
  match
    @Crypto.KeyWrap::make(no_random()).unwrap(kek, Mac(HmacSha256), wrapped) {
    Success(key) => key.to_bytes()
    _ => raise_reason(DecryptionFailed)
  }
}

///|
/// A content key and how it is conveyed.
priv struct WrappedKey {
  cek : Bytes
  encrypted_key : Bytes
  params : Array[(String, Json)]
}

///|
fn wrap_cek(
  key : JweKey,
  enc : JweEncryption,
  random : @Crypto.SecureRandom,
  pbes2_count : Int32,
) -> WrappedKey raise JoseError {
  match key.material {
    Direct(bytes) => { cek: bytes, encrypted_key: b"", params: [], }
    AesKw(kek) => {
      let cek = random_bytes(random, enc.cek_length())
      { cek, encrypted_key: aes_kw_wrap(kek, cek), params: [], }
    }
    AesGcmKw(kek) => {
      let cek = random_bytes(random, enc.cek_length())
      let iv = random_bytes(random, 12)
      let boxed = crypto_get(
        "Could not wrap the key",
        @Crypto.Aead::make(no_random()).encrypt(kek, cek, nonce=iv),
      )
      let n = boxed.length() - 16
      {
        cek,
        encrypted_key: boxed[0:n].to_owned(),
        params: [
          ("iv", Json::string(b64u(iv))),
          ("tag", Json::string(b64u(boxed[n:]))),
        ],
      }
    }
    Password(password) => {
      let cek = random_bytes(random, enc.cek_length())
      let salt_input = random_bytes(random, 16)
      let kek = pbes2_kek(key.algorithm, password, salt_input, pbes2_count)
      {
        cek,
        encrypted_key: aes_kw_wrap(kek, cek),
        params: [
          ("p2c", Json::number(pbes2_count.to_double())),
          ("p2s", Json::string(b64u(salt_input))),
        ],
      }
    }
    OaepPublic(public) | OaepPrivate(_, public) => {
      let cek = random_bytes(random, enc.cek_length())
      let as_key = crypto_get(
        "Could not wrap the key",
        @Crypto.Mac::key(HmacSha256, cek),
      )
      let encrypted_key = crypto_get(
        "Could not wrap the key",
        @Crypto.KeyWrap::make(random).wrap(public, Mac(as_key)),
      )
      { cek, encrypted_key, params: [], }
    }
    AgreementPublic(public) | AgreementPrivate(_, public) => {
      let pair = @Crypto.KeyAgreement::make(random).generate_key_pair(
        public.algorithm(),
      )
      let z = crypto_get(
        "Could not derive the ECDH-ES key",
        @Crypto.KeyAgreement::make(no_random()).derive_shared_secret(
          pair.private_key,
          public,
        ),
      )
      let epk = encode_jwk(pair.public_key)
      let epk_members : Map[String, Json] = Map([])
      for
        entry in [
          ("kty", epk.kty),
          ("crv", epk.crv),
          ("x", epk.x),
          ("y", epk.y),
        ] {
        if entry.1 is Some(v) {
          epk_members[entry.0] = Json::string(v)
        }
      }
      let params = [("epk", Json::object(epk_members))]
      let derived = ecdh_key_bytes(key.algorithm, enc, z, b"", b"")
      match key.algorithm {
        EcdhEs => { cek: derived, encrypted_key: b"", params, }
        _ => {
          let cek = random_bytes(random, enc.cek_length())
          let kek = ecdh_kek(key.algorithm, derived)
          { cek, encrypted_key: aes_kw_wrap(kek, cek), params, }
        }
      }
    }
  }
}

///|
/// The AES-KW key of ECDH-ES+A128KW / +A256KW.
fn ecdh_kek(
  algorithm : JweKeyAlgorithm,
  derived : Bytes,
) -> @Crypto.KeyWrapKey raise JoseError {
  let kw : @Crypto.KeyWrapAlgorithm = if algorithm == EcdhEsA128KW {
    Aes128Kw
  } else {
    Aes256Kw
  }
  crypto_get(
    "Could not derive the ECDH-ES key",
    @Crypto.KeyWrap::key(kw, derived),
  )
}

///|
/// A base64url header parameter of exactly `length` bytes (or at least
/// `min_length`).
fn header_bytes(
  header : JweProtectedHeader,
  name : String,
  length? : Int32,
  min_length? : Int32,
) -> Bytes raise JoseError {
  guard header.members.get(name) is Some(String(text)) &&
    decode_segment(text) is Some(bytes) else {
    invalid_token("The \{name} header parameter is missing or not base64url")
  }
  match (length, min_length) {
    (Some(n), _) if bytes.length() != n =>
      invalid_token("The \{name} header parameter has the wrong length")
    (_, Some(n)) if bytes.length() < n =>
      invalid_token("The \{name} header parameter is too short")
    _ => bytes
  }
}

///|
fn unwrap_cek(
  key : JweKey,
  header : JweProtectedHeader,
  encrypted_key : Bytes,
  max_pbes2_count : Int32,
) -> Bytes raise JoseError {
  let cek = match key.material {
    Direct(bytes) => bytes
    AesKw(kek) => aes_kw_unwrap(kek, encrypted_key)
    AesGcmKw(kek) => {
      let iv = header_bytes(header, "iv", length=12)
      let tag = header_bytes(header, "tag", length=16)
      match
        @Crypto.Aead::make(no_random()).decrypt(
          kek,
          bytes_concat([encrypted_key, tag]),
          nonce=iv,
        ) {
        Success(cek) => cek
        _ => raise_reason(DecryptionFailed)
      }
    }
    Password(password) => {
      let salt_input = header_bytes(header, "p2s", min_length=8)
      let count = match header.members.get("p2c") {
        Some(Number(n, ..)) if n >= 1.0 &&
          n <= max_pbes2_count.to_double() &&
          n == n.floor() => n.to_int()
        Some(Number(_, ..)) =>
          invalid_token(
            "The p2c header parameter must be an integer from 1 to \{max_pbes2_count}",
          )
        _ => invalid_token("The p2c header parameter is missing")
      }
      aes_kw_unwrap(
        pbes2_kek(key.algorithm, password, salt_input, count),
        encrypted_key,
      )
    }
    OaepPrivate(private, _) =>
      match
        @Crypto.KeyWrap::make(blinding_random()).unwrap(
          private,
          Mac(HmacSha256),
          encrypted_key,
        ) {
        Success(secret) => secret.to_bytes()
        _ => raise_reason(DecryptionFailed)
      }
    AgreementPrivate(private, public) => {
      let epk = ephemeral_key(header.members, public)
      let apu = optional_header_bytes(header.members, "apu")
      let apv = optional_header_bytes(header.members, "apv")
      let z = shared_secret(private, epk)
      let derived = ecdh_key_bytes(key.algorithm, header.enc, z, apu, apv)
      match key.algorithm {
        EcdhEs => {
          if encrypted_key.length() != 0 {
            invalid_token("ECDH-ES tokens must have an empty encrypted key")
          }
          derived
        }
        _ => aes_kw_unwrap(ecdh_kek(key.algorithm, derived), encrypted_key)
      }
    }
    OaepPublic(_) | AgreementPublic(_) =>
      invalid_key("A public key cannot decrypt")
  }
  if cek.length() != header.enc.cek_length() {
    raise_reason(DecryptionFailed)
  }
  cek
}

///|
/// Encrypts `plaintext` as a compact JWE (Effect `Jwe.encrypt`): a random content
/// key (or the key itself for `dir`) and a random IV from `random`. The token is
/// redacted.
///
/// `encryption` defaults to the key's, or A256GCM; a `dir` key, or a key imported
/// with an `encryption`, cannot use another. PBES2 uses `pbes2_count`
/// iterations (default `default_pbes2_count`, at least 1000) and a 16-byte salt.
/// Fails with `InvalidArgument` when `header` sets a parameter the operation
/// controls (`alg`, `enc`, `zip`, `iv`, `tag`, `p2s`, `p2c`, ...).
pub fn Jwe::encrypt(
  plaintext : BytesView,
  key : JweKey,
  random~ : @Crypto.SecureRandom,
  encryption? : JweEncryption,
  header? : JoseHeader,
  pbes2_count~ : Int32 = default_pbes2_count,
) -> @Concurrent.Outcome[@Config.Redacted[String], JoseError] {
  run_jose(() => {
    redact_token(
      encrypt_compact(plaintext, key, random, encryption, header, pbes2_count),
    )
  })
}

///|
fn encrypt_compact(
  plaintext : BytesView,
  key : JweKey,
  random : @Crypto.SecureRandom,
  encryption : JweEncryption?,
  header : JoseHeader?,
  pbes2_count : Int32,
) -> String raise JoseError {
  let enc = match (encryption, key.encryption) {
    (Some(requested), Some(bound)) if requested != bound =>
      invalid_argument("The key is bound to \{bound.name()}")
    (Some(e), _) | (None, Some(e)) => e
    (None, None) => A256GCM
  }
  if pbes2_count < min_pbes2_count {
    invalid_argument("pbes2_count must be at least \{min_pbes2_count}")
  }
  let wrapped = wrap_cek(key, enc, random, pbes2_count)
  let (protected_segment, _) = encode_header(
    [
      ("alg", Json::string(key.algorithm.name())),
      ("enc", Json::string(enc.name())),
    ],
    key.kid,
    header,
    jwe_reserved,
    wrapped.params,
  )
  let iv = random_bytes(random, enc.iv_length())
  let (ciphertext, tag) = content_encrypt(
    enc,
    wrapped.cek,
    iv,
    plaintext,
    utf8(protected_segment),
  )
  [
    protected_segment,
    b64u(wrapped.encrypted_key),
    b64u(iv),
    b64u(ciphertext),
    b64u(tag),
  ].join(".")
}

///|
/// A parsed compact JWE.
priv struct ParsedJwe {
  header : JweProtectedHeader
  header_segment : String
  encrypted_key : Bytes
  iv : Bytes
  ciphertext : Bytes
  tag : Bytes
}

///|
fn parse_jwe(
  token : String,
  critical : ArrayView[String],
  max_length : Int32,
) -> ParsedJwe raise JoseError {
  let parts = split_compact(token, 5, max_length)
  let map = decode_header_object(parts[0])
  if map.contains("zip") {
    invalid_token("The zip header parameter is not supported")
  }
  let crit = check_received_crit(map, critical)
  guard map.get("alg") is Some(String(alg_name)) &&
    map.get("enc") is Some(String(enc_name)) else {
    invalid_token("The protected header needs alg and enc parameters")
  }
  guard JweKeyAlgorithm::from_name(alg_name) is Some(alg) else {
    invalid_token("The \{alg_name} algorithm is not supported")
  }
  guard JweEncryption::from_name(enc_name) is Some(enc) else {
    invalid_token("The \{enc_name} encryption is not supported")
  }
  let (kid, typ, cty) = header_strings(map)
  guard decode_segment(parts[1]) is Some(encrypted_key) &&
    decode_segment(parts[2]) is Some(iv) &&
    decode_segment(parts[3]) is Some(ciphertext) &&
    decode_segment(parts[4]) is Some(tag) &&
    iv.length() == enc.iv_length() &&
    tag.length() == enc.tag_length() else {
    invalid_token("The IV, ciphertext, or tag is malformed")
  }
  if alg == Dir && encrypted_key.length() > 0 {
    invalid_token("A dir token must have an empty encrypted key")
  }
  {
    header: { alg, enc, kid, typ, cty, crit, members: map, },
    header_segment: parts[0],
    encrypted_key,
    iv,
    ciphertext,
    tag,
  }
}

///|
fn decrypt_parsed(
  parsed : ParsedJwe,
  key : JweKey,
  encryptions : ArrayView[JweEncryption],
  max_pbes2_count : Int32,
) -> JweDecrypted raise JoseError {
  let header = parsed.header
  if header.alg != key.algorithm {
    raise_reason(AlgorithmNotAllowed)
  }
  if encryptions.length() > 0 && !encryptions.contains(header.enc) {
    raise_reason(AlgorithmNotAllowed)
  }
  match key.encryption {
    Some(bound) if bound != header.enc => raise_reason(AlgorithmNotAllowed)
    _ => ()
  }
  let cek = unwrap_cek(key, header, parsed.encrypted_key, max_pbes2_count)
  let plaintext = content_decrypt(
    header.enc,
    cek,
    parsed.iv,
    parsed.ciphertext,
    parsed.tag,
    utf8(parsed.header_segment),
  )
  { protected_header: header, plaintext, key, }
}

///|
fn check_pbes2_limit(max_pbes2_count : Int32) -> Unit raise JoseError {
  if max_pbes2_count < 1 {
    invalid_argument("max_pbes2_count must be positive")
  }
}

///|
/// Decrypts a compact JWE and authenticates its protected header (Effect
/// `Jwe.decrypt`).
///
/// The token's `alg` must be the key's algorithm, and its `enc` must be in
/// `encryptions` (any supported one when empty) and match a key bound to one;
/// otherwise `AlgorithmNotAllowed`. Fails with `InvalidToken` for malformed input,
/// an input longer than `max_length`, a `zip` parameter, a `crit` extension
/// missing from `critical`, or a PBES2 `p2c` above `max_pbes2_count`; and with
/// `DecryptionFailed`, whatever the cause, when the key, tag or ciphertext do not
/// authenticate.
pub fn[T : JoseToken] Jwe::decrypt(
  token : T,
  key : JweKey,
  encryptions~ : ArrayView[JweEncryption] = [],
  critical~ : ArrayView[String] = [],
  max_length~ : Int32 = default_max_token_length,
  max_pbes2_count~ : Int32 = default_max_pbes2_count,
) -> @Concurrent.Outcome[JweDecrypted, JoseError] {
  run_jose(() => {
    check_pbes2_limit(max_pbes2_count)
    let parsed = parse_jwe(token.token_text(), critical, max_length)
    decrypt_parsed(parsed, key, encryptions, max_pbes2_count)
  })
}

///|
/// Like `decrypt`, with the key chosen by `resolver` for key rotation (Effect
/// `Jwe.decrypt` with a function). The token's structure and header parameters are
/// checked before the resolver runs, and its failures are returned as they are.
/// The resolver sees an unauthenticated header: use it only for key selection.
pub fn[T : JoseToken] Jwe::decrypt_with(
  token : T,
  resolver : (JweProtectedHeader) -> @Concurrent.Outcome[JweKey, JoseError],
  encryptions~ : ArrayView[JweEncryption] = [],
  critical~ : ArrayView[String] = [],
  max_length~ : Int32 = default_max_token_length,
  max_pbes2_count~ : Int32 = default_max_pbes2_count,
) -> @Concurrent.Outcome[JweDecrypted, JoseError] {
  run_jose(() => {
    check_pbes2_limit(max_pbes2_count)
    let parsed = parse_jwe(token.token_text(), critical, max_length)
    let key = get(resolver(parsed.header))
    decrypt_parsed(parsed, key, encryptions, max_pbes2_count)
  })
}

///|
/// Namespace for JSON Web Encryption operations (Effect `effect/jose/Jwe`).
pub(all) struct Jwe {}
