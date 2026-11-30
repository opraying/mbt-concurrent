/// - **Overlay**: sum-view — Lossless flat Effect-v4-style failure model (`Cause`, `Exit`, `Outcome`, `ExitStatus`).

///|
/// Structured cancellation reason distinguishing user cancel, fail-fast sibling abort,
/// timeout, supersession, and graceful shutdown.
#derive(Eq, @debug.Debug)
pub(all) enum CancelReason {
  UserRequested(String)
  SiblingFailed(String)
  TimedOut(Int64)
  Superseded(String)
  Shutdown(String)
}

///|
pub impl Show for CancelReason with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CancelReason with Show::{output}

///|
/// Unexpected defect / panic record captured without conflating it with typed domain errors.
#derive(Eq, @debug.Debug)
pub(all) struct Defect {
  message : String
  location : String
}

///|
pub impl Show for Defect with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Defect with Show::{output}

///|
/// Resource cleanup failure recorded during scope or bracket teardown.
#derive(Eq, @debug.Debug)
pub(all) struct CleanupFailure {
  resource : String
  message : String
  timed_out : Bool
}

///|
pub impl Show for CleanupFailure with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CleanupFailure with Show::{output}

///|
/// Single atomic reason in a flat lossless `Cause[E]`.
#derive(Eq, @debug.Debug)
pub(all) enum Reason[E] {
  Fail(E)
  Die(Defect)
  Interrupt(CancelReason)
  Cleanup(CleanupFailure)
}

///|
pub impl[E : @debug.Debug] Show for Reason[E] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Reason with Show::{output}

///|
/// Lossless flat multi-reason failure representation (Effect v4 redesign).
/// Preserves primary errors, sibling failures, defects, interrupts, and cleanup failures
/// without overwriting earlier causes.
#derive(Eq, @debug.Debug)
pub(all) struct Cause[E] {
  reasons : Array[Reason[E]]
}

///|
pub impl[E : @debug.Debug] Show for Cause[E] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Cause with Show::{output}

///|
/// Construct an empty `Cause[E]`.
pub fn[E] Cause::empty() -> Cause[E] {
  { reasons: [], }
}

///|
/// Return `true` when this cause carries zero reasons.
pub fn[E] Cause::is_empty(self : Cause[E]) -> Bool {
  self.reasons.is_empty()
}

///|
/// Construct a `Cause[E]` containing a single typed domain failure.
pub fn[E] Cause::fail(err : E) -> Cause[E] {
  { reasons: [Fail(err)], }
}

///|
/// Construct a `Cause[E]` containing a single unexpected defect.
pub fn[E] Cause::die(defect : Defect) -> Cause[E] {
  { reasons: [Die(defect)], }
}

///|
/// Construct a `Cause[E]` containing a single interruption reason.
pub fn[E] Cause::interrupt(reason : CancelReason) -> Cause[E] {
  { reasons: [Interrupt(reason)], }
}

///|
/// Construct a `Cause[E]` containing a single cleanup failure.
pub fn[E] Cause::cleanup(failure : CleanupFailure) -> Cause[E] {
  { reasons: [Cleanup(failure)], }
}

///|
/// Append a reason to a copy of this cause without mutating the original.
pub fn[E] Cause::append_reason(self : Cause[E], reason : Reason[E]) -> Cause[E] {
  let next = self.reasons.copy()
  next.push(reason)
  { reasons: next, }
}

///|
/// Combine two causes in chronological order without losing any reason.
pub fn[E] Cause::combine(self : Cause[E], other : Cause[E]) -> Cause[E] {
  let out = self.reasons.copy()
  for r in other.reasons {
    out.push(r)
  }
  { reasons: out, }
}

///|
/// Return the first typed domain failure recorded in this cause, if any.
pub fn[E] Cause::first_failure(self : Cause[E]) -> E? {
  for r in self.reasons {
    if r is Fail(e) {
      return Some(e)
    }
  }
  None
}

///|
/// Return all typed domain failures recorded in this cause in chronological order.
pub fn[E] Cause::all_failures(self : Cause[E]) -> Array[E] {
  let out : Array[E] = []
  for r in self.reasons {
    if r is Fail(e) {
      out.push(e)
    }
  }
  out
}

///|
/// Return all defects recorded in this cause.
pub fn[E] Cause::all_defects(self : Cause[E]) -> Array[Defect] {
  let out : Array[Defect] = []
  for r in self.reasons {
    if r is Die(d) {
      out.push(d)
    }
  }
  out
}

