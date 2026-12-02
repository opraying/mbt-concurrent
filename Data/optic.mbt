/// - **Overlay**: higher-order — Closure-based optics (`Iso`, `Lens`, `Prism`, `Optional`, `Traversal`) for composable immutable reads and updates of nested structs, enums, arrays and maps.

///|
/// Why an optic could not focus (or could not write back).
#derive(Eq, @debug.Debug)
pub(all) suberror OpticError {
  /// The source is not in the shape the optic focuses on (wrong enum variant,
  /// failed refinement); `expected` describes the required shape.
  Mismatch(expected~ : String)
  /// A map key or array index is absent.
  MissingKey(key~ : String)
  /// `Traversal` replacement with a different number of elements than are focused.
  LengthMismatch(expected~ : Int32, actual~ : Int32)
  /// A failure inside the element at `index` of a `Traversal`.
  AtIndex(index~ : Int32, cause~ : OpticError)
}

///|
pub impl Show for OpticError with fn output(self, logger) {
  match self {
    Mismatch(expected~) => logger.write_string("Expected \{expected}")
    MissingKey(key~) => logger.write_string("Missing key \{key}")
    LengthMismatch(expected~, actual~) =>
      logger.write_string(
        "each: replacement length mismatch: \{actual} != \{expected}",
      )
    AtIndex(index~, cause~) => {
      logger.write_string("[\{index}]: ")
      Show::output(cause, logger)
    }
  }
}

///|
pub extend OpticError with Show::{output, to_string}

// ---------------------------------------------------------------------------
// Iso
// ---------------------------------------------------------------------------

///|
/// Lossless two-way conversion between `S` and `A`
/// (`set(get(s)) == s` and `get(set(a)) == a`).
pub struct Iso[S, A] {
  priv iso_get : (S) -> A
  priv iso_set : (A) -> S
}

///|
/// Build an `Iso` from a pair of inverse functions.
pub fn[S, A] Iso::make(get : (S) -> A, set : (A) -> S) -> Iso[S, A] {
  { iso_get: get, iso_set: set, }
}

///|
/// The identity iso: focuses on the whole value.
pub fn[S] Iso::id() -> Iso[S, S] {
  { iso_get: s => s, iso_set: a => a, }
}

///|
/// Iso between a map and its `(key, value)` entries in insertion order.
/// Building a map from entries keeps the last value of a duplicated key.
pub fn[K : Hash + Eq, V] Iso::entries() -> Iso[Map[K, V], Array[(K, V)]] {
  {
    iso_get: m => m.to_array(),
    iso_set: kvs => {
      let m : Map[K, V] = Map([])
      for kv in kvs {
        m[kv.0] = kv.1
      }
      m
    },
  }
}

///|
/// Read the focus.
pub fn[S, A] Iso::get(self : Iso[S, A], s : S) -> A {
  (self.iso_get)(s)
}

///|
/// Build a whole `S` from a focus value.
pub fn[S, A] Iso::set(self : Iso[S, A], a : A) -> S {
  (self.iso_set)(a)
}

///|
/// Replace the focus; for an iso the old source `s` is irrelevant.
pub fn[S, A] Iso::replace(self : Iso[S, A], _s : S, a : A) -> S {
  (self.iso_set)(a)
}

///|
/// Apply `f` to the focus and convert back.
pub fn[S, A] Iso::modify(self : Iso[S, A], s : S, f : (A) -> A) -> S {
  (self.iso_set)(f((self.iso_get)(s)))
}

///|
/// Swap the two directions.
pub fn[S, A] Iso::reverse(self : Iso[S, A]) -> Iso[A, S] {
  { iso_get: self.iso_set, iso_set: self.iso_get, }
}

