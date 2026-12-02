/// - **Overlay**: raii-async — Effect v4 `Pull` done-cause predicates, filters, exit conversion, and `catch_done` recovery.

///|
/// Terminal completion payload carried in a `PullError` cause (Effect v4 `Cause.Done<L>` parity).
#derive(Eq, @debug.Debug)
pub(all) struct PullDone[L] {
  value : L
}

///|
pub impl[L : @debug.Debug] Show for PullDone[L] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PullDone with Show::{output}

///|
/// Tagged union of an ordinary pull error (`Error(E)`) and a clean completion
/// signal carrying leftover `L` (`Done(L)`), modeling Effect v4's
/// `E | Cause.Done<L>` error channel for low-level `Pull` cause combinators.
#derive(Eq, @debug.Debug)
pub(all) enum PullError[E, L] {
  Error(E)
  Done(L)
}

///|
pub impl[E : @debug.Debug, L : @debug.Debug] Show for PullError[E, L] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PullError with Show::{output}

///|
fn[E, L] strip_done_reasons(
  cause : @Concurrent.Cause[PullError[E, L]],
) -> @Concurrent.Cause[E] {
  let reasons : Array[@Concurrent.Reason[E]] = []
  for reason in cause.reasons {
    match reason {
      Fail(Done(_)) => ()
      Fail(Error(e)) => reasons.push(Fail(e))
      Die(d) => reasons.push(Die(d))
      Interrupt(r) => reasons.push(Interrupt(r))
      Cleanup(cf) => reasons.push(Cleanup(cf))
    }
  }
  { reasons, }
}

///|
/// Return `true` if `reason` is a `Fail(Done(_))` completion signal
/// (Effect v4 `Pull.isDoneFailure` parity).
pub fn[E, L] Pull::is_done_failure(
  reason : @Concurrent.Reason[PullError[E, L]],
) -> Bool {
  match reason {
    Fail(Done(_)) => true
    _ => false
  }
}

///|
/// Return `true` if `cause` contains at least one `Fail(Done(_))` completion
/// reason (Effect v4 `Pull.isDoneCause` parity).
pub fn[E, L] Pull::is_done_cause(
  cause : @Concurrent.Cause[PullError[E, L]],
) -> Bool {
  for reason in cause.reasons {
    if Pull::is_done_failure(reason) {
      return true
    }
  }
  false
}

///|
/// Separate a `Done` completion signal from ordinary failures in `cause`
/// (Effect v4 `Pull.filterDone` parity).
///
/// Succeeds with `Ok({ value })` when `cause` contains a `Done` signal and no
/// other non-interrupt failures. When `Done` was merged with a real failure
/// (such as a typed error, defect, or cleanup failure), returns `Err` with the
/// `Done` reasons stripped. When no `Done` signal is present, returns `Err`
/// with the original cause converted to `@Concurrent.Cause[E]`.
pub fn[E, L] Pull::filter_done(
  cause : @Concurrent.Cause[PullError[E, L]],
) -> Result[PullDone[L], @Concurrent.Cause[E]] {
  let mut done : L? = None
  let mut has_failure = false
  for reason in cause.reasons {
    match reason {
      Fail(Done(l)) => if done is None { done = Some(l) }
      Interrupt(_) => ()
      _ => has_failure = true
    }
  }
  match done {
    None => Err(strip_done_reasons(cause))
    Some(l) =>
      if has_failure {
        Err(strip_done_reasons(cause))
      } else {
        Ok({ value: l, })
      }
  }
}

///|
/// Detect a `Unit` `Done` completion signal in `cause`, stripping it on mixed
/// failure causes (Effect v4 `Pull.filterDoneVoid` parity).
pub fn[E] Pull::filter_done_void(
  cause : @Concurrent.Cause[PullError[E, Unit]],
) -> Result[PullDone[Unit], @Concurrent.Cause[E]] {
  Pull::filter_done(cause)
}

///|
/// Keep `cause` only when it contains no `Done` completion reasons, returning
/// `Ok(@Concurrent.Cause[E])` if every failure is non-done or `Err(cause)`
/// unchanged if any `Done` signal is present (Effect v4 `Pull.filterNoDone` parity).
pub fn[E, L] Pull::filter_no_done(
  cause : @Concurrent.Cause[PullError[E, L]],
) -> Result[@Concurrent.Cause[E], @Concurrent.Cause[PullError[E, L]]] {
  if Pull::is_done_cause(cause) {
    Err(cause)
  } else {
    Ok(strip_done_reasons(cause))
  }
}

///|
/// Extract the leftover payload `L` from a pure (or interrupt-only) `Done`
/// cause, or return `Err` with the remaining non-done `@Concurrent.Cause[E]`
/// (Effect v4 `Pull.filterDoneLeftover` parity).
pub fn[E, L] Pull::filter_done_leftover(
  cause : @Concurrent.Cause[PullError[E, L]],
) -> Result[L, @Concurrent.Cause[E]] {
  match Pull::filter_done(cause) {
    Ok(done) => Ok(done.value)
    Err(remaining) => Err(remaining)
  }
}

///|
/// Convert a `PullError` cause into an `@Concurrent.Exit[L, E]`, treating a
/// pure (or interrupt-only) `Done(leftover)` cause as `ExitSuccess(leftover)`
/// and any remaining failure cause as `ExitFailure` (Effect v4
/// `Pull.doneExitFromCause` parity).
pub fn[E, L] Pull::done_exit_from_cause(
  cause : @Concurrent.Cause[PullError[E, L]],
) -> @Concurrent.Exit[L, E] {
  match Pull::filter_done(cause) {
    Ok(done) => @Concurrent.Exit::ExitSuccess(done.value)
    Err(remaining) => @Concurrent.Exit::ExitFailure(remaining)
  }
}

///|
/// Recover when this `Pull` reaches clean `End` by switching to the replacement
/// `Pull` produced by `on_done`, while passing emitted chunks and ordinary
/// `Halt(cause)` failures through untouched (Effect v4 `Pull.catchDone` parity).
pub fn[A, E] Pull::catch_done(
  self : Pull[A, E],
  on_done : () -> Pull[A, E],
) -> Pull[A, E] {
  let fallback : Ref[Pull[A, E]?] = { val: None, }
  Pull::new(() => {
    for ;; {
      match fallback.val {
        Some(fb) => return fb.next()
        None =>
          match self.next() {
            Emit(chunk) => return Emit(chunk)
            Halt(cause) => return Halt(cause)
            End => fallback.val = Some(on_done())
          }
      }
    }
  })
}
