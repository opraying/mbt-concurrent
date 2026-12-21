/// - **Overlay**: builder-values — Effect 4.2.0 Redis Lua scripts used by Persistence stores, plus a CAS helper for KeyValueStore.

///|
/// Compare-and-set used by the Redis KeyValueStore.
pub fn lua_cas() -> String {
  let s =
    #|local cur = redis.call("GET", KEYS[1])
    #|local has_cur = cur ~= false
    #|local has_expected = ARGV[1] == "1"
    #|if has_cur ~= has_expected then
    #|  return 0
    #|end
    #|if has_expected and cur ~= ARGV[2] then
    #|  return 0
    #|end
    #|if ARGV[3] == "1" then
    #|  redis.call("SET", KEYS[1], ARGV[4])
    #|else
    #|  redis.call("DEL", KEYS[1])
    #|end
    #|return 1
  s
}

///|
/// Effect RateLimiter fixedWindow Lua script.
fn lua_rate_fixed_window() -> String {
  let s =
    #|local key = KEYS[1]
    #|local tokens = tonumber(ARGV[1])
    #|local refillms = tonumber(ARGV[2])
    #|local limit = tonumber(ARGV[3])
    #|local current = tonumber(redis.call("GET", key))
    #|
    #|if not current then
    #|  -- A capped window opens on its first positive admission and lasts the full window.
    #|  if limit and (tokens > limit or tokens <= 0) then
    #|    return { string.format("%.17g", tokens), 0 }
    #|  end
    #|  local nextpttl = math.max(1, math.ceil(refillms * (limit or tokens)))
    #|  redis.call("SET", key, tokens, "PX", nextpttl)
    #|  return { string.format("%.17g", tokens), nextpttl }
    #|end
    #|
    #|local currentpttl = tonumber(redis.call("PTTL", key) or "0")
    #|local next = current + tokens
    #|if limit and next > limit then
    #|  return { string.format("%.17g", next), currentpttl }
    #|end
    #|
    #|-- A capped window keeps its expiry (PX rather than KEEPTTL, which needs Redis 6.0).
    #|local nextpttl = math.max(1, limit and currentpttl or math.ceil(currentpttl + (refillms * tokens)))
    #|redis.call("SET", key, next, "PX", nextpttl)
    #|-- Use 17 significant digits to round-trip fractional token counts.
    #|return { string.format("%.17g", next), nextpttl }
  s
}

///|
/// Effect RateLimiter tokenBucket Lua script.
fn lua_rate_token_bucket() -> String {
  let s =
    #|local key = KEYS[1]
    #|local last_refill_key = KEYS[2]
    #|local tokens = tonumber(ARGV[1])
    #|local refill_ms = tonumber(ARGV[2])
    #|local limit = tonumber(ARGV[3])
    #|local now = tonumber(ARGV[4])
    #|local overflow = ARGV[5] == "1"
    #|local current = tonumber(redis.call("GET", key))
    #|local last_refill = tonumber(redis.call("GET", last_refill_key))
    #|
    #|if not current then current = limit end
    #|if not last_refill then last_refill = now end
    #|
    #|local elapsed = now - last_refill
    #|local refill_amount = math.floor(elapsed / refill_ms)
    #|if refill_amount > 0 then
    #|  current = math.min(current + refill_amount, limit)
    #|  last_refill = last_refill + (refill_amount * refill_ms)
    #|end
    #|if current >= limit then
    #|  last_refill = now
    #|end
    #|
    #|local next = current - tokens
    #|local stored = current
    #|if next >= 0 or overflow then
    #|  stored = next
    #|end
    #|
    #|elapsed = math.max(0, now - last_refill)
    #|local ttl = math.ceil(math.ceil(limit - stored) * refill_ms - elapsed)
    #|if ttl < 1 then ttl = 1 end
    #|redis.call("SET", key, stored, "PX", ttl)
    #|redis.call("SET", last_refill_key, last_refill, "PX", ttl)
    #|-- Use 17 significant digits to round-trip both numbers.
    #|return { string.format("%.17g", next), string.format("%.17g", elapsed) }
  s
}

