/// - **Overlay**: raii-async — Managed dynamic layer pools (`LayerMap`), hot-swappable scoped services (`LayerRef`), and long-lived `ManagedRuntime`.

///|
/// Keyed reference-counted dynamic `Layer` pool backed by `@Async.AsyncRcMap[K, Context, E]`.
/// Supports per-key singleflight deduplication, idle TTL expiration, LRU capacity bounds,
/// explicit invalidation, and automatic reverse LIFO resource teardown.
pub struct LayerMap[K, E] {
  priv rc_map : @Async.AsyncRcMap[K, Context, E]
  priv ttl_for_key : (K) -> Int64
  priv clock : @Async.AsyncClock
  // One `MemoMap` shared by every key, so dependencies common to several keys
  // (Effect `LayerMap` forks one memo map for the whole map) build once.
  // Failed lookups are cached like successful ones while the key has a positive idle
  // TTL (Effect `RcMap` keeps a failed entry until its idle TTL expires or it is
  // invalidated); without a TTL the failure is dropped as soon as its borrowers release.
  priv failures : Map[K, LayerMapFailure[E]]
}

///|
priv struct LayerMapFailure[E] {
  cause : @Concurrent.Cause[E]
  mut refs : Int32
  mut idle_since_ms : Int64?
}

///|
/// Create a new `LayerMap[K, E]` that dynamically builds a `Layer[E]` per key `K`,
/// optionally retaining idle entries for `idle_ttl` (or dynamic per-key `idle_ttl_fn`)
/// and bounding idle entries to `capacity`.
#alias(new)
pub fn[K : Eq + Hash, E] LayerMap::make(
  lookup : (K) -> Layer[E],
  idle_ttl? : @Concurrent.Duration,
  idle_ttl_fn? : (K) -> @Concurrent.Duration,
  capacity? : Int32,
  clock? : @Async.AsyncClock,
  cleanup_timeout_ms? : Int32,
  group? : @async.TaskGroup,
) -> LayerMap[K, E] {
  let clk = match clock {
    Some(c) => c
    None => @Async.AsyncClock::live()
  }
  let timeout_ms = cleanup_timeout_ms.unwrap_or(5000)
  let shared_memo = MemoMap::new()
  let ttl_fn : ((K) -> @Concurrent.Duration)? = match idle_ttl_fn {
    Some(f) => Some(f)
    None =>
      match idle_ttl {
        Some(dur) => Some(_ => dur)
        None => None
      }
  }
  let ttl_for_key : (K) -> Int64 = match ttl_fn {
    Some(f) =>
      k => {
        match f(k).to_millis() {
          None => 9_223_372_036_854_775_807L
          Some(ms) => if ms < 0L { 0L } else { ms }
        }
      }
    None => _ => 0L
  }
  let rc_map = @Async.AsyncRcMap::from_scoped(
    (key, scope) => {
      let layer = lookup(key)
      layer.build_scoped(scope, memo=shared_memo).to_outcome()
    },
    idle_ttl_fn?=ttl_fn,
    capacity?,
    clock=clk,
    cleanup_timeout_ms=timeout_ms,
    group?,
  )
  { rc_map, ttl_for_key, clock: clk, failures: Map([]), }
}

///|
/// Create a `LayerMap[K, E]` backed by a static `Map[K, Layer[E]]` snapshot.
/// Missing keys invoke `on_missing` when provided, or fail with a `Die` defect otherwise.
pub fn[K : Eq + Hash, E] LayerMap::from_record(
  layers : Map[K, Layer[E]],
  on_missing? : (K) -> Layer[E],
  idle_ttl? : @Concurrent.Duration,
  idle_ttl_fn? : (K) -> @Concurrent.Duration,
  capacity? : Int32,
  clock? : @Async.AsyncClock,
  cleanup_timeout_ms? : Int32,
  group? : @async.TaskGroup,
) -> LayerMap[K, E] {
  let snapshot = layers.copy()
  LayerMap::make(
    key => {
      match snapshot.get(key) {
        Some(layer) => layer
        None =>
          match on_missing {
            Some(fallback) => fallback(key)
            None =>
              Layer::fail_cause(
                @Concurrent.Cause::die({
                  message: "Cannot read properties of undefined (reading 'build')",
                  location: "LayerMap::from_record",
                }),
              )
          }
      }
    },
    idle_ttl?,
    idle_ttl_fn?,
    capacity?,
    clock?,
    cleanup_timeout_ms?,
    group?,
  )
}

