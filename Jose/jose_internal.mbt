/// - **Overlay**: builder-values — shared JOSE plumbing: canonical base64url segments, strict JSON objects, compact splitting, header encoding, input bounds and error mapping.

///|
/// Default bound on a compact token or JSON serialization, in characters (256 KiB).
/// Every parsing entry point accepts `max_length` to change it.
pub let default_max_token_length : Int32 = 262_144

///|
fn[A] jose_fail(reason : JoseErrorReason) -> @Concurrent.Outcome[A, JoseError] {
  Failure(JoseError(reason~))
}

///|
/// Raises a `JoseError` with `reason`.
fn[A] raise_reason(reason : JoseErrorReason) -> A raise JoseError {
  raise JoseError(reason~)
}

///|
fn[A] invalid_token(description : String) -> A raise JoseError {
  raise JoseError(reason=InvalidToken(description~))
}

///|
fn[A] invalid_key(description : String) -> A raise JoseError {
  raise JoseError(reason=InvalidKey(description~))
}

///|
fn[A] invalid_argument(description : String) -> A raise JoseError {
  raise JoseError(reason=InvalidArgument(description~))
}

///|
/// Runs a raising computation as an `Outcome` (the public boundary).
fn[A] run_jose(
  f : () -> A raise JoseError,
) -> @Concurrent.Outcome[A, JoseError] {
  try f() catch {
    e => Failure(e)
  } noraise {
    a => Success(a)
  }
}

///|
/// Runs a raising async computation as an `Outcome`.
async fn[A] run_jose_async(
  f : async () -> A raise JoseError,
) -> @Concurrent.Outcome[A, JoseError] noraise {
  try f() catch {
    e => Failure(e)
  } noraise {
    a => Success(a)
  }
}

///|
/// Maps an error raised by a caller-supplied async function: a `JoseError` stays a
/// failure, cancellation becomes `Interrupted`, anything else a defect.
fn[A] error_outcome(
  err : Error,
  location : String,
) -> @Concurrent.Outcome[A, JoseError] {
  match err {
    JoseError(reason~) => Failure(JoseError(reason~))
    _ =>
      if @async.is_being_cancelled() {
        Interrupted(UserRequested("\{location} was cancelled"))
      } else {
        Defect({
          message: "\{location} raised \{@debug.to_string(err)}",
          location,
        })
      }
  }
}

