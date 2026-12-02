///|
suberror FilterTestError {
  FilterTestError(String)
}

///|
fn filter_parse_digit(s : String) -> Int32 raise FilterTestError {
  match s {
    "0" => 0
    "1" => 1
    "2" => 2
    "3" => 3
    _ => raise FilterTestError("not a digit: " + s)
  }
}

///|
test "Filter: constructors and to_result/to_option/to_predicate" {
  let positive : @Data.Filter[Int32, Int32, Int32] = @Data.Filter::from_predicate(n => {
      n > 0
    },
  )
  assert_eq(positive.to_result(5), Ok(5))
  assert_eq(positive.to_result(-3), Err(-3))
  assert_eq(positive.apply(5), Ok(5))
  assert_eq(positive.to_option(5), Some(5))
  assert_eq(positive.to_option(0), None)
  let pred = positive.to_predicate()
  assert_true(pred(1))
  assert_false(pred(-1))

  let half : @Data.Filter[Int32, Int32, String] = @Data.Filter::make(n => {
    if n % 2 == 0 {
      Ok(n / 2)
    } else {
      Err("odd: \{n}")
    }
  })
  assert_eq(half.to_result(10), Ok(5))
  assert_eq(half.to_result(7), Err("odd: 7"))

  let first_char : @Data.Filter[String, Char, String] = @Data.Filter::from_predicate_option(s => {
      s.get_char(0)
    },
  )
  assert_eq(first_char.to_result("hi"), Ok('h'))
  assert_eq(first_char.to_result(""), Err(""))

  let digit : @Data.Filter[String, Int32, String] = @Data.Filter::try_(
    filter_parse_digit,
  )
  assert_eq(digit.to_result("2"), Ok(2))
  assert_eq(digit.to_result("x"), Err("x"))

  let is_admin = @Data.Filter::equals("admin")
  assert_eq(is_admin.to_result("admin"), Ok("admin"))
  assert_eq(is_admin.to_result("guest"), Err("guest"))

  let has_id : @Data.Filter[
    Map[String, Int32],
    Map[String, Int32],
    Map[String, Int32],
  ] = @Data.Filter::has("id")
  assert_true(has_id.to_predicate()({ "id": 1 }))
  assert_false(has_id.to_predicate()({ "name": 1 }))
  assert_eq(has_id.to_option({ "id": 7, "x": 1 }).map(m => m.length()), Some(2))
}

///|
test "Filter: map_fail, or, zip_with, zip, and_left, and_right" {
  let positive : @Data.Filter[Int32, Int32, String] = @Data.Filter::from_predicate((
      n : Int32,
    ) => n > 0,
  ).map_fail(n => "not positive: \{n}")
  let even : @Data.Filter[Int32, Int32, String] = @Data.Filter::from_predicate((
    n : Int32,
  ) => n % 2 == 0).map_fail(n => "not even: \{n}")
  assert_eq(positive.to_result(-1), Err("not positive: -1"))
  assert_eq(positive.to_result(1), Ok(1))

  // or: first success wins, failure comes from the second filter
  let either = positive.or(even)
  assert_eq(either.to_result(3), Ok(3))
  assert_eq(either.to_result(-4), Ok(-4))
  assert_eq(either.to_result(-3), Err("not even: -3"))

  // zip_with: first failure wins, right filter is not run when left fails
  let mut right_runs = 0
  let counting : @Data.Filter[Int32, Int32, String] = @Data.Filter::make(n => {
    right_runs += 1
    even.to_result(n)
  })
  let sum = positive.zip_with(counting, (a, b) => a + b)
  assert_eq(sum.to_result(4), Ok(8))
  assert_eq(right_runs, 1)
  assert_eq(sum.to_result(-2), Err("not positive: -2"))
  assert_eq(right_runs, 1)
  assert_eq(sum.to_result(3), Err("not even: 3"))
  assert_eq(right_runs, 2)

  let doubled : @Data.Filter[Int32, String, String] = @Data.Filter::make(n => {
    Ok("x\{n * 2}")
  })
  assert_eq(positive.zip(doubled).to_result(2), Ok((2, "x4")))
  assert_eq(positive.zip(doubled).to_result(-2), Err("not positive: -2"))
  assert_eq(positive.and_left(doubled).to_result(2), Ok(2))
  assert_eq(positive.and_right(doubled).to_result(2), Ok("x4"))
  assert_eq(positive.and_left(even).to_result(3), Err("not even: 3"))
  assert_eq(doubled.and_right(positive).to_result(-1), Err("not positive: -1"))
}

///|
test "Filter: compose, compose_passthrough, partition, filter_map" {
  let digit : @Data.Filter[String, Int32, String] = @Data.Filter::try_(
    filter_parse_digit,
  ).map_fail(s => "bad digit " + s)
  let nonzero : @Data.Filter[Int32, Int32, String] = @Data.Filter::from_predicate((
      n : Int32,
    ) => n != 0,
  ).map_fail(_n => "zero")
  let composed = digit.compose(nonzero)
  assert_eq(composed.to_result("3"), Ok(3))
  assert_eq(composed.to_result("0"), Err("zero"))
  assert_eq(composed.to_result("z"), Err("bad digit z"))

  // passthrough: any failure returns the ORIGINAL input
  let pass = digit.compose_passthrough(nonzero)
  assert_eq(pass.to_result("3"), Ok(3))
  assert_eq(pass.to_result("0"), Err("0"))
  assert_eq(pass.to_result("z"), Err("z"))

  let (ok, bad) = composed.partition(["1", "0", "x", "3", "2"][:])
  assert_eq(ok, [1, 3, 2])
  assert_eq(bad, ["zero", "bad digit x"])
  let (ok0, bad0) = composed.partition([][:])
  assert_eq(ok0, [])
  assert_eq(bad0, [])
  assert_eq(composed.filter_map(["1", "0", "x", "3"][:]), [1, 3])
  assert_eq(pass.filter_map(["9", "a"][:]), [])
}

///|
test "Filter (property): partition agrees with to_predicate and preserves order" {
  let small : @Data.Filter[Int32, Int32, Int32] = @Data.Filter::from_predicate(n => {
    n < 50
  })
  let even : @Data.Filter[Int32, Int32, Int32] = @Data.Filter::from_predicate(n => {
    n % 2 == 0
  })
  let both = small.and_left(even)
  let rep = @Testing.check(
    @Testing.Gen::array_of(@Testing.Gen::int_between(0, 100), max_len=20),
    xs => {
      let (pass, fail) = both.partition(xs[:])
      pass == xs.filter(n => n < 50 && n % 2 == 0) &&
      fail == xs.filter(n => !(n < 50 && n % 2 == 0)) &&
      both.filter_map(xs[:]) == pass &&
      small.or(even).filter_map(xs[:]) == xs.filter(n => n < 50 || n % 2 == 0)
    },
    runs=200,
    seed=41UL,
  )
  assert_true(rep.is_passed())
}
