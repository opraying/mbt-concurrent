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
pub extend CancelReason with Show::{output, to_string}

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
pub extend Defect with Show::{output, to_string}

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
pub extend CleanupFailure with Show::{output, to_string}

///|
/// Structured timeout error carrying the elapsed/configured timeout threshold in milliseconds.
#derive(Eq, @debug.Debug)
pub(all) struct TimeoutError {
  message : String
  duration_ms : Int64
}

///|
pub impl Show for TimeoutError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend TimeoutError with Show::{output, to_string}

///|
/// Construct a `TimeoutError` for `duration_ms` with an optional custom diagnostic message.
pub fn TimeoutError::make(
  duration_ms~ : Int64,
  message? : String,
) -> TimeoutError {
  let msg = match message {
    Some(m) => m
    None => "operation timed out after \{duration_ms}ms"
  }
  { message: msg, duration_ms, }
}

///|
/// Structured error indicating that a bounded resource or queue exceeded its capacity.
#derive(Eq, @debug.Debug)
pub(all) struct ExceededCapacityError {
  message : String
  capacity : Int32
}

///|
pub impl Show for ExceededCapacityError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ExceededCapacityError with Show::{output, to_string}

///|
/// Construct an `ExceededCapacityError` for `capacity` with an optional custom diagnostic message.
pub fn ExceededCapacityError::make(
  capacity~ : Int32,
  message? : String,
) -> ExceededCapacityError {
  let msg = match message {
    Some(m) => m
    None => "exceeded capacity of \{capacity}"
  }
  { message: msg, capacity, }
}

///|
/// Structured error indicating that an operation received an invalid argument.
#derive(Eq, @debug.Debug)
pub(all) struct IllegalArgumentError {
  message : String
}

///|
pub impl Show for IllegalArgumentError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend IllegalArgumentError with Show::{output, to_string}

///|
/// Construct an `IllegalArgumentError` with `message`.
pub fn IllegalArgumentError::make(message : String) -> IllegalArgumentError {
  { message, }
}

///|
/// Structured error indicating that an expected element or lookup target was absent.
#derive(Eq, @debug.Debug)
pub(all) struct NoSuchElementError {
  message : String
}

///|
pub impl Show for NoSuchElementError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend NoSuchElementError with Show::{output, to_string}

///|
/// Construct a `NoSuchElementError` with an optional custom diagnostic message.
pub fn NoSuchElementError::make(message? : String) -> NoSuchElementError {
  let msg = match message {
    Some(m) => m
    None => "no such element"
  }
  { message: msg, }
}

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
/// Return the number of atomic reasons recorded in this `Cause[E]`.
pub fn[E] Cause::size(self : Cause[E]) -> Int32 {
  self.reasons.length()
}

///|
/// Collapse a `Cause[E]` into a single summary string, prioritizing typed failures,
/// then defects, then cleanup failures, then interruptions.
pub fn[E] Cause::squash_with(
  self : Cause[E],
  on_fail : (E) -> String,
) -> String {
  match self.find_fail() {
    Some(e) => on_fail(e)
    None =>
      match self.find_die() {
        Some(d) => d.message
        None => {
          let cleanups = self.all_cleanup_failures()
          if !cleanups.is_empty() {
            format_cleanup_summary(cleanups[:])
          } else {
            match self.find_interrupt() {
              Some(r) => @debug.to_string(r)
              None => ""
            }
          }
        }
      }
  }
}

///|
/// Return the first typed domain failure `E` in this cause, if present.
pub fn[E] Cause::find_fail(self : Cause[E]) -> E? {
  self.first_failure()
}

///|
/// Alias for `first_failure`: return the primary typed domain failure if present.
pub fn[E] Cause::squash_option(self : Cause[E]) -> E? {
  self.first_failure()
}

///|
/// Construct a `Cause[E]` containing a single `Die` defect from a plain `message` and optional `location`.
pub fn[E] Cause::die_message(
  message : String,
  location~ : String = "concurrent",
) -> Cause[E] {
  Cause::die({ message, location, })
}

