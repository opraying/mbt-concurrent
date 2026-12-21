/// - **Overlay**: raii-async — Keep-alive connection pool of HttpClient::live: per-origin idle stacks, per-origin connection limits with FIFO queueing, idle/lifetime eviction (lazy and in a background evictor fiber) and scoped shutdown.

///|
/// Limits of the keep-alive connection pool used by `HttpClient::live`
/// (see `HttpClientPool`). Build with `HttpClientPoolOptions::new`.
pub struct HttpClientPoolOptions {
  /// Connections to one origin that may be in use at once (requests in
  /// flight plus connections being opened). Further requests queue in FIFO
  /// order until a connection is released. `None`: unlimited (undici
  /// `connections: null`, Node `maxSockets: Infinity`).
  max_connections_per_host : Int32?
  /// Idle keep-alive connections kept per origin; the least recently used
  /// one is closed when a release would exceed it.
  max_idle_per_host : Int32
  /// Idle keep-alive connections kept across all origins.
  max_idle_total : Int32
  /// How long an idle connection may wait for reuse (undici
  /// `keepAliveTimeout`, 4 s).
  idle_timeout : @Concurrent.Duration
  /// Upper bound for an idle timeout taken from a server `Keep-Alive:
  /// timeout=N` hint (undici `keepAliveMaxTimeout`, 600 s).
  max_idle_timeout : @Concurrent.Duration
  /// Subtracted from a server `Keep-Alive: timeout=N` hint so a connection
  /// is dropped before the server closes it (undici
  /// `keepAliveTimeoutThreshold`, 2 s).
  keep_alive_timeout_threshold : @Concurrent.Duration
  /// Total lifetime of a connection after which it is not reused (`None`:
  /// unlimited, as in undici and Go's `http.Transport`).
  max_lifetime : @Concurrent.Duration?
}

///|
/// Pool limits; every argument defaults to the undici / Node defaults where
/// one exists: unlimited connections per origin, 256 idle connections per
/// origin (Node `maxFreeSockets`), 1024 idle connections in total, a 4 s
/// idle timeout, server `Keep-Alive` hints capped at 600 s minus a 2 s
/// threshold, and no lifetime limit.
pub fn HttpClientPoolOptions::new(
  max_connections_per_host~ : Int32? = None,
  max_idle_per_host~ : Int32 = 256,
  max_idle_total~ : Int32 = 1024,
  idle_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(4L),
  max_idle_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(600L),
  keep_alive_timeout_threshold~ : @Concurrent.Duration = @Concurrent.Duration::seconds(
    2L,
  ),
  max_lifetime~ : @Concurrent.Duration? = None,
) -> HttpClientPoolOptions {
  {
    max_connections_per_host,
    max_idle_per_host,
    max_idle_total,
    idle_timeout,
    max_idle_timeout,
    keep_alive_timeout_threshold,
    max_lifetime,
  }
}

///|
/// A snapshot of a pool's connections.
#derive(Eq, Debug)
pub(all) struct HttpClientPoolStats {
  /// Open connections (idle plus in use).
  open : Int32
  /// Idle keep-alive connections.
  idle : Int32
  /// Connections carrying a request or an unread response body.
  in_use : Int32
  /// Requests queued behind `max_connections_per_host`.
  waiting : Int32
  /// Connections opened since the pool was created.
  connections_opened : Int32
  /// Requests that were sent on a reused connection.
  reused : Int32
}

///|
fn duration_ms_or(d : @Concurrent.Duration?, default : Int64) -> Int64 {
  match d {
    None => default
    Some(d) =>
      match d.to_millis() {
        Some(ms) => if ms < 0L { 0L } else { ms }
        None => default
      }
  }
}

///|
let pool_never : Int64 = 9223372036854775807L

///|
priv struct PoolEntry[C] {
  id : Int32
  key : String
  conn : C
  created_ms : Int64
  mut idle_since_ms : Int64
  mut idle_deadline_ms : Int64
}

