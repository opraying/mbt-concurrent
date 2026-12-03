/// - **Overlay**: raii-async — graphql-transport-ws client transport (Effect `GraphQLProtocol.makeWebSocket` / graphql-ws `createClient`): one lazily opened WebSocket per transport multiplexing every operation by id, a single connection_init / connection_ack, keep-alive pings, complete on interruption, idle close and a Schedule-driven reconnect that resubscribes subscriptions.

///|
priv suberror WsFailure {
  WsFailure(TransportError)
}

///|
fn ws_invalid(reason : String) -> TransportError {
  TransportError::make("Invalid graphql-ws message: \{reason}", close_code=4400)
}

///|
fn ws_closed() -> TransportError {
  TransportError::make("The graphql-ws connection was closed")
}

///|
fn ws_socket_error(err : @Net.SocketError) -> TransportError {
  match err {
    CloseError(code~, reason~) =>
      TransportError::make(
        "The graphql-ws connection closed with code \{code}" +
        (if reason == "" { "" } else { ": \{reason}" }),
        close_code=code,
      )
    _ =>
      TransportError::make("The graphql-ws connection failed: \{err.message()}")
  }
}

///|
fn is_formatted_errors(j : Json) -> Bool {
  guard j is Array(items) && items.length() > 0 else { return false }
  items.iter().all(e => e is Object(m) && m.contains("message"))
}

///|
/// Whether a lost connection may be reopened: not marked fatal and not a
/// fatal close code (see `is_fatal_close_code`).
fn ws_retryable(err : TransportError) -> Bool {
  !err.fatal && !(err.close_code is Some(code) && is_fatal_close_code(code))
}

///|
/// graphql-ws's reconnect policy (`retryAttempts: 5` with a randomised
/// exponential `retryWait`) for `GraphQLProtocol::websocket`'s
/// `reconnect`: up to 5 attempts after a lost connection, waiting 1 s, 2 s,
/// 4 s, ... with jitter. The attempts start over once a new connection is
/// acknowledged.
pub fn default_websocket_reconnect() -> @Schedule.StepSchedule[
  Int64,
  TransportError,
] {
  @Schedule.StepSchedule::exponential(@Concurrent.Duration::seconds(1L))
  .jittered()
  .intersect_with(@Schedule.StepSchedule::recurs(5), (delay, _) => delay)
}

///|
/// What the reader hands to an operation.
priv enum WsEvent {
  WsNext(Json)
  WsError(Json)
  WsComplete
  WsLost(TransportError)
}

///|
/// One operation between `subscribe` and the server's `complete` /
/// `error` (or a lost connection).
priv struct WsOperation {
  id : String
  request : GraphQLRequest
  events : @State.Queue[WsEvent, Unit]
  /// `subscribe` was sent on the current socket.
  mut subscribed : Bool
}

///|
/// One connection, possibly over several sockets when `reconnect` reopens
/// it.
priv struct WsSession {
  mut socket : @Net.WebSocketConn?
  mut acked : Bool
  mut received : Bool
  mut closing : Bool
  mut task : @async.Task[Unit]?
}

///|
priv struct WsClient {
  group : @async.TaskGroup
  connect : async () -> @Concurrent.Outcome[
    @Net.WebSocketConn,
    @Net.SocketError,
  ]
  connection_params : async () -> Json?
  ack_timeout_ms : Int32
  keep_alive_ms : Int32?
  idle_timeout_ms : Int32
  reconnect : @Schedule.StepSchedule[Int64, TransportError]?
  clock : @Async.AsyncClock
  /// Operations waiting for results, by id.
  ops : Map[String, WsOperation]
  mut next_id : Int32
  /// Operation streams between registration and release.
  mut active : Int32
  mut idle_generation : Int32
  mut idle_timer : @async.Task[Unit]?
  mut session : WsSession?
  /// The task group has ended: new operations fail at once.
  mut closed : Bool
}

///|
fn ws_subscribe_message(op : WsOperation) -> Json {
  // Per-request headers and URL parameters do not apply: graphql-ws has
  // none per operation.
  {
    "id": Json::string(op.id),
    "type": "subscribe",
    "payload": op.request.to_json(),
  }
}

