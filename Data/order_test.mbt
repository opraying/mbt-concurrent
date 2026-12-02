///|
priv struct OrderPerson {
  name : String
  age : Int32
}

///|
fn order_people() -> Array[OrderPerson] {
  [
    { name: "Carol", age: 30, },
    { name: "Alice", age: 30, },
    { name: "Bob", age: 25, },
    { name: "Alice", age: 41, },
  ]
}

///|
fn order_names(people : Array[OrderPerson]) -> Array[String] {
  people.map(p => "\{p.name}:\{p.age}")
}

///|
test "Ordering: from_int, to_int, reverse, match_, combine, reducer" {
  assert_eq(@Data.Ordering::from_int(-7), @Data.Ordering::Less)
  assert_eq(@Data.Ordering::from_int(0), @Data.Ordering::Equal)
  assert_eq(@Data.Ordering::from_int(42), @Data.Ordering::Greater)
  assert_eq(@Data.Ordering::Less.to_int(), -1)
  assert_eq(@Data.Ordering::Equal.to_int(), 0)
  assert_eq(@Data.Ordering::Greater.to_int(), 1)
  assert_eq(@Data.Ordering::Less.reverse(), @Data.Ordering::Greater)
  assert_eq(@Data.Ordering::Greater.reverse(), @Data.Ordering::Less)
  assert_eq(@Data.Ordering::Equal.reverse(), @Data.Ordering::Equal)
  assert_true(@Data.Ordering::Less < @Data.Ordering::Equal)
  assert_true(@Data.Ordering::Equal < @Data.Ordering::Greater)
  assert_eq(
    "\{@Data.Ordering::Less} \{@Data.Ordering::Equal} \{@Data.Ordering::Greater}",
    "Less Equal Greater",
  )

  // match_ evaluates only the selected handler
  let calls : Array[String] = []
  let describe = (o : @Data.Ordering) => {
    o.match_(
      on_less_than=() => {
        calls.push("lt")
        "less"
      },
      on_equal=() => {
        calls.push("eq")
        "equal"
      },
      on_greater_than=() => {
        calls.push("gt")
        "greater"
      },
    )
  }
  assert_eq(describe(@Data.Ordering::Less), "less")
  assert_eq(describe(@Data.Ordering::Equal), "equal")
  assert_eq(describe(@Data.Ordering::Greater), "greater")
  assert_eq(calls, ["lt", "eq", "gt"])

  assert_eq(
    @Data.Ordering::Equal.combine(@Data.Ordering::Greater),
    @Data.Ordering::Greater,
  )
  assert_eq(
    @Data.Ordering::Less.combine(@Data.Ordering::Greater),
    @Data.Ordering::Less,
  )
  assert_eq(
    @Data.Ordering::Equal.combine(@Data.Ordering::Equal),
    @Data.Ordering::Equal,
  )
  assert_eq(@Data.Ordering::combine_all([][:]), @Data.Ordering::Equal)
  assert_eq(
    @Data.Ordering::combine_all(
      [@Data.Ordering::Equal, @Data.Ordering::Greater, @Data.Ordering::Less][:],
    ),
    @Data.Ordering::Greater,
  )
  let r = @Data.Ordering::reducer()
  assert_eq(r.initial(), @Data.Ordering::Equal)
  assert_eq(
    r.combine_all(
      [@Data.Ordering::Equal, @Data.Ordering::Less, @Data.Ordering::Greater][:],
    ),
    @Data.Ordering::Less,
  )
  assert_eq(r.combine_all([][:]), @Data.Ordering::Equal)
}

///|
test "Order: make normalises, from_compare, compare, ordering, to_fn" {
  let by_diff : @Data.Order[Int32] = @Data.Order::make((a, b) => a - b)
  assert_eq(by_diff.compare(10, 3), 1)
  assert_eq(by_diff.compare(3, 10), -1)
  assert_eq(by_diff.compare(4, 4), 0)
  assert_eq(by_diff.ordering(3, 10), @Data.Ordering::Less)
  assert_eq(by_diff.ordering(4, 4), @Data.Ordering::Equal)

  let str = @Data.Order::string()
  assert_eq(str.compare("a", "b"), -1)
  assert_eq(str.compare("b", "a"), 1)
  assert_eq(str.compare("a", "a"), 0)
  // dictionary order, independent of length (Effect's Order.String)
  assert_eq(str.compare("Bob", "Alice"), 1)
  assert_eq(str.compare("ab", "b"), -1)
  assert_eq(str.compare("ab", "abc"), -1)
  assert_eq(str.compare("", "a"), -1)
  assert_eq(str.sort(["pear", "fig", "apple", "figs"][:]), [
    "apple", "fig", "figs", "pear",
  ])
  // MoonBit's built-in Compare for String is length-first
  let natural : @Data.Order[String] = @Data.Order::from_compare()
  assert_eq(natural.compare("b", "ab"), -1)
  assert_eq(natural.sort(["pear", "fig", "apple", "figs"][:]), [
    "fig", "figs", "pear", "apple",
  ])

  let xs = [3, 1, 2]
  xs.sort_by(by_diff.flip().to_fn())
  assert_eq(xs, [3, 2, 1])
}

