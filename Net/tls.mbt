/// - **Overlay**: raii-async — Tri-target TLS trust configuration and scoped client TLS Socket constructors.

///|
/// Trust verification policy for client TLS connections.
#derive(Eq, @debug.Debug)
pub(all) enum TlsTrust {
  /// Verify server certificates against the operating system root trust store.
  SystemRoot
  /// Disable server certificate verification (for local testing only).
  NoVerification
  /// Verify server certificates against a custom PEM CA bundle file path.
  CustomPemFile(String)
}

///|
/// Write a human-readable representation of this TlsTrust policy to `logger`.
pub fn TlsTrust::output(self : TlsTrust, logger : &Logger) -> Unit {
  match self {
    SystemRoot => logger.write_string("TlsTrust::SystemRoot")
    NoVerification => logger.write_string("TlsTrust::NoVerification")
    CustomPemFile(path) =>
      logger.write_string("TlsTrust::CustomPemFile(\{path})")
  }
}

///|
pub impl Show for TlsTrust with fn output(self, logger) {
  self.output(logger)
}

///|
/// Open a TLS client Socket to `host:port`. When `scope` is given, registers a
/// finalizer so closing the scope closes both TLS and TCP resources.
/// TCP connection failures return `Failure(OpenError(_))`; handshake and certificate
/// verification failures return `Failure(UpgradeError(_))`.
/// Supported on native and wasm; returns `UnsupportedError` on js.
pub async fn Socket::connect_tls(
  host : String,
  port : Int32,
  sni~ : Bool = true,
  server_name? : String,
  trust~ : TlsTrust = SystemRoot,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  tcp_connect_tls(host, port, sni, server_name, trust, scope)
}

///|
/// `Socket::connect_tls` bounded by `timeout` (Effect `openTimeout`), covering the TCP
/// connect plus the TLS handshake; expiry cancels the attempt and returns
/// `Failure(OpenError(_))`.
pub async fn Socket::connect_tls_with_timeout(
  host : String,
  port : Int32,
  timeout : @Concurrent.Duration,
  sni~ : Bool = true,
  server_name? : String,
  trust~ : TlsTrust = SystemRoot,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  open_with_timeout("Socket::connect_tls", "\{host}:\{port}", Some(timeout), () => {
    tcp_connect_tls(host, port, sni, server_name, trust, scope)
  })
}

///|
/// Connect to `host:port` over TLS (see `Socket::connect_tls` for error mapping),
/// pass the Socket to `f`, and always close the socket on return, error, or
/// cancellation.
pub async fn[A] Socket::with_connect_tls(
  host : String,
  port : Int32,
  f : async (Socket) -> @Concurrent.Outcome[A, SocketError],
  sni~ : Bool = true,
  server_name? : String,
  trust~ : TlsTrust = SystemRoot,
) -> @Concurrent.Outcome[A, SocketError] noraise {
  let sock = match Socket::connect_tls(host, port, sni~, server_name?, trust~) {
    Success(s) => s
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  defer sock.close()
  let ran = @async.handle_cancellation(() => f(sock)) catch {
    err =>
      return Defect({
        message: "Socket::with_connect_tls raised: \{@debug.to_string(err)}",
        location: "Socket::with_connect_tls",
      })
  }
  match ran {
    Some(out) => out
    None => Interrupted(UserRequested("Socket::with_connect_tls cancelled"))
  }
}
