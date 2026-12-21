///|
async test "Effect v4 MemoMap: cross-scope ref counting keeps shared layer alive until last scope closes" {
  let tag : @Layer.ServiceTag[Ref[Bool]] = @Layer.ServiceTag::new("shared-res")
  let acquire_count : Ref[Int32] = { val: 0, }
  let release_count : Ref[Int32] = { val: 0, }
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ctx => {
      acquire_count.val = acquire_count.val + 1
      @Concurrent.Outcome::Success({ val: true, })
    },
    (live, _exit) => {
      live.val = false
      release_count.val = release_count.val + 1
      Ok(())
    },
  )

  let memo = @Layer.MemoMap::new()
  let scope1 = @Async.AsyncScope::new()
  let scope2 = @Async.AsyncScope::new()

  let r1 = layer.build_with_memo_map(memo, scope1)
  let r2 = layer.build_with_memo_map(memo, scope2)
  assert_eq(acquire_count.val, 1)
  assert_eq(release_count.val, 0)

  let live = match (r1, r2) {
    (ExitSuccess(c1), ExitSuccess(c2)) => {
      let v1 = c1.get(tag).unwrap()
      let v2 = c2.get(tag).unwrap()
      assert_true(physical_equal(v1, v2))
      v1
    }
    _ => fail("expected both builds to succeed")
  }
  assert_true(live.val)

  // Closing scope1 must NOT destroy the shared service while scope2 is still open!
  ignore(scope1.close_sequential(Succeeded, 5000))
  assert_true(live.val)
  assert_eq(release_count.val, 0)

  // Closing scope2 drops ref-count to 0 and releases the shared service once
  ignore(scope2.close_sequential(Succeeded, 5000))
  assert_false(live.val)
  assert_eq(release_count.val, 1)
  assert_eq(memo.size(), 0)
}

///|
async test "Effect v4 MemoMap: memoizes layer across builds and releases in topological order" {
  let events : Array[String] = []
  let tag1 : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("l1")
  let tag2 : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("l2")
  let layer1 : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag1,
    _ctx => {
      events.push("acquire1")
      @Concurrent.Outcome::Success("one")
    },
    (_v, _e) => {
      events.push("release1")
      Ok(())
    },
  )
  let layer2 : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag2,
    _ctx => {
      events.push("acquire2")
      @Concurrent.Outcome::Success("two")
    },
    (_v, _e) => {
      events.push("release2")
      Ok(())
    },
  ).provide(layer1)

  let memo = @Layer.MemoMap::new()
  let scope1 = @Async.AsyncScope::new()
  let scope2 = @Async.AsyncScope::new()

  assert_true(layer1.build_with_memo_map(memo, scope1).is_success())
  assert_true(layer2.build_with_memo_map(memo, scope2).is_success())
  ignore(scope2.close_sequential(Succeeded, 5000))
  assert_true(layer2.build_with_memo_map(memo, scope1).is_success())
  ignore(scope1.close_sequential(Succeeded, 5000))

  assert_eq(events, [
    "acquire1", "acquire2", "release2", "acquire2", "release2", "release1",
  ])
}

