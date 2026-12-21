/// - **Overlay**: raii-async — Pooled Redis client: send, eval, reserve, subscribe, and Layer providers (Effect `persistence/Redis`).

///|
/// Shared mutable state of a `Redis` client.
priv struct RedisState {
  command_pool : @State.AsyncPool[RedisConn, RedisError]
  reserve_pool : @State.AsyncPool[RedisConn, RedisError]
  scripts : Map[String, String]
  script_lock : @async.Mutex
  config : RedisConfig
  transport : RedisTransport
  acquire_timeout_ms : Int32?
  reserve_acquire_timeout_ms : Int32?
}

///|
/// A dedicated Redis connection obtained from `Redis::reserve` (Effect
/// `Connection`).
pub struct Connection {
  priv conn : RedisConn
  priv state : Ref[RedisState]
  priv mut healthy : Bool
  priv pool : @State.AsyncPool[RedisConn, RedisError]
}

///|
/// Mutable state of a `RedisSubscription`. The connection may be replaced after
/// a disconnect; `take` then reconnects and re-subscribes (Effect Node/Deno).
priv struct RedisSubscriptionState {
  mut conn : RedisConn
  mut closed : Bool
  mut retries : Int32
  channel : String
  config : RedisConfig
  transport : RedisTransport
  lock : @async.Mutex
}

///|
/// A pub/sub subscription for the lifetime of a scope (Effect `Redis.subscribe`).
/// After the initial `SUBSCRIBE` succeeds, a dropped connection is reconnected
/// and the channel is re-subscribed. Messages published during recovery are
/// dropped (delivery gaps). Closing the scope stops reconnect attempts.
pub struct RedisSubscription {
  priv state : Ref[RedisSubscriptionState]
  channel : String
}

///|
/// Service for sending Redis commands, evaluating cached Lua scripts, reserving
/// a connection, and subscribing to channels (Effect `Redis`).
pub struct Redis {
  priv state : Ref[RedisState]
}

///|
let redis_service_tag : @Layer.ServiceTag[Redis] = @Layer.ServiceTag::new(
  "opraying/concurrent/Redis/Redis",
)

///|
/// Canonical `@Layer.ServiceTag[Redis]`.
pub fn Redis::tag() -> @Layer.ServiceTag[Redis] {
  redis_service_tag
}

///|
fn clamp_pool_size(n : Int32) -> Int32 {
  if n < 1 {
    1
  } else {
    n
  }
}

///|
fn redis_pool(
  config : RedisConfig,
  transport : RedisTransport,
  max_size : Int32,
  min_size : Int32,
  idle_ttl_ms : Int64,
) -> @State.AsyncPool[RedisConn, RedisError] {
  let max_s = clamp_pool_size(max_size)
  let min_s = if min_size < 0 {
    0
  } else if min_size > max_s {
    max_s
  } else {
    min_size
  }
  @State.AsyncPool::make_with_strategy(
    max_size=max_s,
    min_size=min_s,
    idle_ttl_ms=if idle_ttl_ms < 0L { 0L } else { idle_ttl_ms },
    acquire=() => RedisConn::connect(config, transport~),
    destroy=conn => conn.close(),
    strategy=@State.PoolStrategy::make(on_release=conn => conn.is_open()),
  )
}

///|
/// Build a pooled Redis client (Effect-style constructor used by `layer` and
/// `scoped`). Does not open connections until the first command or `scoped`
/// preallocation.
pub fn Redis::make(
  config : RedisConfig,
  transport~ : RedisTransport = default_redis_transport,
) -> Redis {
  {
    state: {
      val: {
        command_pool: redis_pool(
          config,
          transport,
          config.max_connections,
          config.min_connections,
          config.idle_timeout_ms,
        ),
        reserve_pool: redis_pool(
          config,
          transport,
          config.pool.max_connections,
          config.pool.min_connections,
          config.pool.idle_timeout_ms,
        ),
        scripts: Map([]),
        script_lock: @async.Mutex(),
        config,
        transport,
        acquire_timeout_ms: config.acquire_timeout_ms,
        reserve_acquire_timeout_ms: config.pool.acquire_timeout_ms,
      },
    },
  }
}

///|
/// Parse `url` and build a client (`RedisConfig::from_url` then `Redis::make`).
pub fn Redis::from_url(
  url : String,
  transport~ : RedisTransport = default_redis_transport,
) -> Redis raise RedisError {
  Redis::make(RedisConfig::from_url(url), transport~)
}

