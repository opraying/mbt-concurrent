/// - **Overlay**: raii-async — Cancellation-safe async reference-counted resources (`AsyncRcRef`, singleflight `AsyncRcMap`, `ScopedRef`, and `Supervisor`).

///|
async fn close_scope_protected(
  scope : AsyncScope,
  exit : @Concurrent.ExitStatus,
  cleanup_timeout_ms : Int32,
) -> Array[@Concurrent.CleanupFailure] noraise + nocancel {
  @async.protect_from_cancel(() => {
    scope.close_sequential(exit, cleanup_timeout_ms)
  }) catch {
    err =>
      [
        {
          resource: "AsyncScope",
          message: "protected scope close raised: \{@debug.to_string(err)}",
          timed_out: false,
        },
      ]
  }
}

///|
fn cleanup_failures_to_result(
  cfs : Array[@Concurrent.CleanupFailure],
) -> Result[Unit, String] {
  if cfs.is_empty() {
    Ok(())
  } else {
    let sb = StringBuilder()
    for i in 0..<cfs.length() {
      if i > 0 {
        sb.write_string("; ")
      }
      sb.write_string(cfs[i].message)
    }
    Err(sb.to_string())
  }
}

///|
/// Track whether `group` can still accept the idle-eviction timers spawned on behalf of an
/// `AsyncRcRef` / `AsyncRcMap`. Spawning into a task group that has terminated aborts the
/// process, and eviction timers are spawned implicitly (from a borrower scope's release
/// finalizer or from `touch`), possibly long after the group ended. A `no_wait` sentinel
/// parks in the group and flips the flag when the group cancels it on termination.
fn eviction_group_liveness(
  group : @async.TaskGroup?,
  enabled : Bool,
) -> Ref[Bool] {
  let alive : Ref[Bool] = { val: false, }
  if group is Some(g) && enabled {
    alive.val = true
    g.spawn_bg(no_wait=true, allow_failure=true, () => {
      defer {
        alive.val = false
      }
      @cond_var.Cond().wait()
    })
  }
  alive
}

///|
priv struct RcSlot[A, E] {
  generation : UInt64
  deferred : Deferred[A, E]
  owner_scope : AsyncScope
  mut ready_value : A?
  mut ref_count : Int32
  mut idle_since_ms : Int64?
  mut idle_seq : UInt64
  mut idle_timer : @async.Task[Unit]?
  mut invalidated : Bool
  mut closed : Bool
}

///|
fn[A, E] cancel_slot_idle_timer(slot : RcSlot[A, E]) -> Unit {
  match slot.idle_timer {
    Some(t) => {
      t.cancel()
      slot.idle_timer = None
    }
    None => ()
  }
}

///|
/// Cancellation-safe, reference-counted shared async resource (Effect v4 `RcRef`).
/// Lazily acquires the resource once across concurrent callers (singleflight), binds each
/// borrower's lifetime to its `AsyncScope`, and releases when the last reference closes
/// (or after `idle_ttl_ms` expires, proactively when `group` is supplied).
pub struct AsyncRcRef[A, E] {
  priv acquire : async (AsyncScope) -> @Concurrent.Outcome[A, E]
  priv idle_ttl_ms : Int64
  priv clock : AsyncClock
  priv cleanup_timeout_ms : Int32
  priv group : @async.TaskGroup?
  priv group_alive : Ref[Bool]
  priv mut closed : Bool
  priv mut next_gen : UInt64
  priv mut slot : RcSlot[A, E]?
}

///|
/// Canonical Effect-v4 alias for `AsyncRcRef[A, E]`.
pub type RcRef[A, E] = AsyncRcRef[A, E]

///|
/// Create an `AsyncRcRef[A, E]` from an async `(acquire, release)` pair.
#alias(make)
pub fn[A, E] AsyncRcRef::new(
  acquire : async () -> @Concurrent.Outcome[A, E],
  release : async (A) -> Result[Unit, String],
  idle_ttl_ms~ : Int64 = 0L,
  clock~ : AsyncClock = AsyncClock::live(),
  cleanup_timeout_ms~ : Int32 = 5000,
  group? : @async.TaskGroup,
  scope? : AsyncScope,
) -> AsyncRcRef[A, E] {
  AsyncRcRef::from_scoped(
    inner_scope => {
      inner_scope.acquire_release(
        "AsyncRcRef",
        acquire,
        (v, _exit) => release(v),
        cleanup_timeout_ms~,
      )
    },
    idle_ttl_ms~,
    clock~,
    cleanup_timeout_ms~,
    group?,
    scope?,
  )
}

///|
/// Create an `AsyncRcRef[A, E]` whose acquisition registers finalizers directly into
/// a managed `AsyncScope`.
pub fn[A, E] AsyncRcRef::from_scoped(
  acquire : async (AsyncScope) -> @Concurrent.Outcome[A, E],
  idle_ttl_ms~ : Int64 = 0L,
  clock~ : AsyncClock = AsyncClock::live(),
  cleanup_timeout_ms~ : Int32 = 5000,
  group? : @async.TaskGroup,
  scope? : AsyncScope,
) -> AsyncRcRef[A, E] {
  let ttl = if idle_ttl_ms < 0L { 0L } else { idle_ttl_ms }
  let r : AsyncRcRef[A, E] = {
    acquire,
    idle_ttl_ms: ttl,
    clock,
    cleanup_timeout_ms,
    group,
    group_alive: eviction_group_liveness(group, ttl > 0L),
    closed: false,
    next_gen: 1UL,
    slot: None,
  }
  if scope is Some(owner) {
    if owner.is_closed() {
      r.closed = true
    } else {
      ignore(
        owner.add_finalizer("AsyncRcRef::owner", _exit => {
          r.closed = true
          match r.slot {
            Some(s) => {
              cancel_slot_idle_timer(s)
              s.invalidated = true
              r.slot = None
              if !s.closed {
                s.closed = true
                return cleanup_failures_to_result(
                  close_scope_protected(
                    s.owner_scope,
                    Succeeded,
                    r.cleanup_timeout_ms,
                  ),
                )
              }
            }
            None => ()
          }
          Ok(())
        }),
      )
    }
  }
  r
}

///|
/// Return the active reference count of the current generation (`0` if unacquired or idle).
pub fn[A, E] AsyncRcRef::ref_count(self : AsyncRcRef[A, E]) -> Int32 {
  match self.slot {
    Some(s) => if s.closed { 0 } else { s.ref_count }
    None => 0
  }
}

///|
/// Return `true` if a live (acquired or acquiring) resource generation currently exists.
pub fn[A, E] AsyncRcRef::is_acquired(self : AsyncRcRef[A, E]) -> Bool {
  match self.slot {
    Some(s) => !s.closed
    None => false
  }
}

///|
fn[A, E] AsyncRcRef::schedule_idle_eviction(
  self : AsyncRcRef[A, E],
  slot : RcSlot[A, E],
) -> Unit {
  cancel_slot_idle_timer(slot)
  if self.idle_ttl_ms <= 0L || self.closed {
    return
  }
  match self.group {
    // Once the group has terminated the idle generation is no longer evicted
    // proactively; it is released lazily (`evict_expired`, next acquisition) or when
    // the owner scope closes.
    Some(_) if !self.group_alive.val => ()
    Some(g) => {
      let ttl_ms = self.idle_ttl_ms
      let timer = g.spawn(no_wait=true, allow_failure=true, () => {
        if self.clock.sleep_ms(ttl_ms) {
          if !slot.closed && slot.ref_count == 0 && !slot.invalidated {
            match slot.idle_since_ms {
              Some(since) =>
                if self.clock.now_ms() - since >= ttl_ms {
                  match self.slot {
                    Some(cur) =>
                      if cur.generation == slot.generation {
                        self.slot = None
                      }
                    None => ()
                  }
                  slot.idle_timer = None
                  slot.closed = true
                  ignore(
                    close_scope_protected(
                      slot.owner_scope,
                      Succeeded,
                      self.cleanup_timeout_ms,
                    ),
                  )
                }
              None => ()
            }
          }
        }
      })
      slot.idle_timer = Some(timer)
    }
    None => ()
  }
}

