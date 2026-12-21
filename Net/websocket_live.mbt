/// - **Overlay**: raii-async — Native and Wasm HTTP CONNECT proxy tunnel (plain or TLS) for the WebSocket client, over moonbitlang/core/async/socket and tls.

///|
/// The `CONNECT` request for a tunnel to `url`.
fn ws_connect_request(url : WebSocketUrl, proxy : WsProxy) -> Bytes {
  let host = if url.host.contains(":") { "[\{url.host}]" } else { url.host }
  let target = "\{host}:\{url.port}"
  let sb = StringBuilder()
  sb.write_string("CONNECT \{target} HTTP/1.1\r\nHost: \{target}\r\n")
  if proxy.authorization is Some(a) {
    sb.write_string("Proxy-Authorization: \{a}\r\n")
  }
  sb.write_string("\r\n")
  @utf8.encode(sb.to_string())
}

///|
/// Check the proxy's answer to `CONNECT`: a 2xx status with nothing after
/// the head (the tunnel is silent until the client speaks).
fn ws_check_connect_response(
  status : Int32,
  extra : Int32,
) -> Unit raise SocketError {
  if status < 200 || status > 299 {
    raise OpenError("proxy refused the CONNECT tunnel with status \{status}")
  }
  if extra > 0 {
    raise OpenError("proxy sent data before the tunnel was used")
  }
}

///|
/// Connect to the proxy, open a `CONNECT` tunnel to `url`'s host, and layer
/// TLS on it for `wss://`.
async fn ws_proxy_transport(
  url : WebSocketUrl,
  trust : TlsTrust,
  proxy : WsProxy,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  let addr_str = if proxy.host.contains(":") {
    "[\{proxy.host}]:\{proxy.port}"
  } else {
    "\{proxy.host}:\{proxy.port}"
  }
  let connected = @async.handle_cancellation(() => {
    let parsed : @socket.Addr? = try @socket.Addr::parse(addr_str) catch {
      _ => None
    } noraise {
      a => Some(a)
    }
    match parsed {
      Some(addr) => @socket.Tcp::connect(addr)
      None =>
        @socket.Tcp::connect_to_host(proxy.host, port=proxy.port.to_uint16())
    }
  }) catch {
    err =>
      return Failure(OpenError("proxy \{addr_str}: \{@debug.to_string(err)}"))
  }
  guard connected is Some(tcp) else {
    return Interrupted(UserRequested("WebSocketConn::connect cancelled"))
  }
  let tunnel = @async.handle_cancellation(() => {
    tcp.write(ws_connect_request(url, proxy)[:])
    let buf = Buffer(capacity=256)
    for ;; {
      guard tcp.read() is Some(chunk) else {
        raise OpenError("proxy closed the connection during CONNECT")
      }
      buf.write_bytesview(chunk)
      let bytes = buf.to_bytes()
      match WebSocketClientHandshake::parse_response_head(bytes[:]) {
        None => continue
        Some((status, _, consumed)) => {
          ws_check_connect_response(status, bytes.length() - consumed)
          break
        }
      }
    }
  }) catch {
    SocketError::_ as e => {
      tcp.close()
      return Failure(e)
    }
    err => {
      tcp.close()
      return Failure(
        OpenError("proxy CONNECT failed: \{@debug.to_string(err)}"),
      )
    }
  }
  if tunnel is None {
    tcp.close()
    return Interrupted(UserRequested("WebSocketConn::connect cancelled"))
  }
  let remote = from_core_addr(tcp.remote_addr())
  if !url.secure {
    return Success(wrap_tcp_socket(tcp, remote))
  }
  let core_trust : @tls.TrustedRoot = match trust {
    SystemRoot => SystemRoot
    NoVerification => NoVerification
    CustomPemFile(path) => CustomPemFile(path)
  }
  let upgraded = @async.handle_cancellation(() => {
    @tls.Tls::client(tcp, host=url.host, trust=core_trust)
  }) catch {
    err => {
      tcp.close()
      return Failure(UpgradeError(@debug.to_string(err)))
    }
  }
  guard upgraded is Some(tls) else {
    tcp.close()
    return Interrupted(UserRequested("WebSocketConn::connect cancelled"))
  }
  Success(wrap_tls_socket(tls, tcp, remote))
}