///|
async test "Effect v4 MemoMap: evicts Fail and Die exits so retrying build_with_memo_map succeeds" {
  let tag : @Layer.ServiceTag[Ref[Bool]] = @Layer.ServiceTag::new("flaky-res")
  let attempts : Ref[Int32] = { val: 0, }
  let layer : @Layer.Layer[String] = @Layer.Layer::from_context((_ctx, scope) => {
    attempts.val = attempts.val + 1
    if attempts.val == 1 {
      @Concurrent.Outcome::Failure("transient")
    } else if attempts.val == 2 {
      @Concurrent.Outcome::Defect({
        message: "transient-die",
        location: "test",
      })
    } else {
      let live : Ref[Bool] = { val: true, }
      ignore(
        scope.add_finalizer("flaky-res", _ => {
          live.val = false
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success(@Layer.Context::make(tag, live))
    }
  })

  let memo = @Layer.MemoMap::new()
  let owner = @Async.AsyncScope::new()

  let r1 = layer.build_with_memo_map(memo, owner)
  assert_true(r1.is_failure())
  assert_eq(memo.size(), 0)

  let r2 = layer.build_with_memo_map(memo, owner)
  assert_true(r2.is_failure())
  assert_eq(memo.size(), 0)

  let r3 = layer.build_with_memo_map(memo, owner)
  let live = match r3 {
    ExitSuccess(ctx) => ctx.get(tag).unwrap()
    ExitFailure(_) => fail("expected third attempt to succeed")
  }
  assert_eq(attempts.val, 3)
  assert_true(live.val)
  ignore(owner.close_sequential(Succeeded, 5000))
  assert_false(live.val)
}

///|
async test "Effect v4 MemoMap: suspend memoizes across sibling scopes and closed-scope reuse does not leak" {
  let events : Array[String] = []
  let evaluated : Ref[Int32] = { val: 0, }
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("susp")
  let layer : @Layer.Layer[String] = @Layer.Layer::suspend(() => {
    evaluated.val = evaluated.val + 1
    @Layer.Layer::scoped(
      tag,
      _ctx => {
        events.push("acquire")
        @Concurrent.Outcome::Success(1)
      },
      (_v, _e) => {
        events.push("release")
        Ok(())
      },
    )
  })

  let memo = @Layer.MemoMap::new()
  let scope1 = @Async.AsyncScope::new()
  let scope2 = @Async.AsyncScope::new()
  let closed_scope = @Async.AsyncScope::new()
  ignore(closed_scope.close_sequential(Succeeded, 5000))

  assert_true(layer.build_with_memo_map(memo, scope1).is_success())
  assert_true(layer.build_with_memo_map(memo, scope2).is_success())
  // Reusing into an already-closed scope runs release immediately without leaking ref-count
  assert_true(layer.build_with_memo_map(memo, closed_scope).is_success())

  ignore(scope2.close_sequential(Succeeded, 5000))
  assert_eq(evaluated.val, 1)
  assert_eq(events, ["acquire"])

  ignore(scope1.close_sequential(Succeeded, 5000))
  assert_eq(events, ["acquire", "release"])
}

///|
async test "Effect v4 Layer: or_else and retry use memo.fork() so parent memoized deps are reused" {
  let dep_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("dep")
  let svc_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("svc")
  let dep_builds : Ref[Int32] = { val: 0, }
  let dep : @Layer.Layer[String] = @Layer.Layer::sync(dep_tag, () => {
    dep_builds.val = dep_builds.val + 1
    dep_builds.val
  })

  // 1. or_else reuses already-memoized dep from outer MemoMap
  let memo = @Layer.MemoMap::new()
  let scope = @Async.AsyncScope::new()
  assert_true(dep.build_with_memo_map(memo, scope).is_success())
  assert_eq(dep_builds.val, 1)

  let primary : @Layer.Layer[String] = @Layer.Layer::from_async(svc_tag, ctx => {
    @Concurrent.Outcome::Failure("fail-\{ctx.get(dep_tag).unwrap_or(0)}")
  }).provide(dep)
  let fallback : @Layer.Layer[String] = @Layer.Layer::from_async(svc_tag, ctx => {
    @Concurrent.Outcome::Success(ctx.get(dep_tag).unwrap_or(0) * 10)
  }).provide(dep)
  let res_or_else = primary
    .or_else(() => fallback)
    .build_with_memo_map(memo, scope)
  match res_or_else {
    ExitSuccess(ctx) => assert_eq(ctx.get(svc_tag), Some(10))
    ExitFailure(_) => fail("expected or_else to succeed")
  }
  assert_eq(dep_builds.val, 1)

  // 2. retry reuses already-memoized dep across attempts instead of rebuilding dep
  let svc_attempts : Ref[Int32] = { val: 0, }
  let flaky : @Layer.Layer[String] = @Layer.Layer::from_async(svc_tag, ctx => {
    svc_attempts.val = svc_attempts.val + 1
    if svc_attempts.val < 3 {
      @Concurrent.Outcome::Failure("retry-me")
    } else {
      @Concurrent.Outcome::Success(ctx.get(dep_tag).unwrap_or(0) + 100)
    }
  }).provide(dep)
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clk = @Async.AsyncClock::from_test_clock(tc)
  let res_retry = flaky
    .retry(@Schedule.StepSchedule::recurs(3), clock=clk)
    .build_with_memo_map(memo, scope)
  match res_retry {
    ExitSuccess(ctx) => assert_eq(ctx.get(svc_tag), Some(101))
    ExitFailure(_) => fail("expected retry to succeed")
  }
  assert_eq(svc_attempts.val, 3)
  assert_eq(dep_builds.val, 1)

  ignore(scope.close_sequential(Succeeded, 5000))
}

///|
async test "Effect v4 Layer: build_scoped and merge_all clean up partially acquired sibling resources on failure" {
  let released : Array[String] = []
  let tag_a : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("sib-a")
  let tag_b : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("sib-b")

  let ok_sibling : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag_a,
    _ctx => @Concurrent.Outcome::Success("a-ok"),
    (_v, _exit) => {
      released.push("sib-a")
      Ok(())
    },
  )
  let bad_sibling : @Layer.Layer[String] = @Layer.Layer::from_async(tag_b, _ctx => {
    @async.pause()
    @Concurrent.Outcome::Failure("sib-b-boom")
  })

  // Caller scope stays OPEN after build_scoped fails, yet ok_sibling MUST already be released!
  let caller_scope = @Async.AsyncScope::new()
  let merged = @Layer.Layer::merge_all([ok_sibling, bad_sibling][:])
  let res = merged.build_scoped(caller_scope)
  assert_true(res.is_failure())
  assert_false(caller_scope.is_closed())
  assert_eq(released, ["sib-a"])

  // Also verify fresh() unmemoized merge_all cleans up immediately on failure
  let res_fresh = merged.fresh().build_scoped(caller_scope)
  assert_true(res_fresh.is_failure())
  assert_eq(released, ["sib-a", "sib-a"])
  ignore(caller_scope.close_sequential(Succeeded, 5000))
}

///|
async test "Effect v4 ManagedRuntime: dispose is reentrant-safe when a layer finalizer calls dispose" {
  let events : Array[String] = []
  let rt_ref : Ref[@Layer.ManagedRuntime[String]?] = { val: None, }
  let tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("reentrant")
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ctx => {
      events.push("acquire")
      @Concurrent.Outcome::Success("live")
    },
    (_v, _exit) => {
      events.push("finalizer-start")
      if rt_ref.val is Some(rt) {
        ignore(rt.dispose())
      }
      events.push("finalizer-end")
      Ok(())
    },
  )

  let rt = match @Layer.ManagedRuntime::make(layer) {
    ExitSuccess(r) => r
    ExitFailure(_) => fail("expected ManagedRuntime::make to succeed")
  }
  rt_ref.val = Some(rt)
  // Lazy build: acquire the layer before disposing it.
  assert_true(rt.build() is ExitSuccess(_))

  // Calling dispose() must NOT deadlock when the finalizer reentrantly calls rt.dispose()!
  let cfs = rt.dispose()
  assert_true(cfs.is_empty())
  assert_true(rt.is_disposed())
  assert_eq(events, ["acquire", "finalizer-start", "finalizer-end"])
}

///|
async test "Effect v4 ManagedRuntime: dispose interrupts and awaits in-flight fibers before closing layers" {
  let events : Array[String] = []
  let pool_open : Ref[Bool] = { val: false, }
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let tag : @Layer.ServiceTag[Ref[Bool]] = @Layer.ServiceTag::new("db-pool")

  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ctx => {
      pool_open.val = true
      @Concurrent.Outcome::Success(pool_open)
    },
    (open_ref, _exit) => {
      open_ref.val = false
      events.push("layer-closed")
      Ok(())
    },
  )

  let rt = match @Layer.ManagedRuntime::make(layer) {
    ExitSuccess(r) => r
    ExitFailure(_) => fail("expected ManagedRuntime::make to succeed")
  }

  @async.with_task_group(group => {
    let fiber : @Async.Fiber[Unit, String] = match
      rt.fork_task(group, (ctx, _env) => {
        @Async.Task::make(async fn() -> @Concurrent.Exit[Unit, String] {
          let db = ctx.get(tag).unwrap()
          ignore(started.succeed(()))
          let hold : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
          let _ = @async.handle_cancellation(() => hold.wait()) catch {
            _ => None
          }
          // Protected request cleanup runs AFTER interruption while layer is STILL OPEN!
          let _ = @async.protect_from_cancel(() => {
            ignore(gate.wait())
            events.push("fiber-cleanup:pool_open=\{db.val}")
          }) catch {
            _ => ()
          }
          @Concurrent.Exit::interrupt(UserRequested("disposed"))
        })
      }) {
      Ok(f) => f
      Err(e) => fail("fork_task failed: \{e}")
    }
    ignore(started.wait())
    let dispose_task = group.spawn(() => rt.dispose())
    @async.pause()
    // Layer must NOT close until the in-flight fiber finishes its cleanup!
    assert_true(pool_open.val)
    ignore(gate.succeed(()))
    ignore(dispose_task.wait())
    assert_true(fiber.is_done())
  })

  assert_false(pool_open.val)
  assert_eq(events, ["fiber-cleanup:pool_open=true", "layer-closed"])
}

