///|
async test "Wave5 Layer: CurrentTimeZone EnvRef, helpers, and now_in_current_zone" {
  let tc = @Concurrent.TestClock::new(start_ms=1_704_067_200_000L) // 2024-01-01T00:00:00Z
  let (base_env, _, _) = @Async.Env::test_env(tc)

  // Default current_time_zone_ref is UTC
  assert_eq(base_env.get(@Layer.current_time_zone_ref), @Data.TimeZone::utc())

  // Custom TimeZoneDatabase with Tokyo (+09:00)
  let tokyo = @Data.TimeZone::custom("Asia/Tokyo", _ => 9L * 3_600_000L)
  let db = @Data.TimeZoneDatabase::from_array([tokyo][:])

  // zone_make_named_effect succeeds for UTC and registered DB zone, fails for unknown
  let utc_exit = @Layer.CurrentTimeZone::zone_make_named_effect("UTC").run()
  assert_eq(utc_exit.value_option(), Some(@Data.TimeZone::utc()))
  let tokyo_exit = @Layer.CurrentTimeZone::zone_make_named_effect(
    "Asia/Tokyo",
    database=db,
  ).run()
  assert_eq(tokyo_exit.value_option(), Some(tokyo))
  let bad_exit = @Layer.CurrentTimeZone::zone_make_named_effect(
    "Mars/Olympus",
    database=db,
  ).run()
  assert_true(bad_exit.is_failure())
  match bad_exit.find_error_option() {
    Some(err) => assert_true(err.message.contains("Mars/Olympus"))
    None => fail("expected IllegalArgumentError")
  }

  // with_current_zone / with_current_zone_offset / with_current_zone_local / with_current_zone_named
  let env_offset = @Layer.CurrentTimeZone::with_current_zone_offset(
    base_env,
    3L * 3_600_000L,
  )
  assert_eq(
    env_offset.get(@Layer.current_time_zone_ref),
    @Data.TimeZone::make_offset(3L * 3_600_000L),
  )
  let env_local = @Layer.CurrentTimeZone::with_current_zone_local(env_offset)
  assert_eq(env_local.get(@Layer.current_time_zone_ref), @Data.TimeZone::utc())

  let env_tokyo = @Layer.CurrentTimeZone::with_current_zone_named(
    base_env,
    "Asia/Tokyo",
    database=db,
  ).unwrap()
  assert_eq(env_tokyo.get(@Layer.current_time_zone_ref), tokyo)
  let bad_named = @Layer.CurrentTimeZone::with_current_zone_named(
    base_env,
    "Invalid/Zone",
    database=db,
  )
  assert_true(bad_named is Err(_))

  let env_explicit = @Layer.CurrentTimeZone::with_current_zone(base_env, tokyo)
  assert_eq(env_explicit.get(@Layer.current_time_zone_ref), tokyo)

  // set_zone_current converts UTC DateTime into env's active zone
  let utc_dt = @Data.DateTime::from_epoch_millis(1_704_067_200_000L)
  let zoned_tokyo = @Layer.CurrentTimeZone::set_zone_current(utc_dt, env_tokyo)
  assert_true(zoned_tokyo.is_zoned())
  assert_eq(zoned_tokyo.zone(), Some(tokyo))
  assert_eq(zoned_tokyo.get_part(Hour), 9)

  // now_in_current_zone reads clock lazily when run
  let now_task : @Async.Task[@Data.DateTime, @Concurrent.IllegalArgumentError] = @Layer.CurrentTimeZone::now_in_current_zone(
    env_tokyo,
  )
  let first = now_task.run().value_option().unwrap()
  assert_eq(first.to_epoch_millis(), 1_704_067_200_000L)
  assert_eq(first.zone(), Some(tokyo))
  ignore(tc.adjust(3_600_000L))
  let second = now_task.run().value_option().unwrap()
  assert_eq(second.to_epoch_millis(), 1_704_070_800_000L)
  assert_eq(second.get_part(Hour), 10)
}

