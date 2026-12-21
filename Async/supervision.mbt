/// - **Overlay**: raii-async — Back-pressured dynamic fiber supervision (`FiberHandle`, generic `FiberMap[K, A, E]`, `FiberSet`).

///|
/// Single-slot supervised task handle (Effect v4 `FiberHandle`).
/// Replacing an active task cancels the previous task and optionally awaits its
/// teardown (`wait_previous=true`) before spawning the replacement.
pub struct FiberHandle[A, E] {
  priv mut current_task : @async.Task[@Concurrent.Outcome[A, E]]?
  priv mut generation : UInt64
  priv mut active_count : Int32
  priv idle_cond : @cond_var.Cond
  priv mut first_failure : @Concurrent.Outcome[Unit, E]?
  priv mut closed : Bool
}

///|
/// Wait for an externally spawned task on behalf of a supervising wrapper: when the
/// wrapper is cancelled, the adopted task is cancelled too and its teardown is awaited.
async fn[A, E] adopt_external_task(
  task : @async.Task[@Concurrent.Outcome[A, E]],
  location : String,
) -> @Concurrent.Outcome[A, E] noraise {
  let waited = @async.handle_cancellation(() => task.wait()) catch {
    @async.WaitedTaskAlreadyCancelled =>
      Some(
        @Concurrent.Outcome::Interrupted(
          UserRequested("adopted task was cancelled"),
        ),
      )
    err =>
      Some(
        @Concurrent.Outcome::Defect({
          message: "adopted task raised: \{@debug.to_string(err)}",
          location,
        }),
      )
  }
  match waited {
    Some(out) => out
    None => {
      task.cancel()
      @async.protect_from_cancel(() => ignore(task.wait())) catch {
        _ => ()
      }
      @Concurrent.Outcome::Interrupted(UserRequested("adopted task cancelled"))
    }
  }
}

///|
fn[A, E] failure_of(
  out : @Concurrent.Outcome[A, E],
  location : String,
) -> @Concurrent.Outcome[Unit, E]? {
  match out {
    Success(_) | Interrupted(_) | InterruptedWithCleanup(_, _) => None
    Failure(_) | FailureWithCleanup(_, _) | Defect(_) =>
      Some(recast_non_success(out, location))
  }
}

///|
/// Create a new empty `FiberHandle[A, E]`, optionally bound to an owner `scope`
/// whose close cancels active fibers and awaits their full teardown.
#alias(make)
pub fn[A, E] FiberHandle::new(scope? : AsyncScope) -> FiberHandle[A, E] {
  let handle : FiberHandle[A, E] = {
    current_task: None,
    generation: 0UL,
    active_count: 0,
    idle_cond: @cond_var.Cond(),
    first_failure: None,
    closed: false,
  }
  if scope is Some(owner) {
    ignore(handle.attach_to_scope(owner))
  }
  handle
}

///|
/// Bind this `FiberHandle[A, E]` to an owner `AsyncScope`: closing `scope` marks
/// the handle closed, cancels the current fiber, and awaits full teardown of all
/// in-flight/retiring fibers before earlier scope finalizers run.
pub fn[A, E] FiberHandle::attach_to_scope(
  self : FiberHandle[A, E],
  scope : AsyncScope,
) -> Result[Unit, String] {
  if scope.is_closed() {
    self.closed = true
    ignore(self.cancel())
    return Err("cannot attach FiberHandle: owner scope already closed")
  }
  scope.add_finalizer("FiberHandle", _exit => {
    self.closed = true
    ignore(self.cancel())
    ignore(self.await_idle())
    Ok(())
  })
}

///|
/// Return `true` if a task is currently installed or still completing teardown.
pub fn[A, E] FiberHandle::is_active(self : FiberHandle[A, E]) -> Bool {
  self.active_count > 0
}

///|
/// Return the number of in-flight tasks (including retiring tasks running finalizers).
pub fn[A, E] FiberHandle::in_flight_count(self : FiberHandle[A, E]) -> Int32 {
  self.active_count
}