///|
async test "Effect v4 LayerMap: get_option does not build missing entries and borrows existing entries" {
  let acquired : Array[String] = []
  let tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("item")
  let lmap : @Layer.LayerMap[String, String] = @Layer.LayerMap::make(key => {
    @Layer.Layer::sync(tag, () => {
      acquired.push(key)
      "val:" + key
    })
  })

  let probe_scope = @Async.AsyncScope::new()
  let missing = lmap.get_option(probe_scope, "k1")
  assert_true(missing is Success(None))
  assert_eq(acquired, [])
  ignore(probe_scope.close_sequential(Succeeded, 5000))

  let owner_scope = @Async.AsyncScope::new()
  let borrower_scope = @Async.AsyncScope::new()
  assert_true(lmap.get_scoped(owner_scope, "k1").is_success())
  match lmap.get_option(borrower_scope, "k1") {
    Success(Some(ctx)) => assert_eq(ctx.get(tag), Some("val:k1"))
    _ => fail("expected Some(ctx) from get_option on active key")
  }
  assert_eq(acquired, ["k1"])
  assert_eq(lmap.ref_count("k1"), 2)

  ignore(owner_scope.close_sequential(Succeeded, 5000))
  ignore(borrower_scope.close_sequential(Succeeded, 5000))
}