///|
async test "Wave5 Layer: CurrentTimeZone layer constructors" {
  let berlin = @Data.TimeZone::custom("Europe/Berlin", _ => 3_600_000L)
  let db = @Data.TimeZoneDatabase::from_array([berlin][:])
  let scope = @Async.AsyncScope::new()

  let l_zone : @Layer.Layer[String] = @Layer.CurrentTimeZone::layer_current_zone(
    berlin,
  )
  let c1 = l_zone.build_scoped(scope).value_option().unwrap()
  assert_eq(c1.get(@Layer.current_time_zone_tag), Some(berlin))

  let l_offset : @Layer.Layer[String] = @Layer.CurrentTimeZone::layer_current_zone_offset(
    -5L * 3_600_000L,
  )
  let c2 = l_offset.build_scoped(scope).value_option().unwrap()
  assert_eq(
    c2.get(@Layer.current_time_zone_tag),
    Some(@Data.TimeZone::make_offset(-5L * 3_600_000L)),
  )

  let l_named = @Layer.CurrentTimeZone::layer_current_zone_named(
    "Europe/Berlin",
    database=db,
  )
  let c3 = l_named.build_scoped(scope).value_option().unwrap()
  assert_eq(c3.get(@Layer.current_time_zone_tag), Some(berlin))

  let l_named_bad = @Layer.CurrentTimeZone::layer_current_zone_named(
    "No/SuchZone",
    database=db,
  )
  let bad_exit = l_named_bad.build_scoped(scope)
  assert_true(bad_exit.is_failure())
  assert_true(bad_exit.find_error_option() is Some(_))

  let l_local : @Layer.Layer[String] = @Layer.CurrentTimeZone::layer_current_zone_local()
  let c4 = l_local.build_scoped(scope).value_option().unwrap()
  assert_eq(c4.get(@Layer.current_time_zone_tag), Some(@Data.TimeZone::utc()))

  ignore(scope.close(Succeeded, 5000))
}

///|
test "Wave5 Layer: Context has_same_cache, get_or_undefined, get_reference_unsafe, share_default_value" {
  let tag_a : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("a")
  let tag_b : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("b")

  let e1 = @Layer.Context::empty()
  let e2 = @Layer.Context::empty()
  assert_true(e1.has_same_cache(e2))

  let c1 = @Layer.Context::make(tag_a, 10)
  let c2 = @Layer.Context::make(tag_a, 10)
  assert_false(c1.has_same_cache(e1))
  assert_false(c1.has_same_cache(c2))

  // add preserves cache root
  let c1_added = c1.add(tag_b, "hello")
  assert_true(c1.has_same_cache(c1_added))

  // merge with empty preserves non-empty root; merge of two non-empty creates new root
  assert_true(c1.merge(e1).has_same_cache(c1))
  assert_true(e1.merge(c1).has_same_cache(c1))
  assert_false(c1.merge(c2).has_same_cache(c1))

  // remove / omit / pick / merge_all create new root
  assert_false(c1_added.remove(tag_b).has_same_cache(c1_added))
  assert_false(c1_added.omit([tag_b.id()][:]).has_same_cache(c1_added))
  assert_false(c1_added.pick([tag_a.id()][:]).has_same_cache(c1_added))
  assert_false(@Layer.Context::merge_all([c1, c2][:]).has_same_cache(c1))

  // get_or_undefined & get_or_undefined_unsafe
  assert_eq(c1_added.get_or_undefined(tag_a), Some(10))
  assert_eq(c1_added.get_or_undefined_unsafe(tag_b), Some("hello"))
  assert_eq(e1.get_or_undefined(tag_a), None)
  assert_eq(e1.get_or_undefined_unsafe(tag_b), None)

  // share_default_value memoizes default creation once and shares the same reference
  let calls : Ref[Int32] = { val: 0, }
  let shared_ref : @Async.EnvRef[Ref[Int32]] = @Layer.Context::share_default_value(
    "shared_counter",
    () => {
      calls.val = calls.val + 1
      { val: 7, }
    },
  )
  let env1 = @Async.Env::live()
  let env2 = @Async.Env::live()
  let r1 = @Layer.Context::get_reference_unsafe(env1, shared_ref)
  let r2 = @Layer.Context::get_reference_unsafe(env2, shared_ref)
  assert_eq(calls.val, 1)
  assert_true(physical_equal(r1, r2))
  assert_eq(r1.val, 7)

  // Per-env override still isolates from shared default
  let env3 = env1.with_ref(shared_ref, { val: 99, })
  assert_eq(@Layer.Context::get_reference_unsafe(env3, shared_ref).val, 99)
  assert_eq(@Layer.Context::get_reference_unsafe(env1, shared_ref).val, 7)
}