///|
priv enum PoolGrant[C] {
  Reused(PoolEntry[C])
  Slot
  Closed
}

///|
priv struct PoolWaiter[C] {
  cond : @async.Cond
  mut grant : PoolGrant[C]?
  mut cancelled : Bool
}

///|
priv struct PoolHost[C] {
  idle : Array[PoolEntry[C]]
  mut active : Int32
  waiters : @deque.Deque[PoolWaiter[C]]
  mut waiting : Int32
}

///|
/// Generic keyed connection pool; `C` is the connection type so the
/// bookkeeping is tested with fake connections on every target.
priv struct ConnPool[C] {
  max_active : Int32?
  max_idle_per_host : Int32
  max_idle_total : Int32
  idle_timeout_ms : Int64
  max_lifetime_ms : Int64
  now : () -> Int64
  close_conn : (C) -> Unit
  hosts : Map[String, PoolHost[C]]
  in_use : Map[Int32, PoolEntry[C]]
  mut idle_total : Int32
  mut next_id : Int32
  mut closed : Bool
  mut next_expiry_ms : Int64
  mut opened : Int32
  mut reused : Int32
  /// Wakes the background evictor (see `run_evictor`) when a release sets an
  /// earlier deadline than the one it sleeps towards, or on close.
  wake : @async.Cond
  /// The deadline the background evictor sleeps towards (`pool_never`: none).
  mut evictor_target : Int64
}

///|
fn[C] ConnPool::new(
  options : HttpClientPoolOptions,
  now : () -> Int64,
  close_conn : (C) -> Unit,
) -> ConnPool[C] {
  {
    max_active: options.max_connections_per_host.map(n => {
      if n < 1 {
        1
      } else {
        n
      }
    }),
    max_idle_per_host: if options.max_idle_per_host < 0 {
      0
    } else {
      options.max_idle_per_host
    },
    max_idle_total: if options.max_idle_total < 0 {
      0
    } else {
      options.max_idle_total
    },
    idle_timeout_ms: duration_ms_or(Some(options.idle_timeout), pool_never),
    max_lifetime_ms: duration_ms_or(options.max_lifetime, pool_never),
    now,
    close_conn,
    hosts: {},
    in_use: {},
    idle_total: 0,
    next_id: 0,
    closed: false,
    next_expiry_ms: pool_never,
    opened: 0,
    reused: 0,
    wake: @async.Cond(),
    evictor_target: pool_never,
  }
}

///|
fn sat_add(a : Int64, b : Int64) -> Int64 {
  if b >= pool_never - a {
    pool_never
  } else {
    a + b
  }
}

///|
fn[C] ConnPool::host(self : ConnPool[C], key : String) -> PoolHost[C] {
  match self.hosts.get(key) {
    Some(h) => h
    None => {
      let h : PoolHost[C] = {
        idle: [],
        active: 0,
        waiters: @deque.Deque([]),
        waiting: 0,
      }
      self.hosts[key] = h
      h
    }
  }
}

///|
fn[C] ConnPool::forget_if_unused(self : ConnPool[C], key : String) -> Unit {
  if self.hosts.get(key) is Some(h) &&
    h.idle.is_empty() &&
    h.active == 0 &&
    h.waiting == 0 {
    self.hosts.remove(key)
  }
}

///|
fn[C] ConnPool::expired(
  self : ConnPool[C],
  e : PoolEntry[C],
  now : Int64,
) -> Bool {
  now >= e.idle_deadline_ms || now - e.created_ms >= self.max_lifetime_ms
}

