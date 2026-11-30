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
/// Immutable, type-safe heterogeneous service environment backed by Universal Slot thunks.
pub struct Context {
  priv entries : Map[UInt64, () -> Unit]
  priv names : Map[UInt64, String]
}

///|
/// Create an empty `Context` containing no services.
pub fn Context::empty() -> Context {
  { entries: Map([]), names: Map([]), }
}

///|
/// Create a single-service `Context` containing `(tag, value)`.
pub fn[S] Context::make(tag : ServiceTag[S], value : S) -> Context {
  Context::empty().add(tag, value)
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
  { entries: next_entries, names: next_names, }
}

///|
/// Retrieve the typed service bound to `tag`, or `None` if absent.
/// Immediately resets `tag.slot.val = None` via `defer` so zero memory is retained in `tag`.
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
  { entries: next_entries, names: next_names, }
}

///|
/// Merge `self` and `other`, with bindings in `other` overriding bindings in `self`.
pub fn Context::merge(self : Context, other : Context) -> Context {
  let next_entries = self.entries.copy()
  let next_names = self.names.copy()
  other.entries.each((k, v) => next_entries[k] = v)
  other.names.each((k, v) => next_names[k] = v)
  { entries: next_entries, names: next_names, }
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
  { entries: next_entries, names: next_names, }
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
  { entries: next_entries, names: next_names, }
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
  { entries: next_entries, names: next_names, }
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
