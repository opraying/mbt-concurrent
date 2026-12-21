/// - **Overlay**: raii-async — Bounded concurrency operators (`Concurrency`, `for_each_concurrent`, `all_validate`, `race_all`, timeouts) and deterministic virtual-time `AsyncClock`.

///|
priv suberror ConcurrentOpAbort

///|
priv suberror RaceWinnerFound

///|
/// Concurrency policy controlling how concurrent collection operators schedule work.
/// - `Unbounded`: spawns one task per item.
/// - `Bounded(n)`: uses a fixed worker pool of at most `n` tasks (zero task explosion on large inputs).
/// - `Sequential_`: executes items strictly one at a time in order.
/// - `Inherit`: delegates to an ambient or fallback policy (resolving to `Unbounded` by default).
#derive(Eq, @debug.Debug)
pub(all) enum Concurrency {
  Unbounded
  Bounded(Int32)
  Sequential_
  Inherit
}

///|
pub impl Show for Concurrency with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Concurrency with Show::{output}

///|
/// Resolve `Inherit` to `fallback` (default `Unbounded`); concrete policies return themselves.
pub fn Concurrency::resolve(
  self : Concurrency,
  fallback~ : Concurrency = Unbounded,
) -> Concurrency {
  match self {
    Inherit =>
      match fallback {
        Inherit => Unbounded
        other => other
      }
    other => other
  }
}

///|
fn resolve_worker_count(item_count : Int32, concurrency : Concurrency) -> Int32 {
  if item_count <= 0 {
    return 0
  }
  match concurrency.resolve() {
    Sequential_ => 1
    Bounded(limit) =>
      if limit <= 1 {
        1
      } else if limit < item_count {
        limit
      } else {
        item_count
      }
    Unbounded | Inherit => item_count
  }
}

///|
fn[A, B, E] recast_non_success(
  out : @Concurrent.Outcome[A, E],
  location : String,
) -> @Concurrent.Outcome[B, E] {
  match out {
    Success(_) =>
      @Concurrent.Outcome::Defect({
        message: "unexpected success in failure recast",
        location,
      })
    Failure(e) => @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, fs) => @Concurrent.Outcome::FailureWithCleanup(e, fs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, fs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Run `f(item, index)` over `items` respecting `concurrency` with fail-fast sibling
/// cancellation and strict output index ordering.
/// Under `Bounded(k)`, spawns at most `min(k, items.length())` worker tasks regardless
/// of input size, avoiding unbounded coroutine allocation on large inputs.
pub async fn[A, B, E] for_each_concurrent(
  items : ArrayView[A],
  concurrency~ : Concurrency = Unbounded,
  f : async (A, Int32) -> @Concurrent.Outcome[B, E],
) -> @Concurrent.Outcome[Array[B], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("for_each_concurrent cancelled before start"),
    )
  }
  let n = items.length()
  if n == 0 {
    return @Concurrent.Outcome::Success([])
  }
  let workers = resolve_worker_count(n, concurrency)
  if workers == 1 {
    let out : Array[B] = []
    for i in 0..<n {
      if @async.is_being_cancelled() {
        return @Concurrent.Outcome::Interrupted(
          UserRequested("for_each_concurrent cancelled"),
        )
      }
      let step : @Concurrent.Outcome[B, E]? = @async.handle_cancellation(() => {
        f(items[i], i)
      }) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "for_each_concurrent item \{i} raised: \{@debug.to_string(err)}",
              location: "Async::for_each_concurrent",
            }),
          )
      }
      match step {
        Some(Success(v)) => out.push(v)
        Some(other) =>
          return recast_non_success(other, "Async::for_each_concurrent")
        None =>
          return @Concurrent.Outcome::Interrupted(
            UserRequested("for_each_concurrent cancelled"),
          )
      }
    }
    return @Concurrent.Outcome::Success(out)
  }
  let slots : Array[B?] = Array::make(n, None)
  let next_idx : Ref[Int32] = { val: 0, }
  let first_failure : Ref[@Concurrent.Outcome[Array[B], E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for _w in 0..<workers {
        group.spawn_bg(() => {
          for ;; {
            if first_failure.val is Some(_) || @async.is_being_cancelled() {
              break
            }
            let idx = next_idx.val
            if idx >= n {
              break
            }
            next_idx.val = idx + 1
            let res_opt : @Concurrent.Outcome[B, E]? = @async.handle_cancellation(() => {
                f(items[idx], idx)
              },
            ) catch {
              err =>
                Some(
                  @Concurrent.Outcome::Defect({
                    message: "for_each_concurrent item \{idx} raised: \{@debug.to_string(err)}",
                    location: "Async::for_each_concurrent",
                  }),
                )
            }
            match res_opt {
              None => break
              Some(Success(v)) => slots[idx] = Some(v)
              Some(other) => {
                if first_failure.val is None {
                  first_failure.val = Some(
                    recast_non_success(other, "Async::for_each_concurrent"),
                  )
                }
                raise ConcurrentOpAbort
              }
            }
          }
        })
      }
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_failure.val is None {
        first_failure.val = Some(
          @Concurrent.Outcome::Defect({
            message: "for_each_concurrent group raised: \{@debug.to_string(err)}",
            location: "Async::for_each_concurrent",
          }),
        )
      }
      Some(())
    }
  }
  if status is None ||
    (@async.is_being_cancelled() && first_failure.val is None) {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("for_each_concurrent cancelled"),
    )
  }
  match first_failure.val {
    Some(fail_out) => fail_out
    None => {
      let values : Array[B] = []
      for i in 0..<n {
        match slots[i] {
          Some(v) => values.push(v)
          None =>
            return @Concurrent.Outcome::Defect({
              message: "missing result slot \{i}",
              location: "Async::for_each_concurrent",
            })
        }
      }
      @Concurrent.Outcome::Success(values)
    }
  }
}

///|
/// Run `f(item, index)` over `items` respecting `concurrency`, discarding unit results
/// without allocating an output array, with fail-fast sibling cancellation.
pub async fn[A, E] for_each_discard_concurrent(
  items : ArrayView[A],
  concurrency~ : Concurrency = Unbounded,
  f : async (A, Int32) -> @Concurrent.Outcome[Unit, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("for_each_discard_concurrent cancelled before start"),
    )
  }
  let n = items.length()
  if n == 0 {
    return @Concurrent.Outcome::Success(())
  }
  let workers = resolve_worker_count(n, concurrency)
  if workers == 1 {
    for i in 0..<n {
      if @async.is_being_cancelled() {
        return @Concurrent.Outcome::Interrupted(
          UserRequested("for_each_discard_concurrent cancelled"),
        )
      }
      let step : @Concurrent.Outcome[Unit, E]? = @async.handle_cancellation(() => {
        f(items[i], i)
      }) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "for_each_discard_concurrent item \{i} raised: \{@debug.to_string(err)}",
              location: "Async::for_each_discard_concurrent",
            }),
          )
      }
      match step {
        Some(Success(_)) => ()
        Some(other) => return other
        None =>
          return @Concurrent.Outcome::Interrupted(
            UserRequested("for_each_discard_concurrent cancelled"),
          )
      }
    }
    return @Concurrent.Outcome::Success(())
  }
  let next_idx : Ref[Int32] = { val: 0, }
  let first_failure : Ref[@Concurrent.Outcome[Unit, E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for _w in 0..<workers {
        group.spawn_bg(() => {
          for ;; {
            if first_failure.val is Some(_) || @async.is_being_cancelled() {
              break
            }
            let idx = next_idx.val
            if idx >= n {
              break
            }
            next_idx.val = idx + 1
            let res_opt : @Concurrent.Outcome[Unit, E]? = @async.handle_cancellation(() => {
                f(items[idx], idx)
              },
            ) catch {
              err =>
                Some(
                  @Concurrent.Outcome::Defect({
                    message: "for_each_discard_concurrent item \{idx} raised: \{@debug.to_string(err)}",
                    location: "Async::for_each_discard_concurrent",
                  }),
                )
            }
            match res_opt {
              None => break
              Some(Success(_)) => ()
              Some(other) => {
                if first_failure.val is None {
                  first_failure.val = Some(other)
                }
                raise ConcurrentOpAbort
              }
            }
          }
        })
      }
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_failure.val is None {
        first_failure.val = Some(
          @Concurrent.Outcome::Defect({
            message: "for_each_discard_concurrent group raised: \{@debug.to_string(err)}",
            location: "Async::for_each_discard_concurrent",
          }),
        )
      }
      Some(())
    }
  }
  if status is None ||
    (@async.is_being_cancelled() && first_failure.val is None) {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("for_each_discard_concurrent cancelled"),
    )
  }
  match first_failure.val {
    Some(fail_out) => fail_out
    None => @Concurrent.Outcome::Success(())
  }
}

///|
/// Execute `tasks` concurrently under `concurrency` with fail-fast sibling cancellation,
/// returning all results in input order on full success.
pub async fn[A, E] all_concurrent(
  tasks : ArrayView[async () -> @Concurrent.Outcome[A, E]],
  concurrency~ : Concurrency = Unbounded,
) -> @Concurrent.Outcome[Array[A], E] noraise {
  for_each_concurrent(tasks, concurrency~, (task, _idx) => task())
}

