/// - **Overlay**: raii-async — Elastic `AsyncPool[A, E]` with fair waiters & idle reaping, and LRU singleflight `Cache[K, V, E]`.

///|
/// Point-in-time operational snapshot of an `AsyncPool[A, E]`.
#derive(Eq, @debug.Debug)
pub(all) struct PoolStats {
  idle : Int32
  in_use : Int32
  creating : Int32
  pending_waiters : Int32
  min_size : Int32
  max_size : Int32
  total_created : Int32
  total_destroyed : Int32
}

///|
pub impl Show for PoolStats with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PoolStats with Show::{output}

///|
priv struct PoolItem[A] {
  id : UInt64
  item : A
  mut active_leases : Int32
  mut reservations : Int32
  mut invalidated : Bool
  mut idle_since_ms : Int64
}

///|
priv struct PoolLease[A] {
  id : UInt64
  entry : PoolItem[A]
  mut reserved_by_lease : Bool
}

///|
priv struct PoolWaiter {
  id : UInt64
  cond : @cond_var.Cond
  mut cancelled : Bool
}

///|
let next_pool_id_counter : Ref[UInt64] = Ref::new(1UL)

///|
fn next_pool_id() -> UInt64 {
  next_pool_id_counter.modify(id => (id, id + 1UL))
}

///|
fn remove_pool_waiter(waiters : @deque.Deque[PoolWaiter], id : UInt64) -> Unit {
  let len = waiters.length()
  if len == 0 {
    return
  }
  if waiters[0].id == id {
    ignore(waiters.pop_front())
    return
  }
  if waiters[len - 1].id == id {
    ignore(waiters.pop_back())
    return
  }
  for i in 1..<(len - 1) {
    if waiters[i].id == id {
      ignore(waiters.remove(i))
      return
    }
  }
}

///|
fn is_front_uncancelled_pool_waiter(
  waiters : @deque.Deque[PoolWaiter],
  id : UInt64,
) -> Bool {
  for i in 0..<waiters.length() {
    let w = waiters[i]
    if !w.cancelled {
      return w.id == id
    }
  }
  true
}

///|
/// True async elastic resource pool supporting `min_size` / `max_size` bounds,
/// idle TTL reaping, fair FIFO waiters with zero leak on cancellation, scoped
/// acquisition via `@Async.AsyncScope`, item invalidation, and clean shutdown.
pub struct AsyncPool[A, E] {
  priv min_size : Int32
  priv max_size : Int32
  priv concurrency : Int32
  priv idle_ttl_ms : Int64
  priv target_utilization : Double
  priv acquire : async () -> @Concurrent.Outcome[A, E]
  priv destroy : async (A) -> Unit
  priv clock : @Concurrent.Clock?
  priv idle : @deque.Deque[PoolItem[A]]
  priv shared : Array[PoolItem[A]]
  priv active_leases : Array[PoolLease[A]]
  priv pending_destroy : Array[A]
  priv waiters : @deque.Deque[PoolWaiter]
  priv mut in_use : Int32
  priv mut creating : Int32
  priv mut total_created : Int32
  priv mut total_destroyed : Int32
  priv mut closed : Bool
  priv strategy : PoolStrategy[A]?
  // Task group that runs item creation detached from the requesting borrower, so a
  // cancelled borrower stops waiting at once (Effect `Pool` forks `resize` into the
  // pool scope). `None`: the borrower creates inline, shielded from cancellation.
  priv group : @async.TaskGroup?
  priv group_alive : Ref[Bool]
}

///|
/// Custom pool lifecycle strategy for `AsyncPool::make_with_strategy`:
/// `on_acquire` observes each checked-out item, `on_release` decides whether a returned
/// item is reusable (`false` destroys it), and `should_reap` decides whether an idle item
/// of age `idle_ms` should be reaped during `AsyncPool::reap_idle`.
pub struct PoolStrategy[A] {
  priv on_acquire_fn : ((A) -> Unit)?
  priv on_release_fn : ((A) -> Bool)?
  priv should_reap_fn : ((A, Int64) -> Bool)?
}

///|
/// Construct a `PoolStrategy[A]` from optional lifecycle hooks.
pub fn[A] PoolStrategy::make(
  on_acquire? : (A) -> Unit,
  on_release? : (A) -> Bool,
  should_reap? : (A, Int64) -> Bool,
) -> PoolStrategy[A] {
  {
    on_acquire_fn: on_acquire,
    on_release_fn: on_release,
    should_reap_fn: should_reap,
  }
}

///|
/// Canonical Effect-v4 alias for `AsyncPool[A, E]`.
pub type Pool[A, E] = AsyncPool[A, E]

///|
/// Create a new elastic `AsyncPool[A, E]` synchronously (without eager preallocation).
/// `max_size` is clamped to `>= 1`, `min_size` to `0..max_size`, `concurrency` to `>= 1`,
/// `idle_ttl_ms` to `>= 0`, and `target_utilization` to `0.0..1.0` (`0.0` disables
/// utilization-based idle retention). Pass `clock` for deterministic time testing.
///
/// Pass `group` (recommended in production) to run item creation in that task group,
/// detached from the borrower that triggered it: a borrower cancelled while its item is
/// still being created stops waiting immediately, and the item, once created, joins the
/// idle set for the next borrower (nothing leaks). Without `group`, the triggering
/// borrower runs `acquire` itself, shielded from cancellation, so its cancellation only
/// takes effect once `acquire` returns.
pub fn[A, E] AsyncPool::new(
  max_size~ : Int32,
  acquire~ : async () -> @Concurrent.Outcome[A, E],
  destroy~ : async (A) -> Unit,
  min_size~ : Int32 = 0,
  idle_ttl_ms~ : Int64 = 0L,
  target_utilization~ : Double = 0.0,
  concurrency~ : Int32 = 1,
  clock~ : @Concurrent.Clock? = None,
  group? : @async.TaskGroup,
) -> AsyncPool[A, E] {
  let max_s = if max_size < 1 { 1 } else { max_size }
  let min_s = if min_size < 0 {
    0
  } else if min_size > max_s {
    max_s
  } else {
    min_size
  }
  let conc = if concurrency < 1 { 1 } else { concurrency }
  let ttl = if idle_ttl_ms < 0L { 0L } else { idle_ttl_ms }
  let tu = if target_utilization <= 0.0 ||
    target_utilization != target_utilization {
    0.0
  } else if target_utilization > 1.0 {
    1.0
  } else {
    target_utilization
  }
  {
    min_size: min_s,
    max_size: max_s,
    concurrency: conc,
    idle_ttl_ms: ttl,
    target_utilization: tu,
    acquire,
    destroy,
    clock,
    idle: @deque.Deque([]),
    shared: [],
    active_leases: [],
    pending_destroy: [],
    waiters: @deque.Deque([]),
    in_use: 0,
    creating: 0,
    total_created: 0,
    total_destroyed: 0,
    closed: false,
    strategy: None,
    group,
    group_alive: pool_group_liveness(group),
  }
}

///|
/// Track whether `group` can still accept detached creation tasks: spawning into a task
/// group that has terminated aborts the process. A `no_wait` sentinel parks in the group
/// and flips the flag when the group cancels it on termination.
/// Upstream issue: docs/UPSTREAM_ISSUES.md#u9.
fn pool_group_liveness(group : @async.TaskGroup?) -> Ref[Bool] {
  let alive : Ref[Bool] = Ref::new(false)
  if group is Some(g) {
    alive.set(true)
    g.spawn_bg(no_wait=true, allow_failure=true, () => {
      defer alive.set(false)
      @cond_var.Cond().wait()
    })
  }
  alive
}

///|
/// Eagerly preallocate idle items up to `min_size`, returning the number of items created.
/// Stops early if the pool shuts down or `acquire` returns a non-success outcome.
pub async fn[A, E] AsyncPool::preallocate(
  self : AsyncPool[A, E],
) -> Int32 noraise {
  let mut created = 0
  while !self.closed && self.total_live() < self.min_size {
    if @async.is_being_cancelled() {
      break
    }
    self.creating = self.creating + 1
    let mut creating_held = true
    defer (if creating_held {
      creating_held = false
      self.creating = self.creating - 1
      self.wake_waiters()
    })
    let acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
      (self.acquire)()
    }) catch {
      err =>
        @Concurrent.Outcome::Defect({
          message: "async pool preallocate raised: \{@debug.to_string(err)}",
          location: "AsyncPool::preallocate",
        })
    }
    creating_held = false
    self.creating = self.creating - 1
    match acquired {
      Success(item) => {
        self.total_created = self.total_created + 1
        if self.closed {
          self.wake_waiters()
          self.destroy_protected(item)
          break
        }
        let entry : PoolItem[A] = {
          id: next_pool_id(),
          item,
          active_leases: 0,
          reservations: 0,
          invalidated: false,
          idle_since_ms: self.now_ms(),
        }
        self.idle.push_back(entry)
        created = created + 1
        self.wake_waiters()
      }
      _ => {
        self.wake_waiters()
        break
      }
    }
  }
  created
}

