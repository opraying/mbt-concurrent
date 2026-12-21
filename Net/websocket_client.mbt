/// - **Overlay**: raii-async — Tri-target RFC 6455 WebSocket client on the in-house engine (Effect Socket.makeWebSocket / makeWebSocketChannel): URL parsing, transport (TCP, TLS, HTTP CONNECT proxy), opening handshake over any Socket, and scoped connections.

///|
/// A Socket that first yields `prefix` (bytes read past the handshake head),
/// then reads from `inner`.
fn ws_prefixed_socket(inner : Socket, prefix : Bytes) -> Socket {
  if prefix.length() == 0 {
    return inner
  }
  let pending : Ref[Bytes?] = { val: Some(prefix), }
  Socket::make(
    read=() => {
      match pending.val {
        Some(b) => {
          pending.val = None
          Success(Some(b))
        }
        None => inner.read()
      }
    },
    write=chunk => inner.write(chunk),
    end=() => inner.end(),
    close=() => inner.close(),
    is_closed=() => inner.is_closed(),
    remote_address?=inner.remote_address(),
  )
}

///|
/// Read from `socket` until an HTTP head is complete, returning everything
/// read so far; `parse` decides (`None`: need more). The transport ending
/// first is an `UpgradeError`.
async fn[T] ws_read_head(
  socket : Socket,
  parse : (BytesView) -> T? raise SocketError,
) -> @Concurrent.Outcome[(T, Bytes), SocketError] noraise {
  let buf = Buffer(capacity=512)
  for ;; {
    match socket.read() {
      Success(Some(chunk)) => buf.write_bytesview(chunk)
      Success(None) =>
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("WebSocket handshake cancelled"))
        } else {
          return Failure(
            UpgradeError("connection closed during the WebSocket handshake"),
          )
        }
      Failure(e) | FailureWithCleanup(e, _) =>
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("WebSocket handshake cancelled"))
        } else {
          return Failure(e)
        }
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Failure(ReadError(d.message))
    }
    let bytes = buf.to_bytes()
    let parsed = parse(bytes[:]) catch { e => return Failure(e) }
    if parsed is Some(v) {
      return Success((v, bytes))
    }
  }
}

///|
/// The opening-handshake timeout: the given one, else 30 s, so a peer that
/// never answers cannot hold a connection attempt forever.
fn ws_open_timeout(timeout : @Concurrent.Duration?) -> @Concurrent.Duration? {
  match timeout {
    Some(d) => Some(d)
    None => Some(@Concurrent.Duration::seconds(30L))
  }
}

///|
/// Reject negative size limits.
fn ws_check_options(options : WebSocketOptions) -> Unit raise SocketError {
  if options.max_frame_size is Some(n) && n < 0 {
    raise OpenError("max_frame_size must be non-negative: \{n}")
  }
  if options.max_message_size is Some(n) && n < 0 {
    raise OpenError("max_message_size must be non-negative: \{n}")
  }
}

