/// - **Overlay**: higher-order — 100% type-safe zero-FFI Universal-Slot `ServiceTag[S]` and immutable `Context` with `defer`-guaranteed zero memory retention.

///|
let next_service_tag_id : Ref[UInt64] = { val: 1UL, }

///|
/// Type-safe service key using pure-MoonBit Universal Slot projection (zero `extern`, zero `%identity`).
///
/// The internal projection `slot` is populated transiently only during `Context::get` and
/// immediately cleared to `None` inside `defer`, guaranteeing zero memory retention.
pub struct ServiceTag[S] {
  id : UInt64
  name : String
  priv slot : Ref[S?]
}

///|
/// Create a new unique `ServiceTag[S]` with diagnostic `name`.
#alias(make)
pub fn[S] ServiceTag::new(name : String) -> ServiceTag[S] {
  let id = next_service_tag_id.val
  next_service_tag_id.val = id + 1UL
  { id, name, slot: { val: None, }, }
}

///|
/// Return the unique numeric identifier of this `ServiceTag`.
pub fn[S] ServiceTag::id(self : ServiceTag[S]) -> UInt64 {
  self.id
}

///|
/// Return the diagnostic name of this `ServiceTag`.
pub fn[S] ServiceTag::name(self : ServiceTag[S]) -> String {
  self.name
}

///|
/// Return `true` when the internal universal projection slot currently holds `None`
/// (invariant: always `true` outside an active `Context::get` call).
pub fn[S] ServiceTag::is_slot_empty(self : ServiceTag[S]) -> Bool {
  self.slot.val is None
}

///|
let next_context_cache_id : Ref[UInt64] = { val: 2UL, }

///|
fn alloc_context_cache_id() -> UInt64 {
  let id = next_context_cache_id.val
  next_context_cache_id.val = id + 1UL
  id
}

///|
/// Immutable, type-safe heterogeneous service environment backed by Universal Slot thunks.
pub struct Context {
  priv entries : Map[UInt64, () -> Unit]
  priv names : Map[UInt64, String]
  priv cache_root_id : UInt64
}

///|
/// Create an empty `Context` containing no services.
pub fn Context::empty() -> Context {
  { entries: Map([]), names: Map([]), cache_root_id: 1UL, }
}

///|
/// Create a single-service `Context` containing `(tag, value)`.
pub fn[S] Context::make(tag : ServiceTag[S], value : S) -> Context {
  let entries : Map[UInt64, () -> Unit] = Map([])
  let names : Map[UInt64, String] = Map([])
  entries[tag.id] = () => tag.slot.val = Some(value)
  names[tag.id] = tag.name
  { entries, names, cache_root_id: alloc_context_cache_id(), }
}

///|
/// Return a new `Context` containing `(tag, value)` (overwriting any previous binding for `tag`).
pub fn[S] Context::add(
  self : Context,
  tag : ServiceTag[S],
  value : S,
) -> Context {
  let next_entries = self.entries.copy()
  let next_names = self.names.copy()
  next_entries[tag.id] = () => tag.slot.val = Some(value)
  next_names[tag.id] = tag.name
  {
    entries: next_entries,
    names: next_names,
    cache_root_id: self.cache_root_id,
  }
}

///|
/// Retrieve the typed service bound to `tag`, or `None` if absent.
/// Immediately resets `tag.slot.val = None` via `defer` so zero memory is retained in `tag`.
#alias(get_option)
pub fn[S] Context::get(self : Context, tag : ServiceTag[S]) -> S? {
  tag.slot.val = None
  defer {
    tag.slot.val = None
  }
  match self.entries.get(tag.id) {
    Some(project) => {
      project()
      let out = tag.slot.val
      out
    }
    None => None
  }
}

///|
/// Retrieve the typed service bound to `tag`, or compute a fallback via `default_fn`.
pub fn[S] Context::get_or_else(
  self : Context,
  tag : ServiceTag[S],
  default_fn : () -> S,
) -> S {
  match self.get(tag) {
    Some(v) => v
    None => default_fn()
  }
}

///|
/// Return `true` if a binding for `tag` is present in this `Context`.
pub fn[S] Context::has(self : Context, tag : ServiceTag[S]) -> Bool {
  self.entries.contains(tag.id)
}

///|
/// Return a new `Context` with any binding for `tag` removed.
pub fn[S] Context::remove(self : Context, tag : ServiceTag[S]) -> Context {
  let next_entries = self.entries.copy()
  let next_names = self.names.copy()
  next_entries.remove(tag.id)
  next_names.remove(tag.id)
  {
    entries: next_entries,
    names: next_names,
    cache_root_id: alloc_context_cache_id(),
  }
}

///|
/// Merge `self` and `other`, with bindings in `other` overriding bindings in `self`.
pub fn Context::merge(self : Context, other : Context) -> Context {
  if self.entries.is_empty() {
    return other
  }
  if other.entries.is_empty() {
    return self
  }
  let next_entries = self.entries.copy()
  let next_names = self.names.copy()
  other.entries.each((k, v) => next_entries[k] = v)
  other.names.each((k, v) => next_names[k] = v)
  {
    entries: next_entries,
    names: next_names,
    cache_root_id: alloc_context_cache_id(),
  }
}

///|
/// Return the number of distinct service bindings in this `Context`.
pub fn Context::size(self : Context) -> Int32 {
  self.entries.length()
}

///|
/// Return the diagnostic names of all services currently present in this `Context`.
pub fn Context::service_names(self : Context) -> Array[String] {
  let out : Array[String] = []
  self.names.each((_id, name) => out.push(name))
  out
}

