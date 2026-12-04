/// - **Overlay**: raii-async — Tri-target UDP DatagramSocket, DatagramPacket, DatagramSocketError, BackingDatagramSocket adapter, and in-memory DatagramSocket::pair() loopback.

///|
/// Failure of a UDP DatagramSocket operation (Effect DatagramSocket.DatagramSocketError).
#derive(Eq, @debug.Debug)
pub(all) suberror DatagramSocketError {
  /// Opening or binding the UDP socket failed.
  DatagramOpenError(String)
  /// Receiving a datagram failed.
  DatagramReadError(String)
  /// Sending a datagram failed.
  DatagramWriteError(String)
  /// The datagram socket was already closed.
  DatagramClosedError(String)
  /// Live UDP sockets are unsupported on the current target.
  DatagramUnsupportedError(String)
}

///|
/// Human-readable error message for a DatagramSocketError. An unsupported
/// capability returns its detail, as Effect's `<runtime> does not support
/// <capability>` message.
pub fn DatagramSocketError::message(self : DatagramSocketError) -> String {
  match self {
    DatagramOpenError(msg) => "DatagramSocketOpenError: \{msg}"
    DatagramReadError(msg) => "DatagramSocketReadError: \{msg}"
    DatagramWriteError(msg) => "DatagramSocketWriteError: \{msg}"
    DatagramClosedError(msg) => "DatagramSocketClosedError: \{msg}"
    DatagramUnsupportedError(msg) => msg
  }
}

///|
pub impl Show for DatagramSocketError with fn output(self, logger) {
  match self {
    DatagramUnsupportedError(msg) =>
      logger.write_string("DatagramSocketUnsupportedError: \{msg}")
    _ => logger.write_string(self.message())
  }
}

///|
/// A received UDP datagram packet carrying its payload bytes and remote sender address.
#derive(Eq, @debug.Debug)
pub(all) struct DatagramPacket {
  payload : Bytes
  address : InetAddress
}

///|
/// Construct a DatagramPacket from payload bytes and peer InetAddress.
pub fn DatagramPacket::make(
  payload : Bytes,
  address : InetAddress,
) -> DatagramPacket {
  { payload, address, }
}

///|
/// Decode the packet payload as UTF-8 text.
pub fn DatagramPacket::payload_string(
  self : DatagramPacket,
) -> String raise DatagramSocketError {
  @utf8.decode(self.payload) catch {
    _ => raise DatagramReadError("invalid UTF-8 bytes in datagram packet")
  }
}

///|
/// Format a short debug summary of the packet.
pub fn DatagramPacket::to_string(self : DatagramPacket) -> String {
  "DatagramPacket(\{self.payload.length()}B from \{self.address.to_string()})"
}

///|
pub impl Show for DatagramPacket with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Backing transport contract used by `DatagramSocket::make_from_backing_socket`.
pub struct BackingDatagramSocket {
  local_address : InetAddress
  send : async (Bytes, InetAddress) -> @Concurrent.Outcome[
    Unit,
    DatagramSocketError,
  ] noraise
  receive : async (Int32) -> @Concurrent.Outcome[
    DatagramPacket,
    DatagramSocketError,
  ] noraise
  close : () -> Unit
  is_closed : () -> Bool
}

///|
/// Construct a BackingDatagramSocket handle for `DatagramSocket::make_from_backing_socket`.
pub fn BackingDatagramSocket::make(
  local_address~ : InetAddress,
  send~ : async (Bytes, InetAddress) -> @Concurrent.Outcome[
    Unit,
    DatagramSocketError,
  ] noraise,
  receive~ : async (Int32) -> @Concurrent.Outcome[
    DatagramPacket,
    DatagramSocketError,
  ] noraise,
  close~ : () -> Unit,
  is_closed? : () -> Bool,
) -> BackingDatagramSocket {
  let is_closed_fn = match is_closed {
    Some(f) => f
    None => () => false
  }
  { local_address, send, receive, close, is_closed: is_closed_fn, }
}