///|
/// Flip a `Cause[E?]` into `Cause[E]?`: returns `None` if the cause only contains `Fail(None)` reasons,
/// otherwise strips `Fail(None)` and unwraps all `Fail(Some(e))` while preserving defects/interrupts/cleanups.
pub fn[E] Cause::flip_option(self : Cause[E?]) -> Cause[E]? {
  let out : Array[Reason[E]] = []
  for r in self.reasons {
    match r {
      Fail(Some(e)) => out.push(Fail(e))
      Fail(None) => ()
      Die(d) => out.push(Die(d))
      Interrupt(c) => out.push(Interrupt(c))
      Cleanup(cf) => out.push(Cleanup(cf))
    }
  }
  if out.is_empty() {
    None
  } else {
    Some({ reasons: out, })
  }
}

///|
/// Return `true` when every atomic reason in `other` is present in `self`.
pub fn[E : Eq] Cause::contains(self : Cause[E], other : Cause[E]) -> Bool {
  for want in other.reasons {
    let mut found = false
    for have in self.reasons {
      if have == want {
        found = true
        break
      }
    }
    if !found {
      return false
    }
  }
  true
}

///|
/// Return the first unexpected `Defect` in this cause, if present.
pub fn[E] Cause::find_die(self : Cause[E]) -> Defect? {
  for r in self.reasons {
    if r is Die(d) {
      return Some(d)
    }
  }
  None
}

///|
/// Return the first `CancelReason` in this cause, if present.
pub fn[E] Cause::find_interrupt(self : Cause[E]) -> CancelReason? {
  for r in self.reasons {
    if r is Interrupt(c) {
      return Some(c)
    }
  }
  None
}

///|
/// Return a copy of this cause with all `Interrupt` reasons removed.
pub fn[E] Cause::strip_interrupts(self : Cause[E]) -> Cause[E] {
  self.filter_reasons(r => !(r is Interrupt(_)))
}

///|
/// Return a copy of this cause with all typed `Fail` reasons removed.
pub fn[E] Cause::strip_failures(self : Cause[E]) -> Cause[E] {
  self.filter_reasons(r => !(r is Fail(_)))
}

///|
/// Return a cause retaining only unexpected `Die` defect reasons.
pub fn[E] Cause::keep_defects(self : Cause[E]) -> Cause[E] {
  self.filter_reasons(r => r is Die(_))
}

///|
/// Return `true` when this cause is non-empty and contains only typed `Fail` reasons.
pub fn[E] Cause::is_fail_only(self : Cause[E]) -> Bool {
  if self.reasons.is_empty() {
    return false
  }
  for r in self.reasons {
    if !(r is Fail(_)) {
      return false
    }
  }
  true
}

///|
/// Return `true` when this cause is non-empty and contains only `Interrupt` reasons.
pub fn[E] Cause::is_interrupted_only(self : Cause[E]) -> Bool {
  if self.reasons.is_empty() {
    return false
  }
  for r in self.reasons {
    if !(r is Interrupt(_)) {
      return false
    }
  }
  true
}

///|
/// Return `true` when this cause is non-empty and contains only `Die` defect reasons.
pub fn[E] Cause::is_die_only(self : Cause[E]) -> Bool {
  if self.reasons.is_empty() {
    return false
  }
  for r in self.reasons {
    if !(r is Die(_)) {
      return false
    }
  }
  true
}

///|
/// Map typed domain failures inside a `Cause[E]` while preserving defects,
/// interrupts, and cleanup failures verbatim.
pub fn[E, F] Cause::map(self : Cause[E], f : (E) -> F) -> Cause[F] {
  self.map_error(f)
}

///|
/// Flat-map each typed domain failure `Fail(e)` into a nested `Cause[F]`,
/// preserving defects, interrupts, and cleanup failures verbatim in order.
pub fn[E, F] Cause::flat_map(self : Cause[E], f : (E) -> Cause[F]) -> Cause[F] {
  let out : Array[Reason[F]] = []
  for r in self.reasons {
    match r {
      Fail(e) =>
        for inner in f(e).reasons {
          out.push(inner)
        }
      Die(d) => out.push(Die(d))
      Interrupt(c) => out.push(Interrupt(c))
      Cleanup(cf) => out.push(Cleanup(cf))
    }
  }
  { reasons: out, }
}