///|
/// Close idle connections whose idle timeout or lifetime has passed. Runs a
/// full scan only once the earliest known deadline is reached.
fn[C] ConnPool::sweep(self : ConnPool[C], now : Int64) -> Unit {
  if now < self.next_expiry_ms {
    return
  }
  let mut next = pool_never
  let empty : Array[String] = []
  for key, h in self.hosts {
    let keep : Array[PoolEntry[C]] = []
    for e in h.idle {
      if self.expired(e, now) {
        self.idle_total -= 1
        (self.close_conn)(e.conn)
      } else {
        keep.push(e)
        next = @cmp.minimum(next, self.entry_deadline(e))
      }
    }
    h.idle.clear()
    h.idle.append(keep)
    if h.idle.is_empty() && h.active == 0 && h.waiting == 0 {
      empty.push(key)
    }
  }
  for key in empty {
    self.hosts.remove(key)
  }
  self.next_expiry_ms = next
}

///|
fn[C] ConnPool::entry_deadline(self : ConnPool[C], e : PoolEntry[C]) -> Int64 {
  @cmp.minimum(e.idle_deadline_ms, sat_add(e.created_ms, self.max_lifetime_ms))
}

///|
fn[C] ConnPool::has_capacity(self : ConnPool[C], h : PoolHost[C]) -> Bool {
  match self.max_active {
    None => true
    Some(max) => h.active < max
  }
}

///|
/// Most recently used live idle connection of `h` (expired ones are closed).
fn[C] ConnPool::take_idle(
  self : ConnPool[C],
  h : PoolHost[C],
  now : Int64,
) -> PoolEntry[C]? {
  while h.idle.pop() is Some(e) {
    self.idle_total -= 1
    if self.expired(e, now) {
      (self.close_conn)(e.conn)
      continue
    }
    h.active += 1
    self.in_use[e.id] = e
    self.reused += 1
    return Some(e)
  }
  None
}

///|
/// Hand `grant` to the first live waiter of `h`; false when none waits.
fn[C] ConnPool::grant_next(
  self : ConnPool[C],
  h : PoolHost[C],
  grant : PoolGrant[C],
) -> Bool {
  while h.waiters.pop_front() is Some(w) {
    if w.cancelled {
      continue
    }
    h.waiting -= 1
    w.grant = Some(grant)
    if grant is Reused(e) {
      self.in_use[e.id] = e
      self.reused += 1
    }
    w.cond.signal()
    return true
  }
  false
}

///|
/// Get a connection for `key`: a reused idle one, or a slot to open a new
/// one (`fresh` skips idle connections). Waits in FIFO order while the
/// origin is at `max_connections_per_host`. `None` when cancelled while
/// waiting.
async fn[C] ConnPool::acquire(
  self : ConnPool[C],
  key : String,
  fresh~ : Bool = false,
) -> PoolGrant[C]? {
  if self.closed {
    return Some(Closed)
  }
  let now = (self.now)()
  self.sweep(now)
  let h = self.host(key)
  if h.waiting == 0 {
    if !fresh && self.take_idle(h, now) is Some(e) {
      return Some(Reused(e))
    }
    if self.has_capacity(h) {
      h.active += 1
      return Some(Slot)
    }
  }
  let w : PoolWaiter[C] = {
    cond: @async.Cond(),
    grant: None,
    cancelled: false,
  }
  h.waiters.push_back(w)
  h.waiting += 1
  while w.grant is None {
    let r = @async.handle_cancellation(() => w.cond.wait()) catch { _ => None }
    if r is None {
      match w.grant {
        None => {
          w.cancelled = true
          h.waiting -= 1
          remove_pool_waiter(h.waiters, w)
          self.forget_if_unused(key)
        }
        Some(Reused(e)) => self.release(e, false)
        Some(Slot) => self.free_slot(key)
        Some(Closed) => ()
      }
      return None
    }
  }
  if @async.is_being_cancelled() {
    match w.grant {
      Some(Reused(e)) => self.release(e, false)
      Some(Slot) => self.free_slot(key)
      Some(Closed) | None => ()
    }
    return None
  }
  w.grant
}

