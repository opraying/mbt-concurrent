/// - **Overlay**: raii-async — Redis-backed `PersistedQueueStore` using Effect 4.2.0 Lua scripts.

///|
/// Marker type for Redis persisted-queue constructors (Effect
/// `PersistedQueue.makeStoreRedis` / `layerStoreRedis`).
pub(all) struct PersistedQueueRedis {}

///|
priv struct QueueKeys {
  queue : String
  pending : String
  failed : String
  delayed : String
  attempts : String
  ids : String
  owners : String
}

///|
priv struct ActiveLock {
  owners : String
  id : String
}

///|
priv struct QueueStoreState {
  redis : Redis
  prefix : String
  clock : @Concurrent.Clock
  lock_refresh_ms : Int64
  lock_expiration_ms : Int64
  poll_interval : @Concurrent.Duration
  mut locks : Map[String, ActiveLock]
  lock_mu : @async.Mutex
}

///|
let pq_offer_script : RedisScript = redis_script(
  lua_pq_offer(),
  number_of_keys=2,
)

///|
let pq_offer_delayed_script : RedisScript = redis_script(
  lua_pq_offer_delayed(),
  number_of_keys=2,
)

///|
let pq_reset_script : RedisScript = redis_script(
  lua_pq_reset(),
  number_of_keys=6,
)

///|
let pq_requeue_script : RedisScript = redis_script(
  lua_pq_requeue(),
  number_of_keys=5,
)

///|
let pq_complete_script : RedisScript = redis_script(
  lua_pq_complete(),
  number_of_keys=5,
)

///|
let pq_retry_script : RedisScript = redis_script(
  lua_pq_retry(),
  number_of_keys=4,
)

///|
let pq_failed_script : RedisScript = redis_script(
  lua_pq_failed(),
  number_of_keys=6,
)

///|
let pq_take_script : RedisScript = redis_script(lua_pq_take(), number_of_keys=5)

///|
let pq_expire_all_script : RedisScript = redis_script_with(
  lua_pq_expire_all(),
  (_keys, _args) => _keys.length(),
)

///|
let pq_trim_failed_script : RedisScript = redis_script(
  lua_pq_trim_failed(),
  number_of_keys=2,
)

///|
const TRIM_FAILED_BATCH : Int64 = 1000L

///|
fn queue_keys(prefix : String, name : String) -> QueueKeys {
  {
    queue: prefix + name,
    pending: prefix + name + ":pending",
    failed: prefix + name + ":failed",
    delayed: prefix + name + ":delayed",
    attempts: prefix + name + ":attempts",
    ids: prefix + name + ":ids",
    owners: prefix + name + ":owners",
  }
}

///|
fn json_hex_digit(n : Int32) -> Char {
  let digits = "0123456789abcdef"
  digits[n].unsafe_to_char()
}

