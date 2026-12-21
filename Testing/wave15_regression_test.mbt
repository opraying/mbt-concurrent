///|
/// Wave 15 regression tests for Testing::TestHarness::advance with non-finite durations.

///|
test "Wave15 Bug9: TestHarness::advance saturates Infinity and guards negative infinity" {
  let h = @Testing.TestHarness::new(start_ms=100L)
  let fired_flag : Ref[Bool] = { val: false, }
  ignore(h.test_clock().schedule_after(1_000_000L, () => fired_flag.val = true))

  // Negative infinity must not advance time.
  let neg_fired = h.advance(@Concurrent.Duration::negative_infinity())
  assert_eq(neg_fired, 0)
  assert_eq(h.now_ms(), 100L)
  assert_false(fired_flag.val)

  // Positive Infinity must saturate to Int64 max and fire pending finite waiters.
  let pos_fired = h.advance(@Concurrent.Duration::infinity())
  assert_eq(pos_fired, 1)
  assert_true(fired_flag.val)
  assert_eq(h.now_ms(), 9_223_372_036_854_775_807L)

  // Positive +Infinity Double also saturates and fires pending waiters.
  let h2 = @Testing.TestHarness::new(start_ms=50L)
  let fired2 : Ref[Bool] = { val: false, }
  ignore(h2.test_clock().schedule_after(500L, () => fired2.val = true))
  let pos_inf_f64 : Double = 1.0 / 0.0
  assert_eq(h2.advance(pos_inf_f64), 1)
  assert_true(fired2.val)
  assert_eq(h2.now_ms(), 9_223_372_036_854_775_807L)
}
