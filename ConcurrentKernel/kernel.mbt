/// - **Overlay**: c-procedural — Formally verified ring-buffer, semaphore, lifecycle, circuit-breaker, and token-bucket integer kernels for `Concurrent`, `Async`, `Stm`, `State`, and `Resilience` (0 axioms, `moon prove`).

///|
/// Snapshot of a bounded ring buffer: indices `head`/`tail` in `[0, cap)`, `0 <= len <= cap`.
#derive(Eq, Debug)
pub(all) struct RingState {
  head : Int32
  tail : Int32
  len : Int32
  cap : Int32
}

///|
/// Snapshot of a counting semaphore: `0 <= available <= max_permits` when in bounds.
#derive(Eq, Debug)
pub(all) struct SemState {
  available : Int32
  max_permits : Int32
}

///|
/// Result of a non-blocking semaphore acquisition attempt.
#derive(Eq, Debug)
pub(all) struct SemAcquireResult {
  granted : Bool
  available : Int32
  max_permits : Int32
}

///|
/// Result of a token-bucket withdrawal attempt on an integer token count.
#derive(Eq, Debug)
pub(all) struct BucketResult {
  granted : Bool
  tokens : Int32
}

///|
/// Result of one circuit-breaker consecutive-failure accounting step.
#derive(Eq, Debug)
pub(all) struct BreakerStep {
  failures : Int32
  should_open : Bool
}

///|
/// Result of one bounded retry-budget accounting step.
#derive(Eq, Debug)
pub(all) struct RetryStep {
  attempt : Int32
  can_retry : Bool
}

///|
/// Next ring index after `idx` in a ring of `cap` slots, wrapping at `cap`.
pub fn ring_next(
  idx : Int32,
  cap : Int32,
) -> Int32 where {
  proof_require: cap >= 1,
  proof_require: 0 <= idx,
  proof_require: idx < cap,
  proof_ensure: r => 0 <= r,
  proof_ensure: r => r < cap,
  proof_ensure: r => {
    (idx + 1 < cap && r == idx + 1) || (idx + 1 == cap && r == 0)
  },
} {
  if idx + 1 >= cap {
    0
  } else {
    idx + 1
  }
}

///|
/// Ring tail index for `len` items starting at `head` in a ring of `cap` slots.
pub fn ring_tail(
  head : Int32,
  len : Int32,
  cap : Int32,
) -> Int32 where {
  proof_require: cap >= 1,
  proof_require: cap <= 1073741823,
  proof_require: 0 <= head,
  proof_require: head < cap,
  proof_require: 0 <= len,
  proof_require: len <= cap,
  proof_ensure: r => 0 <= r,
  proof_ensure: r => r < cap,
  proof_ensure: r => {
    (head + len < cap && r == head + len) ||
    (head + len >= cap && r == head + len - cap)
  },
  proof_ensure: r => len != cap || r == head,
} {
  let raw = head + len
  if raw >= cap {
    raw - cap
  } else {
    raw
  }
}

///|
/// Push one item into ring state `s`; a full ring rejects the push unchanged.
pub fn ring_push_state(
  s : RingState,
) -> RingState where {
  proof_require: s.cap >= 1,
  proof_require: 0 <= s.head,
  proof_require: s.head < s.cap,
  proof_require: 0 <= s.tail,
  proof_require: s.tail < s.cap,
  proof_require: 0 <= s.len,
  proof_require: s.len <= s.cap,
  proof_ensure: r => r.cap == s.cap,
  proof_ensure: r => r.head == s.head,
  proof_ensure: r => 0 <= r.head && r.head < r.cap,
  proof_ensure: r => 0 <= r.tail && r.tail < r.cap,
  proof_ensure: r => 0 <= r.len && r.len <= r.cap,
  proof_ensure: r => {
    (s.len == s.cap && r.len == s.len && r.tail == s.tail) ||
    (s.len < s.cap && r.len == s.len + 1)
  },
  proof_ensure: r => s.len == s.cap || r.tail == s.tail + 1 || r.tail == 0,
} {
  if s.len >= s.cap {
    s
  } else {
    {
      head: s.head,
      tail: ring_next(s.tail, s.cap),
      len: s.len + 1,
      cap: s.cap,
    }
  }
}

