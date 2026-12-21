/// - **Overlay**: builder-values — Composable collection of RPC definitions with prefixing, middleware, and annotations.

///|
/// Immutable collection of RPC procedure definitions with shared middleware and
/// annotations (Effect `RpcGroup`).
pub struct RpcGroup {
  priv requests : Map[String, RpcDef]
  priv order : Array[String]
  annotations : @Layer.Context
  middlewares : Array[RpcMiddleware]
}

///|
/// Construct an empty `RpcGroup`.
pub fn RpcGroup::empty() -> RpcGroup {
  {
    requests: Map([]),
    order: [],
    annotations: @Layer.Context::empty(),
    middlewares: [],
  }
}

///|
/// Construct an `RpcGroup` from a slice of `RpcDef` descriptors (Effect `RpcGroup.make`).
pub fn RpcGroup::make(rpcs : ArrayView[RpcDef]) -> RpcGroup {
  let mut group = RpcGroup::empty()
  for rpc in rpcs {
    group = group.add_def(rpc)
  }
  group
}

///|
/// Add a typed `Rpc[Req, Res, Err]` procedure to this group.
pub fn[Req, Res, Err] RpcGroup::add(
  self : RpcGroup,
  rpc : Rpc[Req, Res, Err],
) -> RpcGroup {
  self.add_def(rpc.to_def())
}

///|
/// Add an erased `RpcDef` descriptor to this group.
pub fn RpcGroup::add_def(self : RpcGroup, def : RpcDef) -> RpcGroup {
  let requests = self.requests.copy()
  let order = self.order.copy()
  if !requests.contains(def.tag) {
    order.push(def.tag)
  }
  requests[def.tag] = def
  { ..self, requests, order, }
}

///|
/// Merge another `RpcGroup` into this group. Entries from `other` overwrite
/// entries with the same tag.
pub fn RpcGroup::merge(self : RpcGroup, other : RpcGroup) -> RpcGroup {
  let requests = self.requests.copy()
  let order = self.order.copy()
  for tag in other.order {
    if other.requests.get(tag) is Some(def) {
      if !requests.contains(tag) {
        order.push(tag)
      }
      requests[tag] = def
    }
  }
  let middlewares = self.middlewares.copy()
  for mw in other.middlewares {
    middlewares.push(mw)
  }
  {
    requests,
    order,
    annotations: self.annotations.merge(other.annotations),
    middlewares,
  }
}

///|
/// Merge a slice of `RpcGroup` values left-to-right.
pub fn RpcGroup::merge_all(groups : ArrayView[RpcGroup]) -> RpcGroup {
  let mut acc = RpcGroup::empty()
  for g in groups {
    acc = acc.merge(g)
  }
  acc
}

///|
/// Omit procedures whose tags appear in `tags` from this group.
pub fn RpcGroup::omit(self : RpcGroup, tags : ArrayView[String]) -> RpcGroup {
  let skip : Map[String, Bool] = Map([])
  for t in tags {
    skip[t] = true
  }
  let requests : Map[String, RpcDef] = Map([])
  let order : Array[String] = []
  for tag in self.order {
    if !skip.contains(tag) {
      if self.requests.get(tag) is Some(def) {
        requests[tag] = def
        order.push(tag)
      }
    }
  }
  { ..self, requests, order, }
}

///|
/// Return a new `RpcGroup` with `prefix` prepended to every procedure tag in
/// this group.
pub fn RpcGroup::prefix(self : RpcGroup, prefix : String) -> RpcGroup {
  let requests : Map[String, RpcDef] = Map([])
  let order : Array[String] = []
  for tag in self.order {
    if self.requests.get(tag) is Some(def) {
      let prefixed = def.prefix(prefix)
      requests[prefixed.tag] = prefixed
      order.push(prefixed.tag)
    }
  }
  { ..self, requests, order, }
}

///|
/// Attach a server `RpcMiddleware` to all procedures currently in this group
/// as well as to the group's middleware stack.
pub fn RpcGroup::middleware(self : RpcGroup, mw : RpcMiddleware) -> RpcGroup {
  let requests : Map[String, RpcDef] = Map([])
  for tag in self.order {
    if self.requests.get(tag) is Some(def) {
      requests[tag] = def.middleware(mw)
    }
  }
  let middlewares = self.middlewares.copy()
  middlewares.push(mw)
  { ..self, requests, middlewares, }
}

///|
/// Attach a group-level annotation value.
pub fn[S] RpcGroup::annotate(
  self : RpcGroup,
  tag : @Layer.ServiceTag[S],
  value : S,
) -> RpcGroup {
  { ..self, annotations: self.annotations.add(tag, value), }
}

///|
/// Merge a context of group-level annotations.
pub fn RpcGroup::annotate_merge(
  self : RpcGroup,
  extra : @Layer.Context,
) -> RpcGroup {
  { ..self, annotations: self.annotations.merge(extra), }
}

///|
/// Attach an annotation value to every RPC currently in this group.
pub fn[S] RpcGroup::annotate_rpcs(
  self : RpcGroup,
  tag : @Layer.ServiceTag[S],
  value : S,
) -> RpcGroup {
  let requests : Map[String, RpcDef] = Map([])
  for k in self.order {
    if self.requests.get(k) is Some(def) {
      requests[k] = def.annotate(tag, value)
    }
  }
  { ..self, requests, }
}

///|
/// Merge a context of annotations into every RPC currently in this group.
pub fn RpcGroup::annotate_rpcs_merge(
  self : RpcGroup,
  extra : @Layer.Context,
) -> RpcGroup {
  let requests : Map[String, RpcDef] = Map([])
  for k in self.order {
    if self.requests.get(k) is Some(def) {
      requests[k] = { ..def, annotations: extra.merge(def.annotations), }
    }
  }
  { ..self, requests, }
}

///|
/// Look up an `RpcDef` by procedure tag.
pub fn RpcGroup::get(self : RpcGroup, tag : String) -> RpcDef? {
  self.requests.get(tag)
}

///|
/// Returns `true` if this group contains a procedure with `tag`.
pub fn RpcGroup::has(self : RpcGroup, tag : String) -> Bool {
  self.requests.contains(tag)
}

///|
/// Return all registered procedure tags in deterministic registration order.
pub fn RpcGroup::tags(self : RpcGroup) -> Array[String] {
  self.order.copy()
}

///|
/// Return all registered `RpcDef` descriptors in deterministic registration order.
pub fn RpcGroup::defs(self : RpcGroup) -> Array[RpcDef] {
  let out : Array[RpcDef] = []
  for tag in self.order {
    if self.requests.get(tag) is Some(def) {
      out.push(def)
    }
  }
  out
}

///|
/// Number of procedures in this group.
pub fn RpcGroup::size(self : RpcGroup) -> Int32 {
  self.order.length()
}
