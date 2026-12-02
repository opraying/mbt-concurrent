/// - **Overlay**: higher-order — Total-order combinators: three-way `Ordering` and composable `Order[A]` comparators (flip, combine, map_input, tuple/array lifting, stable sort).

///|
/// Result of a three-way comparison: `Less`, `Equal` or `Greater`
/// (Effect's `-1 | 0 | 1`).
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum Ordering {
  Less
  Equal
  Greater
}

///|
pub impl Show for Ordering with fn output(self, logger) {
  logger.write_string(
    match self {
      Less => "Less"
      Equal => "Equal"
      Greater => "Greater"
    },
  )
}

///|
/// Classify the sign of a `Compare::compare`-style integer: negative is `Less`,
/// zero is `Equal`, positive is `Greater`.
pub fn Ordering::from_int(n : Int32) -> Ordering {
  if n < 0 {
    Less
  } else if n > 0 {
    Greater
  } else {
    Equal
  }
}

///|
/// Convert to the canonical integer `-1`, `0` or `1`.
pub fn Ordering::to_int(self : Ordering) -> Int32 {
  match self {
    Less => -1
    Equal => 0
    Greater => 1
  }
}

///|
/// Invert the ordering: `Less` becomes `Greater` and vice versa; `Equal` is unchanged.
pub fn Ordering::reverse(self : Ordering) -> Ordering {
  match self {
    Less => Greater
    Equal => Equal
    Greater => Less
  }
}

///|
/// Pattern-match on the ordering with one lazy handler per case; only the
/// selected handler is evaluated.
pub fn[A] Ordering::match_(
  self : Ordering,
  on_less_than~ : () -> A,
  on_equal~ : () -> A,
  on_greater_than~ : () -> A,
) -> A {
  match self {
    Less => on_less_than()
    Equal => on_equal()
    Greater => on_greater_than()
  }
}

///|
/// Lexicographic combination: `self` unless it is `Equal`, in which case `that`.
pub fn Ordering::combine(self : Ordering, that : Ordering) -> Ordering {
  if self is Equal {
    that
  } else {
    self
  }
}

///|
/// First non-`Equal` ordering of `items` (`Equal` when there is none or `items` is empty).
pub fn Ordering::combine_all(items : ArrayView[Ordering]) -> Ordering {
  for item in items {
    if !(item is Equal) {
      return item
    }
  }
  Equal
}

///|
/// `Reducer` (monoid) over orderings: identity `Equal`, combine = first non-`Equal`.
pub fn Ordering::reducer() -> Reducer[Ordering] {
  Reducer::make(Equal, (a, b) => a.combine(b))
}

///|
/// Total order on `A`: a reusable, composable comparison function.
///
/// `compare` always returns exactly `-1`, `0` or `1`.
pub struct Order[A] {
  priv compare_fn : (A, A) -> Int32
}

///|
fn order_sign(n : Int32) -> Int32 {
  if n < 0 {
    -1
  } else if n > 0 {
    1
  } else {
    0
  }
}

///|
/// Build an `Order[A]` from a three-way comparison function (negative / zero /
/// positive, like `Compare::compare`). The result is normalised to `-1 | 0 | 1`.
pub fn[A] Order::make(compare : (A, A) -> Int32) -> Order[A] {
  { compare_fn: (a, b) => order_sign(compare(a, b)), }
}

///|
/// The natural order of a type implementing `Compare`
/// (Effect's `Order.BigInt`, `Order.Boolean`, ...). For dictionary order on
/// strings use `Order::string()`, and for NaN-safe doubles `Order::double()`.
pub fn[A : Compare] Order::from_compare() -> Order[A] {
  { compare_fn: (a, b) => order_sign(a.compare(b)), }
}

///|
/// Lexicographic (dictionary) order on strings by UTF-16 code unit, like
/// Effect's `Order.String`: `"Bob" > "Alice"` and `"ab" < "b"`.
///
/// This differs from `Order::from_compare()` on `String`: MoonBit's built-in
/// `Compare` for `String` compares lengths first (`"b" < "ab"`).
pub fn Order::string() -> Order[String] {
  { compare_fn: (a, b) => order_sign(a.lexical_compare(b)), }
}