///|
test "Order::double treats NaN as equal to itself and below every number" {
  let d = @Data.Order::double()
  let nan = 0.0 / 0.0
  assert_eq(d.compare(1.0, 2.0), -1)
  assert_eq(d.compare(2.0, 1.0), 1)
  assert_eq(d.compare(1.5, 1.5), 0)
  assert_eq(d.compare(nan, nan), 0)
  assert_eq(d.compare(nan, -1.0e300), -1)
  assert_eq(d.compare(-1.0e300, nan), 1)
  let sorted = d.sort([2.0, nan, -1.0, 0.5][:])
  assert_true(sorted[0].is_nan())
  assert_eq(sorted[1:].to_owned(), [-1.0, 0.5, 2.0])
}

///|
test "Order: flip, combine, combine_all, map_input, by/then_by multi-key sort" {
  let by_age : @Data.Order[OrderPerson] = @Data.Order::from_compare().map_input(p => {
      p.age
    },
  )
  let by_name : @Data.Order[OrderPerson] = @Data.Order::string().map_input(p => {
    p.name
  })
  let people = order_people()

  // age ascending, ties keep input order (stable)
  assert_eq(order_names(by_age.sort(people[:])), [
    "Bob:25", "Carol:30", "Alice:30", "Alice:41",
  ])
  // age descending, stable among ties
  assert_eq(order_names(by_age.flip().sort(people[:])), [
    "Alice:41", "Carol:30", "Alice:30", "Bob:25",
  ])
  // reverse is an alias of flip
  assert_eq(order_names(by_age.reverse().sort(people[:])), [
    "Alice:41", "Carol:30", "Alice:30", "Bob:25",
  ])
  // age, then name
  assert_eq(order_names(by_age.combine(by_name).sort(people[:])), [
    "Bob:25", "Alice:30", "Carol:30", "Alice:41",
  ])
  // name, then age descending
  assert_eq(
    order_names(
      @Data.Order::combine_all([by_name, by_age.flip()][:]).sort(people[:]),
    ),
    ["Alice:41", "Alice:30", "Bob:25", "Carol:30"],
  )
  // then_by reads like Effect's multi-key sort
  let fluent : @Data.Order[OrderPerson] = by_name.then_by(p => p.age)
  assert_eq(order_names(fluent.sort(people[:])), [
    "Alice:30", "Alice:41", "Bob:25", "Carol:30",
  ])
  // the input is never mutated
  assert_eq(order_names(people), ["Carol:30", "Alice:30", "Bob:25", "Alice:41"])

  // empty combine_all == always_equal: sort is the identity
  let none : @Data.Order[OrderPerson] = @Data.Order::combine_all([][:])
  assert_eq(none.compare(people[0], people[2]), 0)
  assert_eq(order_names(none.sort(people[:])), order_names(people))
  let eq : @Data.Order[Int32] = @Data.Order::always_equal()
  assert_eq(eq.compare(1, 99), 0)

  // combine does not consult the second order when the first decides
  let mut consulted = 0
  let spy : @Data.Order[Int32] = @Data.Order::make((_a, _b) => {
    consulted += 1
    0
  })
  let ints : @Data.Order[Int32] = @Data.Order::from_compare()
  assert_eq(ints.combine(spy).compare(1, 2), -1)
  assert_eq(consulted, 0)
  assert_eq(ints.combine(spy).compare(2, 2), 0)
  assert_eq(consulted, 1)
}