///|
/// Fail and forget every waiting operation.
fn WsClient::fail_all(self : WsClient, err : TransportError) -> Unit {
  let ops = self.ops.values().to_array()
  self.ops.clear()
  for op in ops {
    ignore(op.events.try_offer(WsLost(err)))
  }
}

///|
/// Send `subscribe` for every operation not yet sent on this socket.
async fn WsClient::subscribe_pending(
  self : WsClient,
  conn : @Net.WebSocketConn,
) -> Unit {
  for op in self.ops.values().to_array() {
    if op.subscribed {
      continue
    }
    op.subscribed = true
    match conn.send_text(ws_subscribe_message(op).stringify()) {
      Success(_) => ()
      Failure(e) | FailureWithCleanup(e, _) =>
        raise WsFailure(ws_socket_error(e))
      _ => raise WsFailure(ws_closed())
    }
  }
}

///|
/// Run one socket of `session`: connect, `connection_init`, then read
/// until the socket is lost. Returns why it ended and whether the server
/// acknowledged it.
async fn WsClient::run_socket(
  self : WsClient,
  session : WsSession,
) -> (TransportError, Bool) {
  session.acked = false
  session.received = true
  let attempt = (self.connect)() catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      return (
        TransportError::make(
          "The graphql-ws connection failed: \{error_message(err)}",
        ),
        false,
      )
    }
  }
  let conn = match attempt {
    Success(c) => c
    Failure(e) | FailureWithCleanup(e, _) => return (ws_socket_error(e), false)
    Defect(d) =>
      return (
        TransportError::make("The graphql-ws connection failed: \{d.message}"),
        false,
      )
    _ => {
      // Interrupted: let the cancellation propagate.
      @async.pause()
      return (ws_closed(), false)
    }
  }
  session.socket = Some(conn)
  defer {
    session.socket = None
    conn.close()
  }
  let mut acked = false
  let send = async fn(json : Json) {
    match conn.send_text(json.stringify()) {
      Success(_) => ()
      Failure(e) | FailureWithCleanup(e, _) =>
        raise WsFailure(ws_socket_error(e))
      _ => raise WsFailure(ws_closed())
    }
  }
  let invalid = async fn(reason : String) -> Unit {
    ignore(conn.send_close(code=4400, reason="Invalid message"))
    raise WsFailure(ws_invalid(reason))
  }
  let run = async fn() {
    @async.with_task_group(g => {
      let params = (self.connection_params)() catch {
        err => {
          if @async.is_being_cancelled() {
            raise err
          }
          raise WsFailure(
            TransportError::make(
              "graphql-ws connection_params failed: \{error_message(err)}",
            ),
          )
        }
      }
      let init : Map[String, Json] = { "type": "connection_init" }
      if params is Some(p) {
        init["payload"] = p
      }
      send(Json::object(init))
      // The ack timeout starts once connection_init is sent.
      let ack_timer = g.spawn(no_wait=true, () => {
        if self.clock.sleep_ms(self.ack_timeout_ms.to_int64()) && !session.acked {
          raise WsFailure(
            TransportError::make(
              "The graphql-ws server did not send connection_ack",
            ),
          )
        }
      })
      while true {
        let text = match conn.recv() {
          Success(Some(Text(t))) => t
          Success(Some(Binary(b))) => @utf8.decode_lossy(b)
          Success(None) => raise WsFailure(ws_closed())
          Failure(e) | FailureWithCleanup(e, _) =>
            raise WsFailure(ws_socket_error(e))
          _ => {
            // Interrupted: let the cancellation propagate.
            @async.pause()
            raise WsFailure(ws_closed())
          }
        }
        // Any frame answers a keep-alive ping.
        session.received = true
        let json = @json.parse(text) catch {
          err => {
            invalid(error_message(err))
            continue
          }
        }
        guard json is Object(m) else {
          invalid("expected an object")
          continue
        }
        let kind = match m.get("type") {
          Some(String(k)) => k
          _ => {
            invalid("message without a type")
            continue
          }
        }
        match kind {
          "connection_ack" | "ping" | "pong" => {
            if m.get("payload") is Some(p) && !(p is (Null | Object(_))) {
              invalid("\{kind} with a payload that is not an object")
            }
            if kind == "ping" {
              send({ "type": "pong" })
            } else if kind == "connection_ack" && !session.acked {
              session.acked = true
              acked = true
              ack_timer.cancel()
              self.subscribe_pending(conn)
              if self.keep_alive_ms is Some(ms) {
                g.spawn_bg(no_wait=true, () => {
                  while self.clock.sleep_ms(ms.to_int64()) {
                    if !session.received {
                      raise WsFailure(
                        TransportError::make(
                          "The graphql-ws server did not answer the keep-alive ping",
                        ),
                      )
                    }
                    session.received = false
                    send({ "type": "ping" })
                  }
                })
              }
            }
          }
          "next" | "error" | "complete" => {
            guard m.get("id") is Some(String(id)) && id != "" else {
              invalid("\{kind} without an id")
              continue
            }
            let payload = m.get("payload").unwrap_or(Json::null())
            if kind == "next" && !(payload is Object(_)) {
              invalid("next with a payload that is not an object")
            }
            if kind == "error" && !is_formatted_errors(payload) {
              invalid(
                "error with a payload that is not a list of GraphQL errors",
              )
            }
            // Unknown ids, including operations already completed, are
            // dropped.
            guard self.ops.get(id) is Some(op) else { continue }
            match kind {
              "next" => ignore(op.events.try_offer(WsNext(payload)))
              "error" => {
                self.ops.remove(id)
                ignore(op.events.try_offer(WsError(payload)))
              }
              _ => {
                self.ops.remove(id)
                ignore(op.events.try_offer(WsComplete))
              }
            }
          }
          other => invalid("unknown type \{Json::string(other).stringify()}")
        }
      }
    })
  }
  let reason = try {
    run()
    ws_closed()
  } catch {
    WsFailure(e) => e
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      TransportError::make(
        "The graphql-ws connection failed: \{error_message(err)}",
      )
    }
  }
  (reason, acked)
}

