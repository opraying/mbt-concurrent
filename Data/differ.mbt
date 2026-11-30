/// - **Overlay**: higher-order — Effect-v4 `Differ[Value, Patch]` algebra with update, zip, map, set, and array patch differs.

///|
/// Composable value differ describing how to compute, combine, and apply patches
/// transforming values of type `Value` via patches of type `Patch`.
pub struct Differ[Value, Patch] {
  priv empty_ : Patch
  priv diff_ : (Value, Value) -> Patch
  priv combine_ : (Patch, Patch) -> Patch
  priv patch_ : (Patch, Value) -> Value
}

///|
/// Construct a `Differ[Value, Patch]` from its empty patch, diff, combine, and patch operations.
pub fn[Value, Patch] Differ::make(
  empty~ : Patch,
  diff~ : (Value, Value) -> Patch,
  combine~ : (Patch, Patch) -> Patch,
  patch~ : (Patch, Value) -> Value,
) -> Differ[Value, Patch] {
  { empty_: empty, diff_: diff, combine_: combine, patch_: patch, }
}

///|
/// Return the identity (no-op) patch of this differ.
pub fn[Value, Patch] Differ::empty_patch(self : Differ[Value, Patch]) -> Patch {
  self.empty_
}

///|
/// Compute a patch transforming `old_value` into `new_value`.
pub fn[Value, Patch] Differ::diff(
  self : Differ[Value, Patch],
  old_value : Value,
  new_value : Value,
) -> Patch {
  (self.diff_)(old_value, new_value)
}

///|
/// Compose `first` followed by `second` into a single combined patch.
pub fn[Value, Patch] Differ::combine(
  self : Differ[Value, Patch],
  first : Patch,
  second : Patch,
) -> Patch {
  (self.combine_)(first, second)
}

///|
/// Apply `patch` to `old_value`, returning the updated value.
pub fn[Value, Patch] Differ::patch(
  self : Differ[Value, Patch],
  patch : Patch,
  old_value : Value,
) -> Value {
  (self.patch_)(patch, old_value)
}

///|
/// Construct a replace-value `Differ[A, A?]` where `None` means no change
/// and `Some(next)` replaces the value with `next`.
pub fn[A : Eq] Differ::update() -> Differ[A, A?] {
  Differ::make(
    empty=None,
    diff=(old_val, new_val) => {
      if old_val == new_val {
        None
      } else {
        Some(new_val)
      }
    },
    combine=(first, second) => {
      match second {
        Some(_) => second
        None => first
      }
    },
    patch=(p, old_val) => {
      match p {
        Some(next) => next
        None => old_val
      }
    },
  )
}

///|
/// Combine two differs into a product `Differ[(V1, V2), (P1, P2)]` operating component-wise.
pub fn[V1, P1, V2, P2] Differ::zip(
  self : Differ[V1, P1],
  other : Differ[V2, P2],
) -> Differ[(V1, V2), (P1, P2)] {
  Differ::make(
    empty=(self.empty_, other.empty_),
    diff=(old_pair, new_pair) => {
      (
        (self.diff_)(old_pair.0, new_pair.0),
        (other.diff_)(old_pair.1, new_pair.1),
      )
    },
    combine=(first, second) => {
      ((self.combine_)(first.0, second.0), (other.combine_)(first.1, second.1))
    },
    patch=(p, old_pair) => {
      ((self.patch_)(p.0, old_pair.0), (other.patch_)(p.1, old_pair.1))
    },
  )
}

///|
/// Patch representation describing additions, removals, updates, and compositions on `Map[K, V]`.
#derive(Eq, @debug.Debug)
pub(all) enum MapPatch[K, V] {
  Empty
  Add(K, V)
  Remove(K)
  Update(K, V)
  AndThen(MapPatch[K, V], MapPatch[K, V])
}

///|
pub impl[K : @debug.Debug, V : @debug.Debug] Show for MapPatch[K, V] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend MapPatch with Show::{output}

///|
fn[K, V] map_patch_combine(
  first : MapPatch[K, V],
  second : MapPatch[K, V],
) -> MapPatch[K, V] {
  match (first, second) {
    (Empty, s) => s
    (f, Empty) => f
    (f, s) => AndThen(f, s)
  }
}

///|
/// Construct a `Differ[Map[K, V], MapPatch[K, V]]` that computes minimal key-level patches
/// and applies them non-destructively onto a copy of the map.
pub fn[K : Eq + Hash, V : Eq] Differ::map_diff() -> Differ[
  Map[K, V],
  MapPatch[K, V],
] {
  Differ::make(
    empty=MapPatch::Empty,
    diff=(old_map, new_map) => {
      let mut p : MapPatch[K, V] = Empty
      new_map.each((k, v_new) => {
        match old_map.get(k) {
          None => p = map_patch_combine(p, Add(k, v_new))
          Some(v_old) =>
            if v_old != v_new {
              p = map_patch_combine(p, Update(k, v_new))
            }
        }
      })
      old_map.each((k, _v_old) => {
        if !new_map.contains(k) {
          p = map_patch_combine(p, Remove(k))
        }
      })
      p
    },
    combine=map_patch_combine,
    patch=(p, old_map) => {
      let out : Map[K, V] = Map([])
      old_map.each((k, v) => out[k] = v)
      let stack : Array[MapPatch[K, V]] = [p]
      while !stack.is_empty() {
        match stack.pop() {
          None => break
          Some(cur) =>
            match cur {
              Empty => ()
              Add(k, v) => out[k] = v
              Update(k, v) => out[k] = v
              Remove(k) => out.remove(k)
              AndThen(first, second) => {
                stack.push(second)
                stack.push(first)
              }
            }
        }
      }
      out
    },
  )
}

