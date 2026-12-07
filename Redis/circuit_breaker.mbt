/// - **Overlay**: raii-async — Redis-backed circuit-breaker store using Effect 4.2.0 Lua scripts.

///|
/// Marker type for Redis circuit-breaker store layers (Effect
/// `CircuitBreaker.layerStoreRedis`).
pub(all) struct CircuitBreakerRedis {}

///|
/// Permit returned by `CircuitBreakerRedisStore::admit` (Effect `Admission`).
#derive(Eq, @debug.Debug)
pub(all) struct CircuitBreakerAdmission {
  generation : String
  probe : Bool
  consecutive_openings : Int32
  /// Whether this admission moved the circuit from Open to HalfOpen.
  moved_to_half_open : Bool
}

///|
/// Snapshot returned by `CircuitBreakerRedisStore::state`.
#derive(Eq, @debug.Debug)
pub(all) enum CircuitBreakerStoreState {
  Closed
  Open(retry_after_ms~ : Int64, consecutive_openings~ : Int32)
  HalfOpen(probing~ : Bool, consecutive_openings~ : Int32)
}

///|
/// Transition returned by `CircuitBreakerRedisStore::record`, when any.
#derive(Eq, @debug.Debug)
pub(all) enum CircuitBreakerStoreTransition {
  None
  ClosedToOpen(consecutive_openings~ : Int32)
  HalfOpenToOpen(consecutive_openings~ : Int32)
  HalfOpenToClosed
}

///|
/// Redis-backed circuit-breaker store (Effect `CircuitBreakerStore` Redis layer).
pub struct CircuitBreakerRedisStore {
  priv redis : Redis
  priv prefix : String
  priv lease_ms : Int64
  priv idle_ms : Int64
}

///|
let circuit_breaker_redis_tag : @Layer.ServiceTag[CircuitBreakerRedisStore] = @Layer.ServiceTag::new(
  "opraying/concurrent/Redis/CircuitBreakerRedisStore",
)

///|
pub fn CircuitBreakerRedisStore::tag() -> @Layer.ServiceTag[
  CircuitBreakerRedisStore,
] {
  circuit_breaker_redis_tag
}

///|
let cb_admit_script : RedisScript = redis_script(lua_cb_admit(), number_of_keys=1)

///|
let cb_record_script : RedisScript = redis_script(lua_cb_record(), number_of_keys=1)

///|
let cb_state_script : RedisScript = redis_script(lua_cb_state(), number_of_keys=1)

///|
let cb_renew_script : RedisScript = redis_script(lua_cb_renew(), number_of_keys=1)

///|
fn[D : @Concurrent.ToDuration] duration_ms_positive(d : D) -> Int64 {
  let ms = duration_to_ms_ceil(d.to_duration())
  if ms < 1L {
    1L
  } else {
    ms
  }
}

///|
/// Create a Redis-backed circuit-breaker store. Defaults match Effect:
/// prefix `circuitbreaker:`, probe lease 10 seconds, idle TTL one hour.
pub fn CircuitBreakerRedis::make_store_redis(
  redis : Redis,
  prefix~ : String = "circuitbreaker:",
  probe_lease? : @Concurrent.Duration,
  idle_time_to_live? : @Concurrent.Duration,
) -> CircuitBreakerRedisStore {
  {
    redis,
    prefix,
    lease_ms: duration_ms_positive(
      probe_lease.unwrap_or(@Concurrent.Duration::seconds(10L)),
    ),
    idle_ms: duration_ms_positive(
      idle_time_to_live.unwrap_or(@Concurrent.Duration::seconds(3600L)),
    ),
  }
}

///|
fn CircuitBreakerRedisStore::redis_key(
  self : CircuitBreakerRedisStore,
  key : String,
) -> String {
  self.prefix + key
}

///|
fn outcome_tag(outcome : @Resilience.BreakerOutcome) -> String {
  match outcome {
    RecordSuccess => "Success"
    RecordIgnored => "Ignored"
    RecordFailure(_) => "Failure"
  }
}