///|
/// Return the cached failure for `key` if it is still live (borrowed, or idle within
/// its TTL); drop it when it has been idle for at least its TTL.
fn[K : Eq + Hash, E] LayerMap::live_failure(
  self : LayerMap[K, E],
  key : K,
) -> LayerMapFailure[E]? {
  match self.failures.get(key) {
    Some(f) => {
      if f.refs == 0 {
        match f.idle_since_ms {
          Some(since) =>
            if self.clock.now_ms() - since >= (self.ttl_for_key)(key) {
              ignore(self.failures.remove(key))
              return None
            }
          None => ()
        }
      }
      Some(f)
    }
    None => None
  }
}

///|
/// Borrow a cached failed lookup: the borrower holds it until `scope` closes.
async fn[K : Eq + Hash, E] LayerMap::borrow_failure(
  self : LayerMap[K, E],
  scope : @Async.AsyncScope,
  key : K,
  f : LayerMapFailure[E],
) -> @Concurrent.Outcome[Context, E] noraise {
  f.refs = f.refs + 1
  f.idle_since_ms = None
  ignore(
    scope.add_finalizer_or_run("LayerMap::failed_lookup", _exit => {
      self.release_failure(key, f)
      Ok(())
    }),
  )
  @Concurrent.Outcome::from_cause(f.cause, location="LayerMap::get")
}

///|
fn[K : Eq + Hash, E] LayerMap::release_failure(
  self : LayerMap[K, E],
  key : K,
  f : LayerMapFailure[E],
) -> Unit {
  if f.refs > 0 {
    f.refs = f.refs - 1
  }
  if f.refs == 0 {
    match self.failures.get(key) {
      Some(cur) if physical_equal(cur, f) =>
        if (self.ttl_for_key)(key) <= 0L {
          ignore(self.failures.remove(key))
        } else {
          f.idle_since_ms = Some(self.clock.now_ms())
        }
      _ => ()
    }
  }
}

///|
/// Record a failed lookup and bind its lifetime to the borrower's `scope`.
async fn[K : Eq + Hash, E] LayerMap::record_failure(
  self : LayerMap[K, E],
  scope : @Async.AsyncScope,
  key : K,
  cause : @Concurrent.Cause[E],
) -> Unit noraise {
  let f : LayerMapFailure[E] = { cause, refs: 1, idle_since_ms: None, }
  self.failures[key] = f
  ignore(
    scope.add_finalizer_or_run("LayerMap::failed_lookup", _exit => {
      self.release_failure(key, f)
      Ok(())
    }),
  )
}

///|

///|
/// Borrow the built `Context` for `key` within `scope`, triggering singleflight build on miss
/// and releasing the reference automatically when `scope` closes.
pub async fn[K : Eq + Hash, E] LayerMap::get_scoped(
  self : LayerMap[K, E],
  scope : @Async.AsyncScope,
  key : K,
) -> @Concurrent.Outcome[Context, E] noraise {
  match self.live_failure(key) {
    Some(f) => return self.borrow_failure(scope, key, f)
    None => ()
  }
  let out = self.rc_map.get_scoped(scope, key)
  match @Concurrent.Exit::from_outcome(out) {
    ExitFailure(cause) =>
      if !cause.has_interrupt() {
        self.record_failure(scope, key, cause)
      }
    ExitSuccess(_) => ()
  }
  out
}

///|
/// Borrow an already-cached `Context` for `key` within `scope` without building missing entries.
/// Returns `Success(None)` if `key` is absent or expired, or `Success(Some(ctx))` if present.
pub async fn[K : Eq + Hash, E] LayerMap::get_option(
  self : LayerMap[K, E],
  scope : @Async.AsyncScope,
  key : K,
) -> @Concurrent.Outcome[Context?, E] noraise {
  ignore(self.rc_map.evict_expired())
  match self.live_failure(key) {
    Some(f) => {
      let borrowed = self.borrow_failure(scope, key, f)
      return borrowed.map(ctx => Some(ctx))
    }
    None => ()
  }
  if !self.rc_map.contains(key) {
    return @Concurrent.Outcome::Success(None)
  }
  self.rc_map.get_scoped(scope, key).map(ctx => Some(ctx))
}