///|
/// Effect RateLimiter adaptiveConsume Lua script.
fn lua_rate_adaptive_consume() -> String {
  let s =
    #|local key = KEYS[1]
    #|local tokens = tonumber(ARGV[1])
    #|local fallback_window_ms = tonumber(ARGV[2])
    #|local ttl_grace_ms = tonumber(ARGV[3])
    #|
    #|local time = redis.call("TIME")
    #|local now = (tonumber(time[1]) * 1000) + math.floor(tonumber(time[2]) / 1000)
    #|
    #|local phase = redis.call("HGET", key, "phase")
    #|if not phase then
    #|  return { 0, 0, "inactive" }
    #|end
    #|
    #|local epoch = tonumber(redis.call("HGET", key, "epoch") or "0")
    #|
    #|if phase == "cooldown" then
    #|  local cooldown_until = tonumber(redis.call("HGET", key, "cooldownUntil") or "0")
    #|  if cooldown_until > now then
    #|    return { math.ceil(cooldown_until - now), epoch, "cooldown" }
    #|  end
    #|
    #|  epoch = epoch + 1
    #|  redis.call(
    #|    "HSET",
    #|    key,
    #|    "phase",
    #|    "learning",
    #|    "epoch",
    #|    epoch,
    #|    "cooldownUntil",
    #|    0,
    #|    "learningStartedAt",
    #|    now,
    #|    "observedTokens",
    #|    tokens,
    #|    "learnedLimit",
    #|    0,
    #|    "learnedWindowMillis",
    #|    0
    #|  )
    #|  redis.call("PEXPIRE", key, math.max(1, math.ceil(fallback_window_ms + ttl_grace_ms)))
    #|  return { 0, epoch, "learning" }
    #|end
    #|
    #|if phase == "learning" then
    #|  local observed_tokens = tonumber(redis.call("HGET", key, "observedTokens") or "0") + tokens
    #|  redis.call("HSET", key, "observedTokens", observed_tokens)
    #|  return { 0, epoch, "learning" }
    #|end
    #|
    #|if phase == "learned" then
    #|  local cooldown_until = tonumber(redis.call("HGET", key, "cooldownUntil") or "0")
    #|  local observed_tokens = tonumber(redis.call("HGET", key, "observedTokens") or "0")
    #|  local learned_limit = tonumber(redis.call("HGET", key, "learnedLimit") or "0")
    #|  local learned_window_ms = tonumber(redis.call("HGET", key, "learnedWindowMillis") or "0")
    #|  local refill_rate_ms = learned_window_ms / learned_limit
    #|
    #|  if cooldown_until <= now then
    #|    observed_tokens = 0
    #|    cooldown_until = now
    #|  end
    #|
    #|  observed_tokens = observed_tokens + tokens
    #|  cooldown_until = cooldown_until + (refill_rate_ms * tokens)
    #|
    #|  local ttl = cooldown_until - now
    #|  local ttl_total = observed_tokens * refill_rate_ms
    #|  local elapsed = ttl_total - ttl
    #|  local window_number = math.floor((observed_tokens - 1) / learned_limit)
    #|  local remaining = (window_number * learned_window_ms) - elapsed
    #|
    #|  redis.call("HSET", key, "observedTokens", observed_tokens, "cooldownUntil", cooldown_until)
    #|
    #|  if remaining <= 0 then
    #|    return { 0, epoch, "learned" }
    #|  end
    #|  return { math.ceil(remaining), epoch, "learned" }
    #|end
    #|
    #|return { 0, epoch, phase }
  s
}

