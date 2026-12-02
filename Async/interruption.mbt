///|
/// - **Overlay**: raii-async — Interruption control (`uninterruptible`, `uninterruptible_mask` + `Restore`, `disconnect`), exit/error finalizer hooks and Effect-named forking entry points for `Task[A, E]`.
let next_mask_id : Ref[UInt64] = { val: 1UL, }

///|
let next_shield_token : Ref[UInt64] = { val: 1UL, }

///|
/// Synchronous-entry shield token `(token_id, exempt_mask_id)` used so inner
/// `Task::uninterruptible(restore.task(f))` (`exempt_mask_id == 0UL`) or inner
/// `uninterruptible_mask(_inner => outer.run(f))` (`exempt_mask_id == inner_id`)
/// keeps `Restore::run` genuinely uninterruptible without leaking across fibers.
let active_enter_shield : Ref[(UInt64, UInt64)?] = { val: None, }

///|
/// Shield tokens whose synchronous-entry window is still open (their clear-up task has not
/// run yet). A token is only meaningful until the first suspension after it was installed;
/// once its clear-up task ran it must never be re-installed, or an unrelated fiber's
/// `Restore::run` would observe it and run protected (uninterruptible).
let live_shield_tokens : Array[UInt64] = []

///|
fn retire_shield_token(tok : UInt64) -> Unit {
  for i in 0..<live_shield_tokens.length() {
    if live_shield_tokens[i] == tok {
      ignore(live_shield_tokens.remove(i))
      break
    }
  }
  if active_enter_shield.val is Some((t, _)) && t == tok {
    active_enter_shield.val = None
  }
}

///|
/// The shield value to put back when leaving a region that saved `prev`: `prev` itself
/// while its window is still open, otherwise `None`.
fn restorable_shield(prev : (UInt64, UInt64)?) -> (UInt64, UInt64)? {
  match prev {
    Some((t, _)) => if live_shield_tokens.contains(t) { prev } else { None }
    None => None
  }
}

///|
priv struct MaskState {
  id : UInt64
  mut interrupted : Bool
  mut next_id : UInt64
  active_cancels : Array[(UInt64, () -> Unit)]
  restore_uninterruptible : Bool
}

///|
/// Capability handed to the body of `uninterruptible_mask`: `restore.run(f)` executes `f`
/// with the interruptibility the caller had when it entered the mask, while everything
/// else in the body stays uninterruptible.
pub struct Restore {
  priv state : MaskState
}

///|
/// Return `true` once the fiber that entered the mask has been asked to cancel.
/// Uninterruptible code can poll this to skip optional work.
pub fn Restore::is_interrupted(self : Restore) -> Bool {
  self.state.interrupted
}

///|
/// Run `f` as an interruptible region inside an `uninterruptible_mask` body.
/// If the masked fiber is (or already was) asked to cancel, `f` is cancelled, its `defer`
/// blocks and finalizers run, and this call returns `Exit::interrupt(...)` so the rest of
/// the mask body can still clean up uninterruptibly.
/// If invoked directly inside an inner `Task::uninterruptible(...)` or inner
/// `uninterruptible_mask(...)`, stays genuinely uninterruptible.
pub async fn[A, E] Restore::run(
  self : Restore,
  f : async () -> @Concurrent.Exit[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  let state = self.state
  let shielded = match active_enter_shield.val {
    Some((_, exempt_id)) => {
      active_enter_shield.val = None
      exempt_id != state.id
    }
    None => false
  }
  if shielded || state.restore_uninterruptible {
    return @async.protect_from_cancel(() => f()) catch {
      err =>
        @Concurrent.Exit::die({
          message: "restored region raised: \{@debug.to_string(err)}",
          location: "Restore::run",
        })
    }
  }
  if state.interrupted {
    return @Concurrent.Exit::interrupt(
      UserRequested("restored region interrupted before start"),
    )
  }
  let out : Ref[@Concurrent.Exit[A, E]?] = { val: None, }
  let my_id = state.next_id
  state.next_id = my_id + 1UL
  @async.with_task_group(group => {
    let region = group.spawn(allow_failure=true, () => {
      let exit : @Concurrent.Exit[A, E] = match
        (@async.handle_cancellation(() => f()) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "restored region raised: \{@debug.to_string(err)}",
                location: "Restore::run",
              }),
            )
        }) {
        Some(ex) => ex
        None =>
          @Concurrent.Exit::interrupt(
            UserRequested("restored region interrupted"),
          )
      }
      out.val = Some(exit)
    })
    state.active_cancels.push((my_id, () => region.cancel()))
    defer {
      let mut idx = -1
      for i in 0..<state.active_cancels.length() {
        if state.active_cancels[i].0 == my_id {
          idx = i
          break
        }
      }
      if idx >= 0 {
        ignore(state.active_cancels.remove(idx))
      }
    }
    if state.interrupted {
      region.cancel()
    }
    region.wait() catch {
      _ => ()
    }
  }) catch {
    _ => ()
  }
  match out.val {
    Some(exit) => exit
    None =>
      @Concurrent.Exit::interrupt(UserRequested("restored region interrupted"))
  }
}

