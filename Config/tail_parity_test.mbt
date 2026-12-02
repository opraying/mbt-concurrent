///|
test "Redacted: wipe_unsafe and make_equivalence" {
  let s1 = @Config.Redacted::make("api-key-123")
  let s2 = @Config.Redacted::make("api-key-123")
  let s3 = @Config.Redacted::make("API-KEY-123")
  assert_eq(s1.to_string(), "<redacted>")

  let eq_exact = @Config.Redacted::make_equivalence(
    @Data.Equivalence::from_eq(),
  )
  assert_true(eq_exact.equals(s1, s2))
  assert_false(eq_exact.equals(s1, s3))

  let eq_ci = @Config.Redacted::make_equivalence(
    @Data.Equivalence::make((a : String, b : String) => {
      a.to_lower() == b.to_lower()
    }),
  )
  assert_true(eq_ci.equals(s1, s3))

  assert_true(s1.wipe_unsafe())
  assert_false(s1.wipe_unsafe())
}