///|
/// Effect RateLimiter adaptiveFeedback Lua script.
fn lua_rate_adaptive_feedback() -> String {
  let s =
    #|local key = KEYS[1]
    #|local feedback_epoch = tonumber(ARGV[1])
    #|local tokens = tonumber(ARGV[2])
    #|local retry_after_ms = tonumber(ARGV[3])
    #|local ttl_grace_ms = tonumber(ARGV[4])
    #|local max_window_ms = tonumber(ARGV[5])
    #|
    #|if retry_after_ms <= 0 then
    #|  retry_after_ms = 1
    #|end
    #|if retry_after_ms > max_window_ms then
    #|  retry_after_ms = max_window_ms
    #|end
    #|
    #|local time = redis.call("TIME")
    #|local now = (tonumber(time[1]) * 1000) + math.floor(tonumber(time[2]) / 1000)
    #|local cooldown_until = now + retry_after_ms
    #|
    #|local phase = redis.call("HGET", key, "phase")
    #|if not phase then
    #|  if feedback_epoch ~= 0 then
    #|    return 0
    #|  end
    #|  redis.call(
    #|    "HSET",
    #|    key,
    #|    "phase",
    #|    "cooldown",
    #|    "epoch",
    #|    0,
    #|    "cooldownUntil",
    #|    cooldown_until,
    #|    "learningStartedAt",
    #|    0,
    #|    "observedTokens",
    #|    0,
    #|    "learnedLimit",
    #|    0,
    #|    "learnedWindowMillis",
    #|    0
    #|  )
    #|  redis.call("PEXPIRE", key, math.max(1, math.ceil(retry_after_ms + ttl_grace_ms)))
    #|  return 1
    #|end
    #|
    #|local epoch = tonumber(redis.call("HGET", key, "epoch") or "0")
    #|if epoch ~= feedback_epoch then
    #|  return 0
    #|end
    #|
    #|if phase == "cooldown" then
    #|  local current_cooldown_until = tonumber(redis.call("HGET", key, "cooldownUntil") or "0")
    #|  if current_cooldown_until > cooldown_until then
    #|    cooldown_until = current_cooldown_until
    #|  end
    #|  redis.call("HSET", key, "cooldownUntil", cooldown_until)
    #|  redis.call("PEXPIRE", key, math.max(1, math.ceil((cooldown_until - now) + ttl_grace_ms)))
    #|  return 1
    #|end
    #|
    #|if phase == "learning" then
    #|  local observed_tokens = tonumber(redis.call("HGET", key, "observedTokens") or "0")
    #|  local accepted_tokens = observed_tokens - tokens
    #|  if accepted_tokens <= 0 then
    #|    redis.call(
    #|      "HSET",
    #|      key,
    #|      "phase",
    #|      "cooldown",
    #|      "cooldownUntil",
    #|      cooldown_until,
    #|      "learningStartedAt",
    #|      0,
    #|      "observedTokens",
    #|      0,
    #|      "learnedLimit",
    #|      0,
    #|      "learnedWindowMillis",
    #|      0
    #|    )
    #|    redis.call("PEXPIRE", key, math.max(1, math.ceil(retry_after_ms + ttl_grace_ms)))
    #|    return 1
    #|  end
    #|
    #|  local learning_started_at = tonumber(redis.call("HGET", key, "learningStartedAt") or now)
    #|  local learned_window_ms = (now - learning_started_at) + retry_after_ms
    #|  if learned_window_ms <= 0 then
    #|    learned_window_ms = 1
    #|  end
    #|  if learned_window_ms > max_window_ms then
    #|    learned_window_ms = max_window_ms
    #|  end
    #|  local next_epoch = epoch + 1
    #|  redis.call(
    #|    "HSET",
    #|    key,
    #|    "phase",
    #|    "learned",
    #|    "epoch",
    #|    next_epoch,
    #|    "cooldownUntil",
    #|    learning_started_at + learned_window_ms,
    #|    "observedTokens",
    #|    accepted_tokens,
    #|    "learnedLimit",
    #|    accepted_tokens,
    #|    "learnedWindowMillis",
    #|    learned_window_ms
    #|  )
    #|  redis.call("PEXPIRE", key, math.max(1, math.ceil(learned_window_ms + ttl_grace_ms)))
    #|  return 1
    #|end
    #|
    #|if phase == "learned" then
    #|  redis.call(
    #|    "HSET",
    #|    key,
    #|    "phase",
    #|    "cooldown",
    #|    "cooldownUntil",
    #|    cooldown_until,
    #|    "learningStartedAt",
    #|    0,
    #|    "observedTokens",
    #|    0,
    #|    "learnedLimit",
    #|    0,
    #|    "learnedWindowMillis",
    #|    0
    #|  )
    #|  redis.call("PEXPIRE", key, math.max(1, math.ceil(retry_after_ms + ttl_grace_ms)))
    #|  return 1
    #|end
    #|
    #|return 0
  s
}

