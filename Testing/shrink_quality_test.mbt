///|
test "zip shrinks both components even after the second one shrinks" {
  // fails whenever a > b; the global minimum is (1, 0)
  let report = @Testing.check(
    @Testing.Gen::zip(
      @Testing.Gen::int_between(0, 1000),
      @Testing.Gen::int_between(0, 1000),
    ),
    p => p.0 <= p.1,
    runs=200,
    seed=3UL,
  )
  assert_false(report.is_passed())
  // A monadic bind freezes the first component once the second shrinks and
  // stopped at (b + 1, 0) for the original b.
  assert_eq(report.shrunk_counterexample(), Some((1, 0)))
  let report3 = @Testing.check(
    @Testing.Gen::zip3(
      @Testing.Gen::int_between(0, 500),
      @Testing.Gen::int_between(0, 500),
      @Testing.Gen::int_between(0, 500),
    ),
    t => !(t.0 > t.1 && t.1 > t.2),
    runs=500,
    seed=4UL,
  )
  assert_eq(report3.shrunk_counterexample(), Some((2, 1, 0)))
}

///|
test "zip draws the same values as the equivalent flat_map" {
  let a = @Testing.Gen::int_between(-50, 50)
  let b = @Testing.Gen::array_of(@Testing.Gen::int_between(0, 9), max_len=5)
  for seed in [1UL, 2UL, 99UL] {
    assert_eq(
      a.zip(b).sample(seed~, count=30),
      a.flat_map(x => b.map(y => (x, y))).sample(seed~, count=30),
    )
  }
}

///|
test "integer generators shrink toward the bound closest to zero" {
  let neg = @Testing.check(
    @Testing.Gen::int_between(-1000, -10),
    x => x > -500,
    runs=200,
  )
  assert_eq(neg.shrunk_counterexample(), Some(-500))
  let neg_swapped = @Testing.check(
    @Testing.Gen::int_between(-10, -1000),
    x => x > -500,
    runs=200,
  )
  assert_eq(neg_swapped.shrunk_counterexample(), Some(-500))
  let neg64 = @Testing.check(
    @Testing.Gen::int64_between(-9000000000L, -7L),
    x => x > -4000000000L,
    runs=200,
  )
  assert_eq(neg64.shrunk_counterexample(), Some(-4000000000L))
  let pos = @Testing.check(
    @Testing.Gen::int_between(10, 1000),
    x => x < 500,
    runs=200,
  )
  assert_eq(pos.shrunk_counterexample(), Some(500))
  // a property that fails everywhere shrinks to the closest-to-zero bound
  let always = @Testing.check(@Testing.Gen::int_between(-90, -40), _ => false)
  assert_eq(always.shrunk_counterexample(), Some(-40))
  // every generated value stays in range
  for v in @Testing.Gen::int_between(-90, -40).sample(seed=8UL, count=200) {
    assert_true(v >= -90 && v <= -40)
  }
}

///|
test "shrinking reaches exact boundaries across the full integer ranges" {
  let r = @Testing.check(
    @Testing.Gen::int_between(-2147483648, 2147483647),
    x => x > -5,
    runs=200,
  )
  assert_eq(r.shrunk_counterexample(), Some(-5))
  let r64 = @Testing.check(
    @Testing.Gen::int64_between(-9223372036854775808L, 9223372036854775807L),
    x => x < 1000L,
    runs=200,
  )
  assert_eq(r64.shrunk_counterexample(), Some(1000L))
  let arr = @Testing.check(
    @Testing.Gen::array_of(@Testing.Gen::int_between(0, 1000), max_len=30),
    xs => !xs.contains(777) && xs.iter().all(x => x < 500),
    runs=300,
  )
  assert_eq(arr.shrunk_counterexample(), Some([500]))
  let opt = @Testing.check(
    @Testing.Gen::option_of(@Testing.Gen::int_between(0, 1000)),
    o => {
      match o {
        Some(x) => x < 50
        None => true
      }
    },
    runs=200,
  )
  assert_eq(opt.shrunk_counterexample(), Some(Some(50)))
}

///|
test "check reports are deterministic for a seed and differ across seeds" {
  let gen = @Testing.Gen::array_of(@Testing.Gen::int_between(0, 1000))
  let prop = (xs : Array[Int32]) => xs.length() < 5
  let a = @Testing.check(gen, prop, seed=7UL)
  let b = @Testing.check(gen, prop, seed=7UL)
  assert_eq(a, b)
  let c = @Testing.check(gen, prop, seed=8UL)
  match (a, c) {
    (Falsified(original=oa, seed=sa, ..), Falsified(original=oc, seed=sc, ..)) => {
      assert_eq(sa, 7UL)
      assert_eq(sc, 8UL)
      assert_true(oa != oc)
    }
    _ => fail("both seeds should falsify the property")
  }
  assert_eq(
    @Testing.Gen::int_between(0, 1000000).sample(seed=3UL, count=20),
    @Testing.Gen::int_between(0, 1000000).sample(seed=3UL, count=20),
  )
}
