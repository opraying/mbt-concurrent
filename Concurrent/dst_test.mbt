///|
/// Deterministic Simulation Testing (DST) for Effect v4 RC concurrency bug classes:
/// 1. Cleanup registration interruption gaps
/// 2. Concurrent / cleanup failure overwriting primary failure
/// 3. Startup-race losers & returned-error fail-fast cancellation
/// 4. Partial-offer batch-taker lost wakeups (with negative control)
fn simulate_bounded_queue_wakeup(
  rng : @Concurrent.SimRng,
  buggy_single_wake : Bool,
) -> Bool {
  let mut items_in_buf = 0
  let mut parked_takers = 0
  let mut total_offered = 0
  let mut total_taken = 0
  let steps = 8 + rng.next_int(16)
  for _ in 0..<steps {
    if rng.chance_bps(5000) {
      if items_in_buf > 0 {
        items_in_buf = items_in_buf - 1
        total_taken = total_taken + 1
      } else {
        parked_takers = parked_takers + 1
      }
    } else {
      let batch = 1 + rng.next_int(3)
      total_offered = total_offered + batch
      items_in_buf = items_in_buf + batch
      if buggy_single_wake {
        if parked_takers > 0 && items_in_buf > 0 {
          parked_takers = parked_takers - 1
          items_in_buf = items_in_buf - 1
          total_taken = total_taken + 1
        }
      } else {
        while parked_takers > 0 && items_in_buf > 0 {
          parked_takers = parked_takers - 1
          items_in_buf = items_in_buf - 1
          total_taken = total_taken + 1
        }
      }
    }
    if items_in_buf > 0 && parked_takers > 0 {
      return false
    }
  }
  total_taken + items_in_buf == total_offered
}

///|
test "DST: 500 seeded schedules across all 4 Effect v4 concurrency bug classes" {
  let mut violations = 0
  for s in 0..<500 {
    let rng = @Concurrent.SimRng::new(0xC0FFEE_2026_1130UL + s.to_uint64())
    let clock = @Concurrent.Clock::fake(start_ms=0L)

    // Bug Class 1: Cleanup registration interruption gap in bracket_protected_sync
    let tok1 = @Concurrent.CancelToken::new()
    let acquired : Ref[Bool] = { val: false, }
    let released : Ref[Bool] = { val: false, }
    let cancel_during_acquire = rng.chance_bps(5000)
    let _ : @Concurrent.Outcome[Int32, String] = @Concurrent.bracket_protected_sync(
      "res-\{s}",
      tok1,
      clock,
      500L,
      () => {
        acquired.val = true
        if cancel_during_acquire {
          tok1.cancel(UserRequested("mid-acquire"))
        }
        @Concurrent.Outcome::Success(1)
      },
      _r => {
        released.val = true
        Ok(())
      },
      (_r, t) => {
        if t.is_effectively_cancelled() {
          @Concurrent.Outcome::Interrupted(UserRequested("observed"))
        } else {
          @Concurrent.Outcome::Success(2)
        }
      },
    )
    if acquired.val && !released.val {
      violations = violations + 1
    }

    // Bug Class 2: Primary failure never overwritten by cleanup failures
    let tok2 = @Concurrent.CancelToken::new()
    let n_fins = 1 + rng.next_int(4)
    let expected_errs : Ref[Int32] = { val: 0, }
    let (out2, cause2) : (
      @Concurrent.Outcome[Unit, String],
      @Concurrent.Cause[String],
    ) = @Concurrent.with_scope_sync(tok2, clock, 500L, (scope, _t) => {
      for i in 0..<n_fins {
        let should_fail = rng.chance_bps(5000)
        if should_fail {
          expected_errs.val = expected_errs.val + 1
        }
        scope.add_finalizer("f-\{i}", _exit => {
          if should_fail {
            Err("cleanup-err-\{i}")
          } else {
            Ok(())
          }
        })
      }
      @Concurrent.Outcome::Failure("primary-domain-error")
    })
    if out2.primary_error() != Some("primary-domain-error") {
      violations = violations + 1
    }
    if out2.cleanup_failures().length() != expected_errs.val {
      violations = violations + 1
    }
    if cause2.first_failure() != Some("primary-domain-error") {
      violations = violations + 1
    }

    // Bug Class 3: Startup-race losers & returned-error fail-fast cancellation
    let tok3 = @Concurrent.CancelToken::new()
    let n_sibs = 2 + rng.next_int(5)
    let fail_idx = rng.next_int(n_sibs)
    let ran : Array[Bool] = Array::make(n_sibs, false)
    let tasks : Array[
      (String, (@Concurrent.CancelToken) -> @Concurrent.Outcome[Int32, String]),
    ] = []
    for i in 0..<n_sibs {
      let idx = i
      tasks.push(
        (
          "sib-\{idx}",
          _t => {
            ran[idx] = true
            if idx == fail_idx {
              @Concurrent.Outcome::Failure("sib-fail-\{idx}")
            } else {
              @Concurrent.Outcome::Success(idx)
            }
          },
        ),
      )
    }
    let out3 = @Concurrent.run_fail_fast_sync(tasks[:], tok3)
    if out3.primary_error() != Some("sib-fail-\{fail_idx}") {
      violations = violations + 1
    }
    if !tok3.is_cancelled() {
      violations = violations + 1
    }
    for j in (fail_idx + 1)..<n_sibs {
      if ran[j] {
        violations = violations + 1
      }
    }

    // Bug Class 4: Batch-taker wakeup safety
    if !simulate_bounded_queue_wakeup(rng, false) {
      violations = violations + 1
    }
  }
  assert_eq(violations, 0)

  // Negative control: buggy single-wake MUST be caught!
  let mut neg_caught = false
  for k in 0..<200 {
    let neg_rng = @Concurrent.SimRng::new(0xBAD5EEDUL + k.to_uint64())
    if !simulate_bounded_queue_wakeup(neg_rng, true) {
      neg_caught = true
      break
    }
  }
  assert_true(neg_caught)
}
