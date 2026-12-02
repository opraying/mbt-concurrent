/// - **Overlay**: builder-values — Effect-v4 `Jws`: compact JSON Web Signatures (RFC 7515) plus the flattened and general JSON serializations, with key-bound algorithms and strict `crit` handling.

///|
/// An authenticated JWS protected header (Effect `Jws.ProtectedHeader`). `members`
/// holds every parameter, including extensions the caller recognized through
/// `crit`.
pub struct JwsProtectedHeader {
  alg : JwsAlgorithm
  kid : String?
  typ : String?
  cty : String?
  crit : Array[String]
  members : Map[String, Json]
}

///|
/// A parameter of the header by name.
pub fn JwsProtectedHeader::get(
  self : JwsProtectedHeader,
  name : String,
) -> Json? {
  self.members.get(name)
}

///|
/// The protected header, payload and key of a verified JWS (Effect
/// `Jws.Verified`; the key is the one given, or the one the key set resolved).
pub struct JwsVerified {
  protected_header : JwsProtectedHeader
  payload : Bytes
  key : JwsKey
}

///|
/// A verified JWS JSON serialization: the signature that verified (its index in
/// `signatures`, 0 when flattened), its protected and unprotected headers, and the
/// payload.
pub struct JwsJsonVerified {
  protected_header : JwsProtectedHeader
  unprotected_header : Map[String, Json]
  payload : Bytes
  key : JwsKey
  signature_index : Int32
}

///|
/// A parsed compact JWS.
priv struct ParsedJws {
  header : JwsProtectedHeader
  payload : Bytes
  signature : Bytes
  signing_input : Bytes
}

///|
/// Decodes and validates a JWS protected header segment.
fn decode_jws_header(
  segment : StringView,
  critical : ArrayView[String],
) -> JwsProtectedHeader raise JoseError {
  let map = decode_header_object(segment)
  if map.contains("b64") {
    invalid_token("The b64 header parameter is not supported")
  }
  let crit = check_received_crit(map, critical)
  guard map.get("alg") is Some(String(name)) else {
    invalid_token("The protected header has no alg parameter")
  }
  guard JwsAlgorithm::from_name(name) is Some(alg) else {
    invalid_token("The \{name} algorithm is not supported")
  }
  let (kid, typ, cty) = header_strings(map)
  { alg, kid, typ, cty, crit, members: map, }
}

///|
/// Parses a compact JWS without verifying it (Effect `Jws.parse`, internal there).
fn parse_jws(
  token : String,
  critical : ArrayView[String],
  max_length : Int32,
) -> ParsedJws raise JoseError {
  let parts = split_compact(token, 3, max_length)
  let header = decode_jws_header(parts[0], critical)
  guard decode_segment(parts[1]) is Some(payload) &&
    decode_segment(parts[2]) is Some(signature) else {
    invalid_token("The payload or signature is not base64url")
  }
  {
    header,
    payload,
    signature,
    signing_input: utf8("\{parts[0]}.\{parts[1]}"),
  }
}

///|
/// Verifies a signature with a key whose algorithm already matches.
fn authenticate(
  key : JwsKey,
  signature : BytesView,
  signing_input : BytesView,
) -> Unit raise JoseError {
  if !key.verify_bytes(signature, signing_input) {
    raise_reason(SignatureVerificationFailed)
  }
}

///|
/// Signs `payload` as a compact JWS with the key's algorithm (Effect `Jws.sign`).
/// The token is redacted so it does not reach logs by accident.
///
/// Fails with `InvalidArgument` when `header` sets a parameter the operation
/// controls or a malformed `crit`, and with `InvalidKey` for a key that cannot
/// sign.
pub fn Jws::sign(
  payload : BytesView,
  key : JwsKey,
  header? : JoseHeader,
) -> @Concurrent.Outcome[@Config.Redacted[String], JoseError] {
  run_jose(() => redact_token(sign_compact(payload, key, header)))
}

