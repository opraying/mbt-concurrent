/// - **Overlay**: raii-async — Singleflight `MemoMap` DAG deduplication and exit-aware scoped `Layer[E]` dependency graph builder.

///|
let next_layer_id : Ref[UInt64] = { val: 1UL, }

///|
let next_memo_entry_id : Ref[UInt64] = { val: 1UL, }

///|
priv struct MemoEntry {
  entry_id : UInt64
  owner_memo : MemoMap
  layer_id : UInt64
  gate : @Async.Deferred[Unit, String]
  project : Ref[(() -> Unit)?]
  entry_scope : @Async.AsyncScope
  mut succeeded : Bool
  mut ref_count : Int32
}

///|
/// Singleflight DAG memoization table keyed by layer identity with cross-scope reference counting.
/// Ensures shared diamond dependencies build **exactly once** even under concurrent `merge` / `merge_all`,
/// keeps shared services alive across sibling scopes until the last referencing scope closes,
/// and evicts failed/died/interrupted entries so retries rebuild cleanly.
pub struct MemoMap {
  priv parent : MemoMap?
  priv entries : Map[UInt64, MemoEntry]
  priv mut build_count_val : Int32
}

///|
/// Create a new empty `MemoMap`.
#alias(make)
pub fn MemoMap::new() -> MemoMap {
  { parent: None, entries: Map([]), build_count_val: 0, }
}

///|
/// Create a child `MemoMap` that reuses layers already memoized in `self`
/// while isolating newly built layers to the child map.
pub fn MemoMap::fork(self : MemoMap) -> MemoMap {
  { parent: Some(self), entries: Map([]), build_count_val: 0, }
}

///|
fn MemoMap::find_entry(self : MemoMap, id : UInt64) -> MemoEntry? {
  match self.entries.get(id) {
    Some(entry) => Some(entry)
    None =>
      match self.parent {
        Some(p) => p.find_entry(id)
        None => None
      }
  }
}

///|
/// Return the number of unique layers currently memoized in this `MemoMap`.
pub fn MemoMap::size(self : MemoMap) -> Int32 {
  self.entries.length()
}

///|
/// Return the total number of non-deduplicated layer builds executed through this `MemoMap`.
pub fn MemoMap::build_count(self : MemoMap) -> Int32 {
  self.build_count_val
}

///|
/// Clear all cached entries from this `MemoMap`.
pub fn MemoMap::clear(self : MemoMap) -> Unit {
  self.entries.clear()
}

///|
/// Composable, exit-aware dependency graph recipe building a typed `Context` with error type `E`.
/// Supports singleflight DAG deduplication via `MemoMap` and automatic LIFO resource teardown via `@Async.AsyncScope`.
pub struct Layer[E] {
  priv id : UInt64
  priv memoize : Bool
  priv memo_slot : Ref[@Concurrent.Exit[Context, E]?]
  priv build : async (Context, @Async.AsyncScope, MemoMap) -> @Concurrent.Exit[
    Context,
    E,
  ]
}

///|
fn[E] make_layer(
  build : async (Context, @Async.AsyncScope, MemoMap) -> @Concurrent.Exit[
    Context,
    E,
  ],
  memoize~ : Bool = true,
) -> Layer[E] {
  let id = next_layer_id.val
  next_layer_id.val = id + 1UL
  { id, memoize, memo_slot: { val: None, }, build, }
}

///|
/// Return the unique identity of this `Layer`.
pub fn[E] Layer::id(self : Layer[E]) -> UInt64 {
  self.id
}

///|
/// Return `true` when this layer's internal memo projection slot holds `None`.
pub fn[E] Layer::is_memo_slot_empty(self : Layer[E]) -> Bool {
  self.memo_slot.val is None
}

///|
fn[E] Layer::read_projected(
  self : Layer[E],
  project : (() -> Unit)?,
) -> @Concurrent.Exit[Context, E] {
  self.memo_slot.val = None
  defer {
    self.memo_slot.val = None
  }
  match project {
    Some(p) => {
      p()
      match self.memo_slot.val {
        Some(exit) => exit
        None =>
          @Concurrent.Exit::ExitFailure(
            @Concurrent.Cause::die({
              message: "memo projection did not populate slot for layer #\{self.id}",
              location: "Layer::read_projected",
            }),
          )
      }
    }
    None =>
      @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::die({
          message: "memo entry missing projection for layer #\{self.id}",
          location: "Layer::read_projected",
        }),
      )
  }
}

