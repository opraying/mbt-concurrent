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
/// Retry `action` on typed failures (`Failure` / `FailureWithCleanup`) according to
/// `schedule`. Defects and interruptions never retry. Checks `@async.is_being_cancelled()`
/// before every attempt and retry wait so cancellation unwinds immediately with 0 hung timers.
pub async fn[A, E, Out] retry(
  schedule : StepSchedule[Out, E],
  action : async () -> @Concurrent.Outcome[A, E],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
) -> @Concurrent.Outcome[A, E] noraise {
  let clock = match now_ms {
    Some(f) => f
    None => @async.now
  }
  let sleeper = match sleep_ms {
    Some(f) => f
    None => default_sleep_ms
  }
  let driver = schedule.to_driver()
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "cancelled before retry attempt",
        ),
      )
    }
    let outcome = run_action_safely("Schedule::retry", action)
    match outcome {
      Success(_) | Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
        return outcome
      Failure(err) | FailureWithCleanup(err, _) => {
        if @async.is_being_cancelled() {
          return @Concurrent.Outcome::Interrupted(
            @Concurrent.CancelReason::UserRequested(
              "cancelled before retry step",
            ),
          )
        }
        match driver.step(clock(), err) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled before retry backoff",
                ),
              )
            }
            if !sleeper(delay) || @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled during retry backoff",
                ),
              )
            }
          }
          Done(_) => return outcome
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
) -> @Concurrent.Outcome[A, E] noraise {
  retry(schedule.while_input(predicate), action, now_ms?, sleep_ms?)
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
) -> @Concurrent.Outcome[A, E2] noraise {
  let clock = match now_ms {
    Some(f) => f
    None => @async.now
  }
  let sleeper = match sleep_ms {
    Some(f) => f
    None => default_sleep_ms
  }
  let driver = schedule.to_driver()
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "cancelled before retry_or_else attempt",
        ),
      )
    }
    match run_action_safely("Schedule::retry_or_else", action) {
      Success(v) => return @Concurrent.Outcome::Success(v)
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, fs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
      Failure(err) | FailureWithCleanup(err, _) => {
        if @async.is_being_cancelled() {
          return @Concurrent.Outcome::Interrupted(
            @Concurrent.CancelReason::UserRequested(
              "cancelled before retry_or_else step",
            ),
          )
        }
        match driver.step(clock(), err) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled before retry_or_else backoff",
                ),
              )
            }
            if !sleeper(delay) || @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled during retry_or_else backoff",
                ),
              )
            }
          }
          Done(last_out) =>
            return run_action_safely("Schedule::retry_or_else.fallback", () => {
              or_else(err, last_out)
            })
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
) -> @Concurrent.Outcome[A, E] noraise {
  let base : StepSchedule[Int32, E] = StepSchedule::recurs(max_retries)
  let policy = match while_ {
    Some(pred) => base.while_input(pred)
    None => base
  }
  retry(policy, action, now_ms?, sleep_ms?)
}

///|
/// Repeatedly execute `action` on `Success` according to `schedule`, returning
/// the schedule's final output `Out` upon completion or the first non-success outcome.
pub async fn[A, E, Out] repeat(
  schedule : StepSchedule[Out, A],
  action : async () -> @Concurrent.Outcome[A, E],
  now_ms? : () -> Int64,
  sleep_ms? : async (Int64) -> Bool noraise,
) -> @Concurrent.Outcome[Out, E] noraise {
  let clock = match now_ms {
    Some(f) => f
    None => @async.now
  }
  let sleeper = match sleep_ms {
    Some(f) => f
    None => default_sleep_ms
  }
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
        match driver.step(clock(), value) {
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
) -> @Concurrent.Outcome[Out, E] noraise {
  repeat(schedule.while_input(predicate), action, now_ms?, sleep_ms?)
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
) -> @Concurrent.Outcome[Out, E2] noraise {
  let clock = match now_ms {
    Some(f) => f
    None => @async.now
  }
  let sleeper = match sleep_ms {
    Some(f) => f
    None => default_sleep_ms
  }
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
        match driver.step(clock(), value) {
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
      Failure(err) | FailureWithCleanup(err, _) =>
        return run_action_safely("Schedule::repeat_or_else.fallback", () => {
          or_else(err, last_out)
        })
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
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested(
          "cancelled before retry_async attempt",
        ),
      )
    }
    let outcome = run_action_safely("Schedule::retry_async", action)
    match outcome {
      Success(_) | Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
        return outcome
      Failure(err) | FailureWithCleanup(err, _) => {
        if @async.is_being_cancelled() {
          return @Concurrent.Outcome::Interrupted(
            @Concurrent.CancelReason::UserRequested(
              "cancelled before retry_async step",
            ),
          )
        }
        match driver.step(clock.now_ms(), err) {
          Continue(_, delay) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled before retry_async backoff",
                ),
              )
            }
            if !clock.sleep_ms(delay) || @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled during retry_async backoff",
                ),
              )
            }
          }
          Done(_) => {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                @Concurrent.CancelReason::UserRequested(
                  "cancelled during retry_async step",
                ),
              )
            }
            return outcome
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
/// lossless `@Concurrent.Exit[A, E]` causes and never retrying defects or interruptions.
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
          if cause.find_die() is Some(_) || cause.has_interrupt() {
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