///|
/// Eagerly preload all `keys` that have a positive idle TTL so they remain warm in cache.
/// Keys with a `0ms` / default idle TTL are skipped without building. Stops and returns the
/// first failure outcome if any preloaded layer fails to build.
pub async fn[K : Eq + Hash, E] LayerMap::preload(
  self : LayerMap[K, E],
  keys : ArrayView[K],
) -> @Concurrent.Outcome[Unit, E] noraise {
  for key in keys {
    if (self.ttl_for_key)(key) <= 0L {
      continue
    }
    let tmp_scope = @Async.AsyncScope::new()
    let out = self.rc_map.get_scoped(tmp_scope, key)
    ignore(close_scope_protected(tmp_scope, Succeeded, 5000))
    match out {
      Success(_) => ()
      Failure(e) => return @Concurrent.Outcome::Failure(e)
      FailureWithCleanup(e, fs) =>
        return @Concurrent.Outcome::FailureWithCleanup(e, fs)
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, fs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
    }
  }
  @Concurrent.Outcome::Success(())
}

///|
/// Invalidate and detach `key` from this `LayerMap`. Closes immediately if idle,
/// or when the last active borrower releases. Returns `true` if `key` was present.
pub async fn[K : Eq + Hash, E] LayerMap::invalidate(
  self : LayerMap[K, E],
  key : K,
) -> Bool noraise {
  let had_failure = self.failures.contains(key)
  self.failures.remove(key)
  self.rc_map.invalidate(key) || had_failure
}

///|
/// Invalidate all keys currently tracked in this `LayerMap`, immediately closing idle entries.
/// Returns the number of invalidated entries.
pub async fn[K, E] LayerMap::invalidate_all(
  self : LayerMap[K, E],
) -> Int32 noraise {
  self.failures.clear()
  self.rc_map.invalidate_all()
}

///|
/// Evict and close all idle entries whose `idle_ttl` has elapsed.
/// Returns the number of evicted entries.
pub async fn[K : Eq + Hash, E] LayerMap::evict_expired(
  self : LayerMap[K, E],
) -> Int32 noraise {
  self.rc_map.evict_expired()
}

///|
/// Return `true` when `key` currently has an entry in this `LayerMap`.
pub fn[K : Eq + Hash, E] LayerMap::contains(
  self : LayerMap[K, E],
  key : K,
) -> Bool {
  self.rc_map.contains(key)
}

///|
/// Return a snapshot of all keys currently tracked in this `LayerMap`.
pub fn[K, E] LayerMap::keys(self : LayerMap[K, E]) -> Array[K] {
  self.rc_map.keys()
}

///|
/// Return the number of entries (active or idle) currently tracked in this `LayerMap`.
pub fn[K, E] LayerMap::size(self : LayerMap[K, E]) -> Int32 {
  self.rc_map.size()
}

///|
/// Return the active reference count for `key` (`0` if absent or idle).
pub fn[K : Eq + Hash, E] LayerMap::ref_count(
  self : LayerMap[K, E],
  key : K,
) -> Int32 {
  self.rc_map.ref_count(key)
}

///|
async fn[S, E] build_service_from_layer(
  tag : ServiceTag[S],
  layer : Layer[E],
  scope : @Async.AsyncScope,
  location : String,
) -> @Concurrent.Outcome[S, E] noraise {
  match layer.build_scoped(scope) {
    ExitSuccess(ctx) =>
      match ctx.get(tag) {
        Some(service) => @Concurrent.Outcome::Success(service)
        None =>
          @Concurrent.Outcome::Defect({
            message: "missing service: \{tag.name()}",
            location,
          })
      }
    ExitFailure(cause) => @Concurrent.Outcome::from_cause(cause, location~)
  }
}

///|
priv enum LayerRefMode[S, E] {
  Eager(@Async.ScopedRef[S, E])
  Lazy(@Async.AsyncRcRef[S, E], Int64)
}

///|
/// Hot-swappable or idle-TTL reference-counted scoped service holder.
/// By default (`idle_ttl` omitted) builds eagerly into a hot-swappable `@Async.ScopedRef[S, E]`.
/// When `idle_ttl` is supplied, uses `@Async.AsyncRcRef[S, E]` for lazy acquisition,
/// cross-scope ref-counting, idle TTL retention, `get_option`, `preload`, and `invalidate`.
/// There is deliberately no synchronous accessor: a lazy service can be evicted, invalidated
/// or rebuilt at any time, so every read goes through `get` / `get_option`, which borrow
/// the live generation for the caller's scope (Effect `RcRef.get` / `ScopedRef.get`).
pub struct LayerRef[S, E] {
  priv tag : ServiceTag[S]
  priv mode : LayerRefMode[S, E]
  priv mut closed : Bool
}

