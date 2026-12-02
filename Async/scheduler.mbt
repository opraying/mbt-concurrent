/// - **Overlay**: raii-async — Priority-aware cooperative task scheduler (`Scheduler`, Effect `Scheduler.ts` / `MixedScheduler` parity) with FIFO ordering per priority and yield-budget checks.

///|
/// Priority-aware cooperative task scheduler (Effect `Scheduler` / `MixedScheduler`
/// parity). Lower numeric priorities run first, and tasks with equal priority execute
/// in FIFO order.
pub struct Scheduler {
  // One FIFO deque per distinct priority, sorted by ascending priority; `step` pops the
  // front of the first bucket in O(1).
  priv buckets : Array[(Int32, @deque.Deque[() -> Unit])]
  priv max_ops_before_yield_val : Int32
}

///|
let default_scheduler_cell : Ref[Scheduler?] = { val: None, }

///|
/// Construct a default `Scheduler` with the Effect default yield budget (`2048` ops).
pub fn Scheduler::default() -> Scheduler {
  { buckets: [], max_ops_before_yield_val: 2048, }
}

///|
/// Construct a `MixedScheduler`-style priority scheduler with an optional operation
/// budget `max_ops_before_yield` (defaults to `2048`).
pub fn Scheduler::mixed(max_ops_before_yield? : Int32) -> Scheduler {
  let limit = match max_ops_before_yield {
    Some(n) => n
    None => 2048
  }
  { buckets: [], max_ops_before_yield_val: limit, }
}

///|
/// Return the shared process-default `Scheduler` instance
/// (Effect `Scheduler.getDefaultScheduler` parity).
pub fn get_default_scheduler() -> Scheduler {
  match default_scheduler_cell.val {
    Some(s) => s
    None => {
      let s = Scheduler::default()
      default_scheduler_cell.val = Some(s)
      s
    }
  }
}

///|
/// Enqueue `task` into this scheduler at `priority` (default `0`).
/// Lower priority numbers execute before higher priority numbers; equal priorities
/// execute in FIFO order.
pub fn Scheduler::schedule_task(
  self : Scheduler,
  task : () -> Unit,
  priority? : Int32,
) -> Unit {
  let prio = match priority {
    Some(p) => p
    None => 0
  }
  let len = self.buckets.length()
  let mut idx = 0
  while idx < len {
    if self.buckets[idx].0 >= prio {
      break
    }
    idx = idx + 1
  }
  if idx < len && self.buckets[idx].0 == prio {
    self.buckets[idx].1.push_back(task)
  } else if idx == len {
    self.buckets.push((prio, @deque.Deque([task])))
  } else {
    self.buckets.insert(idx, (prio, @deque.Deque([task])))
  }
}

///|
/// Dequeue and execute the next highest-priority (lowest priority number, FIFO within
/// priority) scheduled task. Returns `true` if a task executed or `false` when empty.
pub fn Scheduler::step(self : Scheduler) -> Bool {
  if self.buckets.is_empty() {
    return false
  }
  let bucket_tasks = self.buckets[0].1
  guard bucket_tasks.pop_front() is Some(task) else {
    ignore(self.buckets.remove(0))
    return self.step()
  }
  if bucket_tasks.is_empty() {
    ignore(self.buckets.remove(0))
  }
  task()
  true
}

///|
/// Synchronously drain and execute all queued tasks (including tasks enqueued during
/// flushing) in priority/FIFO order, returning the total number of tasks executed.
pub fn Scheduler::flush(self : Scheduler) -> Int32 {
  let mut count = 0
  while self.step() {
    count = count + 1
  }
  count
}

///|
/// Return the total number of queued tasks currently pending in this scheduler.
pub fn Scheduler::pending_count(self : Scheduler) -> Int32 {
  let mut total = 0
  for bucket in self.buckets {
    total = total + bucket.1.length()
  }
  total
}

///|
/// Return `true` when `ops_count` has reached or exceeded this scheduler's
/// `max_ops_before_yield` budget (Effect `Scheduler.shouldYield` parity).
pub fn Scheduler::should_yield(self : Scheduler, ops_count : Int32) -> Bool {
  ops_count >= self.max_ops_before_yield_val
}