///|
async fn[A, E] AsyncRcRef::release_slot(
  self : AsyncRcRef[A, E],
  slot : RcSlot[A, E],
) -> Array[@Concurrent.CleanupFailure] noraise {
  if slot.ref_count > 0 {
    slot.ref_count = slot.ref_count - 1
  }
  if slot.ref_count == 0 && !slot.closed {
    if slot.ready_value is Some(_) {
      if self.closed || slot.invalidated || self.idle_ttl_ms == 0L {
        cancel_slot_idle_timer(slot)
        match self.slot {
          Some(cur) => if cur.generation == slot.generation { self.slot = None }
          None => ()
        }
        slot.closed = true
        return close_scope_protected(
          slot.owner_scope,
          Succeeded,
          self.cleanup_timeout_ms,
        )
      } else {
        slot.idle_since_ms = Some(self.clock.now_ms())
        self.schedule_idle_eviction(slot)
      }
    }
  }
  []
}

///|
/// Evict and close the cached resource if it is currently idle and its `idle_ttl_ms`
/// has elapsed. Returns `true` if a resource was evicted.
pub async fn[A, E] AsyncRcRef::evict_expired(
  self : AsyncRcRef[A, E],
) -> Bool noraise {
  match self.slot {
    Some(slot) =>
      if !slot.closed && slot.ref_count == 0 && slot.ready_value is Some(_) {
        match slot.idle_since_ms {
          Some(since) =>
            if self.clock.now_ms() - since >= self.idle_ttl_ms {
              cancel_slot_idle_timer(slot)
              self.slot = None
              slot.closed = true
              ignore(
                close_scope_protected(
                  slot.owner_scope,
                  Succeeded,
                  self.cleanup_timeout_ms,
                ),
              )
              return true
            }
          None => ()
        }
      }
    None => ()
  }
  false
}

///|
/// Invalidate the current cached resource so the next `get_scoped` acquires a fresh one.
/// If no callers currently hold a reference, closes the resource immediately; otherwise
/// closes it automatically when the last active borrower releases.
pub async fn[A, E] AsyncRcRef::invalidate(
  self : AsyncRcRef[A, E],
) -> Unit noraise {
  match self.slot {
    Some(slot) => {
      cancel_slot_idle_timer(slot)
      slot.invalidated = true
      self.slot = None
      if slot.ref_count == 0 && slot.ready_value is Some(_) && !slot.closed {
        slot.closed = true
        @async.protect_from_cancel(() => {
          ignore(
            slot.owner_scope.close_sequential(
              Succeeded,
              self.cleanup_timeout_ms,
            ),
          )
        }) catch {
          _ => ()
        }
      }
    }
    None => ()
  }
}

///|
/// Borrow the currently cached (or in-flight acquiring) resource for `scope` if one
/// exists, returning `Success(None)` without triggering acquisition if unacquired,
/// expired, or when this `AsyncRcRef` has been closed (the same semantics as
/// `AsyncRcMap::get_option` and Effect `RcMap.getOption`; Effect's `RcRef` has no
/// `getOption`). Unlike `get_scoped`, a closed ref is therefore not `Interrupted`.
pub async fn[A, E] AsyncRcRef::get_option(
  self : AsyncRcRef[A, E],
  scope : AsyncScope,
) -> @Concurrent.Outcome[A?, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcRef::get_option cancelled before start"),
    )
  }
  if self.closed {
    return @Concurrent.Outcome::Success(None)
  }
  if scope.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot borrow AsyncRcRef: caller scope already closed",
      location: "AsyncRcRef::get_option",
    })
  }
  ignore(self.evict_expired())
  match self.slot {
    Some(slot) =>
      if !slot.invalidated && !slot.closed {
        cancel_slot_idle_timer(slot)
        match slot.ready_value {
          Some(v) => {
            slot.ref_count = slot.ref_count + 1
            slot.idle_since_ms = None
            match
              scope.add_finalizer("AsyncRcRef::release", _exit => {
                cleanup_failures_to_result(self.release_slot(slot))
              }) {
              Ok(_) => @Concurrent.Outcome::Success(Some(v))
              Err(msg) => {
                ignore(self.release_slot(slot))
                @Concurrent.Outcome::Defect({
                  message: msg,
                  location: "AsyncRcRef::get_option",
                })
              }
            }
          }
          None => {
            slot.ref_count = slot.ref_count + 1
            let exit = slot.deferred.wait()
            if !slot.deferred.is_done() || @async.is_being_cancelled() {
              ignore(self.release_slot(slot))
              return @Concurrent.Outcome::Interrupted(
                UserRequested("AsyncRcRef::get_option cancelled while waiting"),
              )
            }
            match exit {
              ExitSuccess(v) => {
                slot.idle_since_ms = None
                match
                  scope.add_finalizer("AsyncRcRef::release", _exit => {
                    cleanup_failures_to_result(self.release_slot(slot))
                  }) {
                  Ok(_) => @Concurrent.Outcome::Success(Some(v))
                  Err(msg) => {
                    ignore(self.release_slot(slot))
                    @Concurrent.Outcome::Defect({
                      message: msg,
                      location: "AsyncRcRef::get_option",
                    })
                  }
                }
              }
              ExitFailure(cause) => {
                ignore(self.release_slot(slot))
                @Concurrent.Outcome::from_cause(
                  cause,
                  location="AsyncRcRef::get_option",
                )
              }
            }
          }
        }
      } else {
        @Concurrent.Outcome::Success(None)
      }
    None => @Concurrent.Outcome::Success(None)
  }
}