///|
/// Run a connection until it is closed, gives up, or has no operations
/// left; reopen lost sockets as `reconnect` allows.
async fn WsClient::run_session(self : WsClient, session : WsSession) -> Unit {
  defer {
    if self.session is Some(s) && physical_equal(s, session) {
      self.session = None
    }
    self.fail_all(ws_closed())
  }
  let mut step = self.reconnect.map(s => s.to_step())
  while true {
    let (lost, acked) = self.run_socket(session)
    if session.closing || @async.is_being_cancelled() {
      return
    }
    if acked {
      step = self.reconnect.map(s => s.to_step())
    }
    let retry = step is Some(_) && ws_retryable(lost)
    // Queries and mutations already sent are never replayed; operations
    // not sent yet and subscriptions are, after the next connection_ack.
    for op in self.ops.values().to_array() {
      if !retry || (op.subscribed && !(op.request.kind is Subscription)) {
        self.ops.remove(op.id)
        ignore(op.events.try_offer(WsLost(lost)))
      } else {
        op.subscribed = false
      }
    }
    if self.ops.is_empty() {
      return
    }
    guard step is Some(f) else { return }
    match f(self.clock.now_ms(), lost) {
      Continue(_, delay) =>
        if !self.clock.sleep_ms(if delay < 0L { 0L } else { delay }) {
          return
        }
      Done(_) => {
        self.fail_all(lost)
        return
      }
    }
    if session.closing || self.ops.is_empty() {
      return
    }
  }
}

///|
/// Close `session` with code 1000 (graphql-ws "Normal Closure").
fn WsClient::close_session(self : WsClient, session : WsSession) -> Unit {
  session.closing = true
  if self.session is Some(s) && physical_equal(s, session) {
    self.session = None
  }
  match (session.socket, self.closed) {
    (Some(conn), false) =>
      self.group.spawn_bg(no_wait=true, allow_failure=true, () => {
        ignore(conn.send_close(code=1000, reason="Normal Closure"))
        if session.task is Some(t) {
          t.cancel()
        }
      })
    _ => if session.task is Some(t) { t.cancel() }
  }
}

///|
/// After the last operation is released: close at once, or after
/// `idle_timeout_ms` unless an operation starts in between.
fn WsClient::close_if_idle(self : WsClient) -> Unit {
  guard self.active == 0 && self.session is Some(session) else { return }
  if self.idle_timeout_ms <= 0 || self.closed {
    self.close_session(session)
    return
  }
  self.cancel_idle_timer()
  let generation = self.idle_generation
  self.idle_timer = Some(
    self.group.spawn(no_wait=true, allow_failure=true, () => {
      if self.clock.sleep_ms(self.idle_timeout_ms.to_int64()) &&
        generation == self.idle_generation &&
        self.active == 0 &&
        self.session is Some(s) &&
        physical_equal(s, session) {
        self.idle_timer = None
        self.close_session(session)
      }
    }),
  )
}