///|
async test "Wave5 Layer: ConfigProviderLayer, LoggerLayer, and ErrorReporterLayer" {
  let scope = @Async.AsyncScope::new()

  // ConfigProviderLayer::layer and layer_add (fallback vs as_primary)
  let base_cfg = @Config.ConfigProvider::from_entries(
    [("HOST", "base-host"), ("PORT", "8080")][:],
  )
  let extra_cfg = @Config.ConfigProvider::from_entries(
    [("HOST", "override-host"), ("MODE", "prod")][:],
  )
  let host_key = @Config.Config::string("HOST")
  let port_key = @Config.Config::string("PORT")
  let mode_key = @Config.Config::string("MODE")

  let base_layer : @Layer.Layer[String] = @Layer.ConfigProviderLayer::layer(
    base_cfg,
  )
  // Default as_primary=false: base wins for HOST, extra supplies MODE
  let fallback_layer : @Layer.Layer[String] = @Layer.ConfigProviderLayer::layer_add(
    extra_cfg,
  ).provide(base_layer)
  let fb_ctx = fallback_layer.build_scoped(scope).value_option().unwrap()
  let fb_provider = fb_ctx.get(@Layer.config_provider_tag).unwrap()
  assert_eq(host_key.load(fb_provider), Ok("base-host"))
  assert_eq(port_key.load(fb_provider), Ok("8080"))
  assert_eq(mode_key.load(fb_provider), Ok("prod"))

  // as_primary=true: extra wins for HOST, base supplies PORT
  let primary_layer : @Layer.Layer[String] = @Layer.ConfigProviderLayer::layer_add(
    extra_cfg,
    as_primary=true,
  ).provide(base_layer)
  let pr_ctx = primary_layer.build_scoped(scope).value_option().unwrap()
  let pr_provider = pr_ctx.get(@Layer.config_provider_tag).unwrap()
  assert_eq(host_key.load(pr_provider), Ok("override-host"))
  assert_eq(port_key.load(pr_provider), Ok("8080"))
  assert_eq(mode_key.load(pr_provider), Ok("prod"))

  // LoggerLayer: replace vs merge_existing
  let (log1, sink1) = @Observe.Logger::in_memory()
  let (log2, sink2) = @Observe.Logger::in_memory()
  let l_replace : @Layer.Layer[String] = @Layer.LoggerLayer::layer(log2).provide(
    @Layer.LoggerLayer::layer(log1),
  )
  let ctx_rep = l_replace.build_scoped(scope).value_option().unwrap()
  ctx_rep.get(@Layer.logger_tag).unwrap().info("only-log2")
  assert_eq(sink1.len(), 0)
  assert_eq(sink2.len(), 1)

  let l_merged : @Layer.Layer[String] = @Layer.LoggerLayer::layer(
    log2,
    merge_existing=true,
  ).provide(@Layer.LoggerLayer::layer(log1))
  let ctx_merged = l_merged.build_scoped(scope).value_option().unwrap()
  ctx_merged.get(@Layer.logger_tag).unwrap().info("both-logs")
  assert_eq(sink1.len(), 1)
  assert_eq(sink2.len(), 2)

  // ErrorReporterLayer: replace vs merge_existing
  let (rep1, get1) = @Concurrent.ErrorReporter::in_memory()
  let (rep2, get2) = @Concurrent.ErrorReporter::in_memory()
  let er_replace : @Layer.Layer[String] = @Layer.ErrorReporterLayer::layer(rep2).provide(
    @Layer.ErrorReporterLayer::layer(rep1),
  )
  let ctx_er_rep = er_replace.build_scoped(scope).value_option().unwrap()
  ctx_er_rep.get(@Layer.error_reporter_tag).unwrap().report_message("err", "r1")
  assert_eq(get1().length(), 0)
  assert_eq(get2().length(), 1)

  let er_merged : @Layer.Layer[String] = @Layer.ErrorReporterLayer::layer(
    rep2,
    merge_existing=true,
  ).provide(@Layer.ErrorReporterLayer::layer(rep1))
  let ctx_er_merged = er_merged.build_scoped(scope).value_option().unwrap()
  ctx_er_merged
  .get(@Layer.error_reporter_tag)
  .unwrap()
  .report_message("err", "r2")
  assert_eq(get1().length(), 1)
  assert_eq(get2().length(), 2)

  ignore(scope.close(Succeeded, 5000))
}

