/// - **Overlay**: raii-async — Hierarchical `CancelToken`, exit-aware LIFO `Scope` with child `fork`, and sync brackets.

///|
let next_cancel_token_id : Ref[UInt64] = { val: 1UL, }

///|
/// Hierarchical cooperative cancellation token with nested shielding (`protect_from_cancel`).
/// Cancelling a parent token propagates deterministically to all child tokens.
pub struct CancelToken {
  priv id : UInt64
  priv mut cancelled : CancelReason?
  priv mut shielded_depth : Int32
  priv mut parent : CancelToken?
  priv children : Array[CancelToken]
}

///|
/// Create a fresh uncancelled `CancelToken`.
#alias(make)
pub fn CancelToken::new() -> CancelToken {
  let id = next_cancel_token_id.val
  next_cancel_token_id.val = id + 1UL
  { id, cancelled: None, shielded_depth: 0, parent: None, children: [], }
}

///|
/// Create a child `CancelToken` linked to this parent. If the parent is already cancelled,
/// the child starts cancelled with the same reason without retaining a parent reference.
pub fn CancelToken::child(self : CancelToken) -> CancelToken {
  let id = next_cancel_token_id.val
  next_cancel_token_id.val = id + 1UL
  match self.cancelled {
    Some(_) =>
      {
        id,
        cancelled: self.cancelled,
        shielded_depth: 0,
        parent: None,
        children: [],
      }
    None => {
      let c : CancelToken = {
        id,
        cancelled: None,
        shielded_depth: 0,
        parent: Some(self),
        children: [],
      }
      self.children.push(c)
      c
    }
  }
}