///|
/// Borrow the shared resource for the lifetime of `scope` (Effect `RcRef.get`).
/// Acquires lazily on first use with singleflight deduplication across concurrent callers;
/// cancels cleanly if the caller is cancelled while awaiting acquisition without stranding
/// sibling borrowers.
#alias(get)
pub async fn[A, E] AsyncRcRef::get_scoped(
  self : AsyncRcRef[A, E],
  scope : AsyncScope,
) -> @Concurrent.Outcome[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcRef::get_scoped cancelled before start"),
    )
  }
  if self.closed {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcRef owner scope is closed"),
    )
  }
  if scope.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot borrow AsyncRcRef: caller scope already closed",
      location: "AsyncRcRef::get_scoped",
    })
  }
  ignore(self.evict_expired())
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcRef::get_scoped cancelled after evict"),
    )
  }
  if self.closed {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcRef owner scope closed during evict"),
    )
  }
  if scope.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot borrow AsyncRcRef: caller scope closed during evict",
      location: "AsyncRcRef::get_scoped",
    })
  }
  match self.slot {
    Some(slot) =>
      if !slot.invalidated && !slot.closed {
        cancel_slot_idle_timer(slot)
        match slot.ready_value {
          Some(v) => {
            slot.ref_count = slot.ref_count + 1
            slot.idle_since_ms = None
            match
              scope.add_finalizer("AsyncRcRef::release", _exit => {
                cleanup_failures_to_result(self.release_slot(slot))
              }) {
              Ok(_) => return @Concurrent.Outcome::Success(v)
              Err(msg) => {
                ignore(self.release_slot(slot))
                return @Concurrent.Outcome::Defect({
                  message: msg,
                  location: "AsyncRcRef::get_scoped",
                })
              }
            }
          }
          None => {
            // Singleflight follower: reserve a reference before suspending so the
            // resource cannot be closed between settlement and finalizer registration.
            slot.ref_count = slot.ref_count + 1
            let exit = slot.deferred.wait()
            if !slot.deferred.is_done() || @async.is_being_cancelled() {
              ignore(self.release_slot(slot))
              return @Concurrent.Outcome::Interrupted(
                UserRequested("AsyncRcRef::get_scoped cancelled while waiting"),
              )
            }
            match exit {
              ExitSuccess(v) => {
                slot.idle_since_ms = None
                match
                  scope.add_finalizer("AsyncRcRef::release", _exit => {
                    cleanup_failures_to_result(self.release_slot(slot))
                  }) {
                  Ok(_) => return @Concurrent.Outcome::Success(v)
                  Err(msg) => {
                    ignore(self.release_slot(slot))
                    return @Concurrent.Outcome::Defect({
                      message: msg,
                      location: "AsyncRcRef::get_scoped",
                    })
                  }
                }
              }
              ExitFailure(cause) => {
                ignore(self.release_slot(slot))
                return @Concurrent.Outcome::from_cause(
                  cause,
                  location="AsyncRcRef::get_scoped",
                )
              }
            }
          }
        }
      }
    None => ()
  }
  // Leader path: allocate a new generation and run acquire shielded from single-caller
  // cancellation so concurrent followers never hang or lose acquisition ownership.
  let gen = self.next_gen
  self.next_gen = gen + 1UL
  let slot : RcSlot[A, E] = {
    generation: gen,
    deferred: Deferred::new(),
    owner_scope: AsyncScope::new(clock=self.clock),
    ready_value: None,
    ref_count: 1,
    idle_since_ms: None,
    idle_seq: 0UL,
    idle_timer: None,
    invalidated: false,
    closed: false,
  }
  self.slot = Some(slot)
  let mut settled = false
  defer (if !settled {
    slot.closed = true
    match self.slot {
      Some(cur) => if cur.generation == slot.generation { self.slot = None }
      None => ()
    }
    ignore(
      close_scope_protected(
        slot.owner_scope,
        Interrupted(UserRequested("AsyncRcRef leader aborted abnormally")),
        self.cleanup_timeout_ms,
      ),
    )
    ignore(
      slot.deferred.interrupt(
        UserRequested("AsyncRcRef leader aborted abnormally"),
      ),
    )
    if slot.ref_count > 0 {
      slot.ref_count = slot.ref_count - 1
    }
  })
  let acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
    (self.acquire)(slot.owner_scope)
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "AsyncRcRef acquire raised: \{@debug.to_string(err)}",
        location: "AsyncRcRef::get_scoped",
      })
  }
  match acquired {
    Success(v) => {
      if self.closed {
        slot.closed = true
        match self.slot {
          Some(cur) => if cur.generation == slot.generation { self.slot = None }
          None => ()
        }
        let cfs = close_scope_protected(
          slot.owner_scope,
          Interrupted(UserRequested("AsyncRcRef closed during acquire")),
          self.cleanup_timeout_ms,
        )
        settled = true
        ignore(
          slot.deferred.interrupt(
            UserRequested("AsyncRcRef closed during acquire"),
          ),
        )
        if slot.ref_count > 0 {
          slot.ref_count = slot.ref_count - 1
        }
        return @Concurrent.Outcome::Interrupted(
          UserRequested("AsyncRcRef closed during acquire"),
        ).attach_cleanup_failures(cfs[:], location="AsyncRcRef::get_scoped")
      }
      slot.ready_value = Some(v)
      settled = true
      ignore(slot.deferred.succeed(v))
      if @async.is_being_cancelled() {
        ignore(self.release_slot(slot))
        return @Concurrent.Outcome::Interrupted(
          UserRequested("AsyncRcRef::get_scoped cancelled during acquire"),
        )
      }
      match
        scope.add_finalizer("AsyncRcRef::release", _exit => {
          cleanup_failures_to_result(self.release_slot(slot))
        }) {
        Ok(_) => @Concurrent.Outcome::Success(v)
        Err(msg) => {
          ignore(self.release_slot(slot))
          @Concurrent.Outcome::Defect({
            message: msg,
            location: "AsyncRcRef::get_scoped",
          })
        }
      }
    }
    other => {
      slot.closed = true
      match self.slot {
        Some(cur) => if cur.generation == slot.generation { self.slot = None }
        None => ()
      }
      let cfs = close_scope_protected(
        slot.owner_scope,
        other.exit_status(),
        self.cleanup_timeout_ms,
      )
      settled = true
      ignore(slot.deferred.complete(@Concurrent.Exit::from_outcome(other)))
      if slot.ref_count > 0 {
        slot.ref_count = slot.ref_count - 1
      }
      other.attach_cleanup_failures(cfs[:], location="AsyncRcRef::get_scoped")
    }
  }
}

///|
/// Cancellation-safe keyed async reference-counted resource map (Effect v4 `RcMap`).
/// Features per-key singleflight deduplication, reference counting, clock-driven idle TTL
/// expiration, invalidation, and zero-retention eviction.
pub struct AsyncRcMap[K, A, E] {
  priv entries : Map[K, RcSlot[A, E]]
  priv acquire : async (K, AsyncScope) -> @Concurrent.Outcome[A, E]
  priv idle_ttl_ms : Int64
  priv idle_ttl_fn : ((K) -> @Concurrent.Duration)?
  priv capacity : Int32?
  priv clock : AsyncClock
  priv cleanup_timeout_ms : Int32
  priv group : @async.TaskGroup?
  priv group_alive : Ref[Bool]
  priv mut closed : Bool
  priv mut next_gen : UInt64
  priv mut next_idle_seq : UInt64
}

///|
/// Canonical Effect-v4 alias for `AsyncRcMap[K, A, E]`.
pub type RcMap[K, A, E] = AsyncRcMap[K, A, E]

///|
/// Create a new `AsyncRcMap[K, A, E]` from an async `(acquire, release)` pair.
/// Supports optional per-key `idle_ttl_fn`, LRU idle `capacity` bounds, proactive
/// TTL eviction via `group`, and owner `scope` shutdown.
#alias(make)
pub fn[K : Eq + Hash, A, E] AsyncRcMap::new(
  acquire : async (K) -> @Concurrent.Outcome[A, E],
  release : async (K, A) -> Result[Unit, String],
  idle_ttl_ms~ : Int64 = 0L,
  idle_ttl_fn? : (K) -> @Concurrent.Duration,
  capacity? : Int32,
  clock~ : AsyncClock = AsyncClock::live(),
  cleanup_timeout_ms~ : Int32 = 5000,
  group? : @async.TaskGroup,
  scope? : AsyncScope,
) -> AsyncRcMap[K, A, E] {
  AsyncRcMap::from_scoped(
    (key, inner_scope) => {
      inner_scope.acquire_release(
        "AsyncRcMap",
        () => acquire(key),
        (v, _exit) => release(key, v),
        cleanup_timeout_ms~,
      )
    },
    idle_ttl_ms~,
    idle_ttl_fn?,
    capacity?,
    clock~,
    cleanup_timeout_ms~,
    group?,
    scope?,
  )
}