///|
/// Execute all `tasks` respecting `concurrency` WITHOUT fail-fast cancellation,
/// accumulating EVERY failure into a single lossless `@Concurrent.Cause[E]` in input order.
pub async fn[A, E] all_validate(
  tasks : ArrayView[async () -> @Concurrent.Outcome[A, E]],
  concurrency~ : Concurrency = Unbounded,
) -> @Concurrent.Exit[Array[A], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("all_validate cancelled before start"),
    )
  }
  let n = tasks.length()
  if n == 0 {
    return @Concurrent.Exit::succeed([])
  }
  let slots : Array[@Concurrent.Outcome[A, E]?] = Array::make(n, None)
  let workers = resolve_worker_count(n, concurrency)
  let cancelled : Ref[Bool] = { val: false, }
  if workers == 1 {
    for i in 0..<n {
      if @async.is_being_cancelled() {
        cancelled.val = true
        break
      }
      let step : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
        tasks[i]()
      }) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "all_validate task \{i} raised: \{@debug.to_string(err)}",
              location: "Async::all_validate",
            }),
          )
      }
      match step {
        Some(o) => slots[i] = Some(o)
        None => {
          cancelled.val = true
          break
        }
      }
    }
  } else {
    let next_idx : Ref[Int32] = { val: 0, }
    let status = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        for _w in 0..<workers {
          group.spawn_bg(() => {
            for ;; {
              if @async.is_being_cancelled() {
                break
              }
              let idx = next_idx.val
              if idx >= n {
                break
              }
              next_idx.val = idx + 1
              let out_opt : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
                  tasks[idx]()
                },
              ) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "all_validate task \{idx} raised: \{@debug.to_string(err)}",
                      location: "Async::all_validate",
                    }),
                  )
              }
              match out_opt {
                None => {
                  cancelled.val = true
                  break
                }
                Some(out) => slots[idx] = Some(out)
              }
            }
          })
        }
      })
    }) catch {
      _ => Some(())
    }
    if status is None {
      cancelled.val = true
    }
  }
  if cancelled.val {
    let mut cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
    for i in 0..<n {
      match slots[i] {
        Some(Success(_)) | None => ()
        Some(other) => cause = cause.combine(other.to_cause())
      }
    }
    cause = cause.append_reason(
      Interrupt(UserRequested("all_validate cancelled")),
    )
    return @Concurrent.Exit::fail_cause(cause)
  }
  let values : Array[A] = []
  let mut combined : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
  let mut has_failure = false
  for i in 0..<n {
    match slots[i] {
      Some(Success(v)) => values.push(v)
      Some(other) => {
        has_failure = true
        combined = combined.combine(other.to_cause())
      }
      None => {
        has_failure = true
        combined = combined.append_reason(
          Die({
            message: "missing result slot \{i}",
            location: "Async::all_validate",
          }),
        )
      }
    }
  }
  if has_failure {
    @Concurrent.Exit::fail_cause(combined)
  } else {
    @Concurrent.Exit::succeed(values)
  }
}

///|
/// Execute `f(item, index)` across `items` respecting `concurrency` without fail-fast
/// cancellation, partitioning results into `(successes, failure_causes)` in input order.
pub async fn[A, B, E] partition_concurrent(
  items : ArrayView[A],
  concurrency~ : Concurrency = Unbounded,
  f : async (A, Int32) -> @Concurrent.Outcome[B, E],
) -> (Array[B], Array[@Concurrent.Cause[E]]) noraise {
  let n = items.length()
  if n == 0 {
    return ([], [])
  }
  if @async.is_being_cancelled() {
    return (
      [],
      [
        @Concurrent.Cause::interrupt(
          UserRequested("partition_concurrent cancelled before start"),
        ),
      ],
    )
  }
  let slots : Array[@Concurrent.Outcome[B, E]?] = Array::make(n, None)
  let workers = resolve_worker_count(n, concurrency)
  if workers == 1 {
    for i in 0..<n {
      if @async.is_being_cancelled() {
        break
      }
      let step : @Concurrent.Outcome[B, E]? = @async.handle_cancellation(() => {
        f(items[i], i)
      }) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "partition_concurrent item \{i} raised: \{@debug.to_string(err)}",
              location: "Async::partition_concurrent",
            }),
          )
      }
      match step {
        Some(o) => slots[i] = Some(o)
        None => break
      }
    }
  } else {
    let next_idx : Ref[Int32] = { val: 0, }
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        for _w in 0..<workers {
          group.spawn_bg(() => {
            for ;; {
              if @async.is_being_cancelled() {
                break
              }
              let idx = next_idx.val
              if idx >= n {
                break
              }
              next_idx.val = idx + 1
              let out_opt : @Concurrent.Outcome[B, E]? = @async.handle_cancellation(() => {
                  f(items[idx], idx)
                },
              ) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "partition_concurrent item \{idx} raised: \{@debug.to_string(err)}",
                      location: "Async::partition_concurrent",
                    }),
                  )
              }
              match out_opt {
                None => break
                Some(out) => slots[idx] = Some(out)
              }
            }
          })
        }
      })
    }) catch {
      _ => Some(())
    }
  }
  let successes : Array[B] = []
  let causes : Array[@Concurrent.Cause[E]] = []
  for i in 0..<n {
    match slots[i] {
      Some(Success(v)) => successes.push(v)
      Some(other) => causes.push(other.to_cause())
      None =>
        causes.push(
          @Concurrent.Cause::interrupt(
            UserRequested("partition_concurrent item \{i} cancelled"),
          ),
        )
    }
  }
  (successes, causes)
}

///|
/// Race `tasks` concurrently and return the FIRST `Success` outcome, immediately
/// cancelling all losing tasks. If a task fails, sibling tasks continue racing;
/// if all tasks fail, returns a combined failure outcome.
pub async fn[A, E] race_all(
  tasks : ArrayView[async () -> @Concurrent.Outcome[A, E]],
) -> @Concurrent.Outcome[A, E] noraise {
  let n = tasks.length()
  if n == 0 {
    return @Concurrent.Outcome::Defect({
      message: "race_all requires at least one task",
      location: "Async::race_all",
    })
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("race_all cancelled before start"),
    )
  }
  let winner : Ref[A?] = { val: None, }
  let failure_causes : Array[@Concurrent.Cause[E]?] = Array::make(n, None)
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for i in 0..<n {
        let idx = i
        let task_fn = tasks[idx]
        group.spawn_bg(() => {
          if winner.val is Some(_) {
            return
          }
          let out_opt : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
              task_fn()
            },
          ) catch {
            err =>
              Some(
                @Concurrent.Outcome::Defect({
                  message: "race_all task \{idx} raised: \{@debug.to_string(err)}",
                  location: "Async::race_all",
                }),
              )
          }
          match out_opt {
            None => return
            Some(Success(v)) =>
              if winner.val is None {
                winner.val = Some(v)
                raise RaceWinnerFound
              }
            Some(other) => failure_causes[idx] = Some(other.to_cause())
          }
        })
      }
    })
  }) catch {
    RaceWinnerFound => Some(())
    err => {
      if winner.val is None {
        failure_causes[0] = Some(
          @Concurrent.Cause::die({
            message: "race_all group raised: \{@debug.to_string(err)}",
            location: "Async::race_all",
          }),
        )
      }
      Some(())
    }
  }
  match winner.val {
    Some(v) => @Concurrent.Outcome::Success(v)
    None =>
      if status is None || @async.is_being_cancelled() {
        @Concurrent.Outcome::Interrupted(UserRequested("race_all cancelled"))
      } else {
        let mut combined : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
        for slot in failure_causes {
          if slot is Some(c) {
            combined = combined.combine(c)
          }
        }
        @Concurrent.Outcome::from_cause(combined, location="Async::race_all")
      }
  }
}

///|
/// Race `tasks` concurrently and return the FIRST task to settle (whether success,
/// failure, defect, or interruption), immediately cancelling all losing tasks
/// (Effect `raceAllFirst`).
#alias(race_all_first)
pub async fn[A, E] race_first(
  tasks : ArrayView[async () -> @Concurrent.Outcome[A, E]],
) -> @Concurrent.Outcome[A, E] noraise {
  let n = tasks.length()
  if n == 0 {
    return @Concurrent.Outcome::Defect({
      message: "race_first requires at least one task",
      location: "Async::race_first",
    })
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("race_first cancelled before start"),
    )
  }
  let winner : Ref[@Concurrent.Outcome[A, E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for i in 0..<n {
        let idx = i
        let task_fn = tasks[idx]
        group.spawn_bg(() => {
          if winner.val is Some(_) {
            return
          }
          let out_opt : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
              task_fn()
            },
          ) catch {
            err =>
              Some(
                @Concurrent.Outcome::Defect({
                  message: "race_first task \{idx} raised: \{@debug.to_string(err)}",
                  location: "Async::race_first",
                }),
              )
          }
          match out_opt {
            None => return
            Some(out) =>
              if winner.val is None {
                winner.val = Some(out)
                raise RaceWinnerFound
              }
          }
        })
      }
    })
  }) catch {
    RaceWinnerFound => Some(())
    err => {
      if winner.val is None {
        winner.val = Some(
          @Concurrent.Outcome::Defect({
            message: "race_first group raised: \{@debug.to_string(err)}",
            location: "Async::race_first",
          }),
        )
      }
      Some(())
    }
  }
  match winner.val {
    Some(out) => out
    None =>
      if status is None || @async.is_being_cancelled() {
        @Concurrent.Outcome::Interrupted(UserRequested("race_first cancelled"))
      } else {
        @Concurrent.Outcome::Defect({
          message: "race_first finished without winner",
          location: "Async::race_first",
        })
      }
  }
}

