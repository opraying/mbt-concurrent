///|
let zero_k : String = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

///|
fn seg(text : String) -> String {
  @Encoding.Base64Url::encode(utf8(text))
}

///|
/// An HS256 token over arbitrary header and payload text, signed with zero_k.
fn forge(header : String, payload : String) -> String {
  let input = seg(header) + "." + seg(payload)
  let mac_key = match @Crypto.Mac::key(HmacSha256, b64d(zero_k)) {
    Success(k) => k
    _ => abort("mac key")
  }
  let signature = @Crypto.Mac::make(@Crypto.SecureRandom::deterministic()).sign(
    mac_key,
    utf8(input),
  )
  input + "." + @Encoding.Base64Url::encode(signature)
}

///|
fn zero_key() -> @Jose.JwsKey {
  hmac_key(HS256, zero_k)
}

///|
test "Jws::verify rejects malformed compact tokens with InvalidToken" {
  let key = zero_key()
  let good = forge("{\"alg\":\"HS256\"}", "{}")
  assert_eq(label(@Jose.Jws::verify(good, key)), "ok")
  let parts = good.split(".").map(s => s.to_owned()).collect()
  let cases = [
    ("two segments", parts[0] + "." + parts[1]),
    ("four segments", good + ".x"),
    ("padding", parts[0] + "=." + parts[1] + "." + parts[2]),
    (
      "standard alphabet",
      parts[0] +
      "." +
      parts[1] +
      "." +
      parts[2].replace_all(old="-", new="+") +
      "+",
    ),
    ("non-canonical trailing bits", parts[0] + "." + "e31" + "." + parts[2]),
    ("header not JSON", forge("{\"alg\":", "{}")),
    ("header not an object", forge("[\"HS256\"]", "{}")),
    (
      "duplicate header members",
      forge("{\"alg\":\"HS256\",\"alg\":\"none\"}", "{}"),
    ),
    (
      "deep header",
      forge(
        "{\"alg\":\"HS256\",\"x\":" + "[".repeat(40) + "]".repeat(40) + "}",
        "{}",
      ),
    ),
    ("missing alg", forge("{\"typ\":\"JWT\"}", "{}")),
    ("alg not a string", forge("{\"alg\":256}", "{}")),
    ("unknown alg", forge("{\"alg\":\"HS999\"}", "{}")),
    ("lower-case alg", forge("{\"alg\":\"hs256\"}", "{}")),
    ("b64 parameter", forge("{\"alg\":\"HS256\",\"b64\":false}", "{}")),
    ("kid not a string", forge("{\"alg\":\"HS256\",\"kid\":1}", "{}")),
    ("typ not a string", forge("{\"alg\":\"HS256\",\"typ\":[]}", "{}")),
    (
      "unknown crit",
      forge("{\"alg\":\"HS256\",\"crit\":[\"exp2\"],\"exp2\":1}", "{}"),
    ),
    ("empty crit", forge("{\"alg\":\"HS256\",\"crit\":[]}", "{}")),
    (
      "crit not an array",
      forge("{\"alg\":\"HS256\",\"crit\":\"exp2\",\"exp2\":1}", "{}"),
    ),
    (
      "crit names a registered parameter",
      forge("{\"alg\":\"HS256\",\"crit\":[\"kid\"],\"kid\":\"a\"}", "{}"),
    ),
  ]
  for case in cases {
    let (name, jws) = case
    assert_eq(
      (name, label(@Jose.Jws::verify(jws, key))),
      (name, "fail:InvalidToken"),
    )
  }
}

///|
test "Jws crit: understood extensions must be listed by the caller and present" {
  let key = zero_key()
  let ext = forge("{\"alg\":\"HS256\",\"crit\":[\"exp2\"],\"exp2\":1}", "{}")
  assert_eq(label(@Jose.Jws::verify(ext, key, critical=["exp2"])), "ok")
  let absent = forge("{\"alg\":\"HS256\",\"crit\":[\"exp2\"]}", "{}")
  assert_eq(
    label(@Jose.Jws::verify(absent, key, critical=["exp2"])),
    "fail:InvalidToken",
  )
  let repeated = forge(
    "{\"alg\":\"HS256\",\"crit\":[\"exp2\",\"exp2\"],\"exp2\":1}", "{}",
  )
  assert_eq(
    label(@Jose.Jws::verify(repeated, key, critical=["exp2"])),
    "fail:InvalidToken",
  )
  // a signed crit header round-trips
  let header = @Jose.JoseHeader::make(crit=["exp2"], extra=[
    ("exp2", Json::number(1.0)),
  ])
  let signed = token(@Jose.Jws::sign(b"{}", key, header~))
  assert_eq(label(@Jose.Jws::verify(signed, key)), "fail:InvalidToken")
  let verified = ok(@Jose.Jws::verify(signed, key, critical=["exp2"]))
  assert_eq(verified.protected_header.crit, ["exp2"])
  assert_eq(verified.protected_header.get("exp2"), Some(Json::number(1.0)))
}

