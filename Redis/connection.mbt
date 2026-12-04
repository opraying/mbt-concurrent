/// - **Overlay**: raii-async — one Redis TCP/TLS session: RESP request/response, AUTH, SELECT, and a dedicated pub/sub reader.

///|
/// Opens a byte transport for a configuration (`default_redis_transport` on all
/// targets; tests inject in-memory sockets).
pub type RedisTransport = async (RedisConfig) -> @Concurrent.Outcome[
  @Net.Socket,
  RedisError,
] noraise

///|
let connection_ids : Ref[Int32] = { val: 0, }

///|
/// One Redis session over a `@Net.Socket`. Operations are serialized by an
/// internal lock. A failed read or write marks the session broken and closes it.
pub struct RedisConn {
  priv id : Int32
  priv socket : @Net.Socket
  priv reader : RespReader
  priv lock : @async.Mutex
  priv mut broken : Bool
  priv created_at : Int64
}

///|
pub impl Eq for RedisConn with fn equal(a, b) {
  a.id == b.id
}

///|
fn socket_error_detail(error : @Net.SocketError) -> String {
  match error {
    OpenError(m) => m
    ReadError(m) => m
    WriteError(m) => m
    CloseError(code~, reason~) =>
      if reason.is_empty() {
        "socket closed (\{code})"
      } else {
        "socket closed (\{code}): \{reason}"
      }
    UpgradeError(m) => m
    UnsupportedError(m) => m
  }
}

///|
fn map_socket_error(error : @Net.SocketError, operation~ : String) -> RedisError {
  redis_connection_error("\{operation}: \{socket_error_detail(error)}")
}

///|
fn closed_conn_error() -> RedisError {
  Connection("Redis connection is closed")
}