///|
test "Order: tuple2, tuple3, array lifting" {
  let ints : @Data.Order[Int32] = @Data.Order::from_compare()
  let strs = @Data.Order::string()
  let t2 = @Data.Order::tuple2(ints, strs)
  assert_eq(t2.compare((1, "b"), (2, "a")), -1)
  assert_eq(t2.compare((1, "b"), (1, "a")), 1)
  assert_eq(t2.compare((1, "a"), (1, "a")), 0)
  let t3 = @Data.Order::tuple3(ints, strs, ints.flip())
  assert_eq(t3.compare((1, "a", 5), (1, "a", 9)), 1)
  assert_eq(t3.compare((1, "a", 5), (1, "b", 9)), -1)
  assert_eq(t3.compare((0, "z", 5), (1, "a", 9)), -1)
  assert_eq(t3.compare((1, "a", 5), (1, "a", 5)), 0)

  let arr = ints.array()
  assert_eq(arr.compare([1, 2], [1, 3]), -1)
  assert_eq(arr.compare([1, 2], [1, 2, 3]), -1)
  assert_eq(arr.compare([1, 2, 3], [1, 2]), 1)
  assert_eq(arr.compare([2], [1, 2, 3]), 1)
  assert_eq(arr.compare([1, 2], [1, 2]), 0)
  assert_eq(arr.compare([], []), 0)
  assert_eq(arr.compare([], [0]), -1)
}

///|
test "Order: comparisons, min/max tie-breaking, clamp, is_between" {
  let ints : @Data.Order[Int32] = @Data.Order::from_compare()
  assert_true(ints.is_less_than(1, 2))
  assert_false(ints.is_less_than(2, 2))
  assert_true(ints.is_greater_than(3, 2))
  assert_false(ints.is_greater_than(2, 2))
  assert_true(ints.is_less_than_or_equal_to(2, 2))
  assert_false(ints.is_less_than_or_equal_to(3, 2))
  assert_true(ints.is_greater_than_or_equal_to(2, 2))
  assert_false(ints.is_greater_than_or_equal_to(1, 2))
  assert_eq(ints.min(5, 3), 3)
  assert_eq(ints.max(5, 3), 5)

  // ties return the left argument
  let by_len : @Data.Order[String] = @Data.Order::by(s => s.length())
  assert_eq(by_len.min("ab", "cd"), "ab")
  assert_eq(by_len.max("ab", "cd"), "ab")
  assert_eq(by_len.min("abc", "cd"), "cd")
  assert_eq(by_len.max("ab", "cde"), "cde")

  assert_eq(ints.clamp(5, minimum=0, maximum=10), 5)
  assert_eq(ints.clamp(-3, minimum=0, maximum=10), 0)
  assert_eq(ints.clamp(42, minimum=0, maximum=10), 10)
  assert_eq(ints.clamp(0, minimum=0, maximum=10), 0)
  assert_true(ints.is_between(0, minimum=0, maximum=10))
  assert_true(ints.is_between(10, minimum=0, maximum=10))
  assert_true(ints.is_between(4, minimum=0, maximum=10))
  assert_false(ints.is_between(-1, minimum=0, maximum=10))
  assert_false(ints.is_between(11, minimum=0, maximum=10))
}

///|
test "Order: sort, is_sorted, to_equivalence, make_reducer" {
  let ints : @Data.Order[Int32] = @Data.Order::from_compare()
  assert_eq(ints.sort([][:]), [])
  assert_eq(ints.sort([1][:]), [1])
  assert_eq(ints.sort([3, 1, 2, 1][:]), [1, 1, 2, 3])
  assert_eq(ints.sort([9, 5, 7, 1][1:3]), [5, 7])
  assert_true(ints.is_sorted([][:]))
  assert_true(ints.is_sorted([1, 1, 2][:]))
  assert_false(ints.is_sorted([1, 3, 2][:]))
  assert_true(ints.flip().is_sorted([3, 2, 2][:]))

  let same_parity : @Data.Equivalence[Int32] = @Data.Order::by((n : Int32) => {
    n % 2
  }).to_equivalence()
  assert_true(same_parity.equals(2, 8))
  assert_false(same_parity.equals(2, 7))

  let reducer : @Data.Reducer[@Data.Order[OrderPerson]] = @Data.Order::make_reducer()
  let people = order_people()
  assert_eq(reducer.initial().compare(people[0], people[2]), 0)
  let by_age_name = reducer.combine_all(
    [
      @Data.Order::by((p : OrderPerson) => p.age),
      @Data.Order::string().map_input((p : OrderPerson) => p.name),
    ][:],
  )
  assert_eq(order_names(by_age_name.sort(people[:])), [
    "Bob:25", "Alice:30", "Carol:30", "Alice:41",
  ])
}

