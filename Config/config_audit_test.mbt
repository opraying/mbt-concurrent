///|
fn cfga_provider(pairs : Array[(String, String)]) -> @Config.ConfigProvider {
  @Config.ConfigProvider::from_map(Map::from_array(pairs))
}

///|
fn cfga_is_missing(e : @Config.ConfigError) -> Bool {
  e is Missing(_, _)
}

///|
test "zip and all accumulate every failure instead of stopping at the first" {
  let p = cfga_provider([("PORT", "nope"), ("HOST", "h")])
  let c = @Config.Config::zip3(
    @Config.Config::int("PORT"),
    @Config.Config::string("HOST"),
    @Config.Config::int("WORKERS"),
  )
  match c.load(p) {
    Err(And(InvalidData(p1, _), Missing(p2, _))) => {
      assert_eq(p1, ["PORT"])
      assert_eq(p2, ["WORKERS"])
    }
    other =>
      fail("expected And(InvalidData, Missing), got " + @debug.to_string(other))
  }
  match
    @Config.Config::all([
      @Config.Config::int("A"),
      @Config.Config::int("B"),
      @Config.Config::int("C"),
    ]).load(cfga_provider([("B", "2")])) {
    Err(err) => {
      let pretty = err.pretty()
      assert_true(pretty.contains("A"))
      assert_true(pretty.contains("C"))
      assert_false(err is Missing(_, _))
    }
    Ok(v) => fail("expected failure, got " + @debug.to_string(v))
  }
  assert_eq(
    @Config.Config::all([@Config.Config::int("A"), @Config.Config::int("B")]).load(
      cfga_provider([("A", "1"), ("B", "2")]),
    ),
    Ok([1, 2]),
  )
}

///|
test "with_default and option recover only missing data, not invalid data" {
  let invalid = cfga_provider([("N", "x")])
  let empty = cfga_provider([])
  assert_eq(@Config.Config::int("N").with_default(7).load(empty), Ok(7))
  assert_true(
    @Config.Config::int("N").with_default(7).load(invalid)
    is Err(InvalidData(_, _)),
  )
  assert_eq(@Config.Config::int("N").option().load(empty), Ok(None))
  assert_true(
    @Config.Config::int("N").option().load(invalid) is Err(InvalidData(_, _)),
  )
  assert_eq(
    @Config.Config::int("N").option().load(cfga_provider([("N", "3")])),
    Ok(Some(3)),
  )
}

///|
test "or_else falls back and reports both failures when both sides fail" {
  let p = cfga_provider([("B", "2")])
  assert_eq(
    @Config.Config::int("A").or_else(@Config.Config::int("B")).load(p),
    Ok(2),
  )
  match
    @Config.Config::int("A")
    .or_else(@Config.Config::int("C"))
    .load(cfga_provider([])) {
    Err(Or(l, r)) => {
      assert_true(cfga_is_missing(l))
      assert_true(cfga_is_missing(r))
    }
    other => fail("expected Or, got " + @debug.to_string(other))
  }
}

///|
test "nested paths prefix keys and appear in error paths" {
  let p = cfga_provider([("DB.HOST", "db"), ("DB.PORT", "bad")])
  let c = @Config.Config::zip(
    @Config.Config::string("HOST"),
    @Config.Config::int("PORT"),
  ).nested("DB")
  match c.load(p) {
    Err(InvalidData(path, _)) => assert_eq(path, ["DB", "PORT"])
    other =>
      fail("expected InvalidData at DB.PORT, got " + @debug.to_string(other))
  }
}
