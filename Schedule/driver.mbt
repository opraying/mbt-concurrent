/// - **Overlay**: raii-async — Cancellation-safe async `retry*` and `repeat*` drivers with injectable virtual clock/sleep.

///|
async fn default_sleep_ms(delay_ms : Int64) -> Bool noraise {
  if @async.is_being_cancelled() {
    return false
  }
  if delay_ms <= 0L {
    return true
  }
  let mut remaining = delay_ms
  while remaining > 0L {
    if @async.is_being_cancelled() {
      return false
    }
    let chunk = if remaining > 1_000_000_000L {
      1_000_000_000
    } else {
      remaining.to_int()
    }
    let completed = @async.handle_cancellation(() => {
      @async.sleep(chunk)
      true
    }) catch {
      _ => None
    }
    match completed {
      Some(true) => remaining = remaining - chunk.to_int64()
      _ => return false
    }
  }
  !@async.is_being_cancelled()
}

///|
/// Sleep on a deterministic `@Concurrent.TestClock` by registering a waiter backed
/// by an `@Async.Deferred`, cancelling the waiter via `defer` if the task is
/// cancelled before virtual time reaches the wake timestamp (0 leaked waiters).
pub async fn sleep_on_test_clock(
  clock : @Concurrent.TestClock,
  delay_ms : Int64,
) -> Bool noraise {
  if @async.is_being_cancelled() {
    return false
  }
  if delay_ms <= 0L {
    return true
  }
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let waiter_id = clock.schedule_after(delay_ms, () => ignore(gate.succeed(())))
  defer ignore(clock.cancel_waiter(waiter_id))
  let waited = @async.handle_cancellation(() => gate.wait()) catch { _ => None }
  match waited {
    Some(ExitSuccess(_)) => !@async.is_being_cancelled()
    _ => false
  }
}

///|
async fn[A, E] run_action_safely(
  location : String,
  action : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      @Concurrent.CancelReason::UserRequested(
        "cancelled before schedule attempt",
      ),
    )
  }
  match
    (@async.handle_cancellation(() => action()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "scheduled action raised unexpected error: \{@debug.to_string(err)}",
            location,
          }),
        )
    }) {
    Some(out) => out
    None =>
      @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "cancelled during schedule attempt",
        ),
      )
  }
}

///|
fn resolve_now_ms(
  now_ms : (() -> Int64)?,
  clock : @Async.AsyncClock?,
) -> () -> Int64 {
  match now_ms {
    Some(f) => f
    None =>
      match clock {
        Some(c) => () => c.now_ms()
        None => @async.now
      }
  }
}

///|
fn resolve_sleep_ms(
  sleep_ms : (async (Int64) -> Bool noraise)?,
  clock : @Async.AsyncClock?,
) -> async (Int64) -> Bool noraise {
  let base : async (Int64) -> Bool noraise = match sleep_ms {
    Some(f) => f
    None =>
      match clock {
        Some(c) => async fn(ms : Int64) -> Bool noraise { c.sleep_ms(ms) }
        None => default_sleep_ms
      }
  }
  // A zero delay returns without suspending, so `repeat(forever, sync_action)` or a
  // zero-delay retry of a synchronous action would spin without ever yielding: the
  // timeout, interrupt or sibling that should stop it could never run. Always yield
  // once for non-positive delays (Effect's `sleep(0)` yields too).
  async fn(ms : Int64) -> Bool noraise {
    let ok = base(ms)
    if ok && ms <= 0L {
      let resumed = @async.handle_cancellation(() => @async.pause()) catch {
        _ => None
      }
      resumed is Some(_) && !@async.is_being_cancelled()
    } else {
      ok
    }
  }
}

///|
fn[E, E2] recast_cause_non_failures(
  cause : @Concurrent.Cause[E],
) -> @Concurrent.Cause[E2] {
  let reasons : Array[@Concurrent.Reason[E2]] = []
  for r in cause.reasons {
    match r {
      Fail(_) => ()
      Die(d) => reasons.push(Die(d))
      Interrupt(c) => reasons.push(Interrupt(c))
      Cleanup(cf) => reasons.push(Cleanup(cf))
    }
  }
  { reasons, }
}

