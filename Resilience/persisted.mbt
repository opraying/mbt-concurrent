/// - **Overlay**: raii-async — Durable `KeyValueStore`-backed `PersistedRateLimiter` and `PersistedCircuitBreaker`.

///|
fn parse_i64_decimal(s : String) -> Int64? {
  let len = s.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  let first = s[0]
  if first == '-' {
    neg = true
    idx = 1
  } else if first == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  let mut acc = 0L
  while idx < len {
    let ch = s[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    let digit = (ch.to_int() - '0'.to_int()).to_int64()
    acc = acc * 10L + digit
    idx = idx + 1
  }
  Some(if neg { -acc } else { acc })
}

///|
fn json_get_string(obj : Map[String, @json.Json], key : String) -> String? {
  match obj.get(key) {
    Some(@json.Json::String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_get_double(obj : Map[String, @json.Json], key : String) -> Double? {
  match obj.get(key) {
    Some(@json.Json::Number(d, ..)) => Some(d)
    _ => None
  }
}

///|
fn json_get_i64(obj : Map[String, @json.Json], key : String) -> Int64? {
  match obj.get(key) {
    Some(@json.Json::String(s)) => parse_i64_decimal(s)
    Some(@json.Json::Number(d, ..)) => Some(d.to_int64())
    _ => None
  }
}

///|
fn json_get_i32(obj : Map[String, @json.Json], key : String) -> Int32? {
  match obj.get(key) {
    Some(@json.Json::Number(d, ..)) => Some(d.to_int())
    Some(@json.Json::String(s)) => parse_i64_decimal(s).map(v => v.to_int())
    _ => None
  }
}

///|
priv struct PersistedRlState {
  mut tokens : Double
  mut last_refill_ms : Int64
  timestamps : Array[Int64]
}

///|
/// Rate limiter whose token-bucket or sliding-window state is durably stored in
/// a `@Persistence.KeyValueStore`, enabling cross-instance and restart-safe throttling.
///
/// Every update is a compare-and-set retry loop on the store key, so any number of
/// limiters (in one process or in several processes) sharing a store and key enforce
/// one combined limit without lost updates, provided the store's
/// `supports_atomic_compare_and_set()` is `true` (memory, file-system, and custom
/// stores given a `compare_and_set`). With the non-atomic fallback of a custom store
/// the limit holds only for a single writer. Instances sharing a key must use the same
/// `policy`, and their clocks should agree (they compare persisted timestamps).
pub struct PersistedRateLimiter {
  priv store : @Persistence.KeyValueStore
  priv key : String
  priv policy : RateLimitPolicy
  priv clock : @Concurrent.Clock
  priv mutex : @async.Mutex
  priv salt : Int32
}

///|
/// Construct a `PersistedRateLimiter` persisting its state at `key` inside `store`.
#alias(new)
pub fn PersistedRateLimiter::make(
  store~ : @Persistence.KeyValueStore,
  key~ : String,
  policy~ : RateLimitPolicy,
  clock? : @Concurrent.Clock,
) -> PersistedRateLimiter {
  let clk = match clock {
    Some(c) => c
    None => default_clock()
  }
  {
    store,
    key,
    policy,
    clock: clk,
    mutex: @async.Mutex(),
    salt: persisted_salt(key),
  }
}

///|
fn PersistedRateLimiter::initial_state(
  self : PersistedRateLimiter,
  now : Int64,
) -> PersistedRlState {
  match self.policy {
    TokenBucket(capacity~, ..) => {
      let cap = if capacity < 1 { 1 } else { capacity }
      { tokens: cap.to_double(), last_refill_ms: now, timestamps: [], }
    }
    SlidingWindow(..) => { tokens: 0.0, last_refill_ms: now, timestamps: [], }
  }
}

///|
fn PersistedRateLimiter::decode_state(
  self : PersistedRateLimiter,
  raw : String,
  now : Int64,
) -> Result[PersistedRlState, @Persistence.StoreError] {
  let parsed = @json.parse(raw) catch {
    err =>
      return Err(
        @Persistence.StoreError::CodecError(
          "PersistedRateLimiter invalid JSON: \{@debug.to_string(err)}",
        ),
      )
  }
  match parsed {
    @json.Json::Object(obj) =>
      match self.policy {
        TokenBucket(..) => {
          let tokens = match json_get_double(obj, "tokens") {
            Some(t) => t
            None =>
              return Err(
                @Persistence.StoreError::CodecError(
                  "PersistedRateLimiter missing tokens",
                ),
              )
          }
          let last_ms = json_get_i64(obj, "last_ms").unwrap_or(now)
          Ok({ tokens, last_refill_ms: last_ms, timestamps: [], })
        }
        SlidingWindow(..) => {
          let ts : Array[Int64] = []
          match obj.get("ts") {
            Some(@json.Json::Array(arr)) =>
              for item in arr {
                match item {
                  @json.Json::String(s) =>
                    match parse_i64_decimal(s) {
                      Some(v) => ts.push(v)
                      None => ()
                    }
                  @json.Json::Number(d, ..) => ts.push(d.to_int64())
                  _ => ()
                }
              }
            _ => ()
          }
          Ok({ tokens: 0.0, last_refill_ms: now, timestamps: ts, })
        }
      }
    _ =>
      Err(
        @Persistence.StoreError::CodecError(
          "PersistedRateLimiter expected JSON object",
        ),
      )
  }
}

///|
fn PersistedRateLimiter::encode_state(
  self : PersistedRateLimiter,
  st : PersistedRlState,
) -> String {
  let obj : Map[String, @json.Json] = Map([])
  match self.policy {
    TokenBucket(..) => {
      obj["kind"] = @json.Json::string("tb")
      obj["tokens"] = @json.Json::number(st.tokens)
      obj["last_ms"] = @json.Json::string(st.last_refill_ms.to_string())
    }
    SlidingWindow(..) => {
      obj["kind"] = @json.Json::string("sw")
      let arr : Array[@json.Json] = []
      for t in st.timestamps {
        arr.push(@json.Json::string(t.to_string()))
      }
      obj["ts"] = @json.Json::array(arr)
    }
  }
  @json.Json::object(obj).stringify()
}

///|
fn PersistedRateLimiter::refill_or_prune(
  self : PersistedRateLimiter,
  st : PersistedRlState,
  now : Int64,
) -> PersistedRlState {
  match self.policy {
    TokenBucket(capacity~, refill_per_sec~) => {
      let cap = if capacity < 1 { 1.0 } else { capacity.to_double() }
      let rate = if refill_per_sec < 0.0 { 0.0 } else { refill_per_sec }
      let elapsed = now - st.last_refill_ms
      if elapsed > 0L {
        let added = elapsed.to_double() / 1000.0 * rate
        let next_tokens = st.tokens + added
        st.tokens = if next_tokens > cap { cap } else { next_tokens }
        st.last_refill_ms = now
      }
      st
    }
    SlidingWindow(window_ms~, ..) => {
      let win = if window_ms < 1L { 1L } else { window_ms }
      let cutoff = now - win
      let kept : Array[Int64] = []
      for t in st.timestamps {
        if t > cutoff {
          kept.push(t)
        }
      }
      { tokens: 0.0, last_refill_ms: now, timestamps: kept, }
    }
  }
}

///|
fn PersistedRateLimiter::retry_after_from_state(
  self : PersistedRateLimiter,
  st : PersistedRlState,
  now : Int64,
  cost : Int32,
) -> Int64 {
  let c = if cost < 1 { 1 } else { cost }
  match self.policy {
    TokenBucket(capacity~, refill_per_sec~) => {
      let cap = if capacity < 1 { 1 } else { capacity }
      if c > cap {
        return -1L
      }
      let needed = c.to_double() - st.tokens
      if needed <= 0.0 {
        return 0L
      }
      if refill_per_sec <= 0.0 {
        return -1L
      }
      let ms = needed / refill_per_sec * 1000.0
      let ceiled = ms.ceil().to_int64()
      if ceiled < 1L {
        1L
      } else {
        ceiled
      }
    }
    SlidingWindow(max_requests~, window_ms~) => {
      let max_r = if max_requests < 1 { 1 } else { max_requests }
      if c > max_r {
        return -1L
      }
      let len = st.timestamps.length()
      if len + c <= max_r {
        return 0L
      }
      let evict_idx = len + c - max_r - 1
      let win = if window_ms < 1L { 1L } else { window_ms }
      let expire_at = st.timestamps[evict_idx] + win
      let wait_ms = expire_at - now
      if wait_ms < 1L {
        1L
      } else {
        wait_ms
      }
    }
  }
}

///|
/// Decode the stored state `raw` (`None` = fresh) and bring it up to `now`.
fn PersistedRateLimiter::state_from_raw(
  self : PersistedRateLimiter,
  raw : String?,
  now : Int64,
) -> Result[PersistedRlState, @Persistence.StoreError] {
  match raw {
    None => Ok(self.initial_state(now))
    Some(text) =>
      self.decode_state(text, now).map(st => self.refill_or_prune(st, now))
  }
}

///|
async fn PersistedRateLimiter::load_state(
  self : PersistedRateLimiter,
  now : Int64,
) -> @Concurrent.Outcome[PersistedRlState, @Persistence.StoreError] noraise {
  match self.store.get(self.key) {
    Success(raw) =>
      match self.state_from_raw(raw, now) {
        Ok(st) => Success(st)
        Err(e) => Failure(e)
      }
    other => other.map(_ => self.initial_state(now))
  }
}

///|
/// Retry budget of the persisted primitives' compare-and-set loops.
const PERSISTED_CAS_ATTEMPTS : Int32 = 200

///|
/// Wait before retrying a lost compare-and-set race: yield for the first attempts, then
/// back off exponentially from 1 ms to 32 ms, offset by a per-instance `salt` so
/// competing processes do not retry in lockstep. Returns `false` when cancelled.
async fn persisted_cas_backoff(attempt : Int32, salt : Int32) -> Bool noraise {
  if @async.is_being_cancelled() {
    return false
  }
  let waited : Unit? = @async.handle_cancellation(() => {
    if attempt < 2 {
      @async.pause()
    } else {
      let shift = if attempt - 2 > 5 { 5 } else { attempt - 2 }
      let base = 1 << shift
      @async.sleep(base + (salt + attempt) % base)
    }
  }) catch {
    _ => None
  }
  waited is Some(_)
}

///|
/// A small per-instance number derived from `key` and the creation time, used to
/// de-synchronize compare-and-set retries of competing instances.
fn persisted_salt(key : String) -> Int32 {
  let mut h = @async.now().to_int() & 0x7FFF
  for c in key {
    h = (h * 31 + c.to_int()) & 0x7FFFFF
  }
  h
}

///|
/// Attempt to acquire `cost` permits non-blockingly, persisting the updated quota to
/// `store`. The read-modify-write runs as a compare-and-set retry loop, so limiters
/// in other instances or processes sharing the key never lose each other's updates
/// (when the store's `supports_atomic_compare_and_set()` is `true`). Fails with
/// `StoreError::Conflict` if the key keeps changing under it.
pub async fn PersistedRateLimiter::try_acquire(
  self : PersistedRateLimiter,
  cost~ : Int32 = 1,
) -> @Concurrent.Outcome[Bool, @Persistence.StoreError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("PersistedRateLimiter::try_acquire cancelled"),
    )
  }
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("PersistedRateLimiter::try_acquire cancelled"),
    )
  }
  defer self.mutex.release()
  let c = if cost < 1 { 1 } else { cost }
  for attempt in 0..<PERSISTED_CAS_ATTEMPTS {
    let now = (self.clock.now_ms)()
    let raw = match self.store.get(self.key) {
      Success(r) => r
      other => return other.map(_ => false)
    }
    let st = match self.state_from_raw(raw, now) {
      Ok(st) => st
      Err(e) => return Failure(e)
    }
    let wait_ms = self.retry_after_from_state(st, now, c)
    if wait_ms != 0L {
      return @Concurrent.Outcome::Success(false)
    }
    match self.policy {
      TokenBucket(..) => st.tokens = st.tokens - c.to_double()
      SlidingWindow(..) =>
        for _i in 0..<c {
          st.timestamps.push(now)
        }
    }
    match
      self.store.compare_and_set(
        self.key,
        expected=raw,
        new_value=Some(self.encode_state(st)),
      ) {
      Success(true) => return Success(true)
      Success(false) =>
        if !persisted_cas_backoff(attempt, self.salt) {
          return Interrupted(
            UserRequested("PersistedRateLimiter::try_acquire cancelled"),
          )
        }
      other => return other.map(_ => false)
    }
  }
  Failure(
    @Persistence.StoreError::Conflict(
      "PersistedRateLimiter: key '\{self.key}' changed concurrently \{PERSISTED_CAS_ATTEMPTS} times in a row",
    ),
  )
}

