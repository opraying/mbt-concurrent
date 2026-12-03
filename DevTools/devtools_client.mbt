/// - **Overlay**: raii-async — Reconnecting devtools client mirroring Tracer spans and MetricRegistry snapshots over a WebSocket (Effect DevToolsClient).

///|
/// Default devtools server URL (the Effect devtools extension's port).
pub let default_url : String = "ws://localhost:34437"

///|
/// Tuning knobs of a `DevToolsClient`, shared by `DevToolsClient::make` and
/// the DevTools layers.
pub struct DevToolsClientOptions {
  reconnect : @Schedule.StepSchedule[Int32, @Net.SocketError]
  ping_interval : @Concurrent.Duration
  metrics_interval : @Concurrent.Duration?
  startup_timeout : @Concurrent.Duration
  open_timeout : @Concurrent.Duration
  shutdown_timeout : @Concurrent.Duration
  buffer_capacity : Int32
  max_batch_size : Int32
  max_line_size : Int32
  max_active_spans : Int32
  headers : Array[(String, String)]
  trust : @Net.TlsTrust
  clock : @Async.AsyncClock
}

///|
/// Build client options. Defaults follow Effect where it has one:
///
/// - `reconnect` (default `spaced(1 s)` forever): delay between connection
///   attempts; when the schedule is done the client gives up and drops
///   everything sent to it. The schedule restarts after a connection that
///   received a server message.
/// - `ping_interval` (3 s): heartbeat `Ping` period while connected.
/// - `metrics_interval` (none): also push a `MetricsSnapshot` periodically;
///   by default snapshots are sent when the server asks (`MetricsRequest`)
///   and once at shutdown, as in Effect.
/// - `startup_timeout` (1 s): `make` waits at most this long for the first
///   server reply so early spans are not reordered, but returns at once when
///   the first connection attempt fails, so an absent server costs nothing.
/// - `open_timeout` (5 s): bound of one TCP + WebSocket handshake.
/// - `shutdown_timeout` (1 s): how long `shutdown` drains buffered messages.
/// - `buffer_capacity` (4096): messages kept while disconnected; the oldest
///   are dropped beyond it (`dropped_count`), so a missing server never grows
///   memory without bound.
/// - `max_batch_size` (256): messages per WebSocket text frame.
/// - `max_line_size` (1 MiB): longest accepted server line.
/// - `max_active_spans` (10000): active spans remembered to send full
///   parent payloads; beyond it parents are sent as `ExternalSpan`.
/// - `headers`, `trust`: forwarded to `@Net.WebSocketConn::connect`.
/// - `clock`: drives reconnect delays, heartbeats and timestamps of waits.
pub fn DevToolsClientOptions::new(
  reconnect? : @Schedule.StepSchedule[Int32, @Net.SocketError],
  ping_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(3L),
  metrics_interval? : @Concurrent.Duration,
  startup_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(1L),
  open_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(5L),
  shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(1L),
  buffer_capacity~ : Int32 = 4096,
  max_batch_size~ : Int32 = 256,
  max_line_size~ : Int32 = 1048576,
  max_active_spans~ : Int32 = 10000,
  headers~ : ArrayView[(String, String)] = [],
  trust~ : @Net.TlsTrust = SystemRoot,
  clock? : @Async.AsyncClock,
) -> DevToolsClientOptions {
  {
    reconnect: match reconnect {
      Some(s) => s
      None => @Schedule.StepSchedule::spaced(@Concurrent.Duration::seconds(1L))
    },
    ping_interval,
    metrics_interval,
    startup_timeout,
    open_timeout,
    shutdown_timeout,
    buffer_capacity: if buffer_capacity < 1 {
      1
    } else {
      buffer_capacity
    },
    max_batch_size: if max_batch_size < 1 {
      1
    } else {
      max_batch_size
    },
    max_line_size: if max_line_size < 1 {
      1
    } else {
      max_line_size
    },
    max_active_spans: if max_active_spans < 0 {
      0
    } else {
      max_active_spans
    },
    headers: headers.to_owned(),
    trust,
    clock: match clock {
      Some(c) => c
      None => @Async.AsyncClock::live()
    },
  }
}

