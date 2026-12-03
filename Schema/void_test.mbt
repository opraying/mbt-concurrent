///|
test "Schema::void decodes and encodes null and is absent" {
  let s = @Schema.Schema::void_()
  s.decode(Json::null())
  assert_eq(s.encode(()), Json::null())
  let r = try {
    s.decode(Json::number(1.0))
    false
  } catch {
    _ => true
  }
  assert_true(r)
  assert_true(s.is_void())
  assert_false(@Schema.Schema::null().is_void())
  assert_false(@Schema.Schema::string().is_void())
  assert_true(
    @Schema.Schema::union([@Schema.Schema::void_(), @Schema.Schema::void_()]).is_void(),
  )
  assert_false(
    @Schema.Schema::union([@Schema.Schema::void_(), @Schema.Schema::null()]).is_void(),
  )
}
