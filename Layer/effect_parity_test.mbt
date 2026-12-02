///|
test "Context effect parity: get_option and add_or_omit" {
  let tag_a : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("a")
  let tag_b : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("b")

  let ctx = @Layer.Context::empty()
    .add_or_omit(tag_a, Some(10))
    .add_or_omit(tag_b, None)
  assert_eq(ctx.get_option(tag_a), Some(10))
  assert_eq(ctx.get_option(tag_b), None)
  assert_eq(ctx.size(), 1)

  let ctx2 = ctx.add_or_omit(tag_a, None).add_or_omit(tag_b, Some("ok"))
  assert_eq(ctx2.get_option(tag_a), None)
  assert_eq(ctx2.get_option(tag_b), Some("ok"))
  assert_eq(ctx2.size(), 1)
  assert_true(tag_a.is_slot_empty())
  assert_true(tag_b.is_slot_empty())
}

///|
async test "Layer constructors: succeed_context, sync_context, effect_context, effect_discard, suspend, flat_map, from_build, mock, update_service" {
  let cfg_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("cfg")
  let db_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("db")
  let extra_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("extra")
  let events : Array[String] = []

  // succeed_context & sync_context
  let ctx_layer : @Layer.Layer[String] = @Layer.Layer::succeed_context(
    @Layer.Context::make(cfg_tag, "base"),
  )
  let sync_calls : Ref[Int32] = { val: 0, }
  let sync_ctx_layer : @Layer.Layer[String] = @Layer.Layer::sync_context(() => {
    sync_calls.val = sync_calls.val + 1
    @Layer.Context::make(extra_tag, sync_calls.val * 10)
  })
  assert_eq(sync_calls.val, 0)

  // effect_discard runs side effects and registers scoped finalizers without adding services
  let init_layer : @Layer.Layer[String] = @Layer.Layer::effect_discard((
    ctx,
    scope,
  ) => {
    let cfg = ctx.get_option(cfg_tag).unwrap_or("none")
    events.push("init:\{cfg}")
    ignore(
      scope.add_finalizer("init", _ => {
        events.push("close:init")
        Ok(())
      }),
    )
    @Concurrent.Outcome::Success(42)
  })

  // effect_context alias builds arbitrary Context
  let ef_ctx_layer : @Layer.Layer[String] = @Layer.Layer::effect_context((
    ctx,
    _scope,
  ) => {
    let cfg = ctx.get_option(cfg_tag).unwrap_or("missing")
    @Concurrent.Outcome::Success(@Layer.Context::make(db_tag, "db(\{cfg})"))
  })

  // suspend defers inner layer creation until build
  let suspended_called : Ref[Int32] = { val: 0, }
  let susp_layer : @Layer.Layer[String] = @Layer.Layer::suspend(() => {
    suspended_called.val = suspended_called.val + 1
    ef_ctx_layer
  })
  assert_eq(suspended_called.val, 0)

  // update_service transforms incoming service before building dependent layer
  let updated_db = susp_layer.update_service(cfg_tag, s => s + "-prod")

  // flat_map derives downstream layer from upstream Context
  let derived = updated_db.flat_map(ctx => {
    let db = ctx.get_option(db_tag).unwrap_or("?")
    @Layer.Layer::succeed(db_tag, db + "+ready")
  })

  let combined = derived
    .provide_merge(init_layer)
    .provide_merge(ctx_layer)
    .merge(sync_ctx_layer)

  let (out, _cause) : (
    @Concurrent.Outcome[(String, String, Int32), String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(combined, ctx => {
    @Concurrent.Outcome::Success(
      (
        ctx.get_option(cfg_tag).unwrap_or(""),
        ctx.get_option(db_tag).unwrap_or(""),
        ctx.get_option(extra_tag).unwrap_or(0),
      ),
    )
  })

  assert_eq(
    out,
    @Concurrent.Outcome::Success(("base", "db(base-prod)+ready", 10)),
  )
  assert_eq(sync_calls.val, 1)
  assert_eq(suspended_called.val, 1)
  assert_eq(events, ["init:base", "close:init"])

  // from_build (unmemoized) vs from_build_memo (memoized)
  let raw_calls : Ref[Int32] = { val: 0, }
  let memo_calls : Ref[Int32] = { val: 0, }
  let raw_layer : @Layer.Layer[String] = @Layer.Layer::from_build((_in, _s, _m) => {
    raw_calls.val = raw_calls.val + 1
    @Concurrent.Exit::succeed(@Layer.Context::make(extra_tag, raw_calls.val))
  })
  let memo_layer : @Layer.Layer[String] = @Layer.Layer::from_build_memo((
    _in,
    _s,
    _m,
  ) => {
    memo_calls.val = memo_calls.val + 1
    @Concurrent.Exit::succeed(@Layer.Context::make(extra_tag, memo_calls.val))
  })
  let _ : (@Concurrent.Outcome[Unit, String], @Concurrent.Cause[String]) = @Layer.with_layer(
    raw_layer.merge(raw_layer),
    _ => @Concurrent.Outcome::Success(()),
  )
  let _ : (@Concurrent.Outcome[Unit, String], @Concurrent.Cause[String]) = @Layer.with_layer(
    memo_layer.merge(memo_layer),
    _ => @Concurrent.Outcome::Success(()),
  )
  assert_eq(raw_calls.val, 2)
  assert_eq(memo_calls.val, 1)

  // Layer::mock supplies stub service
  let mock_layer : @Layer.Layer[String] = @Layer.Layer::mock(
    db_tag, "mock://sqlite",
  )
  let (mock_out, _) : (
    @Concurrent.Outcome[String?, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(mock_layer, ctx => {
    @Concurrent.Outcome::Success(ctx.get_option(db_tag))
  })
  assert_eq(mock_out, @Concurrent.Outcome::Success(Some("mock://sqlite")))
}

///|
async test "MemoMap::fork, build, build_with_scope, and build_with_memo_map" {
  let shared_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("shared")
  let child_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("child")
  let shared_builds : Ref[Int32] = { val: 0, }
  let child_builds : Ref[Int32] = { val: 0, }

  let shared_layer : @Layer.Layer[String] = @Layer.Layer::sync(shared_tag, () => {
    shared_builds.val = shared_builds.val + 1
    shared_builds.val
  })
  let child_layer : @Layer.Layer[String] = @Layer.Layer::sync(child_tag, () => {
    child_builds.val = child_builds.val + 1
    child_builds.val
  })

  let scope = @Async.AsyncScope::new()
  let parent_memo = @Layer.MemoMap::make()

  // Build shared_layer into parent_memo via build_with_memo_map
  let r1 = shared_layer.build_with_memo_map(parent_memo, scope)
  assert_true(r1.is_success())
  assert_eq(shared_builds.val, 1)
  assert_eq(parent_memo.size(), 1)

  // Fork child memo: reuses parent's shared_layer, isolates child_layer
  let child_memo = parent_memo.fork()
  let r2 = shared_layer.build_with_memo_map(child_memo, scope)
  assert_true(r2.is_success())
  assert_eq(shared_builds.val, 1)
  assert_eq(child_memo.size(), 0)

  let r3 = child_layer.build_with_memo_map(child_memo, scope)
  assert_true(r3.is_success())
  assert_eq(child_builds.val, 1)
  assert_eq(child_memo.size(), 1)
  assert_eq(parent_memo.size(), 1)

  // Parent does NOT see child_memo's entry so building child_layer on parent builds fresh
  let r4 = child_layer.build_with_memo_map(parent_memo, scope)
  assert_true(r4.is_success())
  assert_eq(child_builds.val, 2)

  // build and build_with_scope aliases work identically
  let r5 = shared_layer.build(scope, memo=parent_memo)
  let r6 = shared_layer.build_with_scope(scope, memo=parent_memo)
  assert_true(r5.is_success())
  assert_true(r6.is_success())
  assert_eq(shared_builds.val, 1)

  ignore(scope.close_sequential(Succeeded, 5000))
}

///|
async test "Layer error recovery: catch_all, catch_cause, tap_cause, and or_die" {
  let svc_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("svc")
  let log : Array[String] = []

  // 1. catch_all recovers typed error AND closes partially acquired primary resources first
  let acquired_dep : @Layer.Layer[String] = @Layer.Layer::scoped(
    svc_tag,
    _ => {
      log.push("acquire:primary-dep")
      @Concurrent.Outcome::Success("dep")
    },
    (_, _) => {
      log.push("release:primary-dep")
      Ok(())
    },
  )
  let failing_primary : @Layer.Layer[String] = @Layer.Layer::fail("db-down").provide(
    acquired_dep,
  )
  let tapped_causes : Array[String] = []
  let recovered : @Layer.Layer[Int32] = failing_primary
    .tap_cause(c => tapped_causes.push(c.first_failure().unwrap_or("none")))
    .catch_all(err => {
      log.push("fallback:\{err}")
      @Layer.Layer::succeed(svc_tag, "recovered-from-\{err}")
    })

  let (rec_out, _) : (
    @Concurrent.Outcome[String?, Int32],
    @Concurrent.Cause[Int32],
  ) = @Layer.with_layer(recovered, ctx => {
    @Concurrent.Outcome::Success(ctx.get_option(svc_tag))
  })
  assert_eq(
    rec_out,
    @Concurrent.Outcome::Success(Some("recovered-from-db-down")),
  )
  assert_eq(tapped_causes, ["db-down"])
  // Partial primary resource MUST be released BEFORE fallback runs
  assert_eq(log, [
    "acquire:primary-dep", "release:primary-dep", "fallback:db-down",
  ])

  // 2. catch_all does NOT catch Defects
  let defect_layer : @Layer.Layer[String] = @Layer.Layer::fail_cause(
    @Concurrent.Cause::die_message("boom"),
  )
  let uncaught : @Layer.Layer[Int32] = defect_layer.catch_all(_ => {
    @Layer.Layer::succeed(svc_tag, "should-not-run")
  })
  let (uncaught_out, uncaught_cause) : (
    @Concurrent.Outcome[String?, Int32],
    @Concurrent.Cause[Int32],
  ) = @Layer.with_layer(uncaught, ctx => {
    @Concurrent.Outcome::Success(ctx.get_option(svc_tag))
  })
  assert_true(uncaught_out.is_defect())
  assert_true(uncaught_cause.has_dies())

  // 3. catch_cause recovers Defects and Cause::interrupt (when not externally cancelled)
  let saw_defect : Ref[Bool] = { val: false, }
  let caught_defect : @Layer.Layer[Int32] = defect_layer.catch_cause(cause => {
    saw_defect.val = cause.has_dies()
    @Layer.Layer::succeed(svc_tag, "recovered-defect")
  })
  let (cd_out, _) : (
    @Concurrent.Outcome[String?, Int32],
    @Concurrent.Cause[Int32],
  ) = @Layer.with_layer(caught_defect, ctx => {
    @Concurrent.Outcome::Success(ctx.get_option(svc_tag))
  })
  assert_true(saw_defect.val)
  assert_eq(cd_out, @Concurrent.Outcome::Success(Some("recovered-defect")))

  // 4. or_die converts typed Fail into Die defect
  let died : @Layer.Layer[Unit] = @Layer.Layer::fail("fatal-config").or_die()
  let (die_out, die_cause) : (
    @Concurrent.Outcome[Unit, Unit],
    @Concurrent.Cause[Unit],
  ) = @Layer.with_layer(died, _ => @Concurrent.Outcome::Success(()))
  assert_true(die_out.is_defect())
  assert_false(die_cause.has_fails())
  assert_true(die_cause.has_dies())
  assert_eq(die_cause.all_defects()[0].message, "fatal-config")
}

///|
async test "LayerMap::from_record and LayerRef::make parity" {
  let tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("tenant")
  let closed : Array[String] = []
  let make_tenant = (name : String) => {
    @Layer.Layer::scoped(
      tag,
      _ => @Concurrent.Outcome::Success("svc:\{name}"),
      (v, _) => {
        closed.push(v)
        Ok(())
      },
    )
  }
  let record : Map[String, @Layer.Layer[String]] = Map([
    ("alpha", make_tenant("alpha")),
    ("beta", make_tenant("beta")),
  ])
  let lmap = @Layer.LayerMap::from_record(record)
  // Mutating caller map after construction must not affect LayerMap snapshot
  record["gamma"] = make_tenant("gamma")

  let scope = @Async.AsyncScope::new()
  match lmap.get_scoped(scope, "alpha") {
    @Concurrent.Outcome::Success(ctx) =>
      assert_eq(ctx.get_option(tag), Some("svc:alpha"))
    _ => abort("expected alpha success")
  }
  // Missing key without on_missing returns Defect
  let miss = lmap.get_scoped(scope, "gamma")
  assert_true(miss.is_defect())
  ignore(scope.close_sequential(Succeeded, 5000))
  assert_eq(closed, ["svc:alpha"])

  // LayerMap::from_record with on_missing fallback
  let lmap_fb : @Layer.LayerMap[String, String] = @Layer.LayerMap::from_record(
    Map([("a", @Layer.Layer::succeed(tag, "A"))]),
    on_missing=k => @Layer.Layer::succeed(tag, "fallback:\{k}"),
  )
  let scope2 = @Async.AsyncScope::new()
  match lmap_fb.get_scoped(scope2, "missing-k") {
    @Concurrent.Outcome::Success(ctx) =>
      assert_eq(ctx.get_option(tag), Some("fallback:missing-k"))
    _ => abort("expected fallback success")
  }
  ignore(scope2.close_sequential(Succeeded, 5000))

  // LayerRef::make alias hot-swaps cleanly and closes old generation
  let ref_closed : Array[String] = []
  let ref_scope = @Async.AsyncScope::new()
  let lref : @Layer.LayerRef[String, String] = match
    @Layer.LayerRef::make(
      ref_scope,
      tag,
      @Layer.Layer::scoped(tag, _ => @Concurrent.Outcome::Success("v1"), (v, _) => {
        ref_closed.push(v)
        Ok(())
      }),
    ) {
    @Concurrent.Outcome::Success(r) => r
    _ => abort("expected LayerRef::make success")
  }
  assert_eq(lref.get(ref_scope), @Concurrent.Outcome::Success("v1"))
  assert_eq(
    lref.swap_layer(
      @Layer.Layer::scoped(tag, _ => @Concurrent.Outcome::Success("v2"), (v, _) => {
        ref_closed.push(v)
        Ok(())
      }),
    ),
    @Concurrent.Outcome::Success("v2"),
  )
  assert_eq(lref.get(ref_scope), @Concurrent.Outcome::Success("v2"))
  assert_eq(ref_closed, ["v1"])
  ignore(ref_scope.close_sequential(Succeeded, 5000))
  assert_eq(ref_closed, ["v1", "v2"])
}

///|
async test "Layer diamond memoization, fresh bypass, failure propagation, and reverse-order finalizers on close & cancellation" {
  let root_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("root")
  let left_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("left")
  let right_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("right")
  let top_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("top")

  // 1. Diamond memoization vs fresh bypass
  let root_count : Ref[Int32] = { val: 0, }
  let root_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    root_tag,
    _ => {
      @async.pause()
      root_count.val = root_count.val + 1
      @Concurrent.Outcome::Success(root_count.val)
    },
    (_, _) => Ok(()),
  )
  let left : @Layer.Layer[String] = @Layer.Layer::effect(left_tag, ctx => {
    @Concurrent.Outcome::Success(ctx.get_option(root_tag).unwrap_or(-1))
  })
  let right : @Layer.Layer[String] = @Layer.Layer::effect(right_tag, ctx => {
    @Concurrent.Outcome::Success(ctx.get_option(root_tag).unwrap_or(-1))
  })

  let diamond = left.provide(root_layer).merge(right.provide(root_layer))
  let (d_out, _) : (
    @Concurrent.Outcome[(Int32, Int32), String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(diamond, ctx => {
    @Concurrent.Outcome::Success(
      (
        ctx.get_option(left_tag).unwrap_or(0),
        ctx.get_option(right_tag).unwrap_or(0),
      ),
    )
  })
  assert_eq(root_count.val, 1)
  assert_eq(d_out, @Concurrent.Outcome::Success((1, 1)))

  // Fresh bypass builds root twice (distinct IDs 2 and 3)
  let fresh_diamond = left
    .provide(root_layer.fresh())
    .merge(right.provide(root_layer.fresh()))
  let (fd_out, _) : (
    @Concurrent.Outcome[(Int32, Int32), String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(fresh_diamond, ctx => {
    @Concurrent.Outcome::Success(
      (
        ctx.get_option(left_tag).unwrap_or(0),
        ctx.get_option(right_tag).unwrap_or(0),
      ),
    )
  })
  assert_eq(root_count.val, 3)
  match fd_out {
    @Concurrent.Outcome::Success((l, r)) => assert_true(l != r)
    _ => abort("expected fresh diamond success")
  }

  // 2. Failure propagation short-circuits downstream and releases acquired upstream finalizers in LIFO order
  let fail_log : Array[String] = []
  let step1 : @Layer.Layer[String] = @Layer.Layer::scoped(
    root_tag,
    _ => {
      fail_log.push("acq:1")
      @Concurrent.Outcome::Success(1)
    },
    (_, _) => {
      fail_log.push("rel:1")
      Ok(())
    },
  )
  let step2 : @Layer.Layer[String] = @Layer.Layer::scoped(
    left_tag,
    _ => {
      fail_log.push("acq:2")
      @Concurrent.Outcome::Success(2)
    },
    (_, _) => {
      fail_log.push("rel:2")
      Ok(())
    },
  ).provide_merge(step1)
  let step3_fail : @Layer.Layer[String] = @Layer.Layer::effect(right_tag, _ => {
    fail_log.push("fail:3")
    @Concurrent.Outcome::Failure("step3-boom")
  }).provide_merge(step2)
  let step4_never : @Layer.Layer[String] = @Layer.Layer::effect(top_tag, _ => {
    fail_log.push("acq:4-should-not-run")
    @Concurrent.Outcome::Success(4)
  }).provide(step3_fail)

  let (prop_out, prop_cause) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(step4_never, _ => @Concurrent.Outcome::Success(()))
  assert_true(prop_out.is_failure())
  assert_eq(prop_cause.first_failure(), Some("step3-boom"))
  assert_eq(fail_log, ["acq:1", "acq:2", "fail:3", "rel:2", "rel:1"])

  // 3. Reverse-order finalizer execution on scope close AND on external cancellation (Layer::launch)
  let cancel_log : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let layer_a : @Layer.Layer[String] = @Layer.Layer::scoped(
    root_tag,
    _ => {
      cancel_log.push("acq:A")
      @Concurrent.Outcome::Success(1)
    },
    (_, exit_status) => {
      assert_true(exit_status is Interrupted(_))
      cancel_log.push("rel:A")
      Ok(())
    },
  )
  let layer_b : @Layer.Layer[String] = @Layer.Layer::scoped(
    left_tag,
    _ => {
      cancel_log.push("acq:B")
      @Concurrent.Outcome::Success(2)
    },
    (_, exit_status) => {
      assert_true(exit_status is Interrupted(_))
      cancel_log.push("rel:B")
      Ok(())
    },
  ).provide_merge(layer_a)
  let layer_c : @Layer.Layer[String] = @Layer.Layer::scoped(
    top_tag,
    _ => {
      cancel_log.push("acq:C")
      ignore(started.succeed(()))
      @Concurrent.Outcome::Success(3)
    },
    (_, exit_status) => {
      assert_true(exit_status is Interrupted(_))
      cancel_log.push("rel:C")
      Ok(())
    },
  ).provide_merge(layer_b)

  let launch_exit : Ref[@Concurrent.Exit[Unit, String]?] = { val: None, }
  @async.with_task_group(group => {
    let task = group.spawn(() => launch_exit.val = Some(layer_c.launch()))
    let _ = started.wait()
    @async.pause()
    @async.pause()
    task.cancel()
    let _ = Some(task.wait()) catch { _ => None }
  })
  assert_eq(cancel_log, ["acq:A", "acq:B", "acq:C", "rel:C", "rel:B", "rel:A"])
  match launch_exit.val {
    Some(ExitFailure(cause)) => assert_true(cause.has_interrupt())
    _ => abort("expected interrupted launch exit")
  }
}