///|
/// Pop one item from ring state `s`; an empty ring is unchanged.
pub fn ring_pop_state(
  s : RingState,
) -> RingState where {
  proof_require: s.cap >= 1,
  proof_require: 0 <= s.head,
  proof_require: s.head < s.cap,
  proof_require: 0 <= s.tail,
  proof_require: s.tail < s.cap,
  proof_require: 0 <= s.len,
  proof_require: s.len <= s.cap,
  proof_ensure: r => r.cap == s.cap,
  proof_ensure: r => r.tail == s.tail,
  proof_ensure: r => 0 <= r.head && r.head < r.cap,
  proof_ensure: r => 0 <= r.tail && r.tail < r.cap,
  proof_ensure: r => 0 <= r.len && r.len <= r.cap,
  proof_ensure: r => {
    (s.len == 0 && r.len == s.len && r.head == s.head) ||
    (s.len > 0 && r.len == s.len - 1)
  },
  proof_ensure: r => s.len == 0 || r.head == s.head + 1 || r.head == 0,
} {
  if s.len <= 0 {
    s
  } else {
    {
      head: ring_next(s.head, s.cap),
      tail: s.tail,
      len: s.len - 1,
      cap: s.cap,
    }
  }
}

///|
/// Length after pushing one item onto a queue of `len` items.
pub fn queue_push_len(
  len : Int32,
) -> Int32 where {
  proof_require: 0 <= len,
  proof_require: len <= 2147483646,
  proof_ensure: r => r == len + 1,
  proof_ensure: r => r >= 1,
} {
  len + 1
}

///|
/// Length after popping one item from a non-empty queue of `len` items.
pub fn queue_pop_len(
  len : Int32,
) -> Int32 where {
  proof_require: 1 <= len,
  proof_ensure: r => r == len - 1,
  proof_ensure: r => 0 <= r,
} {
  len - 1
}

///|
/// Clamp a semaphore capacity to `>= 0` (`0` for negative inputs).
pub fn sem_clamp_max(
  permits : Int32,
) -> Int32 where {
  proof_ensure: r => 0 <= r,
  proof_ensure: r => (permits < 0 && r == 0) || (permits >= 0 && r == permits),
} {
  if permits < 0 {
    0
  } else {
    permits
  }
}

///|
/// Clamp a pool capacity to `>= 1` (`1` for non-positive inputs).
pub fn pool_capacity(
  capacity : Int32,
) -> Int32 where {
  proof_ensure: r => 1 <= r,
  proof_ensure: r => {
    (capacity <= 0 && r == 1) || (capacity > 0 && r == capacity)
  },
} {
  if capacity <= 0 {
    1
  } else {
    capacity
  }
}

///|
/// Try to acquire `n` permits; `n <= 0` is a no-op grant, otherwise all-or-nothing.
pub fn sem_try_acquire(
  available : Int32,
  max_permits : Int32,
  n : Int32,
) -> SemAcquireResult where {
  proof_require: max_permits >= 0,
  proof_require: 0 <= available,
  proof_require: available <= max_permits,
  proof_ensure: r => r.max_permits == max_permits,
  proof_ensure: r => 0 <= r.available && r.available <= r.max_permits,
  proof_ensure: r => n > 0 || r.granted,
  proof_ensure: r => r.granted || r.available == available,
  proof_ensure: r => !(r.granted && n > 0) || r.available + n == available,
  proof_ensure: r => !(r.granted && n > 0) || r.available == available - n,
} {
  if n <= 0 {
    { granted: true, available, max_permits, }
  } else if available >= n {
    { granted: true, available: available - n, max_permits, }
  } else {
    { granted: false, available, max_permits, }
  }
}