///|
async fn MemoEntry::attach_to_scope(
  self : MemoEntry,
  scope : @Async.AsyncScope,
) -> Unit noraise {
  self.ref_count = self.ref_count + 1
  ignore(
    scope.add_finalizer_or_run("memo-layer-#\{self.layer_id}", exit_status => {
      self.ref_count = self.ref_count - 1
      if self.ref_count == 0 {
        match self.owner_memo.entries.get(self.layer_id) {
          Some(cur) if cur.entry_id == self.entry_id =>
            self.owner_memo.entries.remove(self.layer_id)
          _ => ()
        }
        // Unbounded per-finalizer: each `Layer::scoped` release enforces its own
        // `cleanup_timeout_ms`; a fixed bound here would silently override it.
        let cfs = close_scope_protected(self.entry_scope, exit_status, 0)
        if cfs.is_empty() {
          Ok(())
        } else {
          let msgs : Array[String] = []
          for cf in cfs {
            msgs.push("\{cf.resource}: \{cf.message}")
          }
          Err(msgs.join("; "))
        }
      } else {
        Ok(())
      }
    }),
  )
}

///|
async fn[E] MemoMap::get_or_build(
  self : MemoMap,
  layer : Layer[E],
  input : Context,
  scope : @Async.AsyncScope,
) -> @Concurrent.Exit[Context, E] noraise {
  if !layer.memoize {
    let child_scope = match scope.fork() {
      Ok(c) => c
      Err(_) => scope
    }
    let exit : @Concurrent.Exit[Context, E] = match
      (@async.handle_cancellation(() => (layer.build)(input, child_scope, self)) catch {
        err =>
          Some(
            @Concurrent.Exit::ExitFailure(
              @Concurrent.Cause::die({
                message: "layer build raised: \{@debug.to_string(err)}",
                location: "MemoMap::get_or_build",
              }),
            ),
          )
      }) {
      Some(exit) => exit
      None =>
        @Concurrent.Exit::ExitFailure(
          @Concurrent.Cause::interrupt(UserRequested("layer build cancelled")),
        )
    }
    if exit is ExitFailure(cause) && !physical_equal(child_scope, scope) {
      let cfs = close_scope_protected(child_scope, cause_exit_status(cause), 0)
      let mut full = cause
      for cf in cfs {
        full = full.append_reason(Cleanup(cf))
      }
      return @Concurrent.Exit::ExitFailure(full)
    }
    return exit
  }
  for ;; {
    match self.find_entry(layer.id) {
      Some(existing) => {
        let wait_res = existing.gate.wait()
        match wait_res {
          ExitSuccess(_) => {
            if !existing.succeeded {
              return layer.read_projected(existing.project.val)
            }
            if existing.entry_scope.is_closed() {
              continue
            }
            existing.attach_to_scope(scope)
            return layer.read_projected(existing.project.val)
          }
          ExitFailure(_) =>
            return @Concurrent.Exit::ExitFailure(
              @Concurrent.Cause::interrupt(
                UserRequested("memoized layer wait cancelled"),
              ),
            )
        }
      }
      None => {
        let entry_id = next_memo_entry_id.val
        next_memo_entry_id.val = entry_id + 1UL
        let entry_scope = @Async.AsyncScope::new()
        let entry : MemoEntry = {
          entry_id,
          owner_memo: self,
          layer_id: layer.id,
          gate: @Async.Deferred::new(),
          project: { val: None, },
          entry_scope,
          succeeded: false,
          ref_count: 0,
        }
        self.entries[layer.id] = entry
        self.build_count_val = self.build_count_val + 1
        defer (if !entry.gate.is_done() {
          let cancel_exit : @Concurrent.Exit[Context, E] = @Concurrent.Exit::ExitFailure(
            @Concurrent.Cause::interrupt(
              UserRequested("memoized layer leader cancelled"),
            ),
          )
          entry.succeeded = false
          entry.project.val = Some(() => layer.memo_slot.val = Some(cancel_exit))
          match self.entries.get(layer.id) {
            Some(cur) if cur.entry_id == entry_id =>
              self.entries.remove(layer.id)
            _ => ()
          }
          ignore(entry.gate.succeed(()))
        })
        let exit : @Concurrent.Exit[Context, E] = match
          (@async.handle_cancellation(() => {
            (layer.build)(input, entry_scope, self)
          }) catch {
            err =>
              Some(
                @Concurrent.Exit::ExitFailure(
                  @Concurrent.Cause::die({
                    message: "layer build raised: \{@debug.to_string(err)}",
                    location: "MemoMap::get_or_build",
                  }),
                ),
              )
          }) {
          Some(e) => e
          None =>
            @Concurrent.Exit::ExitFailure(
              @Concurrent.Cause::interrupt(
                UserRequested("memoized layer build cancelled"),
              ),
            )
        }
        match exit {
          ExitSuccess(_) => {
            entry.succeeded = true
            entry.project.val = Some(() => layer.memo_slot.val = Some(exit))
            entry.attach_to_scope(scope)
            ignore(entry.gate.succeed(()))
            return exit
          }
          ExitFailure(cause) => {
            let cfs = close_scope_protected(
              entry_scope,
              cause_exit_status(cause),
              0,
            )
            let mut full = cause
            for cf in cfs {
              full = full.append_reason(Cleanup(cf))
            }
            let final_exit : @Concurrent.Exit[Context, E] = @Concurrent.Exit::ExitFailure(
              full,
            )
            entry.succeeded = false
            entry.project.val = Some(() => {
              layer.memo_slot.val = Some(final_exit)
            })
            match self.entries.get(layer.id) {
              Some(cur) if cur.entry_id == entry_id =>
                self.entries.remove(layer.id)
              _ => ()
            }
            ignore(entry.gate.succeed(()))
            return final_exit
          }
        }
      }
    }
  }
}