///|
test "Jws algorithm confusion and signature failures" {
  let key = zero_key()
  // an HS384 token with an HS256 key, and none with an HMAC key
  let hs384 = token(@Jose.Jws::sign(b"{}", hmac_key(HS384, "A".repeat(64))))
  assert_eq(label(@Jose.Jws::verify(hs384, key)), "fail:AlgorithmNotAllowed")
  let none = token(@Jose.Jws::sign(b"{}", @Jose.JwsKey::unsecured()))
  assert_eq(label(@Jose.Jws::verify(none, key)), "fail:AlgorithmNotAllowed")
  // an asymmetric alg with an HMAC key is never verified as HMAC
  let rs256 = forge("{\"alg\":\"RS256\"}", "{}")
  assert_eq(label(@Jose.Jws::verify(rs256, key)), "fail:AlgorithmNotAllowed")
  // wrong, truncated and empty signatures
  let good = forge("{\"alg\":\"HS256\"}", "{}")
  let other = hmac_key(HS256, "B".repeat(42) + "A")
  assert_eq(
    label(@Jose.Jws::verify(good, other)),
    "fail:SignatureVerificationFailed",
  )
  let cut = good.split(".").map(s => s.to_owned()).collect()
  assert_eq(
    label(
      @Jose.Jws::verify(
        cut[0] + "." + cut[1] + "." + cut[2][0:40].to_owned(),
        key,
      ),
    ),
    "fail:SignatureVerificationFailed",
  )
  assert_eq(
    label(@Jose.Jws::verify(cut[0] + "." + cut[1] + ".", key)),
    "fail:SignatureVerificationFailed",
  )
  // a redacted token verifies the same
  assert_eq(label(@Jose.Jws::verify(@Config.Redacted::make(good), key)), "ok")
}

///|
test "Jws input bounds" {
  let key = zero_key()
  let good = forge("{\"alg\":\"HS256\"}", "{}")
  assert_eq(label(@Jose.Jws::verify(good, key, max_length=good.length())), "ok")
  assert_eq(
    label(@Jose.Jws::verify(good, key, max_length=good.length() - 1)),
    "fail:InvalidToken",
  )
  assert_eq(
    label(@Jose.Jws::verify(good, key, max_length=0)),
    "fail:InvalidArgument",
  )
  let huge = forge("{\"alg\":\"HS256\"}", "\"" + "a".repeat(300_000) + "\"")
  assert_eq(label(@Jose.Jws::verify(huge, key)), "fail:InvalidToken")
}

///|
test "Jws::sign refuses headers that set controlled parameters" {
  let key = zero_key()
  let cases : Array[(String, @Jose.JoseHeader)] = [
    ("alg", @Jose.JoseHeader::make(extra=[("alg", Json::string("none"))])),
    ("b64", @Jose.JoseHeader::make(extra=[("b64", Json::boolean(false))])),
    ("kid in extra", @Jose.JoseHeader::make(extra=[("kid", Json::string("x"))])),
    (
      "duplicate extra",
      @Jose.JoseHeader::make(extra=[("x", Json::null()), ("x", Json::null())]),
    ),
    ("crit without the parameter", @Jose.JoseHeader::make(crit=["exp2"])),
    (
      "crit of a registered name",
      @Jose.JoseHeader::make(crit=["typ"], typ="JWT"),
    ),
    (
      "repeated crit",
      @Jose.JoseHeader::make(crit=["a", "a"], extra=[("a", Json::null())]),
    ),
  ]
  for case in cases {
    let (name, header) = case
    assert_eq(
      (name, label(@Jose.Jws::sign(b"{}", key, header~))),
      (name, "fail:InvalidArgument"),
    )
  }
  // the header kid overrides the key's
  let keyed = hmac_key(HS256, zero_k, kid="key-kid")
  let signed = token(
    @Jose.Jws::sign(
      b"{}",
      keyed,
      header=@Jose.JoseHeader::make(kid="header-kid"),
    ),
  )
  assert_eq(
    ok(@Jose.Jws::verify(signed, keyed)).protected_header.kid,
    Some("header-kid"),
  )
  // tokens are redacted when printed
  let redacted = ok(@Jose.Jws::sign(b"{}", keyed))
  assert_false(redacted.to_string().contains("eyJ"))
  assert_false(keyed.to_string().contains(zero_k))
}

///|
test "Jws JSON serialization rules" {
  let key = zero_key()
  let flattened = token(@Jose.Jws::sign_flattened(b"{}", key))
  assert_eq(label(@Jose.Jws::verify_json(flattened, key)), "ok")
  guard @json.parse(flattened) is Object(doc) else { fail("json") }
  let with_member = (name : String, value : Json) => {
    let copy = doc.copy()
    copy[name] = value
    Json::object(copy).stringify()
  }
  let without = (name : String) => {
    let copy = doc.copy()
    copy.remove(name)
    Json::object(copy).stringify()
  }
  let entry = Json::object(doc.copy())
  let cases = [
    ("detached payload", without("payload")),
    ("payload not base64url", with_member("payload", Json::string("e30="))),
    ("general and flattened", with_member("signatures", Json::array([entry]))),
    ("signatures not an array", with_member("signatures", Json::string("x"))),
    (
      "alg both protected and unprotected",
      with_member("header", object([("alg", Json::string("HS256"))])),
    ),
    (
      "crit unprotected",
      with_member("header", object([("crit", Json::array([]))])),
    ),
    (
      "b64 unprotected",
      with_member("header", object([("b64", Json::boolean(true))])),
    ),
    ("header not an object", with_member("header", Json::array([]))),
    ("no protected header", without("protected")),
    ("signature missing", without("signature")),
    ("not an object", "[]"),
  ]
  for case in cases {
    let (name, text) = case
    assert_eq(
      (name, label(@Jose.Jws::verify_json(text, key))),
      (name, "fail:InvalidToken"),
    )
  }
  // signature counts
  let one = Json::object(
    {
      let copy = doc.copy()
      copy.remove("payload")
      copy
    },
  )
  let general = (n : Int32) => {
    let signatures : Array[Json] = Array::make(n, one)
    object([
      ("payload", doc.get("payload").unwrap()),
      ("signatures", Json::array(signatures)),
    ]).stringify()
  }
  assert_eq(label(@Jose.Jws::verify_json(general(16), key)), "ok")
  assert_eq(
    label(@Jose.Jws::verify_json(general(17), key)),
    "fail:InvalidToken",
  )
  assert_eq(label(@Jose.Jws::verify_json(general(0), key)), "fail:InvalidToken")
  // signers
  assert_eq(label(@Jose.Jws::sign_general(b"{}", [])), "fail:InvalidArgument")
  let signer = @Jose.JwsSigner::make(key)
  assert_eq(
    label(@Jose.Jws::sign_general(b"{}", Array::make(17, signer))),
    "fail:InvalidArgument",
  )
  for name in ["alg", "crit", "b64"] {
    assert_eq(
      (
        name,
        label(
          @Jose.Jws::sign_flattened(b"{}", key, unprotected=[
            (name, Json::string("x")),
          ]),
        ),
      ),
      (name, "fail:InvalidArgument"),
    )
  }
  let keyed = hmac_key(HS256, zero_k, kid="k")
  assert_eq(
    label(
      @Jose.Jws::sign_flattened(b"{}", keyed, unprotected=[
        ("kid", Json::string("k")),
      ]),
    ),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(
      @Jose.Jws::sign_flattened(b"{}", key, unprotected=[
        ("x", Json::null()),
        ("x", Json::null()),
      ]),
    ),
    "fail:InvalidArgument",
  )
}