///|
/// Effect CircuitBreaker admit Lua script.
fn lua_cb_admit() -> String {
  let s =
    #|local maxValue = 1125899906842624
    #|local function bounded(value, min)
    #|  local n = tonumber(value)
    #|  if n == nil or n ~= n or n < min or n > maxValue then return nil end
    #|  return n
    #|end
    #|local function positive(value) return bounded(value, 1) end
    #|local function nonNegative(value) return bounded(value, 0) end
    #|local function int(n) return string.format("%.0f", n) end
    #|local time = redis.call("TIME")
    #|local nowMicros = tonumber(time[1]) * 1000000 + tonumber(time[2])
    #|local now = math.floor(nowMicros / 1000)
    #|local function nextGeneration(current)
    #|  return int(math.max((tonumber(current) or 0) + 1, nowMicros))
    #|end
    #|
    #|local key = KEYS[1]
    #|local lease = positive(ARGV[1])
    #|local idle = positive(ARGV[2])
    #|if not lease or not idle then
    #|  return redis.error_reply("CircuitBreaker admit: invalid arguments")
    #|end
    #|
    #|local fields = redis.call("HMGET", key, "state", "generation", "openUntil", "openings", "leaseUntil", "resetAt")
    #|local state = fields[1]
    #|local generation = fields[2]
    #|local openings = tonumber(fields[4]) or 0
    #|
    #|if not state then
    #|  generation = nextGeneration(0)
    #|  redis.call("HSET", key, "state", "Closed", "generation", generation)
    #|  redis.call("PEXPIRE", key, int(idle))
    #|  return { "ok", generation, 0, 0, 0 }
    #|end
    #|
    #|if state == "Closed" then
    #|  -- A call admitted before this reset can still trip the circuit. It opens
    #|  -- with the openFor it computed from its older count, and the stored count
    #|  -- restarts at 1.
    #|  if openings > 0 and now >= (tonumber(fields[6]) or 0) then
    #|    openings = 0
    #|    redis.call("HSET", key, "openings", 0)
    #|  end
    #|  redis.call("PEXPIRE", key, int(idle))
    #|  return { "ok", generation, 0, openings, 0 }
    #|end
    #|
    #|local moved = 0
    #|if state == "Open" then
    #|  local openUntil = tonumber(fields[3]) or 0
    #|  if now < openUntil then
    #|    return { "open", openUntil - now }
    #|  end
    #|  moved = 1
    #|elseif (tonumber(fields[5]) or 0) > now then
    #|  return { "halfopen" }
    #|end
    #|
    #|-- Every probe admission, including a takeover of a lapsed lease, starts a
    #|-- new generation.
    #|generation = nextGeneration(generation)
    #|redis.call("HSET", key, "state", "HalfOpen", "generation", generation, "leaseUntil", int(now + lease))
    #|redis.call("PEXPIRE", key, int(lease + idle))
    #|return { "ok", generation, 1, openings, moved }
  s
}

///|
/// Effect CircuitBreaker record Lua script.
fn lua_cb_record() -> String {
  let s =
    #|local maxValue = 1125899906842624
    #|local function bounded(value, min)
    #|  local n = tonumber(value)
    #|  if n == nil or n ~= n or n < min or n > maxValue then return nil end
    #|  return n
    #|end
    #|local function positive(value) return bounded(value, 1) end
    #|local function nonNegative(value) return bounded(value, 0) end
    #|local function int(n) return string.format("%.0f", n) end
    #|local time = redis.call("TIME")
    #|local nowMicros = tonumber(time[1]) * 1000000 + tonumber(time[2])
    #|local now = math.floor(nowMicros / 1000)
    #|local function nextGeneration(current)
    #|  return int(math.max((tonumber(current) or 0) + 1, nowMicros))
    #|end
    #|
    #|local key = KEYS[1]
    #|local expected = ARGV[1]
    #|local outcome = ARGV[2]
    #|local policy = ARGV[3]
    #|local openFor = nonNegative(ARGV[7])
    #|local idle = positive(ARGV[8])
    #|local valid = openFor ~= nil and idle ~= nil and
    #|  (outcome == "Success" or outcome == "Failure" or outcome == "Ignored")
    #|local failuresNeeded, threshold, minimumCalls, size
    #|if policy == "Consecutive" then
    #|  failuresNeeded = positive(ARGV[4])
    #|  valid = valid and failuresNeeded ~= nil
    #|elseif policy == "Rate" then
    #|  threshold = nonNegative(ARGV[4])
    #|  minimumCalls = positive(ARGV[5])
    #|  size = positive(ARGV[6])
    #|  valid = valid and threshold ~= nil and threshold <= 1 and minimumCalls ~= nil and size ~= nil and
    #|    minimumCalls <= size
    #|else
    #|  valid = false
    #|end
    #|if not valid then
    #|  return redis.error_reply("CircuitBreaker record: invalid arguments")
    #|end
    #|
    #|local fields = redis.call("HMGET", key, "state", "generation", "streak", "ring", "failures", "openings", "lastOpenFor")
    #|local state = fields[1]
    #|if not state or fields[2] ~= expected then
    #|  return { "none", 0 }
    #|end
    #|local openings = tonumber(fields[6]) or 0
    #|
    #|local function open()
    #|  openings = openings + 1
    #|  redis.call(
    #|    "HSET", key,
    #|    "state", "Open",
    #|    "generation", nextGeneration(fields[2]),
    #|    "openUntil", int(now + openFor),
    #|    "openings", openings,
    #|    "lastOpenFor", int(openFor),
    #|    "streak", 0,
    #|    "ring", "",
    #|    "failures", 0,
    #|    "leaseUntil", 0
    #|  )
    #|  redis.call("PEXPIRE", key, int(openFor + idle))
    #|end
    #|
    #|if state == "HalfOpen" then
    #|  if outcome == "Ignored" then
    #|    -- A new generation fences a renewal already on its way, so the freed slot
    #|    -- stays free.
    #|    redis.call("HSET", key, "generation", nextGeneration(fields[2]), "leaseUntil", 0)
    #|    redis.call("PEXPIRE", key, int(idle))
    #|    return { "none", openings }
    #|  end
    #|  if outcome == "Failure" then
    #|    open()
    #|    return { "halfopen-open", openings }
    #|  end
    #|  redis.call(
    #|    "HSET", key,
    #|    "state", "Closed",
    #|    "generation", nextGeneration(fields[2]),
    #|    "resetAt", int(now + (tonumber(fields[7]) or 0)),
    #|    "streak", 0,
    #|    "ring", "",
    #|    "failures", 0,
    #|    "leaseUntil", 0
    #|  )
    #|  redis.call("PEXPIRE", key, int(idle))
    #|  return { "halfopen-closed", openings }
    #|end
    #|
    #|if state ~= "Closed" then
    #|  return { "none", openings }
    #|end
    #|if outcome == "Ignored" then
    #|  redis.call("PEXPIRE", key, int(idle))
    #|  return { "none", openings }
    #|end
    #|
    #|local failed = outcome == "Failure"
    #|local streak = failed and (tonumber(fields[3]) or 0) + 1 or 0
    #|local trips
    #|local ring = fields[4] or ""
    #|local failures = tonumber(fields[5]) or 0
    #|if policy == "Consecutive" then
    #|  trips = streak >= failuresNeeded
    #|else
    #|  ring = ring .. (failed and "1" or "0")
    #|  if failed then failures = failures + 1 end
    #|  if #ring > size then
    #|    local _, dropped = string.gsub(string.sub(ring, 1, #ring - size), "1", "")
    #|    failures = failures - dropped
    #|    ring = string.sub(ring, #ring - size + 1)
    #|  end
    #|  trips = #ring >= minimumCalls and failures > 0 and failures / #ring >= threshold
    #|end
    #|
    #|if trips then
    #|  open()
    #|  return { "closed-open", openings }
    #|end
    #|redis.call("HSET", key, "streak", streak, "ring", ring, "failures", failures)
    #|redis.call("PEXPIRE", key, int(idle))
    #|return { "none", openings }
  s
}