///|
/// Devtools client (Effect `DevToolsClient`): queues spans, span events and
/// metric snapshots and streams them as NDJSON over a WebSocket that is
/// reconnected with a `Schedule`, answering server `MetricsRequest`s.
///
/// Sending never blocks or fails: while disconnected messages wait in a
/// bounded buffer (oldest dropped first), so a missing or slow server cannot
/// slow down or break the traced program.
pub struct DevToolsClient {
  priv queue : @State.Queue[Request, Unit]
  priv options : DevToolsClientOptions
  priv registry : @Observe.MetricRegistry?
  priv ready : @State.Queue[Unit, Unit]
  priv active : Map[String, Span]
  priv subscriptions : Array[@Observe.TracerSubscription]
  priv mut engine : @async.Task[Unit]?
  priv mut connected : Bool
  priv mut closing : Bool
  priv mut stopped : Bool
  priv mut dropped : Int64
  priv mut sent : Int64
  priv mut connections : Int32
}

///|
let devtools_client_tag : @Layer.ServiceTag[DevToolsClient] = @Layer.ServiceTag::new(
  "opraying/concurrent/DevTools/DevToolsClient",
)

///|
/// Service tag of the `DevToolsClient` provided by `DevToolsClient::layer`.
pub fn DevToolsClient::tag() -> @Layer.ServiceTag[DevToolsClient] {
  devtools_client_tag
}

///|
/// Start a devtools client in `group` (Effect `DevToolsClient.make`).
///
/// It connects to `url` (default `ws://localhost:34437`), or calls `connect`
/// for each attempt when given (a custom transport, e.g. one end of
/// `@Net.WebSocketConn::pair` in tests). Each connection first sends `Ping`,
/// then the buffered messages; a `MetricsRequest` is answered with a snapshot
/// of `registry` (empty without one). The background task is a `no_wait`
/// child of `group`: it stops when the group ends, and `shutdown` (also
/// registered on `scope` when given) drains the buffer first.
pub async fn DevToolsClient::make(
  group : @async.TaskGroup,
  url~ : String = default_url,
  connect? : async () -> @Concurrent.Outcome[
    @Net.WebSocketConn,
    @Net.SocketError,
  ],
  registry? : @Observe.MetricRegistry,
  scope? : @Async.AsyncScope,
  options~ : DevToolsClientOptions = DevToolsClientOptions::new(),
) -> DevToolsClient noraise {
  let client : DevToolsClient = {
    queue: @State.Queue::sliding(options.buffer_capacity),
    options,
    registry,
    ready: @State.Queue::sliding(1),
    active: Map([]),
    subscriptions: [],
    engine: None,
    connected: false,
    closing: false,
    stopped: false,
    dropped: 0L,
    sent: 0L,
    connections: 0,
  }
  let connector = match connect {
    Some(f) => f
    None =>
      async fn() {
        @Net.WebSocketConn::connect(
          url,
          headers=options.headers[:],
          timeout=options.open_timeout,
          trust=options.trust,
        )
      }
  }
  client.engine = Some(
    group.spawn(no_wait=true, allow_failure=true, () => {
      client.run_engine(connector)
    }),
  )
  if scope is Some(sc) {
    ignore(
      sc.add_finalizer("DevToolsClient", async fn(_) {
        client.shutdown()
        Ok(())
      }),
    )
  }
  if options.startup_timeout.to_millis() is Some(ms) && ms > 0L {
    ignore(
      options.clock.timeout_outcome(options.startup_timeout, async fn() -> @Concurrent.Outcome[
        Unit,
        Unit,
      ] {
        ignore(client.ready.take())
        Success(())
      }),
    )
  }
  client
}

///|
/// Queue a message for the server without blocking (Effect
/// `DevToolsClient.sendUnsafe`). When the buffer is full the oldest message
/// is dropped; after `shutdown`, or once the reconnect schedule gave up,
/// messages are dropped. Both are counted by `dropped_count`.
pub fn DevToolsClient::send_unsafe(
  self : DevToolsClient,
  request : Request,
) -> Unit {
  if self.stopped || (self.closing && !self.connected) {
    self.dropped = self.dropped + 1L
    return
  }
  if self.queue.size() >= self.options.buffer_capacity {
    self.dropped = self.dropped + 1L
  }
  if !self.queue.try_offer(request) {
    self.dropped = self.dropped + 1L
  }
}

///|
/// Return `true` while a connection is open and the server has answered.
pub fn DevToolsClient::is_connected(self : DevToolsClient) -> Bool {
  self.connected
}

///|
/// Number of messages dropped because the buffer was full or the client was
/// stopped.
pub fn DevToolsClient::dropped_count(self : DevToolsClient) -> Int64 {
  self.dropped
}

///|
/// Number of messages written to a connection so far.
pub fn DevToolsClient::sent_count(self : DevToolsClient) -> Int64 {
  self.sent
}

