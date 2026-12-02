/// - **Overlay**: higher-order — Integrated-shrinking generators (`ShrinkTree[A]`, `Gen[A]`) for deterministic property-based testing.

///|
/// Lazy rose tree holding a generated `value` and its progressively simpler shrink candidates.
pub struct ShrinkTree[A] {
  priv value_ : A
  priv shrinks_ : () -> Array[ShrinkTree[A]]
}

///|
/// Construct a `ShrinkTree[A]` from a root `value` and a lazy thunk producing shrink subtrees.
pub fn[A] ShrinkTree::make(
  value : A,
  shrinks : () -> Array[ShrinkTree[A]],
) -> ShrinkTree[A] {
  { value_: value, shrinks_: shrinks, }
}

///|
/// Construct a leaf `ShrinkTree[A]` with no shrink candidates.
pub fn[A] ShrinkTree::singleton(value : A) -> ShrinkTree[A] {
  { value_: value, shrinks_: () => [], }
}

///|
/// Return the root value of this shrink tree.
pub fn[A] ShrinkTree::value(self : ShrinkTree[A]) -> A {
  self.value_
}

///|
/// Force and return the immediate shrink subtrees of this node.
pub fn[A] ShrinkTree::shrinks(self : ShrinkTree[A]) -> Array[ShrinkTree[A]] {
  (self.shrinks_)()
}

///|
/// Functorially map `f` over every value in the shrink tree, preserving shrink structure.
pub fn[A, B] ShrinkTree::map(
  self : ShrinkTree[A],
  f : (A) -> B,
) -> ShrinkTree[B] {
  let root = f(self.value_)
  {
    value_: root,
    shrinks_: () => {
      let children = (self.shrinks_)()
      let out : Array[ShrinkTree[B]] = []
      for c in children {
        out.push(c.map(f))
      }
      out
    },
  }
}

///|
/// Monadic bind over shrink trees, preserving both outer and inner shrink candidates.
pub fn[A, B] ShrinkTree::flat_map(
  self : ShrinkTree[A],
  f : (A) -> ShrinkTree[B],
) -> ShrinkTree[B] {
  let inner = f(self.value_)
  {
    value_: inner.value_,
    shrinks_: () => {
      let out : Array[ShrinkTree[B]] = []
      for outer_child in (self.shrinks_)() {
        out.push(outer_child.flat_map(f))
      }
      for inner_child in (inner.shrinks_)() {
        out.push(inner_child)
      }
      out
    },
  }
}

///|
/// Filter shrink candidates so only values satisfying `pred` remain in the tree.
pub fn[A] ShrinkTree::filter(
  self : ShrinkTree[A],
  pred : (A) -> Bool,
) -> ShrinkTree[A] {
  {
    value_: self.value_,
    shrinks_: () => {
      let out : Array[ShrinkTree[A]] = []
      for c in (self.shrinks_)() {
        if pred(c.value_) {
          out.push(c.filter(pred))
        }
      }
      out
    },
  }
}

///|
/// Map and filter a shrink tree simultaneously: returns `None` when `f(root)` is `None`,
/// otherwise keeps valid mapped shrink branches and promotes valid grandchildren across
/// one filtered intermediate candidate (e.g. stepping past an odd integer to reach the next even one).
pub fn[A, B] ShrinkTree::filter_map(
  self : ShrinkTree[A],
  f : (A) -> B?,
) -> ShrinkTree[B]? {
  match f(self.value_) {
    None => None
    Some(root) =>
      Some({
        value_: root,
        shrinks_: () => {
          let out : Array[ShrinkTree[B]] = []
          let rejected : Array[ShrinkTree[A]] = []
          for c in (self.shrinks_)() {
            match c.filter_map(f) {
              Some(mapped) => out.push(mapped)
              None => rejected.push(c)
            }
          }
          let mut promo = 0
          for r in rejected {
            for gc in (r.shrinks_)() {
              if promo >= 32 {
                break
              }
              if gc.filter_map(f) is Some(mapped) {
                out.push(mapped)
                promo = promo + 1
              }
            }
          }
          out
        },
      })
  }
}

