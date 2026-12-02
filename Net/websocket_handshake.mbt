/// - **Overlay**: builder-values — RFC 6455 opening-handshake validation for servers: Sec-WebSocket-Key/Accept, version 13, Upgrade/Connection tokens, Host, Origin policy and subprotocol negotiation.

///|
/// The GUID appended to Sec-WebSocket-Key (RFC 6455 section 1.3).
const WS_ACCEPT_GUID : String = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

///|
/// Why a server refused a client's opening handshake: the HTTP `status` to
/// answer with (400 malformed, 403 origin refused, 405 not GET, 426
/// unsupported version), the `reason`, and extra response `headers` (426
/// carries `Sec-WebSocket-Version: 13`, 405 carries `Allow: GET`).
#derive(Eq, @debug.Debug)
pub(all) suberror WebSocketHandshakeError {
  WebSocketHandshakeError(
    status~ : Int32,
    reason~ : String,
    headers~ : Array[(String, String)],
  )
}

///|
pub impl Show for WebSocketHandshakeError with fn output(self, logger) {
  let WebSocketHandshakeError(status~, reason~, ..) = self
  logger.write_string("WebSocketHandshakeError(\{status}): \{reason}")
}

///|
/// An accepted opening handshake: the `accept` value of
/// `Sec-WebSocket-Accept` and the selected subprotocol, if any.
#derive(Eq, @debug.Debug)
pub(all) struct WebSocketHandshake {
  accept : String
  protocol : String?
}

///|
/// `Sec-WebSocket-Accept` for a `Sec-WebSocket-Key`: base64 of the SHA-1 of the
/// key followed by the RFC 6455 GUID.
pub fn WebSocketHandshake::accept_key(key : StringView) -> String {
  let input = @utf8.encode(key.to_owned() + WS_ACCEPT_GUID)
  @base64.encode(@Crypto.Digest::make().digest(Sha1, input[:])[:])
}

///|
/// The response headers of a `101 Switching Protocols` answer to this
/// handshake: `Upgrade`, `Connection`, `Sec-WebSocket-Accept` and, when a
/// subprotocol was selected, `Sec-WebSocket-Protocol`.
pub fn WebSocketHandshake::response_headers(
  self : WebSocketHandshake,
) -> Array[(String, String)] {
  let out = [
    ("Upgrade", "websocket"),
    ("Connection", "Upgrade"),
    ("Sec-WebSocket-Accept", self.accept),
  ]
  if self.protocol is Some(p) {
    out.push(("Sec-WebSocket-Protocol", p))
  }
  out
}

///|
/// Same-origin check used by default: true when the request has no `Origin`
/// (non-browser clients) or when the host (and port) of `origin` equals the
/// `Host` header, compared ASCII case-insensitively. `Origin: null` and an
/// origin without a host are refused.
pub fn WebSocketHandshake::same_origin(
  origin : String?,
  host : String?,
) -> Bool {
  guard origin is Some(o) else { return true }
  guard host is Some(h) else { return false }
  guard o.find("://") is Some(sep) else { return false }
  let rest = o[sep + 3:]
  let authority = match rest.find("/") {
    Some(i) => rest[:i]
    None => rest
  }
  authority.length() > 0 &&
  authority.to_owned().to_lower() == ws_trim(h).to_lower()
}

///|
fn ws_trim(s : StringView) -> String {
  s.trim(chars=" \t").to_owned()
}

///|
/// Value of header `name` (ASCII case-insensitive); repeated fields are
/// joined with ", " (RFC 9110 section 5.3).
fn ws_header(headers : ArrayView[(String, String)], name : String) -> String? {
  let mut out : String? = None
  for pair in headers {
    if pair.0.to_lower() == name {
      out = match out {
        None => Some(pair.1)
        Some(prev) => Some(prev + ", " + pair.1)
      }
    }
  }
  out
}

///|
/// Number of fields named `name`.
fn ws_header_count(
  headers : ArrayView[(String, String)],
  name : String,
) -> Int32 {
  let mut n = 0
  for pair in headers {
    if pair.0.to_lower() == name {
      n = n + 1
    }
  }
  n
}

