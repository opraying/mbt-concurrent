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
}

///|
/// Create a new empty `FiberHandle[A, E]`.
#alias(make)
pub fn[A, E] FiberHandle::new() -> FiberHandle[A, E] {
  {
    current_task: None,
    generation: 0UL,
    active_count: 0,
    idle_cond: @cond_var.Cond(),
  }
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
/// When `only_if_missing` is `true` and a task is currently active, returns the existing
/// active task without cancelling it.
/// When `wait_previous` is `true`, awaits completion of the previous task's teardown
/// (back-pressured replacement) before spawning the new task.
pub async fn[A, E] FiberHandle::run(
  self : FiberHandle[A, E],
  group : @async.TaskGroup,
  body : async () -> @Concurrent.Outcome[A, E],
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  let prev_opt = self.current_task
  match prev_opt {
    Some(prev) => {
      if only_if_missing {
        return prev
      }
      prev.cancel()
      if wait_previous {
        @async.protect_from_cancel(() => ignore(prev.wait())) catch {
          _ => ()
        }
      }
    }
    None => ()
  }
  self.generation = self.generation + 1UL
  let my_gen = self.generation
  self.active_count = self.active_count + 1
  let task = group.spawn(allow_failure=true, () => {
    defer {
      if self.generation == my_gen {
        self.current_task = None
      }
      self.active_count = self.active_count - 1
      if self.active_count == 0 {
        self.idle_cond.broadcast()
      }
    }
    body()
  })
  self.current_task = Some(task)
  task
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
/// Request cancellation of the current active task without waiting for teardown.
pub fn[A, E] FiberHandle::cancel(self : FiberHandle[A, E]) -> Bool {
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
/// Suspend (cancellably) until zero tasks (including retiring tasks) remain active.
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
}

///|
/// Create a new empty `FiberMap[K, A, E]`.
#alias(make)
pub fn[K : Eq + Hash, A, E] FiberMap::new() -> FiberMap[K, A, E] {
  { tasks: Map([]), next_gen: 1UL, in_flight: 0, empty_cond: @cond_var.Cond(), }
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
/// Return `true` when `key` currently has a registered task.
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
/// Spawn a supervised task under `key`. Cancels any previous task under `key`, or returns
/// the existing active task unchanged when `only_if_missing` is `true`.
/// When `wait_previous` is `true`, awaits previous task teardown before starting replacement.
pub async fn[K : Eq + Hash, A, E] FiberMap::run(
  self : FiberMap[K, A, E],
  group : @async.TaskGroup,
  key : K,
  body : async () -> @Concurrent.Outcome[A, E],
  wait_previous~ : Bool = false,
  only_if_missing~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  match self.tasks.get(key) {
    Some((prev, _)) => {
      if only_if_missing {
        return prev
      }
      prev.cancel()
      if wait_previous {
        @async.protect_from_cancel(() => ignore(prev.wait())) catch {
          _ => ()
        }
      }
    }
    None => ()
  }
  let my_gen = self.next_gen
  self.next_gen = self.next_gen + 1UL
  self.in_flight = self.in_flight + 1
  let task = group.spawn(allow_failure=true, () => {
    defer {
      match self.tasks.get(key) {
        Some((_, cur_gen)) =>
          if cur_gen == my_gen {
            ignore(self.tasks.remove(key))
          }
        None => ()
      }
      self.in_flight = self.in_flight - 1
      if self.in_flight == 0 {
        self.empty_cond.broadcast()
      }
    }
    body()
  })
  self.tasks[key] = (task, my_gen)
  task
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
}

///|
/// Create a new empty `FiberSet[A, E]`.
#alias(make)
pub fn[A, E] FiberSet::new() -> FiberSet[A, E] {
  {
    tasks: Map([]),
    next_id: 1UL,
    in_flight: 0,
    empty_cond: @cond_var.Cond(),
    first_failure: None,
  }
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
  let my_id = self.next_id
  self.next_id = self.next_id + 1UL
  self.in_flight = self.in_flight + 1
  let task = group.spawn(allow_failure=true, () => {
    let mut out : @Concurrent.Outcome[A, E] = @Concurrent.Outcome::Interrupted(
      UserRequested("FiberSet task interrupted"),
    )
    defer {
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
/// Spawn a supervised `Task[A, E]` inside `group` tracked by this `FiberSet[A, E]`.
pub fn[A, E] FiberSet::run_task(
  self : FiberSet[A, E],
  group : @async.TaskGroup,
  task : Task[A, E],
) -> @async.Task[@Concurrent.Outcome[A, E]] {
  self.run(group, () => task.run_outcome())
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
/// with `Failure`, `FailureWithCleanup`, or `Defect`.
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