///|
/// Create a new elastic `AsyncPool[A, E]` and eagerly preallocate `min_size` idle items
/// (Effect `Pool.make` parity).
pub async fn[A, E] AsyncPool::make(
  max_size~ : Int32,
  acquire~ : async () -> @Concurrent.Outcome[A, E],
  destroy~ : async (A) -> Unit,
  min_size~ : Int32 = 0,
  idle_ttl_ms~ : Int64 = 0L,
  target_utilization~ : Double = 0.0,
  concurrency~ : Int32 = 1,
  clock~ : @Concurrent.Clock? = None,
  group? : @async.TaskGroup,
) -> AsyncPool[A, E] noraise {
  let pool = AsyncPool::new(
    max_size~,
    acquire~,
    destroy~,
    min_size~,
    idle_ttl_ms~,
    target_utilization~,
    concurrency~,
    clock~,
    group?,
  )
  ignore(pool.preallocate())
  pool
}

///|
/// Create a new elastic `AsyncPool[A, E]` governed by a custom `PoolStrategy[A]`
/// (Effect `Pool.makeWithStrategy` parity).
pub fn[A, E] AsyncPool::make_with_strategy(
  max_size~ : Int32,
  acquire~ : async () -> @Concurrent.Outcome[A, E],
  destroy~ : async (A) -> Unit,
  strategy~ : PoolStrategy[A],
  min_size~ : Int32 = 0,
  idle_ttl_ms~ : Int64 = 0L,
  target_utilization~ : Double = 0.0,
  concurrency~ : Int32 = 1,
  clock~ : @Concurrent.Clock? = None,
  group? : @async.TaskGroup,
) -> AsyncPool[A, E] {
  let base = AsyncPool::new(
    max_size~,
    acquire~,
    destroy~,
    min_size~,
    idle_ttl_ms~,
    target_utilization~,
    concurrency~,
    clock~,
    group?,
  )
  { ..base, strategy: Some(strategy), }
}

///|
/// Create a new elastic `AsyncPool[A, E]` using a `@Concurrent.Duration` `idle_ttl`
/// instead of raw milliseconds, eagerly preallocating `min_size` idle items
/// (Effect `Pool.makeWithTTL` parity).
/// `None`, `Duration::zero()`, or `Duration::infinity()` disables idle TTL reaping;
/// positive finite durations round sub-millisecond values up to at least `1ms`.
#alias(make_with_ttl)
pub async fn[A, E] AsyncPool::make_duration(
  max_size~ : Int32,
  acquire~ : async () -> @Concurrent.Outcome[A, E],
  destroy~ : async (A) -> Unit,
  min_size~ : Int32 = 0,
  idle_ttl? : @Concurrent.Duration,
  target_utilization~ : Double = 0.0,
  concurrency~ : Int32 = 1,
  clock~ : @Concurrent.Clock? = None,
  group? : @async.TaskGroup,
) -> AsyncPool[A, E] noraise {
  let idle_ttl_ms : Int64 = match idle_ttl {
    None => 0L
    Some(d) =>
      match d.to_nanos() {
        None => 0L
        Some(ns) => if ns <= 0L { 0L } else { (ns - 1L) / 1_000_000L + 1L }
      }
  }
  AsyncPool::make(
    max_size~,
    acquire~,
    destroy~,
    min_size~,
    idle_ttl_ms~,
    target_utilization~,
    concurrency~,
    clock~,
    group?,
  )
}

///|
fn[A, E] AsyncPool::now_ms(self : AsyncPool[A, E]) -> Int64 {
  match self.clock {
    Some(c) => c.now_ms()
    None => @async.now()
  }
}

///|
fn[A, E] AsyncPool::total_live(self : AsyncPool[A, E]) -> Int32 {
  self.shared.length() + self.creating + self.idle.length()
}

///|
fn[A, E] AsyncPool::available_checkout_slots(self : AsyncPool[A, E]) -> Int32 {
  let mut slots = self.idle.length() * self.concurrency
  if self.concurrency > 1 {
    for entry in self.shared {
      if !entry.invalidated &&
        entry.reservations == 0 &&
        entry.active_leases < self.concurrency {
        slots = slots + (self.concurrency - entry.active_leases)
      }
    }
  }
  let can_create = self.max_size - self.active_live()
  if can_create > 0 {
    slots = slots + can_create * self.concurrency
  }
  slots
}

///|
fn[A, E] AsyncPool::wake_waiters(self : AsyncPool[A, E]) -> Unit {
  if self.closed {
    for i in 0..<self.waiters.length() {
      let w = self.waiters[i]
      if !w.cancelled {
        w.cond.signal()
      }
    }
    return
  }
  let mut slots = self.available_checkout_slots()
  if slots <= 0 {
    return
  }
  for i in 0..<self.waiters.length() {
    let w = self.waiters[i]
    if w.cancelled {
      continue
    }
    w.cond.signal()
    slots = slots - 1
    if slots <= 0 {
      break
    }
  }
}

///|
async fn[A, E] AsyncPool::destroy_protected(
  self : AsyncPool[A, E],
  item : A,
) -> Unit noraise {
  @async.protect_from_cancel(() => (self.destroy)(item)) catch {
    _ => ()
  }
  self.total_destroyed = self.total_destroyed + 1
}

///|
fn[A, E] AsyncPool::remove_shared_entry(
  self : AsyncPool[A, E],
  entry_id : UInt64,
) -> Bool {
  for i in 0..<self.shared.length() {
    if self.shared[i].id == entry_id {
      ignore(self.shared.remove(i))
      return true
    }
  }
  false
}

///|
fn[A, E] AsyncPool::checkout_entry(
  self : AsyncPool[A, E],
  entry : PoolItem[A],
  already_shared : Bool,
) -> PoolLease[A] {
  entry.active_leases = entry.active_leases + 1
  if !already_shared {
    self.shared.push(entry)
  }
  let lease : PoolLease[A] = {
    id: next_pool_id(),
    entry,
    reserved_by_lease: false,
  }
  self.in_use = self.in_use + 1
  self.active_leases.push(lease)
  if self.strategy is Some(strat) && strat.on_acquire_fn is Some(f) {
    f(entry.item)
  }
  lease
}

///|
fn[A, E] AsyncPool::try_checkout_shared(
  self : AsyncPool[A, E],
) -> PoolLease[A]? {
  if self.concurrency <= 1 {
    return None
  }
  for entry in self.shared {
    if !entry.invalidated &&
      entry.reservations == 0 &&
      entry.active_leases < self.concurrency {
      return Some(self.checkout_entry(entry, true))
    }
  }
  None
}

///|
fn[A, E] AsyncPool::detach_lease(
  self : AsyncPool[A, E],
  lease_id : UInt64,
) -> PoolLease[A]? {
  for i in 0..<self.active_leases.length() {
    if self.active_leases[i].id == lease_id {
      return Some(self.active_leases.remove(i))
    }
  }
  None
}

///|
fn[A, E] AsyncPool::strategy_allows_reuse(
  self : AsyncPool[A, E],
  item : A,
) -> Bool {
  match self.strategy {
    Some(strat) =>
      match strat.on_release_fn {
        Some(f) => f(item)
        None => true
      }
    None => true
  }
}

///|
fn[A, E] AsyncPool::release_lease_sync(
  self : AsyncPool[A, E],
  lease_id : UInt64,
  force_invalidate : Bool,
) -> Unit {
  match self.detach_lease(lease_id) {
    None => ()
    Some(lease) => {
      if self.in_use > 0 {
        self.in_use = self.in_use - 1
      }
      let entry = lease.entry
      if lease.reserved_by_lease && entry.reservations > 0 {
        entry.reservations = entry.reservations - 1
      }
      if entry.active_leases > 0 {
        entry.active_leases = entry.active_leases - 1
      }
      if force_invalidate || !self.strategy_allows_reuse(entry.item) {
        entry.invalidated = true
      }
      if entry.active_leases <= 0 && entry.reservations <= 0 {
        ignore(self.remove_shared_entry(entry.id))
        if !self.closed && !entry.invalidated {
          entry.idle_since_ms = self.now_ms()
          self.idle.push_front(entry)
        } else {
          self.pending_destroy.push(entry.item)
        }
      }
      self.wake_waiters()
    }
  }
}

///|
async fn[A, E] AsyncPool::release_lease(
  self : AsyncPool[A, E],
  lease_id : UInt64,
  force_invalidate~ : Bool = false,
) -> Unit noraise {
  match self.detach_lease(lease_id) {
    None => ()
    Some(lease) => {
      if self.in_use > 0 {
        self.in_use = self.in_use - 1
      }
      let entry = lease.entry
      if lease.reserved_by_lease && entry.reservations > 0 {
        entry.reservations = entry.reservations - 1
      }
      if entry.active_leases > 0 {
        entry.active_leases = entry.active_leases - 1
      }
      if force_invalidate || !self.strategy_allows_reuse(entry.item) {
        entry.invalidated = true
      }
      if entry.active_leases <= 0 && entry.reservations <= 0 {
        ignore(self.remove_shared_entry(entry.id))
        if !self.closed && !entry.invalidated {
          entry.idle_since_ms = self.now_ms()
          self.idle.push_front(entry)
          self.wake_waiters()
        } else {
          self.wake_waiters()
          self.destroy_protected(entry.item)
        }
      } else {
        self.wake_waiters()
      }
    }
  }
}