///|
/// Compose with another iso (`S <-> A` then `A <-> B`).
pub fn[S, A, B] Iso::compose(self : Iso[S, A], that : Iso[A, B]) -> Iso[S, B] {
  let g1 = self.iso_get
  let s1 = self.iso_set
  let g2 = that.iso_get
  let s2 = that.iso_set
  { iso_get: s => g2(g1(s)), iso_set: b => s1(s2(b)), }
}

///|
/// Compose this iso with a lens on the focus (`S <-> A` then `A -> B`).
pub fn[S, A, B] Iso::compose_lens(
  self : Iso[S, A],
  that : Lens[A, B],
) -> Lens[S, B] {
  self.to_lens().compose(that)
}

///|
/// Compose this iso with a prism on the focus (`S <-> A` then `A ->? B`).
pub fn[S, A, B] Iso::compose_prism(
  self : Iso[S, A],
  that : Prism[A, B],
) -> Prism[S, B] {
  self.to_prism().compose(that)
}

///|
/// Compose this iso with an optional on the focus (`S <-> A` then `A ->? B`).
pub fn[S, A, B] Iso::compose_optional(
  self : Iso[S, A],
  that : Optional[A, B],
) -> Optional[S, B] {
  self.to_optional().compose(that)
}

///|
/// View this iso as a `Lens`.
pub fn[S, A] Iso::to_lens(self : Iso[S, A]) -> Lens[S, A] {
  let set = self.iso_set
  { lens_get: self.iso_get, lens_replace: (_s, a) => set(a), }
}

///|
/// View this iso as a `Prism` (whose match never fails).
pub fn[S, A] Iso::to_prism(self : Iso[S, A]) -> Prism[S, A] {
  let get = self.iso_get
  { prism_get: s => get(s), prism_set: self.iso_set, }
}

///|
/// View this iso as an `Optional`.
pub fn[S, A] Iso::to_optional(self : Iso[S, A]) -> Optional[S, A] {
  self.to_lens().to_optional()
}

// ---------------------------------------------------------------------------
// Lens
// ---------------------------------------------------------------------------

///|
/// Focus on a part `A` that is always present in `S` (a struct field, a tuple
/// component). Laws: `get(replace(s, a)) == a`, `replace(s, get(s)) == s`,
/// `replace(replace(s, a), b) == replace(s, b)`.
pub struct Lens[S, A] {
  priv lens_get : (S) -> A
  priv lens_replace : (S, A) -> S
}

///|
/// Build a `Lens` from a getter and an immutable setter `replace(s, a)` that
/// returns an updated copy of `s`.
pub fn[S, A] Lens::make(get : (S) -> A, replace : (S, A) -> S) -> Lens[S, A] {
  { lens_get: get, lens_replace: replace, }
}

///|
/// Lens on a map key as an optional value (Effect's `optionalKey`): reads
/// `None` when the key is absent; replacing with `None` removes the key and
/// with `Some(v)` inserts or overwrites it. The source map is never mutated.
pub fn[K : Hash + Eq, V] Lens::optional_key(key : K) -> Lens[Map[K, V], V?] {
  {
    lens_get: m => m.get(key),
    lens_replace: (m, v) => {
      let out = m.copy()
      match v {
        Some(v) => out[key] = v
        None => out.remove(key)
      }
      out
    },
  }
}

///|
/// Read the focus.
pub fn[S, A] Lens::get(self : Lens[S, A], s : S) -> A {
  (self.lens_get)(s)
}

///|
/// Return a copy of `s` with the focus replaced by `a`.
pub fn[S, A] Lens::replace(self : Lens[S, A], s : S, a : A) -> S {
  (self.lens_replace)(s, a)
}

///|
/// Return a copy of `s` with `f` applied to the focus.
pub fn[S, A] Lens::modify(self : Lens[S, A], s : S, f : (A) -> A) -> S {
  (self.lens_replace)(s, f((self.lens_get)(s)))
}

