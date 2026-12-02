///|
/// Regression and property tests for Concurrent (second deep audit pass):
/// `Random::next_between` overflow and half-open bound, `Cause::combine_dedupe` laws.
fn[A : @debug.Debug] expect_pass2(
  report : @Testing.CheckReport[A],
) -> Unit raise {
  if !report.is_passed() {
    fail(@debug.to_string(report))
  }
}

///|
test "Random::next_between does not overflow for opposite-sign extreme bounds" {
  let r = @Concurrent.Random::seeded(7UL)
  let max = 1.7976931348623157e308
  let min = -max
  for _ in 0..<1000 {
    let x = r.next_between(min, max)
    // Regression: `max - min` overflowed to +Inf, producing Inf/NaN samples.
    assert_true(x >= min && x < max)
    assert_false(x.is_nan() || x.is_inf())
  }
}

///|
test "Random::next_between handles infinite, NaN and empty ranges" {
  let r = @Concurrent.Random::seeded(9UL)
  let inf = 1.0 / 0.0
  assert_eq(r.next_between(0.0, inf), 0.0)
  assert_eq(r.next_between(-inf, 0.0).is_inf(), true)
  assert_eq(r.next_between(1.0, 1.0), 1.0)
  assert_eq(r.next_between(2.0, 1.0), 2.0)
  assert_true(r.next_between(0.0 / 0.0, 1.0).is_nan())
  assert_eq(r.next_between(0.0, 0.0 / 0.0), 0.0)
}

///|
test "Random::next_between stays below max on a one-ulp range" {
  let r = @Concurrent.Random::seeded(11UL)
  let min = 1.0
  let max = (1.0.reinterpret_as_uint64() + 1UL).reinterpret_as_double()
  for _ in 0..<200 {
    // Regression: rounding could return exactly `max` (violating [min, max)).
    assert_eq(r.next_between(min, max), min)
  }
  let neg_min = -2.0
  let neg_max = -1.0
  for _ in 0..<200 {
    let x = r.next_between(neg_min, neg_max)
    assert_true(x >= neg_min && x < neg_max)
  }
}

///|
test "property: Random::next_between always lands in [min, max)" {
  let bounds = @Testing.Gen::zip3(
    @Testing.Gen::int64_between(-1_000_000L, 1_000_000L),
    @Testing.Gen::int64_between(1L, 1_000_000L),
    @Testing.Gen::int64_between(0L, 1_000_000L),
  )
  expect_pass2(
    @Testing.check(bounds, p => {
      let (lo, width, seed) = p
      let min = lo.to_double() / 7.0
      let max = min + width.to_double() / 3.0
      let r = @Concurrent.Random::seeded(seed.reinterpret_as_uint64())
      let mut ok = true
      for _ in 0..<20 {
        let x = r.next_between(min, max)
        ok = ok && x >= min && x < max
      }
      ok
    }),
  )
}

///|
test "Cause::combine_dedupe drops structurally equal reasons like Effect" {
  let a : @Concurrent.Cause[String] = @Concurrent.Cause::fail("boom")
  let b : @Concurrent.Cause[String] = @Concurrent.Cause::fail("boom").append_reason(
    Interrupt(UserRequested("x")),
  )
  let c = a.combine_dedupe(b)
  assert_eq(c.reasons, [Fail("boom"), Interrupt(UserRequested("x"))])
  // `combine` stays lossless.
  assert_eq(a.combine(b).reasons.length(), 3)
  // Empty sides return the other cause unchanged (duplicates inside it are kept).
  let dup : @Concurrent.Cause[String] = @Concurrent.Cause::from_reasons([
    Fail("e"),
    Fail("e"),
  ])
  assert_eq(dup.combine_dedupe(@Concurrent.Cause::empty()), dup)
  assert_eq(@Concurrent.Cause::empty().combine_dedupe(dup), dup)
  // Otherwise duplicates inside either side are dropped as well.
  assert_eq(dup.combine_dedupe(a).reasons, [Fail("e"), Fail("boom")])
}

///|
fn[E : Eq] has_no_duplicates(reasons : Array[@Concurrent.Reason[E]]) -> Bool {
  for i in 0..<reasons.length() {
    for j in 0..<i {
      if reasons[i] == reasons[j] {
        return false
      }
    }
  }
  true
}

///|
test "property: Cause::combine_dedupe is idempotent, associative and duplicate-free" {
  let gen = @Testing.Gen::cause(@Testing.Gen::int_between(-3, 3))
  expect_pass2(
    @Testing.check(@Testing.Gen::zip3(gen, gen, gen), p => {
      let (x, y, z) = p
      let xy = x.combine_dedupe(y)
      // Every reason of either side survives (as itself or an equal earlier one).
      let keeps_all = x.reasons.iter().all(r => xy.reasons.contains(r)) &&
        y.reasons.iter().all(r => xy.reasons.contains(r))
      if x.is_empty() || y.is_empty() || z.is_empty() {
        return keeps_all
      }
      keeps_all &&
      has_no_duplicates(xy.reasons) &&
      xy.combine_dedupe(xy) == xy &&
      xy.combine_dedupe(z) == x.combine_dedupe(y.combine_dedupe(z))
    }),
  )
}