///|
/// Instantiate an async step function `(input) -> StepDecision[Out]` that reads timestamps
/// from `clock`/`now_ms`, advances `self`, and automatically sleeps for each continuing delay
/// via `clock`/`sleep_ms` (Effect `Schedule.toStepWithSleep` counterpart).
/// Returns `Done(output)` immediately if sleep is interrupted by cancellation.
pub fn[Out, In] StepSchedule::to_step_with_sleep(
  self : StepSchedule[Out, In],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
  clock? : @Async.AsyncClock,
) -> async (In) -> StepDecision[Out] noraise {
  let driver = self.to_driver()
  let now_fn = resolve_now_ms(now_ms, clock)
  let sleep_fn = resolve_sleep_ms(sleep_ms, clock)
  async fn(input : In) -> StepDecision[Out] noraise {
    let now = now_fn()
    match driver.step(now, input) {
      Done(out) => Done(out)
      Continue(out, delay) =>
        if @async.is_being_cancelled() {
          Done(out)
        } else if delay > 0L {
          if sleep_fn(delay) {
            Continue(out, delay)
          } else {
            Done(out)
          }
        } else {
          Continue(out, delay)
        }
    }
  }
}

///|
fn[A, E] prepend_cleanup_failures(
  outcome : @Concurrent.Outcome[A, E],
  prior : Array[@Concurrent.CleanupFailure],
  location : String,
) -> @Concurrent.Outcome[A, E] {
  if prior.is_empty() {
    return outcome
  }
  match outcome {
    Success(_) => outcome
    Failure(e) => @Concurrent.Outcome::FailureWithCleanup(e, prior.copy())
    FailureWithCleanup(e, current) => {
      let merged = prior.copy()
      for cf in current {
        merged.push(cf)
      }
      @Concurrent.Outcome::FailureWithCleanup(e, merged)
    }
    Interrupted(r) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, prior.copy())
    InterruptedWithCleanup(r, current) => {
      let merged = prior.copy()
      for cf in current {
        merged.push(cf)
      }
      @Concurrent.Outcome::InterruptedWithCleanup(r, merged)
    }
    Defect(_) => outcome.attach_cleanup_failures(prior[:], location~)
  }
}

///|
/// Retry `action` on typed failures (`Failure` / `FailureWithCleanup`) according to
/// `schedule`. Defects and interruptions never retry. Preserves all accumulated
/// `CleanupFailure`s across retry attempts on failure, interruption, or defect.
/// Checks `@async.is_being_cancelled()` before every attempt and retry wait so
/// cancellation unwinds immediately with 0 hung timers.
/// When `clock` is provided and explicit `now_ms`/`sleep_ms` are omitted, uses `clock`.
pub async fn[A, E, Out] retry(
  schedule : StepSchedule[Out, E],
  action : async () -> @Concurrent.Outcome[A, E],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[A, E] noraise {
  let get_now = resolve_now_ms(now_ms, clock)
  let sleeper = resolve_sleep_ms(sleep_ms, clock)
  let driver = schedule.to_driver()
  let accumulated_cleanups : Array[@Concurrent.CleanupFailure] = []
  for ;; {
    if @async.is_being_cancelled() {
      return prepend_cleanup_failures(
        @Concurrent.Outcome::Interrupted(
          @Concurrent.CancelReason::UserRequested(
            "cancelled before retry attempt",
          ),
        ),
        accumulated_cleanups,
        "Schedule::retry",
      )
    }
    let outcome = run_action_safely("Schedule::retry", action)
    match outcome {
      Success(_) => return outcome
      Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
        return prepend_cleanup_failures(
          outcome, accumulated_cleanups, "Schedule::retry",
        )
      Failure(err) | FailureWithCleanup(err, _) => {
        if outcome is FailureWithCleanup(_, fs) {
          for cf in fs {
            accumulated_cleanups.push(cf)
          }
        }
        if @async.is_being_cancelled() {
          return prepend_cleanup_failures(
            @Concurrent.Outcome::Interrupted(
              @Concurrent.CancelReason::UserRequested(
                "cancelled before retry step",
              ),
            ),
            accumulated_cleanups,
            "Schedule::retry",
          )
        }
        match driver.step(get_now(), err) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return prepend_cleanup_failures(
                @Concurrent.Outcome::Interrupted(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled before retry backoff",
                  ),
                ),
                accumulated_cleanups,
                "Schedule::retry",
              )
            }
            if !sleeper(delay) || @async.is_being_cancelled() {
              return prepend_cleanup_failures(
                @Concurrent.Outcome::Interrupted(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled during retry backoff",
                  ),
                ),
                accumulated_cleanups,
                "Schedule::retry",
              )
            }
          }
          Done(_) =>
            return if accumulated_cleanups.is_empty() {
              @Concurrent.Outcome::Failure(err)
            } else {
              @Concurrent.Outcome::FailureWithCleanup(
                err,
                accumulated_cleanups.copy(),
              )
            }
        }
      }
    }
  }
}

