/// - **Overlay**: raii-async — Native and Wasm live HTTP client with configurable HTTP proxy and TLS trust options.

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
  let proxy : @http.Proxy? = match proxy_url {
    Some(p_url) => {
      let username : StringView? = match proxy_username {
        Some(u) => Some(u[:])
        None => None
      }
      let password : StringView? = match proxy_password {
        Some(p) => Some(p[:])
        None => None
      }
      Some(@http.Proxy::Proxy(p_url, username?, password?))
    }
    None => None
  }
  let trust : @tls.TrustedRoot = match (verify_tls, custom_ca_pem_path) {
    (Some(false), _) => @tls.TrustedRoot::NoVerification
    (_, Some(pem_path)) => @tls.TrustedRoot::CustomPemFile(pem_path)
    _ => @tls.TrustedRoot::SystemRoot
  }
  HttpClient::make(async fn(request, scope) {
    let url = request.to_url() catch {
      err =>
        return Failure(
          InvalidUrlError(
            method_=request.http_method,
            url=request.url_string(),
            description=@debug.to_string(err),
          ),
        )
    }
    if url.protocol != "http:" && url.protocol != "https:" {
      return Failure(
        InvalidUrlError(
          method_=request.http_method,
          url=Url::to_string(url),
          description="unsupported protocol: \{url.protocol}",
        ),
      )
    }
    let full_url = Url::to_string(url)
    let origin = url.origin()
    let req_path = (if url.pathname == "" { "/" } else { url.pathname }) +
      url.search
    let conn_headers = match headers {
      Some(h) => to_core_headers(h, omit_content_length=true)
      None => Map([])
    }
    let omit_cl = match request.body {
      Empty => true
      BytesBody(_, ..) => false
      StreamBody(_, content_length~, ..) => content_length is None
    }
    let extra_headers = to_core_headers(
      live_body_headers(request, live_userinfo_headers(url, request.headers)),
      omit_content_length=omit_cl,
    )
    let conn_opt = @async.handle_cancellation(() => {
      @http.ClientConnection::ClientConnection(
        origin,
        headers=conn_headers,
        proxy?,
        trust~,
      )
    }) catch {
      err => return Failure(live_transport_error(request, full_url, err))
    }
    guard conn_opt is Some(conn) else {
      return Interrupted(
        UserRequested("HttpClient::live_with connect cancelled"),
      )
    }
    let req_opt = @async.handle_cancellation(() => {
      conn.request(
        to_core_method(request.http_method),
        req_path,
        extra_headers~,
      )
    }) catch {
      err => {
        conn.close()
        return Failure(live_transport_error(request, full_url, err))
      }
    }
    guard req_opt is Some(_) else {
      conn.close()
      return Interrupted(
        UserRequested("HttpClient::live_with request cancelled"),
      )
    }
    execute_live_connection(conn, request, full_url, scope)
  })
}