///|
/// Record a connection opened on a slot granted by `acquire`.
fn[C] remove_pool_waiter(
  waiters : @deque.Deque[PoolWaiter[C]],
  target : PoolWaiter[C],
) -> Unit {
  let len = waiters.length()
  if len == 0 {
    return
  }
  if physical_equal(waiters[0], target) {
    ignore(waiters.pop_front())
    return
  }
  if physical_equal(waiters[len - 1], target) {
    ignore(waiters.pop_back())
    return
  }
  for i in 1..<(len - 1) {
    if physical_equal(waiters[i], target) {
      ignore(waiters.remove(i))
      return
    }
  }
}

///|
fn[C] ConnPool::register(
  self : ConnPool[C],
  key : String,
  conn : C,
) -> PoolEntry[C] {
  let now = (self.now)()
  self.next_id += 1
  self.opened += 1
  let e : PoolEntry[C] = {
    id: self.next_id,
    key,
    conn,
    created_ms: now,
    idle_since_ms: now,
    idle_deadline_ms: pool_never,
  }
  if self.closed {
    // the pool closed while this connection was being opened
    (self.close_conn)(conn)
  } else {
    self.in_use[e.id] = e
  }
  e
}

///|
/// Give back a slot whose connection was never opened (or was discarded).
fn[C] ConnPool::free_slot(self : ConnPool[C], key : String) -> Unit {
  guard self.hosts.get(key) is Some(h) else { return }
  if !self.grant_next(h, Slot) {
    h.active -= 1
    self.forget_if_unused(key)
  }
}

///|
/// Close `e` but keep its slot (to open a replacement connection).
fn[C] ConnPool::drop_keep_slot(self : ConnPool[C], e : PoolEntry[C]) -> Unit {
  self.in_use.remove(e.id)
  (self.close_conn)(e.conn)
}

///|
/// Hand `e` over to its user (a connection that switched protocols): the
/// pool forgets it without closing it and frees its slot, so it is never
/// reused, evicted or closed by the pool.
fn[C] ConnPool::detach(self : ConnPool[C], e : PoolEntry[C]) -> Unit {
  guard self.in_use.contains(e.id) else { return }
  self.in_use.remove(e.id)
  self.free_slot(e.key)
}

///|
/// Return `e` after its exchange. A `reusable` connection goes to the
/// first waiter or the idle stack (`idle_timeout_ms` overrides the
/// configured idle timeout); anything else is closed and its slot freed.
fn[C] ConnPool::release(
  self : ConnPool[C],
  e : PoolEntry[C],
  reusable : Bool,
  idle_timeout_ms? : Int64,
) -> Unit {
  guard self.in_use.contains(e.id) else { return }
  self.in_use.remove(e.id)
  let now = (self.now)()
  let timeout = match idle_timeout_ms {
    Some(ms) => @cmp.minimum(ms, self.idle_timeout_ms)
    None => self.idle_timeout_ms
  }
  let keep = reusable &&
    !self.closed &&
    timeout > 0L &&
    now - e.created_ms < self.max_lifetime_ms &&
    self.max_idle_per_host > 0 &&
    self.max_idle_total > 0
  guard keep && self.hosts.get(e.key) is Some(h) else {
    (self.close_conn)(e.conn)
    self.free_slot(e.key)
    return
  }
  e.idle_since_ms = now
  e.idle_deadline_ms = sat_add(now, timeout)
  if self.grant_next(h, Reused(e)) {
    return
  }
  h.active -= 1
  h.idle.push(e)
  self.idle_total += 1
  self.next_expiry_ms = @cmp.minimum(
    self.next_expiry_ms,
    self.entry_deadline(e),
  )
  if self.next_expiry_ms < self.evictor_target {
    self.wake.signal()
  }
  while h.idle.length() > self.max_idle_per_host {
    let old = h.idle.remove(0)
    self.idle_total -= 1
    (self.close_conn)(old.conn)
  }
  while self.idle_total > self.max_idle_total {
    self.evict_oldest_idle()
  }
}