///|
async fn[A, E] run_timeout_flagged(
  duration : @Concurrent.Duration,
  clock : AsyncClock,
  location : String,
  body : async () -> @Concurrent.Outcome[A, E],
) -> (Bool, @Concurrent.Outcome[A, E]) noraise {
  if @async.is_being_cancelled() {
    return (
      false,
      @Concurrent.Outcome::Interrupted(
        UserRequested("\{location} cancelled before start"),
      ),
    )
  }
  // A zero or negative budget (including `negative_infinity()`) times out immediately;
  // only `Infinity` disables the timeout.
  if duration.is_zero() || duration.is_negative() {
    return (true, @Concurrent.Outcome::Interrupted(TimedOut(0L)))
  }
  if !duration.is_finite() {
    let out : @Concurrent.Outcome[A, E] = match
      (@async.handle_cancellation(() => body()) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "\{location} body raised: \{@debug.to_string(err)}",
              location,
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(UserRequested("\{location} cancelled"))
    }
    return (false, out)
  }
  let timeout_ms_val = match duration_to_sleep_ms(duration) {
    Some(ms) => ms
    None => 0L
  }
  let result : Ref[@Concurrent.Outcome[A, E]?] = { val: None, }
  let timed_out : Ref[Bool] = { val: false, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body_task = group.spawn(allow_failure=true, () => {
        let out_opt : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
          body()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "\{location} body raised: \{@debug.to_string(err)}",
                location,
              }),
            )
        }
        match out_opt {
          None => ()
          Some(out) =>
            if !timed_out.val && result.val is None {
              result.val = Some(out)
            }
        }
      })
      group.spawn_bg(no_wait=true, () => {
        if clock.sleep(duration) && result.val is None {
          timed_out.val = true
          body_task.cancel()
        }
      })
      ignore(
        @async.handle_cancellation(() => body_task.wait()) catch {
          err => {
            if !timed_out.val && result.val is None {
              result.val = Some(
                @Concurrent.Outcome::Defect({
                  message: "\{location} wait raised: \{@debug.to_string(err)}",
                  location,
                }),
              )
            }
            Some(())
          }
        },
      )
    })
  }) catch {
    err => {
      if !timed_out.val && result.val is None {
        result.val = Some(
          @Concurrent.Outcome::Defect({
            message: "\{location} group raised: \{@debug.to_string(err)}",
            location,
          }),
        )
      }
      Some(())
    }
  }
  match result.val {
    Some(out) => (false, out)
    None =>
      if timed_out.val {
        (true, @Concurrent.Outcome::Interrupted(TimedOut(timeout_ms_val)))
      } else if status is None || @async.is_being_cancelled() {
        (
          false,
          @Concurrent.Outcome::Interrupted(
            UserRequested("\{location} cancelled"),
          ),
        )
      } else {
        (
          false,
          @Concurrent.Outcome::Defect({
            message: "\{location} finished without result",
            location,
          }),
        )
      }
  }
}

///|
/// Execute `body` with a timeout of `duration` (accepts any `@Concurrent.ToDuration`),
/// transforming a success with `on_success` or a timeout with `on_timeout`.
/// Domain failures, defects, and external cancellations are preserved verbatim.
/// The deadline is measured on `clock` (default `AsyncClock::live()`).
pub async fn[A, B, E, D : @Concurrent.ToDuration] timeout_to(
  duration : D,
  on_timeout : () -> B,
  on_success : (A) -> B,
  body : async () -> @Concurrent.Outcome[A, E],
  clock~ : AsyncClock = AsyncClock::live(),
) -> @Concurrent.Outcome[B, E] noraise {
  let (did_timeout, out) = run_timeout_flagged(
    duration.to_duration(),
    clock,
    "Async::timeout_to",
    body,
  )
  if did_timeout {
    return @Concurrent.Outcome::Success(on_timeout())
  }
  out.map(on_success)
}

///|
/// Execute `body` with a timeout of `duration` (accepts any `@Concurrent.ToDuration`),
/// returning `Success(Some(a))` if `body` succeeds in time, `Success(None)` on timeout,
/// and preserving domain failures, defects, or external cancellation verbatim.
/// The deadline is measured on `clock` (default `AsyncClock::live()`).
pub async fn[A, E, D : @Concurrent.ToDuration] timeout_option(
  duration : D,
  body : async () -> @Concurrent.Outcome[A, E],
  clock~ : AsyncClock = AsyncClock::live(),
) -> @Concurrent.Outcome[A?, E] noraise {
  timeout_to(duration, () => None, a => Some(a), body, clock~)
}

///|
priv enum AsyncClockKind {
  Live
  Virtual(@Concurrent.TestClock)
}

///|
/// Injectable async clock supporting live wall-clock time (`AsyncClock::live()`)
/// and zero-latency deterministic virtual time (`AsyncClock::from_test_clock`).
pub struct AsyncClock {
  priv kind : AsyncClockKind
}

///|
/// Create a live wall-clock `AsyncClock` backed by `@async.now` and `@async.sleep`.
pub fn AsyncClock::live() -> AsyncClock {
  { kind: Live, }
}

///|
/// Create a deterministic virtual-time `AsyncClock` backed by `@Concurrent.TestClock`.
/// Calling `sleep(dur)` parks on a `@cond_var.Cond` registered with `tc` and wakes
/// instantaneously when `tc.adjust(...)` or `tc.set_time(...)` reaches the deadline;
/// cancellation removes the waiter from `tc` via `defer` with zero leaked waiters.
pub fn AsyncClock::from_test_clock(tc : @Concurrent.TestClock) -> AsyncClock {
  { kind: Virtual(tc), }
}

///|
/// Return the current timestamp in nanoseconds from this `AsyncClock` (millisecond
/// resolution). The live clock is backed by `@async.now`, which is suitable for measuring
/// elapsed time, so this also serves as Effect's `monotonicTimeNanos`.
#alias(monotonic_time_nanos)
pub fn AsyncClock::current_time_nanos(self : AsyncClock) -> Int64 {
  self.now_ms() * 1000000L
}

///|
/// Return the current timestamp in milliseconds from this `AsyncClock`.
#alias(current_time_millis)
pub fn AsyncClock::now_ms(self : AsyncClock) -> Int64 {
  match self.kind {
    Live => @async.now()
    Virtual(tc) => tc.now_ms()
  }
}

///|
/// Convert this `AsyncClock` into a synchronous `@Concurrent.Clock` suitable for
/// `State::Cache`, `Resilience::CircuitBreaker`, `Observe::Tracer`, etc.
/// Delegates `advance_ms` to `TestClock::adjust` when virtual, or no-ops when live.
pub fn AsyncClock::as_clock(self : AsyncClock) -> @Concurrent.Clock {
  match self.kind {
    Live => { now_ms: () => @async.now(), advance_ms: _ => (), }
    Virtual(tc) => tc.as_clock()
  }
}

///|
fn duration_to_sleep_ms(duration : @Concurrent.Duration) -> Int64? {
  // Negative durations (including `negative_infinity()`, whose `to_nanos` is `None`)
  // elapse immediately, as in Effect; only `Infinity` parks forever.
  if duration.is_negative() {
    return Some(0L)
  }
  match duration.to_nanos() {
    None => None
    Some(ns) =>
      if ns <= 0L {
        Some(0L)
      } else {
        Some((ns - 1L) / 1_000_000L + 1L)
      }
  }
}