///|
/// Create a new `AsyncRcMap[K, A, E]` whose acquisition registers finalizers directly
/// on the entry's managed `AsyncScope`.
pub fn[K : Eq + Hash, A, E] AsyncRcMap::from_scoped(
  acquire : async (K, AsyncScope) -> @Concurrent.Outcome[A, E],
  idle_ttl_ms~ : Int64 = 0L,
  idle_ttl_fn? : (K) -> @Concurrent.Duration,
  capacity? : Int32,
  clock~ : AsyncClock = AsyncClock::live(),
  cleanup_timeout_ms~ : Int32 = 5000,
  group? : @async.TaskGroup,
  scope? : AsyncScope,
) -> AsyncRcMap[K, A, E] {
  let ttl = if idle_ttl_ms < 0L { 0L } else { idle_ttl_ms }
  let m : AsyncRcMap[K, A, E] = {
    entries: Map([]),
    acquire,
    idle_ttl_ms: ttl,
    idle_ttl_fn,
    capacity,
    clock,
    cleanup_timeout_ms,
    group,
    group_alive: eviction_group_liveness(
      group,
      ttl > 0L || idle_ttl_fn is Some(_),
    ),
    closed: false,
    next_gen: 1UL,
    next_idle_seq: 1UL,
  }
  if scope is Some(owner) {
    if owner.is_closed() {
      m.closed = true
    } else {
      ignore(
        owner.add_finalizer("AsyncRcMap::owner", _exit => {
          m.closed = true
          let snapshot : Array[(K, RcSlot[A, E])] = []
          m.entries.each((k, slot) => snapshot.push((k, slot)))
          m.entries.clear()
          let errs : Array[String] = []
          for pair in snapshot {
            let (_k, slot) = pair
            cancel_slot_idle_timer(slot)
            slot.invalidated = true
            if !slot.closed {
              slot.closed = true
              let cfs = close_scope_protected(
                slot.owner_scope,
                Succeeded,
                m.cleanup_timeout_ms,
              )
              for cf in cfs {
                errs.push(cf.message)
              }
            }
          }
          if errs.is_empty() {
            Ok(())
          } else {
            let sb = StringBuilder()
            for i in 0..<errs.length() {
              if i > 0 {
                sb.write_string("; ")
              }
              sb.write_string(errs[i])
            }
            Err(sb.to_string())
          }
        }),
      )
    }
  }
  m
}

///|
/// Return the number of currently tracked entries (active or idle) in this map.
pub fn[K, A, E] AsyncRcMap::size(self : AsyncRcMap[K, A, E]) -> Int32 {
  self.entries.length()
}

///|
/// Return `true` when `key` currently has an entry in this map.
pub fn[K : Eq + Hash, A, E] AsyncRcMap::contains(
  self : AsyncRcMap[K, A, E],
  key : K,
) -> Bool {
  self.entries.get(key) is Some(_)
}

///|
/// Return the active reference count for `key` (`0` if absent or idle).
pub fn[K : Eq + Hash, A, E] AsyncRcMap::ref_count(
  self : AsyncRcMap[K, A, E],
  key : K,
) -> Int32 {
  match self.entries.get(key) {
    Some(slot) => if slot.closed { 0 } else { slot.ref_count }
    None => 0
  }
}

///|
/// Return a snapshot of all keys currently tracked in this map.
pub fn[K, A, E] AsyncRcMap::keys(self : AsyncRcMap[K, A, E]) -> Array[K] {
  let out : Array[K] = []
  self.entries.each((k, _slot) => out.push(k))
  out
}

///|
fn[K, A, E] AsyncRcMap::ttl_for_key(
  self : AsyncRcMap[K, A, E],
  key : K,
) -> Int64? {
  match self.idle_ttl_fn {
    Some(f) =>
      match duration_to_sleep_ms(f(key)) {
        None => None
        Some(ms) => Some(if ms < 0L { 0L } else { ms })
      }
    None => Some(self.idle_ttl_ms)
  }
}

///|
fn[K : Eq + Hash, A, E] AsyncRcMap::schedule_idle_eviction(
  self : AsyncRcMap[K, A, E],
  key : K,
  slot : RcSlot[A, E],
) -> Unit {
  cancel_slot_idle_timer(slot)
  if self.closed {
    return
  }
  let ttl_ms = match self.ttl_for_key(key) {
    Some(ms) => if ms <= 0L { return } else { ms }
    None => return
  }
  match self.group {
    // See `AsyncRcRef::schedule_idle_eviction`: never spawn into a terminated group.
    Some(_) if !self.group_alive.val => ()
    Some(g) => {
      let timer = g.spawn(no_wait=true, allow_failure=true, () => {
        if self.clock.sleep_ms(ttl_ms) {
          if !slot.closed && slot.ref_count == 0 && !slot.invalidated {
            match slot.idle_since_ms {
              Some(since) =>
                if self.clock.now_ms() - since >= ttl_ms {
                  match self.entries.get(key) {
                    Some(cur) =>
                      if cur.generation == slot.generation {
                        ignore(self.entries.remove(key))
                      }
                    None => ()
                  }
                  slot.idle_timer = None
                  slot.closed = true
                  ignore(
                    close_scope_protected(
                      slot.owner_scope,
                      Succeeded,
                      self.cleanup_timeout_ms,
                    ),
                  )
                }
              None => ()
            }
          }
        }
      })
      slot.idle_timer = Some(timer)
    }
    None => ()
  }
}

///|
/// Refresh the idle timestamp and LRU recency of `key` if present and active/idle.
/// Returns `true` if `key` exists in the map and is not closed/invalidated.
pub fn[K : Eq + Hash, A, E] AsyncRcMap::touch(
  self : AsyncRcMap[K, A, E],
  key : K,
) -> Bool {
  match self.entries.get(key) {
    Some(slot) =>
      if !slot.closed && !slot.invalidated {
        let seq = self.next_idle_seq
        self.next_idle_seq = seq + 1UL
        slot.idle_seq = seq
        if slot.ref_count == 0 && slot.ready_value is Some(_) {
          slot.idle_since_ms = Some(self.clock.now_ms())
          self.schedule_idle_eviction(key, slot)
        }
        true
      } else {
        false
      }
    None => false
  }
}

///|
async fn[K : Eq + Hash, A, E] AsyncRcMap::evict_idle_to_limit(
  self : AsyncRcMap[K, A, E],
  limit : Int32,
) -> Int32 noraise {
  let target = if limit < 0 { 0 } else { limit }
  let mut evicted = 0
  while self.entries.length() > target {
    let mut oldest : (K, RcSlot[A, E], Int64, UInt64)? = None
    self.entries.each((k, slot) => {
      if !slot.closed && slot.ref_count == 0 && slot.ready_value is Some(_) {
        let since = match slot.idle_since_ms {
          Some(ts) => ts
          None => 0L
        }
        let seq = slot.idle_seq
        match oldest {
          None => oldest = Some((k, slot, since, seq))
          Some((_, _, best_ts, best_seq)) =>
            if since < best_ts || (since == best_ts && seq < best_seq) {
              oldest = Some((k, slot, since, seq))
            }
        }
      }
    })
    match oldest {
      None => break
      Some((k, slot, _, _)) => {
        cancel_slot_idle_timer(slot)
        match self.entries.get(k) {
          Some(cur) =>
            if cur.generation == slot.generation {
              ignore(self.entries.remove(k))
            }
          None => ()
        }
        if !slot.closed {
          slot.closed = true
          ignore(
            close_scope_protected(
              slot.owner_scope,
              Succeeded,
              self.cleanup_timeout_ms,
            ),
          )
        }
        evicted = evicted + 1
      }
    }
  }
  evicted
}