///|
/// Deterministic generator producing values with integrated shrinking (`ShrinkTree[A]`).
pub struct Gen[A] {
  priv run_ : (@Concurrent.SimRng, Int32) -> ShrinkTree[A]
}

///|
/// Construct a `Gen[A]` from a raw `(SimRng, size) -> ShrinkTree[A]` function.
pub fn[A] Gen::make(
  run : (@Concurrent.SimRng, Int32) -> ShrinkTree[A],
) -> Gen[A] {
  { run_: run, }
}

///|
/// Run this generator once with `rng` and `size`, returning its full `ShrinkTree[A]`.
pub fn[A] Gen::generate(
  self : Gen[A],
  rng : @Concurrent.SimRng,
  size~ : Int32 = 30,
) -> ShrinkTree[A] {
  (self.run_)(rng, size)
}

///|
/// Sample `count` deterministic values from this generator starting from `seed`.
pub fn[A] Gen::sample(
  self : Gen[A],
  seed~ : UInt64 = 1UL,
  count~ : Int32 = 10,
) -> Array[A] {
  let rng = @Concurrent.SimRng::make(seed)
  let out : Array[A] = []
  let n = if count < 0 { 0 } else { count }
  for i in 0..<n {
    out.push((self.run_)(rng, i + 1).value())
  }
  out
}

///|
/// Generator that always yields `value` with no shrinks.
pub fn[A] Gen::constant(value : A) -> Gen[A] {
  { run_: (_rng, _size) => ShrinkTree::singleton(value), }
}

///|
fn shrink_int_toward(target : Int32, current : Int32) -> ShrinkTree[Int32] {
  ShrinkTree::make(current, () => {
    if current == target {
      return []
    }
    let out : Array[ShrinkTree[Int32]] = []
    let seen : Map[Int32, Bool] = Map([])
    let mut step = current - target
    // First try target itself, then binary halving steps toward target.
    out.push(shrink_int_toward(target, target))
    seen[target] = true
    while step != 0 {
      let half = step / 2
      if half == 0 {
        break
      }
      let cand = current - half
      if cand != current && !seen.contains(cand) {
        seen[cand] = true
        out.push(shrink_int_toward(target, cand))
      }
      step = half
    }
    out
  })
}

///|
fn shrink_int64_toward(target : Int64, current : Int64) -> ShrinkTree[Int64] {
  ShrinkTree::make(current, () => {
    if current == target {
      return []
    }
    let out : Array[ShrinkTree[Int64]] = []
    let seen : Map[Int64, Bool] = Map([])
    let mut step = current - target
    out.push(shrink_int64_toward(target, target))
    seen[target] = true
    while step != 0L {
      let half = step / 2L
      if half == 0L {
        break
      }
      let cand = current - half
      if cand != current && !seen.contains(cand) {
        seen[cand] = true
        out.push(shrink_int64_toward(target, cand))
      }
      step = half
    }
    out
  })
}

///|
/// Generate an `Int32` in the inclusive range `[min_val, max_val]` (bounds may be given in
/// either order), shrinking toward 0 or, when 0 is outside the range, toward the bound
/// closest to 0 (`min_val` for positive ranges, `max_val` for negative ones), like fast-check.
pub fn Gen::int_between(min_val : Int32, max_val : Int32) -> Gen[Int32] {
  let lo = if min_val <= max_val { min_val } else { max_val }
  let hi = if min_val <= max_val { max_val } else { min_val }
  let target = if lo <= 0 && hi >= 0 { 0 } else if hi < 0 { hi } else { lo }
  {
    run_: (rng, _size) => {
      let span = hi.to_int64() - lo.to_int64() + 1L
      let offset = if span <= 1L {
        0L
      } else {
        (rng.next_u64() % span.reinterpret_as_uint64()).reinterpret_as_int64()
      }
      let v = (lo.to_int64() + offset).to_int()
      shrink_int_toward(target, v)
    },
  }
}

