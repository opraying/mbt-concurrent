///|
#derive(Eq, Compare, Hash, @debug.Debug)
priv enum UserIdTag {}

///|
priv enum ScoreTag {}

///|
priv enum LabelTag {}

///|
test "Wave5 Newtype: make, value, Show, Eq, Compare, Hash, Debug" {
  let u1 : @Data.Newtype[UserIdTag, Int32] = @Data.Newtype::make(42)
  let u2 : @Data.Newtype[UserIdTag, Int32] = @Data.Newtype::make(42)
  let u3 : @Data.Newtype[UserIdTag, Int32] = @Data.Newtype::make(99)

  assert_eq(u1.value(), 42)
  assert_eq(u1, u2)
  assert_true(u1 != u3)
  assert_true(u1 < u3)
  assert_eq(Compare::compare(u1, u2), 0)
  assert_eq(Hash::hash(u1), Hash::hash(u2))
  assert_eq(Show::to_string(u1), "42")

  let sb = StringBuilder()
  u1.output(sb)
  assert_eq(sb.to_string(), "42")
  assert_true(@debug.to_string(u1).contains("42"))
}

///|
test "Wave5 Newtype: make_iso wraps and unwraps losslessly" {
  let iso : @Data.Iso[@Data.Newtype[LabelTag, String], String] = @Data.Newtype::make_iso()
  let wrapped = iso.set("hello")
  assert_eq(wrapped.value(), "hello")
  assert_eq(iso.get(wrapped), "hello")
  let modified = iso.modify(wrapped, s => s + "!")
  assert_eq(modified.value(), "hello!")
}

///|
test "Wave5 Newtype: make_equivalence and make_order lift carrier instances" {
  let eq : @Data.Equivalence[@Data.Newtype[LabelTag, String]] = @Data.Newtype::make_equivalence(
    @Data.Equivalence::make((a, b) => a.to_lower() == b.to_lower()),
  )
  let a : @Data.Newtype[LabelTag, String] = @Data.Newtype::make("Hello")
  let b : @Data.Newtype[LabelTag, String] = @Data.Newtype::make("hello")
  let c : @Data.Newtype[LabelTag, String] = @Data.Newtype::make("world")

  assert_true(eq.equals(a, b))
  assert_false(eq.equals(a, c))

  let ord : @Data.Order[@Data.Newtype[ScoreTag, Int32]] = @Data.Newtype::make_order(
    @Data.Order::from_compare(),
  )
  let s1 : @Data.Newtype[ScoreTag, Int32] = @Data.Newtype::make(10)
  let s2 : @Data.Newtype[ScoreTag, Int32] = @Data.Newtype::make(25)
  let s3 : @Data.Newtype[ScoreTag, Int32] = @Data.Newtype::make(5)

  assert_eq(ord.compare(s1, s2), -1)
  assert_eq(ord.compare(s2, s1), 1)
  assert_eq(ord.compare(s1, @Data.Newtype::make(10)), 0)
  let sorted = ord.sort([s1, s2, s3][:])
  assert_eq(sorted.map(x => x.value()), [5, 10, 25])
}

///|
test "Wave5 Newtype: make_combiner and make_reducer lift algebraic instances" {
  let comb : @Data.Combiner[@Data.Newtype[ScoreTag, Int32]] = @Data.Newtype::make_combiner(
    @Data.Combiner::sum_int(),
  )
  let a : @Data.Newtype[ScoreTag, Int32] = @Data.Newtype::make(10)
  let b : @Data.Newtype[ScoreTag, Int32] = @Data.Newtype::make(20)
  let c : @Data.Newtype[ScoreTag, Int32] = @Data.Newtype::make(5)
  assert_eq(comb.combine(a, b).value(), 30)
  assert_eq(comb.combine_all_non_empty(a, [b, c][:]).value(), 35)

  let red : @Data.Reducer[@Data.Newtype[ScoreTag, Int32]] = @Data.Newtype::make_reducer(
    @Data.Reducer::sum_int(),
  )
  let empty_scores : Array[@Data.Newtype[ScoreTag, Int32]] = []
  assert_eq(red.initial().value(), 0)
  assert_eq(red.combine_all(empty_scores[:]).value(), 0)
  assert_eq(red.combine_all([a, b, c][:]).value(), 35)
}

///|
test "Wave5 Chunk: make and from_array_unsafe" {
  let empty : @Data.Chunk[Int32] = @Data.Chunk::make([][:])
  assert_true(empty.is_empty())

  let c1 = @Data.Chunk::make([1, 2, 3][:])
  assert_eq(c1.to_array(), [1, 2, 3])
  assert_eq(c1, @Data.Chunk::from_view([1, 2, 3][:]))

  let c2 = @Data.Chunk::from_array_unsafe(["a", "b"][:])
  assert_eq(c2.to_array(), ["a", "b"])
  assert_eq(c2.len(), 2)
}

///|
test "Wave5 DateTime & TimeZone: zone_make_local, make_local, format_local" {
  let local_tz = @Data.TimeZone::zone_make_local()
  assert_eq(local_tz, @Data.TimeZone::utc())
  assert_eq(local_tz.to_string(), "UTC")
  assert_eq(local_tz.offset_at(0L), 0L)
  assert_eq(@Data.TimeZone::make_local(), @Data.TimeZone::utc())

  let utc = @Data.DateTime::make("2024-06-15T10:30:00.000Z")
  assert_eq(utc.format_local(), "2024-06-15T10:30:00.000Z")

  let plus2 = @Data.TimeZone::make_offset(2L * 3_600_000L)
  let zoned = utc.set_zone(plus2)
  assert_eq(zoned.format_local(), "2024-06-15T12:30:00.000+02:00")

  let utc_zoned = utc.set_zone(local_tz)
  assert_eq(utc_zoned.format_local(), "2024-06-15T10:30:00.000+00:00")
}