///|
async fn[K : Eq + Hash, A, E] AsyncRcMap::evict_over_capacity(
  self : AsyncRcMap[K, A, E],
) -> Int32 noraise {
  match self.capacity {
    Some(c) => self.evict_idle_to_limit(c)
    None => 0
  }
}

///|
async fn[K : Eq + Hash, A, E] AsyncRcMap::release_entry(
  self : AsyncRcMap[K, A, E],
  key : K,
  slot : RcSlot[A, E],
) -> Array[@Concurrent.CleanupFailure] noraise {
  if slot.ref_count > 0 {
    slot.ref_count = slot.ref_count - 1
  }
  if slot.ref_count == 0 && !slot.closed {
    if slot.ready_value is Some(_) {
      let key_ttl = self.ttl_for_key(key)
      if self.closed || slot.invalidated || key_ttl == Some(0L) {
        cancel_slot_idle_timer(slot)
        match self.entries.get(key) {
          Some(cur) =>
            if cur.generation == slot.generation {
              ignore(self.entries.remove(key))
            }
          None => ()
        }
        slot.closed = true
        return close_scope_protected(
          slot.owner_scope,
          Succeeded,
          self.cleanup_timeout_ms,
        )
      } else {
        slot.idle_since_ms = Some(self.clock.now_ms())
        let seq = self.next_idle_seq
        self.next_idle_seq = seq + 1UL
        slot.idle_seq = seq
        ignore(self.evict_over_capacity())
        if !slot.closed && slot.ref_count == 0 && !slot.invalidated {
          self.schedule_idle_eviction(key, slot)
        }
      }
    }
  }
  []
}

///|
/// Evict and close all idle entries whose `idle_ttl_ms` (or `idle_ttl_fn`) has elapsed,
/// physically removing them from the map so zero entries are retained. Returns the eviction count.
pub async fn[K : Eq + Hash, A, E] AsyncRcMap::evict_expired(
  self : AsyncRcMap[K, A, E],
) -> Int32 noraise {
  let now = self.clock.now_ms()
  let expired : Array[(K, RcSlot[A, E])] = []
  self.entries.each((k, slot) => {
    if !slot.closed && slot.ref_count == 0 && slot.ready_value is Some(_) {
      match (slot.idle_since_ms, self.ttl_for_key(k)) {
        (Some(since), Some(ttl_ms)) =>
          if now - since >= ttl_ms {
            expired.push((k, slot))
          }
        _ => ()
      }
    }
  })
  for pair in expired {
    let (k, slot) = pair
    cancel_slot_idle_timer(slot)
    match self.entries.get(k) {
      Some(cur) =>
        if cur.generation == slot.generation {
          ignore(self.entries.remove(k))
        }
      None => ()
    }
    if !slot.closed {
      slot.closed = true
      ignore(
        close_scope_protected(
          slot.owner_scope,
          Succeeded,
          self.cleanup_timeout_ms,
        ),
      )
    }
  }
  expired.length()
}

///|
/// Invalidate and detach `key` from the map. If `key` has zero active references,
/// closes its resource immediately; otherwise closes it when the last borrower releases.
/// Returns `true` if an entry existed for `key`.
pub async fn[K : Eq + Hash, A, E] AsyncRcMap::invalidate(
  self : AsyncRcMap[K, A, E],
  key : K,
) -> Bool noraise {
  match self.entries.get(key) {
    Some(slot) => {
      cancel_slot_idle_timer(slot)
      slot.invalidated = true
      ignore(self.entries.remove(key))
      if slot.ref_count == 0 && slot.ready_value is Some(_) && !slot.closed {
        slot.closed = true
        @async.protect_from_cancel(() => {
          ignore(
            slot.owner_scope.close_sequential(
              Succeeded,
              self.cleanup_timeout_ms,
            ),
          )
        }) catch {
          _ => ()
        }
      }
      true
    }
    None => false
  }
}

///|
/// Invalidate every key currently in the map, immediately closing all idle entries.
/// Returns the number of invalidated entries.
pub async fn[K, A, E] AsyncRcMap::invalidate_all(
  self : AsyncRcMap[K, A, E],
) -> Int32 noraise {
  let snapshot : Array[(K, RcSlot[A, E])] = []
  self.entries.each((k, slot) => snapshot.push((k, slot)))
  self.entries.clear()
  for pair in snapshot {
    let (_k, slot) = pair
    cancel_slot_idle_timer(slot)
    slot.invalidated = true
    if slot.ref_count == 0 && slot.ready_value is Some(_) && !slot.closed {
      slot.closed = true
      ignore(
        close_scope_protected(
          slot.owner_scope,
          Succeeded,
          self.cleanup_timeout_ms,
        ),
      )
    }
  }
  snapshot.length()
}

///|
/// Borrow an existing cached (or in-flight acquiring) resource for `key` within `scope`,
/// returning `Success(None)` without triggering acquisition if `key` is absent, expired,
/// or the map has been closed (Effect `RcMap.getOption`; `get_scoped` on a closed map
/// is `Interrupted` instead).
pub async fn[K : Eq + Hash, A, E] AsyncRcMap::get_option(
  self : AsyncRcMap[K, A, E],
  scope : AsyncScope,
  key : K,
) -> @Concurrent.Outcome[A?, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcMap::get_option cancelled before start"),
    )
  }
  if self.closed {
    return @Concurrent.Outcome::Success(None)
  }
  if scope.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot borrow AsyncRcMap entry: caller scope already closed",
      location: "AsyncRcMap::get_option",
    })
  }
  ignore(self.evict_expired())
  match self.entries.get(key) {
    Some(slot) =>
      if !slot.invalidated && !slot.closed {
        cancel_slot_idle_timer(slot)
        match slot.ready_value {
          Some(v) => {
            slot.ref_count = slot.ref_count + 1
            slot.idle_since_ms = None
            match
              scope.add_finalizer("AsyncRcMap::release", _exit => {
                cleanup_failures_to_result(self.release_entry(key, slot))
              }) {
              Ok(_) => @Concurrent.Outcome::Success(Some(v))
              Err(msg) => {
                ignore(self.release_entry(key, slot))
                @Concurrent.Outcome::Defect({
                  message: msg,
                  location: "AsyncRcMap::get_option",
                })
              }
            }
          }
          None => {
            slot.ref_count = slot.ref_count + 1
            let exit = slot.deferred.wait()
            if !slot.deferred.is_done() || @async.is_being_cancelled() {
              ignore(self.release_entry(key, slot))
              return @Concurrent.Outcome::Interrupted(
                UserRequested("AsyncRcMap::get_option cancelled while waiting"),
              )
            }
            match exit {
              ExitSuccess(v) => {
                slot.idle_since_ms = None
                match
                  scope.add_finalizer("AsyncRcMap::release", _exit => {
                    cleanup_failures_to_result(self.release_entry(key, slot))
                  }) {
                  Ok(_) => @Concurrent.Outcome::Success(Some(v))
                  Err(msg) => {
                    ignore(self.release_entry(key, slot))
                    @Concurrent.Outcome::Defect({
                      message: msg,
                      location: "AsyncRcMap::get_option",
                    })
                  }
                }
              }
              ExitFailure(cause) => {
                ignore(self.release_entry(key, slot))
                @Concurrent.Outcome::from_cause(
                  cause,
                  location="AsyncRcMap::get_option",
                )
              }
            }
          }
        }
      } else {
        @Concurrent.Outcome::Success(None)
      }
    None => @Concurrent.Outcome::Success(None)
  }
}