///|
/// Spawn a new supervised task in `group`, cancelling any previous task first.
/// When `only_if_missing` is `true` and a task is currently active, keeps the existing
/// task untouched and returns an already-interrupted task (Effect `FiberHandle.run`).
/// When `wait_previous` is `true`, awaits completion of the previous task's teardown
/// (back-pressured replacement) before spawning the new task.
pub async fn[A, E] FiberHandle::run(
  self : FiberHandle[A, E],
  group : @async.TaskGroup,
  body : async () -> @Concurrent.Outcome[A, E],
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  if self.closed {
    return group.spawn(allow_failure=true, () => {
      @Concurrent.Outcome::Interrupted(UserRequested("FiberHandle is closed"))
    })
  }
  // With `wait_previous`, this call suspends while the previous task tears down; a
  // concurrent `run` may install its own task meanwhile. Re-check the slot after every
  // wait so that task is replaced too instead of being orphaned (still running and
  // counted in `in_flight_count`, but unreachable from `cancel`).
  let mut replaced : @async.Task[@Concurrent.Outcome[A, E]]? = None
  while self.current_task is Some(prev) {
    if only_if_missing {
      return group.spawn(allow_failure=true, () => {
        @Concurrent.Outcome::Interrupted(
          UserRequested("FiberHandle::run skipped (only_if_missing)"),
        )
      })
    }
    if !wait_previous {
      // Effect installs the replacement before interrupting the previous
      // fiber, so the new fiber starts before the old one's finalizers run.
      replaced = Some(prev)
      break
    }
    prev.cancel()
    @async.protect_from_cancel(() => ignore(prev.wait())) catch {
      _ => ()
    }
    if self.current_task is Some(cur) && physical_equal(cur, prev) {
      break
    }
  }
  if self.closed {
    return group.spawn(allow_failure=true, () => {
      @Concurrent.Outcome::Interrupted(UserRequested("FiberHandle is closed"))
    })
  }
  self.generation = self.generation + 1UL
  let my_gen = self.generation
  self.active_count = self.active_count + 1
  let task = group.spawn(allow_failure=true, () => {
    let mut out : @Concurrent.Outcome[A, E] = @Concurrent.Outcome::Interrupted(
      UserRequested("FiberHandle task interrupted"),
    )
    defer {
      let is_current = self.generation == my_gen
      if is_current {
        self.current_task = None
        if self.first_failure is None &&
          failure_of(out, "FiberHandle::join") is Some(failed) {
          self.first_failure = Some(failed)
          self.idle_cond.broadcast()
        }
      }
      self.active_count = self.active_count - 1
      if self.active_count == 0 {
        self.idle_cond.broadcast()
      }
    }
    let res : @Concurrent.Outcome[A, E] = match
      (@async.handle_cancellation(() => body()) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "FiberHandle task raised: \{@debug.to_string(err)}",
              location: "FiberHandle::run",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("FiberHandle task cancelled"),
        )
    }
    out = res
    res
  })
  self.current_task = Some(task)
  if replaced is Some(prev) {
    prev.cancel()
  }
  task
}

///|
/// Return the task currently installed in this handle, if any (Effect `FiberHandle.get`).
pub fn[A, E] FiberHandle::get(
  self : FiberHandle[A, E],
) -> @async.Task[@Concurrent.Outcome[A, E]]? {
  self.current_task
}

///|
/// Install an already running `task` into this handle (Effect `FiberHandle.set`),
/// cancelling any previous task first. The handle supervises `task` through a wrapper
/// spawned in `group`: cancelling or replacing the handle's task cancels `task` and
/// waits for its teardown. `wait_previous` / `only_if_missing` behave as in `FiberHandle::run`.
pub async fn[A, E] FiberHandle::set(
  self : FiberHandle[A, E],
  group : @async.TaskGroup,
  task : @async.Task[@Concurrent.Outcome[A, E]],
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  self.run(
    group,
    () => adopt_external_task(task, "FiberHandle::set"),
    wait_previous~,
    only_if_missing~,
  )
}