///|
/// Retry `action` according to `schedule` only while `predicate(err)` returns `true`.
/// Non-matching typed failures stop immediately without sleeping.
pub async fn[A, E, Out] retry_while(
  schedule : StepSchedule[Out, E],
  predicate : (E) -> Bool,
  action : async () -> @Concurrent.Outcome[A, E],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[A, E] noraise {
  retry(schedule.while_input(predicate), action, now_ms?, sleep_ms?, clock?)
}

///|
/// Retry `action` according to `schedule`, and if retries are exhausted invoke
/// `or_else(last_error, last_schedule_output)` as a fallback.
/// Defects and interruptions propagate without invoking `or_else`.
pub async fn[A, E, E2, Out] retry_or_else(
  schedule : StepSchedule[Out, E],
  action : async () -> @Concurrent.Outcome[A, E],
  or_else : async (E, Out) -> @Concurrent.Outcome[A, E2],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[A, E2] noraise {
  let get_now = resolve_now_ms(now_ms, clock)
  let sleeper = resolve_sleep_ms(sleep_ms, clock)
  let driver = schedule.to_driver()
  let accumulated_cleanups : Array[@Concurrent.CleanupFailure] = []
  for ;; {
    if @async.is_being_cancelled() {
      return prepend_cleanup_failures(
        @Concurrent.Outcome::Interrupted(
          @Concurrent.CancelReason::UserRequested(
            "cancelled before retry_or_else attempt",
          ),
        ),
        accumulated_cleanups,
        "Schedule::retry_or_else",
      )
    }
    let outcome = run_action_safely("Schedule::retry_or_else", action)
    match outcome {
      Success(v) => return @Concurrent.Outcome::Success(v)
      Interrupted(r) =>
        return prepend_cleanup_failures(
          @Concurrent.Outcome::Interrupted(r),
          accumulated_cleanups,
          "Schedule::retry_or_else",
        )
      InterruptedWithCleanup(r, fs) =>
        return prepend_cleanup_failures(
          @Concurrent.Outcome::InterruptedWithCleanup(r, fs),
          accumulated_cleanups,
          "Schedule::retry_or_else",
        )
      Defect(d) =>
        return prepend_cleanup_failures(
          @Concurrent.Outcome::Defect(d),
          accumulated_cleanups,
          "Schedule::retry_or_else",
        )
      Failure(err) | FailureWithCleanup(err, _) => {
        if outcome is FailureWithCleanup(_, fs) {
          for cf in fs {
            accumulated_cleanups.push(cf)
          }
        }
        if @async.is_being_cancelled() {
          return prepend_cleanup_failures(
            @Concurrent.Outcome::Interrupted(
              @Concurrent.CancelReason::UserRequested(
                "cancelled before retry_or_else step",
              ),
            ),
            accumulated_cleanups,
            "Schedule::retry_or_else",
          )
        }
        match driver.step(get_now(), err) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return prepend_cleanup_failures(
                @Concurrent.Outcome::Interrupted(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled before retry_or_else backoff",
                  ),
                ),
                accumulated_cleanups,
                "Schedule::retry_or_else",
              )
            }
            if !sleeper(delay) || @async.is_being_cancelled() {
              return prepend_cleanup_failures(
                @Concurrent.Outcome::Interrupted(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled during retry_or_else backoff",
                  ),
                ),
                accumulated_cleanups,
                "Schedule::retry_or_else",
              )
            }
          }
          Done(last_out) => {
            let fallback_out = run_action_safely(
              "Schedule::retry_or_else.fallback",
              () => or_else(err, last_out),
            )
            return prepend_cleanup_failures(
              fallback_out, accumulated_cleanups, "Schedule::retry_or_else",
            )
          }
        }
      }
    }
  }
}

