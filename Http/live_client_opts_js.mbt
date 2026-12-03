/// - **Overlay**: raii-async — JS target live HTTP client connections (proxy and TLS options unsupported).

///|
/// Proxy and TLS options are not available on the js target.
fn live_transport_unsupported(t : LiveClientTransport) -> String? {
  if t.proxy_url is Some(_) ||
    t.proxy_username is Some(_) ||
    t.proxy_password is Some(_) ||
    !t.verify_tls ||
    t.custom_ca_pem_path is Some(_) {
    Some(
      "HttpClient::live TLS/proxy options are not supported on the js target",
    )
  } else {
    None
  }
}

///|
/// Open a connection to `origin` (system TLS roots, no proxy).
async fn live_open_connection(
  origin : String,
  headers : Map[@http.CaseInsensitiveString, String],
  _t : LiveClientTransport,
) -> @http.ClientConnection {
  @http.ClientConnection::ClientConnection(origin, headers~)
}

///|
/// On js `fetch` pools connections itself; `HttpClient::live` ignores pools.
fn live_pool_supported() -> Bool {
  false
}

///|
/// Never called on js (pooling is disabled there).
async fn live_open_pooled_connection(
  url : Url,
  _t : LiveClientTransport,
) -> LiveConn {
  { conn: @http.ClientConnection::ClientConnection(url.origin()), raw: None, }
}

///|
/// Errors of a connection that broke under a request.
fn live_stale_error(err : Error) -> Bool {
  match err {
    @io.ReaderError::UnexpectedEof => true
    @io.ReaderError::TransportError(_, ..) => true
    @io.WriterError::TransportError(_, ..) => true
    _ => false
  }
}

///|
/// `fetch` cannot hand over a connection, so upgrade requests are refused.
fn live_upgrade_unsupported() -> String? {
  Some(
    "HTTP/1.1 protocol upgrades are not supported on the js target: fetch cannot hand over the connection",
  )
}

///|
/// Raised by `live_upgrade_socket` on js.
priv suberror LiveUpgradeUnsupported {
  LiveUpgradeUnsupported
}

///|
/// Never reached on js: upgrade requests are refused before they are sent.
#warnings("-unused_async")
async fn live_upgrade_socket(
  _conn : @http.ClientConnection,
  _close : () -> Unit,
  _remote : @Net.SocketAddress?,
) -> @Net.Socket {
  raise LiveUpgradeUnsupported
}