///|
/// Effect CircuitBreaker state Lua script.
fn lua_cb_state() -> String {
  let s =
    #|local maxValue = 1125899906842624
    #|local function bounded(value, min)
    #|  local n = tonumber(value)
    #|  if n == nil or n ~= n or n < min or n > maxValue then return nil end
    #|  return n
    #|end
    #|local function positive(value) return bounded(value, 1) end
    #|local function nonNegative(value) return bounded(value, 0) end
    #|local function int(n) return string.format("%.0f", n) end
    #|local time = redis.call("TIME")
    #|local nowMicros = tonumber(time[1]) * 1000000 + tonumber(time[2])
    #|local now = math.floor(nowMicros / 1000)
    #|local function nextGeneration(current)
    #|  return int(math.max((tonumber(current) or 0) + 1, nowMicros))
    #|end
    #|
    #|local fields = redis.call("HMGET", KEYS[1], "state", "openUntil", "openings", "leaseUntil")
    #|local state = fields[1]
    #|if not state then
    #|  return { "Closed", 0, 0, 0 }
    #|end
    #|local remaining = math.max(0, (tonumber(fields[2]) or 0) - now)
    #|local probing = (tonumber(fields[4]) or 0) > now and 1 or 0
    #|return { state, remaining, tonumber(fields[3]) or 0, probing }
  s
}

///|
/// Effect CircuitBreaker renew Lua script.
fn lua_cb_renew() -> String {
  let s =
    #|local maxValue = 1125899906842624
    #|local function bounded(value, min)
    #|  local n = tonumber(value)
    #|  if n == nil or n ~= n or n < min or n > maxValue then return nil end
    #|  return n
    #|end
    #|local function positive(value) return bounded(value, 1) end
    #|local function nonNegative(value) return bounded(value, 0) end
    #|local function int(n) return string.format("%.0f", n) end
    #|local time = redis.call("TIME")
    #|local nowMicros = tonumber(time[1]) * 1000000 + tonumber(time[2])
    #|local now = math.floor(nowMicros / 1000)
    #|local function nextGeneration(current)
    #|  return int(math.max((tonumber(current) or 0) + 1, nowMicros))
    #|end
    #|
    #|local key = KEYS[1]
    #|local lease = positive(ARGV[2])
    #|local idle = positive(ARGV[3])
    #|if not lease or not idle then
    #|  return redis.error_reply("CircuitBreaker renew: invalid arguments")
    #|end
    #|local fields = redis.call("HMGET", key, "state", "generation")
    #|if fields[1] ~= "HalfOpen" or fields[2] ~= ARGV[1] then
    #|  return 0
    #|end
    #|redis.call("HSET", key, "leaseUntil", int(now + lease))
    #|redis.call("PEXPIRE", key, int(lease + idle))
    #|return 1
  s
}