///|
/// Generate an `Int64` in the inclusive range `[min_val, max_val]` (bounds may be given in
/// either order), shrinking toward 0 or, when 0 is outside the range, toward the bound
/// closest to 0 (`min_val` for positive ranges, `max_val` for negative ones), like fast-check.
pub fn Gen::int64_between(min_val : Int64, max_val : Int64) -> Gen[Int64] {
  let lo = if min_val <= max_val { min_val } else { max_val }
  let hi = if min_val <= max_val { max_val } else { min_val }
  let target = if lo <= 0L && hi >= 0L { 0L } else if hi < 0L { hi } else { lo }
  {
    run_: (rng, _size) => {
      let v = if lo == hi {
        lo
      } else {
        let span = hi.reinterpret_as_uint64() - lo.reinterpret_as_uint64() + 1UL
        if span == 0UL {
          rng.next_u64().reinterpret_as_int64()
        } else {
          let off = rng.next_u64() % span
          (lo.reinterpret_as_uint64() + off).reinterpret_as_int64()
        }
      }
      shrink_int64_toward(target, v)
    },
  }
}

///|
fn shrink_double_toward_zero(
  current : Double,
  max_depth : Int32,
) -> ShrinkTree[Double] {
  ShrinkTree::make(current, () => {
    if current == 0.0 || max_depth <= 0 {
      return []
    }
    let out : Array[ShrinkTree[Double]] = []
    out.push(ShrinkTree::singleton(0.0))
    let mut step = current
    let mut count = 0
    while count < 12 {
      let half = step / 2.0
      if half == 0.0 || half == current {
        break
      }
      out.push(shrink_double_toward_zero(half, max_depth - 1))
      let upper = current - half
      if upper != half && upper != current && upper > 0.0 {
        out.push(shrink_double_toward_zero(upper, max_depth - 1))
      }
      step = half
      count = count + 1
    }
    out
  })
}

///|
/// Generate a `Double` in `[0.0, 1.0)`, shrinking toward `0.0` via multi-step binary halving.
pub fn Gen::double_unit() -> Gen[Double] {
  { run_: (rng, _size) => shrink_double_toward_zero(rng.next_double(), 32), }
}

///|
/// Generate a `Bool`, shrinking `true` toward `false`.
pub fn Gen::bool() -> Gen[Bool] {
  {
    run_: (rng, _size) => {
      let b = (rng.next_u64() & 1UL) == 1UL
      if b {
        ShrinkTree::make(true, () => [ShrinkTree::singleton(false)])
      } else {
        ShrinkTree::singleton(false)
      }
    },
  }
}

///|
/// Generate a `Char` whose Unicode scalar lies in `[min_code, max_code]`, shrinking toward `min_code`.
pub fn Gen::char_range(min_code : Int32, max_code : Int32) -> Gen[Char] {
  Gen::int_between(min_code, max_code).map(c => Int32::unsafe_to_char(c))
}

///|
/// Generate a printable ASCII string (`0x20..=0x7E`) up to `max_len`, shrinking length and characters.
pub fn Gen::ascii_string(max_len~ : Int32 = 24) -> Gen[String] {
  let capped = if max_len < 0 { 0 } else { max_len }
  Gen::array_of(Gen::char_range(32, 126), max_len=capped).map(chars => {
    let sb = StringBuilder()
    for ch in chars {
      sb.write_char(ch)
    }
    sb.to_string()
  })
}

///|
/// Pick uniformly from a non-empty `ArrayView[A]`, shrinking toward earlier elements.
pub fn[A] Gen::one_of(values : ArrayView[A]) -> Gen[A] {
  if values.is_empty() {
    abort("Gen::one_of requires a non-empty ArrayView")
  }
  let copy : Array[A] = []
  for v in values {
    copy.push(v)
  }
  Gen::int_between(0, copy.length() - 1).map(idx => copy[idx])
}