///|
test "Order laws (property): reverse antisymmetry, reflexivity, lexicographic combine" {
  let pair = @Testing.Gen::int_between(-5, 5).zip(
    @Testing.Gen::int_between(-5, 5),
  )
  let pairs = pair.zip(pair)
  // key orders on (Int, Int)
  let fst : @Data.Order[(Int32, Int32)] = @Data.Order::by(p => p.0)
  let snd : @Data.Order[(Int32, Int32)] = @Data.Order::by(p => p.1)
  let lex = fst.combine(snd)

  // antisymmetry: compare(a, b) == -compare(b, a); flip(a, b) == compare(b, a) == -compare(a, b)
  let anti = @Testing.check(
    pairs,
    ab => {
      let (a, b) = ab
      lex.compare(a, b) == -lex.compare(b, a) &&
      lex.flip().compare(a, b) == -lex.compare(a, b) &&
      lex.flip().flip().compare(a, b) == lex.compare(a, b) &&
      lex.ordering(a, b).reverse() == lex.ordering(b, a)
    },
    runs=300,
    seed=11UL,
  )
  assert_true(anti.is_passed())

  // combine is lexicographic: agrees with comparing the tuples structurally,
  // and with tuple2 over the component orders
  let ints : @Data.Order[Int32] = @Data.Order::from_compare()
  let t2 = @Data.Order::tuple2(ints, ints)
  let lexi = @Testing.check(
    pairs,
    ab => {
      let (a, b) = ab
      let expected = if a.0 != b.0 {
        fst.compare(a, b)
      } else {
        snd.compare(a, b)
      }
      lex.compare(a, b) == expected &&
      t2.compare(a, b) == expected &&
      lex.compare(a, a) == 0 &&
      @Data.Order::combine_all([fst, snd][:]).compare(a, b) == expected &&
      lex.combine(@Data.Order::always_equal()).compare(a, b) == expected &&
      @Data.Order::always_equal().combine(lex).compare(a, b) == expected
    },
    runs=300,
    seed=12UL,
  )
  assert_true(lexi.is_passed())

  // transitivity on triples
  let triples = @Testing.Gen::zip3(pair, pair, pair)
  let trans = @Testing.check(
    triples,
    abc => {
      let (a, b, c) = abc
      !(lex.compare(a, b) <= 0 && lex.compare(b, c) <= 0) ||
      lex.compare(a, c) <= 0
    },
    runs=300,
    seed=13UL,
  )
  assert_true(trans.is_passed())
}

///|
test "Order::sort (property): sorted, stable permutation, min/max/clamp consistent" {
  let gen = @Testing.Gen::array_of(@Testing.Gen::int_between(0, 6), max_len=20)
  let rep = @Testing.check_result(
    gen,
    xs => {
      // tag each element with its input index, order by value only
      let tagged = xs.mapi((i, x) => (x, i))
      let by_value : @Data.Order[(Int32, Int32)] = @Data.Order::by(p => p.0)
      let sorted = by_value.sort(tagged[:])
      if sorted.length() != tagged.length() {
        return Err("length changed")
      }
      if !by_value.is_sorted(sorted[:]) {
        return Err("not sorted")
      }
      for i in 1..<sorted.length() {
        if sorted[i - 1].0 == sorted[i].0 && sorted[i - 1].1 > sorted[i].1 {
          return Err("not stable")
        }
      }
      // same multiset: sorting by (value, index) must give the same array
      let full : @Data.Order[(Int32, Int32)] = @Data.Order::from_compare()
      if full.sort(tagged[:]) != sorted {
        return Err("not a stable permutation")
      }
      // descending sort is the reverse of ascending for total orders without ties
      if full.flip().sort(tagged[:]) != full.sort(tagged[:]).rev() {
        return Err("flip sort mismatch")
      }
      Ok(())
    },
    runs=200,
    seed=21UL,
  )
  assert_true(rep.is_passed())

  let ints : @Data.Order[Int32] = @Data.Order::from_compare()
  let triple = @Testing.Gen::zip3(
    @Testing.Gen::int_between(-20, 20),
    @Testing.Gen::int_between(-20, 20),
    @Testing.Gen::int_between(-20, 20),
  )
  let clamp = @Testing.check(
    triple,
    t => {
      let (x, a, b) = t
      let lo = ints.min(a, b)
      let hi = ints.max(a, b)
      let c = ints.clamp(x, minimum=lo, maximum=hi)
      lo <= hi &&
      ints.is_between(c, minimum=lo, maximum=hi) &&
      (!ints.is_between(x, minimum=lo, maximum=hi) || c == x) &&
      ints.min(a, b) + ints.max(a, b) == a + b
    },
    runs=300,
    seed=22UL,
  )
  assert_true(clamp.is_passed())
}