///|
/// Return a new `Cause[E]` retaining only reasons satisfying `predicate`.
pub fn[E] Cause::filter_reasons(
  self : Cause[E],
  predicate : (Reason[E]) -> Bool,
) -> Cause[E] {
  let out : Array[Reason[E]] = []
  for r in self.reasons {
    if predicate(r) {
      out.push(r)
    }
  }
  { reasons: out, }
}

///|
/// Render this `Cause[E]` as a multi-line human-readable diagnostic using `format_error`.
pub fn[E] Cause::pretty_with(
  self : Cause[E],
  format_error : (E) -> String,
) -> String {
  if self.reasons.is_empty() {
    return "EmptyCause"
  }
  let sb = StringBuilder()
  for i in 0..<self.reasons.length() {
    if i > 0 {
      sb.write_string("\n")
    }
    match self.reasons[i] {
      Fail(e) => {
        sb.write_string("Fail: ")
        sb.write_string(format_error(e))
      }
      Die(d) => {
        sb.write_string("Die(")
        sb.write_string(d.location)
        sb.write_string("): ")
        sb.write_string(d.message)
      }
      Interrupt(c) => {
        sb.write_string("Interrupt: ")
        sb.write_string(@debug.to_string(c))
      }
      Cleanup(cf) => {
        sb.write_string("Cleanup(")
        sb.write_string(cf.resource)
        if cf.timed_out {
          sb.write_string(", timed_out")
        }
        sb.write_string("): ")
        sb.write_string(cf.message)
      }
    }
  }
  sb.to_string()
}