///|
/// Choose uniformly among a non-empty list of generators.
pub fn[A] Gen::choice_gen(gens : ArrayView[Gen[A]]) -> Gen[A] {
  if gens.is_empty() {
    abort("Gen::choice_gen requires a non-empty ArrayView")
  }
  let copy : Array[Gen[A]] = []
  for g in gens {
    copy.push(g)
  }
  Gen::int_between(0, copy.length() - 1).flat_map(idx => copy[idx])
}

///|
/// Choose among weighted `(weight, Gen[A])` entries.
pub fn[A] Gen::frequency(weighted : ArrayView[(Int32, Gen[A])]) -> Gen[A] {
  let entries : Array[(Int32, Gen[A])] = []
  let mut total = 0
  for item in weighted {
    let (w, g) = item
    if w > 0 {
      total = total + w
      entries.push((w, g))
    }
  }
  if entries.is_empty() {
    abort("Gen::frequency requires at least one positive-weight generator")
  }
  {
    run_: (rng, size) => {
      let mut pick = rng.next_int(total)
      for item in entries {
        let (w, g) = item
        if pick < w {
          return (g.run_)(rng, size)
        }
        pick = pick - w
      }
      (entries[entries.length() - 1].1.run_)(rng, size)
    },
  }
}

///|
fn[A] array_without_slice(
  trees : Array[ShrinkTree[A]],
  start : Int32,
  len : Int32,
) -> Array[ShrinkTree[A]] {
  let n = trees.length()
  let out : Array[ShrinkTree[A]] = []
  for i in 0..<start {
    out.push(trees[i])
  }
  for i in (start + len)..<n {
    out.push(trees[i])
  }
  out
}

///|
fn[A] shrink_tree_array(trees : Array[ShrinkTree[A]]) -> ShrinkTree[Array[A]] {
  let vals : Array[A] = []
  for t in trees {
    vals.push(t.value())
  }
  ShrinkTree::make(vals, () => {
    let n = trees.length()
    if n == 0 {
      return []
    }
    let out : Array[ShrinkTree[Array[A]]] = []
    // 1. Try empty array immediately.
    out.push(ShrinkTree::singleton([]))
    // 2. Try dropping contiguous blocks (halves and middle-block slices of length >= 2).
    if n > 1 {
      let blocks : Array[Int32] = []
      if n >= 5 && n - 2 > n / 2 {
        blocks.push(n - 2)
      }
      let mut block = n / 2
      while block >= 2 {
        if !blocks.contains(block) {
          blocks.push(block)
        }
        block = block / 2
      }
      for b in blocks {
        let step = if n <= 64 {
          1
        } else {
          let half_b = b / 2
          if half_b > 1 {
            half_b
          } else {
            1
          }
        }
        let mut start = 0
        while start + b <= n {
          out.push(shrink_tree_array(array_without_slice(trees, start, b)))
          start = start + step
        }
        if start - step != n - b {
          out.push(shrink_tree_array(array_without_slice(trees, n - b, b)))
        }
      }
    }
    // 3. Drop single elements across the entire array (no index cap).
    for i in 0..<n {
      out.push(shrink_tree_array(array_without_slice(trees, i, 1)))
    }
    // 4. Shrink individual elements in place across the entire array (no index cap).
    let max_per_elem = if n <= 4 { 32 } else { 8 }
    for i in 0..<n {
      let elem_shrinks = trees[i].shrinks()
      let per_elem = if elem_shrinks.length() < max_per_elem {
        elem_shrinks.length()
      } else {
        max_per_elem
      }
      for k in 0..<per_elem {
        let next = trees.copy()
        next[i] = elem_shrinks[k]
        out.push(shrink_tree_array(next))
      }
    }
    out
  })
}

