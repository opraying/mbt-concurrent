///|
test "Match::when_filter mirrors Effect Match.whenFilter (documentation example)" {
  let calls = Ref(0)
  let domain_label : @Data.Filter[String, String, String] = @Data.Filter::make(input => {
    calls.val += 1
    let trimmed = input.trim().to_lower()
    if trimmed.is_empty() {
      Err(input)
    } else {
      Ok(trimmed.to_owned())
    }
  })
  let describe = @Data.Match::type_()
    .when(s => s == "", _ => "empty")
    .when_filter(domain_label, label => "search:" + label)
    .or_else(_ => "invalid")
  assert_eq(describe("  ACME  "), "search:acme")
  assert_eq(calls.val, 1)
  // an earlier branch short-circuits: the filter never runs
  assert_eq(describe(""), "empty")
  assert_eq(calls.val, 1)
  // a failing filter falls through to later branches
  assert_eq(describe("   "), "invalid")
  assert_eq(calls.val, 2)
  // value-bound form
  let hit = @Data.Match::value("  Moon ")
    .when_filter(domain_label, label => label.length())
    .or_else(_ => -1)
  assert_eq(hit, 4)
  let skipped = @Data.Match::value("x")
    .when(_ => true, _ => 0)
    .when_filter(domain_label, _ => 1)
    .or_else(_ => -1)
  assert_eq(skipped, 0)
  assert_eq(calls.val, 3)
  let miss : Result[Int32, String] = @Data.Match::value(" ")
    .when_filter(domain_label, label => label.length())
    .result()
  assert_eq(miss, Err(" "))
}