///|
/// Re-types a non-success outcome. Callers handle `Success` first.
fn[A, B, E] recast(
  out : @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[B, E] {
  match out {
    Success(_) =>
      Defect({
        message: "unexpected success in a failure recast",
        location: "Jose",
      })
    Failure(e) => Failure(e)
    FailureWithCleanup(e, fs) => FailureWithCleanup(e, fs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, fs) => InterruptedWithCleanup(r, fs)
    Defect(d) => Defect(d)
  }
}

///|
/// Unwraps a synchronous `Outcome`, raising its failure. Synchronous operations
/// only produce `Success` and `Failure`; anything else is reported as a defect.
fn[A] get(out : @Concurrent.Outcome[A, JoseError]) -> A raise JoseError {
  match out {
    Success(a) => a
    Failure(e) | FailureWithCleanup(e, _) => raise e
    _ => invalid_argument("The operation was interrupted")
  }
}

///|
/// Maps a backend failure without exposing its message, which may describe secret
/// material: `InvalidKey` stays `InvalidKey`, other reasons become `CryptoFailed`.
fn crypto_failure(
  description : String,
  error : @Crypto.CryptoError,
) -> JoseError {
  match error.reason() {
    InvalidKey(_) => JoseError(reason=InvalidKey(description~))
    reason =>
      JoseError(
        reason=CryptoFailed(
          description~,
          module_name=error.module_name(),
          method_name=error.method_name(),
          reason=reason.tag(),
        ),
      )
  }
}

///|
/// Unwraps a Crypto outcome, mapping its failure with `crypto_failure`.
fn[A] crypto_get(
  description : String,
  out : @Concurrent.Outcome[A, @Crypto.CryptoError],
) -> A raise JoseError {
  match out {
    Success(a) => a
    Failure(e) | FailureWithCleanup(e, _) =>
      raise crypto_failure(description, e)
    _ => invalid_argument("The operation was interrupted")
  }
}

///|
/// Service instances for operations that never draw randomness (HMAC, AEAD and
/// CBC with caller-supplied nonces, key wrapping): the generator is never used.
fn no_random() -> @Crypto.SecureRandom {
  @Crypto.SecureRandom::deterministic(seed=0UL)
}

///|
/// The random source for RSA blinding on decryption: the system's, or
/// `no_random` on a target without entropy (the blinding factor also mixes in
/// the private key and the input, so it stays secret either way).
fn blinding_random() -> @Crypto.SecureRandom {
  match @Crypto.SecureRandom::system() {
    Success(r) => r
    _ => no_random()
  }
}

///|
/// Checks unpadded base64url, including the unused bits in the final character.
fn is_canonical_segment(segment : StringView) -> Bool {
  for c in segment {
    if !((c >= 'A' && c <= 'Z') ||
      (c >= 'a' && c <= 'z') ||
      (c >= '0' && c <= '9') ||
      c == '-' ||
      c == '_') {
      return false
    }
  }
  let n = segment.length()
  if n == 0 {
    return true
  }
  let last = segment[n - 1:].to_owned()
  match n % 4 {
    0 => true
    2 => "AQgw".contains(last)
    3 => "AEIMQUYcgkosw048".contains(last)
    _ => false
  }
}

///|
/// Decodes canonical unpadded base64url.
fn decode_segment(segment : StringView) -> Bytes? {
  if !is_canonical_segment(segment) {
    return None
  }
  if segment.length() == 0 {
    return Some(b"")
  }
  try @Encoding.Base64Url::decode(segment) catch {
    _ => None
  } noraise {
    bytes => Some(bytes)
  }
}

///|
/// Unpadded base64url encoding.
fn b64u(bytes : BytesView) -> String {
  @Encoding.Base64Url::encode(bytes)
}

///|
fn utf8(text : StringView) -> Bytes {
  @utf8.encode(text)
}

///|
/// Strict UTF-8 decoding: malformed input yields `None`.
fn utf8_text(bytes : BytesView) -> String? {
  try @utf8.decode(bytes) catch {
    _ => None
  } noraise {
    text => Some(text)
  }
}

///|

///|
/// Nesting bound for JOSE headers/claims/key documents.
let max_json_depth : Int32 = 32

///|
/// Whether `text` contains JSON nesting deeper than `max_depth`
/// (brackets outside strings only; malformed input still fails in
/// `@json.parse`). RC `@json.parse` no longer accepts a depth limit.
fn json_nesting_exceeds(text : String, max_depth : Int32) -> Bool {
  let mut depth = 0
  let mut in_string = false
  let mut escaped = false
  for ch in text {
    if in_string {
      if escaped {
        escaped = false
      } else if ch == '\\' {
        escaped = true
      } else if ch == '"' {
        in_string = false
      }
    } else if ch == '"' {
      in_string = true
    } else if ch == '[' || ch == '{' {
      depth += 1
      if depth > max_depth {
        return true
      }
    } else if ch == ']' || ch == '}' {
      depth -= 1
    }
  }
  false
}

///|
/// Parses a JSON object, rejecting duplicate member names (RFC 7515 section 4,
/// RFC 7519 section 4) and nesting deeper than `max_json_depth`.
fn parse_json_object_text(text : StringView) -> Map[String, Json]? {
  if json_nesting_exceeds(text.to_owned(), max_json_depth) {
    return None
  }
  let json = @json.parse(text, reject_duplicate_keys=true) catch {
    _ => return None
  }
  match json {
    Object(map) => Some(map)
    _ => None
  }
}

///|
/// Parses UTF-8 bytes as a JSON object (see `parse_json_object_text`).
fn parse_json_object(bytes : BytesView) -> Map[String, Json]? {
  match utf8_text(bytes) {
    Some(text) => parse_json_object_text(text)
    None => None
  }
}

///|
fn check_length(text : StringView, max_length : Int32) -> Unit raise JoseError {
  if max_length <= 0 {
    invalid_argument("max_length must be positive")
  }
  if text.length() > max_length {
    invalid_token("The input exceeds \{max_length} characters")
  }
}

///|
/// Splits a compact serialization into exactly `count` segments.
fn split_compact(
  token : String,
  count : Int32,
  max_length : Int32,
) -> Array[String] raise JoseError {
  check_length(token, max_length)
  let parts : Array[String] = []
  for part in token.split(".") {
    if parts.length() >= count {
      invalid_token("A compact serialization must have \{count} segments")
    }
    parts.push(part.to_owned())
  }
  if parts.length() != count {
    invalid_token("A compact serialization must have \{count} segments")
  }
  parts
}

///|
/// Header parameters defined by RFC 7515 and RFC 7516 / 7518. They cannot be named
/// in `crit` (RFC 7515 section 4.1.11).
let registered_header_names : Array[String] = [
  "alg", "jku", "jwk", "kid", "x5u", "x5c", "x5t", "x5t#S256", "typ", "cty", "crit",
  "enc", "zip", "epk", "apu", "apv", "iv", "tag", "p2s", "p2c",
]

///|
/// Validates `crit` in a received protected header (RFC 7515 section 4.1.11): a
/// non-empty array of distinct strings, none of them a registered parameter, each
/// present in the header and each in `recognized`. Returns the list.
fn check_received_crit(
  header : Map[String, Json],
  recognized : ArrayView[String],
) -> Array[String] raise JoseError {
  guard header.get("crit") is Some(value) else { return [] }
  guard value is Array(items) && items.length() > 0 else {
    invalid_token("The crit header parameter must be a non-empty array")
  }
  let names : Array[String] = []
  for item in items {
    guard item is String(name) else {
      invalid_token("The crit header parameter must list strings")
    }
    if names.contains(name) {
      invalid_token("The crit header parameter lists \{name} twice")
    }
    if registered_header_names.contains(name) {
      invalid_token(
        "The crit header parameter cannot list the registered parameter \{name}",
      )
    }
    if !header.contains(name) {
      invalid_token(
        "The crit header parameter lists \{name}, which is not in the header",
      )
    }
    if !recognized.contains(name) {
      invalid_token("The \{name} critical header parameter is not supported")
    }
    names.push(name)
  }
  names
}

///|
/// Reads an optional string member; `Err` when present but not a string.
fn optional_string(
  map : Map[String, Json],
  name : String,
) -> Result[String?, String] {
  match map.get(name) {
    None => Ok(None)
    Some(String(s)) => Ok(Some(s))
    Some(_) => Err(name)
  }
}

///|
/// Wraps a token in `Redacted`, so it never appears in logs by accident.
fn redact_token(token : String) -> @Config.Redacted[String] {
  @Config.Redacted::make(token, label="jose-token")
}

///|
/// Input accepted wherever a token is read: a plain `String` or a
/// `Redacted[String]` (Effect `string | Redacted<string>`).
pub trait JoseToken {
  fn token_text(Self) -> String
}

///|
pub impl JoseToken for String with fn token_text(self) {
  self
}

///|
pub impl JoseToken for @Config.Redacted[String] with fn token_text(self) {
  self.value()
}

///|
/// Big-endian 64-bit encoding.
fn be64(value : Int64) -> Bytes {
  Bytes::makei(8, i => ((value >> (56 - 8 * i)) & 0xffL).to_byte())
}

///|
fn bytes_concat(parts : ArrayView[BytesView]) -> Bytes {
  let buf = Buffer()
  for p in parts {
    buf.write_bytesview(p)
  }
  buf.to_bytes()
}
