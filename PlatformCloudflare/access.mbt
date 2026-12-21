///|
/// Verified Cloudflare Access JWT principal extracted from `Cf-Access-Jwt-Assertion` or Bearer token.
#derive(Eq, @debug.Debug)
pub(all) struct CfAccessPrincipal {
  email : String
  subject : String
  issuer : String
  algorithm : String
}

///|
let cf_access_default_cooldown : @Concurrent.Duration = @Concurrent.Duration::seconds(
  30L,
)

///|
let cf_access_default_timeout : @Concurrent.Duration = @Concurrent.Duration::seconds(
  5L,
)

///|
let cf_access_default_max_response_bytes : Int32 = 131072

///|
let cf_access_default_max_keys : Int32 = 64

///|
priv struct CfAccessJwksState {
  pending : Ref[@Async.Deferred[String, CfError]?]
  cached_jwks : Ref[(String, Int64)?]
  last_refresh_at : Ref[Int64?]
}

///|
fn CfAccessJwksState::new() -> CfAccessJwksState {
  { pending: Ref(None), cached_jwks: Ref(None), last_refresh_at: Ref(None), }
}

///|
/// Configuration for `CfAccess::verify_request`.
/// `expected_issuer` and `expected_audience` are mandatory to prevent cross-app JWT replay within a tenant.
pub struct CfAccessConfig {
  jwks_json : String?
  jwks_url : String?
  expected_issuer : String
  expected_audience : String
  cache_kv : KvNamespace?
  cache_key : String
  cache_ttl_sec : Int32
  clock_tolerance : @Concurrent.Duration
  max_token_age : @Concurrent.Duration?
  required_claims : Array[@Jose.JwtClaim]
  cooldown : @Concurrent.Duration
  timeout : @Concurrent.Duration
  max_response_bytes : Int32
  max_keys : Int32
  priv jwks_state : CfAccessJwksState
}

///|
/// Builds a `CfAccessConfig` enforcing non-empty `expected_issuer` and `expected_audience`.
/// Defaults require the `exp` claim and apply JWKS fetch guardrails (30s `kid`-miss cooldown,
/// 5s timeout, 128 KiB streaming body cap, 64 keys max, HTTPS-only, strict HTTP 200, no redirects).
pub fn CfAccessConfig::make(
  expected_issuer~ : String,
  expected_audience~ : String,
  jwks_json? : String,
  jwks_url? : String,
  cache_kv? : KvNamespace,
  cache_key~ : String = "cf_access_jwks_v1",
  cache_ttl_sec~ : Int32 = 300,
  clock_tolerance~ : @Concurrent.Duration = @Concurrent.Duration::zero(),
  max_token_age? : @Concurrent.Duration,
  required_claims? : ArrayView[@Jose.JwtClaim],
  cooldown~ : @Concurrent.Duration = cf_access_default_cooldown,
  timeout~ : @Concurrent.Duration = cf_access_default_timeout,
  max_response_bytes~ : Int32 = cf_access_default_max_response_bytes,
  max_keys~ : Int32 = cf_access_default_max_keys,
) -> CfAccessConfig {
  let claims = match required_claims {
    Some(c) => c.to_owned()
    None => [@Jose.JwtClaim::Exp]
  }
  {
    jwks_json,
    jwks_url,
    expected_issuer,
    expected_audience,
    cache_kv,
    cache_key,
    cache_ttl_sec,
    clock_tolerance,
    max_token_age,
    required_claims: claims,
    cooldown,
    timeout,
    max_response_bytes,
    max_keys,
    jwks_state: CfAccessJwksState::new(),
  }
}