///|
test "Jwk parsing rejects malformed keys" {
  let cases = [
    "[]", "{}", "{\"kty\":1}", "{\"kty\":\"oct\"}", "{\"kty\":\"oct\",\"k\":\"AA==\"}",
    "{\"kty\":\"oct\",\"k\":\"AQ\",\"k\":\"AQ\"}", "{\"kty\":\"oct\",\"k\":\"AQ\",\"kid\":1}",
    "{\"kty\":\"oct\",\"k\":\"AQ\",\"use\":true}", "{\"kty\":\"oct\",\"k\":\"AQ\",\"alg\":[]}",
    "{\"kty\":\"oct\",\"k\":\"AQ\",\"key_ops\":[\"sign\",\"sign\"]}", "{\"kty\":\"oct\",\"k\":\"AQ\",\"key_ops\":\"sign\"}",
    "{\"kty\":\"RSA\",\"n\":\"AQAB\"}", "{\"kty\":\"RSA\",\"n\":\"AQAB\",\"e\":\"AQAB\",\"d\":\"AQAB\"}",
    "{\"kty\":\"RSA\",\"n\":\"AQAB\",\"e\":\"AQAB\",\"k\":\"AQAB\"}", "{\"kty\":\"RSA\",\"n\":\"AQAB\",\"e\":\"AQAB\",\"d\":\"AQAB\",\"p\":\"AQAB\",\"q\":\"AQAB\",\"dp\":\"AQAB\",\"dq\":\"AQAB\",\"qi\":\"AQAB\",\"oth\":[]}",
    "{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"AQAB\"}", "{\"kty\":\"EC\",\"x\":\"AQAB\",\"y\":\"AQAB\"}",
    "{\"kty\":\"OKP\",\"crv\":\"Ed25519\"}", "{\"kty\":\"OKP\",\"crv\":1,\"x\":\"AQAB\"}",
  ]
  for text in cases {
    assert_eq((text, label(@Jose.Jwk::parse(text))), (text, "fail:InvalidKey"))
  }
  // unknown key types are kept as-is (they are never selected)
  assert_eq(label(@Jose.Jwk::parse("{\"kty\":\"XYZ\"}")), "ok")
}

///|
test "Jwk::import_secret enforces key length, kty and metadata" {
  let cases : Array[(String, @Jose.JwsAlgorithm, String, String)] = [
    (
      "HS256 with 31 bytes",
      HS256,
      "{\"kty\":\"oct\",\"k\":\"\{"A".repeat(42)}\"}",
      "fail:InvalidKey",
    ),
    (
      "HS384 with 32 bytes",
      HS384,
      "{\"kty\":\"oct\",\"k\":\"\{zero_k}\"}",
      "fail:InvalidKey",
    ),
    (
      "HS512 with 48 bytes",
      HS512,
      "{\"kty\":\"oct\",\"k\":\"\{"A".repeat(64)}\"}",
      "fail:InvalidKey",
    ),
    (
      "alg mismatch",
      HS256,
      "{\"kty\":\"oct\",\"k\":\"\{zero_k}\",\"alg\":\"HS512\"}",
      "fail:InvalidKey",
    ),
    (
      "use enc",
      HS256,
      "{\"kty\":\"oct\",\"k\":\"\{zero_k}\",\"use\":\"enc\"}",
      "fail:InvalidKey",
    ),
    (
      "key_ops without verify",
      HS256,
      "{\"kty\":\"oct\",\"k\":\"\{zero_k}\",\"key_ops\":[\"sign\"]}",
      "fail:InvalidKey",
    ),
    ("RS256", RS256, "{\"kty\":\"oct\",\"k\":\"\{zero_k}\"}", "fail:InvalidKey"),
    (
      "none",
      Unsecured,
      "{\"kty\":\"oct\",\"k\":\"\{zero_k}\"}",
      "fail:InvalidArgument",
    ),
    ("not oct", HS256, rsa_any, "fail:InvalidKey"),
    (
      "ok",
      HS256,
      "{\"kty\":\"oct\",\"k\":\"\{zero_k}\",\"alg\":\"HS256\",\"use\":\"sig\",\"key_ops\":[\"verify\",\"sign\"]}",
      "ok",
    ),
  ]
  for case in cases {
    let (name, algorithm, text, expected) = case
    assert_eq(
      (name, label(@Jose.Jwk::import_secret(secret(text), algorithm))),
      (name, expected),
    )
  }
}