///|
/// Drop a pending idle close (a new operation started).
fn WsClient::cancel_idle_timer(self : WsClient) -> Unit {
  self.idle_generation += 1
  if self.idle_timer is Some(t) {
    self.idle_timer = None
    t.cancel()
  }
}

///|
/// Register an operation, opening the connection when there is none.
fn WsClient::register(
  self : WsClient,
  request : GraphQLRequest,
) -> WsOperation raise WsFailure {
  if self.closed {
    raise WsFailure(
      TransportError::make(
        "The graphql-ws transport's task group has ended",
        fatal=true,
      ),
    )
  }
  self.next_id += 1
  self.active += 1
  self.cancel_idle_timer()
  let op : WsOperation = {
    id: self.next_id.to_string(),
    request,
    events: @State.Queue::unbounded(),
    subscribed: false,
  }
  self.ops[op.id] = op
  if self.session is None {
    let session : WsSession = {
      socket: None,
      acked: false,
      received: true,
      closing: false,
      task: None,
    }
    self.session = Some(session)
    session.task = Some(
      self.group.spawn(no_wait=true, allow_failure=true, () => {
        self.run_session(session)
      }),
    )
  }
  op
}

///|
/// Forget an operation; send `complete` when the server still runs it.
async fn WsClient::release(self : WsClient, op : WsOperation) -> Unit {
  self.active -= 1
  if self.ops.get(op.id) is Some(o) && physical_equal(o, op) {
    self.ops.remove(op.id)
    if op.subscribed &&
      self.session is Some(session) &&
      session.acked &&
      session.socket is Some(conn) {
      ignore(
        conn.send_text(
          ({ "id": Json::string(op.id), "type": "complete" } : Json).stringify(),
        ),
      )
    }
  }
  self.close_if_idle()
}

///|
fn WsClient::operation(
  self : WsClient,
  request : GraphQLRequest,
) -> @Stream.Stream[ProtocolResponse, TransportError] {
  @Stream.Stream::callback(emitter => {
    let op = self.register(request) catch {
      WsFailure(e) => {
        emitter.fail(e)
        return
      }
    }
    // The consumer may stop at any time; the release (and its
    // `complete`) still has to happen.
    defer (@async.protect_from_cancel(() => self.release(op)) catch { _ => () })
    // On an acknowledged connection, subscribe right away; otherwise the
    // reader subscribes every pending operation on connection_ack.
    if self.session is Some(session) &&
      session.acked &&
      session.socket is Some(conn) &&
      !op.subscribed {
      op.subscribed = true
      ignore(conn.send_text(ws_subscribe_message(op).stringify()))
    }
    while true {
      match op.events.take() {
        Value(WsNext(body)) =>
          if !emitter.emit({ body, status: None, headers: [], }) {
            break
          }
        Value(WsError(payload)) => {
          // The server rejected the operation; the client fails it with a
          // ResponseError.
          ignore(
            emitter.emit({
              body: { "errors": payload },
              status: None,
              headers: [],
            }),
          )
          break
        }
        Value(WsComplete) => break
        Value(WsLost(e)) => {
          emitter.fail(e)
          break
        }
        _ => break
      }
    }
  })
}