///|
async test "Effect v4 LayerMap: preload skips zero-TTL keys, preloads non-zero TTL keys, and propagates failure" {
  let acquired : Array[String] = []
  let released : Array[String] = []
  let tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("entry")
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clk = @Async.AsyncClock::from_test_clock(tc)

  let make_entry_layer = (key : String) => {
    @Layer.Layer::scoped(
      tag,
      _ctx => {
        acquired.push(key)
        @Concurrent.Outcome::Success(key)
      },
      (k, _e) => {
        released.push(k)
        Ok(())
      },
    )
  }

  // Default 0ms TTL: preload builds nothing
  let no_ttl : @Layer.LayerMap[String, String] = @Layer.LayerMap::make(
    make_entry_layer,
    clock=clk,
  )
  assert_true(no_ttl.preload(["a", "b"][:]).is_success())
  assert_eq(acquired, [])

  // Dynamic per-key idle_ttl_fn: preload builds only positive-TTL keys
  let dyn_map : @Layer.LayerMap[String, String] = @Layer.LayerMap::make(
    make_entry_layer,
    idle_ttl_fn=k => {
      if k == "zero" {
        @Concurrent.Duration::zero()
      } else if k == "short" {
        @Concurrent.Duration::millis(500L)
      } else {
        @Concurrent.Duration::millis(2000L)
      }
    },
    clock=clk,
  )
  assert_true(dyn_map.preload(["zero", "short", "long"][:]).is_success())
  assert_eq(acquired, ["short", "long"])
  assert_eq(released, [])

  ignore(tc.adjust(500L))
  assert_eq(dyn_map.evict_expired(), 1)
  assert_eq(released, ["short"])

  ignore(tc.adjust(1500L))
  assert_eq(dyn_map.evict_expired(), 1)
  assert_eq(released, ["short", "long"])

  // Preload fails when a positive-TTL key fails to build
  let broken_map : @Layer.LayerMap[String, String] = @Layer.LayerMap::make(
    key => @Layer.Layer::fail("bad:" + key),
    idle_ttl=@Concurrent.Duration::seconds(1L),
    clock=clk,
  )
  let pre_res = broken_map.preload(["broken"][:])
  assert_eq(pre_res.primary_error(), Some("bad:broken"))
}