///|
/// Construct a `Layer[E]` that produces an empty `Context`.
pub fn[E] Layer::empty() -> Layer[E] {
  make_layer((_input, _scope, _memo) => {
    @Concurrent.Exit::ExitSuccess(Context::empty())
  })
}

///|
/// Construct a `Layer[E]` that fails with domain error `err`.
pub fn[E] Layer::fail(err : E) -> Layer[E] {
  make_layer((_input, _scope, _memo) => {
    @Concurrent.Exit::ExitFailure(@Concurrent.Cause::fail(err))
  })
}

///|
/// Construct a `Layer[E]` that fails with a lossless `@Concurrent.Cause[E]`.
pub fn[E] Layer::fail_cause(cause : @Concurrent.Cause[E]) -> Layer[E] {
  make_layer((_input, _scope, _memo) => @Concurrent.Exit::ExitFailure(cause))
}

///|
/// Construct a `Layer[E]` succeeding immediately with `(tag, value)`.
pub fn[S, E] Layer::succeed(tag : ServiceTag[S], value : S) -> Layer[E] {
  make_layer((_input, _scope, _memo) => {
    @Concurrent.Exit::ExitSuccess(Context::make(tag, value))
  })
}

///|
/// Construct a `Layer[E]` lazily evaluating `make()` synchronously when built.
pub fn[S, E] Layer::sync(tag : ServiceTag[S], make : () -> S) -> Layer[E] {
  make_layer((_input, _scope, _memo) => {
    @Concurrent.Exit::ExitSuccess(Context::make(tag, make()))
  })
}

///|
/// Construct a fallible synchronous `Layer[E]` reading input `Context` and returning `Outcome[S, E]`.
pub fn[S, E] Layer::sync_outcome(
  tag : ServiceTag[S],
  make : (Context) -> @Concurrent.Outcome[S, E],
) -> Layer[E] {
  make_layer((input, _scope, _memo) => {
    @Concurrent.Exit::from_outcome(make(input)).map(v => Context::make(tag, v))
  })
}

///|
/// Construct an async `Layer[E]` that builds service `S` from the incoming `Context`.
#alias(make)
#alias(effect)
pub fn[S, E] Layer::from_async(
  tag : ServiceTag[S],
  build : async (Context) -> @Concurrent.Outcome[S, E],
) -> Layer[E] {
  make_layer((input, _scope, _memo) => {
    let out = match
      (@async.handle_cancellation(() => build(input)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "Layer::from_async raised: \{@debug.to_string(err)}",
              location: "Layer::from_async",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("Layer::from_async cancelled"),
        )
    }
    @Concurrent.Exit::from_outcome(out).map(v => Context::make(tag, v))
  })
}