///|
/// Generate an `Array[A]` of length `0..min(size, max_len)` with integrated length and element shrinking.
#alias(array)
pub fn[A] Gen::array_of(elem : Gen[A], max_len~ : Int32 = 20) -> Gen[Array[A]] {
  let cap = if max_len < 0 { 0 } else { max_len }
  {
    run_: (rng, size) => {
      let eff_max = if size < cap {
        if size < 0 {
          0
        } else {
          size
        }
      } else {
        cap
      }
      let len = if eff_max == 0 { 0 } else { rng.next_int(eff_max + 1) }
      let trees : Array[ShrinkTree[A]] = []
      for _ in 0..<len {
        trees.push((elem.run_)(rng, size))
      }
      shrink_tree_array(trees)
    },
  }
}

///|
fn[A] shrink_tree_fixed_array(
  trees : Array[ShrinkTree[A]],
) -> ShrinkTree[Array[A]] {
  let vals : Array[A] = []
  for t in trees {
    vals.push(t.value())
  }
  ShrinkTree::make(vals, () => {
    let n = trees.length()
    let out : Array[ShrinkTree[Array[A]]] = []
    let max_per_elem = if n <= 4 { 32 } else { 8 }
    for i in 0..<n {
      let elem_shrinks = trees[i].shrinks()
      let per_elem = if elem_shrinks.length() < max_per_elem {
        elem_shrinks.length()
      } else {
        max_per_elem
      }
      for k in 0..<per_elem {
        let next = trees.copy()
        next[i] = elem_shrinks[k]
        out.push(shrink_tree_fixed_array(next))
      }
    }
    out
  })
}

///|
/// Combine an array of generators into a single fixed-length `Gen[Array[A]]` whose
/// shrinks simplify one element at a time while preserving array length.
pub fn[A] Gen::all(gens : ArrayView[Gen[A]]) -> Gen[Array[A]] {
  let copy : Array[Gen[A]] = []
  for g in gens {
    copy.push(g)
  }
  {
    run_: (rng, size) => {
      let trees : Array[ShrinkTree[A]] = []
      for g in copy {
        trees.push((g.run_)(rng, size))
      }
      shrink_tree_fixed_array(trees)
    },
  }
}

///|
/// Generate a non-empty `Array[A]` of length `1..max(1, min(size, max_len))` whose
/// shrinks never drop below length 1.
pub fn[A] Gen::non_empty_array_of(
  elem : Gen[A],
  max_len~ : Int32 = 20,
) -> Gen[Array[A]] {
  let cap = if max_len < 1 { 1 } else { max_len }
  {
    run_: (rng, size) => {
      let eff_max = if size < cap {
        if size < 1 {
          1
        } else {
          size
        }
      } else {
        cap
      }
      let len = if eff_max <= 1 { 1 } else { 1 + rng.next_int(eff_max) }
      let trees : Array[ShrinkTree[A]] = []
      for _ in 0..<len {
        trees.push((elem.run_)(rng, size))
      }
      shrink_tree_array(trees).filter(xs => !xs.is_empty())
    },
  }
}

///|
/// Generate a `String` built from `char_gen` up to `max_len`, shrinking length and characters.
pub fn Gen::string_of(
  char_gen : Gen[Char],
  max_len~ : Int32 = 24,
) -> Gen[String] {
  let capped = if max_len < 0 { 0 } else { max_len }
  Gen::array_of(char_gen, max_len=capped).map(chars => {
    let sb = StringBuilder()
    for ch in chars {
      sb.write_char(ch)
    }
    sb.to_string()
  })
}

///|
/// Generate `A?` (`None` ~20% of the time), shrinking `Some(x)` toward `None` and smaller `x`.
pub fn[A] Gen::option_of(elem : Gen[A]) -> Gen[A?] {
  {
    run_: (rng, size) => {
      if rng.next_int(5) == 0 {
        ShrinkTree::singleton(None)
      } else {
        let inner = (elem.run_)(rng, size).map(v => Some(v))
        ShrinkTree::make(inner.value(), () => {
          let out : Array[ShrinkTree[A?]] = [ShrinkTree::singleton(None)]
          for c in inner.shrinks() {
            out.push(c)
          }
          out
        })
      }
    },
  }
}