///|
/// Return all interruption reasons recorded in this cause.
pub fn[E] Cause::all_interrupts(self : Cause[E]) -> Array[CancelReason] {
  let out : Array[CancelReason] = []
  for r in self.reasons {
    if r is Interrupt(c) {
      out.push(c)
    }
  }
  out
}

///|
/// Return all cleanup failures recorded in this cause.
pub fn[E] Cause::all_cleanup_failures(self : Cause[E]) -> Array[CleanupFailure] {
  let out : Array[CleanupFailure] = []
  for r in self.reasons {
    if r is Cleanup(f) {
      out.push(f)
    }
  }
  out
}

///|
/// Return `true` if this cause contains at least one interruption reason.
pub fn[E] Cause::has_interrupt(self : Cause[E]) -> Bool {
  for r in self.reasons {
    if r is Interrupt(_) {
      return true
    }
  }
  false
}

///|
/// Iterate over all recorded reasons in chronological order.
pub fn[E] Cause::iter(self : Cause[E]) -> Iter[Reason[E]] {
  self.reasons.iter()
}

///|
/// Map typed domain failures inside a `Cause[E]` while preserving defects,
/// interrupts, and cleanup failures verbatim.
pub fn[E, F] Cause::map_error(self : Cause[E], f : (E) -> F) -> Cause[F] {
  let out : Array[Reason[F]] = []
  for r in self.reasons {
    match r {
      Fail(e) => out.push(Fail(f(e)))
      Die(d) => out.push(Die(d))
      Interrupt(c) => out.push(Interrupt(c))
      Cleanup(cf) => out.push(Cleanup(cf))
    }
  }
  { reasons: out, }
}

///|
/// Exit summary delivered to scope finalizers so cleanup can distinguish
/// normal completion from failure, cancellation, or defect.
#derive(Eq, @debug.Debug)
pub(all) enum ExitStatus {
  Succeeded
  Failed(String)
  Interrupted(CancelReason)
  Defected(Defect)
}

///|
pub impl Show for ExitStatus with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ExitStatus with Show::{output}

///|
/// Strategy controlling whether a scope runs finalizers sequentially (LIFO) or in parallel.
#derive(Eq, @debug.Debug)
pub(all) enum FinalizerStrategy {
  Sequential
  Parallel
}

///|
pub impl Show for FinalizerStrategy with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend FinalizerStrategy with Show::{output}

///|
/// Direct-style execution outcome preserving primary domain failures and interruptions
/// alongside any cleanup failures incurred during teardown.
#derive(Eq, @debug.Debug)
pub(all) enum Outcome[A, E] {
  Success(A)
  Failure(E)
  Interrupted(CancelReason)
  InterruptedWithCleanup(CancelReason, Array[CleanupFailure])
  Defect(Defect)
  FailureWithCleanup(E, Array[CleanupFailure])
}

///|
pub impl[A : @debug.Debug, E : @debug.Debug] Show for Outcome[A, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Outcome with Show::{output}

///|
/// Return `true` when the outcome is `Success(_)`.
pub fn[A, E] Outcome::is_success(self : Outcome[A, E]) -> Bool {
  self is Success(_)
}

///|
/// Return `true` when the outcome carries a typed domain failure (`Failure` or `FailureWithCleanup`).
pub fn[A, E] Outcome::is_failure(self : Outcome[A, E]) -> Bool {
  match self {
    Failure(_) | FailureWithCleanup(_, _) => true
    _ => false
  }
}

///|
/// Return `true` when the outcome represents cancellation (`Interrupted` or `InterruptedWithCleanup`).
pub fn[A, E] Outcome::is_interrupted(self : Outcome[A, E]) -> Bool {
  match self {
    Interrupted(_) | InterruptedWithCleanup(_, _) => true
    _ => false
  }
}

///|
/// Return `true` when the outcome is an unexpected `Defect(_)`.
pub fn[A, E] Outcome::is_defect(self : Outcome[A, E]) -> Bool {
  self is Defect(_)
}

///|
/// Extract the primary typed domain error, if present.
pub fn[A, E] Outcome::primary_error(self : Outcome[A, E]) -> E? {
  match self {
    Failure(e) | FailureWithCleanup(e, _) => Some(e)
    _ => None
  }
}

///|
/// Extract the cancellation reason, if interrupted.
pub fn[A, E] Outcome::cancel_reason(self : Outcome[A, E]) -> CancelReason? {
  match self {
    Interrupted(r) | InterruptedWithCleanup(r, _) => Some(r)
    _ => None
  }
}

///|
/// Return a copy of all cleanup failures attached to this outcome.
pub fn[A, E] Outcome::cleanup_failures(
  self : Outcome[A, E],
) -> Array[CleanupFailure] {
  match self {
    FailureWithCleanup(_, fs) | InterruptedWithCleanup(_, fs) => fs.copy()
    _ => []
  }
}

///|
/// Return `true` when one or more cleanup failures are attached.
pub fn[A, E] Outcome::has_cleanup_failures(self : Outcome[A, E]) -> Bool {
  match self {
    FailureWithCleanup(_, fs) | InterruptedWithCleanup(_, fs) => !fs.is_empty()
    _ => false
  }
}

///|
/// Map the success value of an `Outcome[A, E]`.
pub fn[A, B, E] Outcome::map(
  self : Outcome[A, E],
  f : (A) -> B,
) -> Outcome[B, E] {
  match self {
    Success(a) => Success(f(a))
    Failure(e) => Failure(e)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, fs) => InterruptedWithCleanup(r, fs)
    Defect(d) => Defect(d)
    FailureWithCleanup(e, fs) => FailureWithCleanup(e, fs)
  }
}

