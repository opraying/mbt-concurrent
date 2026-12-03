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
/// The interruptor as `Cause::pretty` prints it in `at fiber (...)`, like
/// Effect prints the interrupting fiber id: `UserRequested(id)` is `id`
/// (`unknown` when empty, Effect's interrupt without a fiber id); any other
/// reason is its debug form (`TimedOut(5000)`, `Shutdown("drain")`, ...).
pub fn CancelReason::interruptor_label(self : CancelReason) -> String {
  match self {
    UserRequested("") => "unknown"
    UserRequested(id) => id
    other => @debug.to_string(other)
  }
}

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
/// Unlike Effect's `Cause.combine`, structurally equal reasons are all kept (this works
/// for any `E`, including error types without `Eq`); use `Cause::combine_dedupe` for
/// Effect's de-duplicating semantics.
pub fn[E] Cause::combine(self : Cause[E], other : Cause[E]) -> Cause[E] {
  let out = self.reasons.copy()
  for r in other.reasons {
    out.push(r)
  }
  { reasons: out, }
}

///|
/// Combine two causes like Effect v4 `Cause.combine`: the reasons of `self` followed by
/// those of `other`, keeping only the first occurrence of structurally equal reasons
/// (duplicates already inside `self` or `other` are dropped as well). When either side
/// is empty the other one is returned unchanged.
pub fn[E : Eq] Cause::combine_dedupe(
  self : Cause[E],
  other : Cause[E],
) -> Cause[E] {
  if self.reasons.is_empty() {
    return other
  }
  if other.reasons.is_empty() {
    return self
  }
  let out : Array[Reason[E]] = []
  for r in self.reasons {
    if !out.contains(r) {
      out.push(r)
    }
  }
  for r in other.reasons {
    if !out.contains(r) {
      out.push(r)
    }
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
#alias(has_interrupts)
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
/// Collapse a `Cause[E]` into a single summary string like Effect's `Cause.squash`:
/// the first typed failure, else the first defect's message, else the cleanup failures,
/// else `"All fibers interrupted without error"` for an interrupt-only cause and
/// `"Empty cause"` for an empty one.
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
          } else if self.reasons.is_empty() {
            "Empty cause"
          } else {
            "All fibers interrupted without error"
          }
        }
      }
  }
}

