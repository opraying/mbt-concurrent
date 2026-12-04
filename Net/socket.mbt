/// - **Overlay**: raii-async — Tri-target Socket, SocketError, SocketServer, Stream/Sink/Channel helpers, loopback Socket::pair(), and Layer ServiceTags.

///|
/// Failure of a Socket operation (Effect Socket.SocketError).
#derive(Eq, @debug.Debug)
pub(all) suberror SocketError {
  /// Opening or connecting the socket failed.
  OpenError(String)
  /// Reading from the socket failed.
  ReadError(String)
  /// Writing to the socket failed.
  WriteError(String)
  /// The socket closed with an error code and reason.
  CloseError(code~ : Int32, reason~ : String)
  /// Upgrading the socket (e.g. TLS) failed.
  UpgradeError(String)
  /// Operation is unsupported on the current target.
  UnsupportedError(String)
}

///|
/// Effect's `SocketError` message for the reason: `An error occurred during
/// Open` / `Read` / `Write`, `An error occurred during TLS upgrade` (or `Socket
/// does not support TLS upgrade` for an `UpgradeError` without detail), and
/// `<code>` or `<code>: <reason>` for a close. The detail string (Effect's
/// `cause`) is not part of it; `Show` includes it. `UnsupportedError`, which
/// Effect has no reason for, returns its detail.
pub fn SocketError::message(self : SocketError) -> String {
  match self {
    OpenError(_) => "An error occurred during Open"
    ReadError(_) => "An error occurred during Read"
    WriteError(_) => "An error occurred during Write"
    CloseError(code~, reason~) =>
      if reason.is_empty() {
        code.to_string()
      } else {
        "\{code}: \{reason}"
      }
    UpgradeError(msg) =>
      if msg.is_empty() {
        "Socket does not support TLS upgrade"
      } else {
        "An error occurred during TLS upgrade"
      }
    UnsupportedError(msg) => msg
  }
}

///|
pub impl Show for SocketError with fn output(self, logger) {
  let text = match self {
    OpenError(msg) => "SocketOpenError: \{msg}"
    ReadError(msg) => "SocketReadError: \{msg}"
    WriteError(msg) => "SocketWriteError: \{msg}"
    CloseError(code~, reason~) => "SocketCloseError(\{code}): \{reason}"
    UpgradeError(msg) => "SocketUpgradeError: \{msg}"
    UnsupportedError(msg) => "SocketUnsupportedError: \{msg}"
  }
  logger.write_string(text)
}

///|
/// Failure of a SocketServer operation (Effect SocketServer.SocketServerError).
#derive(Eq, @debug.Debug)
pub(all) suberror SocketServerError {
  /// Binding or opening the server socket failed.
  ServerOpenError(String)
  /// Unexpected server failure while accepting or running connections.
  ServerUnknownError(String)
}

///|
/// Effect's `SocketServerError` message: `Open` or `Unknown`. The detail
/// (Effect's `cause`) is not part of it; `Show` includes it.
pub fn SocketServerError::message(self : SocketServerError) -> String {
  match self {
    ServerOpenError(_) => "Open"
    ServerUnknownError(_) => "Unknown"
  }
}

///|
pub impl Show for SocketServerError with fn output(self, logger) {
  let text = match self {
    ServerOpenError(msg) => "SocketServerOpenError: \{msg}"
    ServerUnknownError(msg) => "SocketServerUnknownError: \{msg}"
  }
  logger.write_string(text)
}

///|
/// TCP/network socket endpoint address (host and port).
#derive(Eq, @debug.Debug)
pub(all) struct SocketAddress {
  host : String
  port : Int32
}

///|
/// Construct a SocketAddress from host and port.
pub fn SocketAddress::make(host : String, port : Int32) -> SocketAddress {
  { host, port, }
}

///|
/// Format as "host:port" (wrapping IPv6 hosts in brackets).
pub fn SocketAddress::to_string(self : SocketAddress) -> String {
  if self.host.contains(":") {
    "[\{self.host}]:\{self.port}"
  } else {
    "\{self.host}:\{self.port}"
  }
}

