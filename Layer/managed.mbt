/// - **Overlay**: raii-async — Managed dynamic layer pools (`LayerMap`), hot-swappable scoped services (`LayerRef`), and long-lived `ManagedRuntime`.

///|
/// Keyed reference-counted dynamic `Layer` pool backed by `@Async.AsyncRcMap[K, Context, E]`.
/// Supports per-key singleflight deduplication, idle TTL expiration, LRU capacity bounds,
/// explicit invalidation, and automatic reverse LIFO resource teardown.
pub struct LayerMap[K, E] {
  priv rc_map : @Async.AsyncRcMap[K, Context, E]
}

///|
/// Create a new `LayerMap[K, E]` that dynamically builds a `Layer[E]` per key `K`,
/// optionally retaining idle entries for `idle_ttl` and bounding idle entries to `capacity`.
#alias(new)
pub fn[K : Eq + Hash, E] LayerMap::make(
  lookup : (K) -> Layer[E],
  idle_ttl? : @Concurrent.Duration,
  capacity? : Int32,
  clock? : @Async.AsyncClock,
  cleanup_timeout_ms? : Int32,
) -> LayerMap[K, E] {
  let clk = match clock {
    Some(c) => c
    None => @Async.AsyncClock::live()
  }
  let timeout_ms = cleanup_timeout_ms.unwrap_or(5000)
  let ttl_fn : ((K) -> @Concurrent.Duration)? = match idle_ttl {
    Some(dur) => Some(_ => dur)
    None => None
  }
  let rc_map = @Async.AsyncRcMap::from_scoped(
    (key, scope) => {
      let layer = lookup(key)
      layer.build_scoped(scope).to_outcome()
    },
    idle_ttl_fn?=ttl_fn,
    capacity?,
    clock=clk,
    cleanup_timeout_ms=timeout_ms,
  )
  { rc_map, }
}

///|
/// Borrow the built `Context` for `key` within `scope`, triggering singleflight build on miss
/// and releasing the reference automatically when `scope` closes.
pub async fn[K : Eq + Hash, E] LayerMap::get_scoped(
  self : LayerMap[K, E],
  scope : @Async.AsyncScope,
  key : K,
) -> @Concurrent.Outcome[Context, E] noraise {
  self.rc_map.get_scoped(scope, key)
}

///|
/// Invalidate and detach `key` from this `LayerMap`. Closes immediately if idle,
/// or when the last active borrower releases. Returns `true` if `key` was present.
pub async fn[K : Eq + Hash, E] LayerMap::invalidate(
  self : LayerMap[K, E],
  key : K,
) -> Bool noraise {
  self.rc_map.invalidate(key)
}

///|
/// Invalidate all keys currently tracked in this `LayerMap`, immediately closing idle entries.
/// Returns the number of invalidated entries.
pub async fn[K, E] LayerMap::invalidate_all(
  self : LayerMap[K, E],
) -> Int32 noraise {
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
/// Hot-swappable scoped service holder backed by `@Async.ScopedRef[S, E]` and `ServiceTag[S]`.
/// Builds replacement layers inside a fresh child scope before atomically swapping and
/// tearing down the previous layer generation via protected LIFO teardown.
pub struct LayerRef[S, E] {
  priv tag : ServiceTag[S]
  priv inner : @Async.ScopedRef[S, E]
}

///|
/// Build `layer` inside a child scope of `owner_scope`, extract service `tag`, and wrap
/// it in a hot-swappable `LayerRef[S, E]`. Cleans up partial resources on build failure.
pub async fn[S, E] LayerRef::from_layer(
  owner_scope : @Async.AsyncScope,
  tag : ServiceTag[S],
  layer : Layer[E],
  cleanup_timeout_ms? : Int32,
) -> @Concurrent.Outcome[LayerRef[S, E], E] noraise {
  let timeout_ms = cleanup_timeout_ms.unwrap_or(5000)
  let res = @Async.ScopedRef::from_acquire(
    owner_scope,
    gen_scope => {
      build_service_from_layer(tag, layer, gen_scope, "LayerRef::from_layer")
    },
    cleanup_timeout_ms=timeout_ms,
  )
  res.map(inner => { tag, inner, })
}

///|
/// Synchronously read the currently installed service instance.
pub fn[S, E] LayerRef::get(self : LayerRef[S, E]) -> S {
  self.inner.get()
}

///|
/// Atomically hot-swap the held service by building `layer` in a fresh child scope,
/// installing the new service, and tearing down the previous generation's scope via
/// protected LIFO teardown. Leaves the existing service intact if the new build fails.
pub async fn[S, E] LayerRef::swap_layer(
  self : LayerRef[S, E],
  layer : Layer[E],
) -> @Concurrent.Outcome[S, E] noraise {
  self.inner.set_async(gen_scope => {
    build_service_from_layer(self.tag, layer, gen_scope, "LayerRef::swap_layer")
  })
}

///|
/// Close this `LayerRef` and tear down its active layer generation via protected LIFO teardown.
pub async fn[S, E] LayerRef::close(
  self : LayerRef[S, E],
) -> Array[@Concurrent.CleanupFailure] noraise {
  self.inner.close()
}

///|
/// Long-lived managed runtime owning a root `@Async.AsyncScope`, `MemoMap`,
/// constructed `Context`, and `@Async.Env` with idempotent protected LIFO disposal.
pub struct ManagedRuntime[E] {
  priv root_scope : @Async.AsyncScope
  priv _memo : MemoMap
  priv ctx : Context
  priv runtime_env : @Async.Env
  priv cleanup_timeout_ms : Int32
  priv mut disposed : Bool
  priv dispose_mutex : @async.Mutex
  priv _err_marker : E?
}

///|
/// Build `layer` into a new root `@Async.AsyncScope` and return a long-lived
/// `ManagedRuntime[E]` owning the scope, `MemoMap`, constructed `Context`, and `@Async.Env`.
/// On build failure, closes any partially acquired resources via protected LIFO teardown.
#alias(new)
pub async fn[E] ManagedRuntime::make(
  layer : Layer[E],
  env? : @Async.Env,
  cleanup_timeout_ms? : Int32,
  memo? : MemoMap,
) -> @Concurrent.Exit[ManagedRuntime[E], E] noraise {
  let timeout_ms = cleanup_timeout_ms.unwrap_or(5000)
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::ExitFailure(
      @Concurrent.Cause::interrupt(
        UserRequested("ManagedRuntime::make cancelled before start"),
      ),
    )
  }
  let root_scope = @Async.AsyncScope::new()
  let active_memo = match memo {
    Some(m) => m
    None => MemoMap::new()
  }
  let runtime_env = match env {
    Some(e) => e
    None => @Async.Env::live()
  }
  match layer.build_scoped(root_scope, memo=active_memo) {
    ExitSuccess(ctx) =>
      @Concurrent.Exit::ExitSuccess({
        root_scope,
        _memo: active_memo,
        ctx,
        runtime_env,
        cleanup_timeout_ms: timeout_ms,
        disposed: false,
        dispose_mutex: @async.Mutex(),
        _err_marker: None,
      })
    ExitFailure(cause) => {
      let cfs = close_scope_protected(
        root_scope,
        cause_exit_status(cause),
        timeout_ms,
      )
      let mut full = cause
      for cf in cfs {
        full = full.append_reason(Cleanup(cf))
      }
      @Concurrent.Exit::ExitFailure(full)
    }
  }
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
/// Execute an async computation `f(ctx, env)` against this runtime's `Context` and `@Async.Env`.
/// Interrupts cleanly if the runtime has already been disposed or the coroutine is cancelled.
pub async fn[E, A, E2] ManagedRuntime::run(
  self : ManagedRuntime[E],
  f : async (Context, @Async.Env) -> @Concurrent.Outcome[A, E2],
) -> @Concurrent.Outcome[A, E2] noraise {
  if self.disposed || self.root_scope.is_closed() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("ManagedRuntime has been disposed"),
    )
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("ManagedRuntime::run cancelled before start"),
    )
  }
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