///|
test "Jwk::generate_secret draws a key of the algorithm's length" {
  let random = @Crypto.SecureRandom::deterministic(seed=7UL)
  for
    case in (
      [(HS256, 32), (HS384, 48), (HS512, 64)] :
      Array[(@Jose.JwsAlgorithm, Int32)]) {
    let (algorithm, length) = case
    let generated = ok(@Jose.Jwk::generate_secret(algorithm, random~, kid="g"))
    let key = generated.value()
    assert_eq(key.alg(), Some(algorithm.name()))
    assert_eq(key.use_(), Some("sig"))
    guard key.get("k") is Some(String(k)) else { fail("k") }
    assert_eq(b64d(k).length(), length)
    let imported = ok(@Jose.Jwk::import_secret(generated, algorithm))
    assert_eq(imported.kid(), Some("g"))
    assert_true(imported.can_sign())
    assert_false(generated.to_string().contains(k))
  }
  assert_eq(
    label(@Jose.Jwk::generate_secret(ES256, random~)),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(@Jose.Jwk::generate_secret(Unsecured, random~)),
    "fail:InvalidArgument",
  )
  // JWE secrets
  for
    case in [
      (@Jose.JweKeyAlgorithm::A128KW, 16),
      (A256KW, 32),
      (A128GCMKW, 16),
      (A256GCMKW, 32),
      (Dir, 32),
      (Pbes2Hs256A128KW, 32),
    ] {
    let (algorithm, length) = case
    let generated = ok(
      @Jose.Jwk::generate_encryption_secret(algorithm, random~),
    )
    guard generated.value().get("k") is Some(String(k)) else { fail("k") }
    assert_eq(b64d(k).length(), length)
    assert_eq(
      label(@Jose.Jwk::import_encryption_secret(generated, algorithm)),
      "ok",
    )
  }
  let dir64 = ok(
    @Jose.Jwk::generate_encryption_secret(Dir, random~, encryption=A256CbcHs512),
  )
  assert_eq(
    ok(@Jose.Jwk::import_encryption_secret(dir64, Dir, encryption=A256CbcHs512)).encryption(),
    Some(A256CbcHs512),
  )
  assert_eq(
    label(@Jose.Jwk::generate_encryption_secret(RsaOaep, random~)),
    "fail:InvalidArgument",
  )
}

///|
test "JWE key import rules" {
  let k16 = "A".repeat(22)
  let cases : Array[
    (String, @Jose.Jwk, @Jose.JweKeyAlgorithm, @Jose.JweEncryption?, String),
  ] = [
    (
      "A128KW with 32 bytes",
      jwk("{\"kty\":\"oct\",\"k\":\"\{zero_k}\"}"),
      A128KW,
      None,
      "fail:InvalidKey",
    ),
    (
      "A256GCMKW with 16 bytes",
      jwk("{\"kty\":\"oct\",\"k\":\"\{k16}\"}"),
      A256GCMKW,
      None,
      "fail:InvalidKey",
    ),
    (
      "dir A128GCM with 32 bytes",
      jwk("{\"kty\":\"oct\",\"k\":\"\{zero_k}\"}"),
      Dir,
      Some(A128GCM),
      "fail:InvalidKey",
    ),
    (
      "dir default A256GCM with 16 bytes",
      jwk("{\"kty\":\"oct\",\"k\":\"\{k16}\"}"),
      Dir,
      None,
      "fail:InvalidKey",
    ),
    (
      "RSA-OAEP",
      jwk("{\"kty\":\"oct\",\"k\":\"\{k16}\"}"),
      RsaOaep,
      None,
      "fail:InvalidKey",
    ),
    (
      "ECDH-ES",
      jwk("{\"kty\":\"oct\",\"k\":\"\{k16}\"}"),
      EcdhEs,
      None,
      "fail:InvalidKey",
    ),
    (
      "use sig",
      jwk("{\"kty\":\"oct\",\"k\":\"\{k16}\",\"use\":\"sig\"}"),
      A128KW,
      None,
      "fail:InvalidKey",
    ),
    (
      "alg mismatch",
      jwk("{\"kty\":\"oct\",\"k\":\"\{k16}\",\"alg\":\"A256KW\"}"),
      A128KW,
      None,
      "fail:InvalidKey",
    ),
    (
      "key_ops encrypt for KW",
      jwk(
        "{\"kty\":\"oct\",\"k\":\"\{k16}\",\"key_ops\":[\"encrypt\",\"decrypt\"]}",
      ),
      A128KW,
      None,
      "fail:InvalidKey",
    ),
    ("not oct", jwk(ec_sig), A128KW, None, "fail:InvalidKey"),
    (
      "ok",
      jwk(
        "{\"kty\":\"oct\",\"k\":\"\{k16}\",\"alg\":\"A128KW\",\"use\":\"enc\",\"key_ops\":[\"wrapKey\",\"unwrapKey\"]}",
      ),
      A128KW,
      None,
      "ok",
    ),
  ]
  for case in cases {
    let (name, key, algorithm, encryption, expected) = case
    let out = @Jose.Jwk::import_encryption_secret(
      @Config.Redacted::make(key),
      algorithm,
      encryption?,
    )
    assert_eq((name, label(out)), (name, expected))
  }
  assert_eq(
    label(
      @Jose.JweKey::from_password(@Config.Redacted::make(""), Pbes2Hs256A128KW),
    ),
    "fail:InvalidKey",
  )
  assert_eq(
    label(@Jose.JweKey::from_password(@Config.Redacted::make("pw"), A128KW)),
    "fail:InvalidArgument",
  )
}