///|
/// Retrieve the typed service bound to `tag`, returning `Err("missing service: ...")` if absent.
pub fn[S] Context::require(
  self : Context,
  tag : ServiceTag[S],
) -> Result[S, String] {
  match self.get(tag) {
    Some(v) => Ok(v)
    None => Err("missing service: " + tag.name())
  }
}

///|
/// Return a new `Context` keeping only service bindings whose tag ID appears in `tag_ids`.
pub fn Context::pick(self : Context, tag_ids : ArrayView[UInt64]) -> Context {
  let keep : Map[UInt64, Unit] = Map([])
  for id in tag_ids {
    keep[id] = ()
  }
  let next_entries : Map[UInt64, () -> Unit] = Map([])
  let next_names : Map[UInt64, String] = Map([])
  self.entries.each((id, project) => {
    if keep.contains(id) {
      next_entries[id] = project
      match self.names.get(id) {
        Some(name) => next_names[id] = name
        None => ()
      }
    }
  })
  {
    entries: next_entries,
    names: next_names,
    cache_root_id: alloc_context_cache_id(),
  }
}

///|
/// Return a new `Context` dropping any service bindings whose tag ID appears in `tag_ids`.
pub fn Context::omit(self : Context, tag_ids : ArrayView[UInt64]) -> Context {
  let next_entries = self.entries.copy()
  let next_names = self.names.copy()
  for id in tag_ids {
    next_entries.remove(id)
    next_names.remove(id)
  }
  {
    entries: next_entries,
    names: next_names,
    cache_root_id: alloc_context_cache_id(),
  }
}

///|
/// Merge all contexts in `contexts` from left to right, with later contexts overriding earlier bindings.
pub fn Context::merge_all(contexts : ArrayView[Context]) -> Context {
  let next_entries : Map[UInt64, () -> Unit] = Map([])
  let next_names : Map[UInt64, String] = Map([])
  for ctx in contexts {
    ctx.entries.each((k, v) => next_entries[k] = v)
    ctx.names.each((k, v) => next_names[k] = v)
  }
  {
    entries: next_entries,
    names: next_names,
    cache_root_id: alloc_context_cache_id(),
  }
}

///|
/// Return a new `Context` with the service bound to `tag` updated by `f`, or `self` unchanged if `tag` is absent.
pub fn[S] Context::update(
  self : Context,
  tag : ServiceTag[S],
  f : (S) -> S,
) -> Context {
  match self.get(tag) {
    Some(cur) => self.add(tag, f(cur))
    None => self
  }
}

///|
/// Return a new `Context` adding `(tag, v)` when `value` is `Some(v)`, or removing `tag` when `None`.
pub fn[S] Context::add_or_omit(
  self : Context,
  tag : ServiceTag[S],
  value : S?,
) -> Context {
  match value {
    Some(v) => self.add(tag, v)
    None => self.remove(tag)
  }
}

///|
/// Return `true` when `self` and `other` share the same underlying cache root identity
/// (Effect `Context.hasSameCache` parity).
pub fn Context::has_same_cache(self : Context, other : Context) -> Bool {
  self.cache_root_id == other.cache_root_id
}

///|
/// Retrieve the typed service bound to `tag`, or `None` if absent
/// (Effect `Context.getOrUndefined` parity).
pub fn[S] Context::get_or_undefined(self : Context, tag : ServiceTag[S]) -> S? {
  self.get(tag)
}

///|
/// Retrieve the typed service bound to `tag` without throwing, returning `None` if absent
/// (Effect `Context.getOrUndefinedUnsafe` parity).
pub fn[S] Context::get_or_undefined_unsafe(
  self : Context,
  tag : ServiceTag[S],
) -> S? {
  self.get(tag)
}

///|
/// Read an `@Async.EnvRef[T]` from `env`, falling back to its default value
/// (Effect `Context.getReferenceUnsafe` parity).
pub fn[T] Context::get_reference_unsafe(
  env : @Async.Env,
  key : @Async.EnvRef[T],
) -> T {
  env.get(key)
}

///|
/// Error raised when a required service is missing from a `Context`
/// (Effect `Context.ServiceNotFoundError` parity).
#derive(Eq, @debug.Debug)
pub(all) suberror ServiceNotFoundError {
  ServiceNotFoundError(key~ : String)
}

///|
/// Return the diagnostic key of the missing service.
pub fn ServiceNotFoundError::key(self : ServiceNotFoundError) -> String {
  let ServiceNotFoundError(key~) = self
  key
}

///|
pub impl Show for ServiceNotFoundError with fn output(self, logger) {
  let ServiceNotFoundError(key~) = self
  if key == "" {
    logger.write_string("Service not found")
  } else {
    logger.write_string("Service not found: ")
    logger.write_string(key)
  }
}

///|
pub extend ServiceNotFoundError with Show::{output, to_string}

///|
/// Return `true` when `err` is a `ServiceNotFoundError`
/// (Effect `Context.isServiceNotFoundError` parity).
pub fn Context::is_service_not_found_error(err : Error) -> Bool {
  err is ServiceNotFoundError(_)
}

///|
/// Retrieve the typed service bound to `tag`, raising `ServiceNotFoundError` if absent
/// (Effect `Context.getUnsafe` parity).
pub fn[S] Context::get_unsafe(
  self : Context,
  tag : ServiceTag[S],
) -> S raise ServiceNotFoundError {
  match self.get(tag) {
    Some(v) => v
    None => raise ServiceNotFoundError(key=tag.name())
  }
}

///|
/// Memoize `make_default()` once and return an `@Async.EnvRef[T]` whose default value
/// is that shared instance across all `@Async.Env` lookups
/// (Effect `Context.shareDefaultValue` parity).
pub fn[T] Context::share_default_value(
  name : String,
  make_default : () -> T,
) -> @Async.EnvRef[T] {
  let shared = make_default()
  @Async.EnvRef::make(name, shared)
}