///|
async fn[A, E] AsyncPool::create_and_checkout(
  self : AsyncPool[A, E],
) -> @Concurrent.Outcome[PoolLease[A], E] noraise {
  // Caller has already incremented self.creating by 1.
  let mut creating_held = true
  defer (if creating_held {
    creating_held = false
    self.creating = self.creating - 1
    self.wake_waiters()
  })
  let acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
    (self.acquire)()
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "async pool acquire raised: \{@debug.to_string(err)}",
        location: "AsyncPool::create_and_checkout",
      })
  }
  creating_held = false
  self.creating = self.creating - 1
  match acquired {
    Success(item) => {
      self.total_created = self.total_created + 1
      if self.closed {
        self.wake_waiters()
        self.destroy_protected(item)
        return @Concurrent.Outcome::Interrupted(Shutdown("async pool shutdown"))
      }
      let entry : PoolItem[A] = {
        id: next_pool_id(),
        item,
        active_leases: 0,
        reservations: 0,
        invalidated: false,
        idle_since_ms: self.now_ms(),
      }
      if @async.is_being_cancelled() {
        self.idle.push_back(entry)
        self.wake_waiters()
        return @Concurrent.Outcome::Interrupted(
          UserRequested("async pool acquire cancelled"),
        )
      }
      let lease = self.checkout_entry(entry, false)
      if self.concurrency > 1 {
        self.wake_waiters()
      }
      @Concurrent.Outcome::Success(lease)
    }
    Failure(e) => {
      self.wake_waiters()
      @Concurrent.Outcome::Failure(e)
    }
    FailureWithCleanup(e, fs) => {
      self.wake_waiters()
      @Concurrent.Outcome::FailureWithCleanup(e, fs)
    }
    Interrupted(r) => {
      self.wake_waiters()
      @Concurrent.Outcome::Interrupted(r)
    }
    InterruptedWithCleanup(r, fs) => {
      self.wake_waiters()
      @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
    }
    Defect(d) => {
      self.wake_waiters()
      @Concurrent.Outcome::Defect(d)
    }
  }
}

///|
fn[A, E] AsyncPool::creation_group(self : AsyncPool[A, E]) -> @async.TaskGroup? {
  match self.group {
    Some(g) if self.group_alive.get() => Some(g)
    _ => None
  }
}

///|
/// Run one item creation in `group`, detached from `requester` (caller has already
/// incremented `self.creating`). A created item joins the idle set and wakes the waiters
/// (the requester, if still waiting, is woken like any other waiter); a failure is
/// delivered to `requester` only, or dropped (capacity freed) if it has left.
fn[A, E] AsyncPool::spawn_creation(
  self : AsyncPool[A, E],
  group : @async.TaskGroup,
  requester : PoolWaiter,
  failure_slot : Ref[@Concurrent.Outcome[PoolLease[A], E]?],
) -> Unit {
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    let mut creating_held = true
    defer (if creating_held {
      creating_held = false
      self.creating = self.creating - 1
      self.wake_waiters()
    })
    let acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
      (self.acquire)()
    }) catch {
      err =>
        @Concurrent.Outcome::Defect({
          message: "async pool acquire raised: \{@debug.to_string(err)}",
          location: "AsyncPool::acquire",
        })
    }
    creating_held = false
    self.creating = self.creating - 1
    match acquired {
      Success(item) => {
        self.total_created = self.total_created + 1
        if self.closed {
          self.wake_waiters()
          self.destroy_protected(item)
        } else {
          self.idle.push_back({
            id: next_pool_id(),
            item,
            active_leases: 0,
            reservations: 0,
            invalidated: false,
            idle_since_ms: self.now_ms(),
          })
          self.wake_waiters()
        }
      }
      other => {
        if !requester.cancelled {
          failure_slot.set(Some(recast_pool_failure(other)))
          requester.cond.signal()
        }
        self.wake_waiters()
      }
    }
  })
}

///|
fn[A, B, E] recast_pool_failure(
  out : @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[B, E] {
  match out {
    Success(_) =>
      @Concurrent.Outcome::Defect({
        message: "recast_pool_failure called on Success",
        location: "AsyncPool::acquire",
      })
    Failure(e) => Failure(e)
    FailureWithCleanup(e, fs) => FailureWithCleanup(e, fs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, fs) => InterruptedWithCleanup(r, fs)
    Defect(d) => Defect(d)
  }
}

///|
async fn[A, E] AsyncPool::pop_fresh_idle(
  self : AsyncPool[A, E],
) -> PoolItem[A]? noraise {
  // Idle order follows Effect's available list: released items are pushed to the
  // front, newly allocated (preallocated / replacement) items are appended to the
  // back, and borrowing takes the front. So reuse is LIFO over releases and FIFO
  // over never-borrowed items, and the back holds the oldest idle item.
  let now = self.now_ms()
  let expired = fn(entry : PoolItem[A]) -> Bool {
    self.idle_ttl_ms > 0L &&
    now - entry.idle_since_ms >= self.idle_ttl_ms &&
    self.total_live() >= self.min_size
  }
  // Drop expired items from the oldest end (back) first.
  // The candidate is popped before the expiry test so it is not counted in
  // `total_live()`, keeping the last `min_size` items even when expired.
  while self.idle.pop_back() is Some(entry) {
    if expired(entry) {
      self.destroy_protected(entry.item)
    } else {
      self.idle.push_back(entry)
      break
    }
  }
  match self.idle.pop_front() {
    Some(entry) =>
      if expired(entry) {
        self.destroy_protected(entry.item)
        self.pop_fresh_idle()
      } else {
        Some(entry)
      }
    None => None
  }
}

///|
async fn[A, E] AsyncPool::acquire_lease(
  self : AsyncPool[A, E],
) -> @Concurrent.Outcome[PoolLease[A], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("async pool acquire cancelled"),
    )
  }
  if self.closed {
    return @Concurrent.Outcome::Interrupted(Shutdown("async pool shutdown"))
  }
  // Fast path when no waiters are ahead of us.
  if self.waiters.is_empty() {
    if self.try_checkout_shared() is Some(lease) {
      return @Concurrent.Outcome::Success(lease)
    }
    match self.pop_fresh_idle() {
      Some(entry) => {
        if self.closed {
          self.destroy_protected(entry.item)
          return @Concurrent.Outcome::Interrupted(
            Shutdown("async pool shutdown"),
          )
        }
        if @async.is_being_cancelled() {
          entry.idle_since_ms = self.now_ms()
          self.idle.push_front(entry)
          self.wake_waiters()
          return @Concurrent.Outcome::Interrupted(
            UserRequested("async pool acquire cancelled"),
          )
        }
        let lease = self.checkout_entry(entry, false)
        if self.concurrency > 1 {
          self.wake_waiters()
        }
        return @Concurrent.Outcome::Success(lease)
      }
      None => ()
    }
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("async pool acquire cancelled"),
      )
    }
    if self.closed {
      return @Concurrent.Outcome::Interrupted(Shutdown("async pool shutdown"))
    }
    if self.waiters.is_empty() &&
      self.active_live() < self.max_size &&
      self.creation_group() is None {
      self.creating = self.creating + 1
      return self.create_and_checkout()
    }
  }
  // Fair FIFO waiter path with guaranteed zero-leak removal on cancellation.
  let wid = next_pool_id()
  let waiter : PoolWaiter = {
    id: wid,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.waiters.push_back(waiter)
  // Failure of a detached creation this borrower requested (delivered to it alone).
  let creation_failure : Ref[@Concurrent.Outcome[PoolLease[A], E]?] = Ref::new(
    None,
  )
  let mut should_create = false
  let wait_outcome : @Concurrent.Outcome[PoolLease[A], E]? = {
    defer {
      waiter.cancelled = true
      remove_pool_waiter(self.waiters, wid)
      self.wake_waiters()
    }
    for ;; {
      if self.closed {
        break Some(
          @Concurrent.Outcome::Interrupted(Shutdown("async pool shutdown")),
        )
      }
      if creation_failure.get() is Some(failed) {
        break Some(failed)
      }
      if is_front_uncancelled_pool_waiter(self.waiters, wid) {
        if self.try_checkout_shared() is Some(lease) {
          break Some(@Concurrent.Outcome::Success(lease))
        }
        match self.pop_fresh_idle() {
          Some(entry) => {
            if self.closed {
              self.destroy_protected(entry.item)
              break Some(
                @Concurrent.Outcome::Interrupted(
                  Shutdown("async pool shutdown"),
                ),
              )
            }
            if @async.is_being_cancelled() {
              entry.idle_since_ms = self.now_ms()
              self.idle.push_front(entry)
              self.wake_waiters()
              break Some(
                @Concurrent.Outcome::Interrupted(
                  UserRequested("async pool acquire cancelled"),
                ),
              )
            }
            break Some(
              @Concurrent.Outcome::Success(self.checkout_entry(entry, false)),
            )
          }
          None => ()
        }
        if @async.is_being_cancelled() {
          break Some(
            @Concurrent.Outcome::Interrupted(
              UserRequested("async pool acquire cancelled"),
            ),
          )
        }
        if self.closed {
          break Some(
            @Concurrent.Outcome::Interrupted(Shutdown("async pool shutdown")),
          )
        }
        if self.active_live() < self.max_size {
          self.creating = self.creating + 1
          match self.creation_group() {
            Some(g) => self.spawn_creation(g, waiter, creation_failure)
            None => {
              should_create = true
              break None
            }
          }
        }
      }
      let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
        _ => None
      }
      if w is None {
        break Some(
          @Concurrent.Outcome::Interrupted(
            UserRequested("async pool acquire cancelled"),
          ),
        )
      }
    }
  }
  if should_create {
    return self.create_and_checkout()
  }
  match wait_outcome {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("async pool acquire cancelled"),
      )
  }
}