///|
/// Derives `CfAccessConfig` from standard `CfEnv` variables (`CF_ACCESS_JWKS_JSON`,
/// `CF_ACCESS_JWKS_URL`, `CF_ACCESS_ISSUER`, `CF_ACCESS_AUD`).
pub fn CfAccessConfig::from_env(
  env : CfEnv,
  cache_kv? : KvNamespace,
  cache_key~ : String = "cf_access_jwks_v1",
  cache_ttl_sec~ : Int32 = 300,
  clock_tolerance~ : @Concurrent.Duration = @Concurrent.Duration::zero(),
  max_token_age? : @Concurrent.Duration,
  required_claims? : ArrayView[@Jose.JwtClaim],
  cooldown~ : @Concurrent.Duration = cf_access_default_cooldown,
  timeout~ : @Concurrent.Duration = cf_access_default_timeout,
  max_response_bytes~ : Int32 = cf_access_default_max_response_bytes,
  max_keys~ : Int32 = cf_access_default_max_keys,
) -> CfAccessConfig {
  let issuer = env.get_var("CF_ACCESS_ISSUER").unwrap_or("")
  let audience = env.get_var("CF_ACCESS_AUD").unwrap_or("")
  let jwks_url = match env.get_var("CF_ACCESS_JWKS_URL") {
    Some(u) if !u.trim().is_empty() => Some(u.trim().to_owned())
    _ =>
      if !issuer.trim().is_empty() {
        Some(
          issuer.trim().trim_end(chars="/").to_owned() + "/cdn-cgi/access/certs",
        )
      } else {
        None
      }
  }
  CfAccessConfig::make(
    expected_issuer=issuer,
    expected_audience=audience,
    jwks_json?=env.get_var("CF_ACCESS_JWKS_JSON"),
    jwks_url?,
    cache_kv?,
    cache_key~,
    cache_ttl_sec~,
    clock_tolerance~,
    max_token_age?,
    required_claims?,
    cooldown~,
    timeout~,
    max_response_bytes~,
    max_keys~,
  )
}

///|
/// Cloudflare Access JWT verification utilities powered by pure MoonBit `@Jose` (`ES256`/`RS256`).
pub(all) struct CfAccess {}

///|
fn check_jwks_url(url : String) -> CfError? {
  let parsed = @Http.Url::from_string(url) catch {
    _ =>
      return Some(
        JwtError(
          message="jwks_url must be an HTTPS URL without credentials or a fragment",
        ),
      )
  }
  if parsed.protocol != "https:" ||
    parsed.username != "" ||
    parsed.password != "" ||
    parsed.hash != "" ||
    url.contains("#") {
    return Some(
      JwtError(
        message="jwks_url must be an HTTPS URL without credentials or a fragment",
      ),
    )
  }
  None
}

///|
async fn verify_jwt_with_outcome(
  token : String,
  jwks_json : String,
  expected_issuer : String,
  expected_audience : String,
  clock : @Concurrent.Clock?,
  clock_tolerance : @Concurrent.Duration,
  max_token_age : @Concurrent.Duration?,
  required_claims : ArrayView[@Jose.JwtClaim],
) -> (@Concurrent.Outcome[CfAccessPrincipal, CfError], Bool) noraise {
  let clean_token = token.trim().to_owned()
  if clean_token.is_empty() {
    return (
      Failure(JwtError(message="empty Cf-Access-Jwt-Assertion token")),
      false,
    )
  }
  let clean_iss = expected_issuer.trim().to_owned()
  let clean_aud = expected_audience.trim().to_owned()
  if clean_iss.is_empty() {
    return (
      Failure(
        JwtError(
          message="expected_issuer must be non-empty for Cloudflare Access JWT verification",
        ),
      ),
      false,
    )
  }
  if clean_aud.is_empty() {
    return (
      Failure(
        JwtError(
          message="expected_audience must be non-empty to prevent cross-app JWT replay",
        ),
      ),
      false,
    )
  }
  let key_set = match @Jose.KeySet::parse(jwks_json) {
    Success(ks) => ks
    Failure(err) | FailureWithCleanup(err, _) =>
      return (
        Failure(JwtError(message="invalid JWKS: " + err.to_string())),
        false,
      )
    Interrupted(r) => return (Interrupted(r), false)
    InterruptedWithCleanup(r, c) => return (InterruptedWithCleanup(r, c), false)
    Defect(d) => return (Defect(d), false)
  }
  let jwks = @Jose.Jwks::make_local(key_set)
  let opts = @Jose.JwtVerifyOptions::make(
    issuer=[clean_iss][:],
    audience=[clean_aud][:],
    clock_tolerance~,
    max_token_age?,
    required_claims~,
    clock=clock.unwrap_or(CfWorker::clock()),
  )
  let verified = match
    @Jose.Jwt::verify_with_key_set(
      @Schema.Schema::json(),
      clean_token,
      jwks,
      [@Jose.JwsAlgorithm::ES256, @Jose.JwsAlgorithm::RS256],
      options=opts,
    ) {
    Success(v) => v
    Failure(err) | FailureWithCleanup(err, _) =>
      return (
        Failure(JwtError(message=err.message())),
        err is @Jose.JwtError::Jose(je) &&
        je.reason() is @Jose.JoseErrorReason::KeyNotFound,
      )
    Interrupted(r) => return (Interrupted(r), false)
    InterruptedWithCleanup(r, c) => return (InterruptedWithCleanup(r, c), false)
    Defect(d) => return (Defect(d), false)
  }
  let sub = verified.registered_claims.sub.unwrap_or("")
  let iss = verified.registered_claims.iss.unwrap_or("")
  let identity = match verified.claims {
    Object(map) =>
      match map.get("email") {
        Some(String(s)) if !s.trim().is_empty() => s.trim().to_owned()
        _ =>
          match map.get("common_name") {
            Some(String(cn)) if !cn.trim().is_empty() => cn.trim().to_owned()
            _ => sub
          }
      }
    _ => sub
  }
  if identity.trim().is_empty() {
    return (
      Failure(
        JwtError(
          message="JWT missing identity claim (email, common_name, or sub)",
        ),
      ),
      false,
    )
  }
  (
    Success({
      email: identity,
      subject: sub,
      issuer: iss,
      algorithm: verified.protected_header.alg.name(),
    }),
    false,
  )
}

