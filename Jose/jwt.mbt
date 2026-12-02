/// - **Overlay**: builder-values — Effect-v4 `Jwt`: signed or encrypted compact JSON Web Tokens (RFC 7519) whose claims are encoded and decoded with a `Schema`, validated per RFC 7519 and RFC 8725.

///|
/// The registered claims of a JWT (Effect `Jwt.RegisteredClaims`): string `iss`,
/// `sub` and `jti`, the `aud` audiences (a single string reads as one), and finite
/// NumericDate `exp`, `nbf` and `iat` in seconds.
#derive(Eq, @debug.Debug)
pub struct RegisteredClaims {
  iss : String?
  sub : String?
  aud : Array[String]?
  exp : Double?
  nbf : Double?
  iat : Double?
  jti : String?
}

///|
/// The claim validation policy for a signed or encrypted JWT (Effect
/// `Jwt.VerifyOptions`).
pub struct JwtVerifyOptions {
  priv issuer : Array[String]?
  priv audience : Array[String]?
  priv subject : String?
  priv typ : String?
  priv clock_tolerance : @Concurrent.Duration
  priv max_token_age : @Concurrent.Duration?
  priv required_claims : Array[JwtClaim]
  priv critical : Array[String]
  priv max_length : Int32
  priv clock : @Concurrent.Clock?
}

///|
/// Build a validation policy.
///
/// - `issuer`: accepted `iss` values. `audience`: accepted audiences; the token's
///   `aud` must contain one. `subject`: the required `sub`.
/// - `typ`: expected `typ` header (RFC 8725 explicit typing); media types compare
///   case-insensitively and without the `application/` prefix.
/// - `clock_tolerance`: leeway for `exp`, `nbf` and `iat` (default zero).
/// - `max_token_age`: maximum age measured from `iat`, which becomes required.
/// - `required_claims`: registered claims that must be present (`exp` and `nbf` are
///   checked whenever present).
/// - `critical`: `crit` header extensions the caller processes itself.
/// - `max_length`: bound on the token (default `default_max_token_length`).
/// - `clock`: the current time (default the live wall clock).
pub fn JwtVerifyOptions::make(
  issuer? : ArrayView[String],
  audience? : ArrayView[String],
  subject? : String,
  typ? : String,
  clock_tolerance? : @Concurrent.Duration,
  max_token_age? : @Concurrent.Duration,
  required_claims? : ArrayView[JwtClaim],
  critical? : ArrayView[String],
  max_length? : Int32,
  clock? : @Concurrent.Clock,
) -> JwtVerifyOptions {
  {
    issuer: issuer.map(v => v.to_owned()),
    audience: audience.map(v => v.to_owned()),
    subject,
    typ,
    clock_tolerance: clock_tolerance.unwrap_or(@Concurrent.Duration::zero()),
    max_token_age,
    required_claims: match required_claims {
      Some(c) => c.to_owned()
      None => []
    },
    critical: match critical {
      Some(c) => c.to_owned()
      None => []
    },
    max_length: max_length.unwrap_or(default_max_token_length),
    clock,
  }
}

///|
/// A verified JWT: decoded application claims, its registered claims, the
/// authenticated protected header and the key that verified it (Effect
/// `Jwt.Verified`).
pub struct JwtVerified[A] {
  claims : A
  registered_claims : RegisteredClaims
  protected_header : JwsProtectedHeader
  key : JwsKey
}

///|
/// A decrypted and validated JWT, with its protected header and decryption key
/// (Effect `Jwt.Decrypted`).
pub struct JwtDecrypted[A] {
  claims : A
  registered_claims : RegisteredClaims
  protected_header : JweProtectedHeader
  key : JweKey
}

///|
/// The protected header and claims of a signed JWT that has not been verified
/// (Effect `Jwt.Unverified`).
pub struct JwtUnverified {
  protected_header : JwsProtectedHeader
  claims : Map[String, Json]
}

///|
/// A policy with durations read as seconds.
priv struct Policy {
  options : JwtVerifyOptions
  tolerance : Double
  max_age : Double?
}

///|
fn seconds_of(
  name : String,
  d : @Concurrent.Duration,
) -> Double raise JoseError {
  match d.to_millis() {
    Some(ms) if ms >= 0L && d.is_finite() => ms.to_double() / 1000.0
    _ => invalid_argument("\{name} must be a finite, non-negative duration")
  }
}