///|
/// Compose with a lens on the focus (`S -> A` then `A -> B`).
pub fn[S, A, B] Lens::compose(
  self : Lens[S, A],
  that : Lens[A, B],
) -> Lens[S, B] {
  let g1 = self.lens_get
  let r1 = self.lens_replace
  let g2 = that.lens_get
  let r2 = that.lens_replace
  { lens_get: s => g2(g1(s)), lens_replace: (s, b) => r1(s, r2(g1(s), b)), }
}

///|
/// Compose with an iso on the focus (`S -> A` then `A <-> B`).
pub fn[S, A, B] Lens::compose_iso(
  self : Lens[S, A],
  that : Iso[A, B],
) -> Lens[S, B] {
  self.compose(that.to_lens())
}

///|
/// Compose with a prism on the focus; the result may fail to focus.
pub fn[S, A, B] Lens::compose_prism(
  self : Lens[S, A],
  that : Prism[A, B],
) -> Optional[S, B] {
  self.to_optional().compose(that.to_optional())
}

///|
/// Compose with an optional on the focus.
pub fn[S, A, B] Lens::compose_optional(
  self : Lens[S, A],
  that : Optional[A, B],
) -> Optional[S, B] {
  self.to_optional().compose(that)
}

///|
/// View this lens as an `Optional` (that never fails).
pub fn[S, A] Lens::to_optional(self : Lens[S, A]) -> Optional[S, A] {
  let get = self.lens_get
  let replace = self.lens_replace
  { opt_get: s => get(s), opt_replace: (s, a) => replace(s, a), }
}

// ---------------------------------------------------------------------------
// Prism
// ---------------------------------------------------------------------------

///|
/// Focus on one case `A` of `S` (an enum variant, a refined subset): reading
/// may fail, but a whole `S` can always be built from an `A`.
/// Laws: `get_result(set(a)) == Ok(a)`, and if `get_result(s) == Ok(a)` then
/// `set(a) == s`.
pub struct Prism[S, A] {
  priv prism_get : (S) -> A raise OpticError
  priv prism_set : (A) -> S
}

///|
fn[S, A] optic_try(f : (S) -> A raise OpticError, s : S) -> A? {
  Some(f(s)) catch {
    _ => None
  }
}

///|
/// Build a `Prism` from a match that raises `OpticError` when `S` is in
/// another case, and a constructor.
pub fn[S, A] Prism::make(
  get : (S) -> A raise OpticError,
  set : (A) -> S,
) -> Prism[S, A] {
  { prism_get: get, prism_set: set, }
}

///|
/// Build a `Prism` from an `Option`-returning match (typically a `match` on
/// one enum variant) and a constructor. `expected` describes the case and is
/// reported in `OpticError::Mismatch`.
pub fn[S, A] Prism::from_option(
  get : (S) -> A?,
  set : (A) -> S,
  expected~ : String = "a matching case",
) -> Prism[S, A] {
  {
    prism_get: s => {
      match get(s) {
        Some(a) => a
        None => raise Mismatch(expected~)
      }
    },
    prism_set: set,
  }
}

///|
/// Prism focusing on values that satisfy `predicate` (Effect's `refine` /
/// `fromChecks`). `set` is the identity: it does NOT re-check the predicate.
pub fn[A] Prism::from_predicate(
  predicate : (A) -> Bool,
  expected~ : String = "a value satisfying the predicate",
) -> Prism[A, A] {
  {
    prism_get: a => if predicate(a) { a } else { raise Mismatch(expected~) },
    prism_set: a => a,
  }
}

///|
/// Prism focusing on the payload of `Some`.
pub fn[A] Prism::some() -> Prism[A?, A] {
  {
    prism_get: s => {
      match s {
        Some(a) => a
        None => raise Mismatch(expected="a Some value")
      }
    },
    prism_set: a => Some(a),
  }
}

///|
/// Prism focusing on `None` (with focus `Unit`).
pub fn[A] Prism::none() -> Prism[A?, Unit] {
  {
    prism_get: s => {
      match s {
        None => ()
        Some(_) => raise Mismatch(expected="a None value")
      }
    },
    prism_set: _u => None,
  }
}