///|
/// Build `layer` inside a child scope of `owner_scope`, extract service `tag`, and wrap
/// it in a `LayerRef[S, E]`. Cleans up partial resources on build failure.
/// When `idle_ttl` is provided, creates a lazy reference-counted `LayerRef` that retains
/// idle resources for `idle_ttl` (and eagerly preloads when `preload=true`).
#alias(make)
pub async fn[S, E] LayerRef::from_layer(
  owner_scope : @Async.AsyncScope,
  tag : ServiceTag[S],
  layer : Layer[E],
  cleanup_timeout_ms? : Int32,
  idle_ttl? : @Concurrent.Duration,
  preload~ : Bool = false,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[LayerRef[S, E], E] noraise {
  let timeout_ms = cleanup_timeout_ms.unwrap_or(5000)
  match idle_ttl {
    None => {
      let res = @Async.ScopedRef::from_acquire(
        owner_scope,
        gen_scope => {
          build_service_from_layer(
            tag, layer, gen_scope, "LayerRef::from_layer",
          )
        },
        cleanup_timeout_ms=timeout_ms,
      )
      res.map(inner => { tag, mode: Eager(inner), closed: false, })
    }
    Some(ttl_dur) => {
      let ttl_ms = match ttl_dur.to_millis() {
        None => 9_223_372_036_854_775_807L
        Some(ms) => if ms < 0L { 0L } else { ms }
      }
      let clk = match clock {
        Some(c) => c
        None => @Async.AsyncClock::live()
      }
      let rc_ref = @Async.AsyncRcRef::from_scoped(
        gen_scope => {
          build_service_from_layer(
            tag, layer, gen_scope, "LayerRef::from_layer",
          )
        },
        idle_ttl_ms=ttl_ms,
        clock=clk,
        cleanup_timeout_ms=timeout_ms,
        scope=owner_scope,
      )
      let lref : LayerRef[S, E] = {
        tag,
        mode: Lazy(rc_ref, ttl_ms),
        closed: false,
      }
      ignore(
        owner_scope.add_finalizer_or_run(
          "LayerRef:\{tag.name()}",
          _exit => {
            // The RcRef is bound to owner_scope too and, registered first, runs
            // after this finalizer (LIFO): it closes the current generation right
            // away even while borrowed, as Effect's RcRef does when its scope
            // closes. Invalidating here would detach a borrowed generation first
            // and leave it alive until its last borrower released it.
            lref.closed = true
            Ok(())
          },
          cleanup_timeout_ms=timeout_ms,
        ),
      )
      if preload {
        lref.preload().map(_ => lref)
      } else {
        @Concurrent.Outcome::Success(lref)
      }
    }
  }
}

///|
fn[S, E] LayerRef::is_closed_now(self : LayerRef[S, E]) -> Bool {
  if self.closed {
    return true
  }
  match self.mode {
    Eager(sr) => sr.is_closed()
    Lazy(_, _) => false
  }
}

///|
fn[S, E] LayerRef::closed_outcome(
  self : LayerRef[S, E],
) -> @Concurrent.Outcome[S, E] {
  @Concurrent.Outcome::Interrupted(
    UserRequested("LayerRef '\{self.tag.name()}' has been closed"),
  )
}

///|
/// Borrow the live service instance for the lifetime of `scope` (Effect `RcRef.get` /
/// `ScopedRef.get`). An eager `LayerRef` returns its currently installed generation; an
/// idle-TTL `LayerRef` acquires lazily on first use and transparently re-acquires a fresh
/// generation after idle eviction or `invalidate`, so the value returned is never a torn-down
/// instance. Returns `Interrupted` once the `LayerRef` (or its owner scope) is closed.
pub async fn[S, E] LayerRef::get(
  self : LayerRef[S, E],
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[S, E] noraise {
  if self.is_closed_now() {
    return self.closed_outcome()
  }
  match self.mode {
    Eager(sr) => @Concurrent.Outcome::Success(sr.get())
    Lazy(rc, _) => rc.get_scoped(scope)
  }
}

///|
/// Borrow an already-acquired service instance within `scope` without triggering acquisition.
/// Returns `Success(None)` if not yet acquired, expired, or closed.
pub async fn[S, E] LayerRef::get_option(
  self : LayerRef[S, E],
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[S?, E] noraise {
  if self.is_closed_now() {
    return @Concurrent.Outcome::Success(None)
  }
  match self.mode {
    Eager(sr) => @Concurrent.Outcome::Success(Some(sr.get()))
    Lazy(rc, _) => rc.get_option(scope)
  }
}

///|
/// Eagerly preload this `LayerRef` when configured with a positive `idle_ttl` so it
/// remains warm in cache until `idle_ttl` elapses or `invalidate` is called.
pub async fn[S, E] LayerRef::preload(
  self : LayerRef[S, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  if self.is_closed_now() {
    return self.closed_outcome().map(_ => ())
  }
  match self.mode {
    Lazy(rc, _idle_ttl_ms) => {
      // `idle_ttl` (the second field) is enforced by the RcRef itself; preload no
      // longer depends on it, since a zero idle TTL still builds lazily on `get`.
      let tmp_scope = @Async.AsyncScope::new()
      let out = rc.get_scoped(tmp_scope)
      ignore(close_scope_protected(tmp_scope, Succeeded, 5000))
      out.map(_ => ())
    }
    Eager(_) => @Concurrent.Outcome::Success(())
  }
}

///|
/// Invalidate the currently cached resource on an idle-TTL `LayerRef`, closing it
/// immediately if idle or once all active borrowers release. The next `get` builds a
/// fresh generation.
pub async fn[S, E] LayerRef::invalidate(self : LayerRef[S, E]) -> Unit noraise {
  match self.mode {
    Lazy(rc, _) => rc.invalidate()
    Eager(_) => ()
  }
}

///|
/// Evict and close the cached resource if it is currently idle and its `idle_ttl` has elapsed.
/// Returns `true` if a resource was evicted.
pub async fn[S, E] LayerRef::evict_expired(
  self : LayerRef[S, E],
) -> Bool noraise {
  match self.mode {
    Lazy(rc, _) => rc.evict_expired()
    Eager(_) => false
  }
}

///|
/// Return `true` if a service instance is currently acquired and live in this `LayerRef`.
pub fn[S, E] LayerRef::is_acquired(self : LayerRef[S, E]) -> Bool {
  if self.is_closed_now() {
    return false
  }
  match self.mode {
    Lazy(rc, _) => rc.is_acquired()
    Eager(_) => true
  }
}

///|
/// Return the active borrower reference count for this `LayerRef`.
pub fn[S, E] LayerRef::ref_count(self : LayerRef[S, E]) -> Int32 {
  if self.is_closed_now() {
    return 0
  }
  match self.mode {
    Lazy(rc, _) => rc.ref_count()
    Eager(_) => 1
  }
}

///|
/// Atomically hot-swap the held service by building `layer` in a fresh child scope,
/// installing the new service, and tearing down the previous generation's scope via
/// protected LIFO teardown. Leaves the existing service intact if the new build fails.
pub async fn[S, E] LayerRef::swap_layer(
  self : LayerRef[S, E],
  layer : Layer[E],
) -> @Concurrent.Outcome[S, E] noraise {
  if self.is_closed_now() {
    return self.closed_outcome()
  }
  match self.mode {
    Eager(sr) =>
      sr.set_async(gen_scope => {
        build_service_from_layer(
          self.tag,
          layer,
          gen_scope,
          "LayerRef::swap_layer",
        )
      })
    Lazy(_, _) =>
      @Concurrent.Outcome::Defect({
        message: "LayerRef::swap_layer is only supported on eager ScopedRef-backed LayerRef",
        location: "LayerRef::swap_layer",
      })
  }
}

///|
/// Close this `LayerRef` and tear down its active layer generation via protected LIFO teardown.
pub async fn[S, E] LayerRef::close(
  self : LayerRef[S, E],
) -> Array[@Concurrent.CleanupFailure] noraise {
  self.closed = true
  match self.mode {
    Eager(sr) => sr.close()
    Lazy(rc, _) => {
      rc.invalidate()
      []
    }
  }
}

///|
/// Long-lived managed runtime owning a root `@Async.AsyncScope`, a dedicated in-flight
/// fiber scope, `MemoMap`, constructed `Context`, and `@Async.Env` with reentrant-safe,
/// idempotent protected LIFO disposal.
pub struct ManagedRuntime[E] {
  priv root_scope : @Async.AsyncScope
  priv fiber_scope : @Async.AsyncScope
  priv _memo : MemoMap
  priv layer : Layer[E]
  // The layer is built lazily on the first run (Effect ManagedRuntime.make).
  priv mut built : Bool
  priv mut building : Bool
  priv mut build_failure : @Concurrent.Cause[E]?
  priv build_gate : @Async.Deferred[Unit, Unit]
  priv mut ctx : Context
  priv runtime_env : @Async.Env
  priv cleanup_timeout_ms : Int32
  priv mut disposed : Bool
  priv mut disposing : Bool
  priv _err_marker : E?
  // `true` while the first `dispose` is closing the fiber scope (before any layer
  // finalizer runs); `false` once it moved on to the root (layer) scope.
  priv mut draining_fibers : Bool
  // Completed once the first `dispose` finished its whole teardown.
  priv teardown_done : @Async.Deferred[Unit, Unit]
}

///|
/// Create a long-lived `ManagedRuntime[E]` for `layer`. Like Effect
/// `ManagedRuntime.make`, the layer is **not** built here: it is built lazily on the
/// first `run` / `run_task` / `fork_task` (or `build`) and its `Context` is cached for
/// later runs. A failed build is cached too: later runs return the same build failure
/// without rebuilding. Resources acquired by the layer are released by `dispose`.
/// Always returns `ExitSuccess` (kept for source compatibility with the former eager
/// constructor); the `Exit` never carries a build failure.
#alias(new)
pub fn[E] ManagedRuntime::make(
  layer : Layer[E],
  env? : @Async.Env,
  cleanup_timeout_ms? : Int32,
  memo? : MemoMap,
) -> @Concurrent.Exit[ManagedRuntime[E], E] noraise {
  let timeout_ms = cleanup_timeout_ms.unwrap_or(5000)
  let root_scope = @Async.AsyncScope::new()
  let active_memo = match memo {
    Some(m) => m
    None => MemoMap::new()
  }
  let runtime_env = match env {
    Some(e) => e
    None => @Async.Env::live()
  }
  @Concurrent.Exit::ExitSuccess({
    root_scope,
    fiber_scope: @Async.AsyncScope::new(),
    _memo: active_memo,
    layer,
    built: false,
    building: false,
    build_failure: None,
    build_gate: @Async.Deferred::new(),
    ctx: Context::empty(),
    runtime_env,
    cleanup_timeout_ms: timeout_ms,
    disposed: false,
    disposing: false,
    _err_marker: None,
    draining_fibers: false,
    teardown_done: @Async.Deferred::new(),
  })
}

///|
fn[E] disposed_defect(location : String) -> @Concurrent.Cause[E] {
  @Concurrent.Cause::die({ message: "ManagedRuntime disposed", location, })
}

///|
/// Build the runtime's layer now if it has not been built yet (the first run does this
/// implicitly) and return the constructed `Context`, or the build failure cause. On a
/// disposed runtime it dies with `"ManagedRuntime disposed"`. Concurrent callers share
/// one build.
pub async fn[E] ManagedRuntime::build(
  self : ManagedRuntime[E],
) -> @Concurrent.Exit[Context, E] noraise {
  if self.disposed {
    return @Concurrent.Exit::ExitFailure(
      disposed_defect("ManagedRuntime::build"),
    )
  }
  if self.built {
    return @Concurrent.Exit::ExitSuccess(self.ctx)
  }
  match self.build_failure {
    Some(cause) => return @Concurrent.Exit::ExitFailure(cause)
    None => ()
  }
  if self.building {
    ignore(self.build_gate.wait())
    if self.built {
      return @Concurrent.Exit::ExitSuccess(self.ctx)
    }
    if self.disposed {
      return @Concurrent.Exit::ExitFailure(
        disposed_defect("ManagedRuntime::build"),
      )
    }
    match self.build_failure {
      Some(cause) => return @Concurrent.Exit::ExitFailure(cause)
      None =>
        return @Concurrent.Exit::ExitFailure(
          disposed_defect("ManagedRuntime::build"),
        )
    }
  }
  self.building = true
  let result = match self.layer.build_scoped(self.root_scope, memo=self._memo) {
    ExitSuccess(ctx) => {
      self.ctx = ctx
      self.built = true
      @Concurrent.Exit::ExitSuccess(ctx)
    }
    ExitFailure(cause) => {
      let cfs = close_scope_protected(
        self.root_scope,
        cause_exit_status(cause),
        self.cleanup_timeout_ms,
      )
      let mut full = cause
      for cf in cfs {
        full = full.append_reason(Cleanup(cf))
      }
      self.build_failure = Some(full)
      @Concurrent.Exit::ExitFailure(full)
    }
  }
  self.building = false
  ignore(self.build_gate.succeed(()))
  result
}

///|
/// Return the constructed `Context` owned by this `ManagedRuntime`.
pub fn[E] ManagedRuntime::context(self : ManagedRuntime[E]) -> Context {
  self.ctx
}

///|
/// Return the `@Async.Env` owned by this `ManagedRuntime`.
pub fn[E] ManagedRuntime::env(self : ManagedRuntime[E]) -> @Async.Env {
  self.runtime_env
}

///|
/// Retrieve the typed service bound to `tag` from this runtime's `Context`, or `None` if absent.
pub fn[E, S] ManagedRuntime::service(
  self : ManagedRuntime[E],
  tag : ServiceTag[S],
) -> S? {
  self.ctx.get(tag)
}

///|
/// Retrieve the typed service bound to `tag` from this runtime's `Context`,
/// returning `Err("missing service: ...")` if absent.
pub fn[E, S] ManagedRuntime::require_service(
  self : ManagedRuntime[E],
  tag : ServiceTag[S],
) -> Result[S, String] {
  self.ctx.require(tag)
}

///|
fn[A, E] disposed_outcome() -> @Concurrent.Outcome[A, E] {
  @Concurrent.Outcome::die({
    message: "ManagedRuntime disposed",
    location: "ManagedRuntime",
  })
}

///|
/// Convert a layer build failure ~Cause[E]~ into the run's ~Outcome[A, E]~. Typed
/// failures are preserved when the layer error type is the run error type (the common
/// case, e.g. both ~String~); otherwise they surface as defects carrying the error text.
fn[A, E] build_failure_outcome(
  cause : @Concurrent.Cause[E],
) -> @Concurrent.Outcome[A, E] {
  let cleanups = cause.all_cleanup_failures()
  match cause.first_failure() {
    Some(e) =>
      if cleanups.is_empty() {
        @Concurrent.Outcome::Failure(e)
      } else {
        @Concurrent.Outcome::FailureWithCleanup(e, cleanups)
      }
    None => {
      let defects = cause.all_defects()
      if !defects.is_empty() {
        @Concurrent.Outcome::Defect(defects[0])
      } else {
        let interrupts = cause.all_interrupts()
        if !interrupts.is_empty() {
          @Concurrent.Outcome::Interrupted(interrupts[0])
        } else {
          @Concurrent.Outcome::Defect({
            message: "ManagedRuntime layer build failed",
            location: "ManagedRuntime build",
          })
        }
      }
    }
  }
}

///|
/// Execute an async computation `f(ctx, env)` against this runtime's `Context` and `@Async.Env`.
/// Interrupts cleanly if the runtime has already been disposed or the coroutine is cancelled.
/// When the context holds a `supervisor_tag` supervisor (see `SupervisorLayer::layer`),
/// the run is reported to it as `"ManagedRuntime::run"`.
pub async fn[E, A] ManagedRuntime::run(
  self : ManagedRuntime[E],
  f : async (Context, @Async.Env) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  if self.disposed {
    return disposed_outcome()
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("ManagedRuntime::run cancelled before start"),
    )
  }
  match self.build() {
    ExitSuccess(_) => ()
    ExitFailure(cause) =>
      return if self.disposed {
        disposed_outcome()
      } else {
        build_failure_outcome(cause)
      }
  }
  let body = async fn() -> @Concurrent.Outcome[A, E] noraise {
    match
      (@async.handle_cancellation(() => f(self.ctx, self.runtime_env)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "ManagedRuntime::run raised: \{@debug.to_string(err)}",
              location: "ManagedRuntime::run",
            }),
          )
      }) {
      Some(out) => out
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("ManagedRuntime::run cancelled"),
        )
    }
  }
  match self.ctx.get(supervisor_tag) {
    Some(sup) => sup.supervise("ManagedRuntime::run", () => body())
    None => body()
  }
}

