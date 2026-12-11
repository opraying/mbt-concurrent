///|
test "ConcurrentKernel ring buffer wrap-around, full/empty, and push/pop conservation" {
  assert_eq(@ConcurrentKernel.ring_next(0, 1), 0)
  assert_eq(@ConcurrentKernel.ring_next(2, 3), 0)
  assert_eq(@ConcurrentKernel.ring_next(1, 3), 2)
  assert_eq(@ConcurrentKernel.ring_tail(2, 2, 3), 1)
  assert_eq(@ConcurrentKernel.ring_tail(1, 3, 3), 1)
  assert_eq(@ConcurrentKernel.ring_tail(1, 0, 3), 1)
  let empty : @ConcurrentKernel.RingState = {
    head: 0,
    tail: 0,
    len: 0,
    cap: 3,
  }
  let one = @ConcurrentKernel.ring_push_state(empty)
  assert_eq(one, { head: 0, tail: 1, len: 1, cap: 3, })
  let two = @ConcurrentKernel.ring_push_state(one)
  let full = @ConcurrentKernel.ring_push_state(two)
  assert_eq(full.len, 3)
  // A full ring rejects further pushes unchanged.
  assert_eq(@ConcurrentKernel.ring_push_state(full), full)
  let popped = @ConcurrentKernel.ring_pop_state(full)
  assert_eq(popped, { head: 1, tail: 0, len: 2, cap: 3, })
  // Push/pop length conservation on a full ring.
  let restored = @ConcurrentKernel.ring_pop_state(
    @ConcurrentKernel.ring_push_state(popped),
  )
  assert_eq(restored.len, popped.len)
  assert_eq(restored, { head: 2, tail: 1, len: 2, cap: 3, })
  assert_eq(@ConcurrentKernel.ring_pop_state(empty), empty)
  assert_eq(@ConcurrentKernel.queue_push_len(0), 1)
  assert_eq(@ConcurrentKernel.queue_pop_len(1), 0)
}

///|
test "ConcurrentKernel semaphore permit accounting, saturation, and resize" {
  assert_eq(@ConcurrentKernel.sem_clamp_max(-3), 0)
  assert_eq(@ConcurrentKernel.sem_clamp_max(4), 4)
  assert_eq(@ConcurrentKernel.pool_capacity(0), 1)
  assert_eq(@ConcurrentKernel.pool_capacity(-2), 1)
  assert_eq(@ConcurrentKernel.pool_capacity(7), 7)
  let got = @ConcurrentKernel.sem_try_acquire(2, 3, 2)
  assert_true(got.granted)
  assert_eq(got.available, 0)
  let denied = @ConcurrentKernel.sem_try_acquire(1, 3, 2)
  assert_false(denied.granted)
  assert_eq(denied.available, 1)
  assert_true(@ConcurrentKernel.sem_try_acquire(0, 0, 0).granted)
  // Saturating release: the regression behind TxSemaphore overflow.
  assert_eq(@ConcurrentKernel.sem_release(2, 2, 2147483647), 2)
  assert_eq(@ConcurrentKernel.sem_release(0, 2, 1), 1)
  assert_eq(@ConcurrentKernel.sem_release(1, 2, 0), 1)
  assert_eq(@ConcurrentKernel.sem_release(1, 2, -5), 1)
  assert_eq(
    @ConcurrentKernel.sem_release(
      @ConcurrentKernel.sem_release(0, 2, 2147483647),
      2,
      2147483647,
    ),
    2,
  )
  let acq = @ConcurrentKernel.sem_try_acquire(3, 5, 2)
  assert_eq(@ConcurrentKernel.sem_release(acq.available, 5, 2), 3)
  // Resize below the in-use count clamps available to 0, never negative.
  let shrunk = @ConcurrentKernel.sem_resize(2, 10, 5)
  assert_eq(shrunk, { available: 0, max_permits: 5, })
  let grown = @ConcurrentKernel.sem_resize(2, 10, 12)
  assert_eq(grown, { available: 4, max_permits: 12, })
  let zeroed = @ConcurrentKernel.sem_resize(3, 5, -1)
  assert_eq(zeroed, { available: 0, max_permits: 0, })
}

///|
test "ConcurrentKernel lifecycle, circuit breaker, retry budget, and token bucket" {
  assert_eq(@ConcurrentKernel.lifecycle_cancel(0), 1)
  assert_eq(@ConcurrentKernel.lifecycle_cancel(1), 1)
  assert_eq(@ConcurrentKernel.lifecycle_cancel(2), 2)
  assert_eq(@ConcurrentKernel.lifecycle_complete(1), 1)
  assert_eq(@ConcurrentKernel.lifecycle_complete(0), 2)
  assert_true(@ConcurrentKernel.lifecycle_is_terminal(1))
  assert_false(@ConcurrentKernel.lifecycle_is_terminal(0))
  assert_true(@ConcurrentKernel.lifecycle_absorbing_check(0))
  assert_true(@ConcurrentKernel.lifecycle_absorbing_check(2))
  let step = @ConcurrentKernel.breaker_step(2, 3, true)
  assert_eq(step.failures, 3)
  assert_true(step.should_open)
  let reset = @ConcurrentKernel.breaker_step(2, 3, false)
  assert_eq(reset.failures, 0)
  assert_false(reset.should_open)
  let retry = @ConcurrentKernel.retry_step(1, 3)
  assert_eq(retry.attempt, 2)
  assert_true(retry.can_retry)
  let exhausted = @ConcurrentKernel.retry_step(3, 3)
  assert_eq(exhausted.attempt, 3)
  assert_false(exhausted.can_retry)
  let took = @ConcurrentKernel.bucket_try_take(5, 10, 5)
  assert_true(took.granted)
  assert_eq(took.tokens, 0)
  assert_false(@ConcurrentKernel.bucket_try_take(1, 10, 2).granted)
  assert_eq(@ConcurrentKernel.bucket_refill(8, 10, 2147483647), 10)
  assert_eq(@ConcurrentKernel.bucket_refill(8, 10, 1), 9)
  assert_eq(@ConcurrentKernel.bucket_refill(8, 10, 0), 8)
}
