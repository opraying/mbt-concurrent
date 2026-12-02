/// - **Overlay**: raii-async — Native and Wasm live RFC 6455 WebSocket client backed by moonbitlang/core/async/websocket.

///|
fn ws_close_code_to_int(code : @websocket.CloseCode) -> Int32 {
  match code {
    Normal => 1000
    GoingAway => 1001
    ProtocolError => 1002
    UnsupportedData => 1003
    Abnormal => 1006
    InvalidFramePayload => 1007
    PolicyViolation => 1008
    MessageTooBig => 1009
    MissingExtension => 1010
    InternalError => 1011
    Other(c) => c.to_int()
  }
}

///|
fn ws_close_code_from_int(code : Int32) -> @websocket.CloseCode {
  match code {
    1000 => Normal
    1001 => GoingAway
    1002 => ProtocolError
    1003 => UnsupportedData
    1006 => Abnormal
    1007 => InvalidFramePayload
    1008 => PolicyViolation
    1009 => MessageTooBig
    1010 => MissingExtension
    1011 => InternalError
    c => Other(c.to_uint16())
  }
}

///|
/// Outcome of one serialized `recv` step on a live connection.
priv enum WsRecvStep {
  Got(WebSocketMessage)
  ClosedLocally
  TooBig(Int32)
}

///|
/// Concatenate chunks read from one WebSocket message into a single `Bytes`.
fn ws_concat_chunks(chunks : Array[Bytes], total : Int32) -> Bytes {
  let buf = FixedArray::make(total, b'\x00')
  let mut off = 0
  for chunk in chunks {
    buf.blit_from_bytes(off, chunk, 0, chunk.length())
    off = off + chunk.length()
  }
  Bytes::from_array(buf[:])
}

///|
/// Split a normalized `ws(s)://host[:port]/path` URL into the HTTP origin
/// (`http(s)://host[:port]`) and the request path (`/` when absent).
fn ws_split_url(url : String) -> (String, String) {
  let sep = url.find("://").unwrap_or(0)
  let scheme = if url[:sep] == "wss" { "https" } else { "http" }
  let rest = url[sep + 3:]
  match rest.find("/") {
    Some(i) => ("\{scheme}://\{rest[:i]}", rest[i:].to_owned())
    None => ("\{scheme}://\{rest}", "/")
  }
}