///|
async test "Effect v4 LayerRef: lazy acquire, get_option, idle TTL retention, invalidate, and owner_scope teardown" {
  let acquired : Array[Int32] = []
  let released : Array[Int32] = []
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("rc-svc")
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clk = @Async.AsyncClock::from_test_clock(tc)

  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ctx => {
      let id = acquired.length() + 1
      acquired.push(id)
      @Concurrent.Outcome::Success(id)
    },
    (id, _exit) => {
      released.push(id)
      Ok(())
    },
  )

  let owner = @Async.AsyncScope::new()
  let lref = match
    @Layer.LayerRef::from_layer(
      owner,
      tag,
      layer,
      idle_ttl=@Concurrent.Duration::millis(1000L),
      clock=clk,
    ) {
    Success(r) => r
    _ => fail("expected lazy LayerRef creation to succeed")
  }
  // Lazy: nothing acquired yet; get_option returns None without building
  assert_false(lref.is_acquired())
  assert_eq(acquired, [])
  let s0 = @Async.AsyncScope::new()
  assert_eq(lref.get_option(s0), @Concurrent.Outcome::Success(None))
  ignore(s0.close_sequential(Succeeded, 5000))
  assert_eq(acquired, [])

  // First get_scoped acquires #1; stays warm after borrower scope closes
  let s1 = @Async.AsyncScope::new()
  assert_eq(lref.get(s1), @Concurrent.Outcome::Success(1))
  ignore(s1.close_sequential(Succeeded, 5000))
  assert_eq(acquired, [1])
  assert_eq(released, [])

  // get_option sees warm #1 without rebuilding
  let s2 = @Async.AsyncScope::new()
  assert_eq(lref.get_option(s2), @Concurrent.Outcome::Success(Some(1)))
  ignore(s2.close_sequential(Succeeded, 5000))
  assert_eq(acquired, [1])

  // invalidate closes idle #1 immediately; next get_scoped builds fresh #2
  lref.invalidate()
  assert_eq(released, [1])
  let s3 = @Async.AsyncScope::new()
  assert_eq(lref.get(s3), @Concurrent.Outcome::Success(2))
  ignore(s3.close_sequential(Succeeded, 5000))
  assert_eq(acquired, [1, 2])
  assert_eq(released, [1])

  // Idle TTL eviction releases #2 after 1000ms
  ignore(tc.adjust(1000L))
  assert_true(lref.evict_expired())
  assert_eq(released, [1, 2])
  assert_false(lref.is_acquired())

  // preload acquires #3 and owner_scope teardown releases it
  assert_true(lref.preload().is_success())
  assert_eq(acquired, [1, 2, 3])
  assert_true(lref.is_acquired())
  ignore(owner.close_sequential(Succeeded, 5000))
  assert_eq(released, [1, 2, 3])
}

///|
async test "Effect v4 LayerRef: preload=true acquires on construction and propagates failure" {
  let acquired : Array[Int32] = []
  let released : Array[Int32] = []
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("pre-svc")
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ctx => {
      let id = acquired.length() + 1
      acquired.push(id)
      @Concurrent.Outcome::Success(id)
    },
    (id, _exit) => {
      released.push(id)
      Ok(())
    },
  )

  let owner = @Async.AsyncScope::new()
  let lref = match
    @Layer.LayerRef::from_layer(
      owner,
      tag,
      layer,
      idle_ttl=@Concurrent.Duration::seconds(60L),
      preload=true,
    ) {
    Success(r) => r
    _ => fail("expected preloaded LayerRef to succeed")
  }
  assert_eq(acquired, [1])
  assert_eq(released, [])
  assert_eq(lref.get(owner), @Concurrent.Outcome::Success(1))
  ignore(owner.close_sequential(Succeeded, 5000))
  assert_eq(released, [1])

  // Failing layer with preload=true fails construction
  let owner2 = @Async.AsyncScope::new()
  let bad = @Layer.LayerRef::from_layer(
    owner2,
    tag,
    @Layer.Layer::fail("preload-boom"),
    idle_ttl=@Concurrent.Duration::seconds(60L),
    preload=true,
  )
  assert_eq(bad.primary_error(), Some("preload-boom"))
  ignore(owner2.close_sequential(Succeeded, 5000))
}