///|
/// Borrow a pooled item for the duration of `body`, automatically returning (or destroying
/// if invalidated/closed) via `defer` and protected release on success, failure, defect, or cancel.
#alias(use_item)
pub async fn[A, B, E] AsyncPool::with_item(
  self : AsyncPool[A, E],
  body : async (A) -> @Concurrent.Outcome[B, E],
  invalidate_on_error~ : Bool = false,
) -> @Concurrent.Outcome[B, E] noraise {
  let lease = match self.acquire_lease() {
    Success(l) => l
    Failure(e) => return @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, fs) =>
      return @Concurrent.Outcome::FailureWithCleanup(e, fs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, fs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  let mut released = false
  let mut force_inv = false
  defer (if !released {
    released = true
    self.release_lease_sync(lease.id, force_inv)
  })
  let out : @Concurrent.Outcome[B, E] = match
    (@async.handle_cancellation(() => body(lease.entry.item)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "async pool body raised: \{@debug.to_string(err)}",
            location: "AsyncPool::with_item",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("async pool body cancelled"),
      )
  }
  if invalidate_on_error && !out.is_success() {
    force_inv = true
  }
  released = true
  @async.protect_from_cancel(() => {
    self.release_lease(lease.id, force_invalidate=force_inv)
  }) catch {
    _ => ()
  }
  out
}

///|
/// Acquire a pooled item whose lifetime is bound to `scope`.
/// Closing `scope` automatically returns (or destroys if invalidated/closed) the item.
#alias(get)
pub async fn[A, E] AsyncPool::get_scoped(
  self : AsyncPool[A, E],
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[A, E] noraise {
  if scope.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot acquire from async pool: scope already closed",
      location: "AsyncPool::get_scoped",
    })
  }
  let lease = match self.acquire_lease() {
    Success(l) => l
    Failure(e) => return @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, fs) =>
      return @Concurrent.Outcome::FailureWithCleanup(e, fs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, fs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  if scope.is_closed() {
    @async.protect_from_cancel(() => self.release_lease(lease.id)) catch {
      _ => ()
    }
    return @Concurrent.Outcome::Defect({
      message: "async scope closed while acquiring from pool",
      location: "AsyncPool::get_scoped",
    })
  }
  match
    scope.add_finalizer("async-pool-item", _exit => {
      self.release_lease(lease.id)
      Ok(())
    }) {
    Ok(_) => @Concurrent.Outcome::Success(lease.entry.item)
    Err(msg) => {
      @async.protect_from_cancel(() => self.release_lease(lease.id)) catch {
        _ => ()
      }
      @Concurrent.Outcome::Defect({
        message: msg,
        location: "AsyncPool::get_scoped",
      })
    }
  }
}

///|
/// Mark a checked-out item as invalidated (so it will be destroyed on return rather than
/// reused), or immediately remove and destroy an idle matching item. Returns `true` if found.
pub async fn[A : Eq, E] AsyncPool::invalidate(
  self : AsyncPool[A, E],
  item : A,
) -> Bool noraise {
  for entry in self.shared {
    if entry.item == item && !entry.invalidated {
      entry.invalidated = true
      self.refill_invalidated()
      return true
    }
  }
  let mut idle_idx = -1
  for i in 0..<self.idle.length() {
    if self.idle[i].item == item {
      idle_idx = i
      break
    }
  }
  if idle_idx >= 0 {
    let removed = self.idle.remove(idle_idx)
    self.wake_waiters()
    self.destroy_protected(removed.item)
    self.refill_invalidated()
    return true
  }
  false
}

///|
/// Live items that still count towards the pool's active size: idle items, items
/// being created, and checked-out items that have not been invalidated.
fn[A, E] AsyncPool::active_live(self : AsyncPool[A, E]) -> Int32 {
  let mut n = self.idle.length() + self.creating
  for entry in self.shared {
    if !entry.invalidated {
      n = n + 1
    }
  }
  n
}

///|
/// Top the pool back up to min_size after invalidate removed or retired an item
/// (Effect invalidatePoolItem forks resize, which refills to the target size).
/// An invalidated item stops counting towards the active size, so the replacement is
/// built right away instead of waiting for the invalidated item's last lease to be
/// returned. A failed replacement stops the refill; the next borrower retries.
async fn[A, E] AsyncPool::refill_invalidated(
  self : AsyncPool[A, E],
) -> Unit noraise {
  while !self.closed &&
        self.active_live() < self.min_size &&
        self.active_live() < self.max_size {
    self.creating = self.creating + 1
    let acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
      (self.acquire)()
    }) catch {
      err =>
        @Concurrent.Outcome::Defect({
          message: "async pool refill raised: \{@debug.to_string(err)}",
          location: "AsyncPool::invalidate",
        })
    }
    self.creating = self.creating - 1
    match acquired {
      Success(item) => {
        self.total_created = self.total_created + 1
        if self.closed {
          self.wake_waiters()
          self.destroy_protected(item)
          return
        }
        self.idle.push_back({
          id: next_pool_id(),
          item,
          active_leases: 0,
          reservations: 0,
          invalidated: false,
          idle_since_ms: self.now_ms(),
        })
        self.wake_waiters()
      }
      _ => {
        self.wake_waiters()
        return
      }
    }
  }
}

///|
/// Reserve a currently leased item for exclusive use until its lease closes, taking it out
/// of shared circulation for pools with `concurrency > 1` (Effect `Pool.reserve` parity).
/// Returns `true` when `item` matches an active unreserved lease in this pool, or `false`
/// if not currently leased or already reserved by its lease.
pub fn[A : Eq, E] AsyncPool::reserve(self : AsyncPool[A, E], item : A) -> Bool {
  for lease in self.active_leases {
    if lease.entry.item == item && !lease.reserved_by_lease {
      lease.reserved_by_lease = true
      lease.entry.reservations = lease.entry.reservations + 1
      return true
    }
  }
  false
}

///|
/// Reserve a currently active pooled item for the lifetime of `scope`, taking it out of
/// shared circulation until `scope` closes. Supports overlapping reservations on the same
/// item (the item returns to shared circulation only once all reservations close).
pub fn[A : Eq, E] AsyncPool::reserve_scoped(
  self : AsyncPool[A, E],
  item : A,
  scope : @Async.AsyncScope,
) -> Bool {
  if scope.is_closed() {
    return false
  }
  for entry in self.shared {
    if entry.item == item && !entry.invalidated {
      entry.reservations = entry.reservations + 1
      match
        scope.add_finalizer("async-pool-reserve", _exit => {
          if entry.reservations > 0 {
            entry.reservations = entry.reservations - 1
          }
          if entry.active_leases <= 0 && entry.reservations <= 0 {
            ignore(self.remove_shared_entry(entry.id))
            if !self.closed && !entry.invalidated {
              entry.idle_since_ms = self.now_ms()
              self.idle.push_front(entry)
              self.wake_waiters()
            } else {
              self.wake_waiters()
              self.destroy_protected(entry.item)
            }
          } else {
            self.wake_waiters()
          }
          Ok(())
        }) {
        Ok(_) => return true
        Err(_) => {
          if entry.reservations > 0 {
            entry.reservations = entry.reservations - 1
          }
          self.wake_waiters()
          return false
        }
      }
    }
  }
  false
}

///|
fn[A, E] AsyncPool::min_live_to_retain(self : AsyncPool[A, E]) -> Int32 {
  let active_items = self.shared.length()
  if self.target_utilization <= 0.0 || active_items <= 0 {
    return self.min_size
  }
  let desired_f = (active_items.to_double() / self.target_utilization).ceil()
  let desired = if desired_f >= self.max_size.to_double() {
    self.max_size
  } else {
    desired_f.to_int()
  }
  if desired > self.min_size {
    desired
  } else {
    self.min_size
  }
}