///|
/// Construct and execute a lazy `@Async.Task[A, E]` using this runtime's `Context` and `@Async.Env`.
/// Interrupts cleanly if the runtime has already been disposed or the coroutine is cancelled.
/// Reported to the context's `supervisor_tag` supervisor, if any, as `"ManagedRuntime::run_task"`.
pub async fn[E, A] ManagedRuntime::run_task(
  self : ManagedRuntime[E],
  make_task : (Context, @Async.Env) -> @Async.Task[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  if self.disposed {
    return @Concurrent.Exit::from_outcome(disposed_outcome())
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("ManagedRuntime::run_task cancelled before start"),
    )
  }
  match self.build() {
    ExitSuccess(_) => ()
    ExitFailure(cause) =>
      return @Concurrent.Exit::from_outcome(
        if self.disposed {
          disposed_outcome()
        } else {
          build_failure_outcome(cause)
        },
      )
  }
  let task = supervised_runtime_task(
    self.ctx,
    make_task(self.ctx, self.runtime_env),
    "ManagedRuntime::run_task",
  )
  task.run()
}

///|
/// Wrap `task` with the `supervisor_tag` supervisor of `ctx`, if any.
fn[A, E] supervised_runtime_task(
  ctx : Context,
  task : @Async.Task[A, E],
  name : String,
) -> @Async.Task[A, E] {
  match ctx.get(supervisor_tag) {
    Some(sup) => task.with_supervisor(sup, name~)
    None => task
  }
}