///|
pub impl Show for SocketAddress with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Bidirectional byte-stream socket abstraction (Effect Socket).
pub struct Socket {
  priv remote_addr : SocketAddress?
  priv read_fn : async () -> @Concurrent.Outcome[Bytes?, SocketError] noraise
  priv write_fn : async (Bytes) -> @Concurrent.Outcome[Unit, SocketError] noraise
  priv end_fn : async () -> @Concurrent.Outcome[Unit, SocketError] noraise
  priv close_fn : () -> Unit
  priv is_closed_fn : () -> Bool
  priv utf8_pending : Ref[Array[Byte]]
}

///|
/// Construct a Socket from explicit read, write, end, and close operations.
pub fn Socket::make(
  read~ : async () -> @Concurrent.Outcome[Bytes?, SocketError] noraise,
  write~ : async (Bytes) -> @Concurrent.Outcome[Unit, SocketError] noraise,
  end? : async () -> @Concurrent.Outcome[Unit, SocketError] noraise,
  close~ : () -> Unit,
  is_closed? : () -> Bool,
  remote_address? : SocketAddress,
) -> Socket {
  let end_fn = match end {
    Some(f) => f
    None =>
      () => {
        close()
        Success(())
      }
  }
  let is_closed_fn = match is_closed {
    Some(f) => f
    None => () => false
  }
  {
    remote_addr: remote_address,
    read_fn: read,
    write_fn: write,
    end_fn,
    close_fn: close,
    is_closed_fn,
    utf8_pending: { val: [], },
  }
}

///|
/// Remote peer address if known.
pub fn Socket::remote_address(self : Socket) -> SocketAddress? {
  self.remote_addr
}

///|
/// Whether this socket has been closed.
pub fn Socket::is_closed(self : Socket) -> Bool {
  (self.is_closed_fn)()
}

///|
/// Close the socket immediately (idempotent).
pub fn Socket::close(self : Socket) -> Unit {
  (self.close_fn)()
}

///|
/// Read the next chunk of bytes, returning Success(None) on clean EOF.
pub async fn Socket::read(
  self : Socket,
) -> @Concurrent.Outcome[Bytes?, SocketError] noraise {
  (self.read_fn)()
}

