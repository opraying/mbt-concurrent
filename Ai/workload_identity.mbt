/// - **Overlay**: constructor-arg — Effect-v4 `WorkloadIdentity` token-exchange configuration and URL checks.

///|
/// Configuration for exchanging a workload identity token at a token URL
/// (Effect `WorkloadIdentity.make`).
#derive(Eq, @debug.Debug)
pub(all) struct WorkloadIdentity {
  token_url : String
  default_expires_in : @Concurrent.Duration?
}

///|
/// Validate a token-exchange URL: it must be `http` or `https` and include a
/// host (Effect `WorkloadIdentity` internal `checkTokenUrl`).
pub fn check_token_url(token_url : String) -> Unit raise AiError {
  let ok = token_url.has_prefix("https://") || token_url.has_prefix("http://")
  if !ok {
    raise (
      AiError::make(
        source="WorkloadIdentity",
        operation="make",
        reason=InvalidUserInputError(
          description="tokenUrl must be an http or https URL",
        ),
      ),
    )
  }
  let rest = if token_url.has_prefix("https://") {
    token_url[8:].to_owned()
  } else {
    token_url[7:].to_owned()
  }
  if rest.length() == 0 || rest.has_prefix("/") || rest.has_prefix("?") ||
    rest.has_prefix("#") {
    raise (
      AiError::make(
        source="WorkloadIdentity",
        operation="make",
        reason=InvalidUserInputError(description="tokenUrl must include a host"),
      ),
    )
  }
}

///|
/// Create a workload-identity exchange configuration (Effect
/// `WorkloadIdentity.make`). `default_expires_in` must be a positive finite
/// duration when set. HTTP exchange itself is performed by the caller with
/// `@Http.HttpClient`; this constructor only validates the configuration.
pub fn WorkloadIdentity::make(
  token_url~ : String,
  default_expires_in? : @Concurrent.Duration,
) -> WorkloadIdentity raise AiError {
  check_token_url(token_url)
  if default_expires_in is Some(d) {
    if d.to_millis().unwrap_or(0L) <= 0L {
      abort("`defaultExpiresIn` must be a positive finite duration")
    }
  }
  { token_url, default_expires_in, }
}

///|
/// Build a JSON token-exchange POST body that carries `identity_token`.
/// Callers attach this body to a `POST` of `token_url` (Effect
/// `exchangeRequest` helper).
pub fn WorkloadIdentity::exchange_body(
  self : WorkloadIdentity,
  identity_token : String,
) -> Json {
  ignore(self)
  Json::object({
    "grant_type": Json::string(
      "urn:ietf:params:oauth:grant-type:token-exchange",
    ),
    "subject_token": Json::string(identity_token),
    "subject_token_type": Json::string(
      "urn:ietf:params:oauth:token-type:jwt",
    ),
  })
}
