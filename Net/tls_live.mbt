/// - **Overlay**: raii-async — Native and Wasm live client TLS Socket backed by moonbitlang/core/async/tls.

///|
fn wrap_tls_socket(
  tls : @tls.Tls,
  tcp : @socket.Tcp,
  remote : SocketAddress,
) -> Socket {
  let closed : Ref[Bool] = { val: false, }
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      tls.close()
      tcp.close()
    }
  }
  Socket::make(
    read=() => {
      if closed.val {
        return Success(None)
      }
      let res = @async.handle_cancellation(() => tls.read()) catch {
        @io.ReaderError::_ as err =>
          return if closed.val {
            Success(None)
          } else {
            Failure(ReadError(@debug.to_string(err)))
          }
        err =>
          return if closed.val {
            Success(None)
          } else {
            Failure(ReadError(@debug.to_string(err)))
          }
      }
      match res {
        Some(Some(bytes)) => Success(Some(bytes))
        Some(None) => Success(None)
        None => {
          close_fn()
          Interrupted(UserRequested("Socket::read cancelled"))
        }
      }
    },
    write=chunk => {
      if closed.val {
        return Failure(WriteError("tls socket is closed"))
      }
      if chunk.length() == 0 {
        return Success(())
      }
      let res = @async.handle_cancellation(() => tls.write(chunk[:])) catch {
        @io.WriterError::_ as err =>
          return Failure(WriteError(@debug.to_string(err)))
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(_) => Success(())
        None => {
          close_fn()
          Interrupted(UserRequested("Socket::write cancelled"))
        }
      }
    },
    end=() => {
      if !closed.val {
        let _ = @async.handle_cancellation(() => tls.shutdown()) catch {
          _ => None
        }
        close_fn()
      }
      Success(())
    },
    close=close_fn,
    is_closed=() => closed.val,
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
  let sock = wrap_tls_socket(tls, tcp, from_core_addr(tcp.addr()))
  if scope is Some(s) {
    let _ = s.add_finalizer_or_run("Net.TlsSocket(\{addr_str})", _status => {
      sock.close()
      Ok(())
    })
  }
  Success(sock)
}