///|
/// Retry `action` immediately up to `max_retries` times, optionally filtered by `while_`.
pub async fn[A, E] retry_times(
  max_retries : Int32,
  action : async () -> @Concurrent.Outcome[A, E],
  while_? : (E) -> Bool,
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[A, E] noraise {
  let base : StepSchedule[Int32, E] = StepSchedule::recurs(max_retries)
  let policy = match while_ {
    Some(pred) => base.while_input(pred)
    None => base
  }
  retry(policy, action, now_ms?, sleep_ms?, clock?)
}

///|
/// Repeatedly execute `action` on `Success` according to `schedule`, returning
/// the schedule's final output `Out` upon completion or the first non-success outcome.
pub async fn[A, E, Out] repeat(
  schedule : StepSchedule[Out, A],
  action : async () -> @Concurrent.Outcome[A, E],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[Out, E] noraise {
  let get_now = resolve_now_ms(now_ms, clock)
  let sleeper = resolve_sleep_ms(sleep_ms, clock)
  let driver = schedule.to_driver()
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "cancelled before repeat attempt",
        ),
      )
    }
    match run_action_safely("Schedule::repeat", action) {
      Success(value) => {
        if @async.is_being_cancelled() {
          return @Concurrent.Outcome::Interrupted(
            @Concurrent.CancelReason::UserRequested(
              "cancelled before repeat step",
            ),
          )
        }
        match driver.step(get_now(), value) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled before repeat sleep",
                ),
              )
            }
            if !sleeper(delay) || @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled during repeat sleep",
                ),
              )
            }
          }
          Done(final_out) => return @Concurrent.Outcome::Success(final_out)
        }
      }
      Failure(e) => return @Concurrent.Outcome::Failure(e)
      FailureWithCleanup(e, fs) =>
        return @Concurrent.Outcome::FailureWithCleanup(e, fs)
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, fs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
    }
  }
}

///|
/// Repeatedly execute `action` according to `schedule` while `predicate(value)` holds.
pub async fn[A, E, Out] repeat_while(
  schedule : StepSchedule[Out, A],
  predicate : (A) -> Bool,
  action : async () -> @Concurrent.Outcome[A, E],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[Out, E] noraise {
  repeat(schedule.while_input(predicate), action, now_ms?, sleep_ms?, clock?)
}

///|
/// Repeatedly execute `action` according to `schedule`; if `action` fails with a typed
/// error, invoke `or_else(err, last_schedule_output)` as a fallback.
pub async fn[A, E, E2, Out] repeat_or_else(
  schedule : StepSchedule[Out, A],
  action : async () -> @Concurrent.Outcome[A, E],
  or_else : async (E, Out?) -> @Concurrent.Outcome[Out, E2],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[Out, E2] noraise {
  let get_now = resolve_now_ms(now_ms, clock)
  let sleeper = resolve_sleep_ms(sleep_ms, clock)
  let driver = schedule.to_driver()
  let mut last_out : Out? = None
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "cancelled before repeat_or_else attempt",
        ),
      )
    }
    match run_action_safely("Schedule::repeat_or_else", action) {
      Success(value) => {
        if @async.is_being_cancelled() {
          return @Concurrent.Outcome::Interrupted(
            @Concurrent.CancelReason::UserRequested(
              "cancelled before repeat_or_else step",
            ),
          )
        }
        match driver.step(get_now(), value) {
          Continue(out, delay) => {
            last_out = Some(out)
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled before repeat_or_else sleep",
                ),
              )
            }
            if !sleeper(delay) || @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled during repeat_or_else sleep",
                ),
              )
            }
          }
          Done(final_out) => return @Concurrent.Outcome::Success(final_out)
        }
      }
      Failure(err) =>
        return run_action_safely("Schedule::repeat_or_else.fallback", () => {
          or_else(err, last_out)
        })
      FailureWithCleanup(err, fs) => {
        let fallback_out = run_action_safely(
          "Schedule::repeat_or_else.fallback",
          () => or_else(err, last_out),
        )
        return prepend_cleanup_failures(
          fallback_out, fs, "Schedule::repeat_or_else",
        )
      }
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, fs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
    }
  }
}