///|
/// Order on `Double` with Effect's `Order.Number` semantics: `NaN` equals `NaN`
/// and is less than every other number.
pub fn Order::double() -> Order[Double] {
  {
    compare_fn: (a, b) => {
      if a.is_nan() {
        if b.is_nan() {
          0
        } else {
          -1
        }
      } else if b.is_nan() {
        1
      } else if a < b {
        -1
      } else if a > b {
        1
      } else {
        0
      }
    },
  }
}

///|
/// Order values by a `Compare` key extracted with `key`
/// (shorthand for `Order::from_compare().map_input(key)`).
pub fn[A, K : Compare] Order::by(key : (A) -> K) -> Order[A] {
  { compare_fn: (a, b) => order_sign(key(a).compare(key(b))), }
}

///|
/// An order under which every pair of values is equal (identity of `combine`).
pub fn[A] Order::always_equal() -> Order[A] {
  { compare_fn: (_a, _b) => 0, }
}

///|
/// Compare two values: `-1` if `left < right`, `0` if equal, `1` if `left > right`.
pub fn[A] Order::compare(self : Order[A], left : A, right : A) -> Int32 {
  (self.compare_fn)(left, right)
}

///|
/// Compare two values and return the result as an `Ordering`.
pub fn[A] Order::ordering(self : Order[A], left : A, right : A) -> Ordering {
  Ordering::from_int((self.compare_fn)(left, right))
}

///|
/// The underlying comparison function, e.g. for `Array::sort_by`.
pub fn[A] Order::to_fn(self : Order[A]) -> (A, A) -> Int32 {
  self.compare_fn
}

///|
/// Reverse the order (ascending becomes descending).
#alias(reverse)
pub fn[A] Order::flip(self : Order[A]) -> Order[A] {
  let f = self.compare_fn
  { compare_fn: (a, b) => f(b, a), }
}

///|
/// Lexicographic combination: compare with `self` first and use `that` only to
/// break ties.
pub fn[A] Order::combine(self : Order[A], that : Order[A]) -> Order[A] {
  let f = self.compare_fn
  let g = that.compare_fn
  {
    compare_fn: (a, b) => {
      let out = f(a, b)
      if out != 0 {
        out
      } else {
        g(a, b)
      }
    },
  }
}

///|
/// Break ties of `self` by a `Compare` key
/// (shorthand for `self.combine(Order::by(key))`).
pub fn[A, K : Compare] Order::then_by(
  self : Order[A],
  key : (A) -> K,
) -> Order[A] {
  self.combine(Order::by(key))
}

///|
/// Lexicographic combination of all `orders`, in sequence: the first non-zero
/// result wins. An empty collection yields `Order::always_equal()`.
pub fn[A] Order::combine_all(orders : ArrayView[Order[A]]) -> Order[A] {
  let orders = orders.to_owned()
  {
    compare_fn: (a, b) => {
      for o in orders {
        let out = (o.compare_fn)(a, b)
        if out != 0 {
          return out
        }
      }
      0
    },
  }
}

///|
/// Contramap: order values of `B` by first projecting them to `A` with `f`.
pub fn[A, B] Order::map_input(self : Order[A], f : (B) -> A) -> Order[B] {
  let cmp = self.compare_fn
  { compare_fn: (x, y) => cmp(f(x), f(y)), }
}

///|
/// Order on pairs: compare the first components, then the second.
pub fn[A, B] Order::tuple2(
  first : Order[A],
  second : Order[B],
) -> Order[(A, B)] {
  let f = first.compare_fn
  let g = second.compare_fn
  {
    compare_fn: (x, y) => {
      let out = f(x.0, y.0)
      if out != 0 {
        out
      } else {
        g(x.1, y.1)
      }
    },
  }
}

///|
/// Order on triples: compare component by component, left to right.
pub fn[A, B, C] Order::tuple3(
  first : Order[A],
  second : Order[B],
  third : Order[C],
) -> Order[(A, B, C)] {
  let f = first.compare_fn
  let g = second.compare_fn
  let h = third.compare_fn
  {
    compare_fn: (x, y) => {
      let out = f(x.0, y.0)
      if out != 0 {
        return out
      }
      let out = g(x.1, y.1)
      if out != 0 {
        out
      } else {
        h(x.2, y.2)
      }
    },
  }
}

