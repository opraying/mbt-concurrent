/// - **Overlay**: builder-values — RFC 6455 opening handshake for both roles: server validation (Sec-WebSocket-Key/Accept, version 13, Upgrade/Connection tokens, Host, Origin policy, subprotocol and permessage-deflate negotiation) and the client request builder and 101 response validator.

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
/// `Sec-WebSocket-Accept`, the selected subprotocol and the negotiated
/// permessage-deflate parameters, if any.
#derive(Eq, @debug.Debug)
pub(all) struct WebSocketHandshake {
  accept : String
  protocol : String?
  deflate : WebSocketDeflate?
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
/// handshake: `Upgrade`, `Connection`, `Sec-WebSocket-Accept`, then
/// `Sec-WebSocket-Protocol` when a subprotocol was selected and
/// `Sec-WebSocket-Extensions` when permessage-deflate was negotiated.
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
  if self.deflate is Some(d) {
    out.push(("Sec-WebSocket-Extensions", d.to_header()))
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
/// Whether the comma-separated header `name` contains `token` (given in
/// lower case; compared ASCII case-insensitively). Shared by the server's
/// request validation and the client's response validation.
fn ws_has_token(
  headers : ArrayView[(String, String)],
  name : String,
  token : String,
) -> Bool {
  match ws_header(headers, name) {
    Some(v) => ws_tokens(v).iter().any(t => t.to_lower() == token)
    None => false
  }
}

///|
/// Whether `name`/`value` may be written as a header field: a non-empty
/// RFC 9110 token name and a value without CR, LF or NUL. Shared by the
/// client request builder and the server's 101 response headers.
fn ws_header_field_valid(name : String, value : String) -> Bool {
  !name.is_empty() &&
  name.iter().all(ws_is_tchar) &&
  !value.iter().any(c => c == '\r' || c == '\n' || c == '\u{0}')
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
/// continue). With `permessage_deflate` the first acceptable
/// permessage-deflate offer is accepted (see `WebSocketDeflate::negotiate`);
/// no other extension is ever accepted.
pub fn WebSocketHandshake::validate(
  http_method : StringView,
  headers : ArrayView[(String, String)],
  protocols~ : ArrayView[String] = [],
  check_origin? : (String?) -> Bool,
  permessage_deflate~ : Bool = false,
) -> WebSocketHandshake raise WebSocketHandshakeError {
  if http_method.to_owned().to_upper() != "GET" {
    raise WebSocketHandshakeError(
      status=405,
      reason="WebSocket handshake must use GET, not \{http_method}",
      headers=[("Allow", "GET")],
    )
  }
  if !ws_has_token(headers, "upgrade", "websocket") {
    raise WebSocketHandshakeError(
      status=400,
      reason="missing 'websocket' token in the Upgrade header",
      headers=[],
    )
  }
  if !ws_has_token(headers, "connection", "upgrade") {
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
  let deflate = if permessage_deflate {
    match ws_header(headers, "sec-websocket-extensions") {
      Some(v) => WebSocketDeflate::negotiate(v)
      None => None
    }
  } else {
    None
  }
  { accept: WebSocketHandshake::accept_key(key), protocol, deflate, }
}

///|
/// A `ws://` or `wss://` URL split for a client: the transport target
/// (`host` without IPv6 brackets, `port`, `secure` for TLS), the `Host` header
/// value (`authority`, the port omitted when it is the default) and the
/// request target (`path` with the query, `/` when empty).
#derive(Eq, @debug.Debug)
pub(all) struct WebSocketUrl {
  secure : Bool
  host : String
  port : Int32
  authority : String
  path : String
}

///|
fn ws_url_error(url : String, why : String) -> SocketError {
  OpenError("invalid WebSocket URL \{url}: \{why}")
}

///|
/// Parse a WebSocket URL (RFC 6455 section 3). The scheme (`ws` or `wss`)
/// is matched case-insensitively. Raises `OpenError` for another scheme, a
/// missing host, an invalid port, a fragment (not allowed by RFC 6455),
/// credentials (`user@host`; send an `Authorization` header instead), and
/// whitespace or control characters.
pub fn WebSocketUrl::parse(url : String) -> WebSocketUrl raise SocketError {
  guard url.find("://") is Some(sep) else {
    raise ws_url_error(url, "missing ws:// or wss:// scheme")
  }
  let scheme = url[:sep].to_owned().to_lower()
  let secure = match scheme {
    "ws" => false
    "wss" => true
    _ =>
      raise ws_url_error(
        url,
        "unsupported scheme \{scheme} (expected ws or wss)",
      )
  }
  let rest = url[sep + 3:].to_owned()
  for c in rest {
    if c.to_int() <= 0x20 || c.to_int() == 0x7F {
      raise ws_url_error(url, "whitespace or control character")
    }
  }
  if rest.contains("#") {
    raise ws_url_error(url, "fragments are not allowed")
  }
  let mut end = rest.length()
  for i, c in rest {
    if c == '/' || c == '?' {
      end = i
      break
    }
  }
  let authority = rest[:end].to_owned()
  let target = rest[end:].to_owned()
  if authority.contains("@") {
    raise ws_url_error(url, "credentials in the URL are not supported")
  }
  if authority.is_empty() {
    raise ws_url_error(url, "missing host")
  }
  let (host, port_text) = if authority.has_prefix("[") {
    guard authority.find("]") is Some(close) else {
      raise ws_url_error(url, "unterminated IPv6 literal")
    }
    let after = authority[close + 1:].to_owned()
    let port_text = if after.is_empty() {
      None
    } else if after.has_prefix(":") {
      Some(after[1:].to_owned())
    } else {
      raise ws_url_error(url, "unexpected text after the IPv6 literal")
    }
    (authority[1:close].to_owned(), port_text)
  } else {
    match authority.find(":") {
      Some(i) => (authority[:i].to_owned(), Some(authority[i + 1:].to_owned()))
      None => (authority, None)
    }
  }
  if host.is_empty() || (host.contains(":") && !authority.has_prefix("[")) {
    raise ws_url_error(url, "invalid host")
  }
  let default_port = if secure { 443 } else { 80 }
  let port = match port_text {
    None => default_port
    Some(p) => {
      if p.is_empty() ||
        p.length() > 5 ||
        !p.iter().all(c => c >= '0' && c <= '9') {
        raise ws_url_error(url, "invalid port \{p}")
      }
      let mut n = 0
      for c in p {
        n = n * 10 + (c.to_int() - '0'.to_int())
      }
      if n < 1 || n > 65535 {
        raise ws_url_error(url, "invalid port \{p}")
      }
      n
    }
  }
  let host_part = if authority.has_prefix("[") { "[\{host}]" } else { host }
  let authority = if port == default_port {
    host_part
  } else {
    "\{host_part}:\{port}"
  }
  let path = if target.is_empty() {
    "/"
  } else if target.has_prefix("?") {
    "/" + target
  } else {
    target
  }
  { secure, host, port, authority, path, }
}

///|
/// Header names a client may not set itself: the handshake owns them.
fn ws_reserved_request_header(name : String) -> Bool {
  match name.to_lower() {
    "upgrade"
    | "connection"
    | "sec-websocket-key"
    | "sec-websocket-version"
    | "sec-websocket-extensions"
    | "sec-websocket-protocol"
    | "sec-websocket-accept"
    | "content-length"
    | "transfer-encoding" => true
    _ => false
  }
}

///|
/// Largest response head (status line and headers) a client reads: 16 KiB.
const WS_MAX_RESPONSE_HEAD : Int32 = 16384

///|
/// The client side of an opening handshake (RFC 6455 section 4.1): the
/// `Sec-WebSocket-Key` nonce, the offered subprotocols (in preference order)
/// and the permessage-deflate offer.
#derive(Eq, @debug.Debug)
pub struct WebSocketClientHandshake {
  key : String
  protocols : Array[String]
  deflate : WebSocketDeflate?
}

///|
/// A handshake with an explicit `key` (the base64 of 16 random bytes; see
/// `WebSocketClientHandshake::random_key`), the subprotocols to offer and an
/// optional permessage-deflate offer.
pub fn WebSocketClientHandshake::new(
  key : String,
  protocols~ : ArrayView[String] = [],
  deflate? : WebSocketDeflate,
) -> WebSocketClientHandshake {
  { key, protocols: protocols.to_owned(), deflate, }
}

///|
/// A fresh `Sec-WebSocket-Key`: base64 of 16 bytes from `random`; `None`
/// when the source fails.
pub fn WebSocketClientHandshake::random_key(
  random : @Crypto.SecureRandom,
) -> String? {
  match random.random_bytes(16) {
    Success(b) => Some(@base64.encode(b[:]))
    _ => None
  }
}

///|
/// The HTTP/1.1 upgrade request for `url`: `GET <path>`, `Host`, `Upgrade`,
/// `Connection`, `Sec-WebSocket-Key`, `Sec-WebSocket-Version: 13`, then
/// `Sec-WebSocket-Protocol` and `Sec-WebSocket-Extensions` when offered, then
/// `headers` (a `Host` entry replaces the default one). Raises `OpenError`
/// for a header name that is not a token, a value with CR, LF or NUL, a
/// header the handshake owns (`Upgrade`, `Connection`, `Sec-WebSocket-*`,
/// `Content-Length`, `Transfer-Encoding`) and a subprotocol that is not a
/// token or is repeated.
pub fn WebSocketClientHandshake::request(
  self : WebSocketClientHandshake,
  url : WebSocketUrl,
  headers~ : ArrayView[(String, String)] = [],
) -> Bytes raise SocketError {
  let seen : Array[String] = []
  for p in self.protocols {
    if p.is_empty() || !p.iter().all(ws_is_tchar) {
      raise OpenError("invalid WebSocket subprotocol \{repr(p)}")
    }
    if seen.contains(p) {
      raise OpenError("repeated WebSocket subprotocol \{p}")
    }
    seen.push(p)
  }
  let mut host = url.authority
  let extra : Array[(String, String)] = []
  for pair in headers {
    let (name, value) = pair
    if !ws_header_field_valid(name, "") {
      raise OpenError("invalid header name \{repr(name)}")
    }
    if !ws_header_field_valid(name, value) {
      raise OpenError("invalid value for header \{name}")
    }
    if ws_reserved_request_header(name) {
      raise OpenError("header \{name} is set by the WebSocket handshake")
    }
    if name.to_lower() == "host" {
      host = value
    } else {
      extra.push(pair)
    }
  }
  let sb = StringBuilder()
  sb.write_string("GET \{url.path} HTTP/1.1\r\n")
  sb.write_string("Host: \{host}\r\n")
  sb.write_string("Upgrade: websocket\r\n")
  sb.write_string("Connection: Upgrade\r\n")
  sb.write_string("Sec-WebSocket-Key: \{self.key}\r\n")
  sb.write_string("Sec-WebSocket-Version: 13\r\n")
  if !self.protocols.is_empty() {
    sb.write_string("Sec-WebSocket-Protocol: \{self.protocols.join(", ")}\r\n")
  }
  if self.deflate is Some(d) {
    sb.write_string("Sec-WebSocket-Extensions: \{d.to_header()}\r\n")
  }
  for pair in extra {
    sb.write_string("\{pair.0}: \{pair.1}\r\n")
  }
  sb.write_string("\r\n")
  @utf8.encode(sb.to_string())
}

///|
/// Parse an HTTP/1.x response head at the start of `buf`: `None` until the
/// blank line arrives, else the status code, the headers (in order, values
/// trimmed) and the number of bytes the head took (what follows already
/// belongs to the WebSocket stream). Raises `UpgradeError` for a head
/// larger than 16 KiB, a malformed status line or header line, folded
/// headers, and more than 100 headers.
pub fn WebSocketClientHandshake::parse_response_head(
  buf : BytesView,
) -> (Int32, Array[(String, String)], Int32)? raise SocketError {
  guard ws_parse_head(buf, "response") is Some((status_line, headers, consumed)) else {
    return None
  }
  guard status_line.has_prefix("HTTP/1.") && status_line.length() >= 12 else {
    raise UpgradeError("malformed handshake status line \{repr(status_line)}")
  }
  let code_text = status_line[9:12].to_owned()
  guard status_line[8] == ' ' &&
    code_text.iter().all(c => c >= '0' && c <= '9') &&
    (status_line.length() == 12 || status_line[12] == ' ') else {
    raise UpgradeError("malformed handshake status line \{repr(status_line)}")
  }
  let mut status = 0
  for c in code_text {
    status = status * 10 + (c.to_int() - '0'.to_int())
  }
  Some((status, headers, consumed))
}

///|
/// Split an HTTP/1.x head at the start of `buf` into its first line and
/// headers; `None` until the blank line arrives.
fn ws_parse_head(
  buf : BytesView,
  what : String,
) -> (String, Array[(String, String)], Int32)? raise SocketError {
  let n = buf.length()
  let mut end = -1
  for i in 0..<(n - 3) {
    if buf[i] == b'\r' &&
      buf[i + 1] == b'\n' &&
      buf[i + 2] == b'\r' &&
      buf[i + 3] == b'\n' {
      end = i
      break
    }
  }
  if end < 0 {
    if n > WS_MAX_RESPONSE_HEAD {
      raise UpgradeError(
        "handshake \{what} head exceeds \{WS_MAX_RESPONSE_HEAD} bytes",
      )
    }
    return None
  }
  if end > WS_MAX_RESPONSE_HEAD {
    raise UpgradeError(
      "handshake \{what} head exceeds \{WS_MAX_RESPONSE_HEAD} bytes",
    )
  }
  // Header bytes are read as Latin-1, so any octet maps to one char.
  let sb = StringBuilder()
  for i in 0..<end {
    sb.write_char(buf[i].to_int().unsafe_to_char())
  }
  let lines = sb.to_string().split("\r\n").map(s => s.to_owned()).collect()
  let headers : Array[(String, String)] = []
  for i in 1..<lines.length() {
    let line = lines[i]
    if headers.length() >= 100 {
      raise UpgradeError("handshake \{what} has more than 100 headers")
    }
    guard line.find(":") is Some(colon) else {
      raise UpgradeError("malformed handshake header line \{repr(line)}")
    }
    let name = line[:colon].to_owned()
    if name.is_empty() || !name.iter().all(ws_is_tchar) {
      raise UpgradeError("malformed handshake header line \{repr(line)}")
    }
    headers.push((name, ws_trim(line[colon + 1:])))
  }
  Some((lines[0], headers, end + 4))
}

///|
/// Validate the server's answer (RFC 6455 section 4.1, RFC 7692 section
/// 7.1): status 101, `Upgrade: websocket`, `Connection: upgrade`, a single
/// `Sec-WebSocket-Accept` matching the key, a `Sec-WebSocket-Protocol` (if
/// any) that was offered, and a `Sec-WebSocket-Extensions` (if any) that
/// answers the offer (see `WebSocketDeflate::accept_response`). Returns the
/// accepted handshake; raises `UpgradeError` with the reason otherwise.
pub fn WebSocketClientHandshake::validate_response(
  self : WebSocketClientHandshake,
  status : Int32,
  headers : ArrayView[(String, String)],
) -> WebSocketHandshake raise SocketError {
  if status != 101 {
    raise UpgradeError(
      "server answered \{status} instead of 101 Switching Protocols",
    )
  }
  if !ws_has_token(headers, "upgrade", "websocket") {
    raise UpgradeError("handshake response lacks Upgrade: websocket")
  }
  if !ws_has_token(headers, "connection", "upgrade") {
    raise UpgradeError("handshake response lacks Connection: Upgrade")
  }
  let expected = WebSocketHandshake::accept_key(self.key)
  match ws_header(headers, "sec-websocket-accept") {
    Some(v) if ws_header_count(headers, "sec-websocket-accept") == 1 &&
      ws_trim(v) == expected => ()
    _ => raise UpgradeError("missing or wrong Sec-WebSocket-Accept")
  }
  let protocol = match ws_header(headers, "sec-websocket-protocol") {
    None => None
    Some(v) => {
      let p = ws_trim(v)
      if !self.protocols.contains(p) {
        raise UpgradeError(
          "server selected subprotocol \{repr(p)}, which was not offered",
        )
      }
      Some(p)
    }
  }
  let deflate = match
    WebSocketDeflate::accept_response(
      self.deflate,
      ws_header(headers, "sec-websocket-extensions"),
    ) {
    Ok(d) => d
    Err(reason) => raise UpgradeError(reason)
  }
  { accept: expected, protocol, deflate, }
}