///|
/// Reap idle items that have exceeded `idle_ttl_ms` at timestamp `now_ms`, keeping at least
/// `min_size` live items (and enough idle headroom to satisfy `target_utilization` when > 0.0).
/// Active or reserved shared items are never reaped. Returns the number of destroyed items.
pub async fn[A, E] AsyncPool::reap_idle(
  self : AsyncPool[A, E],
  now_ms : Int64,
) -> Int32 noraise {
  let to_destroy : Array[A] = []
  while self.pending_destroy.pop() is Some(item) {
    to_destroy.push(item)
  }
  let min_retain = self.min_live_to_retain()
  let custom_reap = match self.strategy {
    Some(strat) => strat.should_reap_fn
    None => None
  }
  if self.idle_ttl_ms > 0L || custom_reap is Some(_) {
    let kept : Array[PoolItem[A]] = []
    while self.idle.pop_back() is Some(entry) {
      let age = now_ms - entry.idle_since_ms
      let expired_by_ttl = self.idle_ttl_ms > 0L && age >= self.idle_ttl_ms
      let expired_by_strat = match custom_reap {
        Some(f) => f(entry.item, age)
        None => false
      }
      let remaining_live = self.shared.length() +
        self.creating +
        kept.length() +
        self.idle.length() +
        1
      if remaining_live > min_retain && (expired_by_ttl || expired_by_strat) {
        to_destroy.push(entry.item)
      } else {
        kept.push(entry)
      }
    }
    // `kept` is back-to-front order; restore it so the idle order is unchanged.
    let mut k = kept.length() - 1
    while k >= 0 {
      self.idle.push_back(kept[k])
      k = k - 1
    }
  }
  for item in to_destroy {
    self.destroy_protected(item)
  }
  to_destroy.length()
}

///|
/// Reap idle items using the pool's configured clock (or `@async.now()`).
pub async fn[A, E] AsyncPool::reap_idle_now(
  self : AsyncPool[A, E],
) -> Int32 noraise {
  self.reap_idle(self.now_ms())
}

///|
/// Shut down the pool, waking and interrupting all parked waiters and destroying all
/// currently idle items. Items still in use will be destroyed upon release.
pub async fn[A, E] AsyncPool::shutdown(self : AsyncPool[A, E]) -> Int32 noraise {
  self.closed = true
  self.wake_waiters()
  let to_destroy : Array[A] = []
  // Effect closes idle items in allocation order (its item set is insertion
  // ordered), independent of the idle borrow order.
  let idle_entries : Array[PoolItem[A]] = []
  while self.idle.pop_front() is Some(entry) {
    idle_entries.push(entry)
  }
  idle_entries.sort_by(fn(a, b) { a.id.compare(b.id) })
  for entry in idle_entries {
    to_destroy.push(entry.item)
  }
  while self.pending_destroy.pop() is Some(item) {
    to_destroy.push(item)
  }
  for item in to_destroy {
    self.destroy_protected(item)
  }
  to_destroy.length()
}

///|
/// Return `true` when this pool has been shut down.
pub fn[A, E] AsyncPool::is_shutdown(self : AsyncPool[A, E]) -> Bool {
  self.closed
}

///|
/// Return a `PoolStats` snapshot of current pool counts.
pub fn[A, E] AsyncPool::stats(self : AsyncPool[A, E]) -> PoolStats {
  {
    idle: self.idle.length(),
    in_use: self.in_use,
    creating: self.creating,
    pending_waiters: self.waiters.length(),
    min_size: self.min_size,
    max_size: self.max_size,
    total_created: self.total_created,
    total_destroyed: self.total_destroyed,
  }
}

// ============================================================================
// Capacity-Bounded LRU + TTL + In-Flight Singleflight Cache[K, V, E]
// ============================================================================

///|
/// Operational statistics snapshot for `Cache[K, V, E]`.
#derive(Eq, @debug.Debug)
pub(all) struct CacheStats {
  hits : Int64
  misses : Int64
  size : Int32
  in_flight : Int32
  evictions : Int64
}

///|
pub impl Show for CacheStats with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CacheStats with Show::{output}

///|
/// Lookup classification returned by `Cache::get_either`, distinguishing cache hits
/// from fresh miss computations.
#derive(Eq, @debug.Debug)
pub(all) enum CacheEither[V] {
  Hit(V)
  Miss(V)
}

///|
pub impl[V : @debug.Debug] Show for CacheEither[V] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CacheEither with Show::{output}

///|
priv enum CacheSlotState[V, E] {
  Pending(UInt64)
  Ready(@Concurrent.Exit[V, E])
}

///|
priv struct CacheLruNode[K, V, E] {
  key : K
  mut state : CacheSlotState[V, E]
  mut expires_at : Int64?
  mut prev : Int32
  mut next : Int32
}

///|
priv enum CacheTtlDecision {
  DoNotCache
  CacheForever
  CacheUntil(Int64)
}

///|
priv struct InFlightEntry[V, E] {
  id : UInt64
  deferred : @Async.Deferred[V, E]
  mut invalidated : Bool
  /// Followers currently awaiting `deferred`.
  mut waiters : Int32
  /// Signalled when the lookup settles or a follower stops waiting.
  wake : @cond_var.Cond
}

///|
fn[V, E] InFlightEntry::new(id : UInt64) -> InFlightEntry[V, E] {
  {
    id,
    deferred: @Async.Deferred::new(),
    invalidated: false,
    waiters: 0,
    wake: @cond_var.Cond(),
  }
}

///|
/// Join `flight` as a follower, registering as an awaiter so a cancelled leader keeps
/// the shared lookup alive only while somebody still waits for it.
async fn[V, E] InFlightEntry::join(
  self : InFlightEntry[V, E],
) -> @Concurrent.Exit[V, E] noraise {
  self.waiters = self.waiters + 1
  defer {
    self.waiters = self.waiters - 1
    self.wake.broadcast()
  }
  self.deferred.wait()
}

///|
/// Run a cache `lookup` on behalf of the singleflight leader with Effect `Cache`
/// interruption semantics. The lookup runs on its own task, shielded from the
/// leader's cancellation: while the leader waits it can still observe being
/// cancelled. A cancelled leader keeps the lookup alive only while followers still
/// wait (`waiters() > 0`, re-checked on every `wake` broadcast); once nobody waits, `on_abandon` runs (so new callers never join an
/// abandoned lookup), the lookup task is cancelled and its cleanup awaited, and
/// `None` is returned (even if the cancelled lookup still produced a value).
async fn[V, E] run_shared_lookup(
  wake : @cond_var.Cond,
  waiters : () -> Int32,
  lookup : async () -> @Concurrent.Outcome[V, E],
  location : String,
  on_abandon : () -> Unit,
) -> @Concurrent.Outcome[V, E]? noraise {
  let result : Ref[@Concurrent.Outcome[V, E]?] = Ref::new(None)
  let lookup_task : Ref[@async.Task[Unit]?] = Ref::new(None)
  let finished : Ref[Bool] = Ref::new(false)
  let abandoned : Ref[Bool] = Ref::new(false)
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(allow_failure=true, () => {
        defer {
          finished.set(true)
          wake.broadcast()
        }
        // Shielded: cancelling the leader's group must not cancel the lookup
        // itself; only an explicit `Task::cancel` below does.
        @async.protect_from_cancel(() => {
          @async.with_task_group(inner => {
            let task = inner.spawn(allow_failure=true, () => {
              let res = @async.handle_cancellation(() => lookup()) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "cache lookup raised: \{@debug.to_string(err)}",
                      location,
                    }),
                  )
              }
              if res is Some(out) {
                result.set(Some(out))
              }
            })
            lookup_task.set(Some(task))
          })
        }) catch {
          _ => ()
        }
      })
      while result.get() is None && !finished.get() {
        let waited = @async.handle_cancellation(() => wake.wait()) catch {
          _ => None
        }
        if waited is None {
          // Leader cancelled: keep the lookup alive while followers still wait.
          @async.protect_from_cancel(() => {
            while result.get() is None && !finished.get() && waiters() > 0 {
              wake.wait()
            }
          }) catch {
            _ => ()
          }
          if result.get() is None {
            abandoned.set(true)
            on_abandon()
            if lookup_task.get() is Some(task) {
              task.cancel()
            }
          }
          break
        }
      }
    })
  }) catch {
    _ => None
  }
  // An abandoned lookup that swallowed its cancellation and still produced a
  // value is discarded: its flight is already detached.
  if abandoned.get() {
    None
  } else {
    result.get()
  }
}

///|
let next_flight_id_counter : Ref[UInt64] = Ref::new(1UL)

///|
fn next_flight_id() -> UInt64 {
  next_flight_id_counter.modify(id => (id, id + 1UL))
}