///|
fn trip_policy_args(policy : @Resilience.BreakerTripPolicy) -> Array[String] {
  match policy {
    Consecutive(n) => ["Consecutive", n.to_string(), "0", "0"]
    FailureRate(threshold~, size~, minimum_calls~) =>
      ["Rate", threshold.to_string(), minimum_calls.to_string(), size.to_string()]
  }
}

///|
/// Admit a call through the circuit (Effect `CircuitBreakerStore.admit`).
/// `open` and `halfopen` replies fail with `RedisError::Command`.
pub async fn CircuitBreakerRedisStore::admit(
  self : CircuitBreakerRedisStore,
  key : String,
) -> @Concurrent.Outcome[CircuitBreakerAdmission, RedisError] noraise {
  let rkey = self.redis_key(key)
  match
    self.redis.eval(
      cb_admit_script,
      keys=[rkey],
      args=[self.lease_ms.to_string(), self.idle_ms.to_string()],
    ) {
    Success(v) => {
      let items = redis_array(v)
      if items.is_empty() {
        return Failure(redis_protocol_error("admit returned an empty reply"))
      }
      match redis_value_text(items[0]).unwrap_or("") {
        "open" => {
          let remain = if items.length() > 1 {
            redis_value_int(items[1]).unwrap_or(0L)
          } else {
            0L
          }
          Failure(
            redis_command_error("CircuitOpen retry_after_ms=\{remain}"),
          )
        }
        "halfopen" => Failure(redis_command_error("CircuitHalfOpen"))
        "ok" => {
          if items.length() < 5 {
            return Failure(redis_protocol_error("admit ok reply is short"))
          }
          let generation = redis_value_text(items[1]).unwrap_or("0")
          let probe = redis_value_int(items[2]).unwrap_or(0L) == 1L
          let openings = redis_value_int(items[3]).unwrap_or(0L).to_int()
          let moved = redis_value_int(items[4]).unwrap_or(0L) == 1L
          Success(
            {
              generation,
              probe,
              consecutive_openings: openings,
              moved_to_half_open: moved,
            },
          )
        }
        other =>
          Failure(redis_protocol_error("admit returned unexpected tag \{other}"))
      }
    }
    other => other.map(_ => {
      generation: "0",
      probe: false,
      consecutive_openings: 0,
      moved_to_half_open: false,
    })
  }
}

///|
/// Record an outcome (Effect `CircuitBreakerStore.record`).
pub async fn CircuitBreakerRedisStore::record(
  self : CircuitBreakerRedisStore,
  key~ : String,
  generation~ : String,
  outcome~ : @Resilience.BreakerOutcome,
  trip_policy~ : @Resilience.BreakerTripPolicy,
  open_for~ : @Concurrent.Duration,
) -> @Concurrent.Outcome[CircuitBreakerStoreTransition, RedisError] noraise {
  let rkey = self.redis_key(key)
  let args : Array[String] = [generation, outcome_tag(outcome)]
  for a in trip_policy_args(trip_policy) {
    args.push(a)
  }
  args.push(duration_ms_positive(open_for).to_string())
  args.push(self.idle_ms.to_string())
  match self.redis.eval(cb_record_script, keys=[rkey], args=args[:]) {
    Success(v) => {
      let items = redis_array(v)
      if items.is_empty() {
        return Success(None)
      }
      let openings = if items.length() > 1 {
        redis_value_int(items[1]).unwrap_or(0L).to_int()
      } else {
        0
      }
      Success(
        match redis_value_text(items[0]).unwrap_or("none") {
          "closed-open" => ClosedToOpen(consecutive_openings=openings)
          "halfopen-open" => HalfOpenToOpen(consecutive_openings=openings)
          "halfopen-closed" => HalfOpenToClosed
          _ => None
        },
      )
    }
    other => other.map(_ => None)
  }
}