///|
fn json_escape(s : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  for c in s {
    match c {
      '"' => sb.write_string("\\\"")
      '\\' => sb.write_string("\\\\")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ =>
        if c.to_int() < 0x20 {
          // Other C0 control characters must be escaped in JSON strings.
          let n = c.to_int()
          sb.write_string("\\u00")
          sb.write_char(json_hex_digit(n / 16))
          sb.write_char(json_hex_digit(n % 16))
        } else {
          sb.write_char(c)
        }
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn queue_record_payload(id : String, element : String) -> String {
  "{\"id\":" + json_escape(id) + ",\"element\":" + json_escape(element) + "}"
}

///|
fn failed_record_payload(
  id : String,
  element : String,
  attempts : Int32,
  last_failure : String,
  failed_at : Int64,
) -> String {
  "{\"id\":" +
  json_escape(id) +
  ",\"element\":" +
  json_escape(element) +
  ",\"attempts\":" +
  attempts.to_string() +
  ",\"lastFailure\":" +
  json_escape(last_failure) +
  ",\"failedAt\":" +
  failed_at.to_string() +
  "}"
}

///|
fn store_err(message : String, cause : RedisError) -> @Persistence.StoreError {
  @Persistence.StoreError::BackendError("\{message}: \{cause.message()}")
}

///|
fn[A] map_pq(
  o : @Concurrent.Outcome[A, RedisError],
  message : String,
) -> @Concurrent.Outcome[A, @Persistence.StoreError] {
  match o {
    Success(v) => Success(v)
    Failure(e) => Failure(store_err(message, e))
    FailureWithCleanup(e, c) => FailureWithCleanup(store_err(message, e), c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|

///|
fn pq_duration_ms_nonneg(d : @Concurrent.Duration) -> Int64 {
  match d.to_millis() {
    None => 1L << 50
    Some(ms) => if ms < 0L { 0L } else { ms }
  }
}

///|
fn new_lock_token(prefix : String) -> String {
  let id = match @Crypto.SecureRandom::system() {
    Success(r) => r.uuid_v4()
    _ => @Concurrent.Random::make().uuid_v4()
  }
  prefix + "lock:" + id + ":"
}

///|
async fn expire_active_locks(
  state : Ref[QueueStoreState],
) -> @Concurrent.Outcome[Unit, RedisError] noraise {
  state.val.lock_mu.acquire()
  let locks = state.val.locks
  let ttl = state.val.lock_expiration_ms
  state.val.lock_mu.release()
  if locks.is_empty() {
    return Success(())
  }
  let keys : Array[String] = []
  let ids : Array[String] = []
  for lock, info in locks {
    keys.push(lock)
    keys.push(info.owners)
    ids.push(info.id)
  }
  let args : Array[String] = [ttl.to_string()]
  for id in ids {
    args.push(id)
  }
  other_unit(
    state.val.redis.eval(pq_expire_all_script, keys=keys[:], args=args[:]),
  )
}

///|
fn sleep_ms_i32(ms : Int64) -> Int32 {
  if ms <= 1L {
    1
  } else if ms > 2147483647L {
    2147483647
  } else {
    ms.to_int()
  }
}

///|
/// Periodic lock refresh (Effect's scoped `expireAll` fiber). Sleeps
/// `lock_refresh_ms`, then refreshes active claim locks. Errors are ignored.
/// The fiber is interrupted when `scope` closes.
async fn lock_refresh_loop(
  state : Ref[QueueStoreState],
  scope : @Async.AsyncScope,
) -> Unit noraise {
  let ms = sleep_ms_i32(state.val.lock_refresh_ms)
  while !scope.is_closed() {
    let slept = @async.handle_cancellation(() => @async.sleep(ms)) catch {
      _ => None
    }
    if slept is None || scope.is_closed() {
      break
    }
    match expire_active_locks(state) {
      Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) => break
      Success(_) | Failure(_) | FailureWithCleanup(_, _) => ()
    }
  }
}

///|
/// Start a lock-refresh fiber bound to `scope` in `group`. No-ops if `scope` is
/// already closed. There is no unscope / detached daemon.
fn start_lock_refresh_daemon(
  state : Ref[QueueStoreState],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
) -> Unit {
  ignore(
    @Async.Fiber::fork_in(group, scope, async fn() -> @Concurrent.Exit[
      Unit,
      RedisError,
    ] {
      lock_refresh_loop(state, scope)
      @Concurrent.Exit::succeed(())
    }),
  )
}

///|
/// Create a Redis-backed `PersistedQueueStore` (Effect `makeStoreRedis`).
/// `poll` is non-blocking: it runs `takeRedis` once and returns `None` when the
/// queue is empty. Expired claims are recovered and active locks refreshed on
/// each `poll`. When `scope` is given, a finalizer drops the store's lock set.
/// When both `scope` and `group` are given, a scoped fiber also refreshes
/// active locks every `lock_refresh_interval` (Effect's lock-refresh daemon).
pub fn PersistedQueueRedis::make_store_redis(
  redis : Redis,
  prefix~ : String = "effectq:",
  poll_interval? : @Concurrent.Duration,
  lock_refresh_interval? : @Concurrent.Duration,
  lock_expiration? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  scope? : @Async.AsyncScope,
  group? : @async.TaskGroup,
) -> @Persistence.PersistedQueueStore {
  let interval = poll_interval.unwrap_or(@Concurrent.Duration::seconds(1L))
  let refresh = duration_ms_positive(
    lock_refresh_interval.unwrap_or(@Concurrent.Duration::seconds(30L)),
  )
  let expiration = duration_ms_positive(
    lock_expiration.unwrap_or(@Concurrent.Duration::seconds(90L)),
  )
  let state : Ref[QueueStoreState] = {
    val: {
      redis,
      prefix,
      clock: clock.unwrap_or(default_store_clock()),
      lock_refresh_ms: refresh,
      lock_expiration_ms: expiration,
      poll_interval: interval,
      locks: Map([]),
      lock_mu: @async.Mutex(),
    },
  }
  if scope is Some(s) {
    ignore(
      s.add_finalizer("Redis.PersistedQueueStore", _ => {
        state.val.lock_mu.acquire()
        state.val.locks = Map([])
        state.val.lock_mu.release()
        Ok(())
      }),
    )
    if group is Some(g) {
      start_lock_refresh_daemon(state, s, g)
    }
  }
  @Persistence.PersistedQueueStore::new(
    offer=offer => queue_offer(state, offer),
    poll=(name, max_attempts, retry_delay) => {
      queue_poll(state, name, max_attempts, retry_delay)
    },
    cleanup=(ttl, failed_ttl) => queue_cleanup(state, ttl, failed_ttl),
    poll_interval=interval,
  )
}

///|
async fn queue_offer(
  state : Ref[QueueStoreState],
  offer : @Persistence.PersistedQueueOffer,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let keys = queue_keys(state.val.prefix, offer.name)
  let payload = queue_record_payload(offer.id, offer.element)
  let until = match offer.deduplicate {
    UntilExecuted => "1"
    UntilRemoved => "0"
  }
  let sent = match (offer.delay, offer.is_custom_id) {
    (None, false) => state.val.redis.send("RPUSH", args=[keys.queue, payload])
    (None, true) =>
      state.val.redis.eval(pq_offer_script, keys=[keys.queue, keys.ids], args=[
        offer.id,
        payload,
        until,
      ])
    (Some(d), false) => {
      let visible = state.val.clock.now_ms() + pq_duration_ms_nonneg(d)
      state.val.redis.send("ZADD", args=[
        keys.delayed,
        visible.to_string(),
        payload,
      ])
    }
    (Some(d), true) => {
      let visible = state.val.clock.now_ms() + pq_duration_ms_nonneg(d)
      state.val.redis.eval(
        pq_offer_delayed_script,
        keys=[keys.delayed, keys.ids],
        args=[offer.id, payload, visible.to_string(), until],
      )
    }
  }
  other_unit(map_pq(sent, "Failed to offer element to persisted queue"))
}

///|
async fn queue_poll(
  state : Ref[QueueStoreState],
  name : String,
  max_attempts : Int32,
  retry_delay : (Int32) -> @Concurrent.Duration,
) -> @Concurrent.Outcome[
  @Persistence.PersistedQueueClaim?,
  @Persistence.StoreError,
] noraise {
  let keys = queue_keys(state.val.prefix, name)
  ignore(state.val.poll_interval)
  match expire_active_locks(state) {
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
    Defect(d) => return Defect(d)
    Success(_) | Failure(_) | FailureWithCleanup(_, _) => ()
  }
  let now = state.val.clock.now_ms()
  match
    map_pq(
      state.val.redis.eval(
        pq_reset_script,
        keys=[
          keys.queue,
          keys.pending,
          keys.attempts,
          keys.failed,
          keys.ids,
          keys.owners,
        ],
        args=[max_attempts.to_string(), now.to_string()],
      ),
      "Failed to reset persisted queue",
    ) {
    Success(_) => ()
    other => return other.map(_ => None)
  }
  let taken = match
    state.val.redis.eval(
      pq_take_script,
      keys=[keys.queue, keys.pending, keys.delayed, keys.attempts, keys.owners],
      args=[
        new_lock_token(state.val.prefix),
        "1",
        state.val.lock_expiration_ms.to_string(),
        now.to_string(),
      ],
    ) {
    Success(v) => v
    other =>
      return map_pq(other, "Failed to take from persisted queue").map(_ => None)
  }
  let items = redis_array(taken)
  if items.is_empty() {
    return Success(None)
  }
  if items.length() < 3 {
    return Failure(
      @Persistence.StoreError::BackendError("takeRedis returned a short reply"),
    )
  }
  let payload = redis_value_text(items[0]).unwrap_or("")
  let attempts = redis_value_int(items[1]).unwrap_or(1L).to_int()
  let lock = redis_value_text(items[2]).unwrap_or("")
  let (id, element) = match parse_queue_payload(payload) {
    Some(pair) => pair
    None =>
      return Failure(
        @Persistence.StoreError::BackendError("invalid queue record payload"),
      )
  }
  state.val.lock_mu.acquire()
  state.val.locks[lock] = { owners: keys.owners, id, }
  state.val.lock_mu.release()
  let claim = @Persistence.PersistedQueueClaim::new(id~, attempts~, element~, settle=settlement => {
    queue_settle(
      state, keys, lock, id, element, attempts, retry_delay, settlement,
    )
  })
  Success(Some(claim))
}

///|
fn parse_queue_payload(payload : String) -> (String, String)? {
  let parsed = @json.parse(payload) catch { _ => return None }
  match parsed {
    Object(obj) => {
      let id = match obj.get("id") {
        Some(String(s)) => s
        _ => return None
      }
      let element = match obj.get("element") {
        Some(String(s)) => s
        Some(other) => other.stringify()
        None => return None
      }
      Some((id, element))
    }
    _ => None
  }
}

///|
async fn queue_settle(
  state : Ref[QueueStoreState],
  keys : QueueKeys,
  lock : String,
  id : String,
  element : String,
  attempts : Int32,
  retry_delay : (Int32) -> @Concurrent.Duration,
  settlement : @Persistence.PersistedQueueSettlement,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  match expire_active_locks(state) {
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
    Defect(d) => return Defect(d)
    Success(_) | Failure(_) | FailureWithCleanup(_, _) => ()
  }
  let now = state.val.clock.now_ms()
  let sent = match settlement {
    Completed =>
      state.val.redis.eval(
        pq_complete_script,
        keys=[keys.pending, lock, keys.attempts, keys.ids, keys.owners],
        args=[id, now.to_string()],
      )
    DeadLettered(cause) =>
      state.val.redis.eval(
        pq_failed_script,
        keys=[
          keys.pending,
          lock,
          keys.failed,
          keys.attempts,
          keys.ids,
          keys.owners,
        ],
        args=[
          id,
          failed_record_payload(id, element, attempts, cause, now),
          now.to_string(),
        ],
      )
    Released =>
      state.val.redis.eval(
        pq_requeue_script,
        keys=[keys.queue, keys.pending, lock, keys.attempts, keys.owners],
        args=[id, queue_record_payload(id, element)],
      )
    Failed(cause, delay~) =>
      if attempts >= 1 && false {
        // kept for structure; attempts vs max are applied by the caller via
        // Failed vs DeadLettered. Retry while the queue's policy still has
        // attempts left; the store itself retries whenever `Failed` is used.
        state.val.redis.eval(
          pq_failed_script,
          keys=[
            keys.pending,
            lock,
            keys.failed,
            keys.attempts,
            keys.ids,
            keys.owners,
          ],
          args=[
            id,
            failed_record_payload(id, element, attempts, cause, now),
            now.to_string(),
          ],
        )
      } else {
        let wait = delay.unwrap_or(retry_delay(attempts))
        let visible = now + pq_duration_ms_nonneg(wait)
        state.val.redis.eval(
          pq_retry_script,
          keys=[keys.pending, lock, keys.delayed, keys.owners],
          args=[id, queue_record_payload(id, element), visible.to_string()],
        )
      }
  }
  state.val.lock_mu.acquire()
  ignore(state.val.locks.remove(lock))
  state.val.lock_mu.release()
  other_unit(map_pq(sent, "Failed to settle persisted queue claim"))
}

///|
async fn redis_scan(
  redis : Redis,
  pattern : String,
) -> @Concurrent.Outcome[Array[String], RedisError] noraise {
  let out : Array[String] = []
  let mut cursor = "0"
  while true {
    match redis.send("SCAN", args=[cursor, "MATCH", pattern, "COUNT", "100"]) {
      Success(value) => {
        let items = redis_array(value)
        if items.length() < 2 {
          return Failure(
            redis_protocol_error("SCAN returned an unexpected reply"),
          )
        }
        cursor = redis_value_text(items[0]).unwrap_or("0")
        for k in redis_array(items[1]) {
          match redis_value_text(k) {
            Some(s) => out.push(s)
            None => ()
          }
        }
        if cursor == "0" {
          break
        }
      }
      other => return other.map(_ => [])
    }
  }
  Success(out)
}

///|
async fn queue_cleanup(
  state : Ref[QueueStoreState],
  time_to_live : @Concurrent.Duration?,
  failed_time_to_live : @Concurrent.Duration?,
) -> @Concurrent.Outcome[Int32, @Persistence.StoreError] noraise {
  let now = state.val.clock.now_ms()
  let mut removed = 0L
  if time_to_live is Some(ttl) {
    let cutoff = now - pq_duration_ms_nonneg(ttl)
    match redis_scan(state.val.redis, state.val.prefix + "*:ids") {
      Success(ids_keys) =>
        for key in ids_keys {
          match
            state.val.redis.send("ZREMRANGEBYSCORE", args=[
              key,
              "-inf",
              "(" + cutoff.to_string(),
            ]) {
            Success(v) =>
              match redis_value_int(v) {
                Some(n) => removed = removed + n
                None => ()
              }
            other =>
              return map_pq(other, "Failed to clean up persisted queue").map(_ => {
                0
              })
          }
        }
      other =>
        return map_pq(other, "Failed to clean up persisted queue").map(_ => 0)
    }
  }
  if failed_time_to_live is Some(ttl) {
    let cutoff = now - pq_duration_ms_nonneg(ttl)
    match redis_scan(state.val.redis, state.val.prefix + "*:failed") {
      Success(failed_keys) =>
        for key in failed_keys {
          let ids_key = if key.has_suffix(":failed") {
            key[:key.length() - 7].to_owned() + ":ids"
          } else {
            key + ":ids"
          }
          while true {
            match
              state.val.redis.eval(pq_trim_failed_script, keys=[key, ids_key], args=[
                cutoff.to_string(),
              ]) {
              Success(v) => {
                let n = redis_value_int(v).unwrap_or(0L)
                removed = removed + n
                if n < TRIM_FAILED_BATCH {
                  break
                }
              }
              other =>
                return map_pq(other, "Failed to clean up persisted queue").map(_ => {
                  0
                })
            }
          }
        }
      other =>
        return map_pq(other, "Failed to clean up persisted queue").map(_ => 0)
    }
  }
  Success(removed.to_int())
}

///|
/// Create a `PersistedQueueFactory` over a Redis store (for
/// `PersistedQueueFactory::open`).
pub fn PersistedQueueRedis::make_factory_redis(
  redis : Redis,
  prefix~ : String = "effectq:",
  poll_interval? : @Concurrent.Duration,
  lock_refresh_interval? : @Concurrent.Duration,
  lock_expiration? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  scope? : @Async.AsyncScope,
  group? : @async.TaskGroup,
) -> @Persistence.PersistedQueueFactory {
  @Persistence.PersistedQueue::make_factory_from_store(
    PersistedQueueRedis::make_store_redis(
      redis,
      prefix~,
      poll_interval?,
      lock_refresh_interval?,
      lock_expiration?,
      clock~,
      scope?,
      group?,
    ),
  )
}

///|
/// Provide a Redis-backed `PersistedQueueFactory` (Effect `layerStoreRedis`).
pub fn PersistedQueueRedis::layer_store_redis(
  prefix~ : String = "effectq:",
  poll_interval? : @Concurrent.Duration,
  lock_refresh_interval? : @Concurrent.Duration,
  lock_expiration? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  group? : @async.TaskGroup,
  tag? : @Layer.ServiceTag[@Persistence.PersistedQueueFactory],
) -> @Layer.Layer[RedisError] {
  let resolved = tag.unwrap_or(@Persistence.PersistedQueueFactory::tag())
  @Layer.Layer::from_context((input, scope) => {
    match input.get(Redis::tag()) {
      Some(redis) =>
        Success(
          @Layer.Context::make(
            resolved,
            PersistedQueueRedis::make_factory_redis(
              redis,
              prefix~,
              poll_interval?,
              lock_refresh_interval?,
              lock_expiration?,
              clock~,
              scope~,
              group?,
            ),
          ),
        )
      None => Failure(Connection("Redis service not found in Context"))
    }
  })
}
