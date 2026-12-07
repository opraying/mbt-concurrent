/// - **Overlay**: raii-async — Redis-backed rate-limiter store using Effect 4.2.0 Lua scripts.

///|
/// Marker type for Redis rate-limiter store constructors (Effect
/// `RateLimiter.makeStoreRedis` / `layerStoreRedis`).
pub(all) struct RateLimiterRedis {}

///|
/// Marker type for Redis `ResultPersistence` layers.
pub(all) struct ResultPersistenceRedis {}

///|
/// Redis-backed `RateLimiterStore` (Effect `makeStoreRedis`).
pub struct RateLimiterRedisStore {
  priv redis : Redis
  priv prefix : String
  priv clock : @Concurrent.Clock
}

///|
let rate_limiter_redis_tag : @Layer.ServiceTag[RateLimiterRedisStore] = @Layer.ServiceTag::new(
  "opraying/concurrent/Redis/RateLimiterRedisStore",
)

///|
pub fn RateLimiterRedisStore::tag() -> @Layer.ServiceTag[RateLimiterRedisStore] {
  rate_limiter_redis_tag
}

///|
let rate_fixed_script : RedisScript = redis_script(
  lua_rate_fixed_window(),
  number_of_keys=1,
)

///|
let rate_token_script : RedisScript = redis_script(
  lua_rate_token_bucket(),
  number_of_keys=2,
)

///|
let rate_adaptive_consume_script : RedisScript = redis_script(
  lua_rate_adaptive_consume(),
  number_of_keys=1,
)

///|
let rate_adaptive_feedback_script : RedisScript = redis_script(
  lua_rate_adaptive_feedback(),
  number_of_keys=1,
)

///|
const ADAPTIVE_TTL_GRACE_MS : Int64 = 60000L

///|
const ADAPTIVE_MAX_WINDOW_MS : Int64 = 3600000L

///|
fn default_store_clock() -> @Concurrent.Clock {
  { now_ms: () => @async.now(), advance_ms: _ => (), }
}

///|
fn duration_to_ms_ceil(d : @Concurrent.Duration) -> Int64 {
  let ms = d.to_millis_f64()
  if ms.is_nan() || ms <= 0.0 {
    1L
  } else {
    ms.ceil().to_int64()
  }
}

///|
/// Create a Redis-backed rate-limiter store (Effect `RateLimiter.makeStoreRedis`).
pub fn RateLimiterRedis::make_store_redis(
  redis : Redis,
  prefix~ : String = "ratelimiter:",
  clock~ : @Concurrent.Clock? = None,
) -> RateLimiterRedisStore {
  {
    redis,
    prefix,
    clock: clock.unwrap_or(default_store_clock()),
  }
}

///|
fn RateLimiterRedisStore::redis_key(self : RateLimiterRedisStore, key : String) -> String {
  self.prefix + escape_key_segment(key)
}

///|
fn parse_pair(value : RedisValue) -> (Double, Double) raise RedisError {
  let items = redis_array(value)
  if items.length() < 2 {
    raise redis_protocol_error("rate limiter script returned an unexpected reply")
  }
  let a = redis_value_float(items[0]).unwrap_or(0.0)
  let b = redis_value_float(items[1]).unwrap_or(0.0)
  (a, b)
}

///|
/// Effect `RateLimiterStore.fixedWindow`.
pub async fn RateLimiterRedisStore::fixed_window(
  self : RateLimiterRedisStore,
  key~ : String,
  tokens~ : Double,
  refill_rate~ : @Concurrent.Duration,
  limit? : Double,
) -> @Concurrent.Outcome[(Double, Int64), RedisError] noraise {
  let rkey = self.redis_key(key)
  let refill = duration_to_ms_ceil(refill_rate).to_double()
  let args : Array[String] = [tokens.to_string(), refill.to_string()]
  match limit {
    Some(n) => args.push(n.to_string())
    None => args.push("")
  }
  match self.redis.eval(rate_fixed_script, keys=[rkey], args=args[:]) {
    Success(v) =>
      (try {
        let (count, ttl) = parse_pair(v)
        Success((count, ttl.to_int64()))
      } catch {
        e => Failure(e)
      })
    other => other.map(_ => (0.0, 0L))
  }
}

///|
/// Effect `RateLimiterStore.tokenBucket`.
pub async fn RateLimiterRedisStore::token_bucket(
  self : RateLimiterRedisStore,
  key~ : String,
  tokens~ : Double,
  limit~ : Double,
  refill_rate~ : @Concurrent.Duration,
  allow_overflow~ : Bool,
) -> @Concurrent.Outcome[(Double, Double), RedisError] noraise {
  let rkey = self.redis_key(key)
  let refill = duration_to_ms_ceil(refill_rate).to_double()
  let now = self.clock.now_ms().to_double()
  let overflow = if allow_overflow { "1" } else { "0" }
  match
    self.redis.eval(
      rate_token_script,
      keys=[rkey, rkey + ":refill"],
      args=[
        tokens.to_string(),
        refill.to_string(),
        limit.to_string(),
        now.to_string(),
        overflow,
      ],
    ) {
    Success(v) =>
      (try {
        Success(parse_pair(v))
      } catch {
        e => Failure(e)
      })
    other => other.map(_ => (0.0, 0.0))
  }
}