///|
/// Construct a `Layer[E]` that loads a typed service `S` from `config` using `provider`,
/// mapping any `@Config.ConfigError` into `E` via `map_err`.
pub fn[S, E] Layer::from_config(
  tag : ServiceTag[S],
  config : @Config.Config[S],
  provider : @Config.ConfigProvider,
  map_err : (@Config.ConfigError) -> E,
) -> Layer[E] {
  make_layer((_input, _scope, _memo) => {
    match config.load(provider) {
      Ok(v) => @Concurrent.Exit::succeed(Context::make(tag, v))
      Err(err) => @Concurrent.Exit::fail(map_err(err))
    }
  })
}

///|
/// Construct a resource-managed `Layer[E]` whose acquisition is shielded from cancellation
/// via `AsyncScope::acquire_release` and whose `release` finalizer runs in reverse LIFO
/// topological order when the scope closes. `release` is bounded by `cleanup_timeout_ms`
/// (`<= 0` disables the bound); on timeout it is cancelled and a `CleanupFailure` is
/// reported for this layer.
pub fn[S, E] Layer::scoped(
  tag : ServiceTag[S],
  acquire : async (Context) -> @Concurrent.Outcome[S, E],
  release : async (S, @Concurrent.ExitStatus) -> Result[Unit, String],
  cleanup_timeout_ms~ : Int32 = 5000,
) -> Layer[E] {
  let bounded_release = async fn(
    s : S,
    exit : @Concurrent.ExitStatus,
  ) -> Result[Unit, String] {
    if cleanup_timeout_ms <= 0 {
      return release(s, exit)
    }
    let out : @Concurrent.Outcome[Unit, String] = @Async.timeout(
      cleanup_timeout_ms,
      () => {
        match release(s, exit) {
          Ok(_) => @Concurrent.Outcome::Success(())
          Err(msg) => @Concurrent.Outcome::Failure(msg)
        }
      },
    )
    match out {
      Success(_) => Ok(())
      Failure(msg) | FailureWithCleanup(msg, _) => Err(msg)
      Interrupted(TimedOut(_)) | InterruptedWithCleanup(TimedOut(_), _) =>
        Err("release of '\{tag.name}' timed out after \{cleanup_timeout_ms}ms")
      Interrupted(r) | InterruptedWithCleanup(r, _) =>
        Err("release of '\{tag.name}' interrupted: \{r}")
      Defect(d) => Err(d.message)
    }
  }
  make_layer((input, scope, _memo) => {
    let out = scope.acquire_release(
      tag.name,
      () => acquire(input),
      bounded_release,
      cleanup_timeout_ms~,
    )
    @Concurrent.Exit::from_outcome(out).map(v => Context::make(tag, v))
  })
}

///|
/// Construct a `Layer[E]` directly from an async builder receiving `(input_context, scope)`
/// and producing an arbitrary `Context`.
#alias(effect_context)
pub fn[E] Layer::from_context(
  build : async (Context, @Async.AsyncScope) -> @Concurrent.Outcome[Context, E],
) -> Layer[E] {
  make_layer((input, scope, _memo) => {
    let out = match
      (@async.handle_cancellation(() => build(input, scope)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "Layer::from_context raised: \{@debug.to_string(err)}",
              location: "Layer::from_context",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("Layer::from_context cancelled"),
        )
    }
    @Concurrent.Exit::from_outcome(out)
  })
}

///|
/// Provide `dependency`'s output `Context` as input to `self`.
/// `dependency` is built first (registering its scoped finalizers first), then `self`
/// is built with `input.merge(dep_ctx)` so `self`'s finalizers close before `dependency`'s.
pub fn[E] Layer::provide(self : Layer[E], dependency : Layer[E]) -> Layer[E] {
  make_layer((input, scope, memo) => {
    match memo.get_or_build(dependency, input, scope) {
      ExitFailure(cause) => @Concurrent.Exit::ExitFailure(cause)
      ExitSuccess(dep_ctx) => {
        let combined_input = input.merge(dep_ctx)
        memo.get_or_build(self, combined_input, scope)
      }
    }
  })
}

///|
/// Like `provide`, but retains both `dependency`'s and `self`'s services in the output `Context`.
pub fn[E] Layer::provide_merge(
  self : Layer[E],
  dependency : Layer[E],
) -> Layer[E] {
  make_layer((input, scope, memo) => {
    match memo.get_or_build(dependency, input, scope) {
      ExitFailure(cause) => @Concurrent.Exit::ExitFailure(cause)
      ExitSuccess(dep_ctx) => {
        let combined_input = input.merge(dep_ctx)
        match memo.get_or_build(self, combined_input, scope) {
          ExitFailure(cause) => @Concurrent.Exit::ExitFailure(cause)
          ExitSuccess(self_ctx) =>
            @Concurrent.Exit::ExitSuccess(dep_ctx.merge(self_ctx))
        }
      }
    }
  })
}

