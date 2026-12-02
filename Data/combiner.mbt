/// - **Overlay**: higher-order — Associative `Combiner[A]` (semigroup) and `Reducer[A]` (monoid) algebraic combinators.

///|
/// Associative binary combiner (`Semigroup`) for merging values of type `A`.
pub struct Combiner[A] {
  priv combine_fn : (A, A) -> A
}

///|
/// Construct a `Combiner[A]` from an associative binary combine function.
pub fn[A] Combiner::make(combine : (A, A) -> A) -> Combiner[A] {
  { combine_fn: combine, }
}

///|
/// Combine two values using this combiner.
pub fn[A] Combiner::combine(self : Combiner[A], left : A, right : A) -> A {
  (self.combine_fn)(left, right)
}

///|
/// Fold a non-empty sequence `(first, rest)` left-to-right using this combiner.
pub fn[A] Combiner::combine_all_non_empty(
  self : Combiner[A],
  first : A,
  rest : ArrayView[A],
) -> A {
  let mut acc = first
  for item in rest {
    acc = (self.combine_fn)(acc, item)
  }
  acc
}

///|
/// Swap the argument order: `flip(c).combine(a, b) == c.combine(b, a)`.
pub fn[A] Combiner::flip(self : Combiner[A]) -> Combiner[A] {
  let f = self.combine_fn
  { combine_fn: (a, b) => f(b, a), }
}

///|
/// `Combiner` that ignores both arguments and always returns `value`.
pub fn[A] Combiner::constant(value : A) -> Combiner[A] {
  { combine_fn: (_a, _b) => value, }
}

///|
/// Insert `middle` between the two values being combined:
/// `combine(a, b)` becomes `self.combine(a, self.combine(middle, b))`.
pub fn[A] Combiner::intercalate(self : Combiner[A], middle : A) -> Combiner[A] {
  let f = self.combine_fn
  { combine_fn: (a, b) => f(a, f(middle, b)), }
}

///|
/// `Combiner` keeping the smaller value under `order` (Effect's `Combiner.min(order)`);
/// the right value when they compare equal.
pub fn[A] Combiner::min_by(order : Order[A]) -> Combiner[A] {
  { combine_fn: (a, b) => if order.compare(a, b) < 0 { a } else { b }, }
}

///|
/// `Combiner` keeping the larger value under `order` (Effect's `Combiner.max(order)`);
/// the right value when they compare equal.
pub fn[A] Combiner::max_by(order : Order[A]) -> Combiner[A] {
  { combine_fn: (a, b) => if order.compare(a, b) > 0 { a } else { b }, }
}

///|
/// `Combiner` summing `Int32` values.
pub fn Combiner::sum_int() -> Combiner[Int32] {
  Combiner::make((a, b) => a + b)
}

///|
/// `Combiner` summing `Int64` values.
pub fn Combiner::sum_int64() -> Combiner[Int64] {
  Combiner::make((a, b) => a + b)
}

///|
/// `Combiner` summing `Double` values.
pub fn Combiner::sum_double() -> Combiner[Double] {
  Combiner::make((a, b) => a + b)
}

///|
/// `Combiner` keeping the minimum of two comparable values.
pub fn[A : Compare] Combiner::min() -> Combiner[A] {
  Combiner::make((a, b) => if a.compare(b) <= 0 { a } else { b })
}

///|
/// `Combiner` keeping the maximum of two comparable values.
pub fn[A : Compare] Combiner::max() -> Combiner[A] {
  Combiner::make((a, b) => if a.compare(b) >= 0 { a } else { b })
}

///|
/// `Combiner` concatenating strings.
pub fn Combiner::concat_string() -> Combiner[String] {
  Combiner::make((a, b) => a + b)
}

///|
/// `Combiner` concatenating arrays into a fresh array without mutating inputs.
pub fn[A] Combiner::concat_array() -> Combiner[Array[A]] {
  Combiner::make((a, b) => {
    let out : Array[A] = Array(capacity=a.length() + b.length())
    for x in a {
      out.push(x)
    }
    for x in b {
      out.push(x)
    }
    out
  })
}

///|
/// `Combiner` always returning the left (first) value.
pub fn[A] Combiner::first() -> Combiner[A] {
  Combiner::make((a, _b) => a)
}

///|
/// `Combiner` always returning the right (last) value.
pub fn[A] Combiner::last() -> Combiner[A] {
  Combiner::make((_a, b) => b)
}

///|
/// Associative binary reducer with an identity `initial` value (`Monoid`).
pub struct Reducer[A] {
  priv initial_val : A
  priv combine_fn : (A, A) -> A
}

///|
/// Construct a `Reducer[A]` from an identity value and an associative combine function.
pub fn[A] Reducer::make(initial : A, combine : (A, A) -> A) -> Reducer[A] {
  { initial_val: initial, combine_fn: combine, }
}

///|
/// Lift an existing `Combiner[A]` into a `Reducer[A]` by supplying an identity value.
pub fn[A] Reducer::from_combiner(
  initial : A,
  combiner : Combiner[A],
) -> Reducer[A] {
  { initial_val: initial, combine_fn: combiner.combine_fn, }
}

///|
/// Return the identity (`initial`) value of this reducer.
pub fn[A] Reducer::initial(self : Reducer[A]) -> A {
  self.initial_val
}

///|
/// Combine two values using this reducer.
pub fn[A] Reducer::combine(self : Reducer[A], left : A, right : A) -> A {
  (self.combine_fn)(left, right)
}

///|
/// Fold all elements of `items` left-to-right starting from `initial`.
pub fn[A] Reducer::combine_all(self : Reducer[A], items : ArrayView[A]) -> A {
  let mut acc = self.initial_val
  for item in items {
    acc = (self.combine_fn)(acc, item)
  }
  acc
}

///|
/// Swap the argument order of `combine`, keeping the same initial value.
/// `combine_all` of the result therefore folds each new item onto the left.
pub fn[A] Reducer::flip(self : Reducer[A]) -> Reducer[A] {
  let f = self.combine_fn
  { initial_val: self.initial_val, combine_fn: (a, b) => f(b, a), }
}

///|
/// Forget the initial value, viewing this reducer as a plain `Combiner[A]`.
pub fn[A] Reducer::to_combiner(self : Reducer[A]) -> Combiner[A] {
  { combine_fn: self.combine_fn, }
}

///|
/// `Reducer` summing `Int32` values starting from `0`.
pub fn Reducer::sum_int() -> Reducer[Int32] {
  Reducer::make(0, (a, b) => a + b)
}

///|
/// `Reducer` summing `Int64` values starting from `0L`.
pub fn Reducer::sum_int64() -> Reducer[Int64] {
  Reducer::make(0L, (a, b) => a + b)
}

///|
/// `Reducer` summing `Double` values starting from `0.0`.
pub fn Reducer::sum_double() -> Reducer[Double] {
  Reducer::make(0.0, (a, b) => a + b)
}

///|
/// `Reducer` concatenating strings starting from `""`.
pub fn Reducer::concat_string() -> Reducer[String] {
  Reducer::make("", (a, b) => a + b)
}