///|
/// Retry `action` on typed failures (`Failure` / `FailureWithCleanup`) according to
/// async-effectful `schedule`, using `clock` (default `@Async.AsyncClock::live()`)
/// for timestamps and backoff sleeps. Defects and interruptions never retry.
pub async fn[A, E, Out] retry_async(
  schedule : AsyncSchedule[Out, E],
  action : async () -> @Concurrent.Outcome[A, E],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Concurrent.Outcome[A, E] noraise {
  let driver = schedule.to_driver()
  let accumulated_cleanups : Array[@Concurrent.CleanupFailure] = []
  for ;; {
    if @async.is_being_cancelled() {
      return prepend_cleanup_failures(
        @Concurrent.Outcome::Interrupted(
          @Concurrent.CancelReason::UserRequested(
            "cancelled before retry_async attempt",
          ),
        ),
        accumulated_cleanups,
        "Schedule::retry_async",
      )
    }
    let outcome = run_action_safely("Schedule::retry_async", action)
    match outcome {
      Success(_) => return outcome
      Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
        return prepend_cleanup_failures(
          outcome, accumulated_cleanups, "Schedule::retry_async",
        )
      Failure(err) | FailureWithCleanup(err, _) => {
        if outcome is FailureWithCleanup(_, fs) {
          for cf in fs {
            accumulated_cleanups.push(cf)
          }
        }
        if @async.is_being_cancelled() {
          return prepend_cleanup_failures(
            @Concurrent.Outcome::Interrupted(
              @Concurrent.CancelReason::UserRequested(
                "cancelled before retry_async step",
              ),
            ),
            accumulated_cleanups,
            "Schedule::retry_async",
          )
        }
        match driver.step(clock.now_ms(), err) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return prepend_cleanup_failures(
                @Concurrent.Outcome::Interrupted(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled before retry_async backoff",
                  ),
                ),
                accumulated_cleanups,
                "Schedule::retry_async",
              )
            }
            if !clock.sleep_ms(delay) || @async.is_being_cancelled() {
              return prepend_cleanup_failures(
                @Concurrent.Outcome::Interrupted(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled during retry_async backoff",
                  ),
                ),
                accumulated_cleanups,
                "Schedule::retry_async",
              )
            }
          }
          Done(_) => {
            if @async.is_being_cancelled() {
              return prepend_cleanup_failures(
                @Concurrent.Outcome::Interrupted(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled during retry_async step",
                  ),
                ),
                accumulated_cleanups,
                "Schedule::retry_async",
              )
            }
            return if accumulated_cleanups.is_empty() {
              @Concurrent.Outcome::Failure(err)
            } else {
              @Concurrent.Outcome::FailureWithCleanup(
                err,
                accumulated_cleanups.copy(),
              )
            }
          }
        }
      }
    }
  }
}

///|
/// Repeatedly execute `action` on `Success` according to async-effectful `schedule`,
/// using `clock` (default `@Async.AsyncClock::live()`). Returns the schedule's final
/// output `Out` upon completion or the first non-success outcome.
pub async fn[A, E, Out] repeat_async(
  schedule : AsyncSchedule[Out, A],
  action : async () -> @Concurrent.Outcome[A, E],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Concurrent.Outcome[Out, E] noraise {
  let driver = schedule.to_driver()
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "cancelled before repeat_async attempt",
        ),
      )
    }
    match run_action_safely("Schedule::repeat_async", action) {
      Success(value) => {
        if @async.is_being_cancelled() {
          return @Concurrent.Outcome::Interrupted(
            @Concurrent.CancelReason::UserRequested(
              "cancelled before repeat_async step",
            ),
          )
        }
        match driver.step(clock.now_ms(), value) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled before repeat_async sleep",
                ),
              )
            }
            if !clock.sleep_ms(delay) || @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled during repeat_async sleep",
                ),
              )
            }
          }
          Done(final_out) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled during repeat_async step",
                ),
              )
            }
            return @Concurrent.Outcome::Success(final_out)
          }
        }
      }
      Failure(e) => return @Concurrent.Outcome::Failure(e)
      FailureWithCleanup(e, fs) =>
        return @Concurrent.Outcome::FailureWithCleanup(e, fs)
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, fs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
    }
  }
}