///|
/// The client handshake over a connected transport (the socket is closed
/// on failure).
async fn ws_client_handshake(
  socket : Socket,
  url : WebSocketUrl,
  group : @async.TaskGroup?,
  protocols : ArrayView[String],
  headers : ArrayView[(String, String)],
  options : WebSocketOptions,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  let fail = (e : SocketError) => {
    socket.close()
    @Concurrent.Outcome::Failure(e)
  }
  guard options.secure_random() is Some(random) else {
    return fail(
      OpenError(
        "no secure random source for the WebSocket key; pass WebSocketOptions random",
      ),
    )
  }
  guard WebSocketClientHandshake::random_key(random) is Some(key) else {
    return fail(OpenError("the secure random source failed"))
  }
  let hs = WebSocketClientHandshake::new(
    key,
    protocols~,
    deflate?=if options.permessage_deflate {
      Some(WebSocketDeflate::new())
    } else {
      None
    },
  )
  let request = hs.request(url, headers~) catch { e => return fail(e) }
  match socket.write(request) {
    Success(_) => ()
    Failure(e) | FailureWithCleanup(e, _) => return fail(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => {
      socket.close()
      return Interrupted(r)
    }
    Defect(d) => {
      socket.close()
      return Defect(d)
    }
  }
  let (head, bytes) = match
    ws_read_head(socket, WebSocketClientHandshake::parse_response_head) {
    Success(pair) => pair
    Failure(e) | FailureWithCleanup(e, _) => {
      if @async.is_being_cancelled() {
        socket.close()
        return Interrupted(UserRequested("WebSocketConn::connect cancelled"))
      }
      return fail(e)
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
  let (status, response_headers, consumed) = head
  let accepted = hs.validate_response(status, response_headers) catch {
    e => return fail(e)
  }
  let transport = ws_prefixed_socket(socket, bytes[consumed:].to_owned())
  Success(
    ws_start_engine(
      transport,
      group,
      Client,
      options,
      accepted.protocol,
      accepted.deflate,
    ),
  )
}

///|
/// Run the client side of the opening handshake over an already connected
/// transport `socket` (TCP, TLS, a proxy tunnel, or an in-memory
/// `Socket::pair`) for `url`, then the WebSocket protocol over it (Effect
/// `Socket.fromWebSocket` over a caller-acquired transport). Options are as in
/// `WebSocketConn::connect`; `url` only supplies the request target and
/// `Host` (its scheme is not acted on). The socket is closed when the
/// handshake fails.
pub async fn WebSocketConn::handshake(
  socket : Socket,
  url : String,
  group? : @async.TaskGroup,
  protocols~ : ArrayView[String] = [],
  headers~ : ArrayView[(String, String)] = [],
  options~ : WebSocketOptions = WebSocketOptions::new(),
  timeout? : @Concurrent.Duration,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  let parsed = WebSocketUrl::parse(url) catch {
    e => {
      socket.close()
      return Failure(e)
    }
  }
  ws_check_options(options) catch {
    e => {
      socket.close()
      return Failure(e)
    }
  }
  let out = open_with_timeout(
    "WebSocketConn::handshake",
    url,
    ws_open_timeout(timeout),
    () => {
      ws_client_handshake(socket, parsed, group, protocols, headers, options)
    },
  )
  if !(out is Success(_)) {
    socket.close()
  }
  out
}

///|
/// An HTTP proxy for `WebSocketConn::connect`: `http://host[:port]` (port 80
/// by default), with optional Basic credentials (read by the native/wasm
/// tunnel only, hence unused on js).
#warnings("-unused_field")
priv struct WsProxy {
  host : String
  port : Int32
  authorization : String?
}

///|
fn ws_parse_proxy(
  url : String,
  username : String?,
  password : String?,
) -> WsProxy raise SocketError {
  guard url.find("://") is Some(sep) &&
    url[:sep].to_owned().to_lower() == "http" else {
    raise OpenError("unsupported proxy URL \{url}: expected http://host[:port]")
  }
  let rest = url[sep + 3:].to_owned()
  let rest = if rest.has_suffix("/") {
    rest[:rest.length() - 1].to_owned()
  } else {
    rest
  }
  if rest.contains("/") || rest.contains("?") {
    raise OpenError("unsupported proxy URL \{url}: expected http://host[:port]")
  }
  let parsed = WebSocketUrl::parse("ws://" + rest) catch {
    _ => raise OpenError("invalid proxy URL \{url}")
  }
  let authorization = if username is None && password is None {
    None
  } else {
    let user = username.unwrap_or("")
    let pass = password.unwrap_or("")
    Some("Basic " + @base64.encode(@utf8.encode("\{user}:\{pass}")[:]))
  }
  { host: parsed.host, port: parsed.port, authorization, }
}

///|
/// Open the transport for `url`: TCP, TLS (`wss://`), or either through the
/// HTTP proxy.
async fn ws_open_transport(
  url : WebSocketUrl,
  trust : TlsTrust,
  proxy : WsProxy?,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  match proxy {
    Some(p) => ws_proxy_transport(url, trust, p)
    None =>
      if url.secure {
        tcp_connect_tls(url.host, url.port, true, None, trust, None)
      } else {
        tcp_connect(url.host, url.port, None)
      }
  }
}

///|
/// Open a WebSocket client connection to `url` (Effect
/// `Socket.makeWebSocket`): connect (TCP, or TLS for `wss://` with `trust`),
/// run the RFC 6455 opening handshake, then the WebSocket protocol on the
/// in-house engine (the same as the server's: limits, UTF-8 validation,
/// close codes, close handshake, secure masking).
///
/// - `group`: where the background reader, keepalive and idle timer run.
///   With it, pings are answered and the close handshake completes even when
///   nobody is receiving, and `options.keepalive_interval` /
///   `options.idle_timeout` apply. Without it each `recv` call reads the
///   transport itself (pings are answered and pongs delivered while some task
///   is in `recv`) and there are no timers.
/// - `protocols`: subprotocols to offer (`Sec-WebSocket-Protocol`); the server's
///   choice is `WebSocketConn::protocol`. A choice that was not offered fails.
/// - `headers`: extra request headers (`Origin`, `Authorization`, cookies, a
///   replacement `Host`); headers the handshake owns are refused.
/// - `options`: limits, timers, `permessage_deflate` (offer RFC 7692
///   compression), the random source; see `WebSocketOptions`.
/// - `timeout` (default 30 s): bounds the connect, TLS and HTTP handshakes
///   (Effect `openTimeout`); expiry returns `Failure(OpenError(_))`.
/// - `trust`: certificate policy of `wss://`: `SystemRoot` (default),
///   `NoVerification` (testing only), or `CustomPemFile(path)`.
/// - `proxy` (`http://host[:port]`), `proxy_username`, `proxy_password`: tunnel
///   through an HTTP proxy with `CONNECT` (Basic credentials when given), as
///   `@Http.HttpClient::live` does.
/// - `scope`: closing it closes the connection.
///
/// Malformed URLs and other schemes return `Failure(OpenError(_))`; a refused
/// or invalid handshake returns `Failure(UpgradeError(_))`. Any number of
/// tasks may send at once: frames are serialized. Supported on native and
/// wasm; the transport returns `UnsupportedError` on js, where
/// `WebSocketConn::handshake` over `Socket::pair` still works.
pub async fn WebSocketConn::connect(
  url : String,
  group? : @async.TaskGroup,
  protocols~ : ArrayView[String] = [],
  headers~ : ArrayView[(String, String)] = [],
  options~ : WebSocketOptions = WebSocketOptions::new(),
  timeout? : @Concurrent.Duration,
  trust~ : TlsTrust = SystemRoot,
  proxy? : String,
  proxy_username? : String,
  proxy_password? : String,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  let parsed = WebSocketUrl::parse(url) catch { e => return Failure(e) }
  ws_check_options(options) catch {
    e => return Failure(e)
  }
  let proxy = match proxy {
    Some(p) =>
      Some(
        ws_parse_proxy(p, proxy_username, proxy_password) catch {
          e => return Failure(e)
        },
      )
    None => None
  }
  let out = open_with_timeout(
    "WebSocketConn::connect",
    url,
    ws_open_timeout(timeout),
    () => {
      let transport = match ws_open_transport(parsed, trust, proxy) {
        Success(s) => s
        Failure(e) => return Failure(e)
        FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
        Defect(d) => return Defect(d)
      }
      ws_client_handshake(transport, parsed, group, protocols, headers, options)
    },
  )
  if out is Success(conn) && scope is Some(s) {
    let _ = s.add_finalizer_or_run("Net.WebSocketConn(\{url})", _status => {
      conn.close()
      Ok(())
    })
  }
  out
}

///|
/// Connect to `url` (all options as in `WebSocketConn::connect`), pass the
/// connection to `f`, and always close it on return, error, or
/// cancellation. The engine runs in a task group of its own, so pings are
/// answered and `options.keepalive_interval` applies while `f` runs: a peer
/// that sends nothing for an interval after a ping is dropped, `recv` fails
/// with `ReadError` and `with_connect` returns that `ReadError` whatever `f`
/// returned. When `f` returns with the connection still open, the close
/// handshake runs (Close 1000, bounded by `options.close_timeout`).
pub async fn[A] WebSocketConn::with_connect(
  url : String,
  f : async (WebSocketConn) -> @Concurrent.Outcome[A, SocketError],
  protocols~ : ArrayView[String] = [],
  headers~ : ArrayView[(String, String)] = [],
  options~ : WebSocketOptions = WebSocketOptions::new(),
  timeout? : @Concurrent.Duration,
  trust~ : TlsTrust = SystemRoot,
  proxy? : String,
  proxy_username? : String,
  proxy_password? : String,
) -> @Concurrent.Outcome[A, SocketError] noraise {
  let result : Ref[@Concurrent.Outcome[A, SocketError]?] = { val: None, }
  let ran = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let conn = match
        WebSocketConn::connect(
          url,
          group~,
          protocols~,
          headers~,
          options~,
          timeout?,
          trust~,
          proxy?,
          proxy_username?,
          proxy_password?,
        ) {
        Success(c) => c
        Failure(e) => {
          result.val = Some(Failure(e))
          return
        }
        FailureWithCleanup(e, c) => {
          result.val = Some(FailureWithCleanup(e, c))
          return
        }
        Interrupted(r) => {
          result.val = Some(Interrupted(r))
          return
        }
        InterruptedWithCleanup(r, c) => {
          result.val = Some(InterruptedWithCleanup(r, c))
          return
        }
        Defect(d) => {
          result.val = Some(Defect(d))
          return
        }
      }
      defer conn.close()
      let out = f(conn)
      result.val = Some(
        match (conn.keepalive_error_fn)() {
          Some(e) => Failure(e)
          None => out
        },
      )
      if !conn.is_closed() {
        ignore(conn.send_close())
      }
    })
  }) catch {
    err =>
      return Defect({
        message: "WebSocketConn::with_connect raised: \{@debug.to_string(err)}",
        location: "WebSocketConn::with_connect",
      })
  }
  match (ran, result.val) {
    (Some(_), Some(out)) => out
    _ => Interrupted(UserRequested("WebSocketConn::with_connect cancelled"))
  }
}