///|
/// Incremental WHATWG UTF-8 decoder: buffers incomplete trailing valid multi-byte
/// sequences in `pending` across chunks and replaces ill-formed subparts (and any
/// trailing incomplete bytes when `is_eof` is true) with `U+FFFD`.
fn socket_decode_utf8_stream(
  pending : Ref[Array[Byte]],
  chunk : Bytes,
  is_eof : Bool,
) -> String {
  let prev = pending.val
  let total = prev.length() + chunk.length()
  if total == 0 {
    return ""
  }
  let buf : Array[Byte] = Array(capacity=total)
  for b in prev {
    buf.push(b)
  }
  for b in chunk {
    buf.push(b)
  }
  let next_pending : Array[Byte] = []
  let sb = StringBuilder()
  let mut i = 0
  while i < total {
    let b0 = buf[i].to_int()
    if b0 < 0x80 {
      sb.write_char(b0.unsafe_to_char())
      i = i + 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= total {
        if !is_eof {
          next_pending.push(buf[i])
          break
        } else {
          sb.write_char('\u{FFFD}')
          i = i + 1
        }
      } else {
        let b1 = buf[i + 1].to_int()
        if (b1 & 0xC0) == 0x80 {
          let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
          sb.write_char(cp.unsafe_to_char())
          i = i + 2
        } else {
          sb.write_char('\u{FFFD}')
          i = i + 1
        }
      }
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      let lo1 = if b0 == 0xE0 { 0xA0 } else { 0x80 }
      let hi1 = if b0 == 0xED { 0x9F } else { 0xBF }
      if i + 1 >= total {
        if !is_eof {
          next_pending.push(buf[i])
          break
        } else {
          sb.write_char('\u{FFFD}')
          i = i + 1
        }
      } else {
        let b1 = buf[i + 1].to_int()
        if b1 < lo1 || b1 > hi1 {
          sb.write_char('\u{FFFD}')
          i = i + 1
        } else if i + 2 >= total {
          if !is_eof {
            next_pending.push(buf[i])
            next_pending.push(buf[i + 1])
            break
          } else {
            sb.write_char('\u{FFFD}')
            i = i + 2
          }
        } else {
          let b2 = buf[i + 2].to_int()
          if (b2 & 0xC0) == 0x80 {
            let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
            sb.write_char(cp.unsafe_to_char())
            i = i + 3
          } else {
            sb.write_char('\u{FFFD}')
            i = i + 2
          }
        }
      }
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      let lo1 = if b0 == 0xF0 { 0x90 } else { 0x80 }
      let hi1 = if b0 == 0xF4 { 0x8F } else { 0xBF }
      if i + 1 >= total {
        if !is_eof {
          next_pending.push(buf[i])
          break
        } else {
          sb.write_char('\u{FFFD}')
          i = i + 1
        }
      } else {
        let b1 = buf[i + 1].to_int()
        if b1 < lo1 || b1 > hi1 {
          sb.write_char('\u{FFFD}')
          i = i + 1
        } else if i + 2 >= total {
          if !is_eof {
            next_pending.push(buf[i])
            next_pending.push(buf[i + 1])
            break
          } else {
            sb.write_char('\u{FFFD}')
            i = i + 2
          }
        } else {
          let b2 = buf[i + 2].to_int()
          if (b2 & 0xC0) != 0x80 {
            sb.write_char('\u{FFFD}')
            i = i + 2
          } else if i + 3 >= total {
            if !is_eof {
              next_pending.push(buf[i])
              next_pending.push(buf[i + 1])
              next_pending.push(buf[i + 2])
              break
            } else {
              sb.write_char('\u{FFFD}')
              i = i + 3
            }
          } else {
            let b3 = buf[i + 3].to_int()
            if (b3 & 0xC0) == 0x80 {
              let cp = ((b0 & 0x07) << 18) |
                ((b1 & 0x3F) << 12) |
                ((b2 & 0x3F) << 6) |
                (b3 & 0x3F)
              sb.write_char(cp.unsafe_to_char())
              i = i + 4
            } else {
              sb.write_char('\u{FFFD}')
              i = i + 3
            }
          }
        }
      }
    } else {
      sb.write_char('\u{FFFD}')
      i = i + 1
    }
  }
  pending.val = next_pending
  sb.to_string()
}

///|
/// Read the next chunk decoded as streaming UTF-8 text, buffering incomplete
/// multi-byte sequences across chunk boundaries and flushing `U+FFFD` on EOF.
/// Returns Success(None) on clean EOF after any pending bytes are flushed.
pub async fn Socket::read_string(
  self : Socket,
) -> @Concurrent.Outcome[String?, SocketError] noraise {
  while true {
    match self.read() {
      Success(None) =>
        if !self.utf8_pending.val.is_empty() {
          let flushed = socket_decode_utf8_stream(self.utf8_pending, b"", true)
          return Success(Some(flushed))
        } else {
          return Success(None)
        }
      Success(Some(bytes)) => {
        let text = socket_decode_utf8_stream(self.utf8_pending, bytes, false)
        if text.is_empty() && !self.utf8_pending.val.is_empty() {
          continue
        }
        return Success(Some(text))
      }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
  }
  Success(None)
}

///|
/// Write a chunk of bytes to the socket.
pub async fn Socket::write(
  self : Socket,
  chunk : Bytes,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  (self.write_fn)(chunk)
}

///|
/// Encode text as UTF-8 and write it to the socket.
pub async fn Socket::write_string(
  self : Socket,
  text : String,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  self.write(@utf8.encode(text))
}

///|
/// Signal end-of-write. Loopback `Socket::pair` sockets half-close: the peer reads
/// the buffered data and then EOF, while this side can keep reading. Live TCP and
/// TLS sockets close completely, because the underlying transport has no
/// write-side shutdown; TLS sends close_notify first. WebSocket-backed sockets
/// send a Close 1000 frame.
pub async fn Socket::end(
  self : Socket,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  (self.end_fn)()
}

///|
/// Effect-style writer closure: pass Some(bytes) to write a chunk or None to
/// signal end-of-write.
pub fn Socket::writer(
  self : Socket,
) -> async (Bytes?) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  chunk => {
    match chunk {
      Some(bytes) => self.write(bytes)
      None => self.end()
    }
  }
}

