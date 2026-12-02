///|
test "Combiner: flip, constant, intercalate, min_by, max_by" {
  let concat = @Data.Combiner::concat_string()
  assert_eq(concat.flip().combine("a", "b"), "ba")
  assert_eq(concat.flip().flip().combine("a", "b"), "ab")
  assert_eq(concat.flip().combine_all_non_empty("a", ["b", "c"][:]), "cba")

  let always = @Data.Combiner::constant(42)
  assert_eq(always.combine(1, 2), 42)
  assert_eq(always.combine_all_non_empty(7, [][:]), 7)
  assert_eq(always.combine_all_non_empty(7, [8][:]), 42)

  let comma = concat.intercalate(", ")
  assert_eq(comma.combine("a", "b"), "a, b")
  assert_eq(comma.combine_all_non_empty("a", ["b", "c"][:]), "a, b, c")
  assert_eq(comma.combine_all_non_empty("solo", [][:]), "solo")
  assert_eq(@Data.Combiner::sum_int().intercalate(10).combine(1, 2), 13)

  // Order-driven min/max; ties keep the RIGHT value (Effect semantics)
  let by_len : @Data.Order[String] = @Data.Order::by(s => s.length())
  let shortest = @Data.Combiner::min_by(by_len)
  let longest = @Data.Combiner::max_by(by_len)
  assert_eq(shortest.combine_all_non_empty("ccc", ["a", "bb"][:]), "a")
  assert_eq(longest.combine_all_non_empty("a", ["ccc", "bb"][:]), "ccc")
  assert_eq(shortest.combine("ab", "cd"), "cd")
  assert_eq(longest.combine("ab", "cd"), "cd")
  assert_eq(@Data.Combiner::min_by(by_len.flip()).combine("a", "bbb"), "bbb")
}

///|
test "Reducer: flip and to_combiner" {
  let concat = @Data.Reducer::concat_string()
  let flipped = concat.flip()
  assert_eq(flipped.initial(), "")
  assert_eq(flipped.combine("a", "b"), "ba")
  assert_eq(flipped.combine_all(["a", "b", "c"][:]), "cba")
  assert_eq(flipped.combine_all([][:]), "")
  assert_eq(flipped.flip().combine_all(["a", "b", "c"][:]), "abc")
  let c = concat.to_combiner()
  assert_eq(c.combine("x", "y"), "xy")
  assert_eq(
    c.intercalate("-").combine_all_non_empty("x", ["y", "z"][:]),
    "x-y-z",
  )
}

///|
test "Combiner laws (property): flip involution, intercalate associativity" {
  let s = @Testing.Gen::ascii_string(max_len=4)
  let concat = @Data.Combiner::concat_string()
  let dash = concat.intercalate("-")
  let rep = @Testing.check(
    @Testing.Gen::zip3(s, s, s),
    abc => {
      let (a, b, c) = abc
      concat.flip().combine(a, b) == concat.combine(b, a) &&
      concat.flip().flip().combine(a, b) == concat.combine(a, b) &&
      dash.combine(dash.combine(a, b), c) == dash.combine(a, dash.combine(b, c)) &&
      dash.combine(a, b) == a + "-" + b
    },
    runs=200,
    seed=51UL,
  )
  assert_true(rep.is_passed())
}