///|
/// Scoped UDP datagram socket abstraction (Effect socket/DatagramSocket).
pub struct DatagramSocket {
  priv local_addr : InetAddress
  priv send_fn : async (Bytes, InetAddress) -> @Concurrent.Outcome[
    Unit,
    DatagramSocketError,
  ] noraise
  priv receive_fn : async (Int32) -> @Concurrent.Outcome[
    DatagramPacket,
    DatagramSocketError,
  ] noraise
  priv close_fn : () -> Unit
  priv is_closed_fn : () -> Bool
}

///|
/// Construct a DatagramSocket from explicit local address, send, receive, and close operations.
pub fn DatagramSocket::make(
  local_address~ : InetAddress,
  send~ : async (Bytes, InetAddress) -> @Concurrent.Outcome[
    Unit,
    DatagramSocketError,
  ] noraise,
  receive~ : async (Int32) -> @Concurrent.Outcome[
    DatagramPacket,
    DatagramSocketError,
  ] noraise,
  close~ : () -> Unit,
  is_closed? : () -> Bool,
) -> DatagramSocket {
  let is_closed_fn = match is_closed {
    Some(f) => f
    None => () => false
  }
  {
    local_addr: local_address,
    send_fn: send,
    receive_fn: receive,
    close_fn: close,
    is_closed_fn,
  }
}

///|
/// Build a DatagramSocket over a BackingDatagramSocket, enforcing idempotent close semantics
/// and registering a cleanup finalizer when `scope` is provided. If `scope` is already
/// closed the backing socket is closed immediately, so it never outlives its scope.
pub fn DatagramSocket::make_from_backing_socket(
  backing : BackingDatagramSocket,
  scope? : @Async.AsyncScope,
) -> DatagramSocket {
  let closed : Ref[Bool] = { val: false, }
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      (backing.close)()
    }
  }
  let sock = DatagramSocket::make(
    local_address=backing.local_address,
    send=(payload, target) => {
      if closed.val || (backing.is_closed)() {
        return Failure(DatagramClosedError("datagram socket is closed"))
      }
      (backing.send)(payload, target)
    },
    receive=max_len => {
      if closed.val || (backing.is_closed)() {
        return Failure(DatagramClosedError("datagram socket is closed"))
      }
      (backing.receive)(max_len)
    },
    close=close_fn,
    is_closed=() => closed.val || (backing.is_closed)(),
  )
  if scope is Some(s) {
    let registered = s.add_finalizer(
      "Net.DatagramSocket(\{backing.local_address})",
      _status => {
        sock.close()
        Ok(())
      },
    )
    if registered is Err(_) {
      // The scope already closed: release the socket now instead of leaking it.
      sock.close()
    }
  }
  sock
}

///|
/// Return the bound local InetAddress of this DatagramSocket.
pub fn DatagramSocket::local_address(self : DatagramSocket) -> InetAddress {
  self.local_addr
}

///|
/// Return true when this DatagramSocket has been closed.
pub fn DatagramSocket::is_closed(self : DatagramSocket) -> Bool {
  (self.is_closed_fn)()
}

///|
/// Close this DatagramSocket immediately (idempotent).
pub fn DatagramSocket::close(self : DatagramSocket) -> Unit {
  (self.close_fn)()
}

///|
/// Send a raw byte payload datagram to `target`.
pub async fn DatagramSocket::send(
  self : DatagramSocket,
  payload : Bytes,
  target : InetAddress,
) -> @Concurrent.Outcome[Unit, DatagramSocketError] noraise {
  (self.send_fn)(payload, target)
}

///|
/// Encode `text` as UTF-8 and send it as a datagram to `target`.
pub async fn DatagramSocket::send_string(
  self : DatagramSocket,
  text : String,
  target : InetAddress,
) -> @Concurrent.Outcome[Unit, DatagramSocketError] noraise {
  self.send(@utf8.encode(text), target)
}

///|
/// Receive the next incoming DatagramPacket (truncating or sizing buffer to `max_len`, default 65536).
pub async fn DatagramSocket::receive(
  self : DatagramSocket,
  max_len~ : Int32 = 65536,
) -> @Concurrent.Outcome[DatagramPacket, DatagramSocketError] noraise {
  let limit = if max_len > 0 { max_len } else { 65536 }
  (self.receive_fn)(limit)
}