///|
/// Wrap `task` so that it runs as an interruptible region (see `Restore::run`).
pub fn[A, E] Restore::task(self : Restore, task : Task[A, E]) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    self.run(() => task.run())
  })
}

///|
/// Run `body` protected from cancellation, handing it a `Restore` capability to mark the
/// parts that should stay interruptible (Effect `uninterruptibleMask`).
///
/// - If the caller is already being cancelled, `body` does not run and the result is
///   `Exit::interrupt(...)`.
/// - A cancellation that arrives while `body` runs interrupts only the region(s) currently
///   inside `restore.run(...)` (if any); the rest of `body` runs to completion and its
///   `Exit` is returned. The caller stays cancelled, so its next unprotected async
///   operation is cancelled as usual.
/// - Inside an already uninterruptible region, `restore` restores "uninterruptible", so
///   nested masks never weaken an outer one.
pub async fn[A, E] uninterruptible_mask(
  body : async (Restore) -> @Concurrent.Exit[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("uninterruptible_mask cancelled before start"),
    )
  }
  let mask_id = next_mask_id.val
  next_mask_id.val = mask_id + 1UL
  let state : MaskState = {
    id: mask_id,
    interrupted: false,
    next_id: 1UL,
    active_cancels: [],
    restore_uninterruptible: false,
  }
  let restore : Restore = { state, }
  let out : Ref[@Concurrent.Exit[A, E]?] = { val: None, }
  // The body runs shielded in its own coroutine so that this (still cancellable)
  // coroutine can observe a cancellation and forward it to the restored region.
  // Wrap `with_task_group` in `handle_cancellation` so the group's exit-time
  // cancellation unwind does not discard `out.val` after `masked` completes.
  ignore(
    @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        let masked = group.spawn(allow_failure=true, () => {
          @async.protect_from_cancel(() => {
            let tok = next_shield_token.val
            next_shield_token.val = tok + 1UL
            live_shield_tokens.push(tok)
            group.spawn_bg(no_wait=true, () => retire_shield_token(tok))
            let prev = active_enter_shield.val
            active_enter_shield.val = Some((tok, mask_id))
            defer (match active_enter_shield.val {
              Some((t, _)) =>
                if t == tok {
                  active_enter_shield.val = restorable_shield(prev)
                }
              None => ()
            })
            let exit : @Concurrent.Exit[A, E] = body(restore) catch {
              err =>
                @Concurrent.Exit::die({
                  message: "uninterruptible_mask body raised: \{@debug.to_string(err)}",
                  location: "Async::uninterruptible_mask",
                })
            }
            out.val = Some(exit)
          })
        })
        let waited = @async.handle_cancellation(() => masked.wait()) catch {
          _ => Some(())
        }
        if waited is None {
          state.interrupted = true
          let snapshot = state.active_cancels.copy()
          for entry in snapshot {
            (entry.1)()
          }
          @async.protect_from_cancel(() => masked.wait()) catch {
            _ => ()
          }
        }
      })
    }) catch {
      _ => None
    },
  )
  match out.val {
    Some(exit) => exit
    None =>
      if state.interrupted || @async.is_being_cancelled() {
        @Concurrent.Exit::interrupt(
          UserRequested("uninterruptible_mask cancelled before body started"),
        )
      } else {
        @Concurrent.Exit::die({
          message: "uninterruptible_mask finished without exit",
          location: "Async::uninterruptible_mask",
        })
      }
  }
}

///|
/// `Task` form of `uninterruptible_mask`: build the task to run from a `Restore` capability,
/// e.g. `Task::uninterruptible_mask(restore => acquire.flat_map(r => restore.task(use_(r))))`.
pub fn[A, E] Task::uninterruptible_mask(
  f : (Restore) -> Task[A, E],
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    uninterruptible_mask(restore => f(restore).run())
  })
}