///|
/// A bidirectional byte `@Stream.Channel` over a WebSocket client connection
/// to `url` (Effect `Socket.makeWebSocketChannel`): the connection opens when
/// the channel starts (options as in `WebSocketConn::connect`), received text
/// and binary messages are emitted as bytes, written chunks are sent as
/// binary messages, and ending the input closes the connection with Close
/// 1000. Opening failures halt the channel with the `SocketError`.
pub fn WebSocketConn::make_channel(
  url : String,
  protocols~ : ArrayView[String] = [],
  headers~ : ArrayView[(String, String)] = [],
  options~ : WebSocketOptions = WebSocketOptions::new(),
  timeout? : @Concurrent.Duration,
  trust~ : TlsTrust = SystemRoot,
  proxy? : String,
  proxy_username? : String,
  proxy_password? : String,
) -> @Stream.Channel[Bytes, Bytes, SocketError, SocketError, Unit, Unit] {
  let headers = headers.to_owned()
  let protocols = protocols.to_owned()
  @Stream.Channel::unwrap(async fn() {
    WebSocketConn::connect(
      url,
      protocols=protocols[:],
      headers=headers[:],
      options~,
      timeout?,
      trust~,
      proxy?,
      proxy_username?,
      proxy_password?,
    ).map(conn => conn.to_socket().to_channel())
  })
}