///|
/// Render this `Cause[E]` as a multi-line human-readable diagnostic string.
pub fn[E : Show] Cause::pretty(self : Cause[E]) -> String {
  self.pretty_with(e => e.to_string())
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
pub extend ExitStatus with Show::{output, to_string}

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
/// Construct a successful `Outcome[A, E]`.
pub fn[A, E] Outcome::succeed(value : A) -> Outcome[A, E] {
  Success(value)
}

///|
/// Construct a failed `Outcome[A, E]` carrying a typed domain error.
pub fn[A, E] Outcome::fail(err : E) -> Outcome[A, E] {
  Failure(err)
}

///|
/// Construct a failed `Outcome[A, E]` from a lossless `Cause[E]`.
pub fn[A, E] Outcome::fail_cause(cause : Cause[E]) -> Outcome[A, E] {
  Outcome::from_cause(cause, location="Outcome::fail_cause")
}

///|
/// Construct a failed `Outcome[A, E]` carrying an unexpected `Defect`.
pub fn[A, E] Outcome::die(defect : Defect) -> Outcome[A, E] {
  Defect(defect)
}

///|
/// Construct a failed `Outcome[A, E]` carrying a `CancelReason`.
pub fn[A, E] Outcome::interrupt(reason : CancelReason) -> Outcome[A, E] {
  Interrupted(reason)
}

///|
/// Monadic bind over `Outcome[A, E]`, short-circuiting on any non-`Success` outcome.
pub fn[A, B, E] Outcome::flat_map(
  self : Outcome[A, E],
  f : (A) -> Outcome[B, E],
) -> Outcome[B, E] {
  match self {
    Success(a) => f(a)
    Failure(e) => Failure(e)
    FailureWithCleanup(e, fs) => FailureWithCleanup(e, fs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, fs) => InterruptedWithCleanup(r, fs)
    Defect(d) => Defect(d)
  }
}

///|
/// Flatten a nested `Outcome[Outcome[A, E], E]` into `Outcome[A, E]`.
pub fn[A, E] Outcome::flatten(
  self : Outcome[Outcome[A, E], E],
) -> Outcome[A, E] {
  self.flat_map(inner => inner)
}

///|
/// Combine two outcomes into a pair, preserving failure causes when either or both fail.
pub fn[A, B, E] Outcome::zip(
  self : Outcome[A, E],
  other : Outcome[B, E],
) -> Outcome[(A, B), E] {
  self.zip_with(other, (a, b) => (a, b))
}

///|
/// Combine two outcomes using `f`, preserving primary failures and cleanup failures.
pub fn[A, B, C, E] Outcome::zip_with(
  self : Outcome[A, E],
  other : Outcome[B, E],
  f : (A, B) -> C,
) -> Outcome[C, E] {
  match (self, other) {
    (Success(a), Success(b)) => Success(f(a, b))
    (Success(_), Failure(e)) => Failure(e)
    (Success(_), FailureWithCleanup(e, fs)) => FailureWithCleanup(e, fs)
    (Success(_), Interrupted(r)) => Interrupted(r)
    (Success(_), InterruptedWithCleanup(r, fs)) => InterruptedWithCleanup(r, fs)
    (Success(_), Defect(d)) => Defect(d)
    (Failure(e), Success(_)) => Failure(e)
    (FailureWithCleanup(e, fs), Success(_)) => FailureWithCleanup(e, fs)
    (Interrupted(r), Success(_)) => Interrupted(r)
    (InterruptedWithCleanup(r, fs), Success(_)) => InterruptedWithCleanup(r, fs)
    (Defect(d), Success(_)) => Defect(d)
    (_, _) =>
      Outcome::from_cause(
        self.to_cause().combine(other.to_cause()),
        location="Outcome::zip_with",
      )
  }
}

///|
/// Return the success value or compute a fallback from the failure `Cause[E]`.
pub fn[A, E] Outcome::get_or_else(
  self : Outcome[A, E],
  on_failure : (Cause[E]) -> A,
) -> A {
  match self {
    Success(a) => a
    _ => on_failure(self.to_cause())
  }
}

///|
/// Recover from a typed domain failure (`Failure` or `FailureWithCleanup`) using `f`.
/// Defects and interruptions are preserved untouched.
pub fn[A, E, F] Outcome::catch_all(
  self : Outcome[A, E],
  f : (E) -> Outcome[A, F],
) -> Outcome[A, F] {
  match self {
    Success(a) => Success(a)
    Failure(e) | FailureWithCleanup(e, _) => f(e)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, fs) => InterruptedWithCleanup(r, fs)
    Defect(d) => Defect(d)
  }
}

///|
/// Recover from a typed domain failure by running `fallback`.
/// Defects and interruptions are preserved untouched.
pub fn[A, E, F] Outcome::or_else(
  self : Outcome[A, E],
  fallback : () -> Outcome[A, F],
) -> Outcome[A, F] {
  self.catch_all(_ => fallback())
}

///|
/// Selectively recover from a typed domain failure when `f(err)` returns `Some(next)`.
/// Unmatched failures, defects, and interruptions are preserved untouched.
pub fn[A, E] Outcome::catch_some(
  self : Outcome[A, E],
  f : (E) -> Outcome[A, E]?,
) -> Outcome[A, E] {
  match self {
    Failure(e) | FailureWithCleanup(e, _) =>
      match f(e) {
        Some(recovered) => recovered
        None => self
      }
    _ => self
  }
}

///|
/// Observe the success value via `f` without modifying this outcome.
pub fn[A, E] Outcome::tap(
  self : Outcome[A, E],
  f : (A) -> Unit,
) -> Outcome[A, E] {
  if self is Success(a) {
    f(a)
  }
  self
}

///|
/// Observe a typed domain failure via `f` without modifying this outcome.
pub fn[A, E] Outcome::tap_error(
  self : Outcome[A, E],
  f : (E) -> Unit,
) -> Outcome[A, E] {
  match self {
    Failure(e) | FailureWithCleanup(e, _) => f(e)
    _ => ()
  }
  self
}

///|
/// Return `true` when this outcome is `Success(a)` and `predicate(a)` holds.
pub fn[A, E] Outcome::exists(
  self : Outcome[A, E],
  predicate : (A) -> Bool,
) -> Bool {
  match self {
    Success(a) => predicate(a)
    _ => false
  }
}