///|
/// Suspend (cancellably) for `duration` according to this `AsyncClock`.
/// Accepts any type implementing `@Concurrent.ToDuration` (`Duration`, `Int32`, `Int64`, `Double`).
/// Returns `true` when the sleep completes normally, or `false` if cancelled.
/// `Duration::infinity()` sleeps until cancelled.
pub async fn[D : @Concurrent.ToDuration] AsyncClock::sleep(
  self : AsyncClock,
  duration : D,
) -> Bool noraise {
  let dur = duration.to_duration()
  if @async.is_being_cancelled() {
    return false
  }
  // Zero and negative durations (including `negative_infinity()`) elapse immediately.
  if dur.is_zero() || dur.is_negative() {
    return true
  }
  match duration_to_sleep_ms(dur) {
    None => {
      // Infinite duration: park on a Cond inside a predicate loop until cancelled.
      let never_cond = @cond_var.Cond()
      for ;; {
        if @async.is_being_cancelled() {
          return false
        }
        let w = suspend_preserving_fiber_noraise(() => {
          @async.handle_cancellation(() => never_cond.wait()) catch {
            _ => None
          }
        })
        if w is None {
          return false
        }
      }
    }
    Some(delay_ms) =>
      match self.kind {
        Live => {
          let mut remaining = delay_ms
          let max_chunk = 2_000_000_000L
          while remaining > 0L {
            if @async.is_being_cancelled() {
              return false
            }
            let chunk = if remaining > max_chunk {
              max_chunk
            } else {
              remaining
            }
            let w = @async.handle_cancellation(() => {
              suspend_preserving_fiber(() => @async.sleep(chunk.to_int()))
            }) catch {
              _ => None
            }
            if w is None {
              return false
            }
            remaining = remaining - chunk
          }
          true
        }
        Virtual(tc) => {
          let fired : Ref[Bool] = { val: false, }
          let cond = @cond_var.Cond()
          let waiter_id = tc.schedule_after(delay_ms, () => {
            fired.val = true
            cond.broadcast()
          })
          defer (if !fired.val { ignore(tc.cancel_waiter(waiter_id)) })
          for ;; {
            if fired.val {
              return true
            }
            if @async.is_being_cancelled() {
              return false
            }
            let w = suspend_preserving_fiber_noraise(() => {
              @async.handle_cancellation(() => cond.wait()) catch {
                _ => None
              }
            })
            if w is None {
              return false
            }
          }
        }
      }
  }
}

///|
/// Convenience wrapper sleeping for `ms` milliseconds on this `AsyncClock`.
pub async fn AsyncClock::sleep_ms(
  self : AsyncClock,
  ms : Int64,
) -> Bool noraise {
  self.sleep(@Concurrent.Duration::millis(ms))
}

///|
async fn settle_test_clock(tc : @Concurrent.TestClock) -> Unit noraise {
  let mut last = tc.pending_count()
  let mut stable = 0
  for i in 0..<32 {
    @async.pause()
    let cur = tc.pending_count()
    if cur == last {
      stable = stable + 1
      if i >= 3 && stable >= 3 {
        break
      }
    } else {
      last = cur
      stable = 0
    }
  }
}

///|
/// Asynchronously advance virtual time by `duration` (Effect `TestClock.adjust` parity).
/// Yields first so newly forked fibers register their sleeps (or complete if zero/negative),
/// then wakes each due sleeper one by one at its exact deadline timestamp, yielding after
/// each wake so woken fibers observe their deadline via `now_ms()` and can schedule
/// follow-up sleeps (e.g. `repeat(spaced(...))`) within the same adjustment window.
/// No-ops and returns `0` on a live wall-clock `AsyncClock`.
pub async fn[D : @Concurrent.ToDuration] AsyncClock::adjust(
  self : AsyncClock,
  duration : D,
) -> Int32 noraise {
  match self.kind {
    Live => 0
    Virtual(tc) => {
      settle_test_clock(tc)
      let dur = duration.to_duration()
      let i64_max = 9_223_372_036_854_775_807L
      let i64_min = -9_223_372_036_854_775_808L
      let end_ms = match dur {
        Infinity => i64_max
        Finite(_) => {
          let delta = dur.to_millis().unwrap_or(0L)
          let cur = tc.now_ms()
          if delta > 0L && cur > i64_max - delta {
            i64_max
          } else if delta < 0L && cur < i64_min - delta {
            i64_min
          } else {
            cur + delta
          }
        }
      }
      let mut fired = 0
      while tc.step_next_due(end_ms) {
        fired = fired + 1
        settle_test_clock(tc)
      }
      tc.set_time_only(end_ms)
      settle_test_clock(tc)
      fired
    }
  }
}

///|
/// Asynchronously set virtual wall-clock time to `target_ms` (Effect `TestClock.setTime` parity),
/// waking each due sleeper step-by-step at its exact deadline timestamp and yielding between wakes.
/// No-ops and returns `0` on a live wall-clock `AsyncClock`.
pub async fn AsyncClock::set_time(
  self : AsyncClock,
  target_ms : Int64,
) -> Int32 noraise {
  match self.kind {
    Live => 0
    Virtual(tc) => {
      settle_test_clock(tc)
      let mut fired = 0
      while tc.step_next_due(target_ms) {
        fired = fired + 1
        settle_test_clock(tc)
      }
      tc.set_time_only(target_ms)
      settle_test_clock(tc)
      fired
    }
  }
}

///|
/// Execute `body` with a timeout governed by this `AsyncClock` (enabling 0ms
/// deterministic timeout tests when backed by `TestClock`).
/// Accepts any type implementing `@Concurrent.ToDuration`.
pub async fn[A, E, D : @Concurrent.ToDuration] AsyncClock::timeout_outcome(
  self : AsyncClock,
  duration : D,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  run_timeout_flagged(
    duration.to_duration(),
    self,
    "AsyncClock::timeout_outcome",
    body,
  ).1
}

///|
/// Execute a lossless `Exit`-returning `body` with a timeout governed by this `AsyncClock`.
/// Accepts any type implementing `@Concurrent.ToDuration`.
pub async fn[A, E, D : @Concurrent.ToDuration] AsyncClock::timeout_exit(
  self : AsyncClock,
  duration : D,
  body : async () -> @Concurrent.Exit[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  run_timeout_exit_flagged(duration.to_duration(), self, body).1
}

///|
async fn[A, E] run_timeout_exit_flagged(
  duration : @Concurrent.Duration,
  clock : AsyncClock,
  body : async () -> @Concurrent.Exit[A, E],
) -> (Bool, @Concurrent.Exit[A, E]) noraise {
  if @async.is_being_cancelled() {
    return (
      false,
      @Concurrent.Exit::interrupt(
        UserRequested("timeout_exit cancelled before start"),
      ),
    )
  }
  if duration.is_zero() || duration.is_negative() {
    return (true, @Concurrent.Exit::interrupt(TimedOut(0L)))
  }
  if !duration.is_finite() {
    let ex : @Concurrent.Exit[A, E] = match
      (@async.handle_cancellation(() => body()) catch {
        err =>
          Some(
            @Concurrent.Exit::die({
              message: "timeout_exit body raised: \{@debug.to_string(err)}",
              location: "Async::timeout_exit",
            }),
          )
      }) {
      Some(e) => e
      None =>
        @Concurrent.Exit::interrupt(UserRequested("timeout_exit cancelled"))
    }
    return (false, ex)
  }
  let timeout_ms_val = match duration_to_sleep_ms(duration) {
    Some(ms) => ms
    None => 0L
  }
  let result : Ref[@Concurrent.Exit[A, E]?] = { val: None, }
  let timed_out : Ref[Bool] = { val: false, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body_task = group.spawn(allow_failure=true, () => {
        let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
          body()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "timeout_exit body raised: \{@debug.to_string(err)}",
                location: "Async::timeout_exit",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ex) =>
            if !timed_out.val && result.val is None {
              result.val = Some(ex)
            }
        }
      })
      group.spawn_bg(no_wait=true, () => {
        if clock.sleep(duration) && result.val is None {
          timed_out.val = true
          body_task.cancel()
        }
      })
      ignore(
        @async.handle_cancellation(() => body_task.wait()) catch {
          err => {
            if !timed_out.val && result.val is None {
              result.val = Some(
                @Concurrent.Exit::die({
                  message: "timeout_exit wait raised: \{@debug.to_string(err)}",
                  location: "Async::timeout_exit",
                }),
              )
            }
            Some(())
          }
        },
      )
    })
  }) catch {
    err => {
      if !timed_out.val && result.val is None {
        result.val = Some(
          @Concurrent.Exit::die({
            message: "timeout_exit group raised: \{@debug.to_string(err)}",
            location: "Async::timeout_exit",
          }),
        )
      }
      Some(())
    }
  }
  match result.val {
    Some(ex) => (false, ex)
    None =>
      if timed_out.val {
        (true, @Concurrent.Exit::interrupt(TimedOut(timeout_ms_val)))
      } else if status is None || @async.is_being_cancelled() {
        (
          false,
          @Concurrent.Exit::interrupt(UserRequested("timeout_exit cancelled")),
        )
      } else {
        (
          false,
          @Concurrent.Exit::die({
            message: "timeout_exit finished without result",
            location: "Async::timeout_exit",
          }),
        )
      }
  }
}