///|
/// Durations and options are checked before any cryptography.
fn read_policy(options : JwtVerifyOptions?) -> Policy raise JoseError {
  let options = options.unwrap_or(JwtVerifyOptions::make())
  if options.required_claims.contains(Typ) {
    invalid_argument("typ is a header parameter: use the typ option")
  }
  if options.max_length <= 0 {
    invalid_argument("max_length must be positive")
  }
  {
    options,
    tolerance: seconds_of("clock_tolerance", options.clock_tolerance),
    max_age: match options.max_token_age {
      Some(d) => Some(seconds_of("max_token_age", d))
      None => None
    },
  }
}

///|
fn[A] claim_failed(
  claim : JwtClaim,
  reason : ClaimFailure,
) -> A raise JoseError {
  raise_reason(ClaimValidationFailed(claim~, reason~))
}

///|
fn claim_string(
  claims : Map[String, Json],
  claim : JwtClaim,
) -> String? raise JoseError {
  match claims.get(claim.name()) {
    None => None
    Some(String(s)) => Some(s)
    Some(_) => claim_failed(claim, Invalid)
  }
}

///|
fn claim_date(
  claims : Map[String, Json],
  claim : JwtClaim,
) -> Double? raise JoseError {
  match claims.get(claim.name()) {
    None => None
    Some(Number(n, ..)) if n == n && n - n == 0.0 => Some(n)
    Some(_) => claim_failed(claim, Invalid)
  }
}

///|
/// Type-checks the registered claims, in Effect's order.
fn registered_claims(
  claims : Map[String, Json],
) -> RegisteredClaims raise JoseError {
  let iss = claim_string(claims, Iss)
  let sub = claim_string(claims, Sub)
  let aud = match claims.get("aud") {
    None => None
    Some(String(s)) => Some([s])
    Some(Array(items)) =>
      Some(
        items.map(item => {
          match item {
            String(s) => s
            _ => claim_failed(Aud, Invalid)
          }
        }),
      )
    Some(_) => claim_failed(Aud, Invalid)
  }
  let exp = claim_date(claims, Exp)
  let nbf = claim_date(claims, Nbf)
  let iat = claim_date(claims, Iat)
  let jti = claim_string(claims, Jti)
  { iss, sub, aud, exp, nbf, iat, jti, }
}

///|
fn media_type(value : String) -> String {
  let lower = value.to_lower()
  if lower.contains("/") {
    lower
  } else {
    "application/" + lower
  }
}

///|
fn RegisteredClaims::has(self : RegisteredClaims, claim : JwtClaim) -> Bool {
  match claim {
    Iss => self.iss is Some(_)
    Sub => self.sub is Some(_)
    Aud => self.aud is Some(_)
    Exp => self.exp is Some(_)
    Nbf => self.nbf is Some(_)
    Iat => self.iat is Some(_)
    Jti => self.jti is Some(_)
    Typ => false
  }
}

///|
/// Checks the registered claims and the `typ` header against the policy.
fn check_claims(
  claims : Map[String, Json],
  typ : String?,
  policy : Policy,
) -> RegisteredClaims raise JoseError {
  let registered = registered_claims(claims)
  let options = policy.options
  for claim in options.required_claims {
    if !registered.has(claim) {
      claim_failed(claim, Missing)
    }
  }
  match options.issuer {
    Some(accepted) =>
      match registered.iss {
        None => claim_failed(Iss, Missing)
        Some(iss) => if !accepted.contains(iss) { claim_failed(Iss, Mismatch) }
      }
    None => ()
  }
  match options.subject {
    Some(expected) =>
      match registered.sub {
        None => claim_failed(Sub, Missing)
        Some(sub) => if sub != expected { claim_failed(Sub, Mismatch) }
      }
    None => ()
  }
  match options.audience {
    Some(accepted) =>
      match registered.aud {
        None => claim_failed(Aud, Missing)
        Some(audiences) =>
          if !accepted.iter().any(a => audiences.contains(a)) {
            claim_failed(Aud, Mismatch)
          }
      }
    None => ()
  }
  match options.typ {
    Some(expected) =>
      match typ {
        Some(actual) if media_type(actual) == media_type(expected) => ()
        _ => claim_failed(Typ, Mismatch)
      }
    None => ()
  }
  let clock = match options.clock {
    Some(c) => c
    None => @Async.AsyncClock::live().as_clock()
  }
  let now = (clock.now_ms().to_double() / 1000.0).floor()
  let tolerance = policy.tolerance
  match registered.exp {
    Some(exp) if exp <= now - tolerance => claim_failed(Exp, Expired)
    _ => ()
  }
  match registered.nbf {
    Some(nbf) if nbf > now + tolerance => claim_failed(Nbf, NotYetValid)
    _ => ()
  }
  match policy.max_age {
    Some(max_age) =>
      match registered.iat {
        None => claim_failed(Iat, Missing)
        Some(iat) => {
          if iat > now + tolerance {
            claim_failed(Iat, Future)
          }
          if now - iat - tolerance > max_age {
            claim_failed(Iat, TooOld)
          }
        }
      }
    None => ()
  }
  registered
}

