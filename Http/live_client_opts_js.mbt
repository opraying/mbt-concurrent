/// - **Overlay**: raii-async — JS target live HTTP client options shim.

///|
/// Live HTTP client with configurable HTTP proxy and TLS root certificate
/// verification options (on `native`/`wasm` targets). On `js`, delegates to
/// `HttpClient::live` when no native-only TLS/proxy options are set, and fails
/// with `TransportError` otherwise.
pub fn HttpClient::live_with(
  headers? : Headers,
  proxy_url? : String,
  proxy_username? : String,
  proxy_password? : String,
  verify_tls? : Bool,
  custom_ca_pem_path? : String,
) -> HttpClient {
  let has_native_only = proxy_url is Some(_) ||
    proxy_username is Some(_) ||
    proxy_password is Some(_) ||
    verify_tls is Some(false) ||
    custom_ca_pem_path is Some(_)
  if !has_native_only {
    return HttpClient::live(headers?)
  }
  HttpClient::make((request, _scope) => {
    Failure(
      TransportError(
        method_=request.http_method,
        url=request.url_string(),
        description="HttpClient::live_with TLS/proxy options are not supported on the js target",
      ),
    )
  })
}