///|
/// Build `self` and `other` concurrently (sharing `MemoMap` singleflight deduplication)
/// and merge their output `Context`s, or combine their failure `Cause[E]`s losslessly.
pub fn[E] Layer::merge(self : Layer[E], other : Layer[E]) -> Layer[E] {
  Layer::merge_all([self, other][:])
}

///|
/// Build all `layers` concurrently using the shared `MemoMap` (so diamond dependencies build
/// exactly once) and merge their output `Context`s in left-to-right order.
/// If any layers fail, combines all failure causes in slice order without loss.
pub fn[E] Layer::merge_all(layers : ArrayView[Layer[E]]) -> Layer[E] {
  let copied : Array[Layer[E]] = []
  for l in layers {
    copied.push(l)
  }
  make_layer((input, scope, memo) => {
    let n = copied.length()
    if n == 0 {
      return @Concurrent.Exit::ExitSuccess(Context::empty())
    }
    if n == 1 {
      return memo.get_or_build(copied[0], input, scope)
    }
    let slots : Array[@Concurrent.Exit[Context, E]?] = Array::make(n, None)
    // Fail fast like Effect's concurrent `mergeAll`: the first layer that fails cancels
    // the remaining builds (their partial resources are released by `get_or_build`)
    // instead of waiting for, or hanging on, slow siblings.
    let fail_fast_trigger : Ref[Int32] = { val: -1, }
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        for i in 0..<n {
          let idx = i
          let l = copied[idx]
          group.spawn_bg(() => {
            let exit = memo.get_or_build(l, input, scope)
            slots[idx] = Some(exit)
            if exit is ExitFailure(_) && fail_fast_trigger.val < 0 {
              fail_fast_trigger.val = idx
              group.return_immediately()
            }
          })
        }
      })
    }) catch {
      _ => None
    }
    let mut merged = Context::empty()
    let mut combined_cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
    let mut has_failure = false
    let trigger = fail_fast_trigger.val
    for idx, s in slots {
      match s {
        Some(ExitSuccess(ctx)) => merged = merged.merge(ctx)
        // Siblings interrupted by the fail-fast above are not failures of their own.
        Some(ExitFailure(cause)) if trigger >= 0 &&
          idx != trigger &&
          cause.is_interrupted_only() => has_failure = true
        Some(ExitFailure(cause)) => {
          has_failure = true
          combined_cause = combined_cause.combine(cause)
        }
        None if trigger >= 0 => has_failure = true
        None => {
          has_failure = true
          combined_cause = combined_cause.append_reason(
            Interrupt(UserRequested("Layer::merge_all cancelled")),
          )
        }
      }
    }
    if has_failure {
      @Concurrent.Exit::ExitFailure(combined_cause)
    } else {
      @Concurrent.Exit::ExitSuccess(merged)
    }
  })
}

///|
/// Transform the typed domain error of this `Layer` while preserving inner memoization identity.
pub fn[E, E2] Layer::map_error(self : Layer[E], f : (E) -> E2) -> Layer[E2] {
  make_layer((input, scope, memo) => {
    memo.get_or_build(self, input, scope).map_error(f)
  })
}