///|
/// Borrow the shared resource for `key` within `scope`, using singleflight per-key
/// acquisition so concurrent callers for the same `key` trigger `acquire` at most once
/// (Effect `RcMap.get`). Enforces `capacity` (evicting oldest idle entries first, or
/// returning an `ExceededCapacityError` defect when all slots are actively borrowed).
#alias(get)
pub async fn[K : Eq + Hash, A, E] AsyncRcMap::get_scoped(
  self : AsyncRcMap[K, A, E],
  scope : AsyncScope,
  key : K,
) -> @Concurrent.Outcome[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcMap::get_scoped cancelled before start"),
    )
  }
  if self.closed {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcMap owner scope is closed"),
    )
  }
  if scope.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot borrow AsyncRcMap entry: caller scope already closed",
      location: "AsyncRcMap::get_scoped",
    })
  }
  ignore(self.evict_expired())
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcMap::get_scoped cancelled after evict"),
    )
  }
  if self.closed {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncRcMap owner scope closed during evict"),
    )
  }
  if scope.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot borrow AsyncRcMap entry: caller scope closed during evict",
      location: "AsyncRcMap::get_scoped",
    })
  }
  match self.entries.get(key) {
    Some(slot) =>
      if !slot.invalidated && !slot.closed {
        cancel_slot_idle_timer(slot)
        match slot.ready_value {
          Some(v) => {
            slot.ref_count = slot.ref_count + 1
            slot.idle_since_ms = None
            match
              scope.add_finalizer("AsyncRcMap::release", _exit => {
                cleanup_failures_to_result(self.release_entry(key, slot))
              }) {
              Ok(_) => return @Concurrent.Outcome::Success(v)
              Err(msg) => {
                ignore(self.release_entry(key, slot))
                return @Concurrent.Outcome::Defect({
                  message: msg,
                  location: "AsyncRcMap::get_scoped",
                })
              }
            }
          }
          None => {
            slot.ref_count = slot.ref_count + 1
            let exit = slot.deferred.wait()
            if !slot.deferred.is_done() || @async.is_being_cancelled() {
              ignore(self.release_entry(key, slot))
              return @Concurrent.Outcome::Interrupted(
                UserRequested("AsyncRcMap::get_scoped cancelled while waiting"),
              )
            }
            match exit {
              ExitSuccess(v) => {
                slot.idle_since_ms = None
                match
                  scope.add_finalizer("AsyncRcMap::release", _exit => {
                    cleanup_failures_to_result(self.release_entry(key, slot))
                  }) {
                  Ok(_) => return @Concurrent.Outcome::Success(v)
                  Err(msg) => {
                    ignore(self.release_entry(key, slot))
                    return @Concurrent.Outcome::Defect({
                      message: msg,
                      location: "AsyncRcMap::get_scoped",
                    })
                  }
                }
              }
              ExitFailure(cause) => {
                ignore(self.release_entry(key, slot))
                return @Concurrent.Outcome::from_cause(
                  cause,
                  location="AsyncRcMap::get_scoped",
                )
              }
            }
          }
        }
      }
    None => ()
  }
  // Enforce capacity before allocating a new key: evict oldest idle entries first,
  // and fail with ExceededCapacityError if all capacity slots are actively borrowed.
  match self.capacity {
    Some(cap) => {
      if cap <= 0 {
        let cap_err = @Concurrent.ExceededCapacityError::make(
          capacity=cap,
          message="AsyncRcMap capacity (\{cap}) exceeded",
        )
        return @Concurrent.Outcome::Defect({
          message: cap_err.to_string(),
          location: "AsyncRcMap::get_scoped",
        })
      }
      if self.entries.length() >= cap {
        ignore(self.evict_idle_to_limit(cap - 1))
        if self.entries.length() >= cap {
          let cap_err = @Concurrent.ExceededCapacityError::make(
            capacity=cap,
            message="AsyncRcMap capacity (\{cap}) exceeded",
          )
          return @Concurrent.Outcome::Defect({
            message: cap_err.to_string(),
            location: "AsyncRcMap::get_scoped",
          })
        }
      }
    }
    None => ()
  }
  // Leader acquisition path (shielded from single-caller cancellation).
  let gen = self.next_gen
  self.next_gen = gen + 1UL
  let slot : RcSlot[A, E] = {
    generation: gen,
    deferred: Deferred::new(),
    owner_scope: AsyncScope::new(clock=self.clock),
    ready_value: None,
    ref_count: 1,
    idle_since_ms: None,
    idle_seq: 0UL,
    idle_timer: None,
    invalidated: false,
    closed: false,
  }
  self.entries[key] = slot
  let mut settled = false
  defer (if !settled {
    slot.closed = true
    match self.entries.get(key) {
      Some(cur) =>
        if cur.generation == slot.generation {
          ignore(self.entries.remove(key))
        }
      None => ()
    }
    ignore(
      close_scope_protected(
        slot.owner_scope,
        Interrupted(UserRequested("AsyncRcMap leader aborted abnormally")),
        self.cleanup_timeout_ms,
      ),
    )
    ignore(
      slot.deferred.interrupt(
        UserRequested("AsyncRcMap leader aborted abnormally"),
      ),
    )
    if slot.ref_count > 0 {
      slot.ref_count = slot.ref_count - 1
    }
  })
  let acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
    (self.acquire)(key, slot.owner_scope)
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "AsyncRcMap acquire raised: \{@debug.to_string(err)}",
        location: "AsyncRcMap::get_scoped",
      })
  }
  match acquired {
    Success(v) => {
      if self.closed {
        slot.closed = true
        match self.entries.get(key) {
          Some(cur) =>
            if cur.generation == slot.generation {
              ignore(self.entries.remove(key))
            }
          None => ()
        }
        let cfs = close_scope_protected(
          slot.owner_scope,
          Interrupted(UserRequested("AsyncRcMap closed during acquire")),
          self.cleanup_timeout_ms,
        )
        settled = true
        ignore(
          slot.deferred.interrupt(
            UserRequested("AsyncRcMap closed during acquire"),
          ),
        )
        if slot.ref_count > 0 {
          slot.ref_count = slot.ref_count - 1
        }
        return @Concurrent.Outcome::Interrupted(
          UserRequested("AsyncRcMap closed during acquire"),
        ).attach_cleanup_failures(cfs[:], location="AsyncRcMap::get_scoped")
      }
      slot.ready_value = Some(v)
      settled = true
      ignore(slot.deferred.succeed(v))
      ignore(self.evict_over_capacity())
      if @async.is_being_cancelled() {
        ignore(self.release_entry(key, slot))
        return @Concurrent.Outcome::Interrupted(
          UserRequested("AsyncRcMap::get_scoped cancelled during acquire"),
        )
      }
      match
        scope.add_finalizer("AsyncRcMap::release", _exit => {
          cleanup_failures_to_result(self.release_entry(key, slot))
        }) {
        Ok(_) => @Concurrent.Outcome::Success(v)
        Err(msg) => {
          ignore(self.release_entry(key, slot))
          @Concurrent.Outcome::Defect({
            message: msg,
            location: "AsyncRcMap::get_scoped",
          })
        }
      }
    }
    other => {
      slot.closed = true
      match self.entries.get(key) {
        Some(cur) =>
          if cur.generation == slot.generation {
            ignore(self.entries.remove(key))
          }
        None => ()
      }
      let cfs = close_scope_protected(
        slot.owner_scope,
        other.exit_status(),
        self.cleanup_timeout_ms,
      )
      settled = true
      ignore(slot.deferred.complete(@Concurrent.Exit::from_outcome(other)))
      if slot.ref_count > 0 {
        slot.ref_count = slot.ref_count - 1
      }
      other.attach_cleanup_failures(cfs[:], location="AsyncRcMap::get_scoped")
    }
  }
}