///|
async fn[A, B, E] all2_exit(
  f1 : async () -> @Concurrent.Exit[A, E],
  f2 : async () -> @Concurrent.Exit[B, E],
) -> @Concurrent.Exit[(A, B), E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("all2_exit cancelled before start"),
    )
  }
  let slot_a : Ref[A?] = { val: None, }
  let slot_b : Ref[B?] = { val: None, }
  let first_cause : Ref[@Concurrent.Cause[E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
          f1()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all2_exit branch 1 raised: \{@debug.to_string(err)}",
                location: "Async::all2_exit",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(a)) => slot_a.val = Some(a)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[B, E]? = @async.handle_cancellation(() => {
          f2()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all2_exit branch 2 raised: \{@debug.to_string(err)}",
                location: "Async::all2_exit",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(b)) => slot_b.val = Some(b)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_cause.val is None {
        first_cause.val = Some(
          @Concurrent.Cause::die({
            message: "all2_exit group raised: \{@debug.to_string(err)}",
            location: "Async::all2_exit",
          }),
        )
      }
      Some(())
    }
  }
  if status is None || (@async.is_being_cancelled() && first_cause.val is None) {
    return @Concurrent.Exit::interrupt(UserRequested("all2_exit cancelled"))
  }
  match first_cause.val {
    Some(cause) => ExitFailure(cause)
    None =>
      match (slot_a.val, slot_b.val) {
        (Some(a), Some(b)) => ExitSuccess((a, b))
        _ =>
          @Concurrent.Exit::die({
            message: "all2_exit missing branch result",
            location: "Async::all2_exit",
          })
      }
  }
}

///|
async fn[A, E] race_two_exits(
  left : async () -> @Concurrent.Exit[A, E],
  right : async () -> @Concurrent.Exit[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("race cancelled before start"),
    )
  }
  let winner : Ref[A?] = { val: None, }
  let cause_l : Ref[@Concurrent.Cause[E]?] = { val: None, }
  let cause_r : Ref[@Concurrent.Cause[E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        if winner.val is Some(_) {
          return
        }
        let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
          left()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "race left raised: \{@debug.to_string(err)}",
                location: "Task::race",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(v)) =>
            if winner.val is None {
              winner.val = Some(v)
              raise RaceWinnerFound
            }
          Some(ExitFailure(c)) => cause_l.val = Some(c)
        }
      })
      group.spawn_bg(() => {
        if winner.val is Some(_) {
          return
        }
        let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
          right()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "race right raised: \{@debug.to_string(err)}",
                location: "Task::race",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(v)) =>
            if winner.val is None {
              winner.val = Some(v)
              raise RaceWinnerFound
            }
          Some(ExitFailure(c)) => cause_r.val = Some(c)
        }
      })
    })
  }) catch {
    RaceWinnerFound => Some(())
    err => {
      if winner.val is None && cause_l.val is None {
        cause_l.val = Some(
          @Concurrent.Cause::die({
            message: "race group raised: \{@debug.to_string(err)}",
            location: "Task::race",
          }),
        )
      }
      Some(())
    }
  }
  match winner.val {
    Some(v) => ExitSuccess(v)
    None =>
      if status is None || @async.is_being_cancelled() {
        @Concurrent.Exit::interrupt(UserRequested("Task::race cancelled"))
      } else {
        let mut combined : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
        if cause_l.val is Some(c) {
          combined = combined.combine(c)
        }
        if cause_r.val is Some(c) {
          combined = combined.combine(c)
        }
        ExitFailure(combined)
      }
  }
}

///|
/// Run two heterogeneous async tasks concurrently with fail-fast sibling cancellation,
/// returning `(A, B)` when both succeed.
#alias(zip_concurrent)
pub async fn[A, B, E] all2(
  f1 : async () -> @Concurrent.Outcome[A, E],
  f2 : async () -> @Concurrent.Outcome[B, E],
) -> @Concurrent.Outcome[(A, B), E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("all2 cancelled before start"),
    )
  }
  let slot_a : Ref[A?] = { val: None, }
  let slot_b : Ref[B?] = { val: None, }
  let first_failure : Ref[@Concurrent.Outcome[(A, B), E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
          f1()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all2 branch 1 raised: \{@debug.to_string(err)}",
                location: "Async::all2",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(a)) => slot_a.val = Some(a)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all2"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[B, E]? = @async.handle_cancellation(() => {
          f2()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all2 branch 2 raised: \{@debug.to_string(err)}",
                location: "Async::all2",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(b)) => slot_b.val = Some(b)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all2"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_failure.val is None {
        first_failure.val = Some(
          @Concurrent.Outcome::Defect({
            message: "all2 group raised: \{@debug.to_string(err)}",
            location: "Async::all2",
          }),
        )
      }
      Some(())
    }
  }
  if status is None ||
    (@async.is_being_cancelled() && first_failure.val is None) {
    return @Concurrent.Outcome::Interrupted(UserRequested("all2 cancelled"))
  }
  match first_failure.val {
    Some(fail_out) => fail_out
    None =>
      match (slot_a.val, slot_b.val) {
        (Some(a), Some(b)) => @Concurrent.Outcome::Success((a, b))
        _ =>
          @Concurrent.Outcome::Defect({
            message: "all2 missing branch result",
            location: "Async::all2",
          })
      }
  }
}

///|
/// Run three heterogeneous async tasks concurrently with fail-fast sibling cancellation,
/// returning `(A, B, C)` when all succeed.
pub async fn[A, B, C, E] all3(
  f1 : async () -> @Concurrent.Outcome[A, E],
  f2 : async () -> @Concurrent.Outcome[B, E],
  f3 : async () -> @Concurrent.Outcome[C, E],
) -> @Concurrent.Outcome[(A, B, C), E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("all3 cancelled before start"),
    )
  }
  let slot_a : Ref[A?] = { val: None, }
  let slot_b : Ref[B?] = { val: None, }
  let slot_c : Ref[C?] = { val: None, }
  let first_failure : Ref[@Concurrent.Outcome[(A, B, C), E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
          f1()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all3 branch 1 raised: \{@debug.to_string(err)}",
                location: "Async::all3",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(a)) => slot_a.val = Some(a)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all3"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[B, E]? = @async.handle_cancellation(() => {
          f2()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all3 branch 2 raised: \{@debug.to_string(err)}",
                location: "Async::all3",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(b)) => slot_b.val = Some(b)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all3"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[C, E]? = @async.handle_cancellation(() => {
          f3()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all3 branch 3 raised: \{@debug.to_string(err)}",
                location: "Async::all3",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(c)) => slot_c.val = Some(c)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all3"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_failure.val is None {
        first_failure.val = Some(
          @Concurrent.Outcome::Defect({
            message: "all3 group raised: \{@debug.to_string(err)}",
            location: "Async::all3",
          }),
        )
      }
      Some(())
    }
  }
  if status is None ||
    (@async.is_being_cancelled() && first_failure.val is None) {
    return @Concurrent.Outcome::Interrupted(UserRequested("all3 cancelled"))
  }
  match first_failure.val {
    Some(fail_out) => fail_out
    None =>
      match (slot_a.val, slot_b.val, slot_c.val) {
        (Some(a), Some(b), Some(c)) => @Concurrent.Outcome::Success((a, b, c))
        _ =>
          @Concurrent.Outcome::Defect({
            message: "all3 missing branch result",
            location: "Async::all3",
          })
      }
  }
}

///|
/// Run four heterogeneous async tasks concurrently with fail-fast sibling cancellation,
/// returning `(A, B, C, D)` when all succeed.
pub async fn[A, B, C, D, E] all4(
  f1 : async () -> @Concurrent.Outcome[A, E],
  f2 : async () -> @Concurrent.Outcome[B, E],
  f3 : async () -> @Concurrent.Outcome[C, E],
  f4 : async () -> @Concurrent.Outcome[D, E],
) -> @Concurrent.Outcome[(A, B, C, D), E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("all4 cancelled before start"),
    )
  }
  let slot_a : Ref[A?] = { val: None, }
  let slot_b : Ref[B?] = { val: None, }
  let slot_c : Ref[C?] = { val: None, }
  let slot_d : Ref[D?] = { val: None, }
  let first_failure : Ref[@Concurrent.Outcome[(A, B, C, D), E]?] = {
    val: None,
  }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
          f1()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all4 branch 1 raised: \{@debug.to_string(err)}",
                location: "Async::all4",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(a)) => slot_a.val = Some(a)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all4"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[B, E]? = @async.handle_cancellation(() => {
          f2()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all4 branch 2 raised: \{@debug.to_string(err)}",
                location: "Async::all4",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(b)) => slot_b.val = Some(b)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all4"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[C, E]? = @async.handle_cancellation(() => {
          f3()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all4 branch 3 raised: \{@debug.to_string(err)}",
                location: "Async::all4",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(c)) => slot_c.val = Some(c)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all4"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let out_opt : @Concurrent.Outcome[D, E]? = @async.handle_cancellation(() => {
          f4()
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "all4 branch 4 raised: \{@debug.to_string(err)}",
                location: "Async::all4",
              }),
            )
        }
        match out_opt {
          None => ()
          Some(Success(d)) => slot_d.val = Some(d)
          Some(other) => {
            if first_failure.val is None {
              first_failure.val = Some(recast_non_success(other, "Async::all4"))
            }
            raise ConcurrentOpAbort
          }
        }
      })
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_failure.val is None {
        first_failure.val = Some(
          @Concurrent.Outcome::Defect({
            message: "all4 group raised: \{@debug.to_string(err)}",
            location: "Async::all4",
          }),
        )
      }
      Some(())
    }
  }
  if status is None ||
    (@async.is_being_cancelled() && first_failure.val is None) {
    return @Concurrent.Outcome::Interrupted(UserRequested("all4 cancelled"))
  }
  match first_failure.val {
    Some(fail_out) => fail_out
    None =>
      match (slot_a.val, slot_b.val, slot_c.val, slot_d.val) {
        (Some(a), Some(b), Some(c), Some(d)) =>
          @Concurrent.Outcome::Success((a, b, c, d))
        _ =>
          @Concurrent.Outcome::Defect({
            message: "all4 missing branch result",
            location: "Async::all4",
          })
      }
  }
}

