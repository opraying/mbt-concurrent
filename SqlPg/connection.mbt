/// - **Overlay**: raii-async — one PostgreSQL session: startup and authentication, extended-query prepared statements with an LRU cache, simple queries, streaming portals, notifications, and CancelRequest on interrupt.

///|
/// An open byte transport to a server: the socket, whether it is TLS, and the
/// tls-server-end-point channel-binding data when available.
pub(all) struct PgSocket {
  socket : @Net.Socket
  tls : Bool
  channel_binding : Bytes?
}

///|
/// Opens a transport for a configuration (`default_transport` on native/wasm; tests
/// inject in-memory sockets).
pub type PgTransport = async (PgConfig) -> @Concurrent.Outcome[
  PgSocket,
  @Sql.SqlError,
] noraise

///|
/// A LISTEN/NOTIFY notification.
#derive(Eq, @debug.Debug)
pub(all) struct Notification {
  process_id : Int32
  channel : String
  payload : String
}

///|
priv struct Prepared {
  name : String
  param_oids : Array[Int32]
  fields : Array[FieldDescription]
}

///|
let connection_ids : Ref[Int32] = { val: 0, }

///|
/// Notifications queued on a session while it answers queries.
let max_queued_notifications : Int32 = 1024

///|
/// One PostgreSQL session. Operations are serialized by an internal lock; an
/// interrupted operation sends a CancelRequest on a side connection and closes the
/// session, which is then no longer `is_open`.
pub struct PgConnection {
  priv id : Int32
  priv socket : @Net.Socket
  priv reader : MessageReader
  priv config : PgConfig
  priv transport : PgTransport
  priv tls : Bool
  priv lock : @async.Mutex
  priv mut broken : Bool
  priv mut busy : Bool
  priv mut process_id : Int32
  priv mut secret_key : Bytes
  priv parameters : Map[String, String]
  priv cache : Map[String, Prepared]
  priv lru : Array[String]
  priv mut next_statement : Int32
  priv mut tx_status : Byte
  priv notifications : Array[Notification]
  priv created_at : Int64
}

///|
pub impl Eq for PgConnection with fn equal(a, b) {
  a.id == b.id
}

///|
fn closed_error() -> @Sql.SqlError {
  @Sql.SqlError::connection(
    "PostgreSQL connection is closed",
    operation="execute",
  )
}

///|
fn field_name(code : String) -> String {
  match code {
    "S" => "severity"
    "V" => "severity_nonlocalized"
    "C" => "code"
    "M" => "message"
    "D" => "detail"
    "H" => "hint"
    "P" => "position"
    "p" => "internal_position"
    "q" => "internal_query"
    "W" => "where"
    "s" => "schema"
    "t" => "table"
    "c" => "column"
    "d" => "data_type"
    "n" => "constraint"
    "F" => "file"
    "L" => "line"
    "R" => "routine"
    other => other
  }
}

///|
/// Maps ErrorResponse fields to a classified `SqlError` (SQLSTATE classes as in
/// @effect/sql-pg); every field is kept under its long name.
pub fn error_from_fields(
  fields : ArrayView[(String, String)],
  operation~ : String = "execute",
) -> @Sql.SqlError {
  let named = fields.map(f => (field_name(f.0), f.1))
  let get = (k : String) => {
    for f in named {
      if f.0 == k {
        return Some(f.1)
      }
    }
    None
  }
  let info = @Sql.SqlErrorInfo::make(
    message?=get("message"),
    operation~,
    cause?=get("detail"),
    code?=get("code"),
    fields=named,
  )
  @Sql.SqlError::make(
    @Sql.classify_sql_state(get("code"), info, constraint?=get("constraint")),
  )
}

///|
fn concat(parts : ArrayView[Bytes]) -> Bytes {
  let buf = @buffer.Buffer()
  for p in parts {
    buf.write_bytesview(p)
  }
  buf.to_bytes()
}

///|
/// Command tag → (command, rows affected): `"INSERT 0 3"` → ("INSERT", 3).
pub fn parse_command_tag(tag : String) -> (String, Int64) {
  let parts = tag.split(" ").map(s => s.to_owned()).collect()
  let command = if parts.length() > 0 { parts[0] } else { "" }
  let rows = if parts.length() > 1 {
    @string.parse_int64(parts[parts.length() - 1]) catch {
      _ => 0L
    }
  } else {
    0L
  }
  (command, rows)
}