///|
fn claims_object(payload : BytesView) -> Map[String, Json] raise JoseError {
  match parse_json_object(payload) {
    Some(claims) => claims
    None => invalid_token("The JWT payload is not a JSON object")
  }
}

///|
/// Runs a JOSE step inside a JWT operation.
fn[A] jose_step(f : () -> A raise JoseError) -> A raise JwtError {
  f() catch {
    e => raise Jose(e)
  }
}

///|
fn[A] decode_claims(
  schema : @Schema.Schema[A],
  claims : Map[String, Json],
) -> A raise JwtError {
  schema.decode(Json::object(claims)) catch {
    e => raise Schema(e)
  }
}

///|
/// Encodes claims with the schema; they must be a JSON object whose registered
/// claims have the right types.
fn[A] encode_claims(
  schema : @Schema.Schema[A],
  claims : A,
) -> Bytes raise JwtError {
  let json = schema.encode(claims) catch { e => raise Schema(e) }
  jose_step(() => {
    guard json is Object(map) else {
      invalid_argument("The claims must encode to a JSON object")
    }
    ignore(registered_claims(map)) catch {
      _ =>
        invalid_argument(
          "The encoded claims have a registered claim of the wrong type",
        )
    }
    utf8(json.stringify())
  })
}

///|
fn[A] run_jwt(f : () -> A raise JwtError) -> @Concurrent.Outcome[A, JwtError] {
  try f() catch {
    e => Failure(e)
  } noraise {
    a => Success(a)
  }
}

///|
/// Encodes claims with a schema and signs them as a compact JWT (Effect
/// `Jwt.sign`). The encoded claims must be a JSON object whose registered claims
/// have the right types.
pub fn[A] Jwt::sign(
  schema : @Schema.Schema[A],
  claims : A,
  key : JwsKey,
  header? : JoseHeader,
) -> @Concurrent.Outcome[@Config.Redacted[String], JwtError] {
  run_jwt(() => {
    let payload = encode_claims(schema, claims)
    jose_step(() => redact_token(sign_compact(payload, key, header)))
  })
}

///|
/// Verifies a compact JWT with a key, checks its claims against the policy, and
/// decodes the claims with a schema (Effect `Jwt.verify`). The token is
/// authenticated first, then the registered claims and policy are checked, and only
/// then are the application claims decoded.
pub fn[A, T : JoseToken] Jwt::verify(
  schema : @Schema.Schema[A],
  token : T,
  key : JwsKey,
  options? : JwtVerifyOptions,
) -> @Concurrent.Outcome[JwtVerified[A], JwtError] {
  run_jwt(() => {
    let (verified, claims, registered_claims) = jose_step(() => {
      let policy = read_policy(options)
      let verified = verify_compact(
        token.token_text(),
        key,
        policy.options.critical,
        policy.options.max_length,
      )
      let claims = claims_object(verified.payload)
      let registered = check_claims(
        claims,
        verified.protected_header.typ,
        policy,
      )
      (verified, claims, registered)
    })
    {
      claims: decode_claims(schema, claims),
      registered_claims,
      protected_header: verified.protected_header,
      key: verified.key,
    }
  })
}

///|
/// Verifies a compact JWT with a public key resolved from `jwks`, checks its claims
/// and decodes them (Effect `Jwt.verifyWithKeySet`; see
/// `Jws::verify_with_key_set` for the algorithm rules).
pub async fn[A, T : JoseToken] Jwt::verify_with_key_set(
  schema : @Schema.Schema[A],
  token : T,
  jwks : Jwks,
  algorithms : ArrayView[JwsAlgorithm],
  options? : JwtVerifyOptions,
) -> @Concurrent.Outcome[JwtVerified[A], JwtError] noraise {
  let policy = match run_jose(() => read_policy(options)) {
    Success(p) => p
    other => return recast(other).map_error(e => JwtError::Jose(e))
  }
  let verified = match
    Jws::verify_with_key_set(
      token,
      jwks,
      algorithms,
      critical=policy.options.critical,
      max_length=policy.options.max_length,
    ) {
    Success(v) => v
    other => return recast(other).map_error(e => JwtError::Jose(e))
  }
  run_jwt(() => {
    let (claims, registered_claims) = jose_step(() => {
      let claims = claims_object(verified.payload)
      (claims, check_claims(claims, verified.protected_header.typ, policy))
    })
    {
      claims: decode_claims(schema, claims),
      registered_claims,
      protected_header: verified.protected_header,
      key: verified.key,
    }
  })
}