///|
/// Prism focusing on the payload of `Ok`.
pub fn[A, E] Prism::success() -> Prism[Result[A, E], A] {
  {
    prism_get: s => {
      match s {
        Ok(a) => a
        Err(_) => raise Mismatch(expected="an Ok value")
      }
    },
    prism_set: a => Ok(a),
  }
}

///|
/// Prism focusing on the payload of `Err`.
pub fn[A, E] Prism::failure() -> Prism[Result[A, E], E] {
  {
    prism_get: s => {
      match s {
        Err(e) => e
        Ok(_) => raise Mismatch(expected="an Err value")
      }
    },
    prism_set: e => Err(e),
  }
}

///|
/// Read the focus, raising `OpticError` when `s` is not in this prism's case
/// (Effect's `getResult`).
pub fn[S, A] Prism::get(self : Prism[S, A], s : S) -> A raise OpticError {
  (self.prism_get)(s)
}

///|
/// Read the focus, or `None` when `s` is not in this prism's case.
pub fn[S, A] Prism::get_option(self : Prism[S, A], s : S) -> A? {
  optic_try(self.prism_get, s)
}

///|
/// Build a whole `S` from a focus value.
pub fn[S, A] Prism::set(self : Prism[S, A], a : A) -> S {
  (self.prism_set)(a)
}

///|
/// Replace the focus. A prism builds the result from `a` alone, so this equals
/// `set(a)` even when `s` is in a different case.
pub fn[S, A] Prism::replace(self : Prism[S, A], _s : S, a : A) -> S {
  (self.prism_set)(a)
}

///|
/// Apply `f` to the focus when `s` is in this prism's case; otherwise return
/// `s` unchanged.
pub fn[S, A] Prism::modify(self : Prism[S, A], s : S, f : (A) -> A) -> S {
  match optic_try(self.prism_get, s) {
    Some(a) => (self.prism_set)(f(a))
    None => s
  }
}

///|
/// Compose with a prism on the focus (case of a case).
pub fn[S, A, B] Prism::compose(
  self : Prism[S, A],
  that : Prism[A, B],
) -> Prism[S, B] {
  let g1 = self.prism_get
  let s1 = self.prism_set
  let g2 = that.prism_get
  let s2 = that.prism_set
  { prism_get: s => g2(g1(s)), prism_set: b => s1(s2(b)), }
}

///|
/// Compose with an iso on the focus (`S ->? A` then `A <-> B`).
pub fn[S, A, B] Prism::compose_iso(
  self : Prism[S, A],
  that : Iso[A, B],
) -> Prism[S, B] {
  self.compose(that.to_prism())
}

///|
/// Compose with a lens on the focus; the result is an `Optional`.
pub fn[S, A, B] Prism::compose_lens(
  self : Prism[S, A],
  that : Lens[A, B],
) -> Optional[S, B] {
  self.to_optional().compose(that.to_optional())
}

///|
/// Compose with an optional on the focus.
pub fn[S, A, B] Prism::compose_optional(
  self : Prism[S, A],
  that : Optional[A, B],
) -> Optional[S, B] {
  self.to_optional().compose(that)
}

///|
/// View this prism as an `Optional`. Replacing only succeeds when `s` matches
/// the prism; otherwise `try_replace` raises `OpticError` and `replace` leaves `s` unchanged.
pub fn[S, A] Prism::to_optional(self : Prism[S, A]) -> Optional[S, A] {
  let get = self.prism_get
  let set = self.prism_set
  {
    opt_get: get,
    opt_replace: (s, a) => {
      ignore(get(s))
      set(a)
    },
  }
}

// ---------------------------------------------------------------------------
// Optional
// ---------------------------------------------------------------------------

///|
/// The most general single-focus optic: both reading and writing may fail
/// (a map key that may be absent, a field inside an enum variant, ...).
pub struct Optional[S, A] {
  priv opt_get : (S) -> A raise OpticError
  priv opt_replace : (S, A) -> S raise OpticError
}