///|
/// Map the domain error of an `Outcome[A, E]`.
pub fn[A, E, F] Outcome::map_error(
  self : Outcome[A, E],
  f : (E) -> F,
) -> Outcome[A, F] {
  match self {
    Success(a) => Success(a)
    Failure(e) => Failure(f(e))
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, fs) => InterruptedWithCleanup(r, fs)
    Defect(d) => Defect(d)
    FailureWithCleanup(e, fs) => FailureWithCleanup(f(e), fs)
  }
}

///|
/// Attach cleanup failures to an outcome without ever discarding the primary failure
/// or interruption reason.
pub fn[A, E] Outcome::attach_cleanup_failures(
  self : Outcome[A, E],
  cleanup_failures : ArrayView[CleanupFailure],
  location~ : String = "unknown",
) -> Outcome[A, E] {
  if cleanup_failures.is_empty() {
    return self
  }
  let extra : Array[CleanupFailure] = []
  for item in cleanup_failures {
    extra.push(item)
  }
  match self {
    Failure(e) => FailureWithCleanup(e, extra)
    FailureWithCleanup(e, existing) => {
      let merged = existing.copy()
      for item in extra {
        merged.push(item)
      }
      FailureWithCleanup(e, merged)
    }
    Interrupted(reason) => InterruptedWithCleanup(reason, extra)
    InterruptedWithCleanup(reason, existing) => {
      let merged = existing.copy()
      for item in extra {
        merged.push(item)
      }
      InterruptedWithCleanup(reason, merged)
    }
    Defect(d) => {
      let summary = format_cleanup_summary(extra[:])
      Defect({
        message: "\{d.message}; cleanup failures: \{summary}",
        location: d.location,
      })
    }
    Success(_) => {
      let summary = format_cleanup_summary(extra[:])
      Defect({
        message: "cleanup failed after primary success: \{summary}",
        location,
      })
    }
  }
}

///|
/// Convert an `Outcome[A, E]` into a lossless flat `Cause[E]`.
pub fn[A, E] Outcome::to_cause(self : Outcome[A, E]) -> Cause[E] {
  match self {
    Success(_) => Cause::empty()
    Failure(e) => Cause::fail(e)
    Interrupted(r) => Cause::interrupt(r)
    InterruptedWithCleanup(r, fs) => {
      let reasons : Array[Reason[E]] = [Interrupt(r)]
      for cf in fs {
        reasons.push(Cleanup(cf))
      }
      { reasons, }
    }
    Defect(d) => Cause::die(d)
    FailureWithCleanup(e, fs) => {
      let reasons : Array[Reason[E]] = [Fail(e)]
      for cf in fs {
        reasons.push(Cleanup(cf))
      }
      { reasons, }
    }
  }
}