///|
/// graphql-transport-ws over one shared WebSocket (Effect
/// `GraphQLProtocol.makeWebSocket`, graphql-ws `createClient`): every
/// operation of this transport is multiplexed over a single connection
/// opened by `connect`.
///
/// - The connection opens lazily with the first operation:
///   `connection_init` (payload from `connection_params`, evaluated for
///   every new socket so tokens can refresh), then `connection_ack` within
///   `ack_timeout_ms`. Operations wait for the ack, then get their own
///   `subscribe` with ids "1", "2", ...; `next` / `error` / `complete`
///   are routed by id and unknown ids are ignored. Per-request headers and
///   URL parameters do not apply.
/// - Stopping or interrupting an operation's stream before the server
///   completed it sends `complete` for its id.
/// - After the last operation ends the socket is closed with code 1000, at
///   once (`idle_timeout_ms` 0, graphql-ws `lazyCloseTimeout`) or after
///   `idle_timeout_ms` unless another operation starts in between.
/// - `keep_alive_ms` (default 10 s, `None` to disable): a `ping` per
///   interval; no server frame within the next interval loses the
///   connection with a retryable error. Server pings get a `pong`.
/// - A lost connection fails its operations with a `TransportError`
///   carrying the close code (see `is_fatal_close_code`), and the next
///   operation reconnects. With `reconnect` (e.g.
///   `default_websocket_reconnect()` for graphql-ws behaviour), a
///   retryable loss instead reopens the socket after the schedule's delay
///   and subscribes again the subscriptions and the operations not sent
///   yet; queries and mutations already sent are never replayed and fail.
///   Attempts start over after each `connection_ack`; when the schedule is
///   done the remaining operations fail with the last error.
/// - Invalid server messages close the socket with fatal code 4400; server
///   `error` messages become `{"errors": ...}` responses.
/// - The reader, timers and closes run as `no_wait` tasks of `group`; when
///   the group ends the socket is dropped and new operations fail with a
///   fatal error. `group` must still be running when this is called.
/// - `clock` paces the ack timeout, keep-alive, idle timeout and reconnect
///   delays (`@Async.AsyncClock::from_test_clock` in tests).
pub fn GraphQLProtocol::websocket(
  group : @async.TaskGroup,
  connect : async () -> @Concurrent.Outcome[
    @Net.WebSocketConn,
    @Net.SocketError,
  ],
  connection_params~ : async () -> Json? = () => None,
  ack_timeout_ms~ : Int32 = 10000,
  keep_alive_ms~ : Int32? = Some(10000),
  idle_timeout_ms~ : Int32 = 0,
  reconnect? : @Schedule.StepSchedule[Int64, TransportError],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> GraphQLProtocol {
  let client : WsClient = {
    group,
    connect,
    connection_params,
    ack_timeout_ms,
    keep_alive_ms,
    idle_timeout_ms,
    reconnect,
    clock,
    ops: Map([]),
    next_id: 0,
    active: 0,
    idle_generation: 0,
    idle_timer: None,
    session: None,
    closed: false,
  }
  // Notice the end of the group: spawning into a finished group is not
  // allowed, so new operations must fail instead.
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    defer {
      client.closed = true
    }
    ignore(@Async.AsyncClock::live().sleep(@Concurrent.Duration::infinity()))
  })
  let subscribe = (request : GraphQLRequest) => client.operation(request)
  let execute = async fn(
    request : GraphQLRequest,
  ) -> @Concurrent.Outcome[ProtocolResponse, TransportError] {
    let mut first : ProtocolResponse? = None
    let outcome = subscribe(request).run_for_each_while(r => {
      first = Some(r)
      Success(false)
    })
    match (outcome, first) {
      (_, Some(r)) => Success(r)
      (Failure(e), None) => Failure(e)
      _ =>
        Failure(
          TransportError::make(
            "The graphql-ws operation completed without a result",
          ),
        )
    }
  }
  { execute_fn: execute, subscribe_fn: subscribe, }
}

///|
/// graphql-transport-ws to `url` (`ws://` or `wss://`) over one shared
/// connection, sending `headers` with the upgrade request (Effect
/// `GraphQLProtocol.makeWebSocket` with a URL); the other options are as
/// in `GraphQLProtocol::websocket`.
pub fn GraphQLProtocol::websocket_url(
  group : @async.TaskGroup,
  url : String,
  headers~ : ArrayView[(String, String)] = [],
  connection_params~ : async () -> Json? = () => None,
  ack_timeout_ms~ : Int32 = 10000,
  keep_alive_ms~ : Int32? = Some(10000),
  idle_timeout_ms~ : Int32 = 0,
  reconnect? : @Schedule.StepSchedule[Int64, TransportError],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> GraphQLProtocol {
  let headers = headers.to_owned()
  GraphQLProtocol::websocket(
    group,
    () => {
      @Net.WebSocketConn::connect(
        url,
        protocols=[GRAPHQL_TRANSPORT_WS_PROTOCOL],
        headers~,
      )
    },
    connection_params~,
    ack_timeout_ms~,
    keep_alive_ms~,
    idle_timeout_ms~,
    reconnect?,
    clock~,
  )
}