///|
/// Build an `Optional` from a getter and an immutable setter `replace(s, a)`,
/// both of which may raise `OpticError`.
pub fn[S, A] Optional::make(
  get : (S) -> A raise OpticError,
  replace : (S, A) -> S raise OpticError,
) -> Optional[S, A] {
  { opt_get: get, opt_replace: replace, }
}

///|
/// Optional on an EXISTING map key: reading and replacing both fail with
/// `MissingKey` when the key is absent (it never inserts). The source map is
/// never mutated.
pub fn[K : Hash + Eq + Show, V] Optional::at(key : K) -> Optional[Map[K, V], V] {
  {
    opt_get: m => {
      match m.get(key) {
        Some(v) => v
        None => raise MissingKey(key=Show::to_string(key))
      }
    },
    opt_replace: (m, v) => {
      if m.contains(key) {
        let out = m.copy()
        out[key] = v
        out
      } else {
        raise MissingKey(key=Show::to_string(key))
      }
    },
  }
}

///|
/// Optional on an EXISTING array index: reading and replacing both fail with
/// `MissingKey` when `index` is out of bounds. The source array is never mutated.
pub fn[A] Optional::index(index : Int32) -> Optional[Array[A], A] {
  {
    opt_get: xs => {
      if index >= 0 && index < xs.length() {
        xs[index]
      } else {
        raise MissingKey(key=index.to_string())
      }
    },
    opt_replace: (xs, a) => {
      if index >= 0 && index < xs.length() {
        let out = xs.copy()
        out[index] = a
        out
      } else {
        raise MissingKey(key=index.to_string())
      }
    },
  }
}

///|
/// Read the focus, raising `OpticError` when the optic cannot focus
/// (Effect's `getResult`).
pub fn[S, A] Optional::get(self : Optional[S, A], s : S) -> A raise OpticError {
  (self.opt_get)(s)
}

///|
/// Read the focus, or `None` when the optic cannot focus.
pub fn[S, A] Optional::get_option(self : Optional[S, A], s : S) -> A? {
  optic_try(self.opt_get, s)
}

///|
/// Return a copy of `s` with the focus replaced by `a`, raising `OpticError`
/// when the optic cannot focus (Effect's `replaceResult`).
pub fn[S, A] Optional::try_replace(
  self : Optional[S, A],
  s : S,
  a : A,
) -> S raise OpticError {
  (self.opt_replace)(s, a)
}

///|
/// Return a copy of `s` with the focus replaced by `a`, or `s` unchanged when
/// the optic cannot focus.
pub fn[S, A] Optional::replace(self : Optional[S, A], s : S, a : A) -> S {
  (self.opt_replace)(s, a) catch {
    _ => s
  }
}

///|
/// Return a copy of `s` with `f` applied to the focus, or `s` unchanged when
/// the optic cannot focus.
pub fn[S, A] Optional::modify(self : Optional[S, A], s : S, f : (A) -> A) -> S {
  match optic_try(self.opt_get, s) {
    Some(a) => self.replace(s, f(a))
    None => s
  }
}

///|
/// Compose with an optional on the focus. Replacing through the composition
/// requires that BOTH optics can currently focus (so a prism step never turns a
/// value into a different case); otherwise it fails with the first error.
pub fn[S, A, B] Optional::compose(
  self : Optional[S, A],
  that : Optional[A, B],
) -> Optional[S, B] {
  let g1 = self.opt_get
  let r1 = self.opt_replace
  let g2 = that.opt_get
  let r2 = that.opt_replace
  {
    opt_get: s => g2(g1(s)),
    opt_replace: (s, b) => {
      let a = g1(s)
      ignore(g2(a))
      r1(s, r2(a, b))
    },
  }
}