///|
fn kw_key(encryption? : @Jose.JweEncryption) -> @Jose.JweKey {
  ok(
    @Jose.Jwk::import_encryption_secret(
      oct("A".repeat(22)),
      A128KW,
      encryption?,
    ),
  )
}

///|
fn seal_with(key : @Jose.JweKey, encryption? : @Jose.JweEncryption) -> String {
  token(
    @Jose.Jwe::encrypt(
      b"secret",
      key,
      random=@Crypto.SecureRandom::deterministic(seed=1UL),
      encryption?,
      pbes2_count=1000,
    ),
  )
}

///|
/// Replaces the protected header of a compact JWE.
fn with_header(jwe : String, header : String) -> String {
  let parts = jwe.split(".").map(s => s.to_owned()).collect()
  parts[0] = seg(header)
  parts.join(".")
}

///|
fn replace_segment(jwe : String, index : Int32, value : String) -> String {
  let parts = jwe.split(".").map(s => s.to_owned()).collect()
  parts[index] = value
  parts.join(".")
}

///|
test "Jwe::decrypt rejects malformed tokens with InvalidToken" {
  let key = kw_key()
  let jwe = seal_with(key)
  assert_eq(label(@Jose.Jwe::decrypt(jwe, key)), "ok")
  let parts = jwe.split(".").map(s => s.to_owned()).collect()
  let cases = [
    ("four segments", parts[0:4].to_owned().join(".")),
    ("six segments", jwe + ".x"),
    (
      "zip",
      with_header(
        jwe, "{\"alg\":\"A128KW\",\"enc\":\"A256GCM\",\"zip\":\"DEF\"}",
      ),
    ),
    ("missing enc", with_header(jwe, "{\"alg\":\"A128KW\"}")),
    (
      "unknown enc",
      with_header(jwe, "{\"alg\":\"A128KW\",\"enc\":\"A192GCM\"}"),
    ),
    ("RSA1_5", with_header(jwe, "{\"alg\":\"RSA1_5\",\"enc\":\"A256GCM\"}")),
    (
      "unknown crit",
      with_header(
        jwe, "{\"alg\":\"A128KW\",\"enc\":\"A256GCM\",\"crit\":[\"x\"],\"x\":1}",
      ),
    ),
    ("short IV", replace_segment(jwe, 2, "AAAA")),
    ("short tag", replace_segment(jwe, 4, "AAAA")),
    ("IV not base64url", replace_segment(jwe, 2, parts[2] + "=")),
    (
      "duplicate members",
      with_header(
        jwe, "{\"alg\":\"A128KW\",\"enc\":\"A256GCM\",\"enc\":\"A256GCM\"}",
      ),
    ),
  ]
  for case in cases {
    let (name, text) = case
    assert_eq(
      (name, label(@Jose.Jwe::decrypt(text, key))),
      (name, "fail:InvalidToken"),
    )
  }
  assert_eq(
    label(@Jose.Jwe::decrypt(jwe, key, max_length=jwe.length() - 1)),
    "fail:InvalidToken",
  )
}

///|
test "Jwe tampering is one DecryptionFailed" {
  let flip_char = (text : String) => {
    let chars = text.to_array()
    chars[1] = if chars[1] == 'A' { 'B' } else { 'A' }
    String::from_array(chars)
  }
  for
    encryption in (
      [A128GCM, A256GCM, A128CbcHs256, A256CbcHs512] :
      Array[@Jose.JweEncryption]) {
    let key = kw_key()
    let jwe = seal_with(key, encryption~)
    let parts = jwe.split(".").map(s => s.to_owned()).collect()
    let cases = [
      ("encrypted key", replace_segment(jwe, 1, flip_char(parts[1]))),
      ("iv", replace_segment(jwe, 2, flip_char(parts[2]))),
      ("ciphertext", replace_segment(jwe, 3, flip_char(parts[3]))),
      ("tag", replace_segment(jwe, 4, flip_char(parts[4]))),
      (
        "header",
        with_header(
          jwe,
          "{\"enc\":\"\{encryption.name()}\",\"alg\":\"A128KW\"}",
        ),
      ),
    ]
    for case in cases {
      let (name, text) = case
      assert_eq(
        (encryption, name, label(@Jose.Jwe::decrypt(text, key))),
        (encryption, name, "fail:DecryptionFailed"),
      )
    }
    // another key of the same algorithm
    let other = ok(
      @Jose.Jwk::import_encryption_secret(oct("B".repeat(21) + "A"), A128KW),
    )
    assert_eq(label(@Jose.Jwe::decrypt(jwe, other)), "fail:DecryptionFailed")
  }
}