///|
fn[C] ConnPool::evict_oldest_idle(self : ConnPool[C]) -> Unit {
  let mut best : (String, Int64)? = None
  for key, h in self.hosts {
    if h.idle.length() > 0 {
      let since = h.idle[0].idle_since_ms
      match best {
        Some((_, b)) if b <= since => ()
        _ => best = Some((key, since))
      }
    }
  }
  guard best is Some((key, _)) && self.hosts.get(key) is Some(h) else {
    // inconsistent count: resynchronise
    self.idle_total = 0
    for _, h in self.hosts {
      self.idle_total += h.idle.length()
    }
    return
  }
  let old = h.idle.remove(0)
  self.idle_total -= 1
  (self.close_conn)(old.conn)
  self.forget_if_unused(key)
}

///|
/// Close every idle and in-use connection and fail queued requests; later
/// acquisitions get `Closed`.
fn[C] ConnPool::close(self : ConnPool[C]) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  for _, h in self.hosts {
    for e in h.idle {
      (self.close_conn)(e.conn)
    }
    h.idle.clear()
    while h.waiters.pop_front() is Some(w) {
      if !w.cancelled {
        w.grant = Some(Closed)
        w.cond.signal()
      }
    }
    h.waiting = 0
  }
  for _, e in self.in_use {
    (self.close_conn)(e.conn)
  }
  self.in_use.clear()
  self.hosts.clear()
  self.idle_total = 0
  self.wake.broadcast()
}

///|
/// Background eviction: close idle connections as soon as their idle timeout
/// or lifetime passes, sleeping on `clock` until the earliest deadline (woken
/// early when a release sets an earlier one). Returns when the pool closes or
/// the calling fiber is cancelled.
async fn[C] ConnPool::run_evictor(
  self : ConnPool[C],
  clock : @Async.AsyncClock,
) -> Unit noraise {
  defer {
    self.evictor_target = pool_never
  }
  let wait_wake = async fn() -> @Concurrent.Outcome[Unit, Unit] noraise {
    match
      (@async.handle_cancellation(() => self.wake.wait()) catch { _ => None }) {
      Some(_) => Success(())
      None => Interrupted(UserRequested("HttpClientPool evictor cancelled"))
    }
  }
  while !self.closed && !@async.is_being_cancelled() {
    let now = (self.now)()
    self.sweep(now)
    let next = self.next_expiry_ms
    self.evictor_target = next
    let woke = if next == pool_never {
      wait_wake().is_success()
    } else {
      let delay = if next - now < 1L { 1L } else { next - now }
      @Async.timeout_option(
        @Concurrent.Duration::millis(delay),
        () => wait_wake(),
        clock~,
      ).is_success()
    }
    if !woke {
      return
    }
  }
}

///|
fn[C] ConnPool::stats(self : ConnPool[C]) -> HttpClientPoolStats {
  let mut waiting = 0
  for _, h in self.hosts {
    waiting += h.waiting
  }
  {
    open: self.idle_total + self.in_use.length(),
    idle: self.idle_total,
    in_use: self.in_use.length(),
    waiting,
    connections_opened: self.opened,
    reused: self.reused,
  }
}

///|
/// Keep-alive connection pool shared by `HttpClient::live` clients
/// (Effect's platform clients keep one in their undici dispatcher or Node
/// agent). Connections are pooled per origin and per transport setting
/// (scheme, host, port, proxy and TLS options), reused LIFO, and closed by
/// `close` or, for `HttpClientPool::scoped`, when the scope closes.
///
/// Idle connections past their idle timeout or lifetime are closed on the
/// next pool operation; given a `group`, a background evictor fiber also
/// closes them as soon as their deadline passes, so an unused pool does not
/// hold sockets open. https connections are pooled like http ones (TLS runs
/// over the pooled tunnel).
///
/// Native and wasm only: on js the platform `fetch` pools connections
/// itself (no socket access without FFI) and `HttpClient::live` ignores the
/// pool.
pub struct HttpClientPool {
  priv pool : ConnPool[LiveConn]
  priv options : HttpClientPoolOptions
  priv mut evictor : @Async.Fiber[Unit, Unit]?
}