///|
fn CancelToken::remove_child(self : CancelToken, child_id : UInt64) -> Unit {
  let mut idx = -1
  for i in 0..<self.children.length() {
    if self.children[i].id == child_id {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(self.children.remove(idx))
  }
}

///|
/// Detach this child token from its parent so completed child operations do not
/// retain references on a long-lived parent `CancelToken`.
pub fn CancelToken::detach(self : CancelToken) -> Unit {
  match self.parent {
    Some(p) => {
      p.remove_child(self.id)
      self.parent = None
    }
    None => ()
  }
}

///|
/// Return the number of currently attached child tokens.
pub fn CancelToken::child_count(self : CancelToken) -> Int32 {
  self.children.length()
}

///|
/// Cancel this token (if not already cancelled), detach it from its parent, and
/// propagate the reason to all children (detaching them once propagated).
pub fn CancelToken::cancel(self : CancelToken, reason : CancelReason) -> Unit {
  if self.cancelled is None {
    self.cancelled = Some(reason)
  }
  self.detach()
  let snapshot = self.children.copy()
  self.children.clear()
  for c in snapshot {
    c.parent = None
    c.cancel(reason)
  }
}

///|
/// Return `true` if cancellation has been requested, ignoring active shielding.
pub fn CancelToken::is_cancelled(self : CancelToken) -> Bool {
  self.cancelled is Some(_)
}

///|
/// Return `true` if cancellation has been requested AND the token is not currently shielded.
pub fn CancelToken::is_effectively_cancelled(self : CancelToken) -> Bool {
  self.cancelled is Some(_) && self.shielded_depth == 0
}

///|
/// Return the recorded `CancelReason`, if cancelled.
pub fn CancelToken::reason(self : CancelToken) -> CancelReason? {
  self.cancelled
}

///|
/// Execute `f` inside a cancellation-shielded region. Uses `defer` so `shielded_depth`
/// is always restored even if `f` raises an error.
pub fn[T] CancelToken::protect_from_cancel(
  self : CancelToken,
  f : () -> T raise?,
) -> T raise? {
  self.shielded_depth = self.shielded_depth + 1
  defer {
    self.shielded_depth = self.shielded_depth - 1
  }
  f()
}

///|
/// Registered exit-aware finalizer entry inside a synchronous `Scope`.
pub struct ExitFinalizer {
  resource : String
  release : (ExitStatus) -> Result[Unit, String]
}

///|
priv enum ScopeEntry {
  Finalizer(ExitFinalizer)
  Child(Scope)
}

///|
/// Exit-aware LIFO resource scope supporting nested child scopes (`Scope::fork`),
/// closed-scope protection, `FinalizerStrategy`, and cumulative cleanup deadline tracking.
pub struct Scope {
  priv id : UInt64
  priv entries : Array[ScopeEntry]
  priv strategy : FinalizerStrategy
  priv mut parent : Scope?
  priv mut closed : Bool
  priv mut close_exit : ExitStatus?
  priv late_failures : Array[CleanupFailure]
}

///|
let next_scope_id : Ref[UInt64] = { val: 1UL, }

///|
/// Create a new open synchronous `Scope` with the given `FinalizerStrategy` (default `Sequential`).
#alias(make)
pub fn Scope::new(strategy~ : FinalizerStrategy = Sequential) -> Scope {
  let id = next_scope_id.val
  next_scope_id.val = id + 1UL
  {
    id,
    entries: [],
    strategy,
    parent: None,
    closed: false,
    close_exit: None,
    late_failures: [],
  }
}

///|
/// Return the `FinalizerStrategy` configured for this scope.
pub fn Scope::strategy(self : Scope) -> FinalizerStrategy {
  self.strategy
}

///|
/// Return `true` if this scope has already been closed.
pub fn Scope::is_closed(self : Scope) -> Bool {
  self.closed
}

///|
/// Return a copy of any cleanup failures triggered by late finalizer registrations
/// after this scope closed.
pub fn Scope::late_cleanup_failures(self : Scope) -> Array[CleanupFailure] {
  self.late_failures.copy()
}

///|
/// Fork a child `Scope` whose lifetime is bounded by this parent scope.
/// Closing the child early detaches it from the parent cleanly; closing the parent
/// automatically closes any remaining open children in unified registration-order LIFO
/// interleaved with parent finalizers.
pub fn Scope::fork(self : Scope) -> Result[Scope, String] {
  if self.closed {
    return Err("cannot fork child scope: parent scope already closed")
  }
  let child = Scope::new(strategy=self.strategy)
  child.parent = Some(self)
  self.entries.push(Child(child))
  Ok(child)
}

///|
fn Scope::detach_child(self : Scope, child_id : UInt64) -> Unit {
  let mut idx = -1
  for i in 0..<self.entries.length() {
    if self.entries[i] is Child(c) && c.id == child_id {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(self.entries.remove(idx))
  }
}

///|
/// Register an exit-aware finalizer on this scope. If the scope is already closed,
/// executes the finalizer immediately and records any failure in `late_cleanup_failures`.
#alias(add_finalizer_exit)
pub fn Scope::add_finalizer(
  self : Scope,
  resource : String,
  release : (ExitStatus) -> Result[Unit, String],
) -> Unit {
  ignore(self.add_finalizer_checked(resource, release))
}

///|
/// Register an exit-aware finalizer on this scope, returning `Err(CleanupFailure)` if
/// the scope is already closed and immediate execution fails.
pub fn Scope::add_finalizer_checked(
  self : Scope,
  resource : String,
  release : (ExitStatus) -> Result[Unit, String],
) -> Result[Unit, CleanupFailure] {
  if self.closed {
    let exit = match self.close_exit {
      Some(e) => e
      None => Failed("scope already closed")
    }
    match release(exit) {
      Ok(_) => return Ok(())
      Err(msg) => {
        let cf : CleanupFailure = { resource, message: msg, timed_out: false, }
        self.late_failures.push(cf)
        return Err(cf)
      }
    }
  }
  self.entries.push(Finalizer({ resource, release, }))
  Ok(())
}

///|
/// Acquire a resource and atomically register its exit-aware finalizer.
/// Refuses acquisition if the scope is already closed.
pub fn[R, E] Scope::try_acquire_release(
  self : Scope,
  resource : String,
  acquire : () -> Result[R, E],
  release : (R, ExitStatus) -> Result[Unit, String],
) -> Outcome[R, E] {
  if self.closed {
    return Defect({
      message: "cannot acquire '\{resource}': scope already closed",
      location: "Scope::try_acquire_release",
    })
  }
  match acquire() {
    Ok(r) => {
      self.entries.push(
        Finalizer({ resource, release: exit => release(r, exit), }),
      )
      Success(r)
    }
    Err(e) => Failure(e)
  }
}

///|
/// Acquire a resource and register its exit-aware finalizer, returning `Result[R, E]`.
/// If the scope was already closed, immediately releases the acquired resource.
pub fn[R, E] Scope::acquire_release(
  self : Scope,
  resource : String,
  acquire : () -> Result[R, E],
  release : (R, ExitStatus) -> Result[Unit, String],
) -> Result[R, E] {
  match acquire() {
    Ok(r) => {
      self.add_finalizer(resource, exit => release(r, exit))
      Ok(r)
    }
    Err(e) => Err(e)
  }
}

///|
/// Close this scope and any open child scopes in unified registration-order LIFO,
/// protected from cancellation via `token`, honoring this scope's `FinalizerStrategy`
/// (`Sequential` enforces a cumulative budget across entries; `Parallel` runs every
/// entry without skipping siblings and checks per-entry budget against `clock`).
#alias(close)
pub fn Scope::close_sequential(
  self : Scope,
  exit : ExitStatus,
  token : CancelToken,
  clock : Clock,
  cleanup_budget_ms : Int64,
) -> Array[CleanupFailure] {
  self.close_with_strategy(self.strategy, exit, token, clock, cleanup_budget_ms)
}

///|
/// Close this scope using an explicit `FinalizerStrategy`, overriding the scope's
/// default strategy for this close pass.
pub fn Scope::close_with_strategy(
  self : Scope,
  strategy : FinalizerStrategy,
  exit : ExitStatus,
  token : CancelToken,
  clock : Clock,
  cleanup_budget_ms : Int64,
) -> Array[CleanupFailure] {
  if self.closed {
    return self.late_failures.copy()
  }
  self.closed = true
  self.close_exit = Some(exit)
  match self.parent {
    Some(p) => {
      p.detach_child(self.id)
      self.parent = None
    }
    None => ()
  }
  let failures : Array[CleanupFailure] = []
  let start_ms = clock.now_ms()
  token.protect_from_cancel(() => {
    let entries_snapshot = self.entries.copy()
    self.entries.clear()
    match strategy {
      Sequential => {
        let mut i = entries_snapshot.length()
        while i > 0 {
          i = i - 1
          match entries_snapshot[i] {
            Child(child) => {
              let elapsed = clock.now_ms() - start_ms
              let remaining = if cleanup_budget_ms <= 0L {
                0L
              } else if elapsed >= cleanup_budget_ms {
                1L
              } else {
                cleanup_budget_ms - elapsed
              }
              let child_failures = child.close_sequential(
                exit, token, clock, remaining,
              )
              for cf in child_failures {
                failures.push(cf)
              }
            }
            Finalizer(fin) => {
              let before_elapsed = clock.now_ms() - start_ms
              if cleanup_budget_ms > 0L && before_elapsed >= cleanup_budget_ms {
                failures.push({
                  resource: fin.resource,
                  message: "cleanup skipped: cumulative budget \{cleanup_budget_ms}ms exceeded",
                  timed_out: true,
                })
                continue
              }
              let res = (fin.release)(exit)
              let after_elapsed = clock.now_ms() - start_ms
              match res {
                Ok(_) =>
                  if cleanup_budget_ms > 0L && after_elapsed > cleanup_budget_ms {
                    failures.push({
                      resource: fin.resource,
                      message: "cleanup overran budget (\{after_elapsed}ms > \{cleanup_budget_ms}ms)",
                      timed_out: true,
                    })
                  }
                Err(msg) =>
                  failures.push({
                    resource: fin.resource,
                    message: msg,
                    timed_out: cleanup_budget_ms > 0L &&
                    after_elapsed > cleanup_budget_ms,
                  })
              }
            }
          }
        }
      }
      Parallel => {
        // In synchronous Parallel mode, every registered entry executes without
        // sibling-skipping; each entry is evaluated against its own per-entry budget.
        let mut i = entries_snapshot.length()
        while i > 0 {
          i = i - 1
          match entries_snapshot[i] {
            Child(child) => {
              let child_failures = child.close_with_strategy(
                Parallel,
                exit,
                token,
                clock,
                cleanup_budget_ms,
              )
              for cf in child_failures {
                failures.push(cf)
              }
            }
            Finalizer(fin) => {
              let entry_start = clock.now_ms()
              let res = (fin.release)(exit)
              let entry_elapsed = clock.now_ms() - entry_start
              match res {
                Ok(_) =>
                  if cleanup_budget_ms > 0L && entry_elapsed > cleanup_budget_ms {
                    failures.push({
                      resource: fin.resource,
                      message: "cleanup overran budget (\{entry_elapsed}ms > \{cleanup_budget_ms}ms)",
                      timed_out: true,
                    })
                  }
                Err(msg) =>
                  failures.push({
                    resource: fin.resource,
                    message: msg,
                    timed_out: cleanup_budget_ms > 0L &&
                    entry_elapsed > cleanup_budget_ms,
                  })
              }
            }
          }
        }
      }
    }
  })
  for lf in self.late_failures {
    failures.push(lf)
  }
  failures
}

///|
/// Execute `body` with a fresh synchronous `Scope` that closes in LIFO order on exit,
/// returning both the lossless `Outcome[A, E]` and flat chronological `Cause[E]`.
pub fn[A, E] with_scope_sync(
  token : CancelToken,
  clock : Clock,
  cleanup_budget_ms : Int64,
  body : (Scope, CancelToken) -> Outcome[A, E],
) -> (Outcome[A, E], Cause[E]) {
  let scope = Scope::new()
  let primary : Outcome[A, E] = if token.is_effectively_cancelled() {
    let reason = match token.reason() {
      Some(r) => r
      None => UserRequested("cancelled before scope entry")
    }
    Interrupted(reason)
  } else {
    body(scope, token)
  }
  let exit_status = primary.exit_status()
  let cleanup_failures = scope.close_sequential(
    exit_status, token, clock, cleanup_budget_ms,
  )
  let mut cause = primary.to_cause()
  for cf in cleanup_failures {
    cause = cause.append_reason(Cleanup(cf))
  }
  let final_out = primary.attach_cleanup_failures(
    cleanup_failures[:],
    location="with_scope_sync",
  )
  (final_out, cause)
}

///|
/// Synchronous cancellation-protected acquire-use-release bracket returning both
/// the lossless `Outcome[A, E]` and flat chronological `Cause[E]`.
/// Acquisition runs shielded from outer cancellation so acquired resources never leak.
pub fn[R, A, E] bracket_protected_sync_with_cause(
  resource_name : String,
  token : CancelToken,
  clock : Clock,
  cleanup_budget_ms : Int64,
  acquire : () -> Outcome[R, E],
  release : (R) -> Result[Unit, String],
  use_fn : (R, CancelToken) -> Outcome[A, E],
) -> (Outcome[A, E], Cause[E]) {
  if token.is_effectively_cancelled() {
    let reason = match token.reason() {
      Some(r) => r
      None => UserRequested("cancelled before acquire")
    }
    let out : Outcome[A, E] = Interrupted(reason)
    return (out, out.to_cause())
  }
  let acquired = token.protect_from_cancel(() => acquire())
  let resource : R = match acquired {
    Success(r) => r
    Failure(e) => return (Failure(e), Cause::fail(e))
    Interrupted(r) => return (Interrupted(r), Cause::interrupt(r))
    InterruptedWithCleanup(r, fs) => {
      let out : Outcome[A, E] = InterruptedWithCleanup(r, fs)
      return (out, out.to_cause())
    }
    Defect(d) => return (Defect(d), Cause::die(d))
    FailureWithCleanup(e, fs) => {
      let out : Outcome[A, E] = FailureWithCleanup(e, fs)
      return (out, out.to_cause())
    }
  }
  let primary : Outcome[A, E] = if token.is_effectively_cancelled() {
    let reason = match token.reason() {
      Some(r) => r
      None => UserRequested("cancelled before use")
    }
    Interrupted(reason)
  } else {
    use_fn(resource, token)
  }
  let scope = Scope::new()
  scope.add_finalizer(resource_name, _exit => release(resource))
  let cleanup_failures = scope.close_sequential(
    primary.exit_status(),
    token,
    clock,
    cleanup_budget_ms,
  )
  let mut cause = primary.to_cause()
  for cf in cleanup_failures {
    cause = cause.append_reason(Cleanup(cf))
  }
  let final_out = primary.attach_cleanup_failures(
    cleanup_failures[:],
    location="bracket_protected_sync",
  )
  (final_out, cause)
}

///|
/// Synchronous cancellation-protected acquire-use-release bracket returning `Outcome[A, E]`.
pub fn[R, A, E] bracket_protected_sync(
  resource_name : String,
  token : CancelToken,
  clock : Clock,
  cleanup_budget_ms : Int64,
  acquire : () -> Outcome[R, E],
  release : (R) -> Result[Unit, String],
  use_fn : (R, CancelToken) -> Outcome[A, E],
) -> Outcome[A, E] {
  bracket_protected_sync_with_cause(
    resource_name, token, clock, cleanup_budget_ms, acquire, release, use_fn,
  ).0
}

///|
/// Deterministic synchronous fail-fast runner: trips `token` immediately when any task
/// returns a non-`Success` `Outcome[A, E]` so remaining tasks never start.
pub fn[A, E] run_fail_fast_sync(
  tasks : ArrayView[(String, (CancelToken) -> Outcome[A, E])],
  token : CancelToken,
) -> Outcome[Array[A], E] {
  let values : Array[A] = []
  for item in tasks {
    let (name, task_fn) = item
    if token.is_effectively_cancelled() {
      let reason = match token.reason() {
        Some(r) => r
        None => UserRequested("cancelled before task \{name}")
      }
      return Interrupted(reason)
    }
    match task_fn(token) {
      Success(v) => values.push(v)
      Failure(e) => {
        token.cancel(SiblingFailed(name))
        return Failure(e)
      }
      FailureWithCleanup(e, fs) => {
        token.cancel(SiblingFailed(name))
        return FailureWithCleanup(e, fs)
      }
      Interrupted(r) => {
        token.cancel(r)
        return Interrupted(r)
      }
      InterruptedWithCleanup(r, fs) => {
        token.cancel(r)
        return InterruptedWithCleanup(r, fs)
      }
      Defect(d) => {
        token.cancel(SiblingFailed(name))
        return Defect(d)
      }
    }
  }
  Success(values)
}
