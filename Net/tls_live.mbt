/// - **Overlay**: raii-async — Native and Wasm live client TLS Socket backed by moonbitlang/core/async/tls.

///|
/// A Socket over a core/async TLS session on `tcp`. Closing it wakes a
/// pending read (EOF) or write (`WriteError`) through a `CloseGate`; the
/// session is freed and the fd closed once no call is in flight.
fn wrap_tls_socket(
  tls : @tls.Tls,
  tcp : @socket.Tcp,
  remote : SocketAddress,
) -> Socket {
  let gate = @Async.CloseGate::new(release=() => {
    tls.close()
    tcp.close()
  })
  Socket::make(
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
        Some(Some(Some(bytes))) => Success(Some(bytes))
        // EOF, or woken by close
        Some(Some(None)) | Some(None) => Success(None)
        None => {
          gate.close()
          Interrupted(UserRequested("Socket::read cancelled"))
        }
      }
    },
    write=chunk => {
      if gate.is_closed() {
        return Failure(WriteError("tls socket is closed"))
      }
      if chunk.length() == 0 {
        return Success(())
      }
      let res = @async.handle_cancellation(() => {
        gate.race(() => tls.write(chunk[:]))
      }) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(Some(_)) => Success(())
        Some(None) => Failure(WriteError("tls socket closed during write"))
        None => {
          gate.close()
          Interrupted(UserRequested("Socket::write cancelled"))
        }
      }
    },
    end=() => {
      if !gate.is_closed() {
        let _ = @async.handle_cancellation(() => gate.race(() => tls.shutdown())) catch {
          _ => None
        }
        gate.close()
      }
      Success(())
    },
    close=() => gate.close(),
    is_closed=() => gate.is_closed(),
    remote_address=remote,
  )
}

///|
async fn tcp_connect_tls(
  host : String,
  port : Int32,
  sni : Bool,
  server_name : String?,
  trust : TlsTrust,
  scope : @Async.AsyncScope?,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  if port < 0 || port > 65535 {
    return Failure(OpenError("invalid port: \{port}"))
  }
  let addr_str = if host.contains(":") {
    "[\{host}]:\{port}"
  } else {
    "\{host}:\{port}"
  }
  let connected = @async.handle_cancellation(() => {
    let parsed : @socket.Addr? = try @socket.Addr::parse(addr_str) catch {
      _ => None
    } noraise {
      a => Some(a)
    }
    match parsed {
      Some(addr) => @socket.Tcp::connect(addr)
      None => @socket.Tcp::connect_to_host(host, port=port.to_uint16())
    }
  }) catch {
    err => return Failure(OpenError(@debug.to_string(err)))
  }
  guard connected is Some(tcp) else {
    return Interrupted(UserRequested("Socket::connect_tls cancelled"))
  }
  let core_trust : @tls.TrustedRoot = match trust {
    SystemRoot => SystemRoot
    NoVerification => NoVerification
    CustomPemFile(path) => CustomPemFile(path)
  }
  let tls_host = server_name.unwrap_or(host)
  let upgraded = @async.handle_cancellation(() => {
    @tls.Tls::client(tcp, host=tls_host, sni~, trust=core_trust)
  }) catch {
    err => {
      tcp.close()
      return Failure(UpgradeError(@debug.to_string(err)))
    }
  }
  guard upgraded is Some(tls) else {
    tcp.close()
    return Interrupted(UserRequested("Socket::connect_tls cancelled"))
  }
  let sock = wrap_tls_socket(tls, tcp, from_core_addr(tcp.remote_addr()))
  if scope is Some(s) {
    let _ = s.add_finalizer_or_run("Net.TlsSocket(\{addr_str})", _status => {
      sock.close()
      Ok(())
    })
  }
  Success(sock)
}