///|
fn[A, B] relay_failure(
  o : @Concurrent.Outcome[A, RedisError],
) -> @Concurrent.Outcome[B, RedisError] {
  match o {
    Success(_) =>
      Defect({ message: "relay of a success", location: "Redis.relay_failure", })
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Default transport: TCP via `@Net.Socket::connect`, or TLS via
/// `@Net.Socket::connect_tls` when `config.tls` is set (`rediss://`).
pub async fn default_redis_transport(
  config : RedisConfig,
) -> @Concurrent.Outcome[@Net.Socket, RedisError] noraise {
  let timeout = if config.connect_timeout_ms > 0 {
    Some(@Concurrent.Duration::millis(config.connect_timeout_ms.to_int64()))
  } else {
    None
  }
  let opened = if config.tls {
    @Net.Socket::connect_tls(
      config.host,
      config.port,
      trust=config.tls_trust,
      timeout?,
    )
  } else {
    @Net.Socket::connect(config.host, config.port, timeout?)
  }
  match opened {
    Success(s) => Success(s)
    Failure(e) => Failure(map_socket_error(e, operation="connect"))
    FailureWithCleanup(e, c) =>
      FailureWithCleanup(map_socket_error(e, operation="connect"), c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Connect and authenticate a session (`AUTH` and `SELECT` when configured).
pub async fn RedisConn::connect(
  config : RedisConfig,
  transport~ : RedisTransport = default_redis_transport,
) -> @Concurrent.Outcome[RedisConn, RedisError] noraise {
  let socket = match transport(config) {
    Success(s) => s
    other => return relay_failure(other)
  }
  connection_ids.val += 1
  let conn : RedisConn = {
    id: connection_ids.val,
    socket,
    reader: RespReader::new(),
    lock: @async.Mutex(),
    broken: false,
    created_at: @async.now(),
  }
  match conn.handshake(config) {
    Success(_) => Success(conn)
    other => {
      conn.broken = true
      conn.socket.close()
      relay_failure(other)
    }
  }
}

///|
async fn RedisConn::handshake(
  self : RedisConn,
  config : RedisConfig,
) -> @Concurrent.Outcome[Unit, RedisError] noraise {
  match (config.username, config.password) {
    (Some(user), Some(pass)) => {
      match self.send(["AUTH", user, pass]) {
        Success(_) => ()
        other => return relay_failure(other)
      }
    }
    (_, Some(pass)) => {
      match self.send(["AUTH", pass]) {
        Success(_) => ()
        other => return relay_failure(other)
      }
    }
    _ => ()
  }
  if config.database != 0 {
    match self.send(["SELECT", config.database.to_string()]) {
      Success(_) => ()
      other => return relay_failure(other)
    }
  }
  Success(())
}

///|
/// Whether this session is still usable.
pub fn RedisConn::created_at(self : RedisConn) -> Int64 {
  self.created_at
}

///|
pub fn RedisConn::is_open(self : RedisConn) -> Bool {
  !self.broken && !self.socket.is_closed()
}

///|
/// Close the session. Further commands fail with a connection error.
pub fn RedisConn::close(self : RedisConn) -> Unit {
  self.broken = true
  self.socket.close()
}

///|
async fn RedisConn::write_bytes(
  self : RedisConn,
  bytes : Bytes,
) -> @Concurrent.Outcome[Unit, RedisError] noraise {
  if self.broken {
    return Failure(closed_conn_error())
  }
  match self.socket.write(bytes) {
    Success(_) => Success(())
    Interrupted(r) | InterruptedWithCleanup(r, _) => {
      self.broken = true
      self.socket.close()
      Interrupted(r)
    }
    Failure(e) | FailureWithCleanup(e, _) => {
      self.broken = true
      self.socket.close()
      Failure(map_socket_error(e, operation="write"))
    }
    Defect(d) => {
      self.broken = true
      self.socket.close()
      Defect(d)
    }
  }
}

///|
async fn RedisConn::read_value(
  self : RedisConn,
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  while true {
    let next = self.reader.next() catch {
      e => {
        self.broken = true
        self.socket.close()
        return Failure(e)
      }
    }
    match next {
      Some(v) => return Success(v)
      None => {
        if self.broken {
          return Failure(closed_conn_error())
        }
        match self.socket.read() {
          Success(Some(chunk)) => self.reader.feed(chunk)
          Success(None) => {
            self.broken = true
            self.socket.close()
            return Failure(Connection("Redis server closed the connection"))
          }
          Failure(e) | FailureWithCleanup(e, _) => {
            self.broken = true
            self.socket.close()
            return Failure(map_socket_error(e, operation="read"))
          }
          Interrupted(r) | InterruptedWithCleanup(r, _) => {
            self.broken = true
            self.socket.close()
            return Interrupted(r)
          }
          Defect(d) => {
            self.broken = true
            self.socket.close()
            return Defect(d)
          }
        }
      }
    }
  }
  Failure(closed_conn_error())
}

///|
/// Read the next RESP value while holding the session lock. Used by
/// subscriptions so concurrent `take` calls cannot interleave reads.
async fn RedisConn::read_reply(
  self : RedisConn,
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  self.lock.acquire()
  defer self.lock.release()
  if self.broken {
    return Failure(closed_conn_error())
  }
  self.read_value()
}

///|
/// Send a command (array of RESP bulk strings) and read one reply. Redis error
/// replies become `RedisError::Command`.
pub async fn RedisConn::send(
  self : RedisConn,
  args : ArrayView[String],
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  self.send_bytes(args.map(s => @utf8.encode(s))[:])
}

///|
/// Send a command whose arguments may contain arbitrary bytes.
pub async fn RedisConn::send_bytes(
  self : RedisConn,
  args : ArrayView[Bytes],
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  self.lock.acquire()
  defer self.lock.release()
  if self.broken {
    return Failure(closed_conn_error())
  }
  match self.write_bytes(encode_command_bytes(args)) {
    Success(_) => ()
    other => return relay_failure(other)
  }
  match self.read_value() {
    Success(Error(msg)) => Failure(redis_command_error(msg))
    other => other
  }
}