///|
test "Jwe algorithm and encryption allow-lists" {
  let key = kw_key()
  let jwe = seal_with(key, encryption=A128GCM)
  assert_eq(label(@Jose.Jwe::decrypt(jwe, key, encryptions=[A128GCM])), "ok")
  assert_eq(
    label(@Jose.Jwe::decrypt(jwe, key, encryptions=[A256GCM])),
    "fail:AlgorithmNotAllowed",
  )
  let bound = kw_key(encryption=A256GCM)
  assert_eq(label(@Jose.Jwe::decrypt(jwe, bound)), "fail:AlgorithmNotAllowed")
  assert_eq(
    label(
      @Jose.Jwe::encrypt(
        b"x",
        bound,
        random=@Crypto.SecureRandom::deterministic(),
        encryption=A128GCM,
      ),
    ),
    "fail:InvalidArgument",
  )
  // a token for another key-management algorithm
  let a256 = ok(@Jose.Jwk::import_encryption_secret(oct(zero_k), A256KW))
  assert_eq(label(@Jose.Jwe::decrypt(jwe, a256)), "fail:AlgorithmNotAllowed")
  let rsa = with_header(jwe, "{\"alg\":\"RSA-OAEP\",\"enc\":\"A128GCM\"}")
  assert_eq(label(@Jose.Jwe::decrypt(rsa, key)), "fail:AlgorithmNotAllowed")
  // a dir token with an encrypted key
  let dir = ok(@Jose.Jwk::import_encryption_secret(oct(zero_k), Dir))
  let direct = seal_with(dir)
  assert_eq(label(@Jose.Jwe::decrypt(direct, dir)), "ok")
  assert_eq(
    label(@Jose.Jwe::decrypt(replace_segment(direct, 1, "AAAA"), dir)),
    "fail:InvalidToken",
  )
  // headers cannot set controlled parameters
  for name in ["alg", "enc", "zip", "iv", "tag", "p2s", "p2c", "epk", "kid"] {
    let header = @Jose.JoseHeader::make(extra=[(name, Json::string("x"))])
    assert_eq(
      (
        name,
        label(
          @Jose.Jwe::encrypt(
            b"x",
            key,
            random=@Crypto.SecureRandom::deterministic(),
            header~,
          ),
        ),
      ),
      (name, "fail:InvalidArgument"),
    )
  }
}

///|
test "Jwe PBES2 and AES-GCM key wrap header parameters" {
  let password = ok(
    @Jose.JweKey::from_password(
      @Config.Redacted::make("correct horse"),
      Pbes2Hs256A128KW,
    ),
  )
  let jwe = seal_with(password)
  assert_eq(label(@Jose.Jwe::decrypt(jwe, password)), "ok")
  guard @json.parse(
      text_of(b64d(jwe.split(".").map(s => s.to_owned()).collect()[0])),
    )
    is Object(header) else {
    fail("header")
  }
  assert_eq(header.get("p2c"), Some(Json::number(1000.0)))
  let rewrite = (name : String, value : Json?) => {
    let copy = header.copy()
    match value {
      Some(v) => copy[name] = v
      None => copy.remove(name)
    }
    with_header(jwe, Json::object(copy).stringify())
  }
  let cases = [
    ("p2c above the limit", rewrite("p2c", Some(Json::number(10001.0)))),
    ("p2c zero", rewrite("p2c", Some(Json::number(0.0)))),
    ("p2c fractional", rewrite("p2c", Some(Json::number(1000.5)))),
    ("p2c string", rewrite("p2c", Some(Json::string("1000")))),
    ("p2c missing", rewrite("p2c", None)),
    ("p2s missing", rewrite("p2s", None)),
    ("p2s short", rewrite("p2s", Some(Json::string("AAAAAAAAAA")))),
  ]
  for case in cases {
    let (name, text) = case
    assert_eq(
      (name, label(@Jose.Jwe::decrypt(text, password))),
      (name, "fail:InvalidToken"),
    )
  }
  assert_eq(
    label(@Jose.Jwe::decrypt(jwe, password, max_pbes2_count=999)),
    "fail:InvalidToken",
  )
  assert_eq(
    label(@Jose.Jwe::decrypt(jwe, password, max_pbes2_count=0)),
    "fail:InvalidArgument",
  )
  assert_eq(
    label(
      @Jose.Jwe::encrypt(
        b"x",
        password,
        random=@Crypto.SecureRandom::deterministic(),
        pbes2_count=999,
      ),
    ),
    "fail:InvalidArgument",
  )
  let wrong = ok(
    @Jose.JweKey::from_password(
      @Config.Redacted::make("correct horse!"),
      Pbes2Hs256A128KW,
    ),
  )
  assert_eq(label(@Jose.Jwe::decrypt(jwe, wrong)), "fail:DecryptionFailed")
  // AES-GCM key wrap: iv and tag are required and sized
  let gcmkw = ok(
    @Jose.Jwk::import_encryption_secret(oct("A".repeat(22)), A128GCMKW),
  )
  let wrapped = seal_with(gcmkw)
  guard @json.parse(
      text_of(b64d(wrapped.split(".").map(s => s.to_owned()).collect()[0])),
    )
    is Object(gh) else {
    fail("header")
  }
  for name in ["iv", "tag"] {
    let copy = gh.copy()
    copy.remove(name)
    assert_eq(
      (
        name,
        label(
          @Jose.Jwe::decrypt(
            with_header(wrapped, Json::object(copy).stringify()),
            gcmkw,
          ),
        ),
      ),
      (name, "fail:InvalidToken"),
    )
    copy[name] = Json::string("AAAA")
    assert_eq(
      (
        name,
        label(
          @Jose.Jwe::decrypt(
            with_header(wrapped, Json::object(copy).stringify()),
            gcmkw,
          ),
        ),
      ),
      (name, "fail:InvalidToken"),
    )
  }
}