///|
/// Effect PersistedQueue offer Lua script.
fn lua_pq_offer() -> String {
  let s =
    #|local key_queue = KEYS[1]
    #|local key_ids = KEYS[2]
    #|local id = ARGV[1]
    #|local payload = ARGV[2]
    #|
    #|local function claim_id(key_ids, id, until_executed)
    #|  if redis.call("ZADD", key_ids, "NX", 1000000000000000, id) == 1 then
    #|    return true
    #|  end
    #|  if until_executed ~= "1" then
    #|    return false
    #|  end
    #|  local score = redis.call("ZSCORE", key_ids, id)
    #|  if score == "inf" or tonumber(score) == 1000000000000000 then
    #|    return false
    #|  end
    #|  redis.call("ZADD", key_ids, "XX", 1000000000000000, id)
    #|  return true
    #|end
    #|
    #|if claim_id(key_ids, id, ARGV[3]) then
    #|  redis.call("RPUSH", key_queue, payload)
    #|end
  s
}

///|
/// Effect PersistedQueue offerDelayed Lua script.
fn lua_pq_offer_delayed() -> String {
  let s =
    #|local key_delayed = KEYS[1]
    #|local key_ids = KEYS[2]
    #|local id = ARGV[1]
    #|local payload = ARGV[2]
    #|local visible_at = ARGV[3]
    #|
    #|local function claim_id(key_ids, id, until_executed)
    #|  if redis.call("ZADD", key_ids, "NX", 1000000000000000, id) == 1 then
    #|    return true
    #|  end
    #|  if until_executed ~= "1" then
    #|    return false
    #|  end
    #|  local score = redis.call("ZSCORE", key_ids, id)
    #|  if score == "inf" or tonumber(score) == 1000000000000000 then
    #|    return false
    #|  end
    #|  redis.call("ZADD", key_ids, "XX", 1000000000000000, id)
    #|  return true
    #|end
    #|
    #|if claim_id(key_ids, id, ARGV[4]) then
    #|  redis.call("ZADD", key_delayed, visible_at, payload)
    #|end
  s
}

///|
/// Effect PersistedQueue resetQueue Lua script.
fn lua_pq_reset() -> String {
  let s =
    #|local key_queue = KEYS[1]
    #|local key_pending = KEYS[2]
    #|local key_attempts = KEYS[3]
    #|local key_failed = KEYS[4]
    #|local key_ids = KEYS[5]
    #|local key_owners = KEYS[6]
    #|local max_attempts = tonumber(ARGV[1])
    #|local now = ARGV[2]
    #|
    #|local function failed_score(failed_at)
    #|  return string.format("%.0f", 2000000000000000 + tonumber(failed_at))
    #|end
    #|
    #|local entries = redis.call("HGETALL", key_pending)
    #|-- recovery revokes ownership, so late settlements from the old claim are no-ops
    #|for i = 1, #entries, 2 do
    #|  local id = entries[i]
    #|  local payload = entries[i + 1]
    #|  local key_lock = redis.call("HGET", key_owners, id)
    #|  if not key_lock or redis.call("EXISTS", key_lock) == 0 then
    #|    local attempts = tonumber(redis.call("HGET", key_attempts, id) or "0")
    #|    if attempts >= max_attempts then
    #|      -- compose the failed record by hand so the element payload does not go
    #|      -- through a lossy cjson round-trip
    #|      local record = string.sub(payload, 1, -2) .. ',"attempts":' .. attempts ..
    #|        ',"lastFailure":"Lock expired after final attempt","failedAt":' .. now .. '}'
    #|      redis.call("RPUSH", key_failed, record)
    #|      redis.call("HDEL", key_attempts, id)
    #|      -- failed ids keep their dedupe entry until failedTimeToLive removes the
    #|      -- dead-letter record, so park them outside the timeToLive trim range
    #|      redis.call("ZADD", key_ids, "XX", failed_score(now), id)
    #|    else
    #|      redis.call("RPUSH", key_queue, payload)
    #|    end
    #|    redis.call("HDEL", key_owners, id)
    #|    redis.call("HDEL", key_pending, id)
    #|  end
    #|end
  s
}