///|
/// Reconstruct an `Outcome[A, E]` from a non-empty `Cause[E]`.
pub fn[A, E] Outcome::from_cause(
  cause : Cause[E],
  location~ : String = "Outcome::from_cause",
) -> Outcome[A, E] {
  let cleanups = cause.all_cleanup_failures()
  match cause.first_failure() {
    Some(e) =>
      if cleanups.is_empty() {
        Failure(e)
      } else {
        FailureWithCleanup(e, cleanups)
      }
    None => {
      let interrupts = cause.all_interrupts()
      if !interrupts.is_empty() {
        if cleanups.is_empty() {
          Interrupted(interrupts[0])
        } else {
          InterruptedWithCleanup(interrupts[0], cleanups)
        }
      } else {
        let defects = cause.all_defects()
        if !defects.is_empty() {
          let base = defects[0]
          if cleanups.is_empty() {
            Defect(base)
          } else {
            Defect({
              message: "\{base.message}; cleanup failures: \{format_cleanup_summary(cleanups[:])}",
              location: base.location,
            })
          }
        } else if !cleanups.is_empty() {
          Defect({
            message: "cleanup failures: \{format_cleanup_summary(cleanups[:])}",
            location,
          })
        } else {
          Defect({ message: "empty failure cause", location, })
        }
      }
    }
  }
}

///|
/// Summarize this outcome into an `ExitStatus` for scope finalizers.
pub fn[A, E] Outcome::exit_status(self : Outcome[A, E]) -> ExitStatus {
  self.exit_status_with(_ => "domain failure")
}

///|
/// Summarize this outcome into an `ExitStatus` using a custom domain error formatter.
pub fn[A, E] Outcome::exit_status_with(
  self : Outcome[A, E],
  format_error : (E) -> String,
) -> ExitStatus {
  match self {
    Success(_) => Succeeded
    Failure(e) | FailureWithCleanup(e, _) => Failed(format_error(e))
    Interrupted(r) | InterruptedWithCleanup(r, _) => Interrupted(r)
    Defect(d) => Defected(d)
  }
}

///|
/// Effect v4 `Exit[A, E]` carrying either a success value or a lossless flat `Cause[E]`.
#derive(Eq, @debug.Debug)
pub(all) enum Exit[A, E] {
  ExitSuccess(A)
  ExitFailure(Cause[E])
}

///|
pub impl[A : @debug.Debug, E : @debug.Debug] Show for Exit[A, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Exit with Show::{output}

///|
/// Convert an `Outcome[A, E]` into an `Exit[A, E]`.
pub fn[A, E] Exit::from_outcome(out : Outcome[A, E]) -> Exit[A, E] {
  match out {
    Success(a) => ExitSuccess(a)
    _ => ExitFailure(out.to_cause())
  }
}

///|
/// Convert an `Exit[A, E]` back into an `Outcome[A, E]`.
pub fn[A, E] Exit::to_outcome(self : Exit[A, E]) -> Outcome[A, E] {
  match self {
    ExitSuccess(a) => Success(a)
    ExitFailure(cause) =>
      Outcome::from_cause(cause, location="Exit::to_outcome")
  }
}

///|
/// Return `true` when this exit is `ExitSuccess(_)`.
pub fn[A, E] Exit::is_success(self : Exit[A, E]) -> Bool {
  self is ExitSuccess(_)
}

///|
/// Return `true` when this exit is `ExitFailure(_)`.
pub fn[A, E] Exit::is_failure(self : Exit[A, E]) -> Bool {
  self is ExitFailure(_)
}

///|
/// Map the success value of an `Exit[A, E]`.
pub fn[A, B, E] Exit::map(self : Exit[A, E], f : (A) -> B) -> Exit[B, E] {
  match self {
    ExitSuccess(a) => ExitSuccess(f(a))
    ExitFailure(cause) => ExitFailure(cause)
  }
}

///|
/// Map the domain error inside an `Exit[A, E]`'s `Cause[E]`.
pub fn[A, E, F] Exit::map_error(self : Exit[A, E], f : (E) -> F) -> Exit[A, F] {
  match self {
    ExitSuccess(a) => ExitSuccess(a)
    ExitFailure(cause) => ExitFailure(cause.map_error(f))
  }
}

///|
fn format_cleanup_summary(failures : ArrayView[CleanupFailure]) -> String {
  let sb = StringBuilder()
  for i in 0..<failures.length() {
    if i > 0 {
      sb.write_string(", ")
    }
    let f = failures[i]
    sb.write_string(f.resource)
    sb.write_string(":")
    sb.write_string(f.message)
    if f.timed_out {
      sb.write_string("(timed_out)")
    }
  }
  sb.to_string()
}