///|
/// Race two async tasks concurrently, returning the first `Success` outcome and
/// cancelling the losing sibling. If both fail, returns their combined cause.
pub async fn[A, E] race(
  left : async () -> @Concurrent.Outcome[A, E],
  right : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  race_all([left, right][:])
}

///|
/// Evaluate async `predicate(item, index)` over `items` respecting `concurrency` with
/// fail-fast cancellation, returning all items for which `predicate` returned `true`
/// in their original input order.
pub async fn[A, E] filter_concurrent(
  items : ArrayView[A],
  concurrency~ : Concurrency = Unbounded,
  predicate : async (A, Int32) -> @Concurrent.Outcome[Bool, E],
) -> @Concurrent.Outcome[Array[A], E] noraise {
  match for_each_concurrent(items, concurrency~, predicate) {
    Success(flags) => {
      let out : Array[A] = []
      for i in 0..<items.length() {
        if flags[i] {
          out.push(items[i])
        }
      }
      @Concurrent.Outcome::Success(out)
    }
    other => recast_non_success(other, "Async::filter_concurrent")
  }
}

///|
/// Evaluate async `predicate(item, index)` over `items` respecting `concurrency`,
/// short-circuiting and cancelling remaining siblings as soon as a matching element
/// is found. Under `Sequential_`, checks elements strictly in index order.
/// Returns `Success(None)` when no element matches.
pub async fn[A, E] find_first_concurrent(
  items : ArrayView[A],
  concurrency~ : Concurrency = Unbounded,
  predicate : async (A, Int32) -> @Concurrent.Outcome[Bool, E],
) -> @Concurrent.Outcome[A?, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("find_first_concurrent cancelled before start"),
    )
  }
  let n = items.length()
  if n == 0 {
    return @Concurrent.Outcome::Success(None)
  }
  let workers = resolve_worker_count(n, concurrency)
  if workers == 1 {
    for i in 0..<n {
      if @async.is_being_cancelled() {
        return @Concurrent.Outcome::Interrupted(
          UserRequested("find_first_concurrent cancelled"),
        )
      }
      let step : @Concurrent.Outcome[Bool, E]? = @async.handle_cancellation(() => {
        predicate(items[i], i)
      }) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "find_first_concurrent item \{i} raised: \{@debug.to_string(err)}",
              location: "Async::find_first_concurrent",
            }),
          )
      }
      match step {
        Some(Success(true)) =>
          return @Concurrent.Outcome::Success(Some(items[i]))
        Some(Success(false)) => ()
        Some(other) =>
          return recast_non_success(other, "Async::find_first_concurrent")
        None =>
          return @Concurrent.Outcome::Interrupted(
            UserRequested("find_first_concurrent cancelled"),
          )
      }
    }
    return @Concurrent.Outcome::Success(None)
  }
  let next_idx : Ref[Int32] = { val: 0, }
  let found : Ref[A?] = { val: None, }
  let first_failure : Ref[@Concurrent.Outcome[A?, E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for _w in 0..<workers {
        group.spawn_bg(() => {
          for ;; {
            if found.val is Some(_) ||
              first_failure.val is Some(_) ||
              @async.is_being_cancelled() {
              break
            }
            let idx = next_idx.val
            if idx >= n {
              break
            }
            next_idx.val = idx + 1
            let res_opt : @Concurrent.Outcome[Bool, E]? = @async.handle_cancellation(() => {
                predicate(items[idx], idx)
              },
            ) catch {
              err =>
                Some(
                  @Concurrent.Outcome::Defect({
                    message: "find_first_concurrent item \{idx} raised: \{@debug.to_string(err)}",
                    location: "Async::find_first_concurrent",
                  }),
                )
            }
            match res_opt {
              None => break
              Some(Success(true)) =>
                if found.val is None {
                  found.val = Some(items[idx])
                  raise RaceWinnerFound
                }
              Some(Success(false)) => ()
              Some(other) => {
                if first_failure.val is None {
                  first_failure.val = Some(
                    recast_non_success(other, "Async::find_first_concurrent"),
                  )
                }
                raise ConcurrentOpAbort
              }
            }
          }
        })
      }
    })
  }) catch {
    RaceWinnerFound => Some(())
    ConcurrentOpAbort => Some(())
    err => {
      if found.val is None && first_failure.val is None {
        first_failure.val = Some(
          @Concurrent.Outcome::Defect({
            message: "find_first_concurrent group raised: \{@debug.to_string(err)}",
            location: "Async::find_first_concurrent",
          }),
        )
      }
      Some(())
    }
  }
  match found.val {
    Some(v) => @Concurrent.Outcome::Success(Some(v))
    None =>
      if status is None ||
        (@async.is_being_cancelled() && first_failure.val is None) {
        @Concurrent.Outcome::Interrupted(
          UserRequested("find_first_concurrent cancelled"),
        )
      } else {
        match first_failure.val {
          Some(fail_out) => fail_out
          None => @Concurrent.Outcome::Success(None)
        }
      }
  }
}

///|
/// Run `f(index)` for `0 <= index < count` respecting `concurrency` with fail-fast
/// sibling cancellation, returning results in strict index order.
pub async fn[A, E] replicate(
  count : Int32,
  f : async (Int32) -> @Concurrent.Outcome[A, E],
  concurrency~ : Concurrency = Unbounded,
) -> @Concurrent.Outcome[Array[A], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("replicate cancelled before start"),
    )
  }
  if count <= 0 {
    return @Concurrent.Outcome::Success([])
  }
  let indices : Array[Int32] = Array::makei(count, i => i)
  for_each_concurrent(indices[:], concurrency~, (idx, _) => f(idx))
}

///|
/// Repeatedly execute `body` until it fails, defects, or is externally cancelled.
pub async fn[A, E] forever(
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("forever cancelled"),
      )
    }
    let step : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
      body()
    }) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "forever body raised: \{@debug.to_string(err)}",
            location: "Async::forever",
          }),
        )
    }
    match step {
      // Yield after every iteration (Effect's `forever` does too): a body that never
      // suspends would otherwise starve every other task, including the timer or
      // sibling that is supposed to cancel this loop.
      Some(Success(_)) =>
        if !yield_now() {
          return @Concurrent.Outcome::Interrupted(
            UserRequested("forever cancelled"),
          )
        }
      Some(other) => return recast_non_success(other, "Async::forever")
      None =>
        return @Concurrent.Outcome::Interrupted(
          UserRequested("forever cancelled"),
        )
    }
  }
}

///|
/// Iteratively transform `initial` state with `step` while `pred(state)` holds,
/// short-circuiting on failure, defect, or external cancellation.
pub async fn[S, E] iterate(
  initial : S,
  pred : (S) -> Bool,
  step : async (S) -> @Concurrent.Outcome[S, E],
) -> @Concurrent.Outcome[S, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("iterate cancelled before start"),
    )
  }
  let mut state = initial
  while pred(state) {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("iterate cancelled"),
      )
    }
    let res : @Concurrent.Outcome[S, E]? = @async.handle_cancellation(() => {
      step(state)
    }) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "iterate step raised: \{@debug.to_string(err)}",
            location: "Async::iterate",
          }),
        )
    }
    match res {
      Some(Success(next)) => {
        state = next
        if !yield_now() {
          return @Concurrent.Outcome::Interrupted(
            UserRequested("iterate cancelled"),
          )
        }
      }
      Some(other) => return other
      None =>
        return @Concurrent.Outcome::Interrupted(
          UserRequested("iterate cancelled"),
        )
    }
  }
  @Concurrent.Outcome::Success(state)
}

///|
/// Suspend (cancellably) for `duration` using `clock` (default `AsyncClock::live()`).
/// Accepts any type implementing `@Concurrent.ToDuration` (`Duration`, `Int32`, `Int64`, `Double`).
pub async fn[D : @Concurrent.ToDuration] sleep(
  duration : D,
  clock~ : AsyncClock = AsyncClock::live(),
) -> Bool noraise {
  clock.sleep(duration.to_duration())
}

///|
/// Execute `body` with a timeout of `duration` governed by `clock` (default `AsyncClock::live()`).
/// Accepts any type implementing `@Concurrent.ToDuration`.
pub async fn[A, E, D : @Concurrent.ToDuration] timeout(
  duration : D,
  body : async () -> @Concurrent.Outcome[A, E],
  clock~ : AsyncClock = AsyncClock::live(),
) -> @Concurrent.Outcome[A, E] noraise {
  clock.timeout_outcome(duration.to_duration(), body)
}