///|
/// Effect PersistedQueue requeue Lua script.
fn lua_pq_requeue() -> String {
  let s =
    #|local key_queue = KEYS[1]
    #|local key_pending = KEYS[2]
    #|local key_lock = KEYS[3]
    #|local key_attempts = KEYS[4]
    #|local key_owners = KEYS[5]
    #|local id = ARGV[1]
    #|local payload = ARGV[2]
    #|
    #|
    #|if redis.call("HGET", key_owners, id) ~= key_lock then
    #|  return 0
    #|end
    #|
    #|redis.call("HDEL", key_owners, id)
    #|redis.call("DEL", key_lock)
    #|redis.call("HDEL", key_pending, id)
    #|
    #|local attempts = redis.call("HINCRBY", key_attempts, id, -1)
    #|if attempts <= 0 then
    #|  redis.call("HDEL", key_attempts, id)
    #|end
    #|redis.call("RPUSH", key_queue, payload)
  s
}

///|
/// Effect PersistedQueue complete Lua script.
fn lua_pq_complete() -> String {
  let s =
    #|local key_pending = KEYS[1]
    #|local key_lock = KEYS[2]
    #|local key_attempts = KEYS[3]
    #|local key_ids = KEYS[4]
    #|local key_owners = KEYS[5]
    #|local id = ARGV[1]
    #|local now = ARGV[2]
    #|
    #|
    #|if redis.call("HGET", key_owners, id) ~= key_lock then
    #|  return 0
    #|end
    #|
    #|redis.call("HDEL", key_owners, id)
    #|redis.call("DEL", key_lock)
    #|redis.call("HDEL", key_pending, id)
    #|
    #|redis.call("HDEL", key_attempts, id)
    #|redis.call("ZADD", key_ids, "XX", now, id)
  s
}

///|
/// Effect PersistedQueue retry Lua script.
fn lua_pq_retry() -> String {
  let s =
    #|local key_pending = KEYS[1]
    #|local key_lock = KEYS[2]
    #|local key_delayed = KEYS[3]
    #|local key_owners = KEYS[4]
    #|local id = ARGV[1]
    #|local payload = ARGV[2]
    #|local visible_at = ARGV[3]
    #|
    #|
    #|if redis.call("HGET", key_owners, id) ~= key_lock then
    #|  return 0
    #|end
    #|
    #|redis.call("HDEL", key_owners, id)
    #|redis.call("DEL", key_lock)
    #|redis.call("HDEL", key_pending, id)
    #|
    #|redis.call("ZADD", key_delayed, visible_at, payload)
  s
}

///|
/// Effect PersistedQueue failed Lua script.
fn lua_pq_failed() -> String {
  let s =
    #|local key_pending = KEYS[1]
    #|local key_lock = KEYS[2]
    #|local key_failed = KEYS[3]
    #|local key_attempts = KEYS[4]
    #|local key_ids = KEYS[5]
    #|local key_owners = KEYS[6]
    #|local id = ARGV[1]
    #|local payload = ARGV[2]
    #|local failed_at = ARGV[3]
    #|
    #|local function failed_score(failed_at)
    #|  return string.format("%.0f", 2000000000000000 + tonumber(failed_at))
    #|end
    #|
    #|
    #|if redis.call("HGET", key_owners, id) ~= key_lock then
    #|  return 0
    #|end
    #|
    #|redis.call("HDEL", key_owners, id)
    #|redis.call("DEL", key_lock)
    #|redis.call("HDEL", key_pending, id)
    #|
    #|redis.call("HDEL", key_attempts, id)
    #|redis.call("RPUSH", key_failed, payload)
    #|-- failed ids keep their dedupe entry until failedTimeToLive removes the
    #|-- dead-letter record, so park them outside the timeToLive trim range
    #|redis.call("ZADD", key_ids, "XX", failed_score(failed_at), id)
  s
}