///|
/// Suspend (cancellably) until this handle is idle, or until a task run through it
/// settles with `Failure` / `Defect`, in which case any active task is cancelled,
/// teardown is awaited, and that failure is returned (and cleared). Interrupted tasks
/// do not fail the join (Effect `FiberHandle.join`).
pub async fn[A, E] FiberHandle::join(
  self : FiberHandle[A, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("FiberHandle::join cancelled before start"),
    )
  }
  for ;; {
    match self.first_failure {
      Some(failed) => {
        ignore(self.cancel())
        @async.protect_from_cancel(() => {
          while self.active_count > 0 {
            self.idle_cond.wait()
          }
        }) catch {
          _ => ()
        }
        self.first_failure = None
        return failed
      }
      None => ()
    }
    if self.active_count == 0 {
      return @Concurrent.Outcome::Success(())
    }
    let w = @async.handle_cancellation(() => self.idle_cond.wait()) catch {
      _ => None
    }
    if w is None {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("FiberHandle::join cancelled"),
      )
    }
  }
}

///|
/// Spawn a supervised `Task[A, E]` in `group` via this `FiberHandle[A, E]`.
/// Supports `wait_previous` and `only_if_missing` with the same semantics as `FiberHandle::run`.
pub async fn[A, E] FiberHandle::run_task(
  self : FiberHandle[A, E],
  group : @async.TaskGroup,
  task : Task[A, E],
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  self.run(group, () => task.run_outcome(), wait_previous~, only_if_missing~)
}

///|
/// Create a reusable async task runner bound to this `FiberHandle[A, E]` and `group`
/// (Effect `FiberHandle.runtime` parity).
pub fn[A, E] FiberHandle::runtime(
  self : FiberHandle[A, E],
  group : @async.TaskGroup,
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> async (Task[A, E]) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  async fn(task) noraise {
    self.run_task(group, task, wait_previous~, only_if_missing~)
  }
}