///|
/// Recover from a typed failure in `self` by closing any partially acquired resources from
/// `self`'s child scope and building `fallback()` instead. External interruption is not recovered.
pub fn[E, E2] Layer::or_else(
  self : Layer[E],
  fallback : () -> Layer[E2],
) -> Layer[E2] {
  make_layer((input, scope, memo) => {
    let child_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return @Concurrent.Exit::ExitFailure(
          @Concurrent.Cause::die({
            message: "Layer::or_else failed to fork child scope: \{msg}",
            location: "Layer::or_else",
          }),
        )
    }
    let attempt_memo = memo.fork()
    match attempt_memo.get_or_build(self, input, child_scope) {
      ExitSuccess(ctx) => @Concurrent.Exit::ExitSuccess(ctx)
      ExitFailure(cause) => {
        let cfs = close_scope_protected(
          child_scope,
          @Concurrent.ExitStatus::Failed("layer or_else primary failed"),
          0,
        )
        let all_cfs : Array[@Concurrent.CleanupFailure] = []
        for cf in cause.all_cleanup_failures() {
          all_cfs.push(cf)
        }
        for cf in cfs {
          all_cfs.push(cf)
        }
        if cause.has_interrupt() {
          let mut int_cause : @Concurrent.Cause[E2] = @Concurrent.Cause::empty()
          for r in cause.all_interrupts() {
            int_cause = int_cause.append_reason(Interrupt(r))
          }
          for cf in all_cfs {
            int_cause = int_cause.append_reason(Cleanup(cf))
          }
          @Concurrent.Exit::ExitFailure(int_cause)
        } else {
          match memo.get_or_build(fallback(), input, scope) {
            ExitSuccess(ctx) =>
              if all_cfs.is_empty() {
                @Concurrent.Exit::ExitSuccess(ctx)
              } else {
                let mut cleanup_cause : @Concurrent.Cause[E2] = @Concurrent.Cause::empty()
                for cf in all_cfs {
                  cleanup_cause = cleanup_cause.append_reason(Cleanup(cf))
                }
                @Concurrent.Exit::ExitFailure(cleanup_cause)
              }
            ExitFailure(fb_cause) => {
              let mut full_cause = fb_cause
              for cf in all_cfs {
                full_cause = full_cause.append_reason(Cleanup(cf))
              }
              @Concurrent.Exit::ExitFailure(full_cause)
            }
          }
        }
      }
    }
  })
}

///|
/// Disable memoization for `self` so every build creates a fresh instance using an isolated `MemoMap`.
pub fn[E] Layer::fresh(self : Layer[E]) -> Layer[E] {
  make_layer(memoize=false, (input, scope, _outer_memo) => {
    let fresh_memo = MemoMap::new()
    fresh_memo.get_or_build(self, input, scope)
  })
}

///|
fn[E] cause_exit_status(cause : @Concurrent.Cause[E]) -> @Concurrent.ExitStatus {
  let out : @Concurrent.Outcome[Unit, E] = @Concurrent.Outcome::from_cause(
    cause,
  )
  out.exit_status()
}

///|
async fn close_scope_protected(
  scope : @Async.AsyncScope,
  exit : @Concurrent.ExitStatus,
  cleanup_timeout_ms : Int32,
) -> Array[@Concurrent.CleanupFailure] noraise {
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
/// Dynamically construct an inner `Layer[E]` from the input `Context` and build it
/// inside the same `@Async.AsyncScope` and `MemoMap`.
pub fn[E] Layer::unwrap(
  build_layer : async (Context) -> @Concurrent.Outcome[Layer[E], E],
) -> Layer[E] {
  make_layer((input, scope, memo) => {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("Layer::unwrap cancelled before start"),
        ),
      )
    }
    let out = match
      (@async.handle_cancellation(() => build_layer(input)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "Layer::unwrap raised: \{@debug.to_string(err)}",
              location: "Layer::unwrap",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("Layer::unwrap cancelled"),
        )
    }
    match @Concurrent.Exit::from_outcome(out) {
      ExitSuccess(inner_layer) => memo.get_or_build(inner_layer, input, scope)
      ExitFailure(cause) => @Concurrent.Exit::ExitFailure(cause)
    }
  })
}

///|
/// Observe the successfully built `Context` of this `Layer` with an async callback
/// without modifying the output `Context`. Does not run if the layer fails.
pub fn[E] Layer::tap(self : Layer[E], f : async (Context) -> Unit) -> Layer[E] {
  make_layer((input, scope, memo) => {
    match memo.get_or_build(self, input, scope) {
      ExitFailure(cause) => @Concurrent.Exit::ExitFailure(cause)
      ExitSuccess(ctx) => {
        if @async.is_being_cancelled() {
          return @Concurrent.Exit::ExitFailure(
            @Concurrent.Cause::interrupt(
              UserRequested("Layer::tap cancelled before callback"),
            ),
          )
        }
        match
          (@async.handle_cancellation(() => {
            f(ctx)
            @Concurrent.Exit::ExitSuccess(ctx)
          }) catch {
            err =>
              Some(
                @Concurrent.Exit::ExitFailure(
                  @Concurrent.Cause::die({
                    message: "Layer::tap callback raised: \{@debug.to_string(err)}",
                    location: "Layer::tap",
                  }),
                ),
              )
          }) {
          Some(ex) => ex
          None =>
            @Concurrent.Exit::ExitFailure(
              @Concurrent.Cause::interrupt(
                UserRequested("Layer::tap callback cancelled"),
              ),
            )
        }
      }
    }
  })
}