///|
/// A new pool with `options` (default `HttpClientPoolOptions::new()`).
/// `clock` drives idle and lifetime expiry (default the live clock). With
/// `group`, a background evictor daemon fiber in `group` closes expired
/// idle connections (it ends with `close` or when `group` exits). The
/// caller owns the pool and must `close` it; prefer
/// `HttpClientPool::scoped` or `HttpClient::layer_live`.
pub fn HttpClientPool::new(
  options? : HttpClientPoolOptions,
  clock? : @Async.AsyncClock,
  group? : @async.TaskGroup,
) -> HttpClientPool {
  let options = options.unwrap_or(HttpClientPoolOptions::new())
  let clock = clock.unwrap_or(@Async.AsyncClock::live())
  let pool : HttpClientPool = {
    pool: ConnPool::new(options, () => clock.now_ms(), c => c.close()),
    options,
    evictor: None,
  }
  if group is Some(g) {
    pool.start_evictor(g, clock)
  }
  pool
}

///|
fn HttpClientPool::start_evictor(
  self : HttpClientPool,
  group : @async.TaskGroup,
  clock : @Async.AsyncClock,
) -> Unit {
  let pool = self.pool
  self.evictor = Some(
    @Async.Fiber::fork_daemon(group, () => {
      pool.run_evictor(clock)
      ExitSuccess(())
    }),
  )
}

///|
/// A pool closed when `scope` closes (Effect: the scoped undici dispatcher
/// of `NodeHttpClient.layerUndici`). If `scope` is already closed the pool
/// is returned closed. With `group`, the background evictor (see
/// `HttpClientPool::new`) is bound to `scope` too: closing the scope stops
/// it and waits for it before closing every connection.
pub fn HttpClientPool::scoped(
  scope : @Async.AsyncScope,
  options? : HttpClientPoolOptions,
  clock? : @Async.AsyncClock,
  group? : @async.TaskGroup,
) -> HttpClientPool {
  let clock = clock.unwrap_or(@Async.AsyncClock::live())
  let pool = HttpClientPool::new(options?, clock~)
  let registered = scope.add_finalizer("HttpClientPool", _status => {
    pool.close()
    Ok(())
  })
  if registered is Err(_) {
    pool.close()
    return pool
  }
  if group is Some(g) {
    pool.start_evictor(g, clock)
    // finalizers run LIFO: the evictor stops before the pool closes
    ignore(
      scope.add_finalizer("HttpClientPool.evictor", _status => {
        if pool.evictor is Some(fiber) {
          ignore(fiber.interrupt())
        }
        Ok(())
      }),
    )
  }
  pool
}

///|
/// Close every pooled connection, idle or in use, and fail requests that
/// wait for a connection. Requests made afterwards fail with
/// `TransportError`. Idempotent.
pub fn HttpClientPool::close(self : HttpClientPool) -> Unit {
  self.pool.close()
  if self.evictor is Some(fiber) {
    // the evictor wakes and returns on its own; this only hurries it
    fiber.interrupt_fork()
  }
}

///|
/// Whether `close` has run.
pub fn HttpClientPool::is_closed(self : HttpClientPool) -> Bool {
  self.pool.closed
}

///|
/// Current connection counts. Expired idle connections are closed first.
pub fn HttpClientPool::stats(self : HttpClientPool) -> HttpClientPoolStats {
  if !self.pool.closed {
    self.pool.sweep((self.pool.now)())
  }
  self.pool.stats()
}