///|
/// Capacity-bounded O(1) LRU + TTL async cache with leader-cancellation-safe
/// singleflight in-flight deduplication and optional positive/negative dynamic TTLs
/// (Effect v4 `Cache[K, V, E]`).
/// Uses an index-based intrusive LRU arena (zero GC reference cycles, zero memory retention).
pub struct Cache[K, V, E] {
  priv capacity : Int32
  priv ttl_ms : Int64
  priv time_to_live : ((@Concurrent.Exit[V, E], K) -> @Concurrent.Duration)?
  priv lookup : async (K) -> @Concurrent.Outcome[V, E]
  priv clock : @Concurrent.Clock?
  priv index_by_key : Map[K, Int32]
  priv slots : Array[CacheLruNode[K, V, E]?]
  priv free_slots : Array[Int32]
  priv mut head : Int32
  priv mut tail : Int32
  priv in_flight : Map[K, InFlightEntry[V, E]]
  priv mut hits : Int64
  priv mut misses : Int64
  priv mut evictions : Int64
}

///|
/// Create a new `Cache[K, V, E]` bounded to `capacity` entries (`>= 1`) with async
/// miss loader `lookup` (Effect `Cache.make`). Every lookup result, success or
/// failure, is cached for `ttl_ms` milliseconds, or until evicted when `ttl_ms` is
/// omitted; `ttl_ms <= 0` caches nothing (Effect's zero `timeToLive`).
#alias(make)
pub fn[K : Eq + Hash, V, E] Cache::new(
  capacity~ : Int32,
  lookup~ : async (K) -> @Concurrent.Outcome[V, E],
  ttl_ms? : Int64,
  clock~ : @Concurrent.Clock? = None,
) -> Cache[K, V, E] {
  let cap = if capacity < 1 { 1 } else { capacity }
  let ttl = match ttl_ms {
    None => @Concurrent.Duration::infinity()
    Some(ms) => @Concurrent.Duration::millis(ms)
  }
  {
    capacity: cap,
    ttl_ms: 0L,
    time_to_live: Some((_, _) => ttl),
    lookup,
    clock,
    index_by_key: Map([]),
    slots: [],
    free_slots: [],
    head: -1,
    tail: -1,
    in_flight: Map([]),
    hits: 0L,
    misses: 0L,
    evictions: 0L,
  }
}

///|
/// Create a new `Cache[K, V, E]` with dynamic per-exit, per-key `time_to_live` policy
/// supporting both positive caching (`ExitSuccess`) and negative caching (`ExitFailure`).
/// When `time_to_live(exit, key)` returns `Duration::zero()`, the entry is NOT cached.
pub fn[K : Eq + Hash, V, E] Cache::make_with(
  capacity~ : Int32,
  lookup~ : async (K) -> @Concurrent.Outcome[V, E],
  time_to_live~ : (@Concurrent.Exit[V, E], K) -> @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
) -> Cache[K, V, E] {
  let cap = if capacity < 1 { 1 } else { capacity }
  {
    capacity: cap,
    ttl_ms: 0L,
    time_to_live: Some(time_to_live),
    lookup,
    clock,
    index_by_key: Map([]),
    slots: [],
    free_slots: [],
    head: -1,
    tail: -1,
    in_flight: Map([]),
    hits: 0L,
    misses: 0L,
    evictions: 0L,
  }
}

///|
fn[K, V, E] Cache::now_ms(self : Cache[K, V, E]) -> Int64 {
  match self.clock {
    Some(c) => c.now_ms()
    None => @async.now()
  }
}

///|
fn[K, V, E] Cache::compute_ttl_decision(
  self : Cache[K, V, E],
  exit : @Concurrent.Exit[V, E],
  key : K,
) -> CacheTtlDecision {
  // Never retain interrupted lookups even when time_to_live > 0.
  if exit.has_interrupts() {
    return DoNotCache
  }
  match self.time_to_live {
    Some(ttl_fn) => {
      let dur = ttl_fn(exit, key)
      match dur.to_nanos() {
        None => CacheForever
        Some(ns) =>
          if ns <= 0L {
            DoNotCache
          } else {
            let ms = (ns - 1L) / 1_000_000L + 1L
            CacheUntil(self.now_ms() + ms)
          }
      }
    }
    None =>
      if !exit.is_success() {
        DoNotCache
      } else if self.ttl_ms <= 0L {
        CacheForever
      } else {
        CacheUntil(self.now_ms() + self.ttl_ms)
      }
  }
}

///|
fn[K, V, E] Cache::is_expired(
  self : Cache[K, V, E],
  expires_at : Int64?,
  now : Int64,
) -> Bool {
  ignore(self)
  match expires_at {
    Some(exp) => now >= exp
    None => false
  }
}

///|
fn[K, V, E] Cache::unlink_slot(self : Cache[K, V, E], idx : Int32) -> Unit {
  match self.slots[idx] {
    None => ()
    Some(node) => {
      let prev = node.prev
      let next = node.next
      if prev >= 0 {
        if self.slots[prev] is Some(p) {
          p.next = next
        }
      } else {
        self.head = next
      }
      if next >= 0 {
        if self.slots[next] is Some(n) {
          n.prev = prev
        }
      } else {
        self.tail = prev
      }
      node.prev = -1
      node.next = -1
    }
  }
}

///|
fn[K, V, E] Cache::push_head_slot(self : Cache[K, V, E], idx : Int32) -> Unit {
  match self.slots[idx] {
    None => ()
    Some(node) => {
      node.prev = -1
      node.next = self.head
      if self.head >= 0 {
        if self.slots[self.head] is Some(h) {
          h.prev = idx
        }
      } else {
        self.tail = idx
      }
      self.head = idx
    }
  }
}

///|
fn[K, V, E] Cache::move_to_head(self : Cache[K, V, E], idx : Int32) -> Unit {
  if self.head == idx {
    return
  }
  self.unlink_slot(idx)
  self.push_head_slot(idx)
}

///|
fn[K : Eq + Hash, V, E] Cache::remove_slot(
  self : Cache[K, V, E],
  idx : Int32,
) -> Unit {
  guard self.slots[idx] is Some(node) else { return }
  if node.state is Pending(fid) {
    if self.in_flight.get(node.key) is Some(flight) && flight.id == fid {
      flight.invalidated = true
      ignore(self.in_flight.remove(node.key))
    }
  }
  self.unlink_slot(idx)
  ignore(self.index_by_key.remove(node.key))
  self.slots[idx] = None
  self.free_slots.push(idx)
}

///|
fn[K : Eq + Hash, V, E] Cache::put_pending_slot(
  self : Cache[K, V, E],
  key : K,
  flight_id : UInt64,
) -> Unit {
  if self.index_by_key.length() >= self.capacity {
    self.prune_expired()
  }
  while self.index_by_key.length() >= self.capacity && self.tail >= 0 {
    self.remove_slot(self.tail)
    self.evictions = self.evictions + 1L
  }
  let node : CacheLruNode[K, V, E] = {
    key,
    state: Pending(flight_id),
    expires_at: None,
    prev: -1,
    next: -1,
  }
  let idx = self.alloc_slot(node)
  self.index_by_key[key] = idx
  self.push_head_slot(idx)
}

///|
fn[K : Eq + Hash, V, E] Cache::remove_pending_slot_if_match(
  self : Cache[K, V, E],
  key : K,
  flight_id : UInt64,
) -> Unit {
  if self.index_by_key.get(key) is Some(idx) &&
    self.slots[idx] is Some(node) &&
    node.state is Pending(fid) &&
    fid == flight_id {
    self.remove_slot(idx)
  }
}

///|
fn[K, V, E] Cache::alloc_slot(
  self : Cache[K, V, E],
  node : CacheLruNode[K, V, E],
) -> Int32 {
  match self.free_slots.pop() {
    Some(idx) => {
      self.slots[idx] = Some(node)
      idx
    }
    None => {
      let idx = self.slots.length()
      self.slots.push(Some(node))
      idx
    }
  }
}

///|
fn[K : Eq + Hash, V, E] Cache::prune_expired(self : Cache[K, V, E]) -> Unit {
  if self.ttl_ms <= 0L && self.time_to_live is None {
    return
  }
  let now = self.now_ms()
  let expired_idxs : Array[Int32] = []
  let mut cur = self.tail
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let prev = node.prev
        if self.is_expired(node.expires_at, now) {
          expired_idxs.push(cur)
        }
        cur = prev
      }
      None => break
    }
  }
  for idx in expired_idxs {
    self.remove_slot(idx)
  }
}