///|
/// Return milliseconds until `cost` permits can be acquired (`0L` if available now, `-1L` if impossible).
pub async fn PersistedRateLimiter::retry_after_ms(
  self : PersistedRateLimiter,
  cost~ : Int32 = 1,
) -> @Concurrent.Outcome[Int64, @Persistence.StoreError] noraise {
  let now = (self.clock.now_ms)()
  self.load_state(now).map(st => self.retry_after_from_state(st, now, cost))
}

///|
/// Wait until `cost` permits are acquired from the persisted bucket/window, or until `timeout_ms` elapses.
pub async fn PersistedRateLimiter::acquire_async(
  self : PersistedRateLimiter,
  cost~ : Int32 = 1,
  timeout_ms~ : Int64 = -1L,
) -> @Concurrent.Outcome[Bool, @Persistence.StoreError] noraise {
  let start = (self.clock.now_ms)()
  while true {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("PersistedRateLimiter::acquire_async cancelled"),
      )
    }
    match self.try_acquire(cost~) {
      Success(true) => return @Concurrent.Outcome::Success(true)
      Success(false) =>
        match self.retry_after_ms(cost~) {
          Success(wait_ms) => {
            if wait_ms < 0L {
              return @Concurrent.Outcome::Success(false)
            }
            let now = (self.clock.now_ms)()
            let mut sleep_for = if wait_ms < 1L { 1L } else { wait_ms }
            if timeout_ms >= 0L {
              let remaining = timeout_ms - (now - start)
              if remaining <= 0L {
                return @Concurrent.Outcome::Success(false)
              }
              if sleep_for > remaining {
                sleep_for = remaining
              }
            }
            let sleep_i32 = if sleep_for > 2_147_483_647L {
              2_147_483_647
            } else {
              sleep_for.to_int()
            }
            let slept : Unit? = @async.handle_cancellation(() => {
              @async.sleep(sleep_i32)
            }) catch {
              _ => None
            }
            if slept is None {
              return @Concurrent.Outcome::Interrupted(
                UserRequested("PersistedRateLimiter::acquire_async cancelled"),
              )
            }
          }
          Failure(e) => return @Concurrent.Outcome::Failure(e)
          FailureWithCleanup(e, cs) =>
            return @Concurrent.Outcome::FailureWithCleanup(e, cs)
          Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
          InterruptedWithCleanup(r, cs) =>
            return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
          Defect(d) => return @Concurrent.Outcome::Defect(d)
        }
      Failure(e) => return @Concurrent.Outcome::Failure(e)
      FailureWithCleanup(e, cs) =>
        return @Concurrent.Outcome::FailureWithCleanup(e, cs)
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, cs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
    }
  }
  @Concurrent.Outcome::Success(false)
}

