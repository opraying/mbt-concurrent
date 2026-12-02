///|
async test "Layer: catch_all recovery (Layer.catch parity)" {
  let tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("db_url")
  let failing : @Layer.Layer[String] = @Layer.Layer::fail("primary offline")
  let recovered : @Layer.Layer[String] = failing.catch_all(fn(err) {
    @Layer.Layer::succeed(tag, "fallback:\{err}")
  })
  let scope = @Async.AsyncScope::new()
  let exit = recovered.build_with_scope(scope)
  assert_true(exit.is_success())
  let ctx = exit.value_option().unwrap()
  assert_eq(ctx.get(tag), Some("fallback:primary offline"))
  ignore(scope.close(Succeeded, 5000))
}