///|
/// Read chunks in a loop until EOF, invoking on_data for each chunk.
/// Always closes the socket when exiting or on cancellation.
pub async fn Socket::run(
  self : Socket,
  on_data : async (Bytes) -> @Concurrent.Outcome[Unit, SocketError],
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  defer self.close()
  while true {
    match self.read() {
      Success(None) => return Success(())
      Success(Some(chunk)) => {
        let step = @async.handle_cancellation(() => on_data(chunk)) catch {
          err =>
            return Defect({
              message: "Socket::run handler raised: \{@debug.to_string(err)}",
              location: "Socket::run",
            })
        }
        match step {
          None => return Interrupted(UserRequested("Socket::run cancelled"))
          Some(Success(_)) => ()
          Some(other) => return other
        }
      }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
  }
  Success(())
}

///|
/// Read UTF-8 chunks in a loop until EOF, buffering incomplete multi-byte sequences
/// across chunks and flushing `U+FFFD` on EOF. Always closes the socket when exiting
/// or on cancellation.
pub async fn Socket::run_string(
  self : Socket,
  on_data : async (String) -> @Concurrent.Outcome[Unit, SocketError],
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  defer self.close()
  while true {
    match self.read_string() {
      Success(None) => return Success(())
      Success(Some(text)) => {
        let step = @async.handle_cancellation(() => on_data(text)) catch {
          err =>
            return Defect({
              message: "Socket::run_string handler raised: \{@debug.to_string(err)}",
              location: "Socket::run_string",
            })
        }
        match step {
          None =>
            return Interrupted(UserRequested("Socket::run_string cancelled"))
          Some(Success(_)) => ()
          Some(other) => return other
        }
      }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
  }
  Success(())
}

///|
/// View the read side of this socket as a scoped Stream of Bytes (Effect Socket.toStream).
/// Closing the stream's scope closes the socket.
pub fn Socket::to_stream(self : Socket) -> @Stream.Stream[Bytes, SocketError] {
  @Stream.Stream::from_pull((scope, _tg) => {
    let _ = scope.add_finalizer("Socket::to_stream", _status => {
      self.close()
      Ok(())
    })
    @Stream.Pull::new(async fn() {
      match self.read() {
        Success(None) => End
        Success(Some(chunk)) => Emit([chunk])
        Failure(e) | FailureWithCleanup(e, _) =>
          Halt(@Concurrent.Cause::fail(e))
        Interrupted(r) | InterruptedWithCleanup(r, _) =>
          Halt(@Concurrent.Cause::interrupt(r))
        Defect(d) => Halt(@Concurrent.Cause::die(d))
      }
    })
  })
}

///|
/// View the write side of this socket as a Sink consuming Bytes chunks.
/// When close_on_done is true (default), calls Socket::end on clean completion.
pub fn Socket::to_sink(
  self : Socket,
  close_on_done~ : Bool = true,
) -> @Stream.Sink[Unit, Bytes, SocketError] {
  @Stream.Sink::new(async fn(pull, _scope) {
    while true {
      match pull.next() {
        Emit(chunks) =>
          for chunk in chunks {
            match self.write(chunk) {
              Success(_) => ()
              other => return other
            }
          }
        End => {
          if close_on_done {
            return self.end()
          }
          return Success(())
        }
        Halt(cause) => {
          self.close()
          return match cause.first_failure() {
            Some(e) => Failure(e)
            None =>
              if cause.has_interrupt() {
                Interrupted(UserRequested("Socket::to_sink interrupted"))
              } else {
                Defect({
                  message: "Socket::to_sink halted: \{@debug.to_string(cause)}",
                  location: "Socket::to_sink",
                })
              }
          }
        }
      }
    }
    Success(())
  })
}

///|
/// Full-duplex Channel adapter over this socket (Effect Socket.toChannel):
/// upstream input chunks are written to the socket concurrently while incoming
/// socket reads are emitted downstream.
pub fn Socket::to_channel(
  self : Socket,
) -> @Stream.Channel[Bytes, Bytes, SocketError, SocketError, Unit, Unit] {
  @Stream.Channel::from_pull((scope, tg, input) => {
    let _ = scope.add_finalizer("Socket::to_channel", _status => {
      self.close()
      Ok(())
    })
    let write_err : Ref[SocketError?] = { val: None, }
    let _ = tg.spawn(no_wait=true, allow_failure=true, async fn() {
      while true {
        match input.next() {
          Emit(chunks) =>
            for chunk in chunks {
              match self.write(chunk) {
                Success(_) => ()
                Failure(e) | FailureWithCleanup(e, _) => {
                  write_err.val = Some(e)
                  self.close()
                  return
                }
                _ => {
                  self.close()
                  return
                }
              }
            }
          Done(_) => {
            ignore(self.end())
            return
          }
          Halt(_) => {
            self.close()
            return
          }
        }
      }
    })
    () => {
      match self.read() {
        Success(None) =>
          match write_err.val {
            Some(e) => Halt(@Concurrent.Cause::fail(e))
            None => Done(())
          }
        Success(Some(chunk)) => Emit([chunk])
        Failure(e) | FailureWithCleanup(e, _) =>
          Halt(@Concurrent.Cause::fail(e))
        Interrupted(r) | InterruptedWithCleanup(r, _) =>
          Halt(@Concurrent.Cause::interrupt(r))
        Defect(d) => Halt(@Concurrent.Cause::die(d))
      }
    }
  })
}

///|
/// Full-duplex UTF-8 string Channel adapter over this socket (Effect Socket.toChannelString):
/// upstream String chunks are UTF-8 encoded and written concurrently while incoming socket
/// reads are decoded as UTF-8 Strings downstream.
pub fn Socket::to_channel_string(
  self : Socket,
) -> @Stream.Channel[String, String, SocketError, SocketError, Unit, Unit] {
  @Stream.Channel::from_pull((scope, tg, input) => {
    let _ = scope.add_finalizer("Socket::to_channel_string", _status => {
      self.close()
      Ok(())
    })
    let write_err : Ref[SocketError?] = { val: None, }
    let _ = tg.spawn(no_wait=true, allow_failure=true, async fn() {
      while true {
        match input.next() {
          Emit(chunks) =>
            for chunk in chunks {
              match self.write_string(chunk) {
                Success(_) => ()
                Failure(e) | FailureWithCleanup(e, _) => {
                  write_err.val = Some(e)
                  self.close()
                  return
                }
                _ => {
                  self.close()
                  return
                }
              }
            }
          Done(_) => {
            ignore(self.end())
            return
          }
          Halt(_) => {
            self.close()
            return
          }
        }
      }
    })
    () => {
      if write_err.val is Some(e) {
        return Halt(@Concurrent.Cause::fail(e))
      }
      match self.read_string() {
        Success(None) =>
          match write_err.val {
            Some(e) => Halt(@Concurrent.Cause::fail(e))
            None => Done(())
          }
        Success(Some(text)) => Emit([text])
        Failure(e) | FailureWithCleanup(e, _) =>
          match write_err.val {
            Some(we) => Halt(@Concurrent.Cause::fail(we))
            None => Halt(@Concurrent.Cause::fail(e))
          }
        Interrupted(r) | InterruptedWithCleanup(r, _) =>
          match write_err.val {
            Some(we) => Halt(@Concurrent.Cause::fail(we))
            None => Halt(@Concurrent.Cause::interrupt(r))
          }
        Defect(d) => Halt(@Concurrent.Cause::die(d))
      }
    }
  })
}

///|
/// Full-duplex binary Channel adapter over this socket with a caller-specified upstream
/// error type `IE` mapped into `SocketError` (Effect Socket.toChannelWith).
pub fn[IE] Socket::to_channel_with(
  self : Socket,
  map_error : (IE) -> SocketError,
) -> @Stream.Channel[Bytes, Bytes, SocketError, IE, Unit, Unit] {
  @Stream.Channel::from_pull((scope, tg, input) => {
    let _ = scope.add_finalizer("Socket::to_channel_with", _status => {
      self.close()
      Ok(())
    })
    let write_err : Ref[SocketError?] = { val: None, }
    let _ = tg.spawn(no_wait=true, allow_failure=true, async fn() {
      while true {
        match input.next() {
          Emit(chunks) =>
            for chunk in chunks {
              match self.write(chunk) {
                Success(_) => ()
                Failure(e) | FailureWithCleanup(e, _) => {
                  write_err.val = Some(e)
                  self.close()
                  return
                }
                _ => {
                  self.close()
                  return
                }
              }
            }
          Done(_) => {
            ignore(self.end())
            return
          }
          Halt(cause) => {
            match cause.first_failure() {
              Some(ie) => write_err.val = Some(map_error(ie))
              None => ()
            }
            self.close()
            return
          }
        }
      }
    })
    () => {
      if write_err.val is Some(e) {
        return Halt(@Concurrent.Cause::fail(e))
      }
      match self.read() {
        Success(None) =>
          match write_err.val {
            Some(e) => Halt(@Concurrent.Cause::fail(e))
            None => Done(())
          }
        Success(Some(chunk)) => Emit([chunk])
        Failure(e) | FailureWithCleanup(e, _) =>
          match write_err.val {
            Some(we) => Halt(@Concurrent.Cause::fail(we))
            None => Halt(@Concurrent.Cause::fail(e))
          }
        Interrupted(r) | InterruptedWithCleanup(r, _) =>
          match write_err.val {
            Some(we) => Halt(@Concurrent.Cause::fail(we))
            None => Halt(@Concurrent.Cause::interrupt(r))
          }
        Defect(d) => Halt(@Concurrent.Cause::die(d))
      }
    }
  })
}

///|
/// Build a bidirectional binary socket Channel from the `Socket` service stored in `ctx`
/// (Effect Socket.makeChannel). Halts with `OpenError` if no Socket is present in `ctx`.
pub fn Socket::make_channel(
  ctx : @Layer.Context,
) -> @Stream.Channel[Bytes, Bytes, SocketError, SocketError, Unit, Unit] {
  match ctx.get(Socket::tag()) {
    Some(sock) => sock.to_channel()
    None =>
      @Stream.Channel::fail(
        OpenError("Socket service not found in @Layer.Context"),
      )
  }
}

///|
fn make_queue_endpoint(
  inbound : @State.Queue[Bytes, SocketError],
  outbound : @State.Queue[Bytes, SocketError],
  addr : SocketAddress,
) -> Socket {
  let closed : Ref[Bool] = { val: false, }
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      ignore(outbound.end())
      ignore(inbound.shutdown())
    }
  }
  Socket::make(
    read=() => {
      if closed.val {
        return Success(None)
      }
      match inbound.take() {
        Value(bytes) => Success(Some(bytes))
        Done => Success(None)
        Failed(cause) =>
          match cause.first_failure() {
            Some(e) => Failure(e)
            None => Failure(ReadError(@debug.to_string(cause)))
          }
        Interrupted(reason) => Interrupted(reason)
      }
    },
    write=chunk => {
      if closed.val || outbound.is_done() {
        return Failure(WriteError("loopback socket is closed"))
      }
      let ok = outbound.offer(chunk)
      if ok {
        Success(())
      } else if @async.is_being_cancelled() {
        Interrupted(UserRequested("Socket::write cancelled"))
      } else {
        Failure(WriteError("peer closed loopback socket"))
      }
    },
    end=() => {
      ignore(outbound.end())
      Success(())
    },
    close=close_fn,
    is_closed=() => closed.val,
    remote_address=addr,
  )
}