///|
/// Run `body` interruptibly, handing it a `Restore` capability that restores the caller's
/// prior interruptibility status (Effect `Effect.interruptibleMask` parity).
///
/// - If the caller is already being cancelled, `body` does not run and returns
///   `Exit::interrupt(...)`.
/// - If invoked while inside an uninterruptible region, `restore.run` executes protected
///   from cancellation; otherwise `restore.run` executes interruptibly.
pub async fn[A, E] interruptible_mask(
  body : async (Restore) -> @Concurrent.Exit[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("interruptible_mask cancelled before start"),
    )
  }
  let was_shielded = active_enter_shield.val is Some(_)
  let mask_id = next_mask_id.val
  next_mask_id.val = mask_id + 1UL
  let state : MaskState = {
    id: mask_id,
    interrupted: false,
    next_id: 1UL,
    active_cancels: [],
    restore_uninterruptible: was_shielded,
  }
  let restore : Restore = { state, }
  let prev_shield = active_enter_shield.val
  active_enter_shield.val = None
  defer {
    // Re-installing `prev_shield` after `body` suspended would leak a retired token to
    // every other fiber; only restore it while its synchronous window is still open.
    active_enter_shield.val = restorable_shield(prev_shield)
  }
  match
    (@async.handle_cancellation(() => body(restore)) catch {
      err =>
        Some(
          @Concurrent.Exit::die({
            message: "interruptible_mask body raised: \{@debug.to_string(err)}",
            location: "Async::interruptible_mask",
          }),
        )
    }) {
    Some(exit) => exit
    None => {
      state.interrupted = true
      @Concurrent.Exit::interrupt(UserRequested("interruptible_mask cancelled"))
    }
  }
}

///|
/// `Task` form of `interruptible_mask`: build an interruptible task from a `Restore`
/// capability that restores the caller's prior interruptibility status.
pub fn[A, E] Task::interruptible_mask(
  f : (Restore) -> Task[A, E],
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    interruptible_mask(restore => f(restore).run())
  })
}

///|
/// Run this task protected from cancellation (`@async.protect_from_cancel`): once started
/// it always runs to completion and its `Exit` is returned even if the caller is
/// cancelled meanwhile. A caller that is already being cancelled does not start it.
pub fn[A, E] Task::uninterruptible(self : Task[A, E]) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::uninterruptible cancelled before start"),
      )
    }
    let out : Ref[@Concurrent.Exit[A, E]?] = { val: None, }
    @async.protect_from_cancel(() => {
      @async.with_task_group(g => {
        let tok = next_shield_token.val
        next_shield_token.val = tok + 1UL
        live_shield_tokens.push(tok)
        g.spawn_bg(no_wait=true, () => retire_shield_token(tok))
        let prev = active_enter_shield.val
        active_enter_shield.val = Some((tok, 0UL))
        defer (match active_enter_shield.val {
          Some((t, _)) =>
            if t == tok {
              active_enter_shield.val = restorable_shield(prev)
            }
          None => ()
        })
        out.val = Some(self.run())
      })
    }) catch {
      err =>
        out.val = Some(
          @Concurrent.Exit::die({
            message: "Task::uninterruptible raised: \{@debug.to_string(err)}",
            location: "Task::uninterruptible",
          }),
        )
    }
    match out.val {
      Some(ex) => ex
      None =>
        @Concurrent.Exit::die({
          message: "Task::uninterruptible finished without exit",
          location: "Task::uninterruptible",
        })
    }
  })
}

///|
/// Run this task interruptibly (Effect `interruptible`): if the calling fiber is already
/// being cancelled it settles immediately with `Exit::interrupt(...)`, otherwise it runs
/// `self` without cancellation shielding. Inside an `uninterruptible_mask`, use
/// `restore.task(...)` to explicitly restore interruptibility across the mask boundary.
pub fn[A, E] Task::interruptible(self : Task[A, E]) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::interruptible cancelled before start"),
      )
    }
    self.run()
  })
}