///|
/// Pipeline helper (`task |> @Schedule.retry_task_async(schedule, clock=...)`) that retries
/// typed failures of `task` according to async-effectful `schedule` on `clock`, preserving
/// lossless `@Concurrent.Exit[A, E]` causes. Like Effect's `retry`, a cause holding a
/// defect is never retried and a pure interruption is not retried, while a typed failure
/// next to an interruption is (cancellation of the retrying fiber still stops it).
pub fn[A, E, Out] retry_task_async(
  task : @Async.Task[A, E],
  schedule : AsyncSchedule[Out, E],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Async.Task[A, E] {
  @Async.Task::make(async fn() -> @Concurrent.Exit[A, E] {
    let driver = schedule.to_driver()
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          @Concurrent.CancelReason::UserRequested(
            "cancelled before retry_task attempt",
          ),
        )
      }
      let ex = task.run()
      match ex {
        ExitSuccess(_) => return ex
        ExitFailure(cause) => {
          if cause.has_dies() {
            return ex
          }
          match cause.find_fail() {
            None => return ex
            Some(err) => {
              if @async.is_being_cancelled() {
                return @Concurrent.Exit::interrupt(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled before retry_task step",
                  ),
                )
              }
              match driver.step(clock.now_ms(), err) {
                Continue(_, delay) => {
                  if @async.is_being_cancelled() {
                    return @Concurrent.Exit::interrupt(
                      @Concurrent.CancelReason::UserRequested(
                        "cancelled before retry_task backoff",
                      ),
                    )
                  }
                  if !clock.sleep_ms(delay) || @async.is_being_cancelled() {
                    return @Concurrent.Exit::interrupt(
                      @Concurrent.CancelReason::UserRequested(
                        "cancelled during retry_task backoff",
                      ),
                    )
                  }
                }
                Done(_) => {
                  if @async.is_being_cancelled() {
                    return @Concurrent.Exit::interrupt(
                      @Concurrent.CancelReason::UserRequested(
                        "cancelled during retry_task step",
                      ),
                    )
                  }
                  return ex
                }
              }
            }
          }
        }
      }
    }
  })
}

///|
/// Pipeline helper (`task |> @Schedule.retry_task(schedule, clock=...)`) that retries
/// typed failures of `task` according to `schedule` on `clock`.
pub fn[A, E, Out] retry_task(
  task : @Async.Task[A, E],
  schedule : StepSchedule[Out, E],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Async.Task[A, E] {
  retry_task_async(task, schedule.to_async(), clock~)
}

///|
/// Pipeline helper (`task |> @Schedule.repeat_task_async(schedule, clock=...)`) that
/// repeatedly executes `task` on success according to async-effectful `schedule` on `clock`,
/// settling to the final schedule output `Out` or preserving the first failure cause.
pub fn[A, E, Out] repeat_task_async(
  task : @Async.Task[A, E],
  schedule : AsyncSchedule[Out, A],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Async.Task[Out, E] {
  @Async.Task::make(async fn() -> @Concurrent.Exit[Out, E] {
    let driver = schedule.to_driver()
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          @Concurrent.CancelReason::UserRequested(
            "cancelled before repeat_task attempt",
          ),
        )
      }
      match task.run() {
        ExitSuccess(value) => {
          if @async.is_being_cancelled() {
            return @Concurrent.Exit::interrupt(
              @Concurrent.CancelReason::UserRequested(
                "cancelled before repeat_task step",
              ),
            )
          }
          match driver.step(clock.now_ms(), value) {
            Continue(_, delay) => {
              if @async.is_being_cancelled() {
                return @Concurrent.Exit::interrupt(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled before repeat_task sleep",
                  ),
                )
              }
              if !clock.sleep_ms(delay) || @async.is_being_cancelled() {
                return @Concurrent.Exit::interrupt(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled during repeat_task sleep",
                  ),
                )
              }
            }
            Done(final_out) => {
              if @async.is_being_cancelled() {
                return @Concurrent.Exit::interrupt(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled during repeat_task step",
                  ),
                )
              }
              return @Concurrent.Exit::succeed(final_out)
            }
          }
        }
        ExitFailure(cause) => return @Concurrent.Exit::fail_cause(cause)
      }
    }
  })
}