///|
/// Release `n` permits with saturation at `max_permits`; `n <= 0` changes nothing.
pub fn sem_release(
  available : Int32,
  max_permits : Int32,
  n : Int32,
) -> Int32 where {
  proof_require: max_permits >= 0,
  proof_require: 0 <= available,
  proof_require: available <= max_permits,
  proof_ensure: r => 0 <= r,
  proof_ensure: r => r <= max_permits,
  proof_ensure: r => n > 0 || r == available,
  proof_ensure: r => {
    !(n > 0 && n < max_permits - available) || r == available + n
  },
  proof_ensure: r => {
    !(n > 0 && n >= max_permits - available) || r == max_permits
  },
} {
  if n <= 0 {
    available
  } else if n >= max_permits - available {
    max_permits
  } else {
    available + n
  }
}

///|
/// Resize a semaphore: clamp the new capacity to `>= 0` and shift `available` by the
/// capacity delta, clamped into `[0, new_max]` (shrinking below the in-use count yields `0`).
pub fn sem_resize(
  available : Int32,
  max_permits : Int32,
  new_max : Int32,
) -> SemState where {
  proof_require: max_permits >= 0,
  proof_require: max_permits <= 1073741823,
  proof_require: 0 <= available,
  proof_require: available <= max_permits,
  proof_require: new_max <= 1073741823,
  proof_ensure: r => {
    (new_max < 0 && r.max_permits == 0) ||
    (new_max >= 0 && r.max_permits == new_max)
  },
  proof_ensure: r => 0 <= r.available,
  proof_ensure: r => r.available <= r.max_permits,
  proof_ensure: r => {
    new_max < max_permits || r.available == available + (new_max - max_permits)
  },
  proof_ensure: r => new_max >= max_permits || r.available <= available,
  proof_ensure: r => {
    !((new_max < 0 && available < max_permits) ||
    (new_max >= 0 && available + new_max < max_permits)) ||
    r.available == 0
  },
} {
  let clamped = sem_clamp_max(new_max)
  let raw = available + (clamped - max_permits)
  let next_available = if raw < 0 {
    0
  } else if raw > clamped {
    clamped
  } else {
    raw
  }
  { available: next_available, max_permits: clamped, }
}

///|
/// Cancel a lifecycle state (`0`=Active, `1`=Cancelled, `2`=Completed); terminal states are absorbing.
pub fn lifecycle_cancel(
  code : Int32,
) -> Int32 where {
  proof_require: 0 <= code,
  proof_require: code <= 2,
  proof_ensure: r => 0 <= r && r <= 2,
  proof_ensure: r => code != 0 || r == 1,
  proof_ensure: r => code == 0 || r == code,
} {
  if code == 0 {
    1
  } else {
    code
  }
}

///|
/// Complete a lifecycle state (`0`=Active, `1`=Cancelled, `2`=Completed); terminal states are absorbing.
pub fn lifecycle_complete(
  code : Int32,
) -> Int32 where {
  proof_require: 0 <= code,
  proof_require: code <= 2,
  proof_ensure: r => 0 <= r && r <= 2,
  proof_ensure: r => code != 0 || r == 2,
  proof_ensure: r => code == 0 || r == code,
} {
  if code == 0 {
    2
  } else {
    code
  }
}

///|
/// Return `true` iff lifecycle `code` is terminal (`1`=Cancelled or `2`=Completed).
pub fn lifecycle_is_terminal(
  code : Int32,
) -> Bool where {
  proof_require: 0 <= code,
  proof_require: code <= 2,
  proof_ensure: r => r == (code == 1 || code == 2),
} {
  code == 1 || code == 2
}

