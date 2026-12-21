/// - **Overlay**: raii-async — Tri-target server side of the RFC 6455 opening handshake over any byte Socket (WebSocketConn::accept), for WebSocket servers built on SocketServer without the HTTP stack.

///|
fn ws_reason_phrase(status : Int32) -> String {
  match status {
    400 => "Bad Request"
    403 => "Forbidden"
    405 => "Method Not Allowed"
    426 => "Upgrade Required"
    _ => "Error"
  }
}

///|
/// Parse a request head: method, target, headers, bytes consumed.
fn ws_parse_request_head(
  buf : BytesView,
) -> (String, String, Array[(String, String)], Int32)? raise SocketError {
  guard ws_parse_head(buf, "request") is Some((line, headers, consumed)) else {
    return None
  }
  let parts = line.split(" ").map(s => s.to_owned()).collect()
  guard parts.length() == 3 &&
    parts[0].length() > 0 &&
    parts[0].iter().all(ws_is_tchar) &&
    parts[1].length() > 0 &&
    parts[2].has_prefix("HTTP/1.") else {
    raise UpgradeError("malformed request line \{repr(line)}")
  }
  Some((parts[0], parts[1], headers, consumed))
}

///|
fn ws_head_bytes(
  status_line : String,
  headers : ArrayView[(String, String)],
) -> Bytes {
  let sb = StringBuilder()
  sb.write_string(status_line)
  sb.write_string("\r\n")
  for pair in headers {
    sb.write_string("\{pair.0}: \{pair.1}\r\n")
  }
  sb.write_string("\r\n")
  @utf8.encode(sb.to_string())
}

///|
async fn ws_accept_handshake(
  socket : Socket,
  group : @async.TaskGroup,
  protocols : ArrayView[String],
  check_origin : ((String?) -> Bool)?,
  headers : ArrayView[(String, String)],
  options : WebSocketOptions,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  for pair in headers {
    if !ws_header_field_valid(pair.0, pair.1) {
      socket.close()
      return Failure(OpenError("invalid response header \{repr(pair.0)}"))
    }
  }
  let (head, bytes) = match ws_read_head(socket, ws_parse_request_head) {
    Success(pair) => pair
    Failure(e) | FailureWithCleanup(e, _) => {
      socket.close()
      if @async.is_being_cancelled() {
        return Interrupted(UserRequested("WebSocketConn::accept cancelled"))
      }
      return Failure(e)
    }
    Interrupted(r) => {
      socket.close()
      return Interrupted(r)
    }
    InterruptedWithCleanup(r, c) => {
      socket.close()
      return InterruptedWithCleanup(r, c)
    }
    Defect(d) => {
      socket.close()
      return Defect(d)
    }
  }
  let (http_method, _target, request_headers, consumed) = head
  let refuse = async fn(
    status : Int32,
    reason : String,
    extra : Array[(String, String)],
  ) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
    let all = extra + [("Content-Length", "0"), ("Connection", "close")]
    ignore(
      socket.write(
        ws_head_bytes("HTTP/1.1 \{status} \{ws_reason_phrase(status)}", all),
      ),
    )
    socket.close()
    Failure(UpgradeError("refused WebSocket handshake (\{status}): \{reason}"))
  }
  let accepted = WebSocketHandshake::validate(
    http_method,
    request_headers,
    protocols~,
    check_origin?,
    permessage_deflate=options.permessage_deflate,
  ) catch {
    WebSocketHandshakeError(status~, reason~, headers~) =>
      return refuse(status, reason, headers)
  }
  let has_length = match ws_header(request_headers, "content-length") {
    Some(v) => ws_trim(v) != "0"
    None => false
  }
  let has_body = has_length ||
    ws_header(request_headers, "transfer-encoding") is Some(_)
  if has_body {
    return refuse(400, "a WebSocket handshake request has no body", [])
  }
  let response = ws_head_bytes(
    "HTTP/1.1 101 Switching Protocols",
    headers.to_owned() + accepted.response_headers(),
  )
  match socket.write(response) {
    Success(_) => ()
    Failure(e) | FailureWithCleanup(e, _) => {
      socket.close()
      return Failure(e)
    }
    Interrupted(r) | InterruptedWithCleanup(r, _) => {
      socket.close()
      return Interrupted(r)
    }
    Defect(d) => {
      socket.close()
      return Defect(d)
    }
  }
  let transport = ws_prefixed_socket(socket, bytes[consumed:].to_owned())
  Success(
    ws_start_engine(
      transport,
      Some(group),
      Server,
      options,
      accepted.protocol,
      accepted.deflate,
    ),
  )
}

///|
/// Run the server side of the opening handshake on a freshly accepted
/// transport `socket` (for example from `SocketServer::run`), then the
/// WebSocket protocol in `group` (see `WebSocketConn::from_socket`).
///
/// The request is read (head at most 16 KiB) and validated with
/// `WebSocketHandshake::validate`: `protocols` in server preference order,
/// `check_origin` (same-origin by default) and, with
/// `options.permessage_deflate`, RFC 7692 negotiation. `headers` are added to
/// the `101 Switching Protocols` response. A refused handshake is answered
/// with its status (400, 403, 405, 426), the socket closed and
/// `Failure(UpgradeError(_))` returned. `timeout` (default 30 s) bounds the
/// whole handshake, so a client that stalls cannot hold the socket
/// (`Failure(OpenError(_))` on expiry).
pub async fn WebSocketConn::accept(
  socket : Socket,
  group : @async.TaskGroup,
  protocols~ : ArrayView[String] = [],
  check_origin? : (String?) -> Bool,
  headers~ : ArrayView[(String, String)] = [],
  options~ : WebSocketOptions = WebSocketOptions::new(),
  timeout? : @Concurrent.Duration,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  let out = open_with_timeout(
    "WebSocketConn::accept",
    "peer",
    ws_open_timeout(timeout),
    () => {
      ws_accept_handshake(
        socket, group, protocols, check_origin, headers, options,
      )
    },
  )
  if !(out is Success(_)) {
    socket.close()
  }
  out
}