///|
/// Pipeline helper (`task |> @Schedule.repeat_task(schedule, clock=...)`) that
/// repeatedly executes `task` on success according to `schedule` on `clock`.
pub fn[A, E, Out] repeat_task(
  task : @Async.Task[A, E],
  schedule : StepSchedule[Out, A],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Async.Task[Out, E] {
  repeat_task_async(task, schedule.to_async(), clock~)
}

///|
/// Pipeline helper (`task |> @Schedule.retry_task_while(schedule, predicate, clock=...)`)
/// that retries typed failures of `task` according to `schedule` only while `predicate(err)`
/// returns `true`, preserving lossless `@Concurrent.Exit[A, E]` causes.
pub fn[A, E, Out] retry_task_while(
  task : @Async.Task[A, E],
  schedule : StepSchedule[Out, E],
  predicate : (E) -> Bool,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Async.Task[A, E] {
  retry_task(task, schedule.while_input(predicate), clock~)
}

///|
/// Pipeline helper (`task |> @Schedule.retry_task_or_else(schedule, or_else, clock=...)`)
/// that retries typed failures of `task` according to `schedule` on `clock`, and if retries
/// are exhausted invokes `or_else(last_error, last_schedule_output)`.
/// Defects and interruptions propagate without invoking `or_else`.
pub fn[A, E, E2, Out] retry_task_or_else(
  task : @Async.Task[A, E],
  schedule : StepSchedule[Out, E],
  or_else : (E, Out) -> @Async.Task[A, E2],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Async.Task[A, E2] {
  @Async.Task::make(async fn() -> @Concurrent.Exit[A, E2] {
    let driver = schedule.to_driver()
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          @Concurrent.CancelReason::UserRequested(
            "cancelled before retry_task_or_else attempt",
          ),
        )
      }
      match task.run() {
        ExitSuccess(v) => return @Concurrent.Exit::succeed(v)
        ExitFailure(cause) => {
          if cause.has_dies() {
            return ExitFailure(recast_cause_non_failures(cause))
          }
          match cause.find_fail() {
            None => return ExitFailure(recast_cause_non_failures(cause))
            Some(err) => {
              if @async.is_being_cancelled() {
                return @Concurrent.Exit::interrupt(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled before retry_task_or_else step",
                  ),
                )
              }
              match driver.step(clock.now_ms(), err) {
                Continue(_, delay) => {
                  if @async.is_being_cancelled() {
                    return @Concurrent.Exit::interrupt(
                      @Concurrent.CancelReason::UserRequested(
                        "cancelled before retry_task_or_else backoff",
                      ),
                    )
                  }
                  if !clock.sleep_ms(delay) || @async.is_being_cancelled() {
                    return @Concurrent.Exit::interrupt(
                      @Concurrent.CancelReason::UserRequested(
                        "cancelled during retry_task_or_else backoff",
                      ),
                    )
                  }
                }
                Done(last_out) =>
                  if @async.is_being_cancelled() {
                    return @Concurrent.Exit::interrupt(
                      @Concurrent.CancelReason::UserRequested(
                        "cancelled before retry_task_or_else fallback",
                      ),
                    )
                  } else {
                    return or_else(err, last_out).run()
                  }
              }
            }
          }
        }
      }
    }
  })
}

///|
/// Pipeline helper (`task |> @Schedule.repeat_task_while(schedule, predicate, clock=...)`)
/// that repeatedly executes `task` according to `schedule` on `clock` while `predicate(value)` holds.
pub fn[A, E, Out] repeat_task_while(
  task : @Async.Task[A, E],
  schedule : StepSchedule[Out, A],
  predicate : (A) -> Bool,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Async.Task[Out, E] {
  repeat_task(task, schedule.while_input(predicate), clock~)
}

///|
/// Pipeline helper (`task |> @Schedule.repeat_task_or_else(schedule, or_else, clock=...)`)
/// that repeatedly executes `task` according to `schedule` on `clock`; if `task` fails
/// with a typed domain error, invokes `or_else(err, last_schedule_output)` as a fallback.
/// Defects and interruptions propagate without invoking `or_else`.
pub fn[A, E, E2, Out] repeat_task_or_else(
  task : @Async.Task[A, E],
  schedule : StepSchedule[Out, A],
  or_else : (E, Out?) -> @Async.Task[Out, E2],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Async.Task[Out, E2] {
  @Async.Task::make(async fn() -> @Concurrent.Exit[Out, E2] {
    let driver = schedule.to_driver()
    let mut last_out : Out? = None
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          @Concurrent.CancelReason::UserRequested(
            "cancelled before repeat_task_or_else attempt",
          ),
        )
      }
      match task.run() {
        ExitSuccess(value) => {
          if @async.is_being_cancelled() {
            return @Concurrent.Exit::interrupt(
              @Concurrent.CancelReason::UserRequested(
                "cancelled before repeat_task_or_else step",
              ),
            )
          }
          match driver.step(clock.now_ms(), value) {
            Continue(out, delay) => {
              last_out = Some(out)
              if @async.is_being_cancelled() {
                return @Concurrent.Exit::interrupt(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled before repeat_task_or_else sleep",
                  ),
                )
              }
              if !clock.sleep_ms(delay) || @async.is_being_cancelled() {
                return @Concurrent.Exit::interrupt(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled during repeat_task_or_else sleep",
                  ),
                )
              }
            }
            Done(final_out) => return @Concurrent.Exit::succeed(final_out)
          }
        }
        ExitFailure(cause) => {
          if cause.has_dies() {
            return ExitFailure(recast_cause_non_failures(cause))
          }
          match cause.find_fail() {
            Some(err) =>
              if @async.is_being_cancelled() {
                return @Concurrent.Exit::interrupt(
                  @Concurrent.CancelReason::UserRequested(
                    "cancelled before repeat_task_or_else fallback",
                  ),
                )
              } else {
                return or_else(err, last_out).run()
              }
            None => return ExitFailure(recast_cause_non_failures(cause))
          }
        }
      }
    }
  })
}

