/// - **Overlay**: raii-async — Native and Wasm live HTTP client connections with HTTP proxy and TLS trust options, and pooled connections over a probe-able byte tunnel.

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

///|
/// Connection pooling is implemented on native and wasm.
fn live_pool_supported() -> Bool {
  true
}

///|
/// Raised when the proxy refuses the CONNECT tunnel.
#derive(Debug)
priv suberror LiveProxyRefused {
  LiveProxyRefused(Int32, String)
}

///|
/// Open a pooled connection: a raw byte tunnel to `url`'s host (a TCP
/// connection, or a CONNECT tunnel through the proxy) in passthrough mode,
/// with the HTTP (and TLS) connection layered on it. Keeping the tunnel lets
/// the pool probe an idle connection for EOF without disturbing TLS.
async fn live_open_pooled_connection(
  url : Url,
  t : LiveClientTransport,
) -> LiveConn {
  let https = url.protocol == "https:"
  let port = if url.port != "" {
    url.port
  } else if https {
    "443"
  } else {
    "80"
  }
  let authority = "\{url.hostname}:\{port}"
  let raw = match t.proxy_url {
    None => {
      let raw = @http.ClientConnection::ClientConnection("http://\{authority}")
      errdefer raw.close()
      raw.enter_passthrough_mode()
      raw
    }
    Some(proxy) => {
      let raw = @http.ClientConnection::ClientConnection(proxy)
      errdefer raw.close()
      let extra_headers : Map[@http.CaseInsensitiveString, String] = Map([])
      if t.proxy_username is Some(_) || t.proxy_password is Some(_) {
        let user = t.proxy_username.unwrap_or("")
        let pass = t.proxy_password.unwrap_or("")
        extra_headers[@http.CaseInsensitiveString("Proxy-Authorization")] = "Basic \{@base64.encode(@utf8.encode("\{user}:\{pass}"))}"
      }
      raw.request(Connect, authority, extra_headers~)
      let response = raw.end_request()
      guard response.code is (200..<300) else {
        raise LiveProxyRefused(response.code, response.reason)
      }
      raw.skip_response_body()
      raw.enter_passthrough_mode()
      raw
    }
  }
  errdefer raw.close()
  let trust : @tls.TrustedRoot = match (t.verify_tls, t.custom_ca_pem_path) {
    (false, _) => @tls.TrustedRoot::NoVerification
    (_, Some(pem_path)) => @tls.TrustedRoot::CustomPemFile(pem_path)
    _ => @tls.TrustedRoot::SystemRoot
  }
  let conn = @http.ClientConnection::ClientConnection(
    url.origin(),
    proxy=@http.Proxy::custom_tunnel((_host, _port) => raw),
    trust~,
  )
  { conn, raw: Some(raw), }
}

///|
/// Errors of a connection that broke under a request (EOF, reset, failed
/// write), as opposed to a malformed response.
fn live_stale_error(err : Error) -> Bool {
  match err {
    @io.ReaderError::UnexpectedEof => true
    @io.ReaderError::TransportError(_, ..) => true
    @io.WriterError::TransportError(_, ..) => true
    @os_error.OsError(_) => true
    _ => false
  }
}

///|
/// HTTP/1.1 protocol upgrades are supported on native and wasm.
fn live_upgrade_unsupported() -> String? {
  None
}

///|
/// Switch `conn` (after its `101` response head) to passthrough mode and
/// expose it as a raw byte socket; `close` closes the whole connection.
async fn live_upgrade_socket(
  conn : @http.ClientConnection,
  close : () -> Unit,
  remote : @Net.SocketAddress?,
) -> @Net.Socket {
  conn.enter_passthrough_mode()
  let closed : Ref[Bool] = { val: false, }
  @Net.Socket::make(
    read=() => {
      let res = @async.handle_cancellation(() => conn.read()) catch {
        err =>
          return if closed.val {
            Success(None)
          } else {
            Failure(ReadError(@debug.to_string(err)))
          }
      }
      match res {
        Some(chunk) => Success(chunk)
        None => Interrupted(UserRequested("upgraded connection read cancelled"))
      }
    },
    write=bytes => {
      let res = @async.handle_cancellation(() => {
        conn.write(bytes[:])
        conn.flush_partial_data()
      }) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(_) => Success(())
        None =>
          Interrupted(UserRequested("upgraded connection write cancelled"))
      }
    },
    close=() => {
      if !closed.val {
        closed.val = true
        close()
      }
    },
    is_closed=() => closed.val,
    remote_address?=remote,
  )
}