///|
/// Construct a fresh `FiberHandle[A, E]` (optionally attached to `scope`) paired with its
/// bound async task runner (Effect `FiberHandle.makeRuntime` parity).
pub fn[A, E] FiberHandle::make_runtime(
  group : @async.TaskGroup,
  scope? : AsyncScope,
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> (
  FiberHandle[A, E],
  async (Task[A, E]) -> @async.Task[@Concurrent.Outcome[A, E]] noraise,
) {
  let handle : FiberHandle[A, E] = FiberHandle::new(scope?)
  (handle, handle.runtime(group, wait_previous~, only_if_missing~))
}

///|
/// Request cancellation of the current active task without waiting for teardown
/// (Effect `FiberHandle.clear`).
#alias(clear)
pub fn[A, E] FiberHandle::cancel(self : FiberHandle[A, E]) -> Bool {
  self.first_failure = None
  match self.current_task {
    Some(t) => {
      t.cancel()
      self.current_task = None
      true
    }
    None => false
  }
}

///|
/// Request cancellation of the current active task AND await full teardown.
pub async fn[A, E] FiberHandle::cancel_and_wait(
  self : FiberHandle[A, E],
) -> Bool noraise {
  self.first_failure = None
  match self.current_task {
    Some(t) => {
      t.cancel()
      self.current_task = None
      @async.protect_from_cancel(() => ignore(t.wait())) catch {
        _ => ()
      }
      true
    }
    None => false
  }
}

///|
/// Suspend (cancellably) until zero tasks (including retiring tasks) remain active
/// (Effect `FiberHandle.awaitEmpty`).
#alias(await_empty)
pub async fn[A, E] FiberHandle::await_idle(
  self : FiberHandle[A, E],
) -> Bool noraise {
  for ;; {
    if self.active_count == 0 {
      return true
    }
    let w = @async.handle_cancellation(() => self.idle_cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

///|
/// Generic keyed dynamic supervision map (Effect v4 `FiberMap[K, A, E]`).
/// Tracks both live keys AND retiring tasks still running async teardown so
/// `await_empty()` never resolves while cancelled tasks are still finalizing.
pub struct FiberMap[K, A, E] {
  priv tasks : Map[K, (@async.Task[@Concurrent.Outcome[A, E]], UInt64)]
  priv mut next_gen : UInt64
  priv mut in_flight : Int32
  priv empty_cond : @cond_var.Cond
  priv mut first_failure : @Concurrent.Outcome[Unit, E]?
  priv mut closed : Bool
}

///|
/// Create a new empty `FiberMap[K, A, E]`, optionally bound to an owner `scope`
/// whose close cancels all active fibers and awaits their full teardown.
#alias(make)
pub fn[K : Eq + Hash, A, E] FiberMap::new(
  scope? : AsyncScope,
) -> FiberMap[K, A, E] {
  let map : FiberMap[K, A, E] = {
    tasks: Map([]),
    next_gen: 1UL,
    in_flight: 0,
    empty_cond: @cond_var.Cond(),
    first_failure: None,
    closed: false,
  }
  if scope is Some(owner) {
    ignore(map.attach_to_scope(owner))
  }
  map
}

///|
/// Bind this `FiberMap[K, A, E]` to an owner `AsyncScope`: closing `scope` marks
/// the map closed, cancels all registered fibers, and awaits full teardown of all
/// in-flight/retiring fibers before earlier scope finalizers run.
pub fn[K : Eq + Hash, A, E] FiberMap::attach_to_scope(
  self : FiberMap[K, A, E],
  scope : AsyncScope,
) -> Result[Unit, String] {
  if scope.is_closed() {
    self.closed = true
    ignore(self.clear())
    return Err("cannot attach FiberMap: owner scope already closed")
  }
  scope.add_finalizer("FiberMap", _exit => {
    self.closed = true
    ignore(self.clear())
    ignore(self.await_empty())
    Ok(())
  })
}

///|
/// Return the number of currently registered keys in the map.
pub fn[K, A, E] FiberMap::size(self : FiberMap[K, A, E]) -> Int32 {
  self.tasks.length()
}

///|
/// Return the total number of in-flight tasks, including cancelled tasks still tearing down.
pub fn[K, A, E] FiberMap::in_flight_count(self : FiberMap[K, A, E]) -> Int32 {
  self.in_flight
}

///|
/// Return the task currently registered under `key`, if any (Effect `FiberMap.get`).
pub fn[K : Eq + Hash, A, E] FiberMap::get(
  self : FiberMap[K, A, E],
  key : K,
) -> @async.Task[@Concurrent.Outcome[A, E]]? {
  match self.tasks.get(key) {
    Some((task, _)) => Some(task)
    None => None
  }
}

///|
/// Return `true` when `key` currently has a registered task (Effect `FiberMap.has`).
#alias(has)
pub fn[K : Eq + Hash, A, E] FiberMap::contains(
  self : FiberMap[K, A, E],
  key : K,
) -> Bool {
  self.tasks.get(key) is Some(_)
}

///|
/// Return a snapshot array of all keys currently registered in this `FiberMap[K, A, E]`.
pub fn[K, A, E] FiberMap::keys(self : FiberMap[K, A, E]) -> Array[K] {
  let out : Array[K] = []
  self.tasks.each((k, _) => out.push(k))
  out
}

///|
/// Spawn a supervised task under `key`. Cancels any previous task under `key`, or keeps
/// the existing active task untouched and returns an already-interrupted task when
/// `only_if_missing` is `true` (Effect `FiberMap.run`).
/// When `wait_previous` is `true`, awaits previous task teardown before starting replacement.
pub async fn[K : Eq + Hash, A, E] FiberMap::run(
  self : FiberMap[K, A, E],
  group : @async.TaskGroup,
  key : K,
  body : async () -> @Concurrent.Outcome[A, E],
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  if self.closed {
    return group.spawn(allow_failure=true, () => {
      @Concurrent.Outcome::Interrupted(UserRequested("FiberMap is closed"))
    })
  }
  // See `FiberHandle::run`: re-check the key after waiting so a task installed by a
  // concurrent `run` on the same key during the wait is replaced, not orphaned.
  let mut replaced : @async.Task[@Concurrent.Outcome[A, E]]? = None
  while self.tasks.get(key) is Some((prev, _)) {
    if only_if_missing {
      return group.spawn(allow_failure=true, () => {
        @Concurrent.Outcome::Interrupted(
          UserRequested("FiberMap::run skipped (only_if_missing)"),
        )
      })
    }
    if !wait_previous {
      // Effect installs the replacement before interrupting the previous
      // fiber, so the new fiber starts before the old one's finalizers run.
      replaced = Some(prev)
      break
    }
    prev.cancel()
    @async.protect_from_cancel(() => ignore(prev.wait())) catch {
      _ => ()
    }
    if self.tasks.get(key) is Some((cur, _)) && physical_equal(cur, prev) {
      break
    }
  }
  if self.closed {
    return group.spawn(allow_failure=true, () => {
      @Concurrent.Outcome::Interrupted(UserRequested("FiberMap is closed"))
    })
  }
  let my_gen = self.next_gen
  self.next_gen = self.next_gen + 1UL
  self.in_flight = self.in_flight + 1
  let task = group.spawn(allow_failure=true, () => {
    let mut out : @Concurrent.Outcome[A, E] = @Concurrent.Outcome::Interrupted(
      UserRequested("FiberMap task interrupted"),
    )
    defer {
      let is_current = match self.tasks.get(key) {
        Some((_, cur_gen)) => cur_gen == my_gen
        None => false
      }
      if is_current {
        ignore(self.tasks.remove(key))
        if self.first_failure is None &&
          failure_of(out, "FiberMap::join") is Some(failed) {
          self.first_failure = Some(failed)
          self.empty_cond.broadcast()
        }
      }
      self.in_flight = self.in_flight - 1
      if self.in_flight == 0 {
        self.empty_cond.broadcast()
      }
    }
    let res : @Concurrent.Outcome[A, E] = match
      (@async.handle_cancellation(() => body()) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "FiberMap task raised: \{@debug.to_string(err)}",
              location: "FiberMap::run",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("FiberMap task cancelled"),
        )
    }
    out = res
    res
  })
  self.tasks[key] = (task, my_gen)
  if replaced is Some(prev) {
    prev.cancel()
  }
  task
}

///|
/// Register an already running `task` under `key` (Effect `FiberMap.set`), cancelling any
/// previous task under that key first. The map supervises `task` through a wrapper
/// spawned in `group`: removing or replacing the key cancels `task` and waits for its
/// teardown. `wait_previous` / `only_if_missing` behave as in `FiberMap::run`.
pub async fn[K : Eq + Hash, A, E] FiberMap::set(
  self : FiberMap[K, A, E],
  group : @async.TaskGroup,
  key : K,
  task : @async.Task[@Concurrent.Outcome[A, E]],
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  self.run(
    group,
    key,
    () => adopt_external_task(task, "FiberMap::set"),
    wait_previous~,
    only_if_missing~,
  )
}

///|
/// Wait for all fibers in this `FiberMap[K, A, E]` (Effect `FiberMap.join`).
/// Like `FiberSet::join_all`, fails fast and cancels all remaining fibers (awaiting
/// teardown) if any fiber settles with `Failure`, `FailureWithCleanup`, or `Defect`.
pub async fn[K : Eq + Hash, A, E] FiberMap::join(
  self : FiberMap[K, A, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("FiberMap::join cancelled before start"),
    )
  }
  for ;; {
    match self.first_failure {
      Some(failed) => {
        ignore(self.clear())
        @async.protect_from_cancel(() => {
          while self.in_flight > 0 {
            self.empty_cond.wait()
          }
        }) catch {
          _ => ()
        }
        self.first_failure = None
        return failed
      }
      None => ()
    }
    if self.in_flight == 0 {
      return @Concurrent.Outcome::Success(())
    }
    let w = @async.handle_cancellation(() => self.empty_cond.wait()) catch {
      _ => None
    }
    if w is None {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("FiberMap::join cancelled"),
      )
    }
  }
}

///|
/// Spawn a supervised `Task[A, E]` under `key` in this `FiberMap[K, A, E]`.
/// Supports `wait_previous` and `only_if_missing` with the same semantics as `FiberMap::run`.
pub async fn[K : Eq + Hash, A, E] FiberMap::run_task(
  self : FiberMap[K, A, E],
  group : @async.TaskGroup,
  key : K,
  task : Task[A, E],
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  self.run(
    group,
    key,
    () => task.run_outcome(),
    wait_previous~,
    only_if_missing~,
  )
}

///|
/// Create a reusable keyed async task runner bound to this `FiberMap[K, A, E]` and `group`
/// (Effect `FiberMap.runtime` parity).
pub fn[K : Eq + Hash, A, E] FiberMap::runtime(
  self : FiberMap[K, A, E],
  group : @async.TaskGroup,
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> async (K, Task[A, E]) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  async fn(key, task) noraise {
    self.run_task(group, key, task, wait_previous~, only_if_missing~)
  }
}

///|
/// Construct a fresh `FiberMap[K, A, E]` (optionally attached to `scope`) paired with its
/// bound keyed async task runner (Effect `FiberMap.makeRuntime` parity).
pub fn[K : Eq + Hash, A, E] FiberMap::make_runtime(
  group : @async.TaskGroup,
  scope? : AsyncScope,
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> (
  FiberMap[K, A, E],
  async (K, Task[A, E]) -> @async.Task[@Concurrent.Outcome[A, E]] noraise,
) {
  let map : FiberMap[K, A, E] = FiberMap::new(scope?)
  (map, map.runtime(group, wait_previous~, only_if_missing~))
}

///|
/// Request cancellation and detach the task under `key` (does not wait for teardown;
/// `in_flight_count()` remains positive until the task's `defer` completes).
pub fn[K : Eq + Hash, A, E] FiberMap::remove(
  self : FiberMap[K, A, E],
  key : K,
) -> Bool {
  match self.tasks.get(key) {
    Some((t, _)) => {
      ignore(self.tasks.remove(key))
      t.cancel()
      true
    }
    None => false
  }
}

///|
/// Cancel, detach, and await full teardown of the task under `key`.
pub async fn[K : Eq + Hash, A, E] FiberMap::remove_and_wait(
  self : FiberMap[K, A, E],
  key : K,
) -> Bool noraise {
  match self.tasks.get(key) {
    Some((t, _)) => {
      ignore(self.tasks.remove(key))
      t.cancel()
      @async.protect_from_cancel(() => ignore(t.wait())) catch {
        _ => ()
      }
      true
    }
    None => false
  }
}

///|
/// Cancel and detach all registered tasks in the map. Returns the number cancelled.
pub fn[K : Eq + Hash, A, E] FiberMap::clear(self : FiberMap[K, A, E]) -> Int32 {
  let keys : Array[K] = []
  self.tasks.each((k, entry) => {
    entry.0.cancel()
    keys.push(k)
  })
  for k in keys {
    ignore(self.tasks.remove(k))
  }
  self.first_failure = None
  keys.length()
}

///|
/// Suspend (cancellably) until all tasks—including any cancelled tasks running
/// finalizers—have fully exited (`in_flight_count() == 0`).
pub async fn[K, A, E] FiberMap::await_empty(
  self : FiberMap[K, A, E],
) -> Bool noraise {
  for ;; {
    if self.in_flight == 0 {
      return true
    }
    let w = @async.handle_cancellation(() => self.empty_cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

///|
/// Unkeyed dynamic supervised task set (Effect v4 `FiberSet[A, E]`).
/// Tracks all active and retiring tasks until their finalizers complete.
pub struct FiberSet[A, E] {
  priv tasks : Map[UInt64, @async.Task[@Concurrent.Outcome[A, E]]]
  priv mut next_id : UInt64
  priv mut in_flight : Int32
  priv empty_cond : @cond_var.Cond
  priv mut first_failure : @Concurrent.Outcome[Unit, E]?
  priv mut closed : Bool
}

///|
/// Create a new empty `FiberSet[A, E]`, optionally bound to an owner `scope`
/// whose close cancels all active fibers and awaits their full teardown.
#alias(make)
pub fn[A, E] FiberSet::new(scope? : AsyncScope) -> FiberSet[A, E] {
  let set : FiberSet[A, E] = {
    tasks: Map([]),
    next_id: 1UL,
    in_flight: 0,
    empty_cond: @cond_var.Cond(),
    first_failure: None,
    closed: false,
  }
  if scope is Some(owner) {
    ignore(set.attach_to_scope(owner))
  }
  set
}

///|
/// Bind this `FiberSet[A, E]` to an owner `AsyncScope`: closing `scope` marks
/// the set closed, cancels all registered fibers, and awaits full teardown of all
/// in-flight/retiring fibers before earlier scope finalizers run.
pub fn[A, E] FiberSet::attach_to_scope(
  self : FiberSet[A, E],
  scope : AsyncScope,
) -> Result[Unit, String] {
  if scope.is_closed() {
    self.closed = true
    ignore(self.clear())
    return Err("cannot attach FiberSet: owner scope already closed")
  }
  scope.add_finalizer("FiberSet", _exit => {
    self.closed = true
    ignore(self.clear())
    ignore(self.await_empty())
    Ok(())
  })
}

///|
/// Return the number of currently registered tasks in the set.
pub fn[A, E] FiberSet::size(self : FiberSet[A, E]) -> Int32 {
  self.tasks.length()
}

///|
/// Return the total number of in-flight tasks, including cancelled tasks still finalizing.
pub fn[A, E] FiberSet::in_flight_count(self : FiberSet[A, E]) -> Int32 {
  self.in_flight
}

///|
/// Spawn a new supervised task inside `group` tracked by this `FiberSet[A, E]`.
pub fn[A, E] FiberSet::run(
  self : FiberSet[A, E],
  group : @async.TaskGroup,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @async.Task[@Concurrent.Outcome[A, E]] {
  if self.closed {
    return group.spawn(allow_failure=true, () => {
      @Concurrent.Outcome::Interrupted(UserRequested("FiberSet is closed"))
    })
  }
  let my_id = self.next_id
  self.next_id = self.next_id + 1UL
  self.in_flight = self.in_flight + 1
  let task = group.spawn(allow_failure=true, () => {
    let mut out : @Concurrent.Outcome[A, E] = @Concurrent.Outcome::Interrupted(
      UserRequested("FiberSet task interrupted"),
    )
    defer {
      let is_current = self.tasks.get(my_id) is Some(_)
      if is_current {
        ignore(self.tasks.remove(my_id))
        match out {
          Success(_) | Interrupted(_) | InterruptedWithCleanup(_, _) => ()
          Failure(_) | FailureWithCleanup(_, _) | Defect(_) =>
            if self.first_failure is None {
              self.first_failure = Some(
                recast_non_success(out, "FiberSet::join_all"),
              )
              self.empty_cond.broadcast()
            }
        }
      }
      self.in_flight = self.in_flight - 1
      if self.in_flight == 0 {
        self.empty_cond.broadcast()
      }
    }
    let res : @Concurrent.Outcome[A, E] = match
      (@async.handle_cancellation(() => body()) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "FiberSet task raised: \{@debug.to_string(err)}",
              location: "FiberSet::run",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("FiberSet task cancelled"),
        )
    }
    out = res
    res
  })
  self.tasks[my_id] = task
  task
}

///|
/// Add an already running `task` to this set (Effect `FiberSet.add`). The set supervises
/// `task` through a wrapper spawned in `group`: `clear()` cancels `task` and waits for its
/// teardown, and its failure participates in `join_all()`.
pub fn[A, E] FiberSet::add(
  self : FiberSet[A, E],
  group : @async.TaskGroup,
  task : @async.Task[@Concurrent.Outcome[A, E]],
) -> @async.Task[@Concurrent.Outcome[A, E]] {
  self.run(group, () => adopt_external_task(task, "FiberSet::add"))
}

///|
/// Spawn a supervised `Task[A, E]` inside `group` tracked by this `FiberSet[A, E]`.
pub fn[A, E] FiberSet::run_task(
  self : FiberSet[A, E],
  group : @async.TaskGroup,
  task : Task[A, E],
) -> @async.Task[@Concurrent.Outcome[A, E]] {
  self.run(group, () => task.run_outcome())
}

///|
/// Create a reusable task runner bound to this `FiberSet[A, E]` and `group`
/// (Effect `FiberSet.runtime` parity).
pub fn[A, E] FiberSet::runtime(
  self : FiberSet[A, E],
  group : @async.TaskGroup,
) -> (Task[A, E]) -> @async.Task[@Concurrent.Outcome[A, E]] {
  fn(task) { self.run_task(group, task) }
}

///|
/// Construct a fresh `FiberSet[A, E]` (optionally attached to `scope`) paired with its
/// bound task runner (Effect `FiberSet.makeRuntime` parity).
pub fn[A, E] FiberSet::make_runtime(
  group : @async.TaskGroup,
  scope? : AsyncScope,
) -> (FiberSet[A, E], (Task[A, E]) -> @async.Task[@Concurrent.Outcome[A, E]]) {
  let set : FiberSet[A, E] = FiberSet::new(scope?)
  (set, set.runtime(group))
}

///|
/// Cancel and detach every task in the set. Returns the number cancelled.
pub fn[A, E] FiberSet::clear(self : FiberSet[A, E]) -> Int32 {
  let ids : Array[UInt64] = []
  self.tasks.each((id, t) => {
    t.cancel()
    ids.push(id)
  })
  for id in ids {
    ignore(self.tasks.remove(id))
  }
  self.first_failure = None
  ids.length()
}

///|
/// Suspend (cancellably) until every task in the set (including retiring tasks) has exited.
pub async fn[A, E] FiberSet::await_empty(self : FiberSet[A, E]) -> Bool noraise {
  for ;; {
    if self.in_flight == 0 {
      return true
    }
    let w = @async.handle_cancellation(() => self.empty_cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

///|
/// Wait for all active fibers in this `FiberSet[A, E]`.
/// Fails fast and cancels all remaining fibers (awaiting teardown) if any fiber settles
/// with `Failure`, `FailureWithCleanup`, or `Defect` (Effect `FiberSet.join`).
#alias(join)
pub async fn[A, E] FiberSet::join_all(
  self : FiberSet[A, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("FiberSet::join_all cancelled before start"),
    )
  }
  for ;; {
    match self.first_failure {
      Some(fail_out) => {
        ignore(self.clear())
        @async.protect_from_cancel(() => {
          while self.in_flight > 0 {
            self.empty_cond.wait()
          }
        }) catch {
          _ => ()
        }
        self.first_failure = None
        return fail_out
      }
      None => ()
    }
    if self.in_flight == 0 {
      return @Concurrent.Outcome::Success(())
    }
    let w = @async.handle_cancellation(() => self.empty_cond.wait()) catch {
      _ => None
    }
    if w is None {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("FiberSet::join_all cancelled"),
      )
    }
  }
}