///|
/// Run this task in a child fiber of `group` so that cancelling the caller returns
/// immediately with `Exit::interrupt(...)` while the task's own interruption and
/// finalizers continue in the background (awaited by `group` before it exits).
pub fn[A, E] Task::disconnect(
  self : Task[A, E],
  group : @async.TaskGroup,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::disconnect cancelled before start"),
      )
    }
    let fiber = Fiber::fork_task(group, self)
    let exit = fiber.join()
    match fiber.poll() {
      Some(settled) => settled
      None =>
        if @async.is_being_cancelled() {
          fiber.interrupt_fork()
          @Concurrent.Exit::interrupt(
            UserRequested("Task::disconnect interrupted"),
          )
        } else {
          exit
        }
    }
  })
}

///|
/// Run `handler(cause)` inside `@async.protect_from_cancel` when this task settles with any
/// failure cause (typed failure, defect or interruption). The original exit is preserved;
/// a raising handler is recorded as an extra `Cleanup` reason.
pub fn[A, E] Task::on_error(
  self : Task[A, E],
  handler : async (@Concurrent.Cause[E]) -> Unit,
) -> Task[A, E] {
  self.ensuring(exit => {
    match exit {
      ExitFailure(cause) => handler(cause)
      ExitSuccess(_) => ()
    }
  })
}

///|
/// Like `Task::on_error`, but `handler` only runs for causes satisfying `predicate`
/// (Effect `onErrorIf` / `onErrorFilter`).
#alias(on_error_filter)
pub fn[A, E] Task::on_error_if(
  self : Task[A, E],
  predicate : (@Concurrent.Cause[E]) -> Bool,
  handler : async (@Concurrent.Cause[E]) -> Unit,
) -> Task[A, E] {
  self.ensuring(exit => {
    match exit {
      ExitFailure(cause) => if predicate(cause) { handler(cause) }
      ExitSuccess(_) => ()
    }
  })
}

///|
/// Like `Task::ensuring` / `Task::on_exit`, but `finalizer` only runs for exits satisfying
/// `predicate` (Effect `onExitIf` / `onExitFilter`).
#alias(on_exit_filter)
pub fn[A, E] Task::on_exit_if(
  self : Task[A, E],
  predicate : (@Concurrent.Exit[A, E]) -> Bool,
  finalizer : async (@Concurrent.Exit[A, E]) -> Unit,
) -> Task[A, E] {
  self.ensuring(exit => if predicate(exit) { finalizer(exit) })
}

///|
/// Report failures of this task to `reporter` without changing its exit. Typed failures
/// are rendered with `render`; interruption-only causes are never reported, and with
/// `defects_only=true` only causes containing a defect are.
pub fn[A, E] Task::with_error_reporting(
  self : Task[A, E],
  reporter : @Concurrent.ErrorReporter,
  render : (E) -> String,
  defects_only~ : Bool = false,
) -> Task[A, E] {
  self.tap_cause(cause => {
    if cause.is_empty() || cause.is_interrupted_only() {
      return
    }
    if defects_only {
      if cause.find_die() is Some(_) {
        reporter.report_cause_with(cause.keep_defects(), render)
      }
    } else {
      reporter.report_cause_with(cause, render)
    }
  })
}

///|
/// Fork this task as a child `Fiber` of `group`: the group waits for it and cancels it
/// when the group fails or exits early (Effect `forkChild`). Because every fiber of
/// `moonbitlang/core/async` lives in a `TaskGroup`, this is also the `runFork` entry point.
#alias(run_fork)
pub fn[A, E] Task::fork_child(
  self : Task[A, E],
  group : @async.TaskGroup,
) -> Fiber[A, E] {
  Fiber::fork_task(group, self)
}

///|
/// Fork this task in `group` and bind the fiber to `scope`: closing the scope interrupts
/// the fiber and waits for its teardown (Effect `forkScoped`).
/// Returns `Err` without forking when `scope` is already closed.
pub fn[A, E] Task::fork_scoped(
  self : Task[A, E],
  group : @async.TaskGroup,
  scope : AsyncScope,
) -> Result[Fiber[A, E], String] {
  Fiber::fork_in(group, scope, () => self.run())
}

///|
/// Fork this task as a background daemon `Fiber` of `group`: the group does not wait for
/// it and cancels it on exit (Effect `forkDetach`; `moonbitlang/core/async` has no global
/// scope, so the daemon's lifetime is bounded by `group`). Unhandled failures and defects
/// are reported to `error_reporter` when given.
pub fn[A, E] Task::fork_detach(
  self : Task[A, E],
  group : @async.TaskGroup,
  error_reporter? : @Concurrent.ErrorReporter,
) -> Fiber[A, E] {
  Fiber::fork_daemon(group, () => self.run(), error_reporter?)
}