///|
/// The configuration used to open sessions.
pub fn Redis::config(self : Redis) -> RedisConfig {
  self.state.val.config
}

///|
/// Close both pools and every idle or reserved session.
pub async fn Redis::close(self : Redis) -> Unit noraise {
  ignore(self.state.val.command_pool.shutdown())
  ignore(self.state.val.reserve_pool.shutdown())
}

///|
/// Stats of the shared command pool.
pub fn Redis::stats(self : Redis) -> @State.PoolStats {
  self.state.val.command_pool.stats()
}

///|
async fn acquire_with_timeout(
  pool : @State.AsyncPool[RedisConn, RedisError],
  timeout_ms : Int32?,
  body : async (RedisConn) -> @Concurrent.Outcome[RedisValue, RedisError],
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  match timeout_ms {
    None => pool.with_item(body, invalidate_on_error=true)
    Some(ms) => {
      let got = @async.with_timeout_opt(ms, () => {
        pool.with_item(body, invalidate_on_error=true)
      }) catch {
        _ => None
      }
      match got {
        Some(o) => o
        None if @async.is_being_cancelled() =>
          Interrupted(UserRequested("Redis acquire cancelled"))
        None =>
          Failure(
            redis_timeout_error(
              "timed out after \{ms} ms waiting for a pooled Redis connection",
            ),
          )
      }
    }
  }
}

///|
/// Send a Redis command and return the decoded reply (Effect `Redis.send`).
pub async fn Redis::send(
  self : Redis,
  command : String,
  args~ : ArrayView[String] = [],
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  let all : Array[String] = [command]
  for a in args {
    all.push(a)
  }
  acquire_with_timeout(
    self.state.val.command_pool,
    self.state.val.acquire_timeout_ms,
    conn => conn.send(all[:]),
  )
}

///|
/// Send a command whose arguments may contain arbitrary bytes.
pub async fn Redis::send_bytes(
  self : Redis,
  args : ArrayView[Bytes],
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  acquire_with_timeout(
    self.state.val.command_pool,
    self.state.val.acquire_timeout_ms,
    conn => conn.send_bytes(args),
  )
}

///|
/// Construct a Lua script with a fixed key count (Effect `Redis.script`).
pub fn Redis::script(lua : String, number_of_keys~ : Int32) -> RedisScript {
  redis_script(lua, number_of_keys~)
}

///|
/// Construct a Lua script whose key count depends on the arguments.
pub fn Redis::script_with(
  lua : String,
  number_of_keys : (Array[String], Array[String]) -> Int32,
) -> RedisScript {
  redis_script_with(lua, number_of_keys)
}

///|
async fn Redis::script_sha(
  self : Redis,
  script : RedisScript,
) -> @Concurrent.Outcome[String, RedisError] noraise {
  self.state.val.script_lock.acquire()
  let cached = self.state.val.scripts.get(script.lua)
  self.state.val.script_lock.release()
  match cached {
    Some(sha) => return Success(sha)
    None => ()
  }
  match self.send("SCRIPT", args=["LOAD", script.lua]) {
    Success(value) =>
      match value.as_string() {
        Some(sha) => {
          self.state.val.script_lock.acquire()
          self.state.val.scripts[script.lua] = sha
          self.state.val.script_lock.release()
          Success(sha)
        }
        None =>
          Failure(
            redis_protocol_error("SCRIPT LOAD did not return a bulk string"),
          )
      }
    other => relay_failure(other)
  }
}

///|
/// Run `script` with `EVALSHA`, loading it on first use and again after a
/// `NOSCRIPT` miss (Effect `Redis.eval`).
pub async fn Redis::eval(
  self : Redis,
  script : RedisScript,
  keys~ : ArrayView[String] = [],
  args~ : ArrayView[String] = [],
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  let nkeys = script.number_of_keys(keys, args).to_string()
  let sha = match self.script_sha(script) {
    Success(s) => s
    other => return relay_failure(other)
  }
  let ev_args : Array[String] = [sha, nkeys]
  for k in keys {
    ev_args.push(k)
  }
  for a in args {
    ev_args.push(a)
  }
  match self.send("EVALSHA", args=ev_args[:]) {
    Failure(e) =>
      if e.is_noscript() {
        self.state.val.script_lock.acquire()
        ignore(self.state.val.scripts.remove(script.lua))
        self.state.val.script_lock.release()
        let sha2 = match self.script_sha(script) {
          Success(s) => s
          other => return relay_failure(other)
        }
        let ev2 : Array[String] = [sha2, nkeys]
        for k in keys {
          ev2.push(k)
        }
        for a in args {
          ev2.push(a)
        }
        self.send("EVALSHA", args=ev2[:])
      } else {
        Failure(e)
      }
    other => other
  }
}

