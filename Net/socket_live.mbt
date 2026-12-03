/// - **Overlay**: raii-async — Native and Wasm TCP Socket and SocketServer backed by moonbitlang/core/async/socket.

///|
fn from_core_addr(addr : @socket.Addr) -> SocketAddress {
  { host: addr.ip.to_string(), port: addr.port.to_int(), }
}

///|
/// A Socket over a core/async TCP stream. Closing it wakes a pending read
/// (EOF) or write (`WriteError`) through a `CloseGate`; the fd is closed
/// once no call is in flight.
fn wrap_tcp_socket(tcp : @socket.Tcp, remote : SocketAddress) -> Socket {
  let gate = @Async.CloseGate::new(release=() => tcp.close())
  Socket::make(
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
        return Failure(WriteError("socket is closed"))
      }
      if chunk.length() == 0 {
        return Success(())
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
          Interrupted(UserRequested("Socket::write cancelled"))
        }
      }
    },
    end=() => {
      gate.close()
      Success(())
    },
    close=() => gate.close(),
    is_closed=() => gate.is_closed(),
    remote_address=remote,
  )
}

///|
async fn tcp_connect(
  host : String,
  port : Int32,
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
    return Interrupted(UserRequested("Socket::connect cancelled"))
  }
  let sock = wrap_tcp_socket(tcp, from_core_addr(tcp.addr()))
  if scope is Some(s) {
    let _ = s.add_finalizer_or_run("Net.Socket(\{addr_str})", _status => {
      sock.close()
      Ok(())
    })
  }
  Success(sock)
}

///|
async fn tcp_listen(
  host : String,
  port : Int32,
  max_connections : Int32?,
) -> @Concurrent.Outcome[SocketServer, SocketServerError] noraise {
  if port < 0 || port > 65535 {
    return Failure(ServerOpenError("invalid port: \{port}"))
  }
  let addr_str = if host.contains(":") {
    "[\{host}]:\{port}"
  } else {
    "\{host}:\{port}"
  }
  let parsed = @socket.Addr::parse(addr_str) catch {
    err =>
      return Failure(
        ServerOpenError("invalid address \{addr_str}: \{@debug.to_string(err)}"),
      )
  }
  let opened = @async.handle_cancellation(() => {
    @socket.TcpServer::TcpServer(parsed, reuse_addr=true)
  }) catch {
    err =>
      return Failure(
        ServerOpenError(
          "failed to listen on \{addr_str}: \{@debug.to_string(err)}",
        ),
      )
  }
  guard opened is Some(raw_server) else {
    return Interrupted(UserRequested("SocketServer::listen cancelled"))
  }
  let bound = from_core_addr(raw_server.addr)
  let closed : Ref[Bool] = { val: false, }
  // Completed by `close_fn`. Closing the listener does not wake a pending
  // `accept`, so the acceptor task is cancelled explicitly on this signal.
  // Upstream issue: docs/UPSTREAM_ISSUES.md#u1.
  let closed_signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      raw_server.close()
      ignore(closed_signal.succeed(()))
    }
  }
  let serve_connection = async fn(
    handler : async (Socket, @Async.AsyncScope) -> Unit,
    tcp : @socket.Tcp,
    peer_addr : @socket.Addr,
  ) -> Unit {
    let sock = wrap_tcp_socket(tcp, from_core_addr(peer_addr))
    let conn_scope = @Async.AsyncScope::new()
    let _ = conn_scope.add_finalizer("Net.Socket connection", _status => {
      sock.close()
      Ok(())
    })
    let ran = @async.handle_cancellation(() => handler(sock, conn_scope)) catch {
      err => {
        @async.protect_from_cancel(() => {
          sock.close()
          ignore(
            conn_scope.close_sequential(Failed(@debug.to_string(err)), 5000),
          )
        }) catch {
          _ => ()
        }
        return
      }
    }
    let status : @Concurrent.ExitStatus = match ran {
      Some(_) => Succeeded
      None =>
        Interrupted(
          @Concurrent.CancelReason::UserRequested(
            "SocketServer connection cancelled",
          ),
        )
    }
    @async.protect_from_cancel(() => {
      sock.close()
      ignore(conn_scope.close_sequential(status, 5000))
    }) catch {
      _ => ()
    }
  }
  let run_fn : async (
    async (Socket, @Async.AsyncScope) -> Unit,
    @Async.AsyncScope,
  ) -> @Concurrent.Outcome[Unit, SocketServerError] noraise = (handler, scope) => {
    let _ = scope.add_finalizer_or_run("Net.SocketServer(\{bound})", _status => {
      close_fn()
      Ok(())
    })
    defer close_fn()
    let limit : @async.Semaphore? = match max_connections {
      Some(n) => Some(@async.Semaphore(if n < 1 { 1 } else { n }))
      None => None
    }
    let res = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        let acceptor = group.spawn(no_wait=true, async fn() {
          let mut backoff = 0
          while !closed.val {
            if limit is Some(l) {
              l.acquire()
            }
            let accepted : (@socket.Tcp, @socket.Addr)? = Some(
              raw_server.accept(),
            ) catch {
              err => {
                if limit is Some(l) {
                  l.release()
                }
                if closed.val || @async.is_being_cancelled() {
                  break
                }
                if socket_accept_error_is_fatal(err) {
                  raise err
                }
                // Transient (EMFILE/ENFILE, ECONNABORTED, ...): back off.
                backoff = socket_accept_backoff(backoff)
                @async.sleep(backoff)
                None
              }
            }
            guard accepted is Some((tcp, peer_addr)) else { continue }
            backoff = 0
            group.spawn_bg(allow_failure=true, async fn() {
              defer {
                tcp.close()
                if limit is Some(l) {
                  l.release()
                }
              }
              serve_connection(handler, tcp, peer_addr)
            })
          }
        })
        ignore(closed_signal.wait())
        acceptor.cancel()
        group.return_immediately()
      })
    }) catch {
      err =>
        return if closed.val {
          Success(())
        } else {
          Failure(ServerUnknownError(@debug.to_string(err)))
        }
    }
    match res {
      Some(_) => Success(())
      None => Interrupted(UserRequested("SocketServer::run cancelled"))
    }
  }
  Success(SocketServer::make(bound, run_fn, close=close_fn))
}

///|
/// Whether an `accept` failure means the listening socket itself is unusable
/// (EBADF); everything else is per-connection or transient and is retried.
fn socket_accept_error_is_fatal(err : Error) -> Bool {
  err is @os_error.OsError(_, raw_code=9, ..)
}

///|
/// Next accept back-off delay: 5 ms doubling up to 1 s.
fn socket_accept_backoff(prev : Int32) -> Int32 {
  if prev <= 0 {
    5
  } else if prev >= 500 {
    1000
  } else {
    prev * 2
  }
}