///|
fn parse_adaptive_phase(s : String) -> @Resilience.RateLimitAdaptivePhase {
  match s {
    "cooldown" => Cooldown
    "learning" => Learning
    "learned" => Learned
    _ => Inactive
  }
}

///|
/// Effect `RateLimiterStore.adaptiveConsume`.
pub async fn RateLimiterRedisStore::adaptive_consume(
  self : RateLimiterRedisStore,
  key~ : String,
  tokens~ : Double,
  fallback_window~ : @Concurrent.Duration,
) -> @Concurrent.Outcome[@Resilience.RateLimitAdaptiveResult, RedisError] noraise {
  let rkey = self.redis_key(key) + ":adaptive"
  match
    self.redis.eval(
      rate_adaptive_consume_script,
      keys=[rkey],
      args=[
        tokens.to_string(),
        duration_to_ms_ceil(fallback_window).to_string(),
        ADAPTIVE_TTL_GRACE_MS.to_string(),
      ],
    ) {
    Success(v) => {
      let items = redis_array(v)
      if items.length() < 3 {
        return Failure(
          redis_protocol_error("adaptiveConsume returned an unexpected reply"),
        )
      }
      let delay_ms = redis_value_float(items[0]).unwrap_or(0.0)
      let epoch = redis_value_int(items[1]).unwrap_or(0L).to_int()
      let phase = parse_adaptive_phase(redis_value_text(items[2]).unwrap_or(""))
      let delay = if delay_ms <= 0.0 {
        @Concurrent.Duration::zero()
      } else {
        @Concurrent.Duration::millis(delay_ms.ceil().to_int64())
      }
      Success({ delay, epoch, phase, })
    }
    other => other.map(_ => { delay: @Concurrent.Duration::zero(), epoch: 0, phase: Inactive, })
  }
}

///|
fn clamp_adaptive_window(ms : Int64) -> Int64 {
  if ms <= 0L {
    1L
  } else if ms > ADAPTIVE_MAX_WINDOW_MS {
    ADAPTIVE_MAX_WINDOW_MS
  } else {
    ms
  }
}

///|
/// Effect `RateLimiterStore.adaptiveFeedback`. Only a `429` with `retry_after`
/// records feedback.
pub async fn RateLimiterRedisStore::adaptive_feedback(
  self : RateLimiterRedisStore,
  key~ : String,
  epoch~ : Int32,
  tokens~ : Double,
  status~ : Int32,
  retry_after? : @Concurrent.Duration,
) -> @Concurrent.Outcome[Unit, RedisError] noraise {
  guard status == 429 && retry_after is Some(after) else { return Success(()) }
  let retry_ms = clamp_adaptive_window(duration_to_ms_ceil(after))
  let rkey = self.redis_key(key) + ":adaptive"
  other_unit(
    self.redis.eval(
      rate_adaptive_feedback_script,
      keys=[rkey],
      args=[
        epoch.to_string(),
        tokens.to_string(),
        retry_ms.to_string(),
        ADAPTIVE_TTL_GRACE_MS.to_string(),
        ADAPTIVE_MAX_WINDOW_MS.to_string(),
      ],
    ),
  )
}

///|
/// Provide a Redis-backed `RateLimiterRedisStore` (Effect `layerStoreRedis`).
pub fn RateLimiterRedis::layer_store_redis(
  prefix~ : String = "ratelimiter:",
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[RateLimiterRedisStore],
) -> @Layer.Layer[RedisError] {
  let resolved = tag.unwrap_or(rate_limiter_redis_tag)
  @Layer.Layer::sync_outcome(resolved, ctx => {
    match ctx.get(Redis::tag()) {
      Some(redis) =>
        Success(RateLimiterRedis::make_store_redis(redis, prefix~, clock~))
      None => Failure(Connection("Redis service not found in Context"))
    }
  })
}

///|
/// `layer_store_redis` with a configurable prefix (Effect `layerStoreRedisConfig`).
pub fn RateLimiterRedis::layer_store_redis_config(
  prefix : @Config.Config[String],
  config_provider? : @Config.ConfigProvider,
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[RateLimiterRedisStore],
) -> @Layer.Layer[RedisError] {
  let resolved = tag.unwrap_or(rate_limiter_redis_tag)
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
            RateLimiterRedis::make_store_redis(redis, prefix=pre, clock~),
          ),
        )
      None => Failure(Connection("Redis service not found in Context"))
    }
  })
}