///|
/// Observe a build failure `@Concurrent.Cause[E]` with an async callback without altering
/// the failure exit. Does not run if the layer succeeds.
#alias(tap_cause)
pub fn[E] Layer::tap_error(
  self : Layer[E],
  f : async (@Concurrent.Cause[E]) -> Unit,
) -> Layer[E] {
  make_layer((input, scope, memo) => {
    match memo.get_or_build(self, input, scope) {
      ExitSuccess(ctx) => @Concurrent.Exit::ExitSuccess(ctx)
      ExitFailure(cause) => {
        let res = @async.handle_cancellation(() => f(cause)) catch {
          _ => Some(())
        }
        if res is None || @async.is_being_cancelled() {
          @Concurrent.Exit::ExitFailure(
            cause.append_reason(
              Interrupt(UserRequested("Layer::tap_error cancelled")),
            ),
          )
        } else {
          @Concurrent.Exit::ExitFailure(cause)
        }
      }
    }
  })
}

///|
/// Retry failed builds of this `Layer[E]` according to `schedule`, closing any partially
/// acquired child `@Async.AsyncScope` between attempts via protected LIFO teardown so
/// zero resources leak. Defects and pure interruptions are never retried; a typed
/// failure next to an interruption is (Effect's `findRecoverableError`).
pub fn[E, Out] Layer::retry(
  self : Layer[E],
  schedule : @Schedule.StepSchedule[Out, E],
  clock? : @Async.AsyncClock,
) -> Layer[E] {
  make_layer((input, scope, memo) => {
    let clk = match clock {
      Some(c) => c
      None => @Async.AsyncClock::live()
    }
    let driver = schedule.to_driver()
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::ExitFailure(
          @Concurrent.Cause::interrupt(
            UserRequested("Layer::retry cancelled before attempt"),
          ),
        )
      }
      let child_scope = match scope.fork() {
        Ok(c) => c
        Err(msg) =>
          return @Concurrent.Exit::ExitFailure(
            @Concurrent.Cause::die({
              message: "Layer::retry failed to fork child scope: \{msg}",
              location: "Layer::retry",
            }),
          )
      }
      let attempt_memo = memo.fork()
      match attempt_memo.get_or_build(self, input, child_scope) {
        ExitSuccess(ctx) => return @Concurrent.Exit::ExitSuccess(ctx)
        ExitFailure(cause) => {
          let cfs = close_scope_protected(
            child_scope,
            cause_exit_status(cause),
            5000,
          )
          let mut full_cause = cause
          for cf in cfs {
            full_cause = full_cause.append_reason(Cleanup(cf))
          }
          // Effect's findRecoverableError: defects are never retried; a typed
          // failure next to an interruption is (cancellation of this fiber is
          // checked below before every step)
          if full_cause.has_dies() {
            return @Concurrent.Exit::ExitFailure(full_cause)
          }
          match full_cause.first_failure() {
            None => return @Concurrent.Exit::ExitFailure(full_cause)
            Some(err) => {
              if @async.is_being_cancelled() {
                return @Concurrent.Exit::ExitFailure(
                  @Concurrent.Cause::interrupt(
                    UserRequested("Layer::retry cancelled before step"),
                  ),
                )
              }
              match driver.step(clk.now_ms(), err) {
                Continue(_, delay_ms) => {
                  if @async.is_being_cancelled() {
                    return @Concurrent.Exit::ExitFailure(
                      @Concurrent.Cause::interrupt(
                        UserRequested("Layer::retry cancelled before backoff"),
                      ),
                    )
                  }
                  if delay_ms > 0L {
                    if !clk.sleep_ms(delay_ms) || @async.is_being_cancelled() {
                      return @Concurrent.Exit::ExitFailure(
                        @Concurrent.Cause::interrupt(
                          UserRequested("Layer::retry cancelled during backoff"),
                        ),
                      )
                    }
                  }
                }
                Done(_) => return @Concurrent.Exit::ExitFailure(full_cause)
              }
            }
          }
        }
      }
    }
  })
}