///|
/// Create a connected pair of in-memory bidirectional loopback sockets
/// (works identically on native, wasm, and js targets without OS sockets).
pub fn Socket::pair(buffer_size~ : Int32 = 64) -> (Socket, Socket) {
  let cap = if buffer_size > 0 { buffer_size } else { 1 }
  let a_to_b : @State.Queue[Bytes, SocketError] = @State.Queue::bounded(cap)
  let b_to_a : @State.Queue[Bytes, SocketError] = @State.Queue::bounded(cap)
  let addr_a = SocketAddress::make("loopback", 1)
  let addr_b = SocketAddress::make("loopback", 2)
  (
    make_queue_endpoint(b_to_a, a_to_b, addr_b),
    make_queue_endpoint(a_to_b, b_to_a, addr_a),
  )
}

///|
/// Run an opening step bounded by an optional `timeout`, mapping expiry to
/// `Failure(OpenError(_))` (Effect `openTimeout` semantics).
async fn[A] open_with_timeout(
  what : String,
  target : String,
  timeout : @Concurrent.Duration?,
  open : async () -> @Concurrent.Outcome[A, SocketError] noraise,
) -> @Concurrent.Outcome[A, SocketError] noraise {
  match timeout {
    None => open()
    Some(d) =>
      match @Async.timeout(d, async fn() { open() }) {
        Interrupted(TimedOut(_)) | InterruptedWithCleanup(TimedOut(_), _) =>
          Failure(OpenError("\{what} to \{target} timed out after \{d}"))
        other => other
      }
  }
}

