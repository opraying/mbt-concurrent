/// - **Overlay**: raii-async — Native and Wasm live HTTP client connections with HTTP proxy and TLS trust options.

///|
/// Every transport option is supported on native and wasm.
fn live_transport_unsupported(_t : LiveClientTransport) -> String? {
  None
}

///|
/// Open a connection to `origin` honouring the proxy and TLS options.
async fn live_open_connection(
  origin : String,
  headers : Map[@http.CaseInsensitiveString, String],
  t : LiveClientTransport,
) -> @http.ClientConnection {
  let proxy : @http.Proxy? = match t.proxy_url {
    Some(p_url) => {
      let username : StringView? = match t.proxy_username {
        Some(u) => Some(u[:])
        None => None
      }
      let password : StringView? = match t.proxy_password {
        Some(p) => Some(p[:])
        None => None
      }
      Some(@http.Proxy::Proxy(p_url, username?, password?))
    }
    None => None
  }
  let trust : @tls.TrustedRoot = match (t.verify_tls, t.custom_ca_pem_path) {
    (false, _) => @tls.TrustedRoot::NoVerification
    (_, Some(pem_path)) => @tls.TrustedRoot::CustomPemFile(pem_path)
    _ => @tls.TrustedRoot::SystemRoot
  }
  @http.ClientConnection::ClientConnection(origin, headers~, proxy?, trust~)
}