///|
/// Lexicographic order on arrays: compare element by element and stop at the
/// first difference; if one array is a prefix of the other the shorter one is less.
/// (MoonBit's built-in `Compare` for `Array` compares lengths first instead.)
pub fn[A] Order::array(self : Order[A]) -> Order[Array[A]] {
  let cmp = self.compare_fn
  {
    compare_fn: (xs, ys) => {
      let a_len = xs.length()
      let b_len = ys.length()
      let len = if a_len < b_len { a_len } else { b_len }
      for i in 0..<len {
        let out = cmp(xs[i], ys[i])
        if out != 0 {
          return out
        }
      }
      order_sign(a_len.compare(b_len))
    },
  }
}

///|
/// `true` when `left` is strictly less than `right`.
pub fn[A] Order::is_less_than(self : Order[A], left : A, right : A) -> Bool {
  (self.compare_fn)(left, right) < 0
}

///|
/// `true` when `left` is strictly greater than `right`.
pub fn[A] Order::is_greater_than(self : Order[A], left : A, right : A) -> Bool {
  (self.compare_fn)(left, right) > 0
}

///|
/// `true` when `left` is less than or equal to `right`.
pub fn[A] Order::is_less_than_or_equal_to(
  self : Order[A],
  left : A,
  right : A,
) -> Bool {
  (self.compare_fn)(left, right) <= 0
}

///|
/// `true` when `left` is greater than or equal to `right`.
pub fn[A] Order::is_greater_than_or_equal_to(
  self : Order[A],
  left : A,
  right : A,
) -> Bool {
  (self.compare_fn)(left, right) >= 0
}

///|
/// The smaller of two values; `left` when they compare equal.
pub fn[A] Order::min(self : Order[A], left : A, right : A) -> A {
  if (self.compare_fn)(left, right) <= 0 {
    left
  } else {
    right
  }
}

///|
/// The larger of two values; `left` when they compare equal.
pub fn[A] Order::max(self : Order[A], left : A, right : A) -> A {
  if (self.compare_fn)(left, right) >= 0 {
    left
  } else {
    right
  }
}

///|
/// Restrict `value` to the inclusive range `[minimum, maximum]`
/// (`min(max(value, minimum), maximum)`).
pub fn[A] Order::clamp(
  self : Order[A],
  value : A,
  minimum~ : A,
  maximum~ : A,
) -> A {
  self.min(self.max(value, minimum), maximum)
}

///|
/// `true` when `minimum <= value <= maximum` (both bounds inclusive).
pub fn[A] Order::is_between(
  self : Order[A],
  value : A,
  minimum~ : A,
  maximum~ : A,
) -> Bool {
  (self.compare_fn)(value, minimum) >= 0 &&
  (self.compare_fn)(value, maximum) <= 0
}

///|
/// Stable sort: a new array with the elements of `items` in ascending order;
/// elements that compare equal keep their relative input order.
pub fn[A] Order::sort(self : Order[A], items : ArrayView[A]) -> Array[A] {
  let buf = FixedArray::from_array(items)
  buf.stable_sort_by(self.compare_fn)
  Array::from_fixed_array(buf)
}

///|
/// `true` when every adjacent pair of `items` is in non-descending order.
pub fn[A] Order::is_sorted(self : Order[A], items : ArrayView[A]) -> Bool {
  for i in 1..<items.length() {
    if (self.compare_fn)(items[i - 1], items[i]) > 0 {
      return false
    }
  }
  true
}

///|
/// The equivalence induced by this order: values are equivalent when they
/// compare as `0`.
pub fn[A] Order::to_equivalence(self : Order[A]) -> Equivalence[A] {
  let cmp = self.compare_fn
  Equivalence::make((a, b) => cmp(a, b) == 0)
}

///|
/// `Reducer` (monoid) over orders of `A`: identity `Order::always_equal()`,
/// combine = lexicographic `Order::combine`.
pub fn[A] Order::make_reducer() -> Reducer[Order[A]] {
  Reducer::make(Order::always_equal(), (a, b) => a.combine(b))
}