///|
fn[K : Eq + Hash, V, E] Cache::put_exit_lru(
  self : Cache[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
) -> Unit {
  let exp = match self.compute_ttl_decision(exit, key) {
    DoNotCache => return
    CacheForever => None
    CacheUntil(ts) => Some(ts)
  }
  match self.index_by_key.get(key) {
    Some(idx) =>
      if self.slots[idx] is Some(node) {
        if node.state is Pending(fid) {
          if self.in_flight.get(key) is Some(flight) && flight.id == fid {
            flight.invalidated = true
            ignore(self.in_flight.remove(key))
          }
        }
        node.state = Ready(exit)
        node.expires_at = exp
      }
    None => {
      if self.index_by_key.length() >= self.capacity {
        self.prune_expired()
      }
      while self.index_by_key.length() >= self.capacity && self.tail >= 0 {
        self.remove_slot(self.tail)
        self.evictions = self.evictions + 1L
      }
      let node : CacheLruNode[K, V, E] = {
        key,
        state: Ready(exit),
        expires_at: exp,
        prev: -1,
        next: -1,
      }
      let idx = self.alloc_slot(node)
      self.index_by_key[key] = idx
      self.push_head_slot(idx)
    }
  }
}

///|
fn[K : Eq + Hash, V, E] Cache::remove_in_flight_if_match(
  self : Cache[K, V, E],
  key : K,
  flight_id : UInt64,
) -> Unit {
  if self.in_flight.get(key) is Some(entry) && entry.id == flight_id {
    ignore(self.in_flight.remove(key))
  }
}

///|
/// Store `value` directly under `key`, updating recency and TTL and evicting the
/// least-recently-used entry if at capacity.
pub fn[K : Eq + Hash, V, E] Cache::set(
  self : Cache[K, V, E],
  key : K,
  value : V,
) -> Unit {
  self.put_exit_lru(key, @Concurrent.Exit::succeed(value))
}

///|
/// Store an `@Concurrent.Exit[V, E]` (success, typed failure, or defect) directly under
/// `key`. Interrupted exits are never cached. When `cache_failures` is `true` and no
/// custom `time_to_live` policy is configured, failures/defects are cached using `ttl_ms`.
pub fn[K : Eq + Hash, V, E] Cache::set_exit(
  self : Cache[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
  cache_failures~ : Bool = false,
) -> Unit {
  if exit.has_interrupts() {
    return
  }
  if exit.is_success() || self.time_to_live is Some(_) || !cache_failures {
    self.put_exit_lru(key, exit)
    return
  }
  let exp : Int64? = if self.ttl_ms <= 0L {
    None
  } else {
    Some(self.now_ms() + self.ttl_ms)
  }
  match self.index_by_key.get(key) {
    Some(idx) =>
      if self.slots[idx] is Some(node) {
        if node.state is Pending(fid) {
          if self.in_flight.get(key) is Some(flight) && flight.id == fid {
            flight.invalidated = true
            ignore(self.in_flight.remove(key))
          }
        }
        node.state = Ready(exit)
        node.expires_at = exp
      }
    None => {
      if self.index_by_key.length() >= self.capacity {
        self.prune_expired()
      }
      while self.index_by_key.length() >= self.capacity && self.tail >= 0 {
        self.remove_slot(self.tail)
        self.evictions = self.evictions + 1L
      }
      let node : CacheLruNode[K, V, E] = {
        key,
        state: Ready(exit),
        expires_at: exp,
        prev: -1,
        next: -1,
      }
      let idx = self.alloc_slot(node)
      self.index_by_key[key] = idx
      self.push_head_slot(idx)
    }
  }
}

///|
/// Cache hit check for `key` returning the full cached `@Concurrent.Exit[V, E]`
/// (including negatively cached failures/defects) or awaiting an active in-flight lookup.
pub async fn[K : Eq + Hash, V, E] Cache::get_exit_option(
  self : Cache[K, V, E],
  key : K,
) -> @Concurrent.Exit[V, E]? noraise {
  if @async.is_being_cancelled() {
    return None
  }
  match self.index_by_key.get(key) {
    None => ()
    Some(idx) =>
      match self.slots[idx] {
        None => ()
        Some(node) =>
          match node.state {
            Pending(_) => ()
            Ready(exit) =>
              if self.is_expired(node.expires_at, self.now_ms()) {
                self.remove_slot(idx)
              } else {
                self.move_to_head(idx)
                self.hits = self.hits + 1L
                return Some(exit)
              }
          }
      }
  }
  match self.in_flight.get(key) {
    Some(flight) => Some(flight.join())
    None => None
  }
}

///|
/// Look up `key` without triggering a lookup (Effect `Cache.getOption`): respects
/// TTL, updates LRU recency and awaits an in-flight lookup for `key`. A cached
/// failure is returned as that failure (as Effect's `getOption` fails with it);
/// a miss or expired entry gives `Success(None)`.
pub async fn[K : Eq + Hash, V, E] Cache::get_option(
  self : Cache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V?, E] noraise {
  match self.get_exit_option(key) {
    None => Success(None)
    Some(exit) => exit.to_outcome().map(v => Some(v))
  }
}

///|
/// Cache hit check for `key` (Effect `Cache.getSuccess`): respects TTL and updates
/// LRU recency without triggering or awaiting a lookup. Returns `Some(value)` for a
/// live successful entry and `None` for a miss, an expired entry, a cached failure
/// or a lookup still in flight (Effect polls the lookup and gets `None` while it
/// runs).
pub fn[K : Eq + Hash, V, E] Cache::get_success(
  self : Cache[K, V, E],
  key : K,
) -> V? {
  guard self.index_by_key.get(key) is Some(idx) && self.slots[idx] is Some(node) else {
    return None
  }
  match node.state {
    Pending(_) => None
    Ready(exit) => {
      if self.is_expired(node.expires_at, self.now_ms()) {
        self.remove_slot(idx)
        return None
      }
      match exit {
        ExitSuccess(v) => {
          self.move_to_head(idx)
          self.hits = self.hits + 1L
          Some(v)
        }
        ExitFailure(_) => None
      }
    }
  }
}

///|
/// Return `true` if `key` is cached and not expired, or its lookup is still
/// running (Effect `Cache.has` counts pending entries).
#alias(has)
pub fn[K : Eq + Hash, V, E] Cache::contains(
  self : Cache[K, V, E],
  key : K,
) -> Bool {
  match self.index_by_key.get(key) {
    None => self.in_flight.get(key) is Some(_)
    Some(idx) =>
      match self.slots[idx] {
        None => false
        Some(node) =>
          match node.state {
            Pending(_) => true
            Ready(_) =>
              if self.is_expired(node.expires_at, self.now_ms()) {
                self.remove_slot(idx)
                false
              } else {
                true
              }
          }
      }
  }
}

///|
/// Return all non-expired keys currently in this cache: like Effect, keys whose
/// lookup is still running come first, then cached keys in MRU-to-LRU order.
pub fn[K : Eq + Hash, V, E] Cache::keys(self : Cache[K, V, E]) -> Array[K] {
  let now = self.now_ms()
  let out : Array[K] = []
  let expired : Array[Int32] = []
  let mut cur = self.head
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let next = node.next
        match node.state {
          Pending(_) => out.push(node.key)
          Ready(_) =>
            if self.is_expired(node.expires_at, now) {
              expired.push(cur)
            } else {
              out.push(node.key)
            }
        }
        cur = next
      }
      None => break
    }
  }
  for idx in expired {
    self.remove_slot(idx)
  }
  out
}

///|
/// Return all non-expired succeeded values currently in this cache (in MRU-to-LRU order).
pub fn[K : Eq + Hash, V, E] Cache::values(self : Cache[K, V, E]) -> Array[V] {
  let now = self.now_ms()
  let out : Array[V] = []
  let expired : Array[Int32] = []
  let mut cur = self.head
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let next = node.next
        match node.state {
          Pending(_) => ()
          Ready(exit) =>
            if self.is_expired(node.expires_at, now) {
              expired.push(cur)
            } else if exit is ExitSuccess(v) {
              out.push(v)
            }
        }
        cur = next
      }
      None => break
    }
  }
  for idx in expired {
    self.remove_slot(idx)
  }
  out
}

///|
/// Return all non-expired `(key, value)` pairs currently in this cache (in MRU-to-LRU order).
pub fn[K : Eq + Hash, V, E] Cache::entries(
  self : Cache[K, V, E],
) -> Array[(K, V)] {
  let now = self.now_ms()
  let out : Array[(K, V)] = []
  let expired : Array[Int32] = []
  let mut cur = self.head
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let next = node.next
        match node.state {
          Pending(_) => ()
          Ready(exit) =>
            if self.is_expired(node.expires_at, now) {
              expired.push(cur)
            } else if exit is ExitSuccess(v) {
              out.push((node.key, v))
            }
        }
        cur = next
      }
      None => break
    }
  }
  for idx in expired {
    self.remove_slot(idx)
  }
  out
}

///|
/// Return the number of entries currently stored in this cache (Effect
/// `Cache.size`): like Effect, a key whose lookup is still running counts, and
/// an expired entry is counted until an access (`get`, `contains`, `keys`,
/// ...) notices its expiry and removes it.
pub fn[K : Eq + Hash, V, E] Cache::size(self : Cache[K, V, E]) -> Int32 {
  let mut n = self.index_by_key.length()
  self.in_flight.each((k, _) => if self.index_by_key.get(k) is None { n += 1 })
  n
}

///|
/// Invalidate `key` from the cache (and detach any active in-flight lookup so its
/// result is not written back, while still allowing existing waiters to settle).
/// Returns `true` if a cached entry was removed.
pub fn[K : Eq + Hash, V, E] Cache::invalidate(
  self : Cache[K, V, E],
  key : K,
) -> Bool {
  if self.in_flight.get(key) is Some(flight) {
    flight.invalidated = true
    ignore(self.in_flight.remove(key))
  }
  match self.index_by_key.get(key) {
    Some(idx) => {
      let was_ready = match self.slots[idx] {
        Some(node) => node.state is Ready(_)
        None => false
      }
      self.remove_slot(idx)
      was_ready
    }
    None => false
  }
}

