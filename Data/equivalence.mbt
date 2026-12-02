/// - **Overlay**: higher-order — Composable `Equivalence[A]` relations (combine, map_input, tuple/array/record lifting) over MoonBit's `Eq`.

///|
/// Equivalence relation on `A`: a reusable, composable `(A, A) -> Bool` that
/// is expected to be reflexive, symmetric and transitive.
pub struct Equivalence[A] {
  priv equals_fn : (A, A) -> Bool
}

///|
/// Build an `Equivalence[A]` from a comparison function.
pub fn[A] Equivalence::make(is_equivalent : (A, A) -> Bool) -> Equivalence[A] {
  { equals_fn: is_equivalent, }
}

///|
/// The equivalence of a type implementing `Eq` (Effect's `strictEqual`,
/// `Equivalence.String`, `Equivalence.Boolean`, ...).
pub fn[A : Eq] Equivalence::from_eq() -> Equivalence[A] {
  { equals_fn: (a, b) => a == b, }
}

///|
/// Equivalence on `Double` with Effect's `Equivalence.Number` semantics:
/// like `==`, except that `NaN` is equivalent to `NaN`.
pub fn Equivalence::double() -> Equivalence[Double] {
  { equals_fn: (a, b) => a == b || (a.is_nan() && b.is_nan()), }
}

///|
/// Compare values by an `Eq` key extracted with `key`
/// (shorthand for `Equivalence::from_eq().map_input(key)`).
pub fn[A, K : Eq] Equivalence::by(key : (A) -> K) -> Equivalence[A] {
  { equals_fn: (a, b) => key(a) == key(b), }
}

///|
/// `true` when `left` and `right` are equivalent.
pub fn[A] Equivalence::equals(
  self : Equivalence[A],
  left : A,
  right : A,
) -> Bool {
  (self.equals_fn)(left, right)
}

///|
/// The underlying comparison function.
pub fn[A] Equivalence::to_fn(self : Equivalence[A]) -> (A, A) -> Bool {
  self.equals_fn
}

///|
/// Logical AND: values are equivalent only when both `self` and `that` say so
/// (`that` is not consulted when `self` already fails).
pub fn[A] Equivalence::combine(
  self : Equivalence[A],
  that : Equivalence[A],
) -> Equivalence[A] {
  let f = self.equals_fn
  let g = that.equals_fn
  { equals_fn: (a, b) => f(a, b) && g(a, b), }
}

///|
/// Logical AND of all `equivalences`, short-circuiting on the first failure.
/// An empty collection yields an equivalence that is always `true`.
pub fn[A] Equivalence::combine_all(
  equivalences : ArrayView[Equivalence[A]],
) -> Equivalence[A] {
  let equivalences = equivalences.to_owned()
  {
    equals_fn: (a, b) => {
      for e in equivalences {
        if !(e.equals_fn)(a, b) {
          return false
        }
      }
      true
    },
  }
}

///|
/// Contramap: compare values of `B` by first projecting them to `A` with `f`.
pub fn[A, B] Equivalence::map_input(
  self : Equivalence[A],
  f : (B) -> A,
) -> Equivalence[B] {
  let eq = self.equals_fn
  { equals_fn: (x, y) => eq(f(x), f(y)), }
}

///|
/// Equivalence on pairs: both components must be equivalent.
pub fn[A, B] Equivalence::tuple2(
  first : Equivalence[A],
  second : Equivalence[B],
) -> Equivalence[(A, B)] {
  let f = first.equals_fn
  let g = second.equals_fn
  { equals_fn: (x, y) => f(x.0, y.0) && g(x.1, y.1), }
}

///|
/// Equivalence on triples: all three components must be equivalent.
pub fn[A, B, C] Equivalence::tuple3(
  first : Equivalence[A],
  second : Equivalence[B],
  third : Equivalence[C],
) -> Equivalence[(A, B, C)] {
  let f = first.equals_fn
  let g = second.equals_fn
  let h = third.equals_fn
  { equals_fn: (x, y) => f(x.0, y.0) && g(x.1, y.1) && h(x.2, y.2), }
}

///|
/// Equivalence on arrays: same length and pairwise-equivalent elements
/// (empty arrays are equivalent).
pub fn[A] Equivalence::array(self : Equivalence[A]) -> Equivalence[Array[A]] {
  let eq = self.equals_fn
  {
    equals_fn: (xs, ys) => {
      if xs.length() != ys.length() {
        return false
      }
      for i in 0..<xs.length() {
        if !eq(xs[i], ys[i]) {
          return false
        }
      }
      true
    },
  }
}

///|
/// Equivalence on maps (Effect's `Equivalence.Record`): same key set and
/// equivalent values under every key; insertion order is ignored.
pub fn[K : Hash + Eq, A] Equivalence::record(
  self : Equivalence[A],
) -> Equivalence[Map[K, A]] {
  let eq = self.equals_fn
  {
    equals_fn: (xs, ys) => {
      if xs.length() != ys.length() {
        return false
      }
      for k, v in xs {
        match ys.get(k) {
          Some(w) => if !eq(v, w) { return false }
          None => return false
        }
      }
      true
    },
  }
}

///|
/// `Reducer` (monoid) over equivalences of `A`: identity = always `true`,
/// combine = logical AND (`Equivalence::combine`).
pub fn[A] Equivalence::make_reducer() -> Reducer[Equivalence[A]] {
  Reducer::make(Equivalence::make((_a, _b) => true), (a, b) => a.combine(b))
}