///|
/// Connects and authenticates a session. SCRAM-SHA-256 (with -PLUS channel binding
/// over TLS when offered) is always accepted; cleartext and MD5 password requests fail
/// unless allowed by the configuration. The server signature is verified, and
/// `RequireChannelBinding` fails any session not authenticated with SCRAM-PLUS.
pub async fn PgConnection::connect(
  config : PgConfig,
  transport~ : PgTransport = default_transport,
  random? : @Crypto.SecureRandom,
) -> @Concurrent.Outcome[PgConnection, @Sql.SqlError] noraise {
  let rng = match random {
    Some(r) => r
    None =>
      match @Crypto.SecureRandom::system() {
        Success(r) => r
        _ => return Failure(auth_error("no secure random source available"))
      }
  }
  let ps = match transport(config) {
    Success(ps) => ps
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  connection_ids.val += 1
  let conn : PgConnection = {
    id: connection_ids.val,
    socket: ps.socket,
    reader: MessageReader::new(max_message_size=config.max_message_size),
    config,
    transport,
    tls: ps.tls,
    lock: @async.Mutex(),
    broken: false,
    busy: false,
    process_id: 0,
    secret_key: b"",
    parameters: Map([]),
    cache: Map([]),
    lru: [],
    next_statement: 0,
    tx_status: b'I',
    notifications: [],
    created_at: @async.now(),
  }
  match conn.startup(ps, rng) {
    Success(_) => Success(conn)
    other => {
      conn.broken = true
      conn.socket.close()
      relay(other)
    }
  }
}

///|
fn[A, B, E] relay(o : @Concurrent.Outcome[A, E]) -> @Concurrent.Outcome[B, E] {
  match o {
    Success(_) =>
      Defect({ message: "relay of a success", location: "SqlPg.relay", })
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
async fn PgConnection::startup(
  self : PgConnection,
  ps : PgSocket,
  rng : @Crypto.SecureRandom,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  let config = self.config
  let startup = encode_startup(config.startup_parameters()) catch {
    e => return Failure(e)
  }
  match self.send(startup) {
    Success(_) => ()
    other => return relay(other)
  }
  let scram : Ref[ScramClient?] = { val: None, }
  let mut scram_verified = false
  let mut used_plus = false
  let mut authenticated = false
  let password = () => {
    match config.password {
      Some(p) => Ok(p)
      None =>
        Err(
          auth_error("the server requested a password but none is configured"),
        )
    }
  }
  while true {
    let msg = match self.receive() {
      Success(m) => m
      other => return relay(other)
    }
    let step : Result[Bytes?, @Sql.SqlError] = match msg {
      AuthenticationOk =>
        if scram.val is Some(_) && !scram_verified {
          Err(
            auth_error(
              "server completed SCRAM authentication without proving the password",
            ),
          )
        } else if config.channel_binding == RequireChannelBinding && !used_plus {
          Err(
            auth_error(
              "channel binding is required but the server did not use SCRAM-SHA-256-PLUS",
            ),
          )
        } else {
          authenticated = true
          Ok(None)
        }
      AuthenticationCleartextPassword =>
        if !config.allow_cleartext_password {
          Err(
            auth_error(
              "server requested a cleartext password; set allow_cleartext_password to permit it",
            ),
          )
        } else if config.channel_binding == RequireChannelBinding {
          Err(
            auth_error(
              "channel binding is required but the server requested a cleartext password",
            ),
          )
        } else {
          match password() {
            Ok(p) => Ok(Some(encode_password(p))) catch { e => Err(e) }
            Err(e) => Err(e)
          }
        }
      AuthenticationMd5Password(salt~) =>
        if !config.allow_md5_password {
          Err(
            auth_error(
              "server requested MD5 password authentication; set allow_md5_password to permit it",
            ),
          )
        } else if config.channel_binding == RequireChannelBinding {
          Err(
            auth_error(
              "channel binding is required but the server requested MD5 authentication",
            ),
          )
        } else {
          match password() {
            Ok(p) =>
              Ok(Some(encode_password(md5_password(config.user, p, salt)))) catch {
                e => Err(e)
              }
            Err(e) => Err(e)
          }
        }
      AuthenticationSasl(mechanisms~) =>
        match password() {
          Err(e) => Err(e)
          Ok(p) => {
            let can_bind = config.channel_binding != NoChannelBinding
            let binding : Result[ScramBinding, @Sql.SqlError] = match
              ps.channel_binding {
              Some(data) if can_bind &&
                mechanisms.contains("SCRAM-SHA-256-PLUS") =>
                Ok(TlsServerEndPoint(data))
              _ if config.channel_binding == RequireChannelBinding =>
                Err(
                  auth_error(
                    "channel binding is required but SCRAM-SHA-256-PLUS is not available",
                  ),
                )
              Some(_) if can_bind => Ok(ClientSupports)
              _ => Ok(NoBinding)
            }
            match binding {
              Err(e) => Err(e)
              Ok(b) => {
                let mech = if b is TlsServerEndPoint(_) {
                  "SCRAM-SHA-256-PLUS"
                } else {
                  "SCRAM-SHA-256"
                }
                if !mechanisms.contains(mech) {
                  Err(
                    auth_error(
                      "no supported SASL mechanism offered: " +
                      mechanisms.join(", "),
                    ),
                  )
                } else {
                  match rng.random_bytes(18) {
                    Success(nonce_bytes) => {
                      let client = ScramClient::new(
                        p,
                        nonce=@base64.encode(nonce_bytes),
                        binding=b,
                      )
                      scram.val = Some(client)
                      used_plus = b is TlsServerEndPoint(_)
                      Ok(
                        Some(
                          encode_sasl_initial(
                            client.mechanism(),
                            @utf8.encode(client.client_first()),
                          ),
                        ),
                      ) catch {
                        e => Err(e)
                      }
                    }
                    _ => Err(auth_error("failed to generate a SCRAM nonce"))
                  }
                }
              }
            }
          }
        }
      AuthenticationSaslContinue(data) =>
        match scram.val {
          Some(client) =>
            Ok(
              Some(
                encode_sasl_response(
                  @utf8.encode(client.client_final(@utf8.decode_lossy(data))),
                ),
              ),
            ) catch {
              e => Err(e)
            }
          None => Err(protocol_error("SASLContinue without SASL"))
        }
      AuthenticationSaslFinal(data) =>
        match scram.val {
          Some(client) =>
            try {
              client.verify_server_final(@utf8.decode_lossy(data))
              scram_verified = true
              Ok(None)
            } catch {
              e => Err(e)
            }
          None => Err(protocol_error("SASLFinal without SASL"))
        }
      AuthenticationUnsupported(code) =>
        Err(
          auth_error(
            "unsupported authentication method requested by the server (code \{code})",
          ),
        )
      BackendKeyData(process_id~, secret_key~) => {
        self.process_id = process_id
        self.secret_key = secret_key
        Ok(None)
      }
      ReadyForQuery(status~) => {
        if !authenticated {
          return Failure(protocol_error("ReadyForQuery before authentication"))
        }
        self.tx_status = status
        return Success(())
      }
      ErrorResponse(fields) =>
        Err(error_from_fields(fields, operation="connect"))
      NegotiateProtocolVersion(..) => Ok(None)
      other =>
        Err(
          protocol_error(
            "unexpected message during startup: \{@debug.to_string(other)}",
          ),
        )
    }
    match step {
      Ok(Some(bytes)) =>
        match self.send(bytes) {
          Success(_) => ()
          other => return relay(other)
        }
      Ok(None) => ()
      Err(e) => return Failure(e)
    }
  }
  Success(())
}

///|
/// Server parameters reported at startup and later (server_version, TimeZone, ...).
pub fn PgConnection::parameter(self : PgConnection, name : String) -> String? {
  self.parameters.get(name)
}

///|
/// The backend process id.
pub fn PgConnection::process_id(self : PgConnection) -> Int32 {
  self.process_id
}

///|
/// Whether the session uses TLS.
pub fn PgConnection::is_tls(self : PgConnection) -> Bool {
  self.tls
}

///|
/// The transaction status from the last ReadyForQuery: `b'I'` idle, `b'T'` in a
/// transaction, `b'E'` in a failed transaction.
pub fn PgConnection::transaction_status(self : PgConnection) -> Byte {
  self.tx_status
}

///|
/// Whether the session can still run statements.
pub fn PgConnection::is_open(self : PgConnection) -> Bool {
  !self.broken && !self.socket.is_closed()
}

///|
/// Sends Terminate (best effort) and closes the session.
pub async fn PgConnection::close(self : PgConnection) -> Unit noraise {
  if !self.broken && !self.socket.is_closed() {
    self.broken = true
    let _ = @async.protect_from_cancel(() => {
      @async.with_timeout_opt(1000, () => {
        ignore(self.socket.write(encode_terminate()))
      })
    }) catch {
      _ => None
    }
  }
  self.broken = true
  self.socket.close()
}

///|
/// Sends a CancelRequest for this session's backend on a side connection, bounded by
/// `cancel_timeout_ms`.
pub async fn PgConnection::cancel(self : PgConnection) -> Unit noraise {
  if self.secret_key.length() == 0 {
    return
  }
  let request = encode_cancel_request(self.process_id, self.secret_key)
  let _ = @async.with_timeout_opt(self.config.cancel_timeout_ms, () => {
    match (self.transport)(self.config) {
      Success(side) => {
        ignore(side.socket.write(request))
        // Wait for the server to close the side connection (bounded by the timeout).
        ignore(side.socket.read())
        side.socket.close()
      }
      _ => ()
    }
  }) catch {
    _ => None
  }
}

///|
/// Handles an interrupted read or write: cancel the running statement server-side,
/// then drop the session.
async fn PgConnection::abort(self : PgConnection) -> Unit noraise {
  let was_busy = self.busy
  self.broken = true
  self.socket.close()
  if was_busy {
    @async.protect_from_cancel(() => self.cancel()) catch {
      _ => ()
    }
  }
}

///|
async fn PgConnection::send(
  self : PgConnection,
  bytes : Bytes,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  if self.broken {
    return Failure(closed_error())
  }
  match self.socket.write(bytes) {
    Success(_) => Success(())
    Interrupted(r) | InterruptedWithCleanup(r, _) => {
      self.abort()
      Interrupted(r)
    }
    Failure(e) | FailureWithCleanup(e, _) => {
      self.broken = true
      self.socket.close()
      Failure(@Sql.SqlError::connection(e.message(), operation="write"))
    }
    Defect(d) => {
      self.broken = true
      self.socket.close()
      Defect(d)
    }
  }
}

///|
/// The next backend message of any kind, reading from the socket as needed.
async fn PgConnection::next_message(
  self : PgConnection,
) -> @Concurrent.Outcome[BackendMessage, @Sql.SqlError] noraise {
  while true {
    let next = self.reader.next() catch {
      e => {
        self.broken = true
        self.socket.close()
        return Failure(e)
      }
    }
    match next {
      Some(ParameterStatus(name~, value~)) => self.parameters[name] = value
      Some(m) => return Success(m)
      None => {
        if self.broken {
          return Failure(closed_error())
        }
        match self.socket.read() {
          Success(Some(chunk)) => self.reader.feed(chunk)
          Success(None) => {
            self.broken = true
            self.socket.close()
            return Failure(
              @Sql.SqlError::connection(
                "PostgreSQL server closed the connection",
                operation="read",
              ),
            )
          }
          Failure(e) | FailureWithCleanup(e, _) => {
            self.broken = true
            self.socket.close()
            return Failure(
              @Sql.SqlError::connection(e.message(), operation="read"),
            )
          }
          Interrupted(r) | InterruptedWithCleanup(r, _) => {
            self.abort()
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
  Failure(closed_error())
}

///|
/// The next message that answers a request: notifications are queued and notices
/// dropped.
async fn PgConnection::receive(
  self : PgConnection,
) -> @Concurrent.Outcome[BackendMessage, @Sql.SqlError] noraise {
  while true {
    match self.next_message() {
      Success(NotificationResponse(process_id~, channel~, payload~)) => {
        // Bounded: a session that LISTENs but never drains keeps the newest ones.
        if self.notifications.length() >= max_queued_notifications {
          ignore(self.notifications.remove(0))
        }
        self.notifications.push({ process_id, channel, payload, })
      }
      Success(NoticeResponse(_)) => ()
      other => return other
    }
  }
  Failure(closed_error())
}

///|
/// Waits for the next LISTEN notification (queued ones first). An ErrorResponse while
/// idle (for example a server shutdown) fails and closes the session.
pub async fn PgConnection::next_notification(
  self : PgConnection,
) -> @Concurrent.Outcome[Notification, @Sql.SqlError] noraise {
  while true {
    if self.notifications.length() > 0 {
      return Success(self.notifications.remove(0))
    }
    match self.next_message() {
      Success(NotificationResponse(process_id~, channel~, payload~)) =>
        return Success({ process_id, channel, payload, })
      Success(NoticeResponse(_)) => ()
      Success(ErrorResponse(fields)) => {
        self.broken = true
        self.socket.close()
        return Failure(error_from_fields(fields, operation="listen"))
      }
      Success(other) => {
        self.broken = true
        self.socket.close()
        return Failure(
          protocol_error(
            "unexpected message while idle: \{@debug.to_string(other)}",
          ),
        )
      }
      other => return relay(other)
    }
  }
  Failure(closed_error())
}

///|
/// Runs `f` holding the session lock, failing fast on a closed session.
async fn[A] PgConnection::locked(
  self : PgConnection,
  f : async () -> @Concurrent.Outcome[A, @Sql.SqlError] noraise,
) -> @Concurrent.Outcome[A, @Sql.SqlError] noraise {
  self.lock.acquire()
  defer self.lock.release()
  if !self.is_open() {
    return Failure(closed_error())
  }
  self.busy = true
  defer {
    self.busy = false
  }
  f()
}

///|
/// Collects the rows of one result under the configured limits.
priv struct Collector {
  config : PgConfig
  mut fields : Array[FieldDescription]
  mut formats : Array[Int32]
  mut names : Array[String]
  rows : Array[@Sql.Row]
  mut bytes : Int32
  mut error : @Sql.SqlError?
}

///|
fn Collector::new(config : PgConfig) -> Collector {
  {
    config,
    fields: [],
    formats: [],
    names: [],
    rows: [],
    bytes: 0,
    error: None,
  }
}

///|
fn Collector::describe(
  self : Collector,
  fields : Array[FieldDescription],
  formats : Array[Int32],
) -> Unit {
  self.fields = fields
  self.formats = formats
  self.names = fields.map(f => f.name)
  self.rows.clear()
  self.bytes = 0
}

///|
fn decode_row(
  fields : Array[FieldDescription],
  formats : Array[Int32],
  names : Array[String],
  values : Array[Bytes?],
) -> @Sql.Row raise @Sql.SqlError {
  if values.length() != fields.length() {
    raise protocol_error("DataRow column count does not match RowDescription")
  }
  let out : Array[@Sql.SqlValue] = []
  for i, v in values {
    match v {
      None => out.push(Null)
      Some(b) => {
        let oid = fields[i].type_oid
        out.push(
          if i < formats.length() && formats[i] == 1 {
            decode_binary(oid, b)
          } else {
            decode_text(oid, @utf8.decode_lossy(b))
          },
        )
      }
    }
  }
  @Sql.Row::make(names, out)
}

///|
fn Collector::push(self : Collector, values : Array[Bytes?]) -> Unit {
  if self.error is Some(_) {
    return
  }
  let mut size = 0
  for v in values {
    if v is Some(b) {
      size += b.length()
    }
  }
  self.bytes += size
  if self.rows.length() >= self.config.max_result_rows {
    self.error = Some(
      @Sql.SqlError::unknown(
        "result exceeds max_result_rows (\{self.config.max_result_rows}); use a stream",
        operation="execute",
      ),
    )
    self.rows.clear()
    return
  }
  if self.bytes > self.config.max_result_bytes {
    self.error = Some(
      @Sql.SqlError::unknown(
        "result exceeds max_result_bytes (\{self.config.max_result_bytes}); use a stream",
        operation="execute",
      ),
    )
    self.rows.clear()
    return
  }
  let row = decode_row(self.fields, self.formats, self.names, values) catch {
    e => {
      self.error = Some(e)
      self.rows.clear()
      return
    }
  }
  self.rows.push(row)
}

///|
fn Collector::result(self : Collector, tag : String) -> @Sql.SqlResult {
  let (command, rows_affected) = parse_command_tag(tag)
  {
    command,
    rows_affected,
    columns: self.fields.map(f => { name: f.name, type_id: f.type_oid, }),
    rows: self.rows.copy(),
  }
}

///|
/// Reads until ReadyForQuery, answering COPY requests with failures. Returns the last
/// result and the first error.
async fn PgConnection::drain_results(
  self : PgConnection,
  collector : Collector,
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  let mut result = @Sql.SqlResult::empty()
  let mut error : @Sql.SqlError? = None
  while true {
    match self.receive() {
      Success(msg) =>
        match msg {
          ParseComplete
          | BindComplete
          | CloseComplete
          | NoData
          | ParameterDescription(_) => ()
          RowDescription(fields) =>
            collector.describe(fields, fields.map(f => f.format))
          DataRow(values) => collector.push(values)
          CommandComplete(tag~) => {
            result = collector.result(tag)
            if error is None && collector.error is Some(e) {
              error = Some(e)
            }
            collector.describe([], [])
          }
          EmptyQueryResponse => result = @Sql.SqlResult::empty()
          PortalSuspended => ()
          ErrorResponse(fields) =>
            if error is None {
              error = Some(error_from_fields(fields))
            }
          CopyInResponse(..) => {
            let fail = encode_copy_fail(
              "COPY FROM STDIN is not supported by this driver",
            ) catch {
              e => return Failure(e)
            }
            match self.send(concat([fail, encode_sync()])) {
              Success(_) => ()
              other => return relay(other)
            }
          }
          CopyOutResponse(..) | CopyData(_) | CopyDone =>
            if error is None {
              error = Some(
                @Sql.SqlError::unknown(
                  "COPY TO STDOUT is not supported by this driver",
                ),
              )
            }
          ReadyForQuery(status~) => {
            self.tx_status = status
            return match error {
              Some(e) => Failure(e)
              None => Success(result)
            }
          }
          other => {
            self.broken = true
            self.socket.close()
            return Failure(
              protocol_error("unexpected message: \{@debug.to_string(other)}"),
            )
          }
        }
      other => return relay(other)
    }
  }
  Failure(closed_error())
}

///|
async fn PgConnection::simple_query(
  self : PgConnection,
  sql : String,
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  let query = encode_query(sql) catch { e => return Failure(e) }
  match self.send(query) {
    Success(_) => ()
    other => return relay(other)
  }
  self.drain_results(Collector::new(self.config))
}

///|
/// Parses and describes `sql`, reusing the named statement cache when `named`.
async fn PgConnection::prepare(
  self : PgConnection,
  sql : String,
  named : Bool,
) -> @Concurrent.Outcome[Prepared, @Sql.SqlError] noraise {
  if named {
    match self.cache.get(sql) {
      Some(p) => {
        match self.lru.search(sql) {
          Some(i) => {
            ignore(self.lru.remove(i))
            self.lru.push(sql)
          }
          None => ()
        }
        return Success(p)
      }
      None => ()
    }
  }
  let parts : Array[Bytes] = []
  let name = if named {
    self.next_statement += 1
    "mbt_s\{self.next_statement}"
  } else {
    ""
  }
  let mut evicting = false
  try {
    if named &&
      self.lru.length() >= self.config.prepared_cache_size &&
      self.lru.length() > 0 {
      let oldest = self.lru.remove(0)
      match self.cache.get(oldest) {
        Some(old) => {
          parts.push(encode_close(b'S', old.name))
          evicting = true
        }
        None => ()
      }
      self.cache.remove(oldest)
    }
    parts.push(encode_parse(name, sql, []))
    parts.push(encode_describe(b'S', name))
    parts.push(encode_sync())
  } catch {
    e => return Failure(e)
  }
  ignore(evicting)
  match self.send(concat(parts)) {
    Success(_) => ()
    other => return relay(other)
  }
  let mut oids : Array[Int32] = []
  let mut fields : Array[FieldDescription] = []
  let mut error : @Sql.SqlError? = None
  while true {
    match self.receive() {
      Success(msg) =>
        match msg {
          ParseComplete | CloseComplete | NoData => ()
          ParameterDescription(p) => oids = p
          RowDescription(f) => fields = f
          ErrorResponse(f) =>
            if error is None {
              error = Some(error_from_fields(f, operation="prepare"))
            }
          ReadyForQuery(status~) => {
            self.tx_status = status
            break
          }
          other => {
            self.broken = true
            self.socket.close()
            return Failure(
              protocol_error("unexpected message: \{@debug.to_string(other)}"),
            )
          }
        }
      other => return relay(other)
    }
  }
  match error {
    Some(e) => Failure(e)
    None => {
      let p : Prepared = { name, param_oids: oids, fields, }
      if named {
        self.cache[sql] = p
        self.lru.push(sql)
      }
      Success(p)
    }
  }
}

///|
fn encode_params(params : ArrayView[@Sql.SqlValue]) -> Array[Bytes?] {
  params.map(v => encode_param_text(v).map(s => @utf8.encode(s)))
}

///|
fn is_stale_statement(e : @Sql.SqlError) -> Bool {
  let code = e.reason().info().code
  // feature_not_supported ("cached plan must not change result type") or
  // invalid_sql_statement_name (the statement vanished, e.g. DISCARD ALL).
  code == Some("0A000") || code == Some("26000")
}

///|
/// Runs a statement. Prepared statements use the named-statement cache (one round trip
/// once cached); unprepared statements without parameters use the simple query
/// protocol (several `;`-separated statements allowed; the last result is returned),
/// and with parameters an unnamed statement. Non-streamed results are bounded by
/// `max_result_rows` / `max_result_bytes`.
pub async fn PgConnection::execute(
  self : PgConnection,
  sql : String,
  params : ArrayView[@Sql.SqlValue],
  prepared~ : Bool = true,
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  let params = params.to_owned()
  self.locked(() => {
    if !prepared && params.length() == 0 {
      return self.simple_query(sql)
    }
    let named = prepared && self.config.prepare
    let mut attempt = 0
    while true {
      attempt += 1
      let stmt = match self.prepare(sql, named) {
        Success(p) => p
        other => return relay(other)
      }
      if stmt.param_oids.length() != params.length() {
        return Failure(
          @Sql.SqlError::unknown(
            "statement expects \{stmt.param_oids.length()} parameters, got \{params.length()}",
            operation="bind",
          ),
        )
      }
      let formats = stmt.fields.map(f => preferred_format(f.type_oid))
      let message = concat([
        encode_bind("", stmt.name, encode_params(params), formats),
        encode_execute("", 0),
        encode_sync(),
      ]) catch {
        e => return Failure(e)
      }
      match self.send(message) {
        Success(_) => ()
        other => return relay(other)
      }
      let collector = Collector::new(self.config)
      collector.describe(stmt.fields, formats)
      match self.drain_results_described(collector) {
        Failure(e) if named && is_stale_statement(e) => {
          self.evict(sql)
          if attempt == 1 && self.tx_status == b'I' {
            continue
          }
          return Failure(e)
        }
        other => return other
      }
    }
    Failure(closed_error())
  })
}

///|
fn PgConnection::evict(self : PgConnection, sql : String) -> Unit {
  self.cache.remove(sql)
  match self.lru.search(sql) {
    Some(i) => ignore(self.lru.remove(i))
    None => ()
  }
}

///|
/// `drain_results` for a portal whose RowDescription came from Describe (Bind/Execute
/// send none).
async fn PgConnection::drain_results_described(
  self : PgConnection,
  collector : Collector,
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  let fields = collector.fields
  let formats = collector.formats
  let mut result = @Sql.SqlResult::empty()
  let mut error : @Sql.SqlError? = None
  while true {
    match self.receive() {
      Success(msg) =>
        match msg {
          BindComplete => ()
          DataRow(values) => collector.push(values)
          CommandComplete(tag~) => {
            result = collector.result(tag)
            if error is None && collector.error is Some(e) {
              error = Some(e)
            }
            collector.describe(fields, formats)
          }
          EmptyQueryResponse => result = @Sql.SqlResult::empty()
          PortalSuspended => ()
          ErrorResponse(f) =>
            if error is None {
              error = Some(error_from_fields(f))
            }
          CopyInResponse(..) => {
            let fail = encode_copy_fail(
              "COPY FROM STDIN is not supported by this driver",
            ) catch {
              e => return Failure(e)
            }
            match self.send(concat([fail, encode_sync()])) {
              Success(_) => ()
              other => return relay(other)
            }
          }
          CopyOutResponse(..) | CopyData(_) | CopyDone =>
            if error is None {
              error = Some(
                @Sql.SqlError::unknown(
                  "COPY TO STDOUT is not supported by this driver",
                ),
              )
            }
          ReadyForQuery(status~) => {
            self.tx_status = status
            return match error {
              Some(e) => Failure(e)
              None => Success(result)
            }
          }
          other => {
            self.broken = true
            self.socket.close()
            return Failure(
              protocol_error("unexpected message: \{@debug.to_string(other)}"),
            )
          }
        }
      other => return relay(other)
    }
  }
  Failure(closed_error())
}

///|
/// Streams the rows of a prepared statement, fetching `stream_batch_rows` per round
/// trip from a suspended portal. The session stays locked until the stream ends or is
/// abandoned; abandoning it closes the portal with Sync.
pub fn PgConnection::stream(
  self : PgConnection,
  sql : String,
  params : ArrayView[@Sql.SqlValue],
) -> @Stream.Stream[@Sql.Row, @Sql.SqlError] {
  let params = params.to_owned()
  @Stream.Stream::unwrap_scoped(scope => {
    self.lock.acquire()
    let finished : Ref[Bool] = { val: false, }
    let registered = scope.add_finalizer("SqlPg.stream", _ => {
      if !finished.val && self.is_open() {
        // Close the suspended portal and wait for ReadyForQuery.
        @async.protect_from_cancel(() => {
          let _ = @async.with_timeout_opt(self.config.cancel_timeout_ms, () => {
            match self.send(encode_sync()) {
              Success(_) =>
                ignore(self.drain_results(Collector::new(self.config)))
              _ => ()
            }
          })
        }) catch {
          _ => ()
        }
      }
      self.busy = false
      self.lock.release()
      Ok(())
    })
    if registered is Err(msg) {
      self.lock.release()
      return Defect({ message: msg, location: "SqlPg.stream", })
    }
    if !self.is_open() {
      finished.val = true
      return Failure(closed_error())
    }
    self.busy = true
    let stmt = match self.prepare(sql, self.config.prepare) {
      Success(p) => p
      other => {
        finished.val = true
        return relay(other)
      }
    }
    let formats = stmt.fields.map(f => preferred_format(f.type_oid))
    let names = stmt.fields.map(f => f.name)
    let batch = if self.config.stream_batch_rows > 0 {
      self.config.stream_batch_rows
    } else {
      256
    }
    let first = concat([
      encode_bind("", stmt.name, encode_params(params), formats),
      encode_execute("", batch),
      encode_flush(),
    ]) catch {
      e => {
        finished.val = true
        return Failure(e)
      }
    }
    let finish = async fn(
      err : @Sql.SqlError?,
    ) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
      match self.send(encode_sync()) {
        Success(_) => ()
        other => return relay(other)
      }
      let drained = self.drain_results(Collector::new(self.config))
      finished.val = true
      match (err, drained) {
        (Some(e), _) => Failure(e)
        (None, Failure(e)) => Failure(e)
        (None, Success(_)) => Success(())
        (None, other) => relay(other)
      }
    }
    Success(
      @Stream.Stream::paginate_async(true, is_first => {
        let request = if is_first {
          first
        } else {
          concat([encode_execute("", batch), encode_flush()]) catch {
            e => return Failure(e)
          }
        }
        match self.send(request) {
          Success(_) => ()
          other => return relay(other)
        }
        let rows : Array[@Sql.Row] = []
        while true {
          match self.receive() {
            Success(BindComplete) => ()
            Success(DataRow(values)) => {
              let row = decode_row(stmt.fields, formats, names, values) catch {
                e => {
                  ignore(finish(Some(e)))
                  return Failure(e)
                }
              }
              rows.push(row)
            }
            Success(PortalSuspended) => return Success((rows, Some(false)))
            Success(CommandComplete(_)) | Success(EmptyQueryResponse) =>
              return match finish(None) {
                Success(_) => Success((rows, None))
                other => relay(other)
              }
            Success(ErrorResponse(f)) => {
              let e = error_from_fields(f)
              return relay(finish(Some(e)))
            }
            Success(other) => {
              self.broken = true
              self.socket.close()
              return Failure(
                protocol_error("unexpected message: \{@debug.to_string(other)}"),
              )
            }
            other => return relay(other)
          }
        }
        Failure(closed_error())
      }),
    )
  })
}