///|
/// Number of messages waiting to be sent.
pub fn DevToolsClient::buffered(self : DevToolsClient) -> Int32 {
  self.queue.size()
}

///|
/// Number of connections on which the server answered.
pub fn DevToolsClient::connection_count(self : DevToolsClient) -> Int32 {
  self.connections
}

///|
/// Snapshot the metric registry as a devtools `MetricsSnapshot` request.
pub fn DevToolsClient::metrics_snapshot(self : DevToolsClient) -> Request {
  match self.registry {
    Some(r) => MetricsSnapshot(metrics_of_registry(r))
    None => MetricsSnapshot([])
  }
}

///|
/// Stop the client gracefully: detach from tracers, queue a final metrics
/// snapshot, let an open connection drain the buffer (at most
/// `shutdown_timeout`) and close it with a normal close frame; without a
/// connection the background task is cancelled at once. Idempotent.
pub async fn DevToolsClient::shutdown(self : DevToolsClient) -> Unit noraise {
  if self.closing {
    return
  }
  for sub in self.subscriptions {
    ignore(sub.unsubscribe())
  }
  self.subscriptions.clear()
  if self.connected && !self.stopped {
    self.send_unsafe(self.metrics_snapshot())
  }
  self.closing = true
  guard self.engine is Some(task) else { return }
  if self.connected && !self.stopped {
    ignore(self.queue.end())
    let budget = self.options.shutdown_timeout.to_millis().unwrap_or(1000L)
    let ms = if budget > 2147483647L {
      2147483647
    } else if budget < 0L {
      0
    } else {
      budget.to_int()
    }
    let finished = @async.with_timeout_opt(ms, () => task.wait()) catch {
      _ => None
    }
    if finished is None {
      task.cancel()
    }
  } else {
    task.cancel()
  }
  self.stopped = true
  self.connected = false
  ignore(self.queue.shutdown())
}

///|
fn DevToolsClient::signal_ready(self : DevToolsClient) -> Unit {
  ignore(self.ready.try_offer(()))
}

///|
/// The reconnect loop: one session per connection, delays from the schedule.
async fn DevToolsClient::run_engine(
  self : DevToolsClient,
  connect : async () -> @Concurrent.Outcome[
    @Net.WebSocketConn,
    @Net.SocketError,
  ],
) -> Unit {
  let clock = self.options.clock
  let mut driver = self.options.reconnect.to_driver()
  defer {
    self.connected = false
    self.signal_ready()
  }
  for ;; {
    if self.closing || @async.is_being_cancelled() {
      return
    }
    let error : @Net.SocketError = match connect() {
      Success(conn) => {
        let (answered, err) = self.run_session(conn)
        if answered {
          driver = self.options.reconnect.to_driver()
        }
        err
      }
      Failure(e) | FailureWithCleanup(e, _) => e
      Interrupted(_) | InterruptedWithCleanup(_, _) => return
      Defect(d) => OpenError(d.message)
    }
    self.connected = false
    // The first failed attempt releases `make`'s startup wait at once.
    self.signal_ready()
    if self.closing || @async.is_being_cancelled() {
      return
    }
    match driver.step(clock.now_ms(), error) {
      Continue(_, delay) =>
        if !clock.sleep_ms(if delay < 0L { 0L } else { delay }) {
          return
        }
      Done(_) => {
        // Gave up: stop buffering so memory stays flat.
        self.stopped = true
        ignore(self.queue.shutdown())
        return
      }
    }
  }
}