///|
/// Generate `Result[A, E]` alternating between `ok_gen` and `err_gen`.
pub fn[A, E] Gen::result_of(
  ok_gen : Gen[A],
  err_gen : Gen[E],
) -> Gen[Result[A, E]] {
  {
    run_: (rng, size) => {
      if (rng.next_u64() & 1UL) == 0UL {
        (ok_gen.run_)(rng, size).map(v => Ok(v))
      } else {
        (err_gen.run_)(rng, size).map(e => Err(e))
      }
    },
  }
}

///|
/// Transform generated values while preserving shrink trees.
pub fn[A, B] Gen::map(self : Gen[A], f : (A) -> B) -> Gen[B] {
  { run_: (rng, size) => (self.run_)(rng, size).map(f), }
}

///|
/// Dependent generator composition with integrated outer and inner shrinking.
pub fn[A, B] Gen::flat_map(self : Gen[A], f : (A) -> Gen[B]) -> Gen[B] {
  {
    run_: (rng, size) => {
      let seed_next = rng.next_u64()
      let outer = (self.run_)(rng, size)
      outer.flat_map(a => {
        let sub_rng = @Concurrent.SimRng::make(seed_next)
        (f(a).run_)(sub_rng, size)
      })
    },
  }
}

///|
/// Filter generated values by `pred`, retrying up to `max_attempts` times and aborting
/// if no candidate satisfies `pred` (never returning a value violating `pred`).
pub fn[A] Gen::filter(
  self : Gen[A],
  pred : (A) -> Bool,
  max_attempts~ : Int32 = 64,
) -> Gen[A] {
  let limit = if max_attempts <= 0 { 1 } else { max_attempts }
  {
    run_: (rng, size) => {
      for _ in 0..<limit {
        let cand = (self.run_)(rng, size)
        if cand.filter_map(a => if pred(a) { Some(a) } else { None })
          is Some(filtered) {
          return filtered
        }
      }
      abort(
        "Gen::filter exhausted max_attempts without finding a value satisfying predicate",
      )
    },
  }
}

///|
/// Transform and filter generated values in one step, retrying up to `max_attempts` times
/// until `f` returns `Some(b)` and preserving only mapped shrink candidates.
pub fn[A, B] Gen::filter_map(
  self : Gen[A],
  f : (A) -> B?,
  max_attempts~ : Int32 = 64,
) -> Gen[B] {
  let limit = if max_attempts <= 0 { 1 } else { max_attempts }
  {
    run_: (rng, size) => {
      for _ in 0..<limit {
        let cand = (self.run_)(rng, size)
        if cand.filter_map(f) is Some(mapped) {
          return mapped
        }
      }
      abort("Gen::filter_map exhausted max_attempts without producing Some")
    },
  }
}

///|
/// Product of two shrink trees: shrinking either side keeps the other side shrinkable,
/// unlike a monadic bind, which freezes the first component once the second shrinks.
fn[A, B] shrink_tree_zip(
  left : ShrinkTree[A],
  right : ShrinkTree[B],
) -> ShrinkTree[(A, B)] {
  ShrinkTree::make((left.value(), right.value()), () => {
    let out : Array[ShrinkTree[(A, B)]] = []
    for l in left.shrinks() {
      out.push(shrink_tree_zip(l, right))
    }
    for r in right.shrinks() {
      out.push(shrink_tree_zip(left, r))
    }
    out
  })
}