///|
/// Reserve a pooled connection that no other caller shares for the lifetime of
/// `scope` (Effect `Redis.reserve`). Failed commands invalidate the session so
/// it is not reused.
pub async fn Redis::reserve(
  self : Redis,
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[Connection, RedisError] noraise {
  if self.state.val.reserve_pool.is_shutdown() {
    return Failure(Connection("the Redis client has been closed"))
  }
  let leased = match self.state.val.reserve_acquire_timeout_ms {
    None => self.state.val.reserve_pool.get_scoped(scope)
    Some(ms) => {
      let got = @async.with_timeout_opt(ms, () => {
        self.state.val.reserve_pool.get_scoped(scope)
      }) catch {
        _ => None
      }
      match got {
        Some(o) => o
        None if @async.is_being_cancelled() =>
          Interrupted(UserRequested("Redis reserve cancelled"))
        None =>
          Failure(
            redis_timeout_error(
              "timed out after \{ms} ms waiting for a reserved Redis connection",
            ),
          )
      }
    }
  }
  match leased {
    Success(conn) =>
      Success({
        conn,
        state: self.state,
        healthy: true,
        pool: self.state.val.reserve_pool,
      })
    other => relay_failure(other)
  }
}

///|
/// Send a command on a reserved connection (Effect `Connection.send`).
pub async fn Connection::send(
  self : Connection,
  command : String,
  args~ : ArrayView[String] = [],
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  if !self.healthy {
    return Failure(closed_conn_error())
  }
  let all : Array[String] = [command]
  for a in args {
    all.push(a)
  }
  match self.conn.send(all[:]) {
    Success(v) => Success(v)
    // A Redis error reply (for example `NOSCRIPT`, `WRONGTYPE`) is a
    // protocol-level answer: the connection is still in sync and reusable.
    Failure(Command(_)) as reply => reply
    FailureWithCleanup(Command(_), _) as reply => reply
    other => {
      self.healthy = false
      ignore(self.pool.invalidate(self.conn))
      other
    }
  }
}

///|
/// Run a Lua script on a reserved connection (Effect `Connection.eval`).
/// Scripts are loaded through the shared client and executed with `EVALSHA` here.
pub async fn Connection::eval(
  self : Connection,
  script : RedisScript,
  keys~ : ArrayView[String] = [],
  args~ : ArrayView[String] = [],
) -> @Concurrent.Outcome[RedisValue, RedisError] noraise {
  if !self.healthy {
    return Failure(closed_conn_error())
  }
  let nkeys = script.number_of_keys(keys, args).to_string()
  let sha = match Redis::{ state: self.state, }.script_sha(script) {
    Success(s) => s
    other => return relay_failure(other)
  }
  let ev_args : Array[String] = [sha, nkeys]
  for k in keys {
    ev_args.push(k)
  }
  for a in args {
    ev_args.push(a)
  }
  match self.send("EVALSHA", args=ev_args[:]) {
    Failure(e) =>
      if e.is_noscript() {
        self.state.val.script_lock.acquire()
        ignore(self.state.val.scripts.remove(script.lua))
        self.state.val.script_lock.release()
        let sha2 = match Redis::{ state: self.state, }.script_sha(script) {
          Success(s) => s
          other => return relay_failure(other)
        }
        let ev2 : Array[String] = [sha2, nkeys]
        for k in keys {
          ev2.push(k)
        }
        for a in args {
          ev2.push(a)
        }
        self.send("EVALSHA", args=ev2[:])
      } else {
        Failure(e)
      }
    other => other
  }
}

///|
fn parse_pubsub_message(value : RedisValue) -> RedisMessage? {
  guard value.as_array() is Some(items) else { return None }
  if items.length() < 3 {
    return None
  }
  match items[0].as_string() {
    Some("message") | Some("pmessage") => {
      let (ch, msg) = if items.length() >= 4 &&
        items[0].as_string() is Some("pmessage") {
        (items[2].as_string(), items[3].as_string())
      } else {
        (items[1].as_string(), items[2].as_string())
      }
      match (ch, msg) {
        (Some(channel), Some(message)) => Some({ channel, message, })
        _ => None
      }
    }
    _ => None
  }
}

///|
/// Backoff for a subscribe reconnect attempt, matching node-redis' default
/// strategy: `min(2^retries * 50, 2000)` milliseconds plus 0–200 ms of jitter.
fn subscribe_reconnect_delay_ms(retries : Int32) -> Int32 {
  let mut delay = 50
  let mut i = 0
  while i < retries {
    if delay >= 1000 {
      delay = 2000
      break
    }
    delay = delay * 2
    i = i + 1
  }
  if delay > 2000 {
    delay = 2000
  }
  delay + @Concurrent.Random::make().next_int(201)
}

///|
fn subscription_closed_error() -> RedisError {
  Connection("Redis subscription closed")
}

///|
fn should_reconnect_subscribe(error : RedisError) -> Bool {
  match error {
    Connection(_) | Protocol(_) | Timeout(_) => true
    Command(_) | Config(_) => false
  }
}

///|
/// Subscribe to `channel` on a dedicated connection. Closing `scope` closes the
/// subscription and stops reconnects. After the first `SUBSCRIBE` succeeds,
/// `take` reconnects and re-subscribes if the session drops (Effect Node/Deno
/// `Redis.subscribe`). The initial connect or `SUBSCRIBE` is not retried.
pub async fn Redis::subscribe(
  self : Redis,
  channel : String,
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[RedisSubscription, RedisError] noraise {
  let conn = match
    RedisConn::connect(
      self.state.val.config,
      transport=self.state.val.transport,
    ) {
    Success(c) => c
    other => return relay_failure(other)
  }
  match conn.send(["SUBSCRIBE", channel]) {
    Success(_) => ()
    other => {
      conn.close()
      return relay_failure(other)
    }
  }
  let sub : RedisSubscription = {
    state: {
      val: {
        conn,
        closed: false,
        retries: 0,
        channel,
        config: self.state.val.config,
        transport: self.state.val.transport,
        lock: @async.Mutex(),
      },
    },
    channel,
  }
  match
    scope.add_finalizer("Redis.subscribe", _ => {
      sub.state.val.lock.acquire()
      sub.state.val.closed = true
      sub.state.val.conn.close()
      sub.state.val.lock.release()
      Ok(())
    }) {
    Ok(_) => Success(sub)
    Err(msg) => {
      sub.state.val.closed = true
      sub.state.val.conn.close()
      Defect({ message: msg, location: "Redis::subscribe", })
    }
  }
}

///|
/// Reconnect and re-`SUBSCRIBE` when the current session is dead. Concurrent
/// `take` calls share this lock so only one attempt runs. Closing the
/// subscription cancels the attempt.
async fn RedisSubscription::reconnect(
  self : RedisSubscription,
  failed : RedisConn,
) -> @Concurrent.Outcome[Unit, RedisError] noraise {
  self.state.val.lock.acquire()
  if self.state.val.closed {
    self.state.val.lock.release()
    return Failure(subscription_closed_error())
  }
  let current = self.state.val.conn
  if !(current == failed) && current.is_open() {
    self.state.val.lock.release()
    return Success(())
  }
  current.close()
  while true {
    if self.state.val.closed {
      self.state.val.lock.release()
      return Failure(subscription_closed_error())
    }
    let delay = subscribe_reconnect_delay_ms(self.state.val.retries)
    self.state.val.retries = self.state.val.retries + 1
    self.state.val.lock.release()
    let slept = @async.handle_cancellation(() => @async.sleep(delay)) catch {
      _ => None
    }
    self.state.val.lock.acquire()
    if self.state.val.closed || slept is None {
      self.state.val.lock.release()
      if slept is None && @async.is_being_cancelled() {
        return Interrupted(UserRequested("Redis subscribe reconnect cancelled"))
      }
      return Failure(subscription_closed_error())
    }
    let current = self.state.val.conn
    if !(current == failed) && current.is_open() {
      self.state.val.lock.release()
      return Success(())
    }
    let config = self.state.val.config
    let transport = self.state.val.transport
    let channel = self.state.val.channel
    self.state.val.lock.release()
    let opened = RedisConn::connect(config, transport~)
    self.state.val.lock.acquire()
    match opened {
      Success(conn) =>
        match conn.send(["SUBSCRIBE", channel]) {
          Success(_) => {
            if self.state.val.closed {
              conn.close()
              self.state.val.lock.release()
              return Failure(subscription_closed_error())
            }
            self.state.val.conn.close()
            self.state.val.conn = conn
            self.state.val.retries = 0
            self.state.val.lock.release()
            return Success(())
          }
          other => {
            conn.close()
            if self.state.val.closed {
              self.state.val.lock.release()
              return Failure(subscription_closed_error())
            }
            self.state.val.lock.release()
            match other {
              Interrupted(r) | InterruptedWithCleanup(r, _) =>
                return Interrupted(r)
              Defect(d) => return Defect(d)
              _ => ()
            }
            self.state.val.lock.acquire()
          }
        }
      Interrupted(r) | InterruptedWithCleanup(r, _) => {
        self.state.val.lock.release()
        return Interrupted(r)
      }
      Defect(d) => {
        self.state.val.lock.release()
        return Defect(d)
      }
      Failure(_) | FailureWithCleanup(_) =>
        if self.state.val.closed {
          self.state.val.lock.release()
          return Failure(subscription_closed_error())
        } else {
          ()
        }
    }
  }
  self.state.val.lock.release()
  Failure(subscription_closed_error())
}

///|
/// Wait for the next published message on this subscription. After a disconnect,
/// this reconnects and re-subscribes rather than failing the subscription.
pub async fn RedisSubscription::take(
  self : RedisSubscription,
) -> @Concurrent.Outcome[RedisMessage, RedisError] noraise {
  while true {
    if self.state.val.closed {
      return Failure(subscription_closed_error())
    }
    let conn = self.state.val.conn
    match conn.read_reply() {
      Success(value) =>
        match parse_pubsub_message(value) {
          Some(msg) => return Success(msg)
          None => ()
        }
      Interrupted(r) | InterruptedWithCleanup(r, _) =>
        if self.state.val.closed {
          return Failure(subscription_closed_error())
        } else {
          return Interrupted(r)
        }
      Defect(d) => return Defect(d)
      Failure(e) | FailureWithCleanup(e, _) => {
        if self.state.val.closed {
          return Failure(subscription_closed_error())
        }
        if !should_reconnect_subscribe(e) && conn.is_open() {
          return Failure(e)
        }
        match self.reconnect(conn) {
          Success(_) => ()
          other => return relay_failure(other)
        }
      }
    }
  }
  Failure(subscription_closed_error())
}

///|
/// A client whose pools close with `scope`. Opens `min_connections` command
/// sessions (failing fast when the server is unreachable) and pings one of them.
pub async fn Redis::scoped(
  scope : @Async.AsyncScope,
  config : RedisConfig,
  transport~ : RedisTransport = default_redis_transport,
) -> @Concurrent.Outcome[Redis, RedisError] noraise {
  let client = Redis::make(config, transport~)
  match
    scope.add_finalizer("Redis.client", _ => {
      client.close()
      Ok(())
    }) {
    Ok(_) => ()
    Err(msg) => {
      client.close()
      return Defect({ message: msg, location: "Redis::scoped", })
    }
  }
  ignore(client.state.val.command_pool.preallocate())
  match client.send("PING") {
    Success(_) => Success(client)
    other => {
      client.close()
      relay_failure(other)
    }
  }
}

///|
fn redis_context(client : Redis) -> @Layer.Context {
  @Layer.Context::make(redis_service_tag, client)
}

///|
/// A layer providing a pooled client under `Redis::tag()`. The pool is opened
/// when the layer is built and closed when the layer's scope closes.
pub fn Redis::layer(
  config : RedisConfig,
  transport~ : RedisTransport = default_redis_transport,
) -> @Layer.Layer[RedisError] {
  @Layer.Layer::from_context((_, scope) => {
    Redis::scoped(scope, config, transport~).map(client => redis_context(client))
  })
}

///|
/// `Redis::layer` with the configuration loaded from `config`.
pub fn Redis::layer_config(
  config : @Config.Config[RedisConfig],
  config_provider? : @Config.ConfigProvider,
  transport~ : RedisTransport = default_redis_transport,
) -> @Layer.Layer[RedisError] {
  @Layer.Layer::from_context((input, scope) => {
    let provider = match config_provider {
      Some(p) => p
      None =>
        match input.get(@Layer.config_provider_tag) {
          Some(p) => p
          None => @Config.ConfigProvider::from_env()
        }
    }
    let resolved = match config.load(provider) {
      Ok(c) => c
      Err(e) => return Failure(redis_config_error(@debug.to_string(e)))
    }
    Redis::scoped(scope, resolved, transport~).map(client => {
      redis_context(client)
    })
  })
}

///|
/// Bind `self` into a `@Layer.Layer` (already-constructed client).
pub fn[E] Redis::layer_value(self : Redis) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(redis_service_tag, self)
}