///|
async fn wait_retry_watch_or_sleep(
  watch : @Stm.RetryWatch,
  delay_ms : Int64,
  clock : @Async.AsyncClock,
) -> Bool noraise {
  if @async.is_being_cancelled() {
    return false
  }
  if delay_ms <= 0L {
    let paused = @async.handle_cancellation(() => @async.pause()) catch {
      _ => None
    }
    return paused is Some(_) && !@async.is_being_cancelled()
  }
  if watch.is_empty() {
    return clock.sleep_ms(delay_ms)
  }
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let unsub = watch.subscribe(() => ignore(gate.succeed(())))
  defer unsub()
  if gate.is_done() {
    return !@async.is_being_cancelled()
  }
  let completed = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let sleep_task = group.spawn(allow_failure=true, () => {
        ignore(clock.sleep_ms(delay_ms))
        ignore(gate.succeed(()))
      })
      ignore(gate.wait())
      sleep_task.cancel()
    })
    true
  }) catch {
    _ => None
  }
  match completed {
    Some(true) => !@async.is_being_cancelled()
    _ => false
  }
}

///|
/// Execute an optimistic STM transaction using `@Stm.run_tx_watch` and retry
/// `Conflict` / `Retry` outcomes according to `schedule` and `clock`
/// (default `@Async.AsyncClock::live()`). Passes the 1-based retry attempt count
/// as schedule input; on `Retry` with watched `TxRef`s, wakes early if any read
/// `TxRef` commits before the scheduled backoff expires and cleans up all waiters
/// on cancellation.
pub async fn[A, Out] atomically_scheduled(
  schedule : StepSchedule[Out, Int32],
  body : (@Stm.TxJournal) -> A,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> @Concurrent.Outcome[A, String] noraise {
  let driver = schedule.to_driver()
  let mut attempts = 0
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "stm atomically_scheduled cancelled",
        ),
      )
    }
    let (status, watch) = @Stm.run_tx_watch(body)
    match status {
      Committed(v) => return @Concurrent.Outcome::Success(v)
      Aborted => return @Concurrent.Outcome::Failure("stm transaction aborted")
      Conflict => {
        attempts = attempts + 1
        match driver.step(clock.now_ms(), attempts) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "stm atomically_scheduled conflict wait cancelled",
                ),
              )
            }
            let ok = if delay <= 0L {
              let paused = @async.handle_cancellation(() => @async.pause()) catch {
                _ => None
              }
              paused is Some(_) && !@async.is_being_cancelled()
            } else {
              clock.sleep_ms(delay) && !@async.is_being_cancelled()
            }
            if !ok {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "stm atomically_scheduled conflict backoff cancelled",
                ),
              )
            }
          }
          Done(_) =>
            return @Concurrent.Outcome::Failure(
              "stm schedule exhausted after \{attempts} retries (conflict)",
            )
        }
      }
      Retry => {
        attempts = attempts + 1
        match driver.step(clock.now_ms(), attempts) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "stm atomically_scheduled retry wait cancelled",
                ),
              )
            }
            if !wait_retry_watch_or_sleep(watch, delay, clock) {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "stm atomically_scheduled retry backoff cancelled",
                ),
              )
            }
          }
          Done(_) =>
            return @Concurrent.Outcome::Failure(
              "stm schedule exhausted after \{attempts} retries",
            )
        }
      }
    }
  }
}
