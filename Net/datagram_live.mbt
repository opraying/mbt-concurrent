/// - **Overlay**: raii-async — Native and Wasm live UDP DatagramSocket backed by moonbitlang/core/async/socket UdpServer and UdpClient.

///|
async fn udp_bind(
  host : String,
  port : Int32,
  scope : @Async.AsyncScope?,
) -> @Concurrent.Outcome[DatagramSocket, DatagramSocketError] noraise {
  if port < 0 || port > 65535 {
    return Failure(DatagramOpenError("invalid port: \{port}"))
  }
  let addr_str = if host.contains(":") {
    "[\{host}]:\{port}"
  } else {
    "\{host}:\{port}"
  }
  let parsed = @socket.Addr::parse(addr_str[:]) catch {
    err =>
      return Failure(
        DatagramOpenError(
          "invalid UDP bind address \{addr_str}: \{@debug.to_string(err)}",
        ),
      )
  }
  let opened = @async.handle_cancellation(() => {
    @socket.UdpServer::UdpServer(parsed)
  }) catch {
    err =>
      return Failure(
        DatagramOpenError(
          "failed to bind UDP socket on \{addr_str}: \{@debug.to_string(err)}",
        ),
      )
  }
  guard opened is Some(raw) else {
    return Interrupted(UserRequested("DatagramSocket::bind cancelled"))
  }
  let local_address = inet_from_core_addr(raw.local_addr())
  // Closing the core socket does not wake a pending receive or send
  // (docs/UPSTREAM_ISSUES.md#u1): both race the gate, which closes the fd
  // once neither is in flight.
  let gate = @Async.CloseGate::new(release=() => raw.close())
  let close_fn = () => gate.close()
  let backing = BackingDatagramSocket::make(
    local_address~,
    send=(payload, target) => {
      if gate.is_closed() {
        return Failure(DatagramClosedError("UDP socket is closed"))
      }
      let dst = core_addr_from_inet(target)
      let res = @async.handle_cancellation(() => {
        gate.race(() => raw.send(payload, dst))
      }) catch {
        err => return Failure(DatagramWriteError(@debug.to_string(err)))
      }
      match res {
        Some(Some(_)) => Success(())
        Some(None) =>
          Failure(DatagramClosedError("UDP socket closed during send"))
        None => {
          close_fn()
          Interrupted(UserRequested("DatagramSocket::send cancelled"))
        }
      }
    },
    receive=max_len => {
      if gate.is_closed() {
        return Failure(DatagramClosedError("UDP socket is closed"))
      }
      let res = @async.handle_cancellation(() => {
        gate.race(() => raw.recv(max_len~))
      }) catch {
        err =>
          return if gate.is_closed() {
            Failure(DatagramClosedError("UDP socket closed during receive"))
          } else {
            Failure(DatagramReadError(@debug.to_string(err)))
          }
      }
      match res {
        Some(Some((payload, peer))) =>
          Success(DatagramPacket::make(payload, inet_from_core_addr(peer)))
        Some(None) =>
          Failure(DatagramClosedError("UDP socket closed during receive"))
        None => {
          close_fn()
          Interrupted(UserRequested("DatagramSocket::receive cancelled"))
        }
      }
    },
    close=close_fn,
    is_closed=() => gate.is_closed(),
  )
  Success(DatagramSocket::make_from_backing_socket(backing, scope?))
}

///|
async fn udp_connect(
  host : String,
  port : Int32,
  scope : @Async.AsyncScope?,
) -> @Concurrent.Outcome[DatagramSocket, DatagramSocketError] noraise {
  if port < 0 || port > 65535 {
    return Failure(DatagramOpenError("invalid port: \{port}"))
  }
  let addr_str = if host.contains(":") {
    "[\{host}]:\{port}"
  } else {
    "\{host}:\{port}"
  }
  let target_addr = @async.handle_cancellation(() => {
    try @socket.Addr::parse(addr_str[:]) catch {
      _ => @socket.Addr::resolve(host[:], port=port.to_uint16())
    } noraise {
      a => a
    }
  }) catch {
    err =>
      return Failure(
        DatagramOpenError(
          "failed to resolve UDP peer \{addr_str}: \{@debug.to_string(err)}",
        ),
      )
  }
  guard target_addr is Some(peer_core) else {
    return Interrupted(UserRequested("DatagramSocket::connect cancelled"))
  }
  let opened = @async.handle_cancellation(() => {
    @socket.UdpClient::UdpClient(peer_core)
  }) catch {
    err =>
      return Failure(
        DatagramOpenError(
          "failed to connect UDP socket to \{addr_str}: \{@debug.to_string(err)}",
        ),
      )
  }
  guard opened is Some(raw) else {
    return Interrupted(UserRequested("DatagramSocket::connect cancelled"))
  }
  let local_address = inet_from_core_addr(raw.local_addr())
  // Closing the core socket does not wake a pending receive or send
  // (docs/UPSTREAM_ISSUES.md#u1): both race the gate, which closes the fd
  // once neither is in flight.
  let gate = @Async.CloseGate::new(release=() => raw.close())
  let close_fn = () => gate.close()
  let backing = BackingDatagramSocket::make(
    local_address~,
    send=(payload, _target) => {
      if gate.is_closed() {
        return Failure(DatagramClosedError("UDP client socket is closed"))
      }
      let res = @async.handle_cancellation(() => {
        gate.race(() => raw.send(payload))
      }) catch {
        err => return Failure(DatagramWriteError(@debug.to_string(err)))
      }
      match res {
        Some(Some(_)) => Success(())
        Some(None) =>
          Failure(DatagramClosedError("UDP socket closed during send"))
        None => {
          close_fn()
          Interrupted(UserRequested("DatagramSocket::send cancelled"))
        }
      }
    },
    receive=max_len => {
      if gate.is_closed() {
        return Failure(DatagramClosedError("UDP client socket is closed"))
      }
      let res = @async.handle_cancellation(() => {
        gate.race(() => raw.recv_with_addr(max_len~))
      }) catch {
        err =>
          return if gate.is_closed() {
            Failure(
              DatagramClosedError("UDP client socket closed during receive"),
            )
          } else {
            Failure(DatagramReadError(@debug.to_string(err)))
          }
      }
      match res {
        Some(Some((payload, peer))) =>
          Success(DatagramPacket::make(payload, inet_from_core_addr(peer)))
        Some(None) =>
          Failure(DatagramClosedError("UDP socket closed during receive"))
        None => {
          close_fn()
          Interrupted(UserRequested("DatagramSocket::receive cancelled"))
        }
      }
    },
    close=close_fn,
    is_closed=() => gate.is_closed(),
  )
  Success(DatagramSocket::make_from_backing_socket(backing, scope?))
}