///|
async fn ws_connect(
  url : String,
  headers : ArrayView[(String, String)],
  scope : @Async.AsyncScope?,
  max_message_size : Int32?,
  trust : TlsTrust?,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  let hdr_map : Map[@http.CaseInsensitiveString, String] = Map([])
  for kv in headers {
    let (k, v) = kv
    hdr_map[@http.CaseInsensitiveString(k)] = v
  }
  let connected = @async.handle_cancellation(() => {
    match trust {
      None => @websocket.Conn::connect(url, headers=hdr_map)
      Some(t) => {
        // `url` is already normalized to `ws://` / `wss://` with a host.
        let (http_origin, path) = ws_split_url(url)
        let core_trust : @tls.TrustedRoot = match t {
          SystemRoot => SystemRoot
          NoVerification => NoVerification
          CustomPemFile(file) => CustomPemFile(file)
        }
        let http_conn = @http.ClientConnection(http_origin, trust=core_trust)
        @websocket.Conn::from_http_client(
          http_conn,
          path,
          extra_headers=hdr_map,
        )
      }
    }
  }) catch {
    @websocket.WebSocketError::InvalidHandshake(msg) =>
      return Failure(UpgradeError(msg))
    @websocket.WebSocketError::HandshakeRejected(msg, _resp) =>
      return Failure(UpgradeError(msg))
    @websocket.WebSocketError::ConnectionClosed(code, reason) =>
      return Failure(
        CloseError(code=ws_close_code_to_int(code), reason=reason.unwrap_or("")),
      )
    @websocket.WebSocketError::ProtocolError(msg) =>
      return Failure(UpgradeError(msg))
    err => return Failure(OpenError(@debug.to_string(err)))
  }
  guard connected is Some(raw) else {
    return Interrupted(UserRequested("WebSocketConn::connect cancelled"))
  }
  let closed : Ref[Bool] = { val: false, }
  // Completed by close_fn so that pings waiting for a pong wake up on close.
  let closed_signal : @Async.Deferred[Unit, SocketError] = @Async.Deferred::new()
  // The upstream connection aborts the process if two messages are started at
  // once or a new message is received while another is half-read, so sends
  // and receives are each serialized here.
  let send_lock = @async.Mutex()
  let recv_lock = @async.Mutex()
  let pending_pings : Map[Bytes, Unit] = Map([])
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      raw.close()
      ignore(closed_signal.succeed(()))
    }
  }
  // Runs one write under the send lock. A failure or a cancellation in the middle
  // of a write leaves a partial frame on the wire, so the connection is closed.
  async fn locked_write(
    what : String,
    write : async () -> Unit,
  ) -> @Concurrent.Outcome[Unit, SocketError] noraise {
    if closed.val {
      return Failure(WriteError("websocket is closed"))
    }
    let writing : Ref[Bool] = { val: false, }
    let res = @async.handle_cancellation(() => {
      send_lock.acquire()
      defer send_lock.release()
      if closed.val {
        return false
      }
      writing.val = true
      write()
      true
    }) catch {
      err => {
        close_fn()
        return Failure(WriteError(@debug.to_string(err)))
      }
    }
    match res {
      Some(true) => Success(())
      Some(false) => Failure(WriteError("websocket is closed"))
      None => {
        if writing.val {
          close_fn()
        }
        Interrupted(UserRequested("WebSocketConn::\{what} cancelled"))
      }
    }
  }

  let conn = make_ws_conn(
    send_text=text => locked_write("send_text", () => raw.send_text(text)),
    send_bytes=bytes => locked_write("send_bytes", () => raw.send_binary(bytes)),
    ping=payload => {
      if closed.val {
        return Failure(WriteError("websocket is closed"))
      }
      let key = payload.to_owned()
      if pending_pings.contains(key) {
        return Failure(
          WriteError(
            "a ping with the same payload is already waiting for its pong",
          ),
        )
      }
      pending_pings[key] = ()
      defer pending_pings.remove(key)
      let res = @async.handle_cancellation(() => {
        @Async.race_first(
          [
            async fn() -> @Concurrent.Outcome[Unit, SocketError] {
              raw.ping(msg=payload) catch {
                err => {
                  close_fn()
                  return Failure(WriteError(@debug.to_string(err)))
                }
              }
              Success(())
            },
            async fn() -> @Concurrent.Outcome[Unit, SocketError] {
              ignore(closed_signal.wait())
              Failure(WriteError("websocket closed before the pong arrived"))
            },
          ][:],
        )
      }) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(out) => out
        None => {
          close_fn()
          Interrupted(UserRequested("WebSocketConn::ping cancelled"))
        }
      }
    },
    recv=() => {
      if closed.val {
        return Success(None)
      }
      let res = @async.handle_cancellation(() => {
        recv_lock.acquire()
        defer recv_lock.release()
        if closed.val {
          return ClosedLocally
        }
        let msg = raw.recv()
        match max_message_size {
          None =>
            match msg.kind {
              Text => Got(Text(msg.text.read_all()))
              Binary => Got(Binary(msg.read_all()))
            }
          Some(limit) => {
            let chunks : Array[Bytes] = []
            let mut total = 0
            while msg.read() is Some(chunk) {
              total = total + chunk.length()
              if total > limit {
                return TooBig(total)
              }
              chunks.push(chunk)
            }
            let payload = ws_concat_chunks(chunks, total)
            match msg.kind {
              // The upstream reader already validated the text frames as UTF-8.
              Text => Got(Text(@utf8.decode(payload)))
              Binary => Got(Binary(payload))
            }
          }
        }
      }) catch {
        @websocket.WebSocketError::ConnectionClosed(Normal, _)
        | @websocket.WebSocketError::ConnectionClosed(GoingAway, _) => {
          close_fn()
          return Success(None)
        }
        @websocket.WebSocketError::ConnectionClosed(code, reason) => {
          let was_closed = closed.val
          close_fn()
          return if was_closed {
            Success(None)
          } else {
            Failure(
              CloseError(
                code=ws_close_code_to_int(code),
                reason=reason.unwrap_or(""),
              ),
            )
          }
        }
        err => {
          let was_closed = closed.val
          close_fn()
          return if was_closed {
            Success(None)
          } else {
            Failure(ReadError(@debug.to_string(err)))
          }
        }
      }
      match res {
        Some(Got(m)) => Success(Some(m))
        Some(ClosedLocally) => Success(None)
        Some(TooBig(seen)) => {
          let limit = max_message_size.unwrap_or(0)
          let _ = @async.protect_from_cancel(() => {
            @async.with_timeout_opt(2000, () => {
              raw.send_close(code=MessageTooBig, reason="message too big")
            })
          }) catch {
            _ => None
          }
          close_fn()
          Failure(
            CloseError(
              code=1009,
              reason="message exceeds max_message_size \{limit} (received at least \{seen} bytes)",
            ),
          )
        }
        None => {
          close_fn()
          Interrupted(UserRequested("WebSocketConn::recv cancelled"))
        }
      }
    },
    close=close_fn,
    is_closed=() => closed.val,
    send_close=(code, reason) => {
      let reason_opt = if reason.is_empty() { None } else { Some(reason) }
      let out = locked_write("send_close", () => {
        raw.send_close(code=ws_close_code_from_int(code), reason?=reason_opt)
      })
      close_fn()
      out
    },
  )
  if scope is Some(s) {
    let _ = s.add_finalizer_or_run("Net.WebSocketConn(\{url})", _status => {
      conn.close()
      Ok(())
    })
  }
  Success(conn)
}