///|
fn sign_compact(
  payload : BytesView,
  key : JwsKey,
  header : JoseHeader?,
) -> String raise JoseError {
  if !key.can_sign() {
    invalid_key("This key can only verify")
  }
  let (protected_segment, _) = encode_header(
    [("alg", Json::string(key.algorithm.name()))],
    key.kid,
    header,
    jws_reserved,
    [],
  )
  let signing_input = "\{protected_segment}.\{b64u(payload)}"
  let signature = key.sign_bytes(utf8(signing_input))
  "\{signing_input}.\{b64u(signature)}"
}

///|
/// Verifies a compact JWS with a key (Effect `Jws.verify`). The token's `alg` must
/// be the key's algorithm, so `"none"` is rejected unless the key is
/// `JwsKey::unsecured()`.
///
/// Fails with `InvalidToken` for malformed input, an input longer than
/// `max_length` characters, a `b64` parameter, or a `crit` extension missing
/// from `critical` (the extensions the caller processes itself);
/// `AlgorithmNotAllowed` for another algorithm; `SignatureVerificationFailed`
/// when the signature does not verify. Signatures are compared in constant time.
pub fn[T : JoseToken] Jws::verify(
  token : T,
  key : JwsKey,
  critical~ : ArrayView[String] = [],
  max_length~ : Int32 = default_max_token_length,
) -> @Concurrent.Outcome[JwsVerified, JoseError] {
  run_jose(() => verify_compact(token.token_text(), key, critical, max_length))
}

///|
fn verify_compact(
  token : String,
  key : JwsKey,
  critical : ArrayView[String],
  max_length : Int32,
) -> JwsVerified raise JoseError {
  let parsed = parse_jws(token, critical, max_length)
  if parsed.header.alg != key.algorithm {
    raise_reason(AlgorithmNotAllowed)
  }
  authenticate(key, parsed.signature, parsed.signing_input)
  { protected_header: parsed.header, payload: parsed.payload, key, }
}

///|
/// Verifies a compact JWS with a public key resolved from `jwks` by the token's
/// `alg` and `kid` (Effect `Jws.verifyWithKeySet`).
///
/// The token's `alg` must be in `algorithms`, which must be a non-empty list of
/// asymmetric algorithms; this is checked before any key lookup, so HMAC and
/// `"none"` tokens are always rejected. The resolved key's algorithm must match.
pub async fn[T : JoseToken] Jws::verify_with_key_set(
  token : T,
  jwks : Jwks,
  algorithms : ArrayView[JwsAlgorithm],
  critical~ : ArrayView[String] = [],
  max_length~ : Int32 = default_max_token_length,
) -> @Concurrent.Outcome[JwsVerified, JoseError] noraise {
  let parsed = match
    run_jose(() => {
      if algorithms.length() == 0 {
        invalid_argument("algorithms must not be empty")
      }
      if algorithms.iter().any(a => !a.is_asymmetric()) {
        invalid_argument("algorithms must be asymmetric signature algorithms")
      }
      let parsed = parse_jws(token.token_text(), critical, max_length)
      if !algorithms.contains(parsed.header.alg) {
        raise_reason(AlgorithmNotAllowed)
      }
      parsed
    }) {
    Success(p) => p
    other => return recast(other)
  }
  let alg = parsed.header.alg
  let selection = JwkSelection::make(
    alg,
    kid?=parsed.header.kid,
    protected_header=parsed.header,
  )
  match jwks.resolve(selection) {
    Success(key) =>
      run_jose(() => {
        if key.algorithm != alg {
          raise_reason(AlgorithmNotAllowed)
        }
        authenticate(key, parsed.signature, parsed.signing_input)
        { protected_header: parsed.header, payload: parsed.payload, key, }
      })
    other => recast(other)
  }
}

///|
/// One signature of a JWS JSON serialization: the key, its protected header
/// parameters and its unprotected ones (RFC 7515 section 7.2).
pub struct JwsSigner {
  priv key : JwsKey
  priv header : JoseHeader?
  priv unprotected : Array[(String, Json)]
}