///|
/// Fork a lazy `@Async.Task[A, E]` into `group`, bound to this runtime's dedicated fiber scope
/// so disposing the runtime interrupts and awaits all in-flight fibers before closing layers.
/// Reported to the context's `supervisor_tag` supervisor, if any, as `"ManagedRuntime::fork_task"`.
pub fn[E, A] ManagedRuntime::fork_task(
  self : ManagedRuntime[E],
  group : @async.TaskGroup,
  make_task : (Context, @Async.Env) -> @Async.Task[A, E],
) -> Result[@Async.Fiber[A, E], String] {
  if self.disposed || self.fiber_scope.is_closed() {
    return Err("ManagedRuntime has been disposed")
  }
  let env = self.runtime_env
  @Async.Fiber::fork_in(group, self.fiber_scope, () => {
    // The layer is built lazily: the first fork builds it inside the forked fiber.
    match self.build() {
      ExitSuccess(ctx) =>
        supervised_runtime_task(
          ctx,
          make_task(ctx, env),
          "ManagedRuntime::fork_task",
        ).run()
      ExitFailure(cause) =>
        @Concurrent.Exit::from_outcome(
          if self.disposed {
            disposed_outcome()
          } else {
            build_failure_outcome(cause)
          },
        )
    }
  })
}

