/// - **Overlay**: higher-order — Multi-provider fallback `ExecutionPlan[A, E]` with per-step retry policy and lossless combined `Cause[E]`.

///|
/// Single provider/attempt stage in an `ExecutionPlan[A, E]`.
pub struct PlanStep[A, E] {
  name : String
  max_attempts : Int32
  backoff_ms : Int64
  while_error : (E) -> Bool
  action : async () -> @Concurrent.Outcome[A, E]
}

///|
/// Construct a `PlanStep[A, E]` with configurable attempts, backoff delay, and retry predicate.
pub fn[A, E] PlanStep::new(
  name~ : String,
  action~ : async () -> @Concurrent.Outcome[A, E],
  max_attempts~ : Int32 = 1,
  backoff_ms~ : Int64 = 0L,
  while_error~ : (E) -> Bool = _ => true,
) -> PlanStep[A, E] {
  let attempts = if max_attempts < 1 { 1 } else { max_attempts }
  let backoff = if backoff_ms < 0L { 0L } else { backoff_ms }
  { name, max_attempts: attempts, backoff_ms: backoff, while_error, action, }
}

///|
/// Detailed execution report returned by `ExecutionPlan::run_with_report`.
#derive(Eq, @debug.Debug)
pub(all) struct PlanReport[A, E] {
  exit : @Concurrent.Exit[A, E]
  succeeded_step : String?
  attempts_by_step : Array[(String, Int32)]
}

///|
pub impl[A : @debug.Debug, E : @debug.Debug] Show for PlanReport[A, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PlanReport with Show::{output}

///|
/// Immutable multi-provider fallback plan executing `PlanStep`s in order.
/// If every step is exhausted, returns `ExitFailure` with the combined chronological
/// `@Concurrent.Cause[E]` across all failed steps.
pub struct ExecutionPlan[A, E] {
  priv steps : Array[PlanStep[A, E]]
}

///|
/// Construct an `ExecutionPlan[A, E]` from an ordered slice of `PlanStep`s.
pub fn[A, E] ExecutionPlan::new(
  steps : ArrayView[PlanStep[A, E]],
) -> ExecutionPlan[A, E] {
  let copied : Array[PlanStep[A, E]] = []
  for s in steps {
    copied.push(s)
  }
  { steps: copied, }
}

///|
/// Return a new `ExecutionPlan[A, E]` with `step` appended as the next fallback stage.
pub fn[A, E] ExecutionPlan::add_step(
  self : ExecutionPlan[A, E],
  step : PlanStep[A, E],
) -> ExecutionPlan[A, E] {
  let next = self.steps.copy()
  next.push(step)
  { steps: next, }
}

///|
/// Return the number of fallback steps configured in this plan.
pub fn[A, E] ExecutionPlan::step_count(self : ExecutionPlan[A, E]) -> Int32 {
  self.steps.length()
}

///|
/// Execute the plan and return a detailed `PlanReport[A, E]` containing the final
/// `@Concurrent.Exit[A, E]`, the winning step name (if any), and attempt counts per step.
pub async fn[A, E] ExecutionPlan::run_with_report(
  self : ExecutionPlan[A, E],
) -> PlanReport[A, E] noraise {
  if self.steps.is_empty() {
    return {
      exit: @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::die({
          message: "execution plan contains zero steps",
          location: "ExecutionPlan::run_with_report",
        }),
      ),
      succeeded_step: None,
      attempts_by_step: [],
    }
  }
  let mut combined_cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
  let attempts_by_step : Array[(String, Int32)] = []
  for step in self.steps {
    if @async.is_being_cancelled() {
      combined_cause = combined_cause.append_reason(
        Interrupt(UserRequested("execution plan cancelled")),
      )
      return {
        exit: @Concurrent.Exit::ExitFailure(combined_cause),
        succeeded_step: None,
        attempts_by_step,
      }
    }
    let max_att = if step.max_attempts < 1 { 1 } else { step.max_attempts }
    let mut used = 0
    for attempt in 0..<max_att {
      if @async.is_being_cancelled() {
        attempts_by_step.push((step.name, used))
        combined_cause = combined_cause.append_reason(
          Interrupt(UserRequested("execution plan cancelled")),
        )
        return {
          exit: @Concurrent.Exit::ExitFailure(combined_cause),
          succeeded_step: None,
          attempts_by_step,
        }
      }
      used = used + 1
      let out : @Concurrent.Outcome[A, E] = match
        (@async.handle_cancellation(() => (step.action)()) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "plan step '\{step.name}' raised: \{@debug.to_string(err)}",
                location: "ExecutionPlan::run_with_report",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("plan step '\{step.name}' cancelled"),
          )
      }
      match out {
        Success(v) => {
          attempts_by_step.push((step.name, used))
          return {
            exit: @Concurrent.Exit::ExitSuccess(v),
            succeeded_step: Some(step.name),
            attempts_by_step,
          }
        }
        Interrupted(_) | InterruptedWithCleanup(_, _) => {
          attempts_by_step.push((step.name, used))
          combined_cause = combined_cause.combine(out.to_cause())
          return {
            exit: @Concurrent.Exit::ExitFailure(combined_cause),
            succeeded_step: None,
            attempts_by_step,
          }
        }
        Defect(_) => {
          combined_cause = combined_cause.combine(out.to_cause())
          break
        }
        Failure(e) | FailureWithCleanup(e, _) => {
          combined_cause = combined_cause.combine(out.to_cause())
          if !(step.while_error)(e) {
            break
          }
          if attempt + 1 < max_att && step.backoff_ms > 0L {
            let sleep_ms = if step.backoff_ms > 2147483647L {
              2147483647
            } else {
              step.backoff_ms.to_int()
            }
            let slept = @async.handle_cancellation(() => @async.sleep(sleep_ms)) catch {
              _ => None
            }
            if slept is None {
              attempts_by_step.push((step.name, used))
              combined_cause = combined_cause.append_reason(
                Interrupt(UserRequested("execution plan backoff cancelled")),
              )
              return {
                exit: @Concurrent.Exit::ExitFailure(combined_cause),
                succeeded_step: None,
                attempts_by_step,
              }
            }
          }
        }
      }
    }
    attempts_by_step.push((step.name, used))
  }
  {
    exit: @Concurrent.Exit::ExitFailure(combined_cause),
    succeeded_step: None,
    attempts_by_step,
  }
}

///|
/// Execute the fallback plan, returning `ExitSuccess(value)` from the first succeeding step
/// or `ExitFailure(combined_cause)` accumulating every failure across exhausted steps.
pub async fn[A, E] ExecutionPlan::run(
  self : ExecutionPlan[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  self.run_with_report().exit
}