///|
/// Describe one signature. `unprotected` parameters are not integrity protected:
/// they cannot be `alg`, `crit` or `b64`, or repeat a protected one.
pub fn JwsSigner::make(
  key : JwsKey,
  header? : JoseHeader,
  unprotected? : ArrayView[(String, Json)],
) -> JwsSigner {
  {
    key,
    header,
    unprotected: match unprotected {
      Some(u) => u.to_owned()
      None => []
    },
  }
}

///|
/// Signs with one signer and returns the members of its signature object.
fn sign_entry(
  payload_segment : String,
  signer : JwsSigner,
) -> Array[(String, Json)] raise JoseError {
  let key = signer.key
  if !key.can_sign() {
    invalid_key("This key can only verify")
  }
  let (protected_segment, members) = encode_header(
    [("alg", Json::string(key.algorithm.name()))],
    key.kid,
    signer.header,
    jws_reserved,
    [],
  )
  let unprotected : Map[String, Json] = Map([])
  for u in signer.unprotected {
    if u.0 == "alg" || u.0 == "crit" || u.0 == "b64" {
      invalid_argument("The \{u.0} header parameter must be protected")
    }
    if members.contains(u.0) || unprotected.contains(u.0) {
      invalid_argument("The \{u.0} header parameter appears more than once")
    }
    unprotected[u.0] = u.1
  }
  let signature = key.sign_bytes(
    utf8("\{protected_segment}.\{payload_segment}"),
  )
  let entry : Array[(String, Json)] = [
    ("protected", Json::string(protected_segment)),
  ]
  if unprotected.length() > 0 {
    entry.push(("header", Json::object(unprotected)))
  }
  entry.push(("signature", Json::string(b64u(signature))))
  entry
}

///|
/// Signs `payload` as a flattened JWS JSON serialization (RFC 7515 section 7.2.2)
/// with one key. The JSON text is redacted.
pub fn Jws::sign_flattened(
  payload : BytesView,
  key : JwsKey,
  header? : JoseHeader,
  unprotected? : ArrayView[(String, Json)],
) -> @Concurrent.Outcome[@Config.Redacted[String], JoseError] {
  run_jose(() => {
    let payload_segment = b64u(payload)
    let entry = sign_entry(
      payload_segment,
      JwsSigner::make(key, header?, unprotected?),
    )
    let document : Map[String, Json] = Map([
      ("payload", Json::string(payload_segment)),
    ])
    for field in entry {
      document[field.0] = field.1
    }
    redact_token(Json::object(document).stringify())
  })
}

///|
/// Signs `payload` as a general JWS JSON serialization (RFC 7515 section 7.2.1)
/// with one signature per signer. The JSON text is redacted.
pub fn Jws::sign_general(
  payload : BytesView,
  signers : ArrayView[JwsSigner],
) -> @Concurrent.Outcome[@Config.Redacted[String], JoseError] {
  run_jose(() => {
    if signers.length() == 0 || signers.length() > max_json_signatures {
      invalid_argument("signers must have 1 to \{max_json_signatures} entries")
    }
    let payload_segment = b64u(payload)
    let signatures : Array[Json] = []
    for signer in signers {
      signatures.push(Json::object(Map(sign_entry(payload_segment, signer))))
    }
    let document : Map[String, Json] = Map([
      ("payload", Json::string(payload_segment)),
      ("signatures", Json::array(signatures)),
    ])
    redact_token(Json::object(document).stringify())
  })
}

///|
/// Signatures accepted in one general JWS JSON serialization.
let max_json_signatures : Int32 = 16

///|
/// One validated signature object of a JWS JSON serialization.
priv struct JsonSignatureEntry {
  header : JwsProtectedHeader
  unprotected : Map[String, Json]
  signature : Bytes
  signing_input : Bytes
}

