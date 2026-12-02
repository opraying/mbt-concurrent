///|
test "Equivalence: make, from_eq, double, by, equals, to_fn" {
  let case_insensitive : @Data.Equivalence[String] = @Data.Equivalence::make((
    a,
    b,
  ) => a.to_lower() == b.to_lower())
  assert_true(case_insensitive.equals("Hello", "hELLO"))
  assert_false(case_insensitive.equals("Hello", "World"))
  let f = case_insensitive.to_fn()
  assert_true(f("A", "a"))

  let ints : @Data.Equivalence[Int32] = @Data.Equivalence::from_eq()
  assert_true(ints.equals(3, 3))
  assert_false(ints.equals(3, 4))

  let d = @Data.Equivalence::double()
  let nan = 0.0 / 0.0
  assert_true(d.equals(1.5, 1.5))
  assert_false(d.equals(1.5, 2.5))
  assert_true(d.equals(nan, nan))
  assert_false(d.equals(nan, 0.0))
  assert_false(d.equals(0.0, nan))

  let by_len : @Data.Equivalence[String] = @Data.Equivalence::by(s => s.length())
  assert_true(by_len.equals("ab", "cd"))
  assert_false(by_len.equals("ab", "c"))
}

///|
test "Equivalence: combine, combine_all, map_input, make_reducer" {
  let by_len : @Data.Equivalence[String] = @Data.Equivalence::by(s => s.length())
  let by_first : @Data.Equivalence[String] = @Data.Equivalence::by(s => {
    s.get_char(0)
  })
  let both = by_len.combine(by_first)
  assert_true(both.equals("apple", "angle"))
  assert_false(both.equals("apple", "ant"))
  assert_false(both.equals("apple", "bagel"))

  // short-circuit: the second relation is not consulted after a failure
  let mut consulted = 0
  let spy : @Data.Equivalence[String] = @Data.Equivalence::make((_a, _b) => {
    consulted += 1
    true
  })
  assert_false(by_len.combine(spy).equals("a", "bb"))
  assert_eq(consulted, 0)
  assert_true(by_len.combine(spy).equals("a", "b"))
  assert_eq(consulted, 1)
  assert_false(
    @Data.Equivalence::combine_all([by_len, spy][:]).equals("a", "bb"),
  )
  assert_eq(consulted, 1)

  let all = @Data.Equivalence::combine_all([by_len, by_first][:])
  assert_true(all.equals("apple", "angle"))
  assert_false(all.equals("apple", "bagel"))
  let none : @Data.Equivalence[String] = @Data.Equivalence::combine_all([][:])
  assert_true(none.equals("x", "completely different"))

  let ints : @Data.Equivalence[Int32] = @Data.Equivalence::from_eq()
  let by_abs : @Data.Equivalence[Int32] = ints.map_input((n : Int32) => n.abs())
  assert_true(by_abs.equals(-3, 3))
  assert_false(by_abs.equals(-3, 4))

  let reducer : @Data.Reducer[@Data.Equivalence[String]] = @Data.Equivalence::make_reducer()
  assert_true(reducer.initial().equals("a", "zzz"))
  let combined = reducer.combine_all([by_len, by_first][:])
  assert_true(combined.equals("apple", "angle"))
  assert_false(combined.equals("apple", "ant"))
}

///|
test "Equivalence: tuple2, tuple3, array, record lifting" {
  let ints : @Data.Equivalence[Int32] = @Data.Equivalence::from_eq()
  let ci : @Data.Equivalence[String] = @Data.Equivalence::by(s => s.to_lower())
  let t2 = @Data.Equivalence::tuple2(ints, ci)
  assert_true(t2.equals((1, "A"), (1, "a")))
  assert_false(t2.equals((1, "A"), (2, "a")))
  assert_false(t2.equals((1, "A"), (1, "b")))
  let t3 = @Data.Equivalence::tuple3(ints, ci, @Data.Equivalence::double())
  assert_true(t3.equals((1, "A", 0.0 / 0.0), (1, "a", 0.0 / 0.0)))
  assert_false(t3.equals((1, "A", 1.0), (1, "a", 2.0)))

  let arr = ci.array()
  assert_true(arr.equals([], []))
  assert_true(arr.equals(["A", "b"], ["a", "B"]))
  assert_false(arr.equals(["A", "b"], ["a"]))
  assert_false(arr.equals(["A", "b"], ["a", "c"]))
  assert_false(arr.equals(["A"], ["a", "c"]))

  let rec : @Data.Equivalence[Map[String, String]] = ci.record()
  assert_true(rec.equals({ "x": "A", "y": "B" }, { "y": "b", "x": "a" }))
  assert_false(rec.equals({ "x": "A" }, { "x": "a", "y": "b" }))
  assert_false(rec.equals({ "x": "A", "z": "B" }, { "x": "a", "y": "b" }))
  assert_false(rec.equals({ "x": "A", "y": "B" }, { "x": "a", "y": "c" }))
  assert_true(rec.equals(Map([]), Map([])))
}

///|
test "Equivalence laws (property): reflexive, symmetric, transitive, combine = AND" {
  let pair = @Testing.Gen::int_between(-6, 6).zip(
    @Testing.Gen::int_between(-6, 6),
  )
  let mod3 : @Data.Equivalence[(Int32, Int32)] = @Data.Equivalence::by(p => {
    (p.0 % 3 + 3) % 3
  })
  let snd : @Data.Equivalence[(Int32, Int32)] = @Data.Equivalence::by(p => p.1)
  let both = mod3.combine(snd)
  let rep = @Testing.check(
    @Testing.Gen::zip3(pair, pair, pair),
    abc => {
      let (a, b, c) = abc
      both.equals(a, a) &&
      both.equals(a, b) == both.equals(b, a) &&
      (!(both.equals(a, b) && both.equals(b, c)) || both.equals(a, c)) &&
      both.equals(a, b) == (mod3.equals(a, b) && snd.equals(a, b)) &&
      @Data.Equivalence::combine_all([mod3, snd][:]).equals(a, b) ==
      both.equals(a, b)
    },
    runs=400,
    seed=31UL,
  )
  assert_true(rep.is_passed())

  // an Order's induced equivalence agrees with compare == 0
  let ord : @Data.Order[(Int32, Int32)] = @Data.Order::by(p => p.1)
  let induced = ord.to_equivalence()
  let agree = @Testing.check(
    pair.zip(pair),
    ab => induced.equals(ab.0, ab.1) == (ab.0.1 == ab.1.1),
    runs=200,
    seed=32UL,
  )
  assert_true(agree.is_passed())
}