///|
test "Jwe::decrypt_with resolves keys from the unauthenticated header" {
  let a = ok(
    @Jose.Jwk::import_encryption_secret(oct("A".repeat(22), kid="a"), A128KW),
  )
  let b = ok(
    @Jose.Jwk::import_encryption_secret(
      oct("B".repeat(21) + "A", kid="b"),
      A128KW,
    ),
  )
  let resolver = (header : @Jose.JweProtectedHeader) => {
    match header.kid {
      Some("a") => @Concurrent.Outcome::Success(a)
      Some("b") => @Concurrent.Outcome::Success(b)
      _ => @Concurrent.Outcome::Failure(@Jose.JoseError::make(KeyNotFound))
    }
  }
  assert_eq(
    ok(@Jose.Jwe::decrypt_with(seal_with(b), resolver)).key.kid(),
    Some("b"),
  )
  let anonymous = ok(
    @Jose.Jwk::import_encryption_secret(oct("A".repeat(22)), A128KW),
  )
  assert_eq(
    label(@Jose.Jwe::decrypt_with(seal_with(anonymous), resolver)),
    "fail:KeyNotFound",
  )
  // structure is checked before the resolver runs
  let calls = Ref(0)
  let counting = (_ : @Jose.JweProtectedHeader) => {
    calls.val += 1
    @Concurrent.Outcome::Success(a)
  }
  assert_eq(
    label(@Jose.Jwe::decrypt_with("a.b.c", counting)),
    "fail:InvalidToken",
  )
  assert_eq(calls.val, 0)
}

///|
test "Jwt rejects bad payloads, policies and claims" {
  let key = zero_key()
  let schema = @Schema.Schema::json()
  // the payload must be a JSON object
  for payload in ["[]", "1", "\"x\"", "{", "{\"a\":1,\"a\":2}"] {
    let jwt = forge("{\"alg\":\"HS256\"}", payload)
    assert_eq(
      (payload, jwt_label(@Jose.Jwt::verify(schema, jwt, key))),
      (payload, "fail:InvalidToken"),
    )
  }
  // the schema decodes the claims after validation
  let ok_jwt = forge("{\"alg\":\"HS256\"}", "{\"sub\":\"u\"}")
  assert_eq(
    jwt_label(@Jose.Jwt::verify(@Schema.Schema::string(), ok_jwt, key)),
    "fail:Schema",
  )
  // policies
  let bad_policies = [
    @Jose.JwtVerifyOptions::make(required_claims=[Typ]),
    @Jose.JwtVerifyOptions::make(
      clock_tolerance=@Concurrent.Duration::infinity(),
    ),
    @Jose.JwtVerifyOptions::make(max_token_age=@Concurrent.Duration::infinity()),
    @Jose.JwtVerifyOptions::make(max_length=0),
  ]
  for options in bad_policies {
    assert_eq(
      jwt_label(@Jose.Jwt::verify(schema, ok_jwt, key, options~)),
      "fail:InvalidArgument",
    )
  }
  // max_length is applied
  assert_eq(
    jwt_label(
      @Jose.Jwt::verify(
        schema,
        ok_jwt,
        key,
        options=@Jose.JwtVerifyOptions::make(max_length=10),
      ),
    ),
    "fail:InvalidToken",
  )
  // crit in a JWT must be understood
  let crit = forge("{\"alg\":\"HS256\",\"crit\":[\"x\"],\"x\":1}", "{}")
  assert_eq(
    jwt_label(@Jose.Jwt::verify(schema, crit, key)),
    "fail:InvalidToken",
  )
  assert_eq(
    jwt_label(
      @Jose.Jwt::verify(
        schema,
        crit,
        key,
        options=@Jose.JwtVerifyOptions::make(critical=["x"]),
      ),
    ),
    "ok",
  )
  // the signature is checked before claims: an expired token with a bad signature
  let expired = forge("{\"alg\":\"HS256\"}", "{\"exp\":1}")
  assert_eq(
    jwt_label(
      @Jose.Jwt::verify(schema, expired, hmac_key(HS256, "B".repeat(42) + "A")),
    ),
    "fail:SignatureVerificationFailed",
  )
  assert_eq(
    jwt_label(@Jose.Jwt::verify(schema, expired, key)),
    "fail:ClaimValidationFailed:exp:expired",
  )
  // the default clock is the live clock: exp 1 is long past
  let nbf = forge("{\"alg\":\"HS256\"}", "{\"nbf\":99999999999}")
  assert_eq(
    jwt_label(@Jose.Jwt::verify(schema, nbf, key)),
    "fail:ClaimValidationFailed:nbf:notYetValid",
  )
}