///|
/// The comma-separated tokens of a header value, trimmed, empties dropped.
fn ws_tokens(value : String) -> Array[String] {
  let out : Array[String] = []
  for part in value.split(",") {
    let t = ws_trim(part)
    if t.length() > 0 {
      out.push(t)
    }
  }
  out
}

///|
/// Validate a client's opening handshake (RFC 6455 section 4.2.1) from the
/// request `method` and `headers` (any case; repeated fields are joined).
///
/// Checks, in order: the method is GET (405), `Upgrade` contains
/// `websocket` and `Connection` contains `upgrade` (400),
/// `Sec-WebSocket-Version` is 13 (426), there is exactly one
/// `Sec-WebSocket-Key` that is the base64 of 16 bytes (400), `Host` is
/// present (400), and the origin is accepted (403). `check_origin` receives
/// the `Origin` header; without it the same-origin policy
/// `WebSocketHandshake::same_origin` applies, which refuses cross-site
/// browser pages (Cross-Site WebSocket Hijacking) while non-browser clients,
/// which send no Origin, pass.
///
/// The subprotocol is the first of `protocols` (server preference order)
/// that the client offered in `Sec-WebSocket-Protocol`; when none matches,
/// the handshake succeeds without one (the client decides whether to
/// continue). No extension is negotiated.
pub fn WebSocketHandshake::validate(
  http_method : StringView,
  headers : ArrayView[(String, String)],
  protocols~ : ArrayView[String] = [],
  check_origin? : (String?) -> Bool,
) -> WebSocketHandshake raise WebSocketHandshakeError {
  if http_method.to_owned().to_upper() != "GET" {
    raise WebSocketHandshakeError(
      status=405,
      reason="WebSocket handshake must use GET, not \{http_method}",
      headers=[("Allow", "GET")],
    )
  }
  let has_token = (name : String, token : String) => {
    match ws_header(headers, name) {
      Some(v) => ws_tokens(v).iter().any(t => t.to_lower() == token)
      None => false
    }
  }
  if !has_token("upgrade", "websocket") {
    raise WebSocketHandshakeError(
      status=400,
      reason="missing 'websocket' token in the Upgrade header",
      headers=[],
    )
  }
  if !has_token("connection", "upgrade") {
    raise WebSocketHandshakeError(
      status=400,
      reason="missing 'upgrade' token in the Connection header",
      headers=[],
    )
  }
  match ws_header(headers, "sec-websocket-version") {
    Some(v) if ws_trim(v) == "13" => ()
    _ =>
      raise WebSocketHandshakeError(
        status=426,
        reason="unsupported Sec-WebSocket-Version (only 13 is supported)",
        headers=[("Sec-WebSocket-Version", "13")],
      )
  }
  let key = match ws_header(headers, "sec-websocket-key") {
    Some(k) if ws_header_count(headers, "sec-websocket-key") == 1 => ws_trim(k)
    _ =>
      raise WebSocketHandshakeError(
        status=400,
        reason="missing or repeated Sec-WebSocket-Key header",
        headers=[],
      )
  }
  let decoded = @base64.decode(key) catch {
    _ =>
      raise WebSocketHandshakeError(
        status=400,
        reason="Sec-WebSocket-Key is not valid base64",
        headers=[],
      )
  }
  if decoded.length() != 16 {
    raise WebSocketHandshakeError(
      status=400,
      reason="Sec-WebSocket-Key must encode 16 bytes",
      headers=[],
    )
  }
  let host = ws_header(headers, "host")
  if host is None {
    raise WebSocketHandshakeError(status=400, reason="missing Host header", headers=[])
  }
  let origin = ws_header(headers, "origin")
  let origin_ok = match check_origin {
    Some(f) => f(origin)
    None => WebSocketHandshake::same_origin(origin, host)
  }
  if !origin_ok {
    raise WebSocketHandshakeError(
      status=403,
      reason="WebSocket origin \{origin.unwrap_or("(none)")} is not allowed",
      headers=[],
    )
  }
  let offered = match ws_header(headers, "sec-websocket-protocol") {
    Some(v) => ws_tokens(v)
    None => []
  }
  let mut protocol : String? = None
  for p in protocols {
    if offered.contains(p) {
      protocol = Some(p)
      break
    }
  }
  { accept: WebSocketHandshake::accept_key(key), protocol, }
}
