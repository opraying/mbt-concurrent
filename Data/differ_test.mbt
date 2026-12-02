///|
// Differ laws (Effect Differ): diff/patch round trip, empty identity, and
// combine as sequential composition. `same` compares values of the differ.
fn[V, P] differ_laws(
  differ : @Data.Differ[V, P],
  a : V,
  b : V,
  c : V,
  same : (V, V) -> Bool,
) -> Result[Unit, String] {
  if !same(differ.patch(differ.diff(a, b), a), b) {
    return Err("patch(diff(a, b), a) != b")
  }
  if !same(differ.patch(differ.empty_patch(), a), a) {
    return Err("patch(empty, a) != a")
  }
  if !same(differ.patch(differ.diff(a, a), a), a) {
    return Err("patch(diff(a, a), a) != a")
  }
  let ab = differ.diff(a, b)
  let bc = differ.diff(b, c)
  if !same(differ.patch(differ.combine(ab, bc), a), c) {
    return Err("patch(combine(diff(a, b), diff(b, c)), a) != c")
  }
  if !same(differ.patch(differ.combine(differ.empty_patch(), ab), a), b) ||
    !same(differ.patch(differ.combine(ab, differ.empty_patch()), a), b) {
    return Err("empty is not a combine identity")
  }
  Ok(())
}

///|
fn differ_unique(xs : Array[Int32]) -> Array[Int32] {
  let seen : Map[Int32, Bool] = Map([])
  let out : Array[Int32] = []
  for x in xs {
    if !seen.contains(x) {
      seen[x] = true
      out.push(x)
    }
  }
  out
}

///|
fn differ_same_set(x : Array[Int32], y : Array[Int32]) -> Bool {
  let xs = x.copy()
  let ys = y.copy()
  xs.sort()
  ys.sort()
  xs == ys && differ_unique(x).length() == x.length()
}

///|
fn differ_map_of(pairs : Array[(Int32, Int32)]) -> Map[Int32, Int32] {
  let m : Map[Int32, Int32] = Map([])
  for p in pairs {
    m[p.0] = p.1
  }
  m
}

///|
fn differ_same_map(x : Map[Int32, Int32], y : Map[Int32, Int32]) -> Bool {
  x.length() == y.length() && x.iter().all(kv => y.get(kv.0) == Some(kv.1))
}

///|
fn[T : @debug.Debug] differ_assert(rep : @Testing.CheckReport[T]) -> Unit raise {
  assert_true(rep.is_passed(), msg=@debug.to_string(rep))
}

///|
test "Differ laws (property): update, array_diff, set_diff, map_diff, and zip" {
  let small = @Testing.Gen::int_between(0, 5)
  let arr = small.array_of(max_len=5)
  let arrays = arr.zip3(arr, arr)
  let pair = small.zip(@Testing.Gen::int_between(0, 3))
  let maps = pair.array_of(max_len=5)
  differ_assert(
    @Testing.check_result(
      small.zip3(small, small),
      t => differ_laws(@Data.Differ::update(), t.0, t.1, t.2, (x, y) => x == y),
      runs=200,
      seed=3UL,
    ),
  )
  differ_assert(
    @Testing.check_result(
      arrays,
      t => {
        let (a, b, c) = t
        let before = a.copy()
        let res = differ_laws(@Data.Differ::array_diff(), a, b, c, (x, y) => {
          x == y
        })
        // patching never mutates its input
        if a != before {
          return Err("array_diff mutated its input")
        }
        res
      },
      runs=400,
      seed=5UL,
    ),
  )
  differ_assert(
    @Testing.check_result(
      arrays,
      t => {
        let (a, b, c) = (
          differ_unique(t.0),
          differ_unique(t.1),
          differ_unique(t.2),
        )
        differ_laws(@Data.Differ::set_diff(), a, b, c, differ_same_set)
      },
      runs=400,
      seed=7UL,
    ),
  )
  differ_assert(
    @Testing.check_result(
      maps.zip3(maps, maps),
      t => {
        let (a, b, c) = (
          differ_map_of(t.0),
          differ_map_of(t.1),
          differ_map_of(t.2),
        )
        let snapshot = a.to_array()
        let res = differ_laws(
          @Data.Differ::map_diff(),
          a,
          b,
          c,
          differ_same_map,
        )
        if a.to_array() != snapshot {
          return Err("map_diff mutated its input")
        }
        res
      },
      runs=400,
      seed=11UL,
    ),
  )
  differ_assert(
    @Testing.check_result(
      arrays,
      t => {
        let zipped : @Data.Differ[(Int32, Array[Int32]), _] = @Data.Differ::update().zip(
          @Data.Differ::array_diff(),
        )
        differ_laws(
          zipped,
          (t.0.length(), t.0),
          (t.1.length(), t.1),
          (t.2.length(), t.2),
          (x, y) => x == y,
        )
      },
      runs=200,
      seed=13UL,
    ),
  )
}

///|
test "TextDiffEdit::items and tag expose each run's contents" {
  let diff = @Data.TextDiff::diff([1, 2, 3][:], [1, 4, 3, 5][:])
  let summary = diff.edits().map(e => (e.tag(), e.items()))
  assert_eq(summary, [
    (Equal, [1]),
    (Delete, [2]),
    (Insert, [4]),
    (Equal, [3]),
    (Insert, [5]),
  ])
  // runs partition both sides: Equal + Delete rebuild before, Equal + Insert after
  let before : Array[Int32] = []
  let after : Array[Int32] = []
  for e in diff.edits() {
    match e.tag() {
      Equal => {
        before.append(e.items())
        after.append(e.items())
      }
      Delete => before.append(e.items())
      Insert => after.append(e.items())
    }
  }
  assert_eq(before, [1, 2, 3])
  assert_eq(after, [1, 4, 3, 5])
}
