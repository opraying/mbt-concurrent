///|
test "Cause: annotate, annotations, reason_annotations, and Exit::unit" {
  let base : @Concurrent.Cause[String] = @Concurrent.Cause::fail("boom")
  let annotated = base.annotate([("request_id", "req-1"), ("env", "prod")][:])
  assert_eq(
    @Concurrent.Cause::annotations(annotated).get("request_id"),
    Some("req-1"),
  )
  assert_eq(@Concurrent.Cause::annotations(annotated).get("env"), Some("prod"))

  // overwrite=false keeps original key; overwrite=true replaces it
  let kept = annotated.annotate([("env", "staging"), ("region", "us")][:])
  assert_eq(@Concurrent.Cause::annotations(kept).get("env"), Some("prod"))
  assert_eq(@Concurrent.Cause::annotations(kept).get("region"), Some("us"))
  let replaced = kept.annotate([("env", "staging")][:], overwrite=true)
  assert_eq(
    @Concurrent.Cause::annotations(replaced).get("env"),
    Some("staging"),
  )

  // reason_annotations extracts structured metadata per Reason variant
  let fail_meta = @Concurrent.Cause::reason_annotations(
    @Concurrent.Reason::Fail("err"),
  )
  assert_eq(fail_meta.get("kind"), Some("fail"))
  let die_meta : Map[String, String] = @Concurrent.Cause::reason_annotations(
    (
      @Concurrent.Reason::Die({ message: "panic", location: "mod.mbt:10", }) :
      @Concurrent.Reason[String]),
  )
  assert_eq(die_meta.get("kind"), Some("die"))
  assert_eq(die_meta.get("location"), Some("mod.mbt:10"))
  assert_eq(die_meta.get("message"), Some("panic"))
  let int_meta : Map[String, String] = @Concurrent.Cause::reason_annotations(
    (
      @Concurrent.Reason::Interrupt(UserRequested("stop")) :
      @Concurrent.Reason[String]),
  )
  assert_eq(int_meta.get("kind"), Some("interrupt"))
  assert_true(int_meta.contains("reason"))
  let clean_meta : Map[String, String] = @Concurrent.Cause::reason_annotations(
    (
      @Concurrent.Reason::Cleanup({
        resource: "db",
        message: "close failed",
        timed_out: true,
      }) : @Concurrent.Reason[String]),
  )
  assert_eq(clean_meta.get("kind"), Some("cleanup"))
  assert_eq(clean_meta.get("resource"), Some("db"))
  assert_eq(clean_meta.get("timed_out"), Some("true"))

  // Exit::unit
  let unit_exit : @Concurrent.Exit[Unit, String] = @Concurrent.Exit::unit()
  assert_true(unit_exit.is_success())
  assert_eq(unit_exit.value_option(), Some(()))
}
