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
async fn ws_connect(
  url : String,
  headers : ArrayView[(String, String)],
  scope : @Async.AsyncScope?,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  let hdr_map : Map[@http.CaseInsensitiveString, String] = Map([])
  for kv in headers {
    let (k, v) = kv
    hdr_map[@http.CaseInsensitiveString(k)] = v
  }
  let connected = @async.handle_cancellation(() => {
    @websocket.Conn::connect(url, headers=hdr_map)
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
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      raw.close()
    }
  }
  let conn = make_ws_conn(
    send_text=text => {
      if closed.val {
        return Failure(WriteError("websocket is closed"))
      }
      let res = @async.handle_cancellation(() => raw.send_text(text)) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(_) => Success(())
        None => {
          close_fn()
          Interrupted(UserRequested("WebSocketConn::send_text cancelled"))
        }
      }
    },
    send_bytes=bytes => {
      if closed.val {
        return Failure(WriteError("websocket is closed"))
      }
      let res = @async.handle_cancellation(() => raw.send_binary(bytes)) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(_) => Success(())
        None => {
          close_fn()
          Interrupted(UserRequested("WebSocketConn::send_bytes cancelled"))
        }
      }
    },
    ping=payload => {
      if closed.val {
        return Failure(WriteError("websocket is closed"))
      }
      let res = @async.handle_cancellation(() => raw.ping(msg=payload)) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(_) => Success(())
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
        let msg = raw.recv()
        match msg.kind {
          Text => WebSocketMessage::Text(msg.text.read_all())
          Binary => WebSocketMessage::Binary(msg.read_all())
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
        err =>
          return if closed.val {
            Success(None)
          } else {
            Failure(ReadError(@debug.to_string(err)))
          }
      }
      match res {
        Some(m) => Success(Some(m))
        None => {
          close_fn()
          Interrupted(UserRequested("WebSocketConn::recv cancelled"))
        }
      }
    },
    close=close_fn,
    is_closed=() => closed.val,
  )
  if scope is Some(s) {
    let _ = s.add_finalizer_or_run("Net.WebSocketConn(\{url})", _status => {
      conn.close()
      Ok(())
    })
  }
  Success(conn)
}