///|
/// Construct and execute a lazy `@Async.Task[A, E2]` using this runtime's `Context` and `@Async.Env`.
/// Interrupts cleanly if the runtime has already been disposed or the coroutine is cancelled.
pub async fn[E, A, E2] ManagedRuntime::run_task(
  self : ManagedRuntime[E],
  make_task : (Context, @Async.Env) -> @Async.Task[A, E2],
) -> @Concurrent.Exit[A, E2] noraise {
  if self.disposed || self.root_scope.is_closed() {
    return @Concurrent.Exit::interrupt(
      UserRequested("ManagedRuntime has been disposed"),
    )
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("ManagedRuntime::run_task cancelled before start"),
    )
  }
  let task = make_task(self.ctx, self.runtime_env)
  task.run()
}

///|
/// Fork a lazy `@Async.Task[A, E2]` into `group`, bound to this runtime's root `@Async.AsyncScope`
/// so disposing the runtime automatically interrupts the forked fiber.
pub fn[E, A, E2] ManagedRuntime::fork_task(
  self : ManagedRuntime[E],
  group : @async.TaskGroup,
  make_task : (Context, @Async.Env) -> @Async.Task[A, E2],
) -> Result[@Async.Fiber[A, E2], String] {
  if self.disposed || self.root_scope.is_closed() {
    return Err("ManagedRuntime has been disposed")
  }
  let ctx = self.ctx
  let env = self.runtime_env
  @Async.Fiber::fork_in(group, self.root_scope, () => make_task(ctx, env).run())
}

///|
/// Perform idempotent protected LIFO teardown of this runtime's root `@Async.AsyncScope`.
/// Subsequent calls after disposal return an empty array without re-running finalizers.
pub async fn[E] ManagedRuntime::dispose(
  self : ManagedRuntime[E],
) -> Array[@Concurrent.CleanupFailure] noraise {
  self.disposed = true
  let mut locked = false
  @async.protect_from_cancel(() => {
    self.dispose_mutex.acquire()
    locked = true
  }) catch {
    _ => ()
  }
  if locked {
    defer self.dispose_mutex.release()
    if self.root_scope.is_closed() {
      return []
    }
    return close_scope_protected(
      self.root_scope,
      Succeeded,
      self.cleanup_timeout_ms,
    )
  }
  if self.root_scope.is_closed() {
    []
  } else {
    close_scope_protected(self.root_scope, Succeeded, self.cleanup_timeout_ms)
  }
}

///|
/// Return `true` when this `ManagedRuntime` has been disposed.
pub fn[E] ManagedRuntime::is_disposed(self : ManagedRuntime[E]) -> Bool {
  self.disposed || self.root_scope.is_closed()
}