///|
async test "LayerRef lazy get re-acquires after idle eviction and never returns a released generation" {
  let acquired : Array[Int32] = []
  let released : Array[Int32] = []
  let fail_build : Ref[Bool] = { val: false, }
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("stale-svc")
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clk = @Async.AsyncClock::from_test_clock(tc)
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ctx => {
      if fail_build.val {
        @Concurrent.Outcome::Failure("rebuild-failed")
      } else {
        let id = acquired.length() + 1
        acquired.push(id)
        @Concurrent.Outcome::Success(id)
      }
    },
    (id, _exit) => {
      released.push(id)
      Ok(())
    },
  )
  let owner = @Async.AsyncScope::new()
  let lref = match
    @Layer.LayerRef::from_layer(
      owner,
      tag,
      layer,
      idle_ttl=@Concurrent.Duration::millis(100L),
      clock=clk,
    ) {
    Success(r) => r
    _ => fail("expected lazy LayerRef creation to succeed")
  }
  let s1 = @Async.AsyncScope::new()
  assert_eq(lref.get(s1), @Concurrent.Outcome::Success(1))
  ignore(s1.close_sequential(Succeeded, 5000))
  assert_eq(released, [])
  // Idle TTL elapses: the next get evicts #1 and transparently builds #2.
  ignore(tc.adjust(100L))
  let s2 = @Async.AsyncScope::new()
  assert_eq(lref.get(s2), @Concurrent.Outcome::Success(2))
  assert_eq(released, [1])
  ignore(s2.close_sequential(Succeeded, 5000))
  // Idle again and the rebuild fails: get surfaces the failure instead of handing
  // out the already-released #2.
  ignore(tc.adjust(100L))
  fail_build.val = true
  let s3 = @Async.AsyncScope::new()
  assert_eq(lref.get(s3).primary_error(), Some("rebuild-failed"))
  assert_eq(released, [1, 2])
  assert_false(lref.is_acquired())
  assert_eq(lref.get_option(s3), @Concurrent.Outcome::Success(None))
  // Recovery: the next successful get builds a fresh generation.
  fail_build.val = false
  assert_eq(lref.get(s3), @Concurrent.Outcome::Success(3))
  ignore(s3.close_sequential(Succeeded, 5000))
  ignore(owner.close_sequential(Succeeded, 5000))
  assert_eq(released, [1, 2, 3])
  let s4 = @Async.AsyncScope::new()
  assert_true(lref.get(s4) is Interrupted(_))
  ignore(s4.close_sequential(Succeeded, 5000))
}

///|
async test "LayerRef with zero idle_ttl releases on last borrower and get never returns it" {
  let acquired : Array[Int32] = []
  let released : Array[Int32] = []
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("zero-ttl-svc")
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag,
    _ctx => {
      let id = acquired.length() + 1
      acquired.push(id)
      @Concurrent.Outcome::Success(id)
    },
    (id, _exit) => {
      released.push(id)
      Ok(())
    },
  )
  let owner = @Async.AsyncScope::new()
  let lref = match
    @Layer.LayerRef::from_layer(
      owner,
      tag,
      layer,
      idle_ttl=@Concurrent.Duration::zero(),
    ) {
    Success(r) => r
    _ => fail("expected lazy LayerRef creation to succeed")
  }
  let s1 = @Async.AsyncScope::new()
  assert_eq(lref.get(s1), @Concurrent.Outcome::Success(1))
  ignore(s1.close_sequential(Succeeded, 5000))
  assert_eq(released, [1])
  assert_false(lref.is_acquired())
  let s2 = @Async.AsyncScope::new()
  assert_eq(lref.get_option(s2), @Concurrent.Outcome::Success(None))
  assert_eq(lref.get(s2), @Concurrent.Outcome::Success(2))
  ignore(s2.close_sequential(Succeeded, 5000))
  assert_eq(released, [1, 2])
  ignore(owner.close_sequential(Succeeded, 5000))
}

///|
async test "eager LayerRef get is Interrupted once its owner scope closed" {
  let released : Array[String] = []
  let tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("eager-svc")
  let owner = @Async.AsyncScope::new()
  let lref = match
    @Layer.LayerRef::from_layer(
      owner,
      tag,
      (
        @Layer.Layer::scoped(tag, _ => @Concurrent.Outcome::Success("v1"), (
          v,
          _,
        ) => {
          released.push(v)
          Ok(())
        }) : @Layer.Layer[String]),
    ) {
    Success(r) => r
    _ => fail("expected eager LayerRef creation to succeed")
  }
  let s = @Async.AsyncScope::new()
  assert_eq(lref.get(s), @Concurrent.Outcome::Success("v1"))
  ignore(owner.close_sequential(Succeeded, 5000))
  assert_eq(released, ["v1"])
  assert_true(lref.get(s) is Interrupted(_))
  assert_eq(lref.get_option(s), @Concurrent.Outcome::Success(None))
  assert_false(lref.is_acquired())
  ignore(s.close_sequential(Succeeded, 5000))
}