///|
/// Eagerly build this `Layer[E]` into `scope` and return a lightweight `Layer[E]`
/// backed by `Layer::from_context` that serves the memoized `Context` without rebuilding.
pub async fn[E] Layer::memoize(
  self : Layer[E],
  scope : @Async.AsyncScope,
  memo? : MemoMap,
  input? : Context,
) -> @Concurrent.Exit[Layer[E], E] noraise {
  match self.build_scoped(scope, memo?, input?) {
    ExitFailure(cause) => @Concurrent.Exit::ExitFailure(cause)
    ExitSuccess(ctx) =>
      @Concurrent.Exit::ExitSuccess(
        Layer::from_context((_in, _s) => @Concurrent.Outcome::Success(ctx)),
      )
  }
}

///|
/// Build this `Layer[E]` in a managed `@Async.AsyncScope`, suspend until externally
/// cancelled, and then run reverse LIFO teardown cleanly before settling.
pub async fn[E] Layer::launch(
  self : Layer[E],
  cleanup_timeout_ms? : Int32,
  memo? : MemoMap,
) -> @Concurrent.Exit[Unit, E] noraise {
  let timeout_ms = cleanup_timeout_ms.unwrap_or(5000)
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::ExitFailure(
      @Concurrent.Cause::interrupt(
        UserRequested("Layer::launch cancelled before start"),
      ),
    )
  }
  let scope = @Async.AsyncScope::new()
  match self.build_scoped(scope, memo?) {
    ExitFailure(cause) => {
      let cfs = close_scope_protected(
        scope,
        cause_exit_status(cause),
        timeout_ms,
      )
      let mut full = cause
      for cf in cfs {
        full = full.append_reason(Cleanup(cf))
      }
      @Concurrent.Exit::ExitFailure(full)
    }
    ExitSuccess(_ctx) => {
      let hold : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
      if !@async.is_being_cancelled() {
        let _ = @async.handle_cancellation(() => hold.wait()) catch {
          _ => None
        }
      }
      let cfs = close_scope_protected(
        scope,
        Interrupted(UserRequested("Layer::launch cancelled")),
        timeout_ms,
      )
      let mut cause : @Concurrent.Cause[E] = @Concurrent.Cause::interrupt(
        UserRequested("Layer::launch cancelled"),
      )
      for cf in cfs {
        cause = cause.append_reason(Cleanup(cf))
      }
      @Concurrent.Exit::ExitFailure(cause)
    }
  }
}

///|
/// Build this `Layer[E]` inside `scope`, optionally sharing `memo` across builds
/// (creates a fresh `MemoMap` if omitted).
#alias(build)
#alias(build_with_scope)
pub async fn[E] Layer::build_scoped(
  self : Layer[E],
  scope : @Async.AsyncScope,
  memo? : MemoMap,
  input? : Context,
) -> @Concurrent.Exit[Context, E] noraise {
  let active_memo = match memo {
    Some(m) => m
    None => MemoMap::new()
  }
  let init_ctx = match input {
    Some(c) => c
    None => Context::empty()
  }
  active_memo.get_or_build(self, init_ctx, scope)
}

///|
/// Build `layer` in a managed `@Async.AsyncScope`, run `body(ctx)` with the constructed `Context`,
/// and close all scoped layer resources in strict reverse LIFO order on exit.
/// Returns both the lossless `@Concurrent.Outcome[A, E]` and flat `@Concurrent.Cause[E]`.
pub async fn[A, E] with_layer(
  layer : Layer[E],
  body : async (Context) -> @Concurrent.Outcome[A, E],
  cleanup_timeout_ms~ : Int32 = 5000,
  memo? : MemoMap,
) -> (@Concurrent.Outcome[A, E], @Concurrent.Cause[E]) noraise {
  @Async.with_async_scope(Sequential, cleanup_timeout_ms, scope => {
    match layer.build_scoped(scope, memo?) {
      ExitFailure(cause) =>
        @Concurrent.Outcome::from_cause(cause, location="Layer::with_layer")
      ExitSuccess(ctx) =>
        match
          (@async.handle_cancellation(() => body(ctx)) catch {
            err =>
              Some(
                @Concurrent.Outcome::Defect({
                  message: "with_layer body raised: \{@debug.to_string(err)}",
                  location: "Layer::with_layer",
                }),
              )
          }) {
          Some(o) => o
          None =>
            @Concurrent.Outcome::Interrupted(
              UserRequested("with_layer body cancelled"),
            )
        }
    }
  })
}