///|
/// Scoped resource-backed mutable reference (Effect v4 `ScopedRef[A, E]`).
/// Serializes replacements via an internal mutex, acquiring the new resource inside a
/// fresh child `AsyncScope` BEFORE closing the previous generation's `AsyncScope`.
/// If acquisition fails, the existing resource remains live and untouched.
pub struct ScopedRef[A, E] {
  priv ref_scope : AsyncScope
  priv mut current_gen_scope : AsyncScope
  priv mut current_value : A
  priv mutex : @async.Mutex
  priv cleanup_timeout_ms : Int32
  priv _marker : E?
}

///|
/// Create a `ScopedRef[A, E]` initialized with a pure value `initial` bound to `owner_scope`.
#alias(make)
pub fn[A, E] ScopedRef::new(
  owner_scope : AsyncScope,
  initial : A,
  cleanup_timeout_ms~ : Int32 = 5000,
) -> Result[ScopedRef[A, E], String] {
  let ref_scope = match owner_scope.fork() {
    Ok(s) => s
    Err(msg) => return Err(msg)
  }
  let gen_scope = match ref_scope.fork() {
    Ok(s) => s
    Err(msg) => return Err(msg)
  }
  Ok({
    ref_scope,
    current_gen_scope: gen_scope,
    current_value: initial,
    mutex: @async.Mutex(),
    cleanup_timeout_ms,
    _marker: None,
  })
}

///|
/// Create a `ScopedRef[A, E]` by acquiring its initial resource inside a child scope of
/// `owner_scope`. On acquisition failure, closes any partial resources immediately.
pub async fn[A, E] ScopedRef::from_acquire(
  owner_scope : AsyncScope,
  acquire : async (AsyncScope) -> @Concurrent.Outcome[A, E],
  cleanup_timeout_ms~ : Int32 = 5000,
) -> @Concurrent.Outcome[ScopedRef[A, E], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("ScopedRef::from_acquire cancelled before start"),
    )
  }
  let ref_scope = match owner_scope.fork() {
    Ok(s) => s
    Err(msg) =>
      return @Concurrent.Outcome::Defect({
        message: msg,
        location: "ScopedRef::from_acquire",
      })
  }
  let gen_scope = match ref_scope.fork() {
    Ok(s) => s
    Err(msg) => {
      ignore(close_scope_protected(ref_scope, Failed(msg), cleanup_timeout_ms))
      return @Concurrent.Outcome::Defect({
        message: msg,
        location: "ScopedRef::from_acquire",
      })
    }
  }
  let acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
    acquire(gen_scope)
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "ScopedRef::from_acquire raised: \{@debug.to_string(err)}",
        location: "ScopedRef::from_acquire",
      })
  }
  match acquired {
    Success(v) =>
      if ref_scope.is_closed() {
        let cfs = close_scope_protected(
          gen_scope,
          Interrupted(UserRequested("owner scope closed during acquire")),
          cleanup_timeout_ms,
        )
        @Concurrent.Outcome::Interrupted(
          UserRequested("ScopedRef owner scope closed during acquire"),
        ).attach_cleanup_failures(cfs[:], location="ScopedRef::from_acquire")
      } else {
        @Concurrent.Outcome::Success({
          ref_scope,
          current_gen_scope: gen_scope,
          current_value: v,
          mutex: @async.Mutex(),
          cleanup_timeout_ms,
          _marker: None,
        })
      }
    other => {
      let cfs = close_scope_protected(
        ref_scope,
        other.exit_status(),
        cleanup_timeout_ms,
      )
      let recast : @Concurrent.Outcome[ScopedRef[A, E], E] = recast_non_success(
        other, "ScopedRef::from_acquire",
      )
      recast.attach_cleanup_failures(cfs[:], location="ScopedRef::from_acquire")
    }
  }
}

///|
/// Synchronously read the currently installed resource value.
pub fn[A, E] ScopedRef::get(self : ScopedRef[A, E]) -> A {
  self.current_value
}

///|
/// Return `true` once this `ScopedRef` has been closed (explicitly or because its owner
/// scope closed); the value returned by `get` has then been released.
pub fn[A, E] ScopedRef::is_closed(self : ScopedRef[A, E]) -> Bool {
  self.ref_scope.is_closed()
}

///|
/// Serialized async replacement: acquires the new resource inside a fresh child
/// `AsyncScope` BEFORE closing the old generation's `AsyncScope` (Effect `ScopedRef.set`).
/// If `acquire` fails, cleans up the failed child scope and leaves the previous value intact.
#alias(set)
pub async fn[A, E] ScopedRef::set_async(
  self : ScopedRef[A, E],
  acquire : async (AsyncScope) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  let locked = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if locked is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("ScopedRef::set_async lock cancelled"),
    )
  }
  defer self.mutex.release()
  if self.ref_scope.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot update ScopedRef: scope already closed",
      location: "ScopedRef::set_async",
    })
  }
  let next_gen_scope = match self.ref_scope.fork() {
    Ok(s) => s
    Err(msg) =>
      return @Concurrent.Outcome::Defect({
        message: msg,
        location: "ScopedRef::set_async",
      })
  }
  let acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
    acquire(next_gen_scope)
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "ScopedRef::set_async acquire raised: \{@debug.to_string(err)}",
        location: "ScopedRef::set_async",
      })
  }
  match acquired {
    Success(next_val) => {
      if self.ref_scope.is_closed() {
        ignore(
          close_scope_protected(
            next_gen_scope,
            Interrupted(UserRequested("ScopedRef closed during set_async")),
            self.cleanup_timeout_ms,
          ),
        )
        return @Concurrent.Outcome::Interrupted(
          UserRequested("ScopedRef closed during set_async"),
        )
      }
      let old_scope = self.current_gen_scope
      let cfs = close_scope_protected(
        old_scope,
        Succeeded,
        self.cleanup_timeout_ms,
      )
      if !cfs.is_empty() {
        let next_cfs = close_scope_protected(
          next_gen_scope,
          Failed("old ScopedRef finalizer failed"),
          self.cleanup_timeout_ms,
        )
        let all_cfs = cfs.copy()
        for cf in next_cfs {
          all_cfs.push(cf)
        }
        return @Concurrent.Outcome::Success(next_val).attach_cleanup_failures(
          all_cfs[:],
          location="ScopedRef::set_async",
        )
      }
      self.current_gen_scope = next_gen_scope
      self.current_value = next_val
      @Concurrent.Outcome::Success(next_val)
    }
    other => {
      let cfs = close_scope_protected(
        next_gen_scope,
        other.exit_status(),
        self.cleanup_timeout_ms,
      )
      other.attach_cleanup_failures(cfs[:], location="ScopedRef::set_async")
    }
  }
}