///|
/// Run one connection until it fails or the queue is drained after
/// `shutdown`. Returns whether the server answered and the end reason.
async fn DevToolsClient::run_session(
  self : DevToolsClient,
  conn : @Net.WebSocketConn,
) -> (Bool, @Net.SocketError) {
  let answered : Ref[Bool] = { val: false, }
  let error : Ref[@Net.SocketError] = {
    val: ReadError("devtools connection closed"),
  }
  defer conn.close()
  let clock = self.options.clock
  // Ping first: the first reply marks the connection as live.
  if conn.send_text(ndjson_chunk([Request::Ping.encode()])) is Failure(e) {
    return (false, e)
  }
  let run = async fn() {
    @async.with_task_group(g => {
      // Writer: drain the queue in batches, one NDJSON chunk per text frame.
      g.spawn_bg(allow_failure=true, () => {
        let batch : Array[String] = []
        for ;; {
          match self.queue.take() {
            Value(first) => {
              batch.clear()
              batch.push(first.encode())
              for item in self.queue.take_up_to(self.options.max_batch_size - 1) {
                batch.push(item.encode())
              }
              match conn.send_text(ndjson_chunk(batch[:])) {
                Success(_) => self.sent = self.sent + batch.length().to_int64()
                Failure(e) | FailureWithCleanup(e, _) => {
                  error.val = e
                  g.return_immediately()
                  return
                }
                _ => {
                  g.return_immediately()
                  return
                }
              }
            }
            _ => {
              // Ended by `shutdown`: everything is written, close cleanly.
              ignore(conn.send_close(code=1000))
              error.val = CloseError(
                code=1000,
                reason="devtools client shut down",
              )
              g.return_immediately()
              return
            }
          }
        }
      })
      // Reader: NDJSON responses.
      g.spawn_bg(allow_failure=true, () => {
        let lines = LineSplitter::new(self.options.max_line_size)
        for ;; {
          match conn.recv() {
            Success(Some(message)) =>
              match lines.feed(message_text(message)) {
                Some(complete) =>
                  for line in complete {
                    if is_blank_line(line) {
                      continue
                    }
                    match (Ok(Response::decode(line)) catch { e => Err(e) }) {
                      Ok(response) => {
                        if !answered.val {
                          answered.val = true
                          self.connected = true
                          self.connections = self.connections + 1
                          self.signal_ready()
                        }
                        if response is MetricsRequest {
                          self.send_unsafe(self.metrics_snapshot())
                        }
                      }
                      Err(err) => {
                        error.val = ReadError(
                          "invalid devtools response: \{err}",
                        )
                        g.return_immediately()
                        return
                      }
                    }
                  }
                None => {
                  error.val = ReadError("devtools response line too long")
                  g.return_immediately()
                  return
                }
              }
            Success(None) => {
              error.val = ReadError("devtools server closed the connection")
              g.return_immediately()
              return
            }
            Failure(e) | FailureWithCleanup(e, _) => {
              error.val = e
              g.return_immediately()
              return
            }
            _ => {
              g.return_immediately()
              return
            }
          }
        }
      })
      // Heartbeat.
      g.spawn_bg(no_wait=true, allow_failure=true, () => {
        if self.options.ping_interval.to_millis() is Some(ms) && ms > 0L {
          while clock.sleep_ms(ms) {
            if !self.closing {
              self.send_unsafe(Ping)
            }
          }
        }
      })
      // Optional periodic metrics.
      if self.options.metrics_interval is Some(interval) &&
        interval.to_millis() is Some(ms) &&
        ms > 0L {
        g.spawn_bg(no_wait=true, allow_failure=true, () => {
          while clock.sleep_ms(ms) {
            if !self.closing {
              self.send_unsafe(self.metrics_snapshot())
            }
          }
        })
      }
    })
  }
  run() catch {
    _ => ()
  }
  (answered.val, error.val)
}

// ---------------------------------------------------------------------------
// Tracer bridge (Effect `DevToolsClient.makeTracer`).

///|
fn ms_to_ns(ms : Int64) -> Int64 {
  ms * 1000000L
}

///|
fn string_attributes(
  pairs : ArrayView[(String, String)],
) -> Array[(String, Json)] {
  let out : Array[(String, Json)] = []
  for pair in pairs {
    out.push((pair.0, Json::string(pair.1)))
  }
  out
}

///|
fn DevToolsClient::span_payload(
  self : DevToolsClient,
  span : @Observe.Span,
) -> Span {
  let snap = span.snapshot()
  let status : SpanStatus = match (snap.end_ms, snap.status) {
    (Some(end_ms), Some(exit)) =>
      Ended(
        start_time=ms_to_ns(snap.start_ms),
        end_time=ms_to_ns(end_ms),
        exit=SpanExit::from_exit_status(exit),
      )
    _ => Started(start_time=ms_to_ns(snap.start_ms))
  }
  let parent = match snap.parent_span_id {
    None => None
    Some(pid) =>
      match self.active.get(pid) {
        Some(p) => Some(Local(p))
        None =>
          Some(
            External({
              span_id: pid,
              trace_id: snap.trace_id,
              sampled: snap.sampled,
            }),
          )
      }
  }
  {
    span_id: snap.span_id,
    trace_id: snap.trace_id,
    name: snap.name,
    sampled: snap.sampled,
    attributes: string_attributes(snap.attributes[:]),
    status,
    parent,
  }
}