///|
/// Remove the entry for `key` when it holds a successful value satisfying
/// `predicate` (Effect `Cache.invalidateWhen`); an in-flight lookup is awaited
/// first. Returns `true` when the entry was removed; a miss, an expired entry,
/// a cached failure or a value failing `predicate` give `false`.
pub async fn[K : Eq + Hash, V, E] Cache::invalidate_when(
  self : Cache[K, V, E],
  key : K,
  predicate : (V) -> Bool,
) -> Bool noraise {
  if self.in_flight.get(key) is Some(flight) {
    ignore(flight.join())
  }
  guard self.index_by_key.get(key) is Some(idx) && self.slots[idx] is Some(node) else {
    return false
  }
  guard node.state is Ready(exit) else { return false }
  if self.is_expired(node.expires_at, self.now_ms()) {
    self.remove_slot(idx)
    return false
  }
  guard exit is ExitSuccess(v) && predicate(v) else { return false }
  self.invalidate(key)
}

///|
/// Remove all cached entries whose key satisfies `predicate`, detaching any matching
/// active in-flight lookups so their results are not written back.
/// Returns the number of cached entries removed.
pub fn[K : Eq + Hash, V, E] Cache::invalidate_keys_when(
  self : Cache[K, V, E],
  predicate : (K) -> Bool,
) -> Int32 {
  let inflight_keys : Array[K] = []
  self.in_flight.each((k, _flight) => if predicate(k) { inflight_keys.push(k) })
  for k in inflight_keys {
    if self.in_flight.get(k) is Some(flight) {
      flight.invalidated = true
      ignore(self.in_flight.remove(k))
    }
  }
  let to_remove : Array[Int32] = []
  let mut ready_removed = 0
  let mut cur = self.head
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let next = node.next
        if predicate(node.key) {
          if node.state is Ready(_) {
            ready_removed = ready_removed + 1
          }
          to_remove.push(cur)
        }
        cur = next
      }
      None => break
    }
  }
  for idx in to_remove {
    self.remove_slot(idx)
  }
  ready_removed
}

///|
/// Clear all cached entries and detach all active in-flight lookups so their
/// stale results are not cached upon completion (while still letting awaiting fibers settle safely).
pub fn[K, V, E] Cache::invalidate_all(self : Cache[K, V, E]) -> Unit {
  self.in_flight.each((_k, flight) => flight.invalidated = true)
  self.in_flight.clear()
  self.index_by_key.clear()
  self.slots.clear()
  self.free_slots.clear()
  self.head = -1
  self.tail = -1
}

///|
/// Return a `CacheStats` snapshot of hits, misses, live size, in-flight lookups, and evictions.
pub fn[K, V, E] Cache::stats(self : Cache[K, V, E]) -> CacheStats {
  let mut ready = 0
  for slot in self.slots {
    if slot is Some(node) && node.state is Ready(_) {
      ready = ready + 1
    }
  }
  {
    hits: self.hits,
    misses: self.misses,
    size: ready,
    in_flight: self.in_flight.length(),
    evictions: self.evictions,
  }
}

///|
/// Look up `key`, returning `CacheEither::Hit(v)` on cache hit or `CacheEither::Miss(v)`
/// when computed via the miss loader (deduplicating concurrent callers via singleflight).
/// Cancelling the leader while followers wait keeps the shared lookup running for them
/// (a guaranteed `defer` settlement never strands or hangs follower fibers); cancelling
/// it when no follower waits interrupts the lookup promptly (Effect `Cache.get`).
pub async fn[K : Eq + Hash, V, E] Cache::get_either(
  self : Cache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[CacheEither[V], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("cache get cancelled"),
    )
  }
  // 1. Check LRU cache for a live hit (positive OR negatively cached).
  match self.index_by_key.get(key) {
    Some(idx) =>
      match self.slots[idx] {
        Some(node) =>
          match node.state {
            Pending(_) => ()
            Ready(exit) =>
              if self.is_expired(node.expires_at, self.now_ms()) {
                self.remove_slot(idx)
              } else {
                self.move_to_head(idx)
                self.hits = self.hits + 1L
                return exit.to_outcome().map(v => CacheEither::Hit(v))
              }
          }
        None => ()
      }
    None => ()
  }
  // 2. Join an already-running in-flight singleflight lookup if present.
  match self.in_flight.get(key) {
    Some(flight) => {
      self.misses = self.misses + 1L
      let exit = flight.join()
      return exit.to_outcome().map(v => CacheEither::Miss(v))
    }
    None => ()
  }
  // 3. Become the singleflight leader for `key`.
  self.misses = self.misses + 1L
  let flight_id = next_flight_id()
  let flight : InFlightEntry[V, E] = InFlightEntry::new(flight_id)
  self.in_flight[key] = flight
  self.put_pending_slot(key, flight_id)
  let mut settled = false
  defer (if !settled {
    settled = true
    self.remove_in_flight_if_match(key, flight_id)
    self.remove_pending_slot_if_match(key, flight_id)
    ignore(
      flight.deferred.complete(
        ExitFailure(
          @Concurrent.Cause::interrupt(
            UserRequested("cache singleflight leader aborted"),
          ),
        ),
      ),
    )
  })
  // Cancelling the leader while followers await `flight` keeps the lookup running
  // for them; cancelling it when nobody else waits interrupts the lookup (Effect
  // `Cache.get`), so a `with_timeout` around `get` is honoured promptly.
  let res : @Concurrent.Outcome[V, E] = match
    run_shared_lookup(
      flight.wake,
      () => flight.waiters,
      () => (self.lookup)(key),
      "Cache::get_either",
      () => {
        settled = true
        self.remove_in_flight_if_match(key, flight_id)
        self.remove_pending_slot_if_match(key, flight_id)
        ignore(
          flight.deferred.complete(
            ExitFailure(
              @Concurrent.Cause::interrupt(
                UserRequested("cache singleflight leader aborted"),
              ),
            ),
          ),
        )
      },
    ) {
    Some(res) => res
    None =>
      return @Concurrent.Outcome::Interrupted(
        UserRequested("cache get cancelled"),
      )
  }
  self.remove_in_flight_if_match(key, flight_id)
  let exit = @Concurrent.Exit::from_outcome(res)
  if !flight.invalidated {
    if self.index_by_key.get(key) is Some(idx) &&
      self.slots[idx] is Some(node) &&
      node.state is Pending(fid) &&
      fid == flight_id {
      match self.compute_ttl_decision(exit, key) {
        DoNotCache => self.remove_slot(idx)
        CacheForever => {
          node.state = Ready(exit)
          node.expires_at = None
        }
        CacheUntil(ts) => {
          node.state = Ready(exit)
          node.expires_at = Some(ts)
        }
      }
    }
  } else {
    self.remove_pending_slot_if_match(key, flight_id)
  }
  settled = true
  ignore(flight.deferred.complete(exit))
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("cache get cancelled"),
    )
  }
  res.map(v => CacheEither::Miss(v))
}

///|
/// Look up `key`, serving from LRU cache if fresh or computing via singleflight lookup on miss.
pub async fn[K : Eq + Hash, V, E] Cache::get(
  self : Cache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V, E] noraise {
  self
  .get_either(key)
  .map(e => {
    match e {
      Hit(v) | Miss(v) => v
    }
  })
}

///|
/// Force a fresh lookup for `key` (Effect `Cache.refresh`).
///
/// - Missing key: same as `get` — the pending entry is visible so a concurrent
///   `get` joins the singleflight (Effect puts the refresh entry in the map).
/// - Existing key (cached or in-flight): runs an independent lookup and, on a
///   non-interrupted completion, always writes the result back — even when
///   `invalidate` / `invalidate_all` ran during the refresh (Effect keeps the
///   `existing` flag from the start of refresh and still `set`s on success).
pub async fn[K : Eq + Hash, V, E] Cache::refresh(
  self : Cache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("cache refresh cancelled"),
    )
  }
  let existing = self.index_by_key.get(key) is Some(_) ||
    self.in_flight.get(key) is Some(_)
  if !existing {
    return self.get(key)
  }
  // Existing: independent lookup. Cancelling the caller interrupts it; a
  // concurrent get still reads the old / pending entry until we write back.
  let res : @Concurrent.Outcome[V, E] = match
    run_shared_lookup(
      @cond_var.Cond(),
      () => 0,
      () => (self.lookup)(key),
      "Cache::refresh",
      () => (),
    ) {
    Some(res) => res
    None =>
      return @Concurrent.Outcome::Interrupted(
        UserRequested("cache refresh cancelled"),
      )
  }
  if !res.is_interrupted() {
    let exit = @Concurrent.Exit::from_outcome(res)
    self.put_exit_lru(key, exit)
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("cache refresh cancelled"),
    )
  }
  res
}