///|
/// Execute a lossless `Exit`-returning `body` with a timeout of `duration` governed by `clock`.
/// Accepts any type implementing `@Concurrent.ToDuration`.
pub async fn[A, E, D : @Concurrent.ToDuration] timeout_exit(
  duration : D,
  body : async () -> @Concurrent.Exit[A, E],
  clock~ : AsyncClock = AsyncClock::live(),
) -> @Concurrent.Exit[A, E] noraise {
  run_timeout_exit_flagged(duration.to_duration(), clock, body).1
}

///|
/// Bridge a callback-based async API into a cancellation-safe lossless `@Concurrent.Exit[A, E]`.
/// Creates a one-shot `Deferred[A, E]`, invokes `register` with a completion callback, awaits
/// `deferred.wait()`, and if externally cancelled before completion runs the optional cleanup
/// finalizer inside `@async.protect_from_cancel`.
pub async fn[A, E] callback(
  register : ((@Concurrent.Exit[A, E]) -> Unit) -> (async () -> Unit)?,
) -> @Concurrent.Exit[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("Async::callback cancelled before start"),
    )
  }
  let deferred : Deferred[A, E] = Deferred::new()
  let cleanup = register(exit => ignore(deferred.complete(exit)))
  match deferred.poll() {
    Some(ex) => return ex
    None => ()
  }
  let waited : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
    deferred.wait()
  }) catch {
    _ => None
  }
  match deferred.poll() {
    Some(ex) => ex
    None => {
      let mut cleanup_err : String? = None
      match cleanup {
        Some(fin) =>
          @async.protect_from_cancel(() => fin()) catch {
            err => cleanup_err = Some(@debug.to_string(err))
          }
        None => ()
      }
      let base : @Concurrent.Cause[E] = match waited {
        Some(ExitFailure(cause)) => cause
        _ =>
          @Concurrent.Cause::interrupt(
            UserRequested("Async::callback cancelled"),
          )
      }
      match cleanup_err {
        None => ExitFailure(base)
        Some(msg) =>
          ExitFailure(
            base.append_reason(
              Cleanup({
                resource: "Async::callback",
                message: msg,
                timed_out: false,
              }),
            ),
          )
      }
    }
  }
}

///|
/// Repeatedly execute `body` while `cond()` returns `true`, invoking `on_step` for each
/// `Success` value. Checks cancellation before each iteration and stops immediately on the
/// first failure, defect, or interruption.
pub async fn[A, E] while_loop(
  cond : () -> Bool,
  body : async () -> @Concurrent.Outcome[A, E],
  on_step : (A) -> Unit,
) -> @Concurrent.Outcome[Unit, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("while_loop cancelled before start"),
    )
  }
  while cond() {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("while_loop cancelled"),
      )
    }
    let step : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
      body()
    }) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "while_loop body raised: \{@debug.to_string(err)}",
            location: "Async::while_loop",
          }),
        )
    }
    match step {
      Some(Success(a)) => {
        on_step(a)
        if !yield_now() {
          return @Concurrent.Outcome::Interrupted(
            UserRequested("while_loop cancelled"),
          )
        }
      }
      Some(other) => return recast_non_success(other, "Async::while_loop")
      None =>
        return @Concurrent.Outcome::Interrupted(
          UserRequested("while_loop cancelled"),
        )
    }
  }
  @Concurrent.Outcome::Success(())
}

///|
async fn[A, B, E] for_each_exit(
  items : ArrayView[A],
  concurrency : Concurrency,
  f : async (A, Int32) -> @Concurrent.Exit[B, E],
) -> @Concurrent.Exit[Array[B], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("for_each_exit cancelled before start"),
    )
  }
  let n = items.length()
  if n == 0 {
    return @Concurrent.Exit::succeed([])
  }
  let workers = resolve_worker_count(n, concurrency)
  if workers == 1 {
    let out : Array[B] = []
    for i in 0..<n {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          UserRequested("for_each_exit cancelled"),
        )
      }
      let step : @Concurrent.Exit[B, E]? = @async.handle_cancellation(() => {
        f(items[i], i)
      }) catch {
        err =>
          Some(
            @Concurrent.Exit::die({
              message: "for_each_exit item \{i} raised: \{@debug.to_string(err)}",
              location: "Async::for_each_exit",
            }),
          )
      }
      match step {
        Some(ExitSuccess(v)) => out.push(v)
        Some(ExitFailure(cause)) => return ExitFailure(cause)
        None =>
          return @Concurrent.Exit::interrupt(
            UserRequested("for_each_exit cancelled"),
          )
      }
    }
    return @Concurrent.Exit::succeed(out)
  }
  let slots : Array[B?] = Array::make(n, None)
  let next_idx : Ref[Int32] = { val: 0, }
  let first_cause : Ref[@Concurrent.Cause[E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for _w in 0..<workers {
        group.spawn_bg(() => {
          for ;; {
            if first_cause.val is Some(_) || @async.is_being_cancelled() {
              break
            }
            let idx = next_idx.val
            if idx >= n {
              break
            }
            next_idx.val = idx + 1
            let res_opt : @Concurrent.Exit[B, E]? = @async.handle_cancellation(() => {
              f(items[idx], idx)
            }) catch {
              err =>
                Some(
                  @Concurrent.Exit::die({
                    message: "for_each_exit item \{idx} raised: \{@debug.to_string(err)}",
                    location: "Async::for_each_exit",
                  }),
                )
            }
            match res_opt {
              None => break
              Some(ExitSuccess(v)) => slots[idx] = Some(v)
              Some(ExitFailure(cause)) => {
                if first_cause.val is None {
                  first_cause.val = Some(cause)
                }
                raise ConcurrentOpAbort
              }
            }
          }
        })
      }
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_cause.val is None {
        first_cause.val = Some(
          @Concurrent.Cause::die({
            message: "for_each_exit group raised: \{@debug.to_string(err)}",
            location: "Async::for_each_exit",
          }),
        )
      }
      Some(())
    }
  }
  if status is None || (@async.is_being_cancelled() && first_cause.val is None) {
    return @Concurrent.Exit::interrupt(UserRequested("for_each_exit cancelled"))
  }
  match first_cause.val {
    Some(cause) => ExitFailure(cause)
    None => {
      let out : Array[B] = []
      for i in 0..<n {
        match slots[i] {
          Some(v) => out.push(v)
          None =>
            return @Concurrent.Exit::die({
              message: "missing result slot \{i}",
              location: "Async::for_each_exit",
            })
        }
      }
      @Concurrent.Exit::succeed(out)
    }
  }
}

///|
async fn[A, E] all_validate_exit(
  tasks : ArrayView[Task[A, E]],
  concurrency : Concurrency,
) -> @Concurrent.Exit[Array[A], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("Task::all_validate cancelled before start"),
    )
  }
  let n = tasks.length()
  if n == 0 {
    return @Concurrent.Exit::succeed([])
  }
  let slots : Array[@Concurrent.Exit[A, E]?] = Array::make(n, None)
  let workers = resolve_worker_count(n, concurrency)
  let cancelled : Ref[Bool] = { val: false, }
  if workers == 1 {
    for i in 0..<n {
      if @async.is_being_cancelled() {
        cancelled.val = true
        break
      }
      let step : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
        tasks[i].run()
      }) catch {
        err =>
          Some(
            @Concurrent.Exit::die({
              message: "Task::all_validate item \{i} raised: \{@debug.to_string(err)}",
              location: "Task::all_validate",
            }),
          )
      }
      match step {
        Some(ex) => slots[i] = Some(ex)
        None => {
          cancelled.val = true
          break
        }
      }
    }
  } else {
    let next_idx : Ref[Int32] = { val: 0, }
    let status = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        for _w in 0..<workers {
          group.spawn_bg(() => {
            for ;; {
              if @async.is_being_cancelled() {
                break
              }
              let idx = next_idx.val
              if idx >= n {
                break
              }
              next_idx.val = idx + 1
              let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
                  tasks[idx].run()
                },
              ) catch {
                err =>
                  Some(
                    @Concurrent.Exit::die({
                      message: "Task::all_validate item \{idx} raised: \{@debug.to_string(err)}",
                      location: "Task::all_validate",
                    }),
                  )
              }
              match ex_opt {
                None => {
                  cancelled.val = true
                  break
                }
                Some(ex) => slots[idx] = Some(ex)
              }
            }
          })
        }
      })
    }) catch {
      _ => Some(())
    }
    if status is None {
      cancelled.val = true
    }
  }
  if cancelled.val {
    let mut cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
    for i in 0..<n {
      match slots[i] {
        Some(ExitFailure(c)) => cause = cause.combine(c)
        Some(ExitSuccess(_)) | None => ()
      }
    }
    cause = cause.append_reason(
      Interrupt(UserRequested("Task::all_validate cancelled")),
    )
    return ExitFailure(cause)
  }
  let values : Array[A] = []
  let mut combined : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
  let mut has_failure = false
  for i in 0..<n {
    match slots[i] {
      Some(ExitSuccess(v)) => values.push(v)
      Some(ExitFailure(c)) => {
        has_failure = true
        combined = combined.combine(c)
      }
      None => {
        has_failure = true
        combined = combined.append_reason(
          Die({
            message: "missing result slot \{i}",
            location: "Task::all_validate",
          }),
        )
      }
    }
  }
  if has_failure {
    ExitFailure(combined)
  } else {
    @Concurrent.Exit::succeed(values)
  }
}