///|
/// Return the first typed domain failure `E` in this cause, if present.
#alias(find_error_option)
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
#alias(has_interrupts_only)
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
/// Render this `Cause[E]` like Effect's `Cause.pretty`, using `format_error` for typed
/// failures. Each failure, defect and cleanup failure is one error block
/// (`Error: <message>`; a defect with a non-empty location adds an
/// `    at <location>` frame; a cleanup failure renders as `CleanupError: ...`), and the
/// blocks are joined by newlines. An empty message renders as `Unknown error: `.
/// Interrupts are only rendered when nothing else failed, as Effect's
/// `InterruptError: All fibers interrupted without error` block listing each
/// interruptor. An empty cause renders as the empty string.
pub fn[E] Cause::pretty_with(
  self : Cause[E],
  format_error : (E) -> String,
) -> String {
  let blocks : Array[String] = []
  let interrupts : Array[CancelReason] = []
  for reason in self.reasons {
    match reason {
      Interrupt(c) => interrupts.push(c)
      _ => blocks.push(reason_pretty(reason, format_error, frames=true))
    }
  }
  if blocks.is_empty() && !interrupts.is_empty() {
    let sb = StringBuilder()
    sb.write_string(
      "InterruptError: All fibers interrupted without error {\n  [cause]: InterruptCause: The fiber was interrupted by:",
    )
    for c in interrupts {
      sb.write_string("\n      at fiber (")
      sb.write_string(c.interruptor_label())
      sb.write_string(")")
    }
    sb.write_string("\n}")
    return sb.to_string()
  }
  blocks.join("\n")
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
      } else {
        let interrupts = cause.all_interrupts()
        if !interrupts.is_empty() {
          if cleanups.is_empty() {
            Interrupted(interrupts[0])
          } else {
            InterruptedWithCleanup(interrupts[0], cleanups)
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
    Failure(e) => f(e)
    FailureWithCleanup(e, fs) =>
      f(e).attach_cleanup_failures(fs[:], location="Outcome::catch_all")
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
    Failure(e) =>
      match f(e) {
        Some(recovered) => recovered
        None => self
      }
    FailureWithCleanup(e, fs) =>
      match f(e) {
        Some(recovered) =>
          recovered.attach_cleanup_failures(
            fs[:],
            location="Outcome::catch_some",
          )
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
#alias(get_cause)
pub fn[A, E] Exit::cause_option(self : Exit[A, E]) -> Cause[E]? {
  match self {
    ExitSuccess(_) => None
    ExitFailure(cause) => Some(cause)
  }
}

///|
/// Extract `Some(value)` if this exit succeeded, or `None` on failure.
#alias(get_success)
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
        Some(e) => {
          let remaining = cause_without_failures(cause)
          let recovered = f(e)
          if remaining.is_empty() {
            recovered
          } else {
            match recovered {
              ExitSuccess(_) => ExitFailure(remaining)
              ExitFailure(next_cause) =>
                ExitFailure(remaining.combine(next_cause))
            }
          }
        }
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
            Some(recovered) => {
              let remaining = cause_without_failures(cause)
              if remaining.is_empty() {
                recovered
              } else {
                match recovered {
                  ExitSuccess(_) => ExitFailure(remaining)
                  ExitFailure(next_cause) =>
                    ExitFailure(remaining.combine(next_cause))
                }
              }
            }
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

///|
/// Structured error wrapping a failure of unknown shape (Effect `UnknownError`).
#derive(Eq, @debug.Debug)
pub(all) struct UnknownError {
  message : String
}

///|
pub impl Show for UnknownError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend UnknownError with Show::{output, to_string}

///|
/// Construct an `UnknownError` with an optional diagnostic `message`.
pub fn UnknownError::make(message? : String) -> UnknownError {
  { message: message.unwrap_or("An unknown error occurred"), }
}

///|
/// Build a `Cause[E]` from a sequence of reasons, preserving their order.
pub fn[E] Cause::from_reasons(reasons : ArrayView[Reason[E]]) -> Cause[E] {
  { reasons: reasons.to_owned(), }
}

///|
/// Return `true` if this cause contains at least one typed `Fail` reason.
pub fn[E] Cause::has_fails(self : Cause[E]) -> Bool {
  for r in self.reasons {
    if r is Fail(_) {
      return true
    }
  }
  false
}

///|
/// Return `true` if this cause contains at least one `Die` defect reason.
pub fn[E] Cause::has_dies(self : Cause[E]) -> Bool {
  for r in self.reasons {
    if r is Die(_) {
      return true
    }
  }
  false
}

///|
/// Return the first typed failure as `Ok(error)`, or `Err(cause)` carrying the remaining
/// (failure-free) reasons when the cause holds no typed failure.
pub fn[E, F] Cause::find_error(self : Cause[E]) -> Result[E, Cause[F]] {
  match self.first_failure() {
    Some(e) => Ok(e)
    None => Err(cause_without_failures(self))
  }
}

///|
/// Return the first defect as `Ok(defect)`, or `Err(self)` when the cause holds no defect.
pub fn[E] Cause::find_defect(self : Cause[E]) -> Result[Defect, Cause[E]] {
  match self.find_die() {
    Some(d) => Ok(d)
    None => Err(self)
  }
}

///|
/// Collapse this cause into its single most important message using `Show` for typed
/// failures (see `squash_with`).
pub fn[E : Show] Cause::squash(self : Cause[E]) -> String {
  self.squash_with(e => e.to_string())
}

///|
/// Effect's message rule: an empty message renders as `Unknown error: `.
fn pretty_message(message : String) -> String {
  if message == "" {
    "Unknown error: "
  } else {
    message
  }
}

///|
fn[E] reason_pretty(
  reason : Reason[E],
  format_error : (E) -> String,
  frames~ : Bool = false,
) -> String {
  match reason {
    Fail(e) => "Error: " + pretty_message(format_error(e))
    Die(d) =>
      "Error: " +
      pretty_message(d.message) +
      (if frames && d.location != "" { "\n    at " + d.location } else { "" })
    Interrupt(_) => "InterruptError: All fibers interrupted without error"
    Cleanup(cf) =>
      "CleanupError: " +
      pretty_message(
        (if cf.resource == "" { "" } else { cf.resource + ": " }) +
        cf.message +
        (if cf.timed_out { " (timed out)" } else { "" }),
      )
  }
}

///|
/// Render each error of this cause as one `<name>: <message>` line, like the errors of
/// Effect's `Cause.prettyErrors`, using `format_error` for typed failures. Interrupts
/// are skipped unless nothing else failed, in which case the result is the single
/// `InterruptError: All fibers interrupted without error`. An empty cause yields an
/// empty array.
pub fn[E] Cause::pretty_errors_with(
  self : Cause[E],
  format_error : (E) -> String,
) -> Array[String] {
  let out : Array[String] = []
  let mut interrupted = false
  for reason in self.reasons {
    match reason {
      Interrupt(_) => interrupted = true
      _ => out.push(reason_pretty(reason, format_error, frames=false))
    }
  }
  if out.is_empty() && interrupted {
    out.push("InterruptError: All fibers interrupted without error")
  }
  out
}

///|
/// Render every reason of this cause as its own diagnostic line using `Show`.
pub fn[E : Show] Cause::pretty_errors(self : Cause[E]) -> Array[String] {
  self.pretty_errors_with(e => e.to_string())
}

///|
/// Return `true` if this exit failed with at least one typed `Fail` reason.
pub fn[A, E] Exit::has_fails(self : Exit[A, E]) -> Bool {
  self is ExitFailure(cause) && cause.has_fails()
}

///|
/// Return `true` if this exit failed with at least one defect.
pub fn[A, E] Exit::has_dies(self : Exit[A, E]) -> Bool {
  self is ExitFailure(cause) && cause.has_dies()
}

///|
/// Return `true` if this exit failed with at least one interruption.
pub fn[A, E] Exit::has_interrupts(self : Exit[A, E]) -> Bool {
  self is ExitFailure(cause) && cause.has_interrupt()
}

///|
/// Return the first typed failure of a failed exit, or `None` for successes and for
/// failures without a typed error.
pub fn[A, E] Exit::find_error_option(self : Exit[A, E]) -> E? {
  match self {
    ExitSuccess(_) => None
    ExitFailure(cause) => cause.first_failure()
  }
}

///|
/// Return the first typed failure as `Ok(error)`; otherwise `Err(self)` (retyped, since no
/// typed failure remains) so the caller can keep handling the original exit.
pub fn[A, E, F] Exit::find_error(self : Exit[A, E]) -> Result[E, Exit[A, F]] {
  match self {
    ExitSuccess(a) => Err(ExitSuccess(a))
    ExitFailure(cause) =>
      match cause.first_failure() {
        Some(e) => Ok(e)
        None => Err(ExitFailure(cause_without_failures(cause)))
      }
  }
}

///|
/// Return the first defect as `Ok(defect)`, or `Err(self)` when this exit is a success or
/// holds no defect.
pub fn[A, E] Exit::find_defect(self : Exit[A, E]) -> Result[Defect, Exit[A, E]] {
  match self {
    ExitFailure(cause) if cause.find_die() is Some(d) => Ok(d)
    _ => Err(self)
  }
}

///|
/// Transform both channels at once: `on_success` maps the value, `on_failure` maps typed
/// failures (defects, interrupts and cleanup failures are preserved).
pub fn[A, B, E, F] Exit::map_both(
  self : Exit[A, E],
  on_failure~ : (E) -> F,
  on_success~ : (A) -> B,
) -> Exit[B, F] {
  match self {
    ExitSuccess(a) => ExitSuccess(on_success(a))
    ExitFailure(cause) => ExitFailure(cause.map_error(on_failure))
  }
}

///|
/// Discard the success value, keeping the failure cause.
pub fn[A, E] Exit::as_void(self : Exit[A, E]) -> Exit[Unit, E] {
  match self {
    ExitSuccess(_) => ExitSuccess(())
    ExitFailure(cause) => ExitFailure(cause)
  }
}

///|
/// Collapse many exits into one: success when every exit succeeded, otherwise a failure
/// whose cause combines the causes of all failed exits in order.
pub fn[A, E] Exit::as_void_all(exits : ArrayView[Exit[A, E]]) -> Exit[Unit, E] {
  let reasons : Array[Reason[E]] = []
  let mut failed = false
  for exit in exits {
    if exit is ExitFailure(cause) {
      failed = true
      for r in cause.reasons {
        reasons.push(r)
      }
    }
  }
  if failed {
    ExitFailure({ reasons, })
  } else {
    ExitSuccess(())
  }
}

///|
/// Construct a successful unit `Exit[Unit, E]` (Effect `Exit.void` parity).
pub fn[E] Exit::unit() -> Exit[Unit, E] {
  ExitSuccess(())
}

///|
/// Non-breaking wrapper pairing a lossless `Cause[E]` with structured key-value
/// diagnostic annotations (preserving `v0.4.0` `Cause[E]` and `Reason[E]` layouts).
#derive(Eq, @debug.Debug)
pub struct AnnotatedCause[E] {
  cause : Cause[E]
  annotations : Map[String, String]
}

///|
pub impl[E : @debug.Debug] Show for AnnotatedCause[E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend AnnotatedCause with Show::{output}

///|
/// Attach key-value diagnostic `entries` to `self`, returning an `AnnotatedCause[E]`.
/// When `overwrite` is `false` (default), earlier entries win over later duplicate keys.
pub fn[E] Cause::annotate(
  self : Cause[E],
  entries : ArrayView[(String, String)],
  overwrite~ : Bool = false,
) -> AnnotatedCause[E] {
  let annotations : Map[String, String] = Map([])
  for pair in entries {
    let (k, v) = pair
    if overwrite || !annotations.contains(k) {
      annotations[k] = v
    }
  }
  { cause: self, annotations, }
}

///|
/// Attach additional diagnostic `entries` onto an existing `AnnotatedCause[E]`.
/// When `overwrite` is `false` (default), existing keys are preserved.
pub fn[E] AnnotatedCause::annotate(
  self : AnnotatedCause[E],
  entries : ArrayView[(String, String)],
  overwrite~ : Bool = false,
) -> AnnotatedCause[E] {
  let annotations = self.annotations.copy()
  for pair in entries {
    let (k, v) = pair
    if overwrite || !annotations.contains(k) {
      annotations[k] = v
    }
  }
  { cause: self.cause, annotations, }
}

///|
/// Return the underlying lossless `Cause[E]` of an `AnnotatedCause[E]`.
pub fn[E] AnnotatedCause::cause(self : AnnotatedCause[E]) -> Cause[E] {
  self.cause
}

///|
/// Return a copy of the diagnostic annotations attached to an `AnnotatedCause[E]`.
pub fn[E] AnnotatedCause::annotations(
  self : AnnotatedCause[E],
) -> Map[String, String] {
  self.annotations.copy()
}

///|
/// Map typed domain failures inside an `AnnotatedCause[E]` while preserving all
/// diagnostic annotations verbatim.
pub fn[E, F] AnnotatedCause::map(
  self : AnnotatedCause[E],
  f : (E) -> F,
) -> AnnotatedCause[F] {
  { cause: self.cause.map(f), annotations: self.annotations.copy(), }
}

///|
/// Flat-map typed domain failures inside an `AnnotatedCause[E]` into a `Cause[F]`
/// while preserving all diagnostic annotations verbatim.
pub fn[E, F] AnnotatedCause::flat_map(
  self : AnnotatedCause[E],
  f : (E) -> Cause[F],
) -> AnnotatedCause[F] {
  { cause: self.cause.flat_map(f), annotations: self.annotations.copy(), }
}

///|
/// Flat-map typed domain failures inside an `AnnotatedCause[E]` into another
/// `AnnotatedCause[F]`, preserving outer annotations and merging inner annotations.
pub fn[E, F] AnnotatedCause::flat_map_annotated(
  self : AnnotatedCause[E],
  f : (E) -> AnnotatedCause[F],
) -> AnnotatedCause[F] {
  let out : Array[Reason[F]] = []
  let annotations = self.annotations.copy()
  for r in self.cause.reasons {
    match r {
      Fail(e) => {
        let inner = f(e)
        for ir in inner.cause.reasons {
          out.push(ir)
        }
        inner.annotations.each((k, v) => {
          if !annotations.contains(k) {
            annotations[k] = v
          }
        })
      }
      Die(d) => out.push(Die(d))
      Interrupt(c) => out.push(Interrupt(c))
      Cleanup(cf) => out.push(Cleanup(cf))
    }
  }
  { cause: { reasons: out, }, annotations, }
}

///|
/// Combine two `AnnotatedCause[E]` values in chronological order, preserving
/// annotations from both (earlier keys take precedence on conflict).
pub fn[E] AnnotatedCause::combine(
  self : AnnotatedCause[E],
  other : AnnotatedCause[E],
) -> AnnotatedCause[E] {
  let annotations = self.annotations.copy()
  other.annotations.each((k, v) => {
    if !annotations.contains(k) {
      annotations[k] = v
    }
  })
  { cause: self.cause.combine(other.cause), annotations, }
}

///|
/// Combine an `AnnotatedCause[E]` with an unannotated `Cause[E]`, preserving
/// all diagnostic annotations.
pub fn[E] AnnotatedCause::combine_cause(
  self : AnnotatedCause[E],
  other : Cause[E],
) -> AnnotatedCause[E] {
  { cause: self.cause.combine(other), annotations: self.annotations.copy(), }
}

///|
/// Return a copy of the diagnostic annotations attached to an `AnnotatedCause[E]`.
pub fn[E] Cause::annotations(
  annotated : AnnotatedCause[E],
) -> Map[String, String] {
  annotated.annotations.copy()
}

///|
/// Extract structured diagnostic annotations for a single `Reason[E]`
/// (`kind`, and `location`/`message`/`reason` when present).
pub fn[E] Cause::reason_annotations(reason : Reason[E]) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  match reason {
    Fail(_) => out["kind"] = "fail"
    Die(defect) => {
      out["kind"] = "die"
      if defect.message != "" {
        out["message"] = defect.message
      }
      if defect.location != "" {
        out["location"] = defect.location
      }
    }
    Interrupt(cancel_reason) => {
      out["kind"] = "interrupt"
      out["reason"] = cancel_reason.to_string()
    }
    Cleanup(cleanup) => {
      out["kind"] = "cleanup"
      if cleanup.resource != "" {
        out["resource"] = cleanup.resource
      }
      if cleanup.message != "" {
        out["message"] = cleanup.message
      }
      if cleanup.timed_out {
        out["timed_out"] = "true"
      }
    }
  }
  out
}

///|
/// Graceful completion signal carried in a failure channel to indicate normal producer
/// termination (Effect `Cause.Done` parity).
#derive(Eq, @debug.Debug)
pub(all) struct Done[A] {
  value : A
}

///|
pub impl[A : @debug.Debug] Show for Done[A] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Done with Show::{output}

///|
/// Construct a standalone `Fail` reason (Effect `Cause.makeFailReason` parity).
pub fn[E] Cause::make_fail_reason(error : E) -> Reason[E] {
  Fail(error)
}

///|
/// Construct a standalone `Die` defect reason (Effect `Cause.makeDieReason` parity).
pub fn[E] Cause::make_die_reason(defect : Defect) -> Reason[E] {
  Die(defect)
}

///|
/// Construct a standalone `Interrupt` reason (Effect `Cause.makeInterruptReason` parity).
pub fn[E] Cause::make_interrupt_reason(reason : CancelReason) -> Reason[E] {
  Interrupt(reason)
}

///|
/// Return `true` when `reason` is a `Reason::Fail(_)` variant (Effect `Cause.isFailReason` parity).
pub fn[E] Cause::is_fail_reason(reason : Reason[E]) -> Bool {
  reason is Fail(_)
}

///|
/// Return `true` when `reason` is a `Reason::Die(_)` variant (Effect `Cause.isDieReason` parity).
pub fn[E] Cause::is_die_reason(reason : Reason[E]) -> Bool {
  reason is Die(_)
}

///|
/// Return `true` when `reason` is a `Reason::Interrupt(_)` variant (Effect `Cause.isInterruptReason` parity).
pub fn[E] Cause::is_interrupt_reason(reason : Reason[E]) -> Bool {
  reason is Interrupt(_)
}

///|
/// Extract the distinct interruptors of this `Cause[E]` (first occurrence order, like
/// the set Effect returns) as `Ok(interrupts)` when the cause has an interruption, or
/// `Err(self)` otherwise (Effect `Cause.filterInterruptors`). `UserRequested("")`
/// (an interrupt with no known interruptor, Effect's interrupt without a fiber
/// id) is left out of the list.
pub fn[E] Cause::filter_interruptors(
  self : Cause[E],
) -> Result[Array[CancelReason], Cause[E]] {
  let all = self.all_interrupts()
  if all.is_empty() {
    return Err(self)
  }
  let interrupts : Array[CancelReason] = []
  for c in all {
    if c != UserRequested("") && !interrupts.contains(c) {
      interrupts.push(c)
    }
  }
  Ok(interrupts)
}

///|
/// Construct a `Cause[Done[A]]` carrying a single graceful completion signal `Done({ value })`
/// (Effect `Cause.done` parity).
pub fn[A] Cause::done(value : A) -> Cause[Done[A]] {
  Cause::fail({ value, })
}

///|
/// Return `true` when this `Cause[Done[A]]` carries a `Done` failure signal
/// (Effect `Cause.isDone` parity).
pub fn[A] Cause::is_done(self : Cause[Done[A]]) -> Bool {
  self.first_failure() is Some(_)
}

///|
/// Filter an `Exit[A, E]` for the success variant: returns `Ok(self)` on `ExitSuccess`,
/// or `Err(self)` on `ExitFailure` (Effect `Exit.filterSuccess` parity).
pub fn[A, E] Exit::filter_success(
  self : Exit[A, E],
) -> Result[Exit[A, E], Exit[A, E]] {
  match self {
    ExitSuccess(_) => Ok(self)
    ExitFailure(_) => Err(self)
  }
}

///|
/// Extract the success value of an `Exit[A, E]` as `Ok(value)`, or `Err(self)` on failure
/// (Effect `Exit.filterValue` parity).
pub fn[A, E] Exit::filter_value(self : Exit[A, E]) -> Result[A, Exit[A, E]] {
  match self {
    ExitSuccess(a) => Ok(a)
    ExitFailure(_) => Err(self)
  }
}

///|
/// Filter an `Exit[A, E]` for the failure variant: returns `Ok(self)` on `ExitFailure`,
/// or `Err(self)` on `ExitSuccess` (Effect `Exit.filterFailure` parity).
pub fn[A, E] Exit::filter_failure(
  self : Exit[A, E],
) -> Result[Exit[A, E], Exit[A, E]] {
  match self {
    ExitFailure(_) => Ok(self)
    ExitSuccess(_) => Err(self)
  }
}

///|
/// Extract the failure `Cause[E]` of an `Exit[A, E]` as `Ok(cause)`, or `Err(self)` on success
/// (Effect `Exit.filterCause` parity).
pub fn[A, E] Exit::filter_cause(
  self : Exit[A, E],
) -> Result[Cause[E], Exit[A, E]] {
  match self {
    ExitFailure(cause) => Ok(cause)
    ExitSuccess(_) => Err(self)
  }
}
