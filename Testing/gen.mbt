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
/// Generate an `Int32` in the inclusive range `[min_val, max_val]`, shrinking toward 0 (or `min_val`).
pub fn Gen::int_between(min_val : Int32, max_val : Int32) -> Gen[Int32] {
  let lo = if min_val <= max_val { min_val } else { max_val }
  let hi = if min_val <= max_val { max_val } else { min_val }
  let target = if lo <= 0 && hi >= 0 { 0 } else { lo }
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
/// Generate an `Int64` in the inclusive range `[min_val, max_val]`, shrinking toward 0 (or `min_val`).
pub fn Gen::int64_between(min_val : Int64, max_val : Int64) -> Gen[Int64] {
  let lo = if min_val <= max_val { min_val } else { max_val }
  let hi = if min_val <= max_val { max_val } else { min_val }
  let target = if lo <= 0L && hi >= 0L { 0L } else { lo }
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
/// Generate a `Double` in `[0.0, 1.0)`, shrinking toward `0.0`.
pub fn Gen::double_unit() -> Gen[Double] {
  {
    run_: (rng, _size) => {
      let v = rng.next_double()
      ShrinkTree::make(v, () => {
        if v == 0.0 {
          []
        } else {
          [ShrinkTree::singleton(0.0), ShrinkTree::singleton(v / 2.0)]
        }
      })
    },
  }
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
/// Generate an ASCII alphanumeric/printable string up to `max_len`, shrinking length and characters.
pub fn Gen::ascii_string(max_len~ : Int32 = 24) -> Gen[String] {
  let capped = if max_len < 0 { 0 } else { max_len }
  Gen::array_of(Gen::char_range(97, 122), max_len=capped).map(chars => {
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
    // 2. Try dropping halves / chunks (binary reduction in length).
    if n > 1 {
      let half = n / 2
      let left : Array[ShrinkTree[A]] = []
      let right : Array[ShrinkTree[A]] = []
      for i in 0..<half {
        left.push(trees[i])
      }
      for i in half..<n {
        right.push(trees[i])
      }
      out.push(shrink_tree_array(left))
      out.push(shrink_tree_array(right))
    }
    // 3. Drop single elements (capped for large arrays).
    let drop_limit = if n < 16 { n } else { 16 }
    for i in 0..<drop_limit {
      let smaller : Array[ShrinkTree[A]] = []
      for j in 0..<n {
        if j != i {
          smaller.push(trees[j])
        }
      }
      out.push(shrink_tree_array(smaller))
    }
    // 4. Shrink individual elements in place.
    let elem_limit = if n < 16 { n } else { 16 }
    for i in 0..<elem_limit {
      let elem_shrinks = trees[i].shrinks()
      let max_per_elem = if n <= 4 { 32 } else { 8 }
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
/// Filter generated values by `pred` (retrying up to `max_attempts` times before accepting last).
pub fn[A] Gen::filter(
  self : Gen[A],
  pred : (A) -> Bool,
  max_attempts~ : Int32 = 64,
) -> Gen[A] {
  let limit = if max_attempts <= 0 { 1 } else { max_attempts }
  {
    run_: (rng, size) => {
      let mut last = (self.run_)(rng, size)
      if pred(last.value()) {
        return last.filter(pred)
      }
      for _ in 1..<limit {
        let cand = (self.run_)(rng, size)
        if pred(cand.value()) {
          return cand.filter(pred)
        }
        last = cand
      }
      last.filter(pred)
    },
  }
}

///|
/// Combine two independent generators into a tuple `(A, B)` with joint shrinking.
pub fn[A, B] Gen::zip(self : Gen[A], other : Gen[B]) -> Gen[(A, B)] {
  self.flat_map(a => other.map(b => (a, b)))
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