///|
fn DevToolsClient::on_span(
  self : DevToolsClient,
  event : @Observe.SpanLifecycle,
) -> Unit {
  if self.stopped || self.closing {
    // Nothing will be sent: skip building payloads on the traced path.
    self.dropped = self.dropped + 1L
    return
  }
  match event {
    SpanStarted(span) => {
      let payload = self.span_payload(span)
      if self.active.length() < self.options.max_active_spans {
        self.active[payload.span_id] = payload
      }
      self.send_unsafe(Span(payload))
    }
    SpanEventAdded(span, ev) =>
      self.send_unsafe(
        SpanEvent({
          trace_id: span.trace_id(),
          span_id: span.span_id(),
          name: ev.name,
          start_time: ms_to_ns(ev.timestamp_ms),
          attributes: if ev.attributes.is_empty() {
            None
          } else {
            Some(string_attributes(ev.attributes[:]))
          },
        }),
      )
    SpanEnded(span) => {
      let payload = self.span_payload(span)
      self.active.remove(payload.span_id)
      self.send_unsafe(Span(payload))
    }
  }
}

///|
/// Mirror every span of `tracer` (a fresh `@Observe.Tracer` when omitted) to
/// devtools and return the tracer (Effect `DevToolsClient.makeTracer`): span
/// starts and ends are sent as `Span` (with the parent payload while the
/// parent is active, else an `ExternalSpan`), and events as `SpanEvent`;
/// times are converted to epoch nanoseconds. `shutdown` detaches it.
pub fn DevToolsClient::make_tracer(
  self : DevToolsClient,
  tracer? : @Observe.Tracer,
) -> @Observe.Tracer {
  let t = match tracer {
    Some(t) => t
    None => @Observe.Tracer::new(clock=self.options.clock.as_clock())
  }
  if !self.closing {
    self.subscriptions.push(t.subscribe(event => self.on_span(event)))
  }
  t
}

// ---------------------------------------------------------------------------
// Metrics bridge (Effect `Metric.snapshotUnsafe` as sent by DevToolsClient).

///|
let max_finite_double : Double = 1.7976931348623157e308

///|
fn optional_description(d : String) -> String? {
  if d == "" {
    None
  } else {
    Some(d)
  }
}

///|
fn optional_labels(
  labels : Array[(String, String)],
) -> Array[(String, String)]? {
  if labels.is_empty() {
    None
  } else {
    Some(labels)
  }
}

///|
/// Convert one `@Observe.MetricSnapshot` to its devtools `Metric`; empty
/// descriptions and label sets become `null`, and an empty histogram or
/// summary reports Effect's initial `min`/`max` (+/- `Number.MAX_VALUE`).
pub fn Metric::from_snapshot(
  snapshot : @Observe.MetricSnapshot,
  incremental~ : Bool = false,
) -> Metric {
  match snapshot {
    CounterSnapshot(name~, description~, labels~, value~) =>
      Counter(
        id=name,
        description=optional_description(description),
        attributes=optional_labels(labels),
        count=Number(value),
        incremental~,
      )
    GaugeSnapshot(name~, description~, labels~, value~) =>
      Gauge(
        id=name,
        description=optional_description(description),
        attributes=optional_labels(labels),
        value=Number(value),
      )
    HistogramSnapshot(
      name~,
      description~,
      labels~,
      buckets~,
      count~,
      sum~,
      min~,
      max~,
    ) =>
      Histogram(
        id=name,
        description=optional_description(description),
        attributes=optional_labels(labels),
        buckets~,
        count~,
        min=min.unwrap_or(max_finite_double),
        max=max.unwrap_or(-max_finite_double),
        sum~,
      )
    SummarySnapshot(
      name~,
      description~,
      labels~,
      quantiles~,
      count~,
      sum~,
      min~,
      max~,
    ) => {
      let qs : Array[(Double, Double?)] = []
      for q in quantiles {
        qs.push((q.0, Some(q.1)))
      }
      Summary(
        id=name,
        description=optional_description(description),
        attributes=optional_labels(labels),
        quantiles=qs,
        count~,
        min=min.unwrap_or(max_finite_double),
        max=max.unwrap_or(-max_finite_double),
        sum~,
      )
    }
    FrequencySnapshot(name~, description~, labels~, counts~, ..) =>
      Frequency(
        id=name,
        description=optional_description(description),
        attributes=optional_labels(labels),
        occurrences=counts,
      )
  }
}

///|
fn metrics_of_registry(registry : @Observe.MetricRegistry) -> Array[Metric] {
  let out : Array[Metric] = []
  for snap in registry.snapshot() {
    let incremental = match snap {
      CounterSnapshot(name~, labels~, ..) =>
        registry.counter_is_incremental(name, labels=labels[:]).unwrap_or(false)
      _ => false
    }
    out.push(Metric::from_snapshot(snap, incremental~))
  }
  out
}
