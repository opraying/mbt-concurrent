/// - **Overlay**: raii-async — native/wasm PostgreSQL transport: TCP connect, SSLRequest negotiation and TLS upgrade (with tls-server-end-point channel binding) over core async sockets.

///|
fn transport_error(message : String) -> @Sql.SqlError {
  @Sql.SqlError::connection(message, operation="connect")
}

///|
/// A plain TCP PostgreSQL transport. Closing it wakes a pending read (EOF) or write
/// (`WriteError`): closing a core/async socket does not
/// (docs/UPSTREAM_ISSUES.md#u1), so both race an `@Async.CloseGate` that
/// releases the transport once no call is in flight.
fn wrap_plain(tcp : @socket.Tcp) -> @Net.Socket {
  let gate = @Async.CloseGate::new(release=() => tcp.close())
  @Net.Socket::make(
    read=() => {
      if gate.is_closed() {
        return Success(None)
      }
      let res = @async.handle_cancellation(() => gate.race(() => tcp.read())) catch {
        err =>
          return if gate.is_closed() {
            Success(None)
          } else {
            Failure(ReadError(@debug.to_string(err)))
          }
      }
      match res {
        Some(Some(chunk)) => Success(chunk)
        // woken by close
        Some(None) => Success(None)
        None => {
          gate.close()
          Interrupted(UserRequested("PgSocket read cancelled"))
        }
      }
    },
    write=chunk => {
      if gate.is_closed() {
        return Failure(WriteError("socket is closed"))
      }
      let res = @async.handle_cancellation(() => {
        gate.race(() => tcp.write(chunk[:]))
      }) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(Some(_)) => Success(())
        Some(None) => Failure(WriteError("socket closed during write"))
        None => {
          gate.close()
          Interrupted(UserRequested("PgSocket write cancelled"))
        }
      }
    },
    close=() => gate.close(),
    is_closed=() => gate.is_closed(),
  )
}

///|
/// A TLS PostgreSQL transport over `tcp`. Closing it wakes a pending read (EOF) or write
/// (`WriteError`): closing a core/async socket does not
/// (docs/UPSTREAM_ISSUES.md#u1), so both race an `@Async.CloseGate` that
/// releases the transport once no call is in flight.
fn wrap_tls(tls : @tls.Tls, tcp : @socket.Tcp) -> @Net.Socket {
  let gate = @Async.CloseGate::new(release=() => {
    tls.close()
    tcp.close()
  })
  @Net.Socket::make(
    read=() => {
      if gate.is_closed() {
        return Success(None)
      }
      let res = @async.handle_cancellation(() => gate.race(() => tls.read())) catch {
        err =>
          return if gate.is_closed() {
            Success(None)
          } else {
            Failure(ReadError(@debug.to_string(err)))
          }
      }
      match res {
        Some(Some(chunk)) => Success(chunk)
        // woken by close
        Some(None) => Success(None)
        None => {
          gate.close()
          Interrupted(UserRequested("PgSocket read cancelled"))
        }
      }
    },
    write=chunk => {
      if gate.is_closed() {
        return Failure(WriteError("socket is closed"))
      }
      let res = @async.handle_cancellation(() => {
        gate.race(() => tls.write(chunk[:]))
      }) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(Some(_)) => Success(())
        Some(None) => Failure(WriteError("socket closed during write"))
        None => {
          gate.close()
          Interrupted(UserRequested("PgSocket write cancelled"))
        }
      }
    },
    close=() => gate.close(),
    is_closed=() => gate.is_closed(),
  )
}

///|
fn is_ip_literal(host : String) -> Bool {
  if host.contains(":") {
    return true
  }
  for c in host {
    if !((c >= '0' && c <= '9') || c == '.') {
      return false
    }
  }
  true
}

///|
/// Opens a transport for `config`: plain TCP for `Disable`; otherwise an SSLRequest,
/// then a TLS handshake on 'S' (certificate verification for VerifyCa/VerifyFull),
/// plaintext on 'N' only under `Prefer`. A server that sends more than the one-byte
/// answer before the handshake is rejected (no pre-TLS buffered data).
pub async fn default_transport(
  config : PgConfig,
) -> @Concurrent.Outcome[PgSocket, @Sql.SqlError] noraise {
  if config.port < 1 || config.port > 65535 {
    return Failure(transport_error("invalid port: \{config.port}"))
  }
  let timeout = if config.connect_timeout_ms > 0 {
    config.connect_timeout_ms
  } else {
    @int.MAX_VALUE
  }
  let opened = @async.handle_cancellation(() => {
    @async.with_timeout_opt(timeout, () => {
      let tcp = if is_ip_literal(config.host) {
        let addr = if config.host.contains(":") {
          "[\{config.host}]:\{config.port}"
        } else {
          "\{config.host}:\{config.port}"
        }
        @socket.Tcp::connect(@socket.Addr::parse(addr))
      } else {
        @socket.Tcp::connect_to_host(config.host, port=config.port.to_uint16())
      }
      if config.ssl_mode == Disable {
        return { socket: wrap_plain(tcp), tls: false, channel_binding: None, }
      }
      tcp.write(encode_ssl_request())
      let answer = tcp.read()
      match answer {
        Some(b) if b.length() == 1 && b[0] == b'S' => {
          let trust : @tls.TrustedRoot = match config.ssl_mode {
            VerifyCa | VerifyFull =>
              match config.ssl_root_cert {
                Some(path) => CustomPemFile(path)
                None => SystemRoot
              }
            _ => NoVerification
          }
          let server_name = config.ssl_server_name.unwrap_or(config.host)
          let tls = @tls.Tls::client(
            tcp,
            host=server_name,
            sni=!is_ip_literal(server_name),
            trust~,
          ) catch {
            err => {
              tcp.close()
              raise transport_error(
                "TLS handshake failed: " + @debug.to_string(err),
              )
            }
          }
          let binding = Some(tls.server_endpoint_channel_binding()) catch {
            _ => None
          }
          { socket: wrap_tls(tls, tcp), tls: true, channel_binding: binding, }
        }
        Some(b) if b.length() == 1 && b[0] == b'N' => {
          if config.ssl_mode != Prefer {
            tcp.close()
            raise transport_error(
              "server does not support TLS (sslmode requires it)",
            )
          }
          { socket: wrap_plain(tcp), tls: false, channel_binding: None, }
        }
        _ => {
          tcp.close()
          raise transport_error("unexpected response to SSLRequest")
        }
      }
    })
  }) catch {
    @Sql.SqlError(_) as e => return Failure(e)
    err =>
      return Failure(
        transport_error("connection failed: " + @debug.to_string(err)),
      )
  }
  match opened {
    Some(Some(s)) => Success(s)
    Some(None) =>
      Failure(
        transport_error(
          "connection to \{config.host}:\{config.port} timed out after \{config.connect_timeout_ms} ms",
        ),
      )
    None => Interrupted(UserRequested("PostgreSQL connect cancelled"))
  }
}