///|
/// Verifies an Access JWT string against inline `jwks_json`, enforcing non-empty `expected_issuer` and `expected_audience`.
/// Requires the `exp` claim by default unless `required_claims` overrides it.
pub async fn CfAccess::verify_jwt(
  token : String,
  jwks_json : String,
  expected_issuer~ : String,
  expected_audience~ : String,
  clock? : @Concurrent.Clock,
  clock_tolerance~ : @Concurrent.Duration = @Concurrent.Duration::zero(),
  max_token_age? : @Concurrent.Duration,
  required_claims? : ArrayView[@Jose.JwtClaim],
) -> @Concurrent.Outcome[CfAccessPrincipal, CfError] noraise {
  let claims : Array[@Jose.JwtClaim] = match required_claims {
    Some(c) => c.to_owned()
    None => [@Jose.JwtClaim::Exp]
  }
  verify_jwt_with_outcome(
    token,
    jwks_json,
    expected_issuer,
    expected_audience,
    clock,
    clock_tolerance,
    max_token_age,
    claims[:],
  ).0
}

///|
fn extract_access_token(headers : @Http.Headers) -> String? {
  match headers.get("cf-access-jwt-assertion") {
    Some(v) if !v.trim().is_empty() => return Some(v.trim().to_owned())
    _ => ()
  }
  match headers.get("authorization") {
    Some(auth) => {
      let trimmed = auth.trim().to_owned()
      if trimmed.length() >= 7 && trimmed[:7].to_lower() == "bearer " {
        let tok = trimmed[7:].trim().to_owned()
        if !tok.is_empty() {
          return Some(tok)
        }
      }
    }
    None => ()
  }
  match headers.get("cookie") {
    Some(cookie_hdr) => {
      let jar = @Http.Cookies::parse_header(cookie_hdr)
      match jar.get("CF_Authorization") {
        Some(v) if !v.trim().is_empty() => return Some(v.trim().to_owned())
        _ => ()
      }
    }
    None => ()
  }
  None
}

