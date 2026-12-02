///|
async test "Wave5 Testing: TestHarness::layer, test_clock_with, and with_live" {
  let scope = @Async.AsyncScope::new()
  let layer : @Layer.Layer[String] = @Testing.TestHarness::layer(
    start_ms=5000L,
    seed=77UL,
  )
  let ctx = layer.build_scoped(scope).value_option().unwrap()
  let tc = ctx.get(@Testing.test_clock_tag).unwrap()
  let con = ctx.get(@Testing.test_console_tag).unwrap()
  assert_eq(tc.now_ms(), 5000L)
  ignore(tc.adjust(250L))
  assert_eq(tc.now_ms(), 5250L)
  con.as_console().info("via-layer")
  assert_eq(con.info_lines(), ["via-layer"])
  ignore(scope.close(Succeeded, 5000))

  // test_clock_with & with_live
  let h = @Testing.TestHarness::make(start_ms=0L, seed=11UL)
  let advanced = h.test_clock_with(clk => {
    ignore(clk.adjust(120L))
    clk.now_ms()
  })
  assert_eq(advanced, 120L)
  assert_eq(h.now_ms(), 120L)

  // with_live bypasses virtual TestClock and hands live AsyncClock
  let live_ok = h.with_live(live_clk => {
    let slept = live_clk.sleep_ms(0L)
    slept && live_clk.now_ms() >= 0L
  })
  assert_true(live_ok)
  // Virtual TestClock remains unaffected by live clock
  assert_eq(h.now_ms(), 120L)
}

///|
async test "Wave5 Testing: TestConsoleLayer::layer and test_console_with" {
  let scope = @Async.AsyncScope::new()
  let layer : @Layer.Layer[String] = @Testing.TestConsoleLayer::layer(
    max_lines=2,
  )
  let ctx = layer.build_scoped(scope).value_option().unwrap()
  let tc_con = ctx.get(@Testing.test_console_tag).unwrap()
  let con = tc_con.as_console()
  con.info("line-1")
  con.info("line-2")
  con.info("line-3")
  assert_eq(tc_con.len(), 2)
  assert_eq(tc_con.info_lines(), ["line-2", "line-3"])
  ignore(scope.close(Succeeded, 5000))

  let h = @Testing.TestHarness::make()
  h.env().console().warn("careful")
  let warns = @Testing.TestConsoleLayer::test_console_with(h, c => {
    c.warn_lines()
  })
  assert_eq(warns, ["careful"])
}

///|
async test "Wave5 Testing: Gen::configure_global and Gen::reset_global_config" {
  defer @Testing.Gen::reset_global_config()

  // Configure custom global runs, max_shrinks, seed
  @Testing.Gen::configure_global(runs=17, max_shrinks=5, seed=12345UL)
  let gen = @Testing.Gen::int_between(0, 1000)

  // check picks up global runs=17
  let rep_pass = @Testing.check(gen, _ => true)
  assert_eq(rep_pass, @Testing.CheckReport::Passed(17))

  // check_result picks up global seed=12345UL and max_shrinks=5
  let rep_fail = @Testing.check_result(gen, x => {
    if x < 10 {
      Ok(())
    } else {
      Err("too big")
    }
  })
  match rep_fail {
    @Testing.CheckReport::Falsified(seed~, shrink_steps~, ..) => {
      assert_eq(seed, 12345UL)
      assert_true(shrink_steps <= 5)
    }
    @Testing.CheckReport::Passed(_) => fail("expected Falsified")
  }

  // Explicit parameters override global config
  let rep_override = @Testing.check(gen, _ => true, runs=4)
  assert_eq(rep_override, @Testing.CheckReport::Passed(4))

  // check_async picks up global runs=17
  let rep_async : @Testing.CheckReport[Int32] = @Testing.check_async(gen, (
    _n,
    _h,
  ) => {
    let ok : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Success(
      true,
    )
    ok
  })
  assert_eq(rep_async, @Testing.CheckReport::Passed(17))

  // reset_global_config restores original defaults (100 for sync, 50 for async)
  @Testing.Gen::reset_global_config()
  let rep_default_sync = @Testing.check(gen, _ => true)
  assert_eq(rep_default_sync, @Testing.CheckReport::Passed(100))
  let rep_default_async : @Testing.CheckReport[Int32] = @Testing.check_async(
    gen,
    (_n, _h) => {
      let ok : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Success(
        true,
      )
      ok
    },
  )
  assert_eq(rep_default_async, @Testing.CheckReport::Passed(50))
}
