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
/// When `wait_previous` is `true`, awaits completion of the previous task's teardown
/// (back-pressured replacement) before spawning the new task.
pub async fn[A, E] FiberHandle::run(
  self : FiberHandle[A, E],
  group : @async.TaskGroup,
  body : async () -> @Concurrent.Outcome[A, E],
  wait_previous~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  let prev_opt = self.current_task
  match prev_opt {
    Some(prev) => {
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
/// Spawn a supervised task under `key`. Cancels any previous task under `key`, and
/// when `wait_previous` is `true`, awaits previous task teardown before starting replacement.
pub async fn[K : Eq + Hash, A, E] FiberMap::run(
  self : FiberMap[K, A, E],
  group : @async.TaskGroup,
  key : K,
  body : async () -> @Concurrent.Outcome[A, E],
  wait_previous~ : Bool = false,
) -> @async.Task[@Concurrent.Outcome[A, E]] noraise {
  match self.tasks.get(key) {
    Some((prev, _)) => {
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
}

///|
/// Create a new empty `FiberSet[A, E]`.
#alias(make)
pub fn[A, E] FiberSet::new() -> FiberSet[A, E] {
  { tasks: Map([]), next_id: 1UL, in_flight: 0, empty_cond: @cond_var.Cond(), }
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
    defer {
      ignore(self.tasks.remove(my_id))
      self.in_flight = self.in_flight - 1
      if self.in_flight == 0 {
        self.empty_cond.broadcast()
      }
    }
    body()
  })
  self.tasks[my_id] = task
  task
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