///|
/// Explicitly close this `ScopedRef` and its active generation scope.
pub async fn[A, E] ScopedRef::close(
  self : ScopedRef[A, E],
) -> Array[@Concurrent.CleanupFailure] noraise {
  close_scope_protected(self.ref_scope, Succeeded, self.cleanup_timeout_ms)
}

///|
/// Structured fiber lifecycle supervisor tracking `active_count` and `completed_count`
/// with customizable `on_start` / `on_end` lifecycle hooks.
pub struct Supervisor {
  priv mut active : Int32
  priv mut completed : Int32
  priv on_start_hook : (String) -> Unit
  priv on_end_hook : (String, @Concurrent.ExitStatus) -> Unit
  priv idle_cond : @cond_var.Cond
  // Non-empty only for a supervisor built by `Supervisor::combine`: lifecycle events are
  // forwarded to every member (in order) besides being counted on the combination.
  priv members : Array[Supervisor]
}

///|
/// Create a new `Supervisor` with optional `on_start` and `on_end` lifecycle hooks.
#alias(make)
pub fn Supervisor::new(
  on_start~ : (String) -> Unit = _ => (),
  on_end~ : (String, @Concurrent.ExitStatus) -> Unit = (_, _) => (),
) -> Supervisor {
  {
    active: 0,
    completed: 0,
    on_start_hook: on_start,
    on_end_hook: on_end,
    idle_cond: @cond_var.Cond(),
    members: [],
  }
}

///|
fn Supervisor::members_of(self : Supervisor) -> Array[Supervisor] {
  if self.members.is_empty() {
    [self]
  } else {
    self.members
  }
}

///|
/// Combine two supervisors so that every lifecycle event reported to the result is
/// forwarded to the members of `self` and then to those of `inner` (Effect v4
/// `Supervisor.combine(outer, inner)`). Members are compared by identity: members of
/// `inner` already present are not added twice, and when `inner` adds nothing `self` is
/// returned unchanged. Combinations are flattened, so combining combined supervisors
/// never nests. The result keeps its own `active_count` / `completed_count` /
/// `await_idle` for the tasks reported through it.
pub fn Supervisor::combine(self : Supervisor, inner : Supervisor) -> Supervisor {
  let members = self.members_of()
  let added : Array[Supervisor] = []
  for m in inner.members_of() {
    let mut present = false
    for existing in members {
      if physical_equal(existing, m) {
        present = true
        break
      }
    }
    for existing in added {
      if physical_equal(existing, m) {
        present = true
        break
      }
    }
    if !present {
      added.push(m)
    }
  }
  if added.is_empty() {
    return self
  }
  let all = members.copy()
  for m in added {
    all.push(m)
  }
  {
    active: 0,
    completed: 0,
    on_start_hook: _ => (),
    on_end_hook: (_, _) => (),
    idle_cond: @cond_var.Cond(),
    members: all,
  }
}

///|
/// Record the start of a supervised task named `name` and invoke the `on_start` hook.
pub fn Supervisor::on_start(self : Supervisor, name : String) -> Unit {
  self.active = self.active + 1
  (self.on_start_hook)(name)
  for m in self.members {
    m.on_start(name)
  }
}

///|
/// Record the termination of a supervised task named `name` with `exit`, invoke `on_end`,
/// and wake any `await_idle` waiters when active count reaches `0`.
pub fn Supervisor::on_end(
  self : Supervisor,
  name : String,
  exit : @Concurrent.ExitStatus,
) -> Unit {
  if self.active > 0 {
    self.active = self.active - 1
  }
  self.completed = self.completed + 1
  (self.on_end_hook)(name, exit)
  for m in self.members {
    m.on_end(name, exit)
  }
  if self.active == 0 {
    self.idle_cond.broadcast()
  }
}

///|
/// Return the number of currently active (started and not yet ended) supervised tasks.
pub fn Supervisor::active_count(self : Supervisor) -> Int32 {
  self.active
}

///|
/// Return the cumulative count of supervised tasks that have completed.
pub fn Supervisor::completed_count(self : Supervisor) -> Int32 {
  self.completed
}

///|
/// Suspend (cancellably) until `active_count() == 0`. Returns `true` when idle,
/// or `false` if cancelled while waiting.
pub async fn Supervisor::await_idle(self : Supervisor) -> Bool noraise {
  for ;; {
    if self.active == 0 {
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
/// Run `body` under this `Supervisor`, guaranteeing `on_start` on entry and `on_end`
/// via `defer` on success, domain failure, defect, or coroutine cancellation.
pub async fn[A, E] Supervisor::supervise(
  self : Supervisor,
  name : String,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.on_start(name)
  let exit_ref : Ref[@Concurrent.ExitStatus] = {
    val: @Concurrent.ExitStatus::Interrupted(
      UserRequested("supervised task cancelled"),
    ),
  }
  defer self.on_end(name, exit_ref.val)
  let res : @Concurrent.Outcome[A, E] = match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "Supervisor::supervise raised: \{@debug.to_string(err)}",
            location: "Supervisor::supervise",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("supervised task cancelled"),
      )
  }
  exit_ref.val = res.exit_status()
  res
}

///|
/// Run this `Task` under `supervisor` (Effect v4.1 `Effect.withSupervisor`):
/// `supervisor.on_start(name)` is reported when the task starts and
/// `supervisor.on_end(name, status)` when it settles (success, failure, defect or
/// interruption), and the task's `Exit` is returned unchanged. Combine with
/// `Supervisor::combine` to report to several supervisors.
/// Unlike Effect, supervision here is explicit rather than an ambient fiber reference:
/// fibers forked *inside* the task are only observed if they are supervised themselves.
pub fn[A, E] Task::with_supervisor(
  self : Task[A, E],
  supervisor : Supervisor,
  name? : String,
) -> Task[A, E] {
  let label = name.unwrap_or("Task::with_supervisor")
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    supervisor.on_start(label)
    let status : Ref[@Concurrent.ExitStatus] = {
      val: @Concurrent.ExitStatus::Interrupted(
        UserRequested("supervised task cancelled"),
      ),
    }
    defer supervisor.on_end(label, status.val)
    let exit = self.run()
    status.val = exit.to_outcome().exit_status()
    exit
  })
}

///|
/// Spawn a supervised task inside `group`, recording `on_start` synchronously before
/// spawn (eliminating startup race) and guaranteeing `on_end` via `defer` on exit or cancel.
pub fn[A, E] Supervisor::spawn_supervised(
  self : Supervisor,
  group : @async.TaskGroup,
  name : String,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @async.Task[@Concurrent.Outcome[A, E]] {
  self.on_start(name)
  group.spawn(allow_failure=true, () => {
    let exit_ref : Ref[@Concurrent.ExitStatus] = {
      val: @Concurrent.ExitStatus::Interrupted(
        UserRequested("supervised task cancelled"),
      ),
    }
    defer self.on_end(name, exit_ref.val)
    let out : @Concurrent.Outcome[A, E] = match
      (@async.handle_cancellation(() => body()) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "Supervisor::spawn_supervised raised: \{@debug.to_string(err)}",
              location: "Supervisor::spawn_supervised",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("supervised task cancelled"),
        )
    }
    exit_ref.val = out.exit_status()
    out
  })
}