///|
/// Verify terminal absorbing and cancel/complete idempotence for lifecycle codes.
pub fn lifecycle_absorbing_check(
  code : Int32,
) -> Bool where {
  proof_require: 0 <= code,
  proof_require: code <= 2,
  proof_ensure: r => r == true,
} {
  let cancelled = lifecycle_cancel(code)
  let completed = lifecycle_complete(code)
  lifecycle_cancel(cancelled) == cancelled &&
  lifecycle_complete(completed) == completed &&
  lifecycle_complete(cancelled) == cancelled &&
  lifecycle_cancel(completed) == completed &&
  lifecycle_is_terminal(cancelled)
}

///|
/// One consecutive-failure accounting step for a circuit breaker.
pub fn breaker_step(
  failures : Int32,
  max_failures : Int32,
  is_failure : Bool,
) -> BreakerStep where {
  proof_require: max_failures >= 1,
  proof_require: 0 <= failures,
  proof_require: failures <= 2147483646,
  proof_ensure: r => 0 <= r.failures,
  proof_ensure: r => !is_failure || r.failures == failures + 1,
  proof_ensure: r => is_failure || r.failures == 0,
  proof_ensure: r => is_failure || r.should_open == false,
  proof_ensure: r => {
    !(is_failure && r.should_open) || r.failures >= max_failures
  },
  proof_ensure: r => {
    !(is_failure && r.failures >= max_failures) || r.should_open
  },
} {
  if is_failure {
    let next = failures + 1
    { failures: next, should_open: next >= max_failures, }
  } else {
    { failures: 0, should_open: false, }
  }
}

///|
/// One bounded retry step: consume one attempt while budget remains, else stay exhausted.
pub fn retry_step(
  attempt : Int32,
  max_attempts : Int32,
) -> RetryStep where {
  proof_require: 0 <= attempt,
  proof_require: 0 <= max_attempts,
  proof_require: attempt <= 2147483646,
  proof_ensure: r => 0 <= r.attempt,
  proof_ensure: r => {
    (attempt < max_attempts && r.attempt == attempt + 1 && r.can_retry) ||
    (attempt >= max_attempts && r.attempt == attempt && !r.can_retry)
  },
} {
  if attempt < max_attempts {
    { attempt: attempt + 1, can_retry: true, }
  } else {
    { attempt, can_retry: false, }
  }
}

///|
/// Try to withdraw `permits` tokens; `permits <= 0` is a no-op grant, otherwise all-or-nothing.
pub fn bucket_try_take(
  tokens : Int32,
  capacity : Int32,
  permits : Int32,
) -> BucketResult where {
  proof_require: capacity >= 0,
  proof_require: 0 <= tokens,
  proof_require: tokens <= capacity,
  proof_ensure: r => 0 <= r.tokens && r.tokens <= capacity,
  proof_ensure: r => permits > 0 || r.granted,
  proof_ensure: r => r.granted || r.tokens == tokens,
  proof_ensure: r => !(r.granted && permits > 0) || r.tokens + permits == tokens,
} {
  if permits <= 0 {
    { granted: true, tokens, }
  } else if tokens >= permits {
    { granted: true, tokens: tokens - permits, }
  } else {
    { granted: false, tokens, }
  }
}

///|
/// Refill a token bucket by `added`, saturating at `capacity`; non-positive refills change nothing.
pub fn bucket_refill(
  tokens : Int32,
  capacity : Int32,
  added : Int32,
) -> Int32 where {
  proof_require: capacity >= 0,
  proof_require: 0 <= tokens,
  proof_require: tokens <= capacity,
  proof_ensure: r => 0 <= r,
  proof_ensure: r => r <= capacity,
  proof_ensure: r => added > 0 || r == tokens,
  proof_ensure: r => {
    !(added > 0 && added < capacity - tokens) || r == tokens + added
  },
  proof_ensure: r => !(added > 0 && added >= capacity - tokens) || r == capacity,
} {
  if added <= 0 {
    tokens
  } else if added >= capacity - tokens {
    capacity
  } else {
    tokens + added
  }
}