///|
/// Combine two independent generators into a tuple `(A, B)` with joint shrinking: the
/// shrink tree is the product of both trees, so after the second component shrinks the
/// first can still shrink further. Draws exactly the same values as
/// `self.flat_map(a => other.map(b => (a, b)))` for a given seed.
pub fn[A, B] Gen::zip(self : Gen[A], other : Gen[B]) -> Gen[(A, B)] {
  {
    run_: (rng, size) => {
      let seed_next = rng.next_u64()
      let left = (self.run_)(rng, size)
      let right = (other.run_)(@Concurrent.SimRng::make(seed_next), size)
      shrink_tree_zip(left, right)
    },
  }
}

///|
/// Combine three independent generators into a 3-tuple `(A, B, C)`.
pub fn[A, B, C] Gen::zip3(
  self : Gen[A],
  second : Gen[B],
  third : Gen[C],
) -> Gen[(A, B, C)] {
  self.zip(second).zip(third).map(p => (p.0.0, p.0.1, p.1))
}

///|
/// Construct a size-dependent generator receiving the current run size parameter.
pub fn[A] Gen::sized(f : (Int32) -> Gen[A]) -> Gen[A] {
  { run_: (rng, size) => (f(size).run_)(rng, size), }
}

///|
fn[E] shrink_cause_leaf(
  inner : ShrinkTree[@Concurrent.Cause[E]],
) -> ShrinkTree[@Concurrent.Cause[E]] {
  ShrinkTree::make(inner.value(), () => {
    let out : Array[ShrinkTree[@Concurrent.Cause[E]]] = []
    if !inner.value().is_empty() {
      out.push(ShrinkTree::singleton(@Concurrent.Cause::empty()))
    }
    for c in inner.shrinks() {
      out.push(shrink_cause_leaf(c))
    }
    out
  })
}

///|
fn[E] shrink_cause_combine(
  left : ShrinkTree[@Concurrent.Cause[E]],
  right : ShrinkTree[@Concurrent.Cause[E]],
) -> ShrinkTree[@Concurrent.Cause[E]] {
  let combined = left.value().combine(right.value())
  ShrinkTree::make(combined, () => {
    let out : Array[ShrinkTree[@Concurrent.Cause[E]]] = []
    if !combined.is_empty() {
      out.push(ShrinkTree::singleton(@Concurrent.Cause::empty()))
    }
    out.push(left)
    out.push(right)
    for lc in left.shrinks() {
      out.push(shrink_cause_combine(lc, right))
    }
    for rc in right.shrinks() {
      out.push(shrink_cause_combine(left, rc))
    }
    out
  })
}

///|
fn default_defect_gen() -> Gen[@Concurrent.Defect] {
  Gen::ascii_string(max_len=12)
  .zip(Gen::ascii_string(max_len=12))
  .map(p => @Concurrent.Defect::{ message: p.0, location: p.1, })
}

///|
fn default_interrupt_gen() -> Gen[@Concurrent.CancelReason] {
  Gen::choice_gen(
    [
      Gen::ascii_string(max_len=12).map(s => {
        @Concurrent.CancelReason::UserRequested(s)
      }),
      Gen::ascii_string(max_len=12).map(s => {
        @Concurrent.CancelReason::SiblingFailed(s)
      }),
      Gen::int64_between(0L, 10_000L).map(ms => {
        @Concurrent.CancelReason::TimedOut(ms)
      }),
      Gen::ascii_string(max_len=12).map(s => {
        @Concurrent.CancelReason::Superseded(s)
      }),
      Gen::ascii_string(max_len=12).map(s => {
        @Concurrent.CancelReason::Shutdown(s)
      }),
    ][:],
  )
}