///|
test "Jwt::sign and Jwt::encrypt check the encoded claims" {
  let key = zero_key()
  let schema = @Schema.Schema::json()
  assert_eq(
    jwt_label(@Jose.Jwt::sign(@Schema.Schema::string(), "x", key)),
    "fail:InvalidArgument",
  )
  for
    claims in [
      object([("exp", Json::string("soon"))]),
      object([("aud", Json::number(1.0))]),
      object([("aud", Json::array([Json::number(1.0)]))]),
      object([("iss", Json::null())]),
    ] {
    assert_eq(
      (claims, jwt_label(@Jose.Jwt::sign(schema, claims, key))),
      (claims, "fail:InvalidArgument"),
    )
  }
  let kw = kw_key()
  assert_eq(
    jwt_label(
      @Jose.Jwt::encrypt(
        schema,
        Json::array([]),
        kw,
        random=@Crypto.SecureRandom::deterministic(),
      ),
    ),
    "fail:InvalidArgument",
  )
  // an encrypted JWT gets the same policy
  let claims = object([("sub", Json::string("u")), ("exp", Json::number(100.0))])
  let jwe = jwt_token(
    @Jose.Jwt::encrypt(
      schema,
      claims,
      kw,
      random=@Crypto.SecureRandom::deterministic(),
    ),
  )
  let at = (seconds : Int64) => {
    @Jose.JwtVerifyOptions::make(subject="u", clock=fixed_clock(seconds))
  }
  assert_eq(
    jwt_label(@Jose.Jwt::decrypt(schema, jwe, kw, options=at(99L))),
    "ok",
  )
  assert_eq(
    jwt_label(@Jose.Jwt::decrypt(schema, jwe, kw, options=at(100L))),
    "fail:ClaimValidationFailed:exp:expired",
  )
  assert_eq(
    jwt_label(
      @Jose.Jwt::decrypt(schema, jwe, kw, options=at(99L), encryptions=[A128GCM]),
    ),
    "fail:AlgorithmNotAllowed",
  )
  let resolved = @Jose.Jwt::decrypt_with(schema, jwe, _ => {
    @Concurrent.Outcome::Failure(@Jose.JoseError::make(KeyNotFound))
  })
  assert_eq(jwt_label(resolved), "fail:KeyNotFound")
  assert_eq(
    jwt_label(
      @Jose.Jwt::decrypt_with(
        schema,
        jwe,
        _ => @Concurrent.Outcome::Success(kw),
        options=at(1L),
      ),
    ),
    "ok",
  )
}

///|
test "Jwt::decode_unverified reads but never trusts" {
  let jwt = forge("{\"alg\":\"HS256\",\"kid\":\"k1\"}", "{\"sub\":\"u\"}")
  let unverified = ok(@Jose.Jwt::decode_unverified(jwt))
  assert_eq(unverified.protected_header.kid, Some("k1"))
  assert_eq(unverified.claims.get("sub"), Some(Json::string("u")))
  assert_eq(label(@Jose.Jwt::decode_unverified("a.b")), "fail:InvalidToken")
  assert_eq(
    label(@Jose.Jwt::decode_unverified(forge("{\"alg\":\"HS256\"}", "[]"))),
    "fail:InvalidToken",
  )
}

///|
test "algorithm registry names round-trip and mark what is supported" {
  for algorithm in @Jose.JwsAlgorithm::all() {
    assert_eq(@Jose.JwsAlgorithm::from_name(algorithm.name()), Some(algorithm))
  }
  for algorithm in @Jose.JweKeyAlgorithm::all() {
    assert_eq(
      @Jose.JweKeyAlgorithm::from_name(algorithm.name()),
      Some(algorithm),
    )
  }
  for encryption in @Jose.JweEncryption::all() {
    assert_eq(
      @Jose.JweEncryption::from_name(encryption.name()),
      Some(encryption),
    )
  }
  let supported = @Jose.JwsAlgorithm::all()
    .filter(a => a.is_supported())
    .map(a => a.name())
  assert_eq(supported, ["HS256", "HS384", "HS512", "none"])
  let jwe_supported = @Jose.JweKeyAlgorithm::all()
    .filter(a => a.is_supported())
    .map(a => a.name())
  assert_eq(jwe_supported, [
    "dir", "A128KW", "A256KW", "A128GCMKW", "A256GCMKW", "PBES2-HS256+A128KW", "PBES2-HS512+A256KW",
  ])
  for
    name in [
      "RSA1_5", "A192KW", "A192GCM", "A192CBC-HS384", "HS1", "ES256K", "None", "",
    ] {
    assert_eq(@Jose.JwsAlgorithm::from_name(name), None)
    assert_eq(@Jose.JweKeyAlgorithm::from_name(name), None)
    assert_eq(@Jose.JweEncryption::from_name(name), None)
  }
  assert_eq(@Jose.JwsAlgorithm::ES256.kty(), Some("EC"))
  assert_eq(@Jose.JwsAlgorithm::ES512.crv(), Some("P-521"))
  assert_eq(@Jose.JwsAlgorithm::EdDSA.crv(), Some("Ed25519"))
  assert_eq(@Jose.JwsAlgorithm::PS256.kty(), Some("RSA"))
  assert_eq(@Jose.JwsAlgorithm::HS256.kty(), Some("oct"))
}

///|
test "JoseError messages follow Effect's wording" {
  let e = @Jose.JoseError::make(
    ClaimValidationFailed(claim=Exp, reason=Expired),
  )
  assert_eq(e.message(), "The exp claim failed validation: expired")
  assert_eq(
    e.to_string(),
    "JoseError(ClaimValidationFailed): The exp claim failed validation: expired",
  )
  assert_eq(
    @Jose.JoseError::make(AlgorithmNotAllowed).message(),
    "The token algorithm is not allowed",
  )
  let schema_error = jwt_ok_err(
    @Jose.Jwt::verify(
      @Schema.Schema::string(),
      forge("{\"alg\":\"HS256\"}", "{}"),
      zero_key(),
    ),
  )
  assert_eq(schema_error.jose_reason(), None)
}

///|
fn[A] jwt_ok_err(
  out : @Concurrent.Outcome[A, @Jose.JwtError],
) -> @Jose.JwtError {
  match out {
    Failure(e) => e
    _ => abort("expected a failure")
  }
}
