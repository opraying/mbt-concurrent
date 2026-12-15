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
}

///|
/// Builds a `CfAccessConfig` enforcing non-empty `expected_issuer` and `expected_audience`.
pub fn CfAccessConfig::make(
  expected_issuer~ : String,
  expected_audience~ : String,
  jwks_json? : String,
  jwks_url? : String,
  cache_kv? : KvNamespace,
  cache_key~ : String = "cf_access_jwks_v1",
  cache_ttl_sec~ : Int32 = 300,
) -> CfAccessConfig {
  {
    jwks_json,
    jwks_url,
    expected_issuer,
    expected_audience,
    cache_kv,
    cache_key,
    cache_ttl_sec,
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
  )
}

///|
/// Cloudflare Access JWT verification utilities powered by pure MoonBit `@Jose` (`ES256`/`RS256`).
pub(all) struct CfAccess {}

///|
async fn verify_jwt_with_outcome(
  token : String,
  jwks_json : String,
  expected_issuer : String,
  expected_audience : String,
  clock : @Concurrent.Clock?,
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
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      return (Failure(JwtError(message="interrupted parsing JWKS")), false)
    Defect(d) => return (Failure(JwtError(message=d.to_string())), false)
  }
  let jwks = @Jose.Jwks::make_local(key_set)
  let opts = @Jose.JwtVerifyOptions::make(
    issuer=[clean_iss][:],
    audience=[clean_aud][:],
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
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      return (Failure(JwtError(message="interrupted verifying JWT")), false)
    Defect(d) => return (Failure(JwtError(message=d.to_string())), false)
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
pub async fn CfAccess::verify_jwt(
  token : String,
  jwks_json : String,
  expected_issuer~ : String,
  expected_audience~ : String,
  clock? : @Concurrent.Clock,
) -> @Concurrent.Outcome[CfAccessPrincipal, CfError] noraise {
  verify_jwt_with_outcome(
    token, jwks_json, expected_issuer, expected_audience, clock,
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
async fn fetch_and_validate_jwks(
  url : String,
  http_client : @Http.HttpClient?,
  cache_kv : KvNamespace?,
  cache_key : String,
  cache_ttl_sec : Int32,
) -> @Concurrent.Outcome[String, CfError] noraise {
  let client = match http_client {
    Some(c) => c
    None =>
      return Failure(
        JwtError(
          message="http_client required to fetch remote JWKS from " + url,
        ),
      )
  }
  match client.get(url) {
    Success(resp) =>
      if resp.status < 200 || resp.status >= 300 {
        Failure(
          JwtError(
            message="JWKS endpoint returned HTTP " + resp.status.to_string(),
          ),
        )
      } else {
        match resp.text() {
          Success(fetched) => {
            // Validate JWKS BEFORE writing to KV so poison responses cannot brick auth
            match @Jose.KeySet::parse(fetched) {
              Success(_) => ()
              Failure(err) | FailureWithCleanup(err, _) =>
                return Failure(
                  JwtError(
                    message="remote JWKS failed validation: " + err.to_string(),
                  ),
                )
              Interrupted(_) | InterruptedWithCleanup(_, _) =>
                return Failure(
                  JwtError(message="interrupted validating remote JWKS"),
                )
              Defect(d) => return Failure(JwtError(message=d.to_string()))
            }
            match cache_kv {
              Some(kv) =>
                ignore(
                  kv.put_text(
                    cache_key,
                    fetched,
                    options=KvPutOptions::make(expiration_ttl=cache_ttl_sec),
                  ),
                )
              None => ()
            }
            Success(fetched)
          }
          Failure(e) | FailureWithCleanup(e, _) =>
            Failure(
              JwtError(
                message="failed reading JWKS response: " + Show::to_string(e),
              ),
            )
          Interrupted(_) | InterruptedWithCleanup(_, _) =>
            Failure(JwtError(message="interrupted reading JWKS"))
          Defect(d) => Failure(JwtError(message=d.to_string()))
        }
      }
    Failure(e) | FailureWithCleanup(e, _) =>
      Failure(JwtError(message="JWKS fetch failed: " + Show::to_string(e)))
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      Failure(JwtError(message="interrupted fetching JWKS"))
    Defect(d) => Failure(JwtError(message=d.to_string()))
  }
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
            _ => None
          }
        None => None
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
            fetch_and_validate_jwks(
              url,
              http_client,
              config.cache_kv,
              config.cache_key,
              config.cache_ttl_sec,
            ) {
            Success(fetched) => (fetched, false)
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
  )
  if is_kid_miss && used_cache {
    match (config.jwks_url, http_client) {
      (Some(url), Some(_)) if !url.trim().is_empty() =>
        match
          fetch_and_validate_jwks(
            url,
            http_client,
            config.cache_kv,
            config.cache_key,
            config.cache_ttl_sec,
          ) {
          Success(fresh_jwks) =>
            return verify_jwt_with_outcome(
                token,
                fresh_jwks,
                config.expected_issuer,
                config.expected_audience,
                clock,
              ).0
          _ => return res
        }
      _ => ()
    }
  }
  res
}