///|
/// Open a TCP client Socket to host:port. When scope is given, registers a
/// finalizer so closing the scope closes the socket. When `timeout` is given
/// the attempt (DNS resolution and TCP connect) is cancelled once it expires
/// and `Failure(OpenError(_))` is returned (Effect `openTimeout`).
/// Supported on native and wasm; returns UnsupportedError on js.
pub async fn Socket::connect(
  host : String,
  port : Int32,
  scope? : @Async.AsyncScope,
  timeout? : @Concurrent.Duration,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  open_with_timeout("Socket::connect", "\{host}:\{port}", timeout, () => {
    tcp_connect(host, port, scope)
  })
}

///|
/// Connect to host:port (bounded by `timeout`, see `Socket::connect`), pass
/// the Socket to body, and always close the socket on return, error, or
/// cancellation.
pub async fn[A] Socket::with_connect(
  host : String,
  port : Int32,
  body : async (Socket) -> @Concurrent.Outcome[A, SocketError],
  timeout? : @Concurrent.Duration,
) -> @Concurrent.Outcome[A, SocketError] noraise {
  let sock = match Socket::connect(host, port, timeout?) {
    Success(s) => s
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  defer sock.close()
  let ran = @async.handle_cancellation(() => body(sock)) catch {
    err =>
      return Defect({
        message: "Socket::with_connect raised: \{@debug.to_string(err)}",
        location: "Socket::with_connect",
      })
  }
  match ran {
    Some(out) => out
    None => Interrupted(UserRequested("Socket::with_connect cancelled"))
  }
}

///|
let socket_tag : @Layer.ServiceTag[Socket] = @Layer.ServiceTag::new(
  "opraying/concurrent/Net/Socket",
)

///|
/// Service tag under which a Socket is registered in a @Layer.Context.
pub fn Socket::tag() -> @Layer.ServiceTag[Socket] {
  socket_tag
}

///|
/// Layer that provides socket under Socket::tag().
pub fn[E] Socket::layer(socket : Socket) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(socket_tag, socket)
}

