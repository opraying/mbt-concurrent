///|
test "wave10: Schema::number expected/describe matches Effect type-level wording" {
  let n = @Schema.Schema::number()
  assert_eq(n.expected(), "number")
  match n.decode_result(Json::string("oops")) {
    Err(issue) => assert_eq(issue.format(), "Expected number, got \"oops\"")
    Ok(_) => fail("expected failure")
  }
  let nullable = n.nullable()
  assert_eq(nullable.expected(), "number | null")
  match nullable.decode_result(Json::boolean(true)) {
    Err(issue) => assert_eq(issue.format(), "Expected number | null, got true")
    Ok(_) => fail("expected failure")
  }
}