///|
fn[E] gen_cause_tree(
  rng : @Concurrent.SimRng,
  size : Int32,
  err_gen : Gen[E],
  defect_gen : Gen[@Concurrent.Defect],
  interrupt_gen : Gen[@Concurrent.CancelReason],
) -> ShrinkTree[@Concurrent.Cause[E]] {
  if size <= 1 {
    match rng.next_int(4) {
      0 => ShrinkTree::singleton(@Concurrent.Cause::empty())
      1 =>
        shrink_cause_leaf(
          (err_gen.run_)(rng, size).map(e => @Concurrent.Cause::fail(e)),
        )
      2 =>
        shrink_cause_leaf(
          (defect_gen.run_)(rng, size).map(d => @Concurrent.Cause::die(d)),
        )
      _ =>
        shrink_cause_leaf(
          (interrupt_gen.run_)(rng, size).map(r => {
            @Concurrent.Cause::interrupt(r)
          }),
        )
    }
  } else {
    let sub_size = size / 2
    match rng.next_int(12) {
      0 => ShrinkTree::singleton(@Concurrent.Cause::empty())
      1 | 2 | 3 =>
        shrink_cause_leaf(
          (err_gen.run_)(rng, size).map(e => @Concurrent.Cause::fail(e)),
        )
      4 | 5 =>
        shrink_cause_leaf(
          (defect_gen.run_)(rng, size).map(d => @Concurrent.Cause::die(d)),
        )
      6 | 7 =>
        shrink_cause_leaf(
          (interrupt_gen.run_)(rng, size).map(r => {
            @Concurrent.Cause::interrupt(r)
          }),
        )
      8 | 9 => {
        // Sequential composition of two causes
        let left = gen_cause_tree(
          rng, sub_size, err_gen, defect_gen, interrupt_gen,
        )
        let right = gen_cause_tree(
          rng, sub_size, err_gen, defect_gen, interrupt_gen,
        )
        shrink_cause_combine(left, right)
      }
      _ => {
        // Parallel composition of two causes
        let left = gen_cause_tree(
          rng, sub_size, err_gen, defect_gen, interrupt_gen,
        )
        let right = gen_cause_tree(
          rng, sub_size, err_gen, defect_gen, interrupt_gen,
        )
        shrink_cause_combine(left, right)
      }
    }
  }
}

///|
/// Generate a `@Concurrent.Cause[E]` covering empty, `Fail`, `Die`, `Interrupt`, and
/// sequential/parallel combined causes with integrated shrinking toward simpler causes.
pub fn[E] Gen::cause(
  err_gen : Gen[E],
  defect_gen? : Gen[@Concurrent.Defect],
  interrupt_gen? : Gen[@Concurrent.CancelReason],
) -> Gen[@Concurrent.Cause[E]] {
  let d_gen = match defect_gen {
    Some(g) => g
    None => default_defect_gen()
  }
  let i_gen = match interrupt_gen {
    Some(g) => g
    None => default_interrupt_gen()
  }
  { run_: (rng, size) => gen_cause_tree(rng, size, err_gen, d_gen, i_gen), }
}

///|
priv struct GenGlobalConfig {
  mut runs : Int32?
  mut max_shrinks : Int32?
  mut seed : UInt64?
}

///|
let gen_global_config : GenGlobalConfig = {
  runs: None,
  max_shrinks: None,
  seed: None,
}

///|
/// Configure process-wide default parameters (`runs`, `max_shrinks`, `seed`) consulted by
/// `check`, `check_result`, and `check_async` whenever the corresponding optional argument is omitted
/// (Effect `Arbitrary.configureGlobal` / fast-check global config parity).
pub fn Gen::configure_global(
  runs? : Int32,
  max_shrinks? : Int32,
  seed? : UInt64,
) -> Unit {
  if runs is Some(v) {
    gen_global_config.runs = Some(v)
  }
  if max_shrinks is Some(v) {
    gen_global_config.max_shrinks = Some(v)
  }
  if seed is Some(v) {
    gen_global_config.seed = Some(v)
  }
}

///|
/// Reset all global generator / property-testing overrides configured via `Gen::configure_global`
/// back to each runner's built-in defaults.
pub fn Gen::reset_global_config() -> Unit {
  gen_global_config.runs = None
  gen_global_config.max_shrinks = None
  gen_global_config.seed = None
}