///|
async fn[A, B, C, E] all3_exit(
  f1 : async () -> @Concurrent.Exit[A, E],
  f2 : async () -> @Concurrent.Exit[B, E],
  f3 : async () -> @Concurrent.Exit[C, E],
) -> @Concurrent.Exit[(A, B, C), E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("Task::all3 cancelled before start"),
    )
  }
  let slot_a : Ref[A?] = { val: None, }
  let slot_b : Ref[B?] = { val: None, }
  let slot_c : Ref[C?] = { val: None, }
  let first_cause : Ref[@Concurrent.Cause[E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
          f1()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all3_exit branch 1 raised: \{@debug.to_string(err)}",
                location: "Task::all3",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(a)) => slot_a.val = Some(a)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[B, E]? = @async.handle_cancellation(() => {
          f2()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all3_exit branch 2 raised: \{@debug.to_string(err)}",
                location: "Task::all3",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(b)) => slot_b.val = Some(b)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[C, E]? = @async.handle_cancellation(() => {
          f3()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all3_exit branch 3 raised: \{@debug.to_string(err)}",
                location: "Task::all3",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(c)) => slot_c.val = Some(c)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_cause.val is None {
        first_cause.val = Some(
          @Concurrent.Cause::die({
            message: "all3_exit group raised: \{@debug.to_string(err)}",
            location: "Task::all3",
          }),
        )
      }
      Some(())
    }
  }
  if status is None || (@async.is_being_cancelled() && first_cause.val is None) {
    return @Concurrent.Exit::interrupt(UserRequested("Task::all3 cancelled"))
  }
  match first_cause.val {
    Some(cause) => ExitFailure(cause)
    None =>
      match (slot_a.val, slot_b.val, slot_c.val) {
        (Some(a), Some(b), Some(c)) => ExitSuccess((a, b, c))
        _ =>
          @Concurrent.Exit::die({
            message: "all3_exit missing branch result",
            location: "Task::all3",
          })
      }
  }
}

///|
async fn[A, B, C, D, E] all4_exit(
  f1 : async () -> @Concurrent.Exit[A, E],
  f2 : async () -> @Concurrent.Exit[B, E],
  f3 : async () -> @Concurrent.Exit[C, E],
  f4 : async () -> @Concurrent.Exit[D, E],
) -> @Concurrent.Exit[(A, B, C, D), E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("Task::all4 cancelled before start"),
    )
  }
  let slot_a : Ref[A?] = { val: None, }
  let slot_b : Ref[B?] = { val: None, }
  let slot_c : Ref[C?] = { val: None, }
  let slot_d : Ref[D?] = { val: None, }
  let first_cause : Ref[@Concurrent.Cause[E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
          f1()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all4_exit branch 1 raised: \{@debug.to_string(err)}",
                location: "Task::all4",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(a)) => slot_a.val = Some(a)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[B, E]? = @async.handle_cancellation(() => {
          f2()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all4_exit branch 2 raised: \{@debug.to_string(err)}",
                location: "Task::all4",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(b)) => slot_b.val = Some(b)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[C, E]? = @async.handle_cancellation(() => {
          f3()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all4_exit branch 3 raised: \{@debug.to_string(err)}",
                location: "Task::all4",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(c)) => slot_c.val = Some(c)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
      group.spawn_bg(() => {
        let ex_opt : @Concurrent.Exit[D, E]? = @async.handle_cancellation(() => {
          f4()
        }) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "all4_exit branch 4 raised: \{@debug.to_string(err)}",
                location: "Task::all4",
              }),
            )
        }
        match ex_opt {
          None => ()
          Some(ExitSuccess(d)) => slot_d.val = Some(d)
          Some(ExitFailure(cause)) => {
            if first_cause.val is None {
              first_cause.val = Some(cause)
            }
            raise ConcurrentOpAbort
          }
        }
      })
    })
  }) catch {
    ConcurrentOpAbort => Some(())
    err => {
      if first_cause.val is None {
        first_cause.val = Some(
          @Concurrent.Cause::die({
            message: "all4_exit group raised: \{@debug.to_string(err)}",
            location: "Task::all4",
          }),
        )
      }
      Some(())
    }
  }
  if status is None || (@async.is_being_cancelled() && first_cause.val is None) {
    return @Concurrent.Exit::interrupt(UserRequested("Task::all4 cancelled"))
  }
  match first_cause.val {
    Some(cause) => ExitFailure(cause)
    None =>
      match (slot_a.val, slot_b.val, slot_c.val, slot_d.val) {
        (Some(a), Some(b), Some(c), Some(d)) => ExitSuccess((a, b, c, d))
        _ =>
          @Concurrent.Exit::die({
            message: "all4_exit missing branch result",
            location: "Task::all4",
          })
      }
  }
}

///|
async fn[A, E] race_all_exit(
  tasks : ArrayView[Task[A, E]],
) -> @Concurrent.Exit[A, E] noraise {
  let n = tasks.length()
  if n == 0 {
    return @Concurrent.Exit::die({
      message: "Task::race_all requires at least one task",
      location: "Task::race_all",
    })
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("Task::race_all cancelled before start"),
    )
  }
  let winner : Ref[A?] = { val: None, }
  let failure_causes : Array[@Concurrent.Cause[E]?] = Array::make(n, None)
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for i in 0..<n {
        let idx = i
        let task = tasks[idx]
        group.spawn_bg(() => {
          if winner.val is Some(_) {
            return
          }
          let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
            task.run()
          }) catch {
            err =>
              Some(
                @Concurrent.Exit::die({
                  message: "Task::race_all task \{idx} raised: \{@debug.to_string(err)}",
                  location: "Task::race_all",
                }),
              )
          }
          match ex_opt {
            None => return
            Some(ExitSuccess(v)) =>
              if winner.val is None {
                winner.val = Some(v)
                raise RaceWinnerFound
              }
            Some(ExitFailure(c)) => failure_causes[idx] = Some(c)
          }
        })
      }
    })
  }) catch {
    RaceWinnerFound => Some(())
    err => {
      if winner.val is None {
        failure_causes[0] = Some(
          @Concurrent.Cause::die({
            message: "Task::race_all group raised: \{@debug.to_string(err)}",
            location: "Task::race_all",
          }),
        )
      }
      Some(())
    }
  }
  match winner.val {
    Some(v) => ExitSuccess(v)
    None =>
      if status is None || @async.is_being_cancelled() {
        @Concurrent.Exit::interrupt(UserRequested("Task::race_all cancelled"))
      } else {
        let mut combined : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
        for slot in failure_causes {
          if slot is Some(c) {
            combined = combined.combine(c)
          }
        }
        ExitFailure(combined)
      }
  }
}

///|
async fn[A, E] race_first_exit(
  tasks : ArrayView[Task[A, E]],
) -> @Concurrent.Exit[A, E] noraise {
  let n = tasks.length()
  if n == 0 {
    return @Concurrent.Exit::die({
      message: "Task::race_first requires at least one task",
      location: "Task::race_first",
    })
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("Task::race_first cancelled before start"),
    )
  }
  let winner : Ref[@Concurrent.Exit[A, E]?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for i in 0..<n {
        let idx = i
        let task = tasks[idx]
        group.spawn_bg(() => {
          if winner.val is Some(_) {
            return
          }
          let ex_opt : @Concurrent.Exit[A, E]? = @async.handle_cancellation(() => {
            task.run()
          }) catch {
            err =>
              Some(
                @Concurrent.Exit::die({
                  message: "Task::race_first task \{idx} raised: \{@debug.to_string(err)}",
                  location: "Task::race_first",
                }),
              )
          }
          match ex_opt {
            None => return
            Some(ex) =>
              if winner.val is None {
                winner.val = Some(ex)
                raise RaceWinnerFound
              }
          }
        })
      }
    })
  }) catch {
    RaceWinnerFound => Some(())
    err => {
      if winner.val is None {
        winner.val = Some(
          @Concurrent.Exit::die({
            message: "Task::race_first group raised: \{@debug.to_string(err)}",
            location: "Task::race_first",
          }),
        )
      }
      Some(())
    }
  }
  match winner.val {
    Some(ex) => ex
    None =>
      if status is None || @async.is_being_cancelled() {
        @Concurrent.Exit::interrupt(UserRequested("Task::race_first cancelled"))
      } else {
        @Concurrent.Exit::die({
          message: "Task::race_first finished without winner",
          location: "Task::race_first",
        })
      }
  }
}