///|
/// Perform reentrant-safe, idempotent protected LIFO teardown: first interrupts and awaits
/// all in-flight forked fibers while layer services remain live, then closes the root
/// `@Async.AsyncScope`.
///
/// Only the first call tears down and reports cleanup failures; later calls return `[]`.
/// While the first call is still draining in-flight fibers, a concurrent call from a fiber
/// that is not being interrupted waits (cancellably) until the whole teardown has finished,
/// like Effect's `ManagedRuntime.dispose`. A call from an interrupted fiber (such as a
/// managed fiber torn down by this dispose) or made once layer finalizers have started
/// returns `[]` immediately: without fiber-local context such a call cannot be told apart
/// from a reentrant call made by a layer finalizer, for which waiting would deadlock.
pub async fn[E] ManagedRuntime::dispose(
  self : ManagedRuntime[E],
) -> Array[@Concurrent.CleanupFailure] noraise {
  if self.disposing {
    if self.draining_fibers && !@async.is_being_cancelled() {
      ignore(self.teardown_done.wait())
    }
    return []
  }
  if self.disposed && self.root_scope.is_closed() {
    return []
  }
  self.disposed = true
  self.disposing = true
  self.draining_fibers = true
  let fiber_cfs : Array[@Concurrent.CleanupFailure] = if self.fiber_scope.is_closed() {
    []
  } else {
    @async.protect_from_cancel(() => {
      self.fiber_scope.close_parallel(
        @Concurrent.ExitStatus::Interrupted(
          UserRequested("ManagedRuntime disposed"),
        ),
        self.cleanup_timeout_ms,
      )
    }) catch {
      err =>
        [
          {
            resource: "ManagedRuntime.fiber_scope",
            message: "protected fiber scope close raised: \{@debug.to_string(err)}",
            timed_out: false,
          },
        ]
    }
  }
  self.draining_fibers = false
  let root_cfs = if self.root_scope.is_closed() {
    []
  } else {
    close_scope_protected(self.root_scope, Succeeded, self.cleanup_timeout_ms)
  }
  self.disposing = false
  ignore(self.teardown_done.succeed(()))
  if fiber_cfs.is_empty() {
    root_cfs
  } else {
    let all = fiber_cfs.copy()
    for cf in root_cfs {
      all.push(cf)
    }
    all
  }
}

///|
/// Return `true` when this `ManagedRuntime` has been disposed.
pub fn[E] ManagedRuntime::is_disposed(self : ManagedRuntime[E]) -> Bool {
  self.disposed || self.root_scope.is_closed()
}