///|
fn parse_json_entry(
  entry : Map[String, Json],
  payload_segment : String,
  critical : ArrayView[String],
) -> JsonSignatureEntry? raise JoseError {
  let unprotected = match entry.get("header") {
    None => Map([])
    Some(Object(map)) => map
    Some(_) => invalid_token("The unprotected header must be an object")
  }
  guard entry.get("signature") is Some(String(signature_segment)) &&
    decode_segment(signature_segment) is Some(signature) else {
    invalid_token("Each signature needs a base64url signature member")
  }
  let protected_segment = match entry.get("protected") {
    Some(String(segment)) => segment
    // Without a protected header the alg is unauthenticated: such a signature
    // is never used.
    None => return None
    Some(_) => invalid_token("The protected header must be a string")
  }
  let header = decode_jws_header(protected_segment, critical)
  for name, _ in unprotected {
    if header.members.contains(name) {
      invalid_token(
        "The \{name} header parameter is both protected and unprotected",
      )
    }
    if name == "crit" || name == "b64" {
      invalid_token("The \{name} header parameter must be protected")
    }
  }
  Some({
    header,
    unprotected,
    signature,
    signing_input: utf8("\{protected_segment}.\{payload_segment}"),
  })
}

///|
/// Verifies a flattened or general JWS JSON serialization with a key (RFC 7515
/// section 7.2). Every signature object is validated first; the result is the first
/// signature whose `alg` is the key's and that verifies.
///
/// Stricter than RFC 7515 in two ways: a signature is used only when its `alg` is
/// in its protected header (signatures without a protected header are skipped, and
/// `InvalidToken` is returned when none has one), and detached payloads are not
/// supported. Fails with `AlgorithmNotAllowed` when no signature uses the key's algorithm and
/// `SignatureVerificationFailed` when none of those verifies.
pub fn[T : JoseToken] Jws::verify_json(
  input : T,
  key : JwsKey,
  critical~ : ArrayView[String] = [],
  max_length~ : Int32 = default_max_token_length,
) -> @Concurrent.Outcome[JwsJsonVerified, JoseError] {
  run_jose(() => {
    verify_json_serialization(input.token_text(), key, critical, max_length)
  })
}

///|
fn verify_json_serialization(
  text : String,
  key : JwsKey,
  critical : ArrayView[String],
  max_length : Int32,
) -> JwsJsonVerified raise JoseError {
  check_length(text, max_length)
  guard parse_json_object_text(text) is Some(document) else {
    invalid_token("Expected a JWS JSON serialization object")
  }
  guard document.get("payload") is Some(String(payload_segment)) else {
    invalid_token(
      "The payload is missing (detached payloads are not supported)",
    )
  }
  guard decode_segment(payload_segment) is Some(payload) else {
    invalid_token("The payload is not base64url")
  }
  let raw_entries : Array[Map[String, Json]] = match
    document.get("signatures") {
    Some(Array(items)) => {
      if document.contains("protected") ||
        document.contains("header") ||
        document.contains("signature") {
        invalid_token("A general serialization cannot be flattened too")
      }
      if items.length() == 0 || items.length() > max_json_signatures {
        invalid_token(
          "A general serialization needs 1 to \{max_json_signatures} signatures",
        )
      }
      items.map(item => {
        match item {
          Object(map) => map
          _ => Map([])
        }
      })
    }
    Some(_) => invalid_token("signatures must be an array")
    None => [document]
  }
  let entries : Array[JsonSignatureEntry] = []
  for raw in raw_entries {
    if raw.length() == 0 {
      invalid_token("Each signature must be a non-empty object")
    }
    if parse_json_entry(raw, payload_segment, critical) is Some(entry) {
      entries.push(entry)
    }
  }
  if entries.length() == 0 {
    invalid_token("No signature has a protected header with its alg")
  }
  let mut matched = false
  for i, entry in entries {
    if entry.header.alg != key.algorithm {
      continue
    }
    matched = true
    if key.verify_bytes(entry.signature, entry.signing_input) {
      return {
        protected_header: entry.header,
        unprotected_header: entry.unprotected,
        payload,
        key,
        signature_index: i,
      }
    }
  }
  if matched {
    raise_reason(SignatureVerificationFailed)
  } else {
    raise_reason(AlgorithmNotAllowed)
  }
}

///|
/// Namespace for JSON Web Signature operations (Effect `effect/jose/Jws`).
pub(all) struct Jws {}