///|
/// Effect PersistedQueue take Lua script.
fn lua_pq_take() -> String {
  let s =
    #|local key_queue = KEYS[1]
    #|local key_pending = KEYS[2]
    #|local key_delayed = KEYS[3]
    #|local key_attempts = KEYS[4]
    #|local key_owners = KEYS[5]
    #|local lock_prefix = ARGV[1]
    #|local batch_size = tonumber(ARGV[2])
    #|local pttl = ARGV[3]
    #|local now = ARGV[4]
    #|
    #|
    #|local function record_id(payload)
    #|  assert(string.sub(payload, 1, 7) == '{"id":"', "Invalid queue record id")
    #|  local i = 8
    #|  while i <= #payload do
    #|    local byte = string.byte(payload, i)
    #|    if byte == 92 then
    #|      -- Skip escaped characters, including escaped quotes and backslashes.
    #|      i = i + 2
    #|    elseif byte == 34 then
    #|      return cjson.decode(string.sub(payload, 7, i))
    #|    else
    #|      i = i + 1
    #|    end
    #|  end
    #|  error("Unterminated queue record id")
    #|end
    #|
    #|
    #|local due = redis.call("ZRANGEBYSCORE", key_delayed, "-inf", now, "LIMIT", 0, 100)
    #|if #due > 0 then
    #|  for i, payload in ipairs(due) do
    #|    redis.call("RPUSH", key_queue, payload)
    #|  end
    #|  redis.call("ZREM", key_delayed, unpack(due))
    #|end
    #|
    #|local payloads = redis.call("LRANGE", key_queue, 0, batch_size - 1)
    #|if #payloads == 0 then
    #|  return nil
    #|end
    #|
    #|-- read every id before removing the batch, as script errors do not roll back
    #|local ids = {}
    #|for i, payload in ipairs(payloads) do
    #|  ids[i] = record_id(payload)
    #|end
    #|redis.call("LTRIM", key_queue, #payloads, -1)
    #|
    #|local result = {}
    #|for i, id in ipairs(ids) do
    #|  local payload = payloads[i]
    #|  -- the lock key is unique per acquisition and doubles as the ownership token
    #|  local key_lock = lock_prefix .. i
    #|  redis.call("SET", key_lock, 1, "PX", pttl)
    #|  redis.call("HSET", key_owners, id, key_lock)
    #|  redis.call("HSET", key_pending, id, payload)
    #|  local attempts = redis.call("HINCRBY", key_attempts, id, 1)
    #|  result[i * 3 - 2] = payload
    #|  result[i * 3 - 1] = attempts
    #|  result[i * 3] = key_lock
    #|end
    #|
    #|return result
  s
}

///|
/// Effect PersistedQueue expireAll Lua script.
fn lua_pq_expire_all() -> String {
  let s =
    #|local ttl = ARGV[1]
    #|-- a lapsed lock can be recreated only while the claim has not been recovered
    #|for i = 2, #ARGV do
    #|  local key_lock = KEYS[i * 2 - 3]
    #|  if redis.call("HGET", KEYS[i * 2 - 2], ARGV[i]) == key_lock then
    #|    redis.call("SET", key_lock, 1, "PX", ttl)
    #|  end
    #|end
  s
}

///|
/// Effect PersistedQueue trimFailed Lua script.
fn lua_pq_trim_failed() -> String {
  let s =
    #|local key_failed = KEYS[1]
    #|local key_ids = KEYS[2]
    #|local cutoff = tonumber(ARGV[1])
    #|local removed = 0
    #|
    #|
    #|local function record_id(payload)
    #|  assert(string.sub(payload, 1, 7) == '{"id":"', "Invalid queue record id")
    #|  local i = 8
    #|  while i <= #payload do
    #|    local byte = string.byte(payload, i)
    #|    if byte == 92 then
    #|      -- Skip escaped characters, including escaped quotes and backslashes.
    #|      i = i + 2
    #|    elseif byte == 34 then
    #|      return cjson.decode(string.sub(payload, 7, i))
    #|    else
    #|      i = i + 1
    #|    end
    #|  end
    #|  error("Unterminated queue record id")
    #|end
    #|
    #|
    #|while removed < 1000 do
    #|  local head = redis.call("LINDEX", key_failed, 0)
    #|  if not head then break end
    #|  local ok, id = pcall(record_id, head)
    #|  if ok then
    #|    -- failedAt is always the last field of a failed record
    #|    local failed_at = tonumber(string.match(head, ',"failedAt":([^,}]+)%}$'))
    #|    if failed_at ~= nil and failed_at >= cutoff then break end
    #|    -- release the id only if it still belongs to this failure
    #|    local score = redis.call("ZSCORE", key_ids, id)
    #|    if score == "inf" or (failed_at ~= nil and tonumber(score) == 2000000000000000 + failed_at) then
    #|      redis.call("ZREM", key_ids, id)
    #|    end
    #|  end
    #|  -- a corrupt head would otherwise block trimming of the whole list
    #|  redis.call("LPOP", key_failed)
    #|  removed = removed + 1
    #|end
    #|
    #|return removed
  s
}

///|
/// Effect Persistence setManyRedis Lua script.
fn lua_persistence_set_many() -> String {
  let s =
    #|local num_sets = tonumber(ARGV[1])
    #|local num_expires = tonumber(ARGV[2])
    #|local index = 3
    #|
    #|for i = 1, num_sets do
    #|  local key = KEYS[i]
    #|  local value = ARGV[index]
    #|  redis.call("SET", key, value)
    #|  index = index + 1
    #|end
    #|
    #|for i = 1, num_expires do
    #|  local key = KEYS[num_sets + i]
    #|  local expire = tonumber(ARGV[index])
    #|  redis.call("PEXPIRE", key, expire)
    #|  index = index + 1
    #|end
  s
}
