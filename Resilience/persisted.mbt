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
pub struct PersistedRateLimiter {
  priv store : @Persistence.KeyValueStore
  priv key : String
  priv policy : RateLimitPolicy
  priv clock : @Concurrent.Clock
  priv mutex : @async.Mutex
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
  { store, key, policy, clock: clk, mutex: @async.Mutex(), }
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
async fn PersistedRateLimiter::load_state(
  self : PersistedRateLimiter,
  now : Int64,
) -> @Concurrent.Outcome[PersistedRlState, @Persistence.StoreError] noraise {
  match self.store.get(self.key) {
    Success(None) => @Concurrent.Outcome::Success(self.initial_state(now))
    Success(Some(raw)) =>
      match self.decode_state(raw, now) {
        Ok(st) => @Concurrent.Outcome::Success(self.refill_or_prune(st, now))
        Err(e) => @Concurrent.Outcome::Failure(e)
      }
    Failure(e) => @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, cs) => @Concurrent.Outcome::FailureWithCleanup(e, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Attempt to acquire `cost` permits non-blockingly, persisting the updated quota to `store`.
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
  let now = (self.clock.now_ms)()
  match self.load_state(now) {
    Success(st) => {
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
      self.store.set(self.key, self.encode_state(st)).map(_ => true)
    }
    Failure(e) => @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, cs) => @Concurrent.Outcome::FailureWithCleanup(e, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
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
    Success(false) => {
      let wait_ms = match self.retry_after_ms(cost~) {
        Success(ms) => ms
        _ => 0L
      }
      @Concurrent.Outcome::Failure(on_rejected(wait_ms))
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
}

///|
/// Circuit breaker whose `Closed`/`Open`/`HalfOpen` state and failure/backoff counters
/// are persisted in a `@Persistence.KeyValueStore`, enabling shared breaker state
/// across workers or restarts.
pub struct PersistedCircuitBreaker {
  priv store : @Persistence.KeyValueStore
  priv key : String
  priv max_failures : Int32
  priv reset_timeout_ms : Int64
  priv backoff_factor : Double
  priv max_reset_timeout_ms : Int64
  priv clock : @Concurrent.Clock
  priv mutex : @async.Mutex
}

///|
/// Construct a `PersistedCircuitBreaker` storing its state at `key` in `store`.
#alias(new)
pub fn[D : @Concurrent.ToDuration] PersistedCircuitBreaker::make(
  store~ : @Persistence.KeyValueStore,
  key~ : String,
  max_failures~ : Int32 = 5,
  reset_timeout~ : D,
  backoff_factor~ : Double = 1.0,
  max_reset_timeout? : @Concurrent.Duration,
  clock? : @Concurrent.Clock,
) -> PersistedCircuitBreaker {
  let max_f = if max_failures < 1 { 1 } else { max_failures }
  let reset_ms = to_duration_ms(reset_timeout)
  let base_ms = if reset_ms < 1L { 1L } else { reset_ms }
  let factor = if backoff_factor < 1.0 { 1.0 } else { backoff_factor }
  let max_ms = match max_reset_timeout {
    Some(d) => {
      let v = duration_to_ms(d)
      if v < base_ms {
        base_ms
      } else {
        v
      }
    }
    None => base_ms * 16L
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
    clock: clk,
    mutex: @async.Mutex(),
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
    }
  }
  obj["consecutive_failures"] = @json.Json::number(
    st.consecutive_failures.to_double(),
  )
  obj["consecutive_openings"] = @json.Json::number(
    st.consecutive_openings.to_double(),
  )
  @json.Json::object(obj).stringify()
}

///|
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
  let mut dur = self.reset_timeout_ms.to_double()
  let mut i = 1
  while i < consecutive_openings {
    dur = dur * self.backoff_factor
    if dur >= self.max_reset_timeout_ms.to_double() {
      return self.max_reset_timeout_ms
    }
    i = i + 1
  }
  let ms = dur.to_int64()
  if ms > self.max_reset_timeout_ms {
    self.max_reset_timeout_ms
  } else if ms < 1L {
    1L
  } else {
    ms
  }
}

///|
async fn PersistedCircuitBreaker::load_state(
  self : PersistedCircuitBreaker,
) -> @Concurrent.Outcome[PersistedCbState, @Persistence.StoreError] noraise {
  match self.store.get(self.key) {
    Success(None) =>
      @Concurrent.Outcome::Success({
        state: Closed,
        consecutive_failures: 0,
        consecutive_openings: 0,
      })
    Success(Some(raw)) =>
      match PersistedCircuitBreaker::decode_state(raw) {
        Ok(st) => @Concurrent.Outcome::Success(st)
        Err(e) => @Concurrent.Outcome::Failure(e)
      }
    Failure(e) => @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, cs) => @Concurrent.Outcome::FailureWithCleanup(e, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Return the current persisted `BreakerState` from `store`.
pub async fn PersistedCircuitBreaker::state(
  self : PersistedCircuitBreaker,
) -> @Concurrent.Outcome[BreakerState, @Persistence.StoreError] noraise {
  self.load_state().map(st => st.state)
}

///|
/// Reset this persisted circuit breaker back to `Closed` with zero failure counters.
pub async fn PersistedCircuitBreaker::reset(
  self : PersistedCircuitBreaker,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("PersistedCircuitBreaker::reset cancelled"),
    )
  }
  defer self.mutex.release()
  let st : PersistedCbState = {
    state: Closed,
    consecutive_failures: 0,
    consecutive_openings: 0,
  }
  self.store.set(self.key, PersistedCircuitBreaker::encode_state(st))
}

///|
/// Immediately trip this persisted circuit breaker into `Open`.
pub async fn PersistedCircuitBreaker::trip(
  self : PersistedCircuitBreaker,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("PersistedCircuitBreaker::trip cancelled"),
    )
  }
  defer self.mutex.release()
  match self.load_state() {
    Success(st) => {
      st.consecutive_openings = st.consecutive_openings + 1
      let dur = self.compute_open_duration(st.consecutive_openings)
      st.state = Open((self.clock.now_ms)() + dur)
      self.store.set(self.key, PersistedCircuitBreaker::encode_state(st))
    }
    Failure(e) => @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, cs) => @Concurrent.Outcome::FailureWithCleanup(e, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Protect `action` using the persisted circuit breaker state in `store`.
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
  let mut is_probe = false
  let lock1 = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if lock1 is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("PersistedCircuitBreaker::protect_async cancelled"),
    )
  }
  let admit : Result[Unit, BreakerError[E]] = match self.load_state() {
    Success(st) => {
      let now = (self.clock.now_ms)()
      match st.state {
        Closed => Ok(())
        Open(until_ms) =>
          if now < until_ms {
            Err(CircuitOpen(until_ms - now))
          } else {
            st.state = HalfOpen(1)
            is_probe = true
            match
              self.store.set(
                self.key,
                PersistedCircuitBreaker::encode_state(st),
              ) {
              Success(_) => Ok(())
              Failure(se) => Err(Inner(on_store_error(se)))
              _ => Err(HalfOpenRejected)
            }
          }
        HalfOpen(active) =>
          if active >= 1 {
            Err(HalfOpenRejected)
          } else {
            st.state = HalfOpen(active + 1)
            is_probe = true
            match
              self.store.set(
                self.key,
                PersistedCircuitBreaker::encode_state(st),
              ) {
              Success(_) => Ok(())
              Failure(se) => Err(Inner(on_store_error(se)))
              _ => Err(HalfOpenRejected)
            }
          }
      }
    }
    Failure(se) => Err(Inner(on_store_error(se)))
    FailureWithCleanup(se, _) => Err(Inner(on_store_error(se)))
    _ => Err(HalfOpenRejected)
  }
  self.mutex.release()
  match admit {
    Err(be) => return @Concurrent.Outcome::Failure(be)
    Ok(_) => ()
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

  // Persist post-call transition under protect_from_cancel so HalfOpen probes never leak.
  let mut locked2 = false
  @async.protect_from_cancel(() => {
    self.mutex.acquire()
    locked2 = true
  }) catch {
    _ => ()
  }
  if locked2 {
    defer self.mutex.release()
    @async.protect_from_cancel(() => {
      match self.load_state() {
        Success(st) => {
          match res {
            // A non-probe call admitted while Closed only counts while the
            // breaker is still Closed: a slow call finishing after concurrent
            // calls tripped it must neither close nor re-open the breaker.
            Some(@Concurrent.Outcome::Success(_)) =>
              if is_probe {
                st.state = Closed
                st.consecutive_failures = 0
                st.consecutive_openings = 0
              } else if st.state is Closed {
                st.consecutive_failures = 0
              }
            Some(@Concurrent.Outcome::Failure(_))
            | Some(@Concurrent.Outcome::FailureWithCleanup(_, _))
            | Some(@Concurrent.Outcome::Defect(_)) =>
              if is_probe {
                st.consecutive_openings = st.consecutive_openings + 1
                let dur = self.compute_open_duration(st.consecutive_openings)
                st.state = Open((self.clock.now_ms)() + dur)
              } else if st.state is Closed {
                st.consecutive_failures = st.consecutive_failures + 1
                if st.consecutive_failures >= self.max_failures {
                  st.consecutive_openings = st.consecutive_openings + 1
                  let dur = self.compute_open_duration(st.consecutive_openings)
                  st.state = Open((self.clock.now_ms)() + dur)
                }
              }
            _ =>
              // Cancelled / Interrupted: release probe slot without tripping.
              if is_probe {
                match st.state {
                  HalfOpen(active) =>
                    st.state = HalfOpen(if active > 0 { active - 1 } else { 0 })
                  _ => ()
                }
              }
          }
          ignore(
            self.store.set(self.key, PersistedCircuitBreaker::encode_state(st)),
          )
        }
        _ => ()
      }
    }) catch {
      _ => ()
    }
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