///|
/// Encodes claims with a schema and encrypts them as a compact JWE (Effect
/// `Jwt.encrypt`; see `Jwe::encrypt` for the options).
pub fn[A] Jwt::encrypt(
  schema : @Schema.Schema[A],
  claims : A,
  key : JweKey,
  random~ : @Crypto.SecureRandom,
  encryption? : JweEncryption,
  header? : JoseHeader,
  pbes2_count~ : Int32 = default_pbes2_count,
) -> @Concurrent.Outcome[@Config.Redacted[String], JwtError] {
  run_jwt(() => {
    let payload = encode_claims(schema, claims)
    jose_step(() => {
      redact_token(
        encrypt_compact(payload, key, random, encryption, header, pbes2_count),
      )
    })
  })
}

///|
fn[A] decrypt_jwt(
  schema : @Schema.Schema[A],
  token : String,
  options : JwtVerifyOptions?,
  encryptions : ArrayView[JweEncryption],
  max_pbes2_count : Int32,
  resolve : (JweProtectedHeader) -> JweKey raise JoseError,
) -> JwtDecrypted[A] raise JwtError {
  let (decrypted, claims, registered_claims) = jose_step(() => {
    let policy = read_policy(options)
    check_pbes2_limit(max_pbes2_count)
    let parsed = parse_jwe(
      token,
      policy.options.critical,
      policy.options.max_length,
    )
    let key = resolve(parsed.header)
    let decrypted = decrypt_parsed(parsed, key, encryptions, max_pbes2_count)
    let claims = claims_object(decrypted.plaintext)
    let registered = check_claims(
      claims,
      decrypted.protected_header.typ,
      policy,
    )
    (decrypted, claims, registered)
  })
  {
    claims: decode_claims(schema, claims),
    registered_claims,
    protected_header: decrypted.protected_header,
    key: decrypted.key,
  }
}

///|
/// Decrypts a compact JWE, checks its claims against the policy, and decodes them
/// with a schema (Effect `Jwt.decrypt`). The same policy as `verify` is applied
/// after authenticated decryption and before the schema runs.
pub fn[A, T : JoseToken] Jwt::decrypt(
  schema : @Schema.Schema[A],
  token : T,
  key : JweKey,
  options? : JwtVerifyOptions,
  encryptions~ : ArrayView[JweEncryption] = [],
  max_pbes2_count~ : Int32 = default_max_pbes2_count,
) -> @Concurrent.Outcome[JwtDecrypted[A], JwtError] {
  run_jwt(() => {
    decrypt_jwt(
      schema,
      token.token_text(),
      options,
      encryptions,
      max_pbes2_count,
      _ => key,
    )
  })
}

///|
/// Like `decrypt`, with the key chosen by `resolver` from the unauthenticated
/// header (use it only for key selection).
pub fn[A, T : JoseToken] Jwt::decrypt_with(
  schema : @Schema.Schema[A],
  token : T,
  resolver : (JweProtectedHeader) -> @Concurrent.Outcome[JweKey, JoseError],
  options? : JwtVerifyOptions,
  encryptions~ : ArrayView[JweEncryption] = [],
  max_pbes2_count~ : Int32 = default_max_pbes2_count,
) -> @Concurrent.Outcome[JwtDecrypted[A], JwtError] {
  run_jwt(() => {
    decrypt_jwt(
      schema,
      token.token_text(),
      options,
      encryptions,
      max_pbes2_count,
      header => get(resolver(header)),
    )
  })
}

///|
/// Reads the protected header and claims of a signed JWT without verifying it
/// (Effect `Jwt.decodeUnverified`). Nothing returned here is authenticated: use it
/// only to choose how to verify, never to authorize.
pub fn[T : JoseToken] Jwt::decode_unverified(
  token : T,
  critical~ : ArrayView[String] = [],
  max_length~ : Int32 = default_max_token_length,
) -> @Concurrent.Outcome[JwtUnverified, JoseError] {
  run_jose(() => {
    let parsed = parse_jws(token.token_text(), critical, max_length)
    { protected_header: parsed.header, claims: claims_object(parsed.payload), }
  })
}

///|
/// Namespace for JSON Web Token operations (Effect `effect/jose/Jwt`).
pub(all) struct Jwt {}
