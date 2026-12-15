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
/// Configuration for `CfAccess::verify_request`, supporting inline JWKS JSON or remote JWKS URL + KV cache.
pub struct CfAccessConfig {
  jwks_json : String?
  jwks_url : String?
  expected_issuer : String?
  expected_audience : String?
  cache_kv : KvNamespace?
  cache_key : String
  cache_ttl_sec : Int32
}

///|
/// Builds a `CfAccessConfig`.
pub fn CfAccessConfig::make(
  jwks_json? : String,
  jwks_url? : String,
  expected_issuer? : String,
  expected_audience? : String,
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
  let issuer = env.get_var("CF_ACCESS_ISSUER")
  let jwks_url = match env.get_var("CF_ACCESS_JWKS_URL") {
    Some(u) if !u.trim().is_empty() => Some(u.trim().to_owned())
    _ =>
      match issuer {
        Some(iss) if !iss.trim().is_empty() =>
          Some(
            iss.trim().trim_end(chars="/").to_owned() + "/cdn-cgi/access/certs",
          )
        _ => None
      }
  }
  CfAccessConfig::make(
    jwks_json?=env.get_var("CF_ACCESS_JWKS_JSON"),
    jwks_url?,
    expected_issuer?=issuer,
    expected_audience?=env.get_var("CF_ACCESS_AUD"),
    cache_kv?,
    cache_key~,
    cache_ttl_sec~,
  )
}

///|
/// Cloudflare Access JWT verification utilities powered by pure MoonBit `@Jose` (`ES256`/`RS256`).
pub(all) struct CfAccess {}

///|
/// Verifies an Access JWT string against inline `jwks_json`.
pub async fn CfAccess::verify_jwt(
  token : String,
  jwks_json : String,
  expected_issuer? : String,
  expected_audience? : String,
  clock? : @Concurrent.Clock,
) -> @Concurrent.Outcome[CfAccessPrincipal, CfError] noraise {
  let clean_token = token.trim().to_owned()
  if clean_token.is_empty() {
    return Failure(JwtError(message="empty Cf-Access-Jwt-Assertion token"))
  }
  let key_set = match @Jose.KeySet::parse(jwks_json) {
    Success(ks) => ks
    Failure(err) | FailureWithCleanup(err, _) =>
      return Failure(JwtError(message="invalid JWKS: " + err.to_string()))
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      return Failure(JwtError(message="interrupted parsing JWKS"))
    Defect(d) => return Failure(JwtError(message=d.to_string()))
  }
  let jwks = @Jose.Jwks::make_local(key_set)
  let iss_arr : ArrayView[String]? = match expected_issuer {
    Some(s) if !s.trim().is_empty() => Some([s.trim().to_owned()][:])
    _ => None
  }
  let aud_arr : ArrayView[String]? = match expected_audience {
    Some(s) if !s.trim().is_empty() => Some([s.trim().to_owned()][:])
    _ => None
  }
  let opts = @Jose.JwtVerifyOptions::make(
    issuer?=iss_arr,
    audience?=aud_arr,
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
      return Failure(JwtError(message=err.message()))
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      return Failure(JwtError(message="interrupted verifying JWT"))
    Defect(d) => return Failure(JwtError(message=d.to_string()))
  }
  let sub = verified.registered_claims.sub.unwrap_or("")
  let iss = verified.registered_claims.iss.unwrap_or("")
  let email = match verified.claims {
    Object(map) =>
      match map.get("email") {
        Some(String(s)) if !s.trim().is_empty() => s.trim().to_owned()
        _ => if !sub.is_empty() { sub } else { "authenticated@cf-access" }
      }
    _ => if !sub.is_empty() { sub } else { "authenticated@cf-access" }
  }
  Success({
    email,
    subject: sub,
    issuer: iss,
    algorithm: verified.protected_header.alg.name(),
  })
}

///|
fn extract_access_token(headers : @Http.Headers) -> String? {
  match headers.get("cf-access-jwt-assertion") {
    Some(v) if !v.trim().is_empty() => Some(v.trim().to_owned())
    _ =>
      match headers.get("authorization") {
        Some(auth) =>
          match auth.strip_prefix("Bearer ") {
            Some(tok) if !tok.trim().is_empty() => Some(tok.trim().to_owned())
            _ => None
          }
        None => None
      }
  }
}

///|
/// Extracts `Cf-Access-Jwt-Assertion` or `Authorization: Bearer` from `headers`, resolves JWKS
/// (inline `jwks_json`, KV cache, or HTTP fetch via `http_client`), and verifies the JWT.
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
  let jwks_json = match config.jwks_json {
    Some(inline_json) if !inline_json.trim().is_empty() => inline_json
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
        Some(hit) if !hit.trim().is_empty() => hit
        _ => {
          let url = match config.jwks_url {
            Some(u) if !u.trim().is_empty() => u
            _ =>
              return Failure(
                BindingNotFound(name="CF_ACCESS_JWKS_JSON / CF_ACCESS_JWKS_URL"),
              )
          }
          let client = match http_client {
            Some(c) => c
            None =>
              return Failure(
                JwtError(
                  message="http_client required to fetch remote JWKS from " +
                    url,
                ),
              )
          }
          match client.get(url) {
            Success(resp) =>
              if resp.status < 200 || resp.status >= 300 {
                return Failure(
                  JwtError(
                    message="JWKS endpoint returned HTTP " +
                      resp.status.to_string(),
                  ),
                )
              } else {
                match resp.text() {
                  Success(fetched) => {
                    match config.cache_kv {
                      Some(kv) =>
                        ignore(
                          kv.put_text(
                            config.cache_key,
                            fetched,
                            options=KvPutOptions::make(
                              expiration_ttl=config.cache_ttl_sec,
                            ),
                          ),
                        )
                      None => ()
                    }
                    fetched
                  }
                  Failure(e) | FailureWithCleanup(e, _) =>
                    return Failure(
                      JwtError(
                        message="failed reading JWKS response: " +
                          Show::to_string(e),
                      ),
                    )
                  Interrupted(_) | InterruptedWithCleanup(_, _) =>
                    return Failure(JwtError(message="interrupted reading JWKS"))
                  Defect(d) => return Failure(JwtError(message=d.to_string()))
                }
              }
            Failure(e) | FailureWithCleanup(e, _) =>
              return Failure(
                JwtError(message="JWKS fetch failed: " + Show::to_string(e)),
              )
            Interrupted(_) | InterruptedWithCleanup(_, _) =>
              return Failure(JwtError(message="interrupted fetching JWKS"))
            Defect(d) => return Failure(JwtError(message=d.to_string()))
          }
        }
      }
    }
  }
  CfAccess::verify_jwt(
    token,
    jwks_json,
    expected_issuer?=config.expected_issuer,
    expected_audience?=config.expected_audience,
    clock?,
  )
}