///|
/// Execute `f` on the success value if this outcome is `Success(_)`.
pub fn[A, E] Outcome::for_each(self : Outcome[A, E], f : (A) -> Unit) -> Unit {
  if self is Success(a) {
    f(a)
  }
}

///|
/// Extract `Some(value)` if this outcome succeeded, or `None` otherwise.
pub fn[A, E] Outcome::value_option(self : Outcome[A, E]) -> A? {
  match self {
    Success(a) => Some(a)
    _ => None
  }
}

///|
/// Pattern-match an `Outcome[A, E]` with explicit `on_success` and `on_failure` handlers.
pub fn[A, B, E] Outcome::match_outcome(
  self : Outcome[A, E],
  on_success~ : (A) -> B,
  on_failure~ : (Cause[E]) -> B,
) -> B {
  match self {
    Success(a) => on_success(a)
    _ => on_failure(self.to_cause())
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
/// Construct a successful `Exit[A, E]`.
pub fn[A, E] Exit::succeed(value : A) -> Exit[A, E] {
  ExitSuccess(value)
}

///|
/// Construct a failed `Exit[A, E]` carrying a single typed domain failure.
pub fn[A, E] Exit::fail(err : E) -> Exit[A, E] {
  ExitFailure(Cause::fail(err))
}

///|
/// Construct a failed `Exit[A, E]` from a lossless `Cause[E]`.
pub fn[A, E] Exit::fail_cause(cause : Cause[E]) -> Exit[A, E] {
  ExitFailure(cause)
}

///|
/// Construct a failed `Exit[A, E]` carrying an unexpected `Defect`.
pub fn[A, E] Exit::die(defect : Defect) -> Exit[A, E] {
  ExitFailure(Cause::die(defect))
}

///|
/// Construct a failed `Exit[A, E]` carrying a `CancelReason`.
pub fn[A, E] Exit::interrupt(reason : CancelReason) -> Exit[A, E] {
  ExitFailure(Cause::interrupt(reason))
}

///|
/// Combine two exits into a pair, preserving both failure causes losslessly when both fail.
pub fn[A, B, E] Exit::zip(
  self : Exit[A, E],
  other : Exit[B, E],
) -> Exit[(A, B), E] {
  self.zip_with(other, (a, b) => (a, b))
}

///|
/// Combine two exits using `f`, preserving both failure causes losslessly when both fail.
pub fn[A, B, C, E] Exit::zip_with(
  self : Exit[A, E],
  other : Exit[B, E],
  f : (A, B) -> C,
) -> Exit[C, E] {
  match (self, other) {
    (ExitSuccess(a), ExitSuccess(b)) => ExitSuccess(f(a, b))
    (ExitFailure(c1), ExitFailure(c2)) => ExitFailure(c1.combine(c2))
    (ExitFailure(c), _) => ExitFailure(c)
    (_, ExitFailure(c)) => ExitFailure(c)
  }
}

///|
/// Monadic bind over `Exit[A, E]`, short-circuiting on `ExitFailure`.
pub fn[A, B, E] Exit::flat_map(
  self : Exit[A, E],
  f : (A) -> Exit[B, E],
) -> Exit[B, E] {
  match self {
    ExitSuccess(a) => f(a)
    ExitFailure(cause) => ExitFailure(cause)
  }
}

///|
/// Flatten a nested `Exit[Exit[A, E], E]` into `Exit[A, E]`.
pub fn[A, E] Exit::flatten(self : Exit[Exit[A, E], E]) -> Exit[A, E] {
  match self {
    ExitSuccess(inner) => inner
    ExitFailure(cause) => ExitFailure(cause)
  }
}

///|
/// Return the success value or compute a fallback from the failure `Cause[E]`.
pub fn[A, E] Exit::get_or_else(
  self : Exit[A, E],
  on_failure : (Cause[E]) -> A,
) -> A {
  match self {
    ExitSuccess(a) => a
    ExitFailure(cause) => on_failure(cause)
  }
}

///|
/// Return `true` when this exit is `ExitSuccess(a)` and `predicate(a)` holds.
pub fn[A, E] Exit::exists(self : Exit[A, E], predicate : (A) -> Bool) -> Bool {
  match self {
    ExitSuccess(a) => predicate(a)
    ExitFailure(_) => false
  }
}

///|
/// Execute `f` on the success value if this exit is `ExitSuccess(_)`.
pub fn[A, E] Exit::for_each(self : Exit[A, E], f : (A) -> Unit) -> Unit {
  match self {
    ExitSuccess(a) => f(a)
    ExitFailure(_) => ()
  }
}

///|
/// Pattern-match an `Exit[A, E]` with explicit `on_success` and `on_failure` handlers.
pub fn[A, B, E] Exit::match_exit(
  self : Exit[A, E],
  on_success~ : (A) -> B,
  on_failure~ : (Cause[E]) -> B,
) -> B {
  match self {
    ExitSuccess(a) => on_success(a)
    ExitFailure(cause) => on_failure(cause)
  }
}

///|
/// Extract `Some(cause)` if this exit failed, or `None` on success.
pub fn[A, E] Exit::cause_option(self : Exit[A, E]) -> Cause[E]? {
  match self {
    ExitSuccess(_) => None
    ExitFailure(cause) => Some(cause)
  }
}

///|
/// Extract `Some(value)` if this exit succeeded, or `None` on failure.
pub fn[A, E] Exit::value_option(self : Exit[A, E]) -> A? {
  match self {
    ExitSuccess(a) => Some(a)
    ExitFailure(_) => None
  }
}

///|
fn[E, F] cause_without_failures(cause : Cause[E]) -> Cause[F] {
  let out : Array[Reason[F]] = []
  for r in cause.reasons {
    match r {
      Fail(_) => ()
      Die(d) => out.push(Die(d))
      Interrupt(c) => out.push(Interrupt(c))
      Cleanup(cf) => out.push(Cleanup(cf))
    }
  }
  { reasons: out, }
}

///|
/// Recover from a typed domain failure inside `Exit[A, E]` using `f`.
/// Causes without a typed `Fail` reason (defects, interrupts, cleanup-only) are preserved.
pub fn[A, E, F] Exit::catch_all(
  self : Exit[A, E],
  f : (E) -> Exit[A, F],
) -> Exit[A, F] {
  match self {
    ExitSuccess(a) => ExitSuccess(a)
    ExitFailure(cause) =>
      match cause.find_fail() {
        Some(e) => f(e)
        None => ExitFailure(cause_without_failures(cause))
      }
  }
}

///|
/// Recover from a typed domain failure inside `Exit[A, E]` by running `fallback`.
/// Causes without a typed `Fail` reason (defects, interrupts) are preserved.
pub fn[A, E, F] Exit::or_else(
  self : Exit[A, E],
  fallback : () -> Exit[A, F],
) -> Exit[A, F] {
  self.catch_all(_ => fallback())
}

///|
/// Selectively recover from a typed domain failure when `f(err)` returns `Some(next)`.
/// Unmatched failures, defects, and interruptions are preserved untouched.
pub fn[A, E] Exit::catch_some(
  self : Exit[A, E],
  f : (E) -> Exit[A, E]?,
) -> Exit[A, E] {
  match self {
    ExitFailure(cause) =>
      match cause.find_fail() {
        Some(e) =>
          match f(e) {
            Some(recovered) => recovered
            None => self
          }
        None => self
      }
    ExitSuccess(_) => self
  }
}

///|
/// Observe the success value via `f` without modifying this exit.
pub fn[A, E] Exit::tap(self : Exit[A, E], f : (A) -> Unit) -> Exit[A, E] {
  if self is ExitSuccess(a) {
    f(a)
  }
  self
}

///|
/// Observe a typed domain failure via `f` without modifying this exit.
pub fn[A, E] Exit::tap_error(self : Exit[A, E], f : (E) -> Unit) -> Exit[A, E] {
  if self is ExitFailure(cause) {
    match cause.find_fail() {
      Some(e) => f(e)
      None => ()
    }
  }
  self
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