///|
/// Read the circuit state (Effect `CircuitBreakerStore.state`).
pub async fn CircuitBreakerRedisStore::state(
  self : CircuitBreakerRedisStore,
  key : String,
) -> @Concurrent.Outcome[CircuitBreakerStoreState, RedisError] noraise {
  match self.redis.eval(cb_state_script, keys=[self.redis_key(key)], args=[]) {
    Success(v) => {
      let items = redis_array(v)
      if items.is_empty() {
        return Success(Closed)
      }
      let remaining = if items.length() > 1 {
        redis_value_int(items[1]).unwrap_or(0L)
      } else {
        0L
      }
      let openings = if items.length() > 2 {
        redis_value_int(items[2]).unwrap_or(0L).to_int()
      } else {
        0
      }
      let probing = if items.length() > 3 {
        redis_value_int(items[3]).unwrap_or(0L) == 1L
      } else {
        false
      }
      Success(
        match redis_value_text(items[0]).unwrap_or("Closed") {
          "Open" =>
            Open(
              retry_after_ms=if remaining < 0L { 0L } else { remaining },
              consecutive_openings=openings,
            )
          "HalfOpen" =>
            HalfOpen(probing~, consecutive_openings=openings)
          _ => Closed
        },
      )
    }
    other => other.map(_ => Closed)
  }
}

///|
/// Renew a probe lease (Effect renew script). Returns whether the lease was
/// extended.
pub async fn CircuitBreakerRedisStore::renew(
  self : CircuitBreakerRedisStore,
  key~ : String,
  generation~ : String,
) -> @Concurrent.Outcome[Bool, RedisError] noraise {
  match
    self.redis.eval(
      cb_renew_script,
      keys=[self.redis_key(key)],
      args=[
        generation,
        self.lease_ms.to_string(),
        self.idle_ms.to_string(),
      ],
    ) {
    Success(v) => Success(redis_value_int(v).unwrap_or(0L) == 1L)
    other => other.map(_ => false)
  }
}

///|
/// Provide a Redis-backed `CircuitBreakerRedisStore` (Effect `layerStoreRedis`).
pub fn CircuitBreakerRedis::layer_store_redis(
  prefix~ : String = "circuitbreaker:",
  probe_lease? : @Concurrent.Duration,
  idle_time_to_live? : @Concurrent.Duration,
  tag? : @Layer.ServiceTag[CircuitBreakerRedisStore],
) -> @Layer.Layer[RedisError] {
  let resolved = tag.unwrap_or(circuit_breaker_redis_tag)
  @Layer.Layer::sync_outcome(resolved, ctx => {
    match ctx.get(Redis::tag()) {
      Some(redis) =>
        Success(
          CircuitBreakerRedis::make_store_redis(
            redis,
            prefix~,
            probe_lease?,
            idle_time_to_live?,
          ),
        )
      None => Failure(Connection("Redis service not found in Context"))
    }
  })
}

///|
/// `layer_store_redis` with a configurable prefix (Effect `layerStoreRedisConfig`).
pub fn CircuitBreakerRedis::layer_store_redis_config(
  prefix : @Config.Config[String],
  config_provider? : @Config.ConfigProvider,
  probe_lease? : @Concurrent.Duration,
  idle_time_to_live? : @Concurrent.Duration,
  tag? : @Layer.ServiceTag[CircuitBreakerRedisStore],
) -> @Layer.Layer[RedisError] {
  let resolved = tag.unwrap_or(circuit_breaker_redis_tag)
  @Layer.Layer::from_context((input, _scope) => {
    let provider = match config_provider {
      Some(p) => p
      None =>
        match input.get(@Layer.config_provider_tag) {
          Some(p) => p
          None => @Config.ConfigProvider::from_env()
        }
    }
    let pre = match prefix.load(provider) {
      Ok(s) => s
      Err(e) => return Failure(redis_config_error(@debug.to_string(e)))
    }
    match input.get(Redis::tag()) {
      Some(redis) =>
        Success(
          @Layer.Context::make(
            resolved,
            CircuitBreakerRedis::make_store_redis(
              redis,
              prefix=pre,
              probe_lease?,
              idle_time_to_live?,
            ),
          ),
        )
      None => Failure(Connection("Redis service not found in Context"))
    }
  })
}