///|
/// Bind a live UDP DatagramSocket on `host:port` (use `port=0` for an ephemeral OS port).
/// Supported on native and wasm; returns `DatagramUnsupportedError` on js.
pub async fn DatagramSocket::bind(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[DatagramSocket, DatagramSocketError] noraise {
  udp_bind(host, port, scope)
}

///|
/// Create a connected live UDP client DatagramSocket aimed at `host:port`.
/// Supported on native and wasm; returns `DatagramUnsupportedError` on js.
pub async fn DatagramSocket::connect(
  host : String,
  port : Int32,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[DatagramSocket, DatagramSocketError] noraise {
  udp_connect(host, port, scope)
}

///|
fn make_datagram_queue_endpoint(
  local_addr : InetAddress,
  peer_addr : InetAddress,
  inbound : @State.Queue[DatagramPacket, DatagramSocketError],
  outbound : @State.Queue[DatagramPacket, DatagramSocketError],
) -> DatagramSocket {
  let closed : Ref[Bool] = { val: false, }
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      ignore(outbound.end())
      ignore(inbound.shutdown())
    }
  }
  DatagramSocket::make(
    local_address=local_addr,
    send=(payload, target) => {
      if closed.val || outbound.is_done() {
        return Failure(
          DatagramClosedError("loopback datagram socket is closed"),
        )
      }
      if target != peer_addr {
        return Failure(
          DatagramWriteError(
            "loopback datagram target \{target} does not match peer \{peer_addr}",
          ),
        )
      }
      let pkt = DatagramPacket::make(payload, local_addr)
      if outbound.offer(pkt) {
        Success(())
      } else if @async.is_being_cancelled() {
        Interrupted(UserRequested("DatagramSocket::send cancelled"))
      } else {
        Failure(DatagramClosedError("peer loopback datagram socket is closed"))
      }
    },
    receive=max_len => {
      if closed.val {
        return Failure(
          DatagramClosedError("loopback datagram socket is closed"),
        )
      }
      match inbound.take() {
        Value(pkt) => {
          let payload = if pkt.payload.length() > max_len {
            Bytes::makei(max_len, i => pkt.payload[i])
          } else {
            pkt.payload
          }
          Success({ payload, address: pkt.address, })
        }
        Done => Failure(DatagramClosedError("loopback datagram peer closed"))
        Failed(cause) =>
          match cause.first_failure() {
            Some(e) => Failure(e)
            None => Failure(DatagramReadError(@debug.to_string(cause)))
          }
        Interrupted(reason) => Interrupted(reason)
      }
    },
    close=close_fn,
    is_closed=() => closed.val,
  )
}

///|
/// Create a connected pair of in-memory bidirectional UDP loopback DatagramSockets
/// (works identically on native, wasm, and js without OS sockets).
pub fn DatagramSocket::pair(
  buffer_size~ : Int32 = 64,
) -> (DatagramSocket, DatagramSocket) {
  let cap = if buffer_size > 0 { buffer_size } else { 1 }
  let a_to_b : @State.Queue[DatagramPacket, DatagramSocketError] = @State.Queue::bounded(
    cap,
  )
  let b_to_a : @State.Queue[DatagramPacket, DatagramSocketError] = @State.Queue::bounded(
    cap,
  )
  let addr_a : InetAddress = V4({
    address: Ipv4Address::loopback(),
    port: 40001,
  })
  let addr_b : InetAddress = V4({
    address: Ipv4Address::loopback(),
    port: 40002,
  })
  (
    make_datagram_queue_endpoint(addr_a, addr_b, b_to_a, a_to_b),
    make_datagram_queue_endpoint(addr_b, addr_a, a_to_b, b_to_a),
  )
}

///|
let datagram_socket_tag : @Layer.ServiceTag[DatagramSocket] = @Layer.ServiceTag::new(
  "opraying/concurrent/Net/DatagramSocket",
)

///|
/// Service tag under which a DatagramSocket is registered in a @Layer.Context.
pub fn DatagramSocket::tag() -> @Layer.ServiceTag[DatagramSocket] {
  datagram_socket_tag
}

///|
/// Layer that provides a DatagramSocket under DatagramSocket::tag().
pub fn[E] DatagramSocket::layer(socket : DatagramSocket) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(datagram_socket_tag, socket)
}