///|
async fn fetch_jwks_once(
  url : String,
  client : @Http.HttpClient,
  max_response_bytes : Int32,
  max_keys : Int32,
) -> @Concurrent.Outcome[String, CfError] noraise {
  let resp = match client.get(url, accept_json=true) {
    Success(r) => r
    Failure(e) | FailureWithCleanup(e, _) =>
      return Failure(
        JwtError(message="JWKS fetch failed: " + Show::to_string(e)),
      )
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  if resp.status != 200 {
    return Failure(
      JwtError(message="JWKS endpoint returned HTTP " + resp.status.to_string()),
    )
  }
  if resp.request.url != url {
    return Failure(JwtError(message="JWKS response came from another URL"))
  }
  let body = Buffer()
  let mut too_large = false
  let read_outcome = resp
    .stream()
    .run_for_each_while(chunk => {
      if chunk.length() > max_response_bytes - body.length() {
        too_large = true
        return Success(false)
      }
      body.write_bytesview(chunk)
      Success(true)
    })
  if too_large {
    return Failure(
      JwtError(message="JWKS response exceeds \{max_response_bytes} bytes"),
    )
  }
  match read_outcome {
    Success(_) => ()
    Failure(e) | FailureWithCleanup(e, _) =>
      return Failure(
        JwtError(message="failed reading JWKS response: " + Show::to_string(e)),
      )
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  let fetched = @utf8.decode(body.to_bytes()) catch {
    _ =>
      return Failure(
        JwtError(message="remote JWKS response is not valid UTF-8"),
      )
  }
  // Validate JWKS BEFORE writing to KV so poison responses cannot brick auth
  let key_set = match @Jose.KeySet::parse(fetched) {
    Success(ks) => ks
    Failure(err) | FailureWithCleanup(err, _) =>
      return Failure(
        JwtError(message="remote JWKS failed validation: " + err.to_string()),
      )
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  if key_set.keys().length() > max_keys {
    return Failure(
      JwtError(message="remote JWKS has more than \{max_keys} keys"),
    )
  }
  Success(fetched)
}

///|
async fn fetch_and_validate_jwks(
  url : String,
  config : CfAccessConfig,
  http_client : @Http.HttpClient?,
  clock : @Concurrent.Clock?,
  is_refetch : Bool,
) -> @Concurrent.Outcome[String?, CfError] noraise {
  match check_jwks_url(url) {
    None => ()
    Some(e) => return Failure(e)
  }
  let timeout_ms = match config.timeout.to_millis() {
    Some(ms) if ms > 0L && config.timeout.is_finite() => ms
    _ =>
      return Failure(
        JwtError(message="timeout must be a finite, positive duration"),
      )
  }
  ignore(timeout_ms)
  let cooldown_ms = match config.cooldown.to_millis() {
    Some(ms) if ms >= 0L && config.cooldown.is_finite() => ms
    _ =>
      return Failure(
        JwtError(message="cooldown must be a finite, non-negative duration"),
      )
  }
  if config.max_response_bytes <= 0 {
    return Failure(
      JwtError(message="max_response_bytes must be a positive integer"),
    )
  }
  if config.max_keys <= 0 {
    return Failure(JwtError(message="max_keys must be a positive integer"))
  }
  let client = match http_client {
    Some(c) => c
    None =>
      return Failure(
        JwtError(
          message="http_client required to fetch remote JWKS from " + url,
        ),
      )
  }
  let state = config.jwks_state
  // Singleflight: coalesce concurrent fetches on this config
  match state.pending.val {
    Some(waiting) =>
      return match waiting.wait().to_outcome() {
        Success(fetched) => Success(Some(fetched))
        Failure(e) => Failure(e)
        FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    None => ()
  }
  let effective_clock = clock.unwrap_or(CfWorker::clock())
  let now = effective_clock.current_time_millis()
  if is_refetch {
    match state.last_refresh_at.val {
      Some(at) if now - at < cooldown_ms => return Success(None)
      _ => ()
    }
  }
  let result : @Async.Deferred[String, CfError] = @Async.Deferred::new()
  state.pending.val = Some(result)
  defer {
    if !result.is_done() {
      ignore(result.fail(JwtError(message="JWKS request was interrupted")))
    }
    match state.pending.val {
      Some(p) if physical_equal(p, result) => state.pending.val = None
      _ => ()
    }
  }
  let bounded = @Async.timeout_option(config.timeout, () => {
    fetch_jwks_once(url, client, config.max_response_bytes, config.max_keys)
  })
  let fetched = match bounded {
    Success(Some(v)) => v
    Success(None) => {
      let err = JwtError(message="JWKS request timed out")
      ignore(result.fail(err))
      return Failure(err)
    }
    Failure(e) => {
      ignore(result.fail(e))
      return Failure(e)
    }
    FailureWithCleanup(e, c) => {
      ignore(result.fail(e))
      return FailureWithCleanup(e, c)
    }
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  match config.cache_kv {
    Some(kv) =>
      match
        kv.put_text(
          config.cache_key,
          fetched,
          options=KvPutOptions::make(expiration_ttl=config.cache_ttl_sec),
        ) {
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
        Defect(d) => return Defect(d)
        _ => ()
      }
    None => ()
  }
  let done_at = effective_clock.current_time_millis()
  let ttl_ms = if config.cache_ttl_sec > 0 {
    config.cache_ttl_sec.to_int64() * 1000L
  } else {
    300_000L
  }
  state.cached_jwks.val = Some((fetched, done_at + ttl_ms))
  state.last_refresh_at.val = Some(done_at)
  ignore(result.succeed(fetched))
  Success(Some(fetched))
}

///|
/// Extracts Access token (`Cf-Access-Jwt-Assertion`, case-insensitive `Authorization: Bearer`,
/// or `CF_Authorization` cookie), resolves JWKS (inline, KV cache, or validated remote fetch with `kid` miss refresh),
/// and verifies the JWT enforcing `expected_issuer` & `expected_audience`.
pub async fn CfAccess::verify_request(
  headers : @Http.Headers,
  config : CfAccessConfig,
  http_client? : @Http.HttpClient,
  clock? : @Concurrent.Clock,
) -> @Concurrent.Outcome[CfAccessPrincipal, CfError] noraise {
  let token = match extract_access_token(headers) {
    Some(t) => t
    None =>
      return Failure(JwtError(message="missing Cf-Access-Jwt-Assertion header"))
  }
  let (initial_jwks, used_cache) = match config.jwks_json {
    Some(inline_json) if !inline_json.trim().is_empty() => (inline_json, false)
    _ => {
      let cached : String? = match config.cache_kv {
        Some(kv) =>
          match kv.get_text(config.cache_key) {
            Success(v) => v
            Interrupted(r) => return Interrupted(r)
            InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
            Defect(d) => return Defect(d)
            Failure(_) | FailureWithCleanup(_, _) => None
          }
        None => {
          let now = clock.unwrap_or(CfWorker::clock()).current_time_millis()
          match config.jwks_state.cached_jwks.val {
            Some((hit, expires_at)) if expires_at > now => Some(hit)
            _ => None
          }
        }
      }
      match cached {
        Some(hit) if !hit.trim().is_empty() => (hit, true)
        _ => {
          let url = match config.jwks_url {
            Some(u) if !u.trim().is_empty() => u
            _ =>
              return Failure(
                BindingNotFound(name="CF_ACCESS_JWKS_JSON / CF_ACCESS_JWKS_URL"),
              )
          }
          match
            fetch_and_validate_jwks(url, config, http_client, clock, false) {
            Success(Some(fetched)) => (fetched, false)
            Success(None) =>
              return Failure(JwtError(message="JWKS endpoint is cooling down"))
            Failure(e) => return Failure(e)
            FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
            Interrupted(i) => return Interrupted(i)
            InterruptedWithCleanup(i, c) => return InterruptedWithCleanup(i, c)
            Defect(d) => return Defect(d)
          }
        }
      }
    }
  }
  let (res, is_kid_miss) = verify_jwt_with_outcome(
    token,
    initial_jwks,
    config.expected_issuer,
    config.expected_audience,
    clock,
    config.clock_tolerance,
    config.max_token_age,
    config.required_claims[:],
  )
  if is_kid_miss && used_cache {
    match (config.jwks_url, http_client) {
      (Some(url), Some(_)) if !url.trim().is_empty() =>
        match fetch_and_validate_jwks(url, config, http_client, clock, true) {
          Success(Some(fresh_jwks)) =>
            return verify_jwt_with_outcome(
                token,
                fresh_jwks,
                config.expected_issuer,
                config.expected_audience,
                clock,
                config.clock_tolerance,
                config.max_token_age,
                config.required_claims[:],
              ).0
          Success(None) => return res
          Interrupted(i) => return Interrupted(i)
          InterruptedWithCleanup(i, c) => return InterruptedWithCleanup(i, c)
          Defect(d) => return Defect(d)
          Failure(_) | FailureWithCleanup(_, _) => return res
        }
      _ => ()
    }
  }
  res
}