///|
async test "Wave5 Layer: FiberRuntimeMetrics lifecycle recording, Env helpers, and layers" {
  let reg = @Observe.MetricRegistry::new()
  let metrics = @Layer.FiberRuntimeMetrics::make(reg)

  // Start 3 fibers
  metrics.record_fiber_start()
  metrics.record_fiber_start()
  metrics.record_fiber_start()
  assert_eq(metrics.fibers_started().value(), 3.0)
  assert_eq(metrics.fibers_active().value(), 3.0)

  // End 1 success, 1 failure, 1 interrupt
  let ok_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(1)
  let fail_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail(
    "boom",
  )
  let int_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::interrupt(
    UserRequested("stop"),
  )
  metrics.record_fiber_end(ok_exit)
  metrics.record_fiber_end(fail_exit)
  metrics.record_fiber_end(int_exit)

  assert_eq(metrics.fibers_started().value(), 3.0)
  assert_eq(metrics.fibers_active().value(), 0.0)
  assert_eq(metrics.fibers_succeeded().value(), 1.0)
  assert_eq(metrics.fibers_errored().value(), 1.0)
  assert_eq(metrics.fibers_interrupted().value(), 1.0)
  assert_eq(reg.snapshot().length(), 5)

  // Env enable/disable helpers
  let env0 = @Async.Env::live()
  assert_true(env0.get(@Layer.fiber_runtime_metrics_ref) is None)
  let env_on = @Layer.FiberRuntimeMetrics::enable_runtime_metrics(
    env0,
    registry=reg,
  )
  assert_true(env_on.get(@Layer.fiber_runtime_metrics_ref) is Some(_))
  let env_off = @Layer.FiberRuntimeMetrics::disable_runtime_metrics(env_on)
  assert_true(env_off.get(@Layer.fiber_runtime_metrics_ref) is None)

  // Layer enable/disable helpers
  let scope = @Async.AsyncScope::new()
  let on_layer : @Layer.Layer[String] = @Layer.FiberRuntimeMetrics::enable_runtime_metrics_layer(
    registry=reg,
  )
  let ctx_on = on_layer.build_scoped(scope).value_option().unwrap()
  match ctx_on.get(@Layer.fiber_runtime_metrics_tag) {
    Some(Some(m)) => {
      m.record_fiber_start()
      assert_eq(m.fibers_started().value(), 4.0)
      assert_eq(m.fibers_active().value(), 1.0)
    }
    _ => fail("expected Some(FiberRuntimeMetrics)")
  }

  let off_layer : @Layer.Layer[String] = @Layer.FiberRuntimeMetrics::disable_runtime_metrics_layer()
  let ctx_off = off_layer.build_scoped(scope).value_option().unwrap()
  match ctx_off.get(@Layer.fiber_runtime_metrics_tag) {
    Some(None) => ()
    _ => fail("expected Some(None) from disable_runtime_metrics_layer")
  }
  ignore(scope.close(Succeeded, 5000))
}
