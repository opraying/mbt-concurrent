///|
test "Schema 4.2.0: is_email rejects long malformed inputs in linear time (4e806076)" {
  let email = @Schema.Schema::string().check(@Schema.is_email())
  assert_true(email.decode_result(Json::string("a@example.com")) is Ok(_))
  assert_true(email.decode_result(Json::string("a@b.")) is Err(_))
  assert_true(email.decode_result(Json::string("a@b@c.d")) is Err(_))
  let dots = String::make(40_000, '.')
  assert_true(email.decode_result(Json::string("a@" + dots + "@")) is Err(_))
}