///|
/// Patch representation describing element additions, removals, and compositions on set-like `Array[V]`.
#derive(Eq, @debug.Debug)
pub(all) enum SetPatch[V] {
  Empty
  Add(V)
  Remove(V)
  AndThen(SetPatch[V], SetPatch[V])
}

///|
pub impl[V : @debug.Debug] Show for SetPatch[V] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SetPatch with Show::{output}

///|
fn[V] set_patch_combine(
  first : SetPatch[V],
  second : SetPatch[V],
) -> SetPatch[V] {
  match (first, second) {
    (Empty, s) => s
    (f, Empty) => f
    (f, s) => AndThen(f, s)
  }
}

///|
/// Construct a `Differ[Array[V], SetPatch[V]]` treating `Array[V]` as an order-preserving set of unique values.
pub fn[V : Eq + Hash] Differ::set_diff() -> Differ[Array[V], SetPatch[V]] {
  Differ::make(
    empty=SetPatch::Empty,
    diff=(old_set, new_set) => {
      let old_present : Map[V, Bool] = Map([])
      for item in old_set {
        old_present[item] = true
      }
      let new_present : Map[V, Bool] = Map([])
      for item in new_set {
        new_present[item] = true
      }
      let mut p : SetPatch[V] = Empty
      let added : Map[V, Bool] = Map([])
      for item in new_set {
        if !old_present.contains(item) && !added.contains(item) {
          added[item] = true
          p = set_patch_combine(p, Add(item))
        }
      }
      let removed : Map[V, Bool] = Map([])
      for item in old_set {
        if !new_present.contains(item) && !removed.contains(item) {
          removed[item] = true
          p = set_patch_combine(p, Remove(item))
        }
      }
      p
    },
    combine=set_patch_combine,
    patch=(p, old_set) => {
      let items : Array[V] = []
      let present : Map[V, Bool] = Map([])
      let last_idx : Map[V, Int32] = Map([])
      for item in old_set {
        if !present.contains(item) {
          present[item] = true
          last_idx[item] = items.length()
          items.push(item)
        }
      }
      let stack : Array[SetPatch[V]] = [p]
      while !stack.is_empty() {
        match stack.pop() {
          None => break
          Some(cur) =>
            match cur {
              Empty => ()
              Add(v) =>
                if !present.contains(v) {
                  present[v] = true
                  last_idx[v] = items.length()
                  items.push(v)
                }
              Remove(v) => present.remove(v)
              AndThen(first, second) => {
                stack.push(second)
                stack.push(first)
              }
            }
        }
      }
      let out : Array[V] = []
      let mut i = 0
      while i < items.length() {
        let item = items[i]
        if present.contains(item) && last_idx.get(item) == Some(i) {
          out.push(item)
        }
        i += 1
      }
      out
    },
  )
}

///|
/// Patch representation describing append or full-replacement transitions on `Array[A]`.
#derive(Eq, @debug.Debug)
pub(all) enum ArrayPatch[A] {
  Empty
  Append(Array[A])
  Replace(Array[A])
}

///|
pub impl[A : @debug.Debug] Show for ArrayPatch[A] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ArrayPatch with Show::{output}

///|
fn[A] array_concat_fresh(a : Array[A], b : Array[A]) -> Array[A] {
  let out : Array[A] = Array(capacity=a.length() + b.length())
  for x in a {
    out.push(x)
  }
  for x in b {
    out.push(x)
  }
  out
}

///|
/// Construct a `Differ[Array[A], ArrayPatch[A]]` emitting `Empty`, `Append`, or `Replace` patches
/// and always returning a fresh array on `patch`.
pub fn[A : Eq] Differ::array_diff() -> Differ[Array[A], ArrayPatch[A]] {
  Differ::make(
    empty=ArrayPatch::Empty,
    diff=(old_arr, new_arr) => {
      let old_len = old_arr.length()
      let new_len = new_arr.length()
      if old_len <= new_len {
        let mut prefix_eq = true
        let mut i = 0
        while i < old_len {
          if old_arr[i] != new_arr[i] {
            prefix_eq = false
            break
          }
          i += 1
        }
        if prefix_eq {
          if old_len == new_len {
            return Empty
          }
          let extra : Array[A] = Array(capacity=new_len - old_len)
          let mut j = old_len
          while j < new_len {
            extra.push(new_arr[j])
            j += 1
          }
          return Append(extra)
        }
      }
      Replace(new_arr.copy())
    },
    combine=(first, second) => {
      match (first, second) {
        (Empty, s) => s
        (f, Empty) => f
        (_, Replace(next)) => Replace(next.copy())
        (Append(a), Append(b)) => Append(array_concat_fresh(a, b))
        (Replace(a), Append(b)) => Replace(array_concat_fresh(a, b))
      }
    },
    patch=(p, old_arr) => {
      match p {
        Empty => old_arr.copy()
        Append(extra) => array_concat_fresh(old_arr, extra)
        Replace(next) => next.copy()
      }
    },
  )
}