///|
/// Compose with an iso on the focus.
pub fn[S, A, B] Optional::compose_iso(
  self : Optional[S, A],
  that : Iso[A, B],
) -> Optional[S, B] {
  self.compose(that.to_optional())
}

///|
/// Compose with a lens on the focus.
pub fn[S, A, B] Optional::compose_lens(
  self : Optional[S, A],
  that : Lens[A, B],
) -> Optional[S, B] {
  self.compose(that.to_optional())
}

///|
/// Compose with a prism on the focus.
pub fn[S, A, B] Optional::compose_prism(
  self : Optional[S, A],
  that : Prism[A, B],
) -> Optional[S, B] {
  self.compose(that.to_optional())
}

// ---------------------------------------------------------------------------
// Traversal
// ---------------------------------------------------------------------------

///|
/// An optic focusing on zero or more `A` elements inside `S` (an
/// `Optional[S, Array[A]]` with element-wise helpers).
pub struct Traversal[S, A] {
  priv inner : Optional[S, Array[A]]
}

///|
/// Traversal over all elements of an array.
pub fn[A] Traversal::array() -> Traversal[Array[A], A] {
  { inner: { opt_get: xs => xs, opt_replace: (_xs, ys) => ys, }, }
}

///|
/// Treat an optional focusing on an array as a traversal of its elements.
pub fn[S, A] Traversal::from_optional(
  optional : Optional[S, Array[A]],
) -> Traversal[S, A] {
  { inner: optional, }
}

///|
/// Treat a lens focusing on an array as a traversal of its elements.
pub fn[S, A] Traversal::from_lens(lens : Lens[S, Array[A]]) -> Traversal[S, A] {
  { inner: lens.to_optional(), }
}

///|
/// The underlying `Optional` on the whole array of focused elements.
pub fn[S, A] Traversal::to_optional(
  self : Traversal[S, A],
) -> Optional[S, Array[A]] {
  self.inner
}

///|
/// Narrow every element with `inner` (Effect's `forEach`). Reading collects
/// the focus of each element `inner` can focus on (others are skipped);
/// replacing writes back, in order, into exactly those elements and fails with
/// `LengthMismatch` when the replacement count differs.
pub fn[S, A, B] Traversal::each(
  self : Traversal[S, A],
  inner : Optional[A, B],
) -> Traversal[S, B] {
  let outer = self.inner
  {
    inner: {
      opt_get: s => {
        let bs : Array[B] = []
        for x in (outer.opt_get)(s) {
          if optic_try(inner.opt_get, x) is Some(b) {
            bs.push(b)
          }
        }
        bs
      },
      opt_replace: (s, bs) => {
        let xs = (outer.opt_get)(s)
        let idxs : Array[Int32] = []
        for i, x in xs {
          if optic_try(inner.opt_get, x) is Some(_) {
            idxs.push(i)
          }
        }
        if bs.length() != idxs.length() {
          raise LengthMismatch(expected=idxs.length(), actual=bs.length())
        }
        let out = xs.copy()
        for k, i in idxs {
          out[i] = (inner.opt_replace)(xs[i], bs[k]) catch {
            e => raise AtIndex(index=i, cause=e)
          }
        }
        (outer.opt_replace)(s, out)
      },
    },
  }
}

///|
/// All focused elements (a fresh array); empty when the traversal cannot focus.
pub fn[S, A] Traversal::get_all(self : Traversal[S, A], s : S) -> Array[A] {
  match optic_try(self.inner.opt_get, s) {
    Some(xs) => xs.copy()
    None => []
  }
}

///|
/// Return a copy of `s` with `f` applied to every focused element, or `s`
/// unchanged when the traversal cannot focus.
pub fn[S, A] Traversal::modify_all(
  self : Traversal[S, A],
  s : S,
  f : (A) -> A,
) -> S {
  match optic_try(self.inner.opt_get, s) {
    Some(xs) => self.inner.replace(s, xs.map(f))
    None => s
  }
}
