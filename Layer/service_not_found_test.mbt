///|
suberror OtherContextTestError {
  OtherContextTestError
}

///|
test "Context::get_unsafe raises ServiceNotFoundError and is_service_not_found_error detects it" {
  let db_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("Database")
  let empty_ctx = @Layer.Context::empty()
  let mut caught_key : String? = None
  let mut caught_is_snf = false
  let mut caught_msg = ""
  ignore(empty_ctx.get_unsafe(db_tag)) catch {
    err => {
      caught_is_snf = @Layer.Context::is_service_not_found_error(err)
      caught_msg = "\{err}"
      if err is @Layer.ServiceNotFoundError(key~) {
        caught_key = Some(key)
      }
    }
  }
  assert_true(caught_is_snf)
  assert_eq(caught_key, Some("Database"))
  assert_eq(caught_msg, "Service not found: Database")
  let other : Error = OtherContextTestError
  assert_false(@Layer.Context::is_service_not_found_error(other))
  let populated = empty_ctx.add(db_tag, "pg://local")
  assert_eq(populated.get_unsafe(db_tag), "pg://local")
  assert_true(db_tag.is_slot_empty())
}