///|
/// Guard `action` with a non-blocking persisted permit acquisition.
pub async fn[A, E] PersistedRateLimiter::with_limit(
  self : PersistedRateLimiter,
  cost~ : Int32 = 1,
  on_rejected~ : (Int64) -> E,
  on_store_error~ : (@Persistence.StoreError) -> E,
  action : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  match self.try_acquire(cost~) {
    Success(true) =>
      match
        (@async.handle_cancellation(() => action()) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "PersistedRateLimiter::with_limit raised: \{@debug.to_string(err)}",
                location: "PersistedRateLimiter::with_limit",
              }),
            )
        }) {
        Some(out) => out
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("PersistedRateLimiter::with_limit cancelled"),
          )
      }
    Success(false) =>
      match self.retry_after_ms(cost~) {
        Success(ms) => @Concurrent.Outcome::Failure(on_rejected(ms))
        Failure(_) => @Concurrent.Outcome::Failure(on_rejected(0L))
        FailureWithCleanup(_, cs) =>
          @Concurrent.Outcome::FailureWithCleanup(on_rejected(0L), cs)
        Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
        InterruptedWithCleanup(r, cs) =>
          @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
        Defect(d) => @Concurrent.Outcome::Defect(d)
      }
    Failure(se) => @Concurrent.Outcome::Failure(on_store_error(se))
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup(on_store_error(se), cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
priv struct PersistedCbState {
  mut state : BreakerState
  mut consecutive_failures : Int32
  mut consecutive_openings : Int32
  /// Bumped on every transition (and every probe admission); an outcome recorded
  /// under an older generation changes nothing (Effect `CircuitBreakerStore`).
  mut generation : Int64
  /// While `HalfOpen(1)`, when the probe's lease ends and another probe may start.
  mut probe_until_ms : Int64
}

///|
fn persisted_cb_fresh() -> PersistedCbState {
  {
    state: Closed,
    consecutive_failures: 0,
    consecutive_openings: 0,
    generation: 0L,
    probe_until_ms: 0L,
  }
}

///|
/// Default probe lease of `PersistedCircuitBreaker` (10 s, Effect's Redis store default).
const PERSISTED_CB_DEFAULT_PROBE_LEASE_MS : Int64 = 10_000L

///|
/// Circuit breaker whose `Closed`/`Open`/`HalfOpen` state and failure/backoff counters
/// are persisted in a `@Persistence.KeyValueStore`, enabling shared breaker state
/// across workers or restarts.
///
/// ## Sharing one key between instances and processes
///
/// Every transition is a compare-and-set retry loop on the store key, so breakers in
/// several instances or processes sharing a store and key behave as one circuit
/// (when the store's `supports_atomic_compare_and_set()` is `true`):
///
/// - failures from all instances count towards one `max_failures` streak, and no
///   update is lost;
/// - exactly one caller across all instances wins the `HalfOpen` probe;
/// - like Effect's `CircuitBreakerStore`, each transition bumps a persisted generation,
///   and an outcome of a call admitted under an older generation (before a trip, a
///   reset or another probe) changes nothing;
/// - a probe holds its slot for `probe_lease` (default 10 s, Effect's Redis store
///   default). If its process dies, another caller can probe once the lease expires;
///   a probe that runs longer than the lease may overlap with a second probe (the
///   lease is not renewed).
///
/// Instances sharing a key must use the same options. Store errors while recording
/// an outcome are swallowed (the call's own result is returned).
pub struct PersistedCircuitBreaker {
  priv store : @Persistence.KeyValueStore
  priv key : String
  priv max_failures : Int32
  priv reset_timeout_ms : Int64
  priv backoff_factor : Double
  priv max_reset_timeout_ms : Int64?
  priv probe_lease_ms : Int64
  priv clock : @Concurrent.Clock
  priv salt : Int32
}

///|
/// Construct a `PersistedCircuitBreaker` storing its state at `key` in `store`.
///
/// `reset_timeout`, `backoff_factor` and `max_reset_timeout` follow
/// `CircuitBreaker::make` exactly: the n-th consecutive opening lasts
/// `reset_timeout * backoff_factor^(n - 1)`, capped at `max_reset_timeout` only when
/// it is given (raised to `reset_timeout` when smaller). `probe_lease` bounds how long
/// a `HalfOpen` probe holds its slot (default 10 s, minimum 1 ms).
#alias(new)
pub fn[D : @Concurrent.ToDuration] PersistedCircuitBreaker::make(
  store~ : @Persistence.KeyValueStore,
  key~ : String,
  max_failures~ : Int32 = 5,
  reset_timeout~ : D,
  backoff_factor~ : Double = 1.0,
  max_reset_timeout? : @Concurrent.Duration,
  probe_lease? : @Concurrent.Duration,
  clock? : @Concurrent.Clock,
) -> PersistedCircuitBreaker {
  let max_f = if max_failures < 1 { 1 } else { max_failures }
  let (base_ms, factor, max_ms) = breaker_open_config(
    to_duration_ms(reset_timeout),
    backoff_factor,
    max_reset_timeout,
  )
  let lease = match probe_lease {
    Some(d) => {
      let ms = duration_to_ms(d)
      if ms < 1L {
        1L
      } else {
        ms
      }
    }
    None => PERSISTED_CB_DEFAULT_PROBE_LEASE_MS
  }
  let clk = match clock {
    Some(c) => c
    None => default_clock()
  }
  {
    store,
    key,
    max_failures: max_f,
    reset_timeout_ms: base_ms,
    backoff_factor: factor,
    max_reset_timeout_ms: max_ms,
    probe_lease_ms: lease,
    clock: clk,
    salt: persisted_salt(key),
  }
}

///|
fn PersistedCircuitBreaker::encode_state(st : PersistedCbState) -> String {
  let obj : Map[String, @json.Json] = Map([])
  match st.state {
    Closed => obj["state"] = @json.Json::string("closed")
    Open(until_ms) => {
      obj["state"] = @json.Json::string("open")
      obj["open_until_ms"] = @json.Json::string(until_ms.to_string())
    }
    HalfOpen(probes) => {
      obj["state"] = @json.Json::string("half_open")
      obj["active_probes"] = @json.Json::number(probes.to_double())
      obj["probe_until_ms"] = @json.Json::string(st.probe_until_ms.to_string())
    }
  }
  obj["consecutive_failures"] = @json.Json::number(
    st.consecutive_failures.to_double(),
  )
  obj["consecutive_openings"] = @json.Json::number(
    st.consecutive_openings.to_double(),
  )
  obj["generation"] = @json.Json::string(st.generation.to_string())
  @json.Json::object(obj).stringify()
}

///|
/// Decode a stored state; fields missing from records written by older versions
/// default to zero (a legacy `HalfOpen` probe therefore counts as expired).
fn PersistedCircuitBreaker::decode_state(
  raw : String,
) -> Result[PersistedCbState, @Persistence.StoreError] {
  let parsed = @json.parse(raw) catch {
    err =>
      return Err(
        @Persistence.StoreError::CodecError(
          "PersistedCircuitBreaker invalid JSON: \{@debug.to_string(err)}",
        ),
      )
  }
  match parsed {
    @json.Json::Object(obj) => {
      let kind = json_get_string(obj, "state").unwrap_or("closed")
      let state = match kind {
        "open" => Open(json_get_i64(obj, "open_until_ms").unwrap_or(0L))
        "half_open" => HalfOpen(json_get_i32(obj, "active_probes").unwrap_or(0))
        _ => Closed
      }
      Ok({
        state,
        consecutive_failures: json_get_i32(obj, "consecutive_failures").unwrap_or(
          0,
        ),
        consecutive_openings: json_get_i32(obj, "consecutive_openings").unwrap_or(
          0,
        ),
        generation: json_get_i64(obj, "generation").unwrap_or(0L),
        probe_until_ms: json_get_i64(obj, "probe_until_ms").unwrap_or(0L),
      })
    }
    _ =>
      Err(
        @Persistence.StoreError::CodecError(
          "PersistedCircuitBreaker expected JSON object",
        ),
      )
  }
}

///|
fn PersistedCircuitBreaker::compute_open_duration(
  self : PersistedCircuitBreaker,
  consecutive_openings : Int32,
) -> Int64 {
  breaker_open_duration_ms(
    self.reset_timeout_ms,
    self.backoff_factor,
    self.max_reset_timeout_ms,
    consecutive_openings,
  )
}

///|
/// Move `st` to `Open` for its next consecutive opening, starting a new generation.
fn PersistedCircuitBreaker::open_state(
  self : PersistedCircuitBreaker,
  st : PersistedCbState,
  now : Int64,
) -> Unit {
  st.consecutive_openings = st.consecutive_openings + 1
  let dur = self.compute_open_duration(st.consecutive_openings)
  st.state = Open(breaker_sat_add(now, dur))
  st.consecutive_failures = 0
  st.probe_until_ms = 0L
  st.generation = st.generation + 1L
}

///|
/// The state as callers see it: a `HalfOpen` probe whose lease expired no longer
/// holds the slot.
fn PersistedCircuitBreaker::visible_state(
  st : PersistedCbState,
  now : Int64,
) -> BreakerState {
  match st.state {
    HalfOpen(active) if active >= 1 && now >= st.probe_until_ms => HalfOpen(0)
    other => other
  }
}

///|
/// Compare-and-set retry loop over the persisted state: `step` mutates the decoded
/// state in place for the current time and returns its result and whether the state
/// must be written back. A lost race re-reads the state and re-runs `step`.
async fn[R] PersistedCircuitBreaker::update(
  self : PersistedCircuitBreaker,
  step : (PersistedCbState, Int64) -> (R, Bool),
) -> @Concurrent.Outcome[R, @Persistence.StoreError] noraise {
  for attempt in 0..<PERSISTED_CAS_ATTEMPTS {
    let now = (self.clock.now_ms)()
    let raw = match self.store.get(self.key) {
      Success(r) => r
      other => return other.map(_ => panic())
    }
    let st = match raw {
      None => persisted_cb_fresh()
      Some(text) =>
        match PersistedCircuitBreaker::decode_state(text) {
          Ok(st) => st
          Err(e) => return Failure(e)
        }
    }
    let (result, write) = step(st, now)
    if !write {
      return Success(result)
    }
    match
      self.store.compare_and_set(
        self.key,
        expected=raw,
        new_value=Some(PersistedCircuitBreaker::encode_state(st)),
      ) {
      Success(true) => return Success(result)
      Success(false) =>
        if !persisted_cas_backoff(attempt, self.salt) {
          return Interrupted(UserRequested("PersistedCircuitBreaker cancelled"))
        }
      other => return other.map(_ => result)
    }
  }
  Failure(
    @Persistence.StoreError::Conflict(
      "PersistedCircuitBreaker: key '\{self.key}' changed concurrently \{PERSISTED_CAS_ATTEMPTS} times in a row",
    ),
  )
}

///|
/// Return the current persisted `BreakerState` from `store` (a `HalfOpen` probe
/// whose lease expired is reported as `HalfOpen(0)`).
pub async fn PersistedCircuitBreaker::state(
  self : PersistedCircuitBreaker,
) -> @Concurrent.Outcome[BreakerState, @Persistence.StoreError] noraise {
  self.update((st, now) => {
    (PersistedCircuitBreaker::visible_state(st, now), false)
  })
}

///|
/// Reset this persisted circuit breaker back to `Closed` with zero failure counters,
/// for every instance sharing the key. Outcomes of calls admitted before the reset are
/// discarded.
pub async fn PersistedCircuitBreaker::reset(
  self : PersistedCircuitBreaker,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  self.update((st, _now) => {
    st.state = Closed
    st.consecutive_failures = 0
    st.consecutive_openings = 0
    st.probe_until_ms = 0L
    st.generation = st.generation + 1L
    ((), true)
  })
}

///|
/// Immediately trip this persisted circuit breaker into `Open` (for every instance
/// sharing the key), using the next backed-off open duration.
pub async fn PersistedCircuitBreaker::trip(
  self : PersistedCircuitBreaker,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  self.update((st, now) => {
    self.open_state(st, now)
    ((), true)
  })
}

///|
/// Result of admitting one call through the persisted breaker.
priv enum PersistedCbAdmission {
  Admitted(Int64, Bool)
  RejectOpen(Int64)
  RejectHalfOpen
}

///|
/// How an admitted call ended, as recorded by the persisted breaker.
priv enum PersistedCbOutcome {
  CallSucceeded
  CallFailed
  CallIgnored
}

///|
/// Record `outcome` for a call admitted under `generation` (`probe` when it was the
/// HalfOpen probe). Outcomes from an older generation change nothing.
async fn PersistedCircuitBreaker::record(
  self : PersistedCircuitBreaker,
  generation : Int64,
  probe : Bool,
  outcome : PersistedCbOutcome,
) -> Unit noraise {
  let recorded = self.update((st, now) => {
    if st.generation != generation {
      return ((), false)
    }
    match st.state {
      HalfOpen(_) if probe =>
        match outcome {
          CallSucceeded => {
            st.state = Closed
            st.consecutive_failures = 0
            st.consecutive_openings = 0
            st.probe_until_ms = 0L
            st.generation = st.generation + 1L
            ((), true)
          }
          CallFailed => {
            self.open_state(st, now)
            ((), true)
          }
          CallIgnored => {
            // Free the probe slot without tripping; the next admission starts a
            // new probe generation.
            st.state = HalfOpen(0)
            st.probe_until_ms = 0L
            ((), true)
          }
        }
      Closed if !probe =>
        match outcome {
          CallSucceeded =>
            if st.consecutive_failures != 0 {
              st.consecutive_failures = 0
              ((), true)
            } else {
              ((), false)
            }
          CallFailed => {
            st.consecutive_failures = st.consecutive_failures + 1
            if st.consecutive_failures >= self.max_failures {
              self.open_state(st, now)
            }
            ((), true)
          }
          CallIgnored => ((), false)
        }
      _ => ((), false)
    }
  })
  ignore(recorded)
}

///|
/// Protect `action` using the persisted circuit breaker state in `store`.
///
/// Admission and the recording of the outcome are compare-and-set loops on the shared
/// key (see the type's documentation). `Open` rejects with `CircuitOpen(remaining_ms)`;
/// while another caller holds the `HalfOpen` probe, calls are rejected with
/// `HalfOpenRejected`. A store error during admission fails the call with
/// `Inner(on_store_error(e))` without running `action`. A cancelled or interrupted
/// `action` frees a probe slot without counting as a failure.
pub async fn[A, E] PersistedCircuitBreaker::protect_async(
  self : PersistedCircuitBreaker,
  action : async () -> @Concurrent.Outcome[A, E],
  on_store_error~ : (@Persistence.StoreError) -> E,
) -> @Concurrent.Outcome[A, BreakerError[E]] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("PersistedCircuitBreaker::protect_async cancelled"),
    )
  }
  let lease = self.probe_lease_ms
  let admission = self.update((st, now) => {
    match st.state {
      Closed => (Admitted(st.generation, false), false)
      Open(until_ms) if now < until_ms => (RejectOpen(until_ms - now), false)
      HalfOpen(active) if active >= 1 && now < st.probe_until_ms =>
        (RejectHalfOpen, false)
      _ => {
        // Open window over, or no live probe: this call becomes the probe.
        st.state = HalfOpen(1)
        st.generation = st.generation + 1L
        st.probe_until_ms = breaker_sat_add(now, lease)
        (Admitted(st.generation, true), true)
      }
    }
  })
  let (generation, is_probe) = match admission {
    Success(Admitted(g, p)) => (g, p)
    Success(RejectOpen(ms)) => return Failure(CircuitOpen(ms))
    Success(RejectHalfOpen) => return Failure(HalfOpenRejected)
    Failure(se) | FailureWithCleanup(se, _) =>
      return Failure(Inner(on_store_error(se)))
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  let res : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
    action()
  }) catch {
    err =>
      Some(
        @Concurrent.Outcome::Defect({
          message: "PersistedCircuitBreaker::protect_async raised: \{@debug.to_string(err)}",
          location: "PersistedCircuitBreaker::protect_async",
        }),
      )
  }
  let outcome = match res {
    Some(Success(_)) => CallSucceeded
    Some(Failure(_)) | Some(FailureWithCleanup(_, _)) | Some(Defect(_)) =>
      CallFailed
    _ => CallIgnored
  }
  // Recorded under protect_from_cancel so a cancelled probe never keeps its slot.
  @async.protect_from_cancel(() => self.record(generation, is_probe, outcome)) catch {
    _ => ()
  }
  match res {
    Some(out) => out.map_error(e => Inner(e))
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("PersistedCircuitBreaker::protect_async cancelled"),
      )
  }
}

///|
/// Build a `@Layer.Layer[E]` providing a fresh in-memory `@Persistence.KeyValueStore`
/// for `PersistedCircuitBreaker` (Effect `PersistedCircuitBreaker.layerStoreMemory` parity).
pub fn[E] PersistedCircuitBreaker::layer_store_memory(
  tag? : @Layer.ServiceTag[@Persistence.KeyValueStore],
) -> @Layer.Layer[E] {
  @Persistence.KeyValueStore::layer_memory(tag?)
}