///|
/// Scoped TCP socket server accepting incoming connections (Effect SocketServer).
pub struct SocketServer {
  priv address_val : SocketAddress
  priv run_fn : async (
    async (Socket, @Async.AsyncScope) -> Unit,
    @Async.AsyncScope,
  ) -> @Concurrent.Outcome[Unit, SocketServerError] noraise
  priv close_fn : () -> Unit
}

///|
/// Construct a SocketServer from an address, accept/run loop, and optional close hook.
pub fn SocketServer::make(
  address : SocketAddress,
  run : async (async (Socket, @Async.AsyncScope) -> Unit, @Async.AsyncScope) -> @Concurrent.Outcome[
    Unit,
    SocketServerError,
  ] noraise,
  close~ : () -> Unit = () => (),
) -> SocketServer {
  { address_val: address, run_fn: run, close_fn: close, }
}

///|
/// Bound listening address of this SocketServer.
pub fn SocketServer::address(self : SocketServer) -> SocketAddress {
  self.address_val
}

///|
/// Close the underlying listening socket (idempotent).
pub fn SocketServer::close(self : SocketServer) -> Unit {
  (self.close_fn)()
}

///|
/// Accept connections until cancelled or scope closes, running handler for each
/// accepted Socket inside its own per-connection AsyncScope.
pub async fn SocketServer::run(
  self : SocketServer,
  handler : async (Socket, @Async.AsyncScope) -> Unit,
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[Unit, SocketServerError] noraise {
  (self.run_fn)(handler, scope)
}

///|
/// Bind a TCP SocketServer on host:port (use port=0 for an ephemeral OS port).
/// Supported on native and wasm; returns ServerOpenError on js.
pub async fn SocketServer::listen(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  max_connections? : Int32,
) -> @Concurrent.Outcome[SocketServer, SocketServerError] noraise {
  tcp_listen(host, port, max_connections)
}

///|
/// Bind a SocketServer, serve connections in the background, execute body with
/// the bound SocketAddress, and close the server and its scope cleanly on exit
/// or cancellation.
pub async fn[A] SocketServer::with_listen(
  handler : async (Socket, @Async.AsyncScope) -> Unit,
  body : async (SocketAddress) -> @Concurrent.Outcome[A, SocketServerError],
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  max_connections? : Int32,
) -> @Concurrent.Outcome[A, SocketServerError] noraise {
  let server = match SocketServer::listen(host~, port~, max_connections?) {
    Success(s) => s
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  let scope = @Async.AsyncScope::new()
  let result : Ref[@Concurrent.Outcome[A, SocketServerError]] = {
    val: Interrupted(UserRequested("SocketServer::with_listen not completed")),
  }
  let ran = @async.handle_cancellation(() => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(no_wait=true, allow_failure=true, () => {
        ignore(server.run(handler, scope))
      })
      let out = @async.handle_cancellation(() => body(server.address())) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "SocketServer::with_listen body raised: \{@debug.to_string(err)}",
              location: "SocketServer::with_listen",
            }),
          )
      }
      result.val = match out {
        Some(o) => o
        None =>
          Interrupted(UserRequested("SocketServer::with_listen cancelled"))
      }
      serve_task.cancel()
      server.close()
    })
  }) catch {
    err => {
      @async.protect_from_cancel(() => {
        server.close()
        ignore(scope.close_sequential(Failed(@debug.to_string(err)), 5000))
      }) catch {
        _ => ()
      }
      return Defect({
        message: "SocketServer::with_listen raised: \{@debug.to_string(err)}",
        location: "SocketServer::with_listen",
      })
    }
  }
  let exit_status : @Concurrent.ExitStatus = match ran {
    Some(_) => result.val.exit_status_with(e => e.message())
    None =>
      Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "SocketServer::with_listen cancelled",
        ),
      )
  }
  @async.protect_from_cancel(() => {
    server.close()
    ignore(scope.close_sequential(exit_status, 5000))
  }) catch {
    _ => ()
  }
  match ran {
    Some(_) => result.val
    None => Interrupted(UserRequested("SocketServer::with_listen cancelled"))
  }
}

///|
let socket_server_tag : @Layer.ServiceTag[SocketServer] = @Layer.ServiceTag::new(
  "opraying/concurrent/Net/SocketServer",
)

///|
/// Service tag under which a SocketServer is registered in a @Layer.Context.
pub fn SocketServer::tag() -> @Layer.ServiceTag[SocketServer] {
  socket_server_tag
}

///|
/// Layer that provides server under SocketServer::tag().
pub fn[E] SocketServer::layer(server : SocketServer) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(socket_server_tag, server)
}
