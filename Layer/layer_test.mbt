///|
priv struct DbConn {
  id : Int32
  dsn : String
}

///|
priv struct RepoA {
  db_id : Int32
}

///|
priv struct RepoB {
  db_id : Int32
}

///|
test "ServiceTag & Context universal-slot projection is 100% type-safe and retains zero slot memory" {
  let int_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("int-cfg")
  let str_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("str-cfg")
  let db_tag : @Layer.ServiceTag[DbConn] = @Layer.ServiceTag::new("db")

  assert_true(int_tag.is_slot_empty())
  assert_true(str_tag.is_slot_empty())
  assert_true(db_tag.is_slot_empty())

  let ctx1 = @Layer.Context::empty().add(int_tag, 42).add(str_tag, "prod")
  let ctx2 = ctx1.add(db_tag, { id: 7, dsn: "pg://main", })

  // Slots stay empty after add
  assert_true(int_tag.is_slot_empty())
  assert_true(str_tag.is_slot_empty())
  assert_true(db_tag.is_slot_empty())

  // Typed retrieval & immutability
  assert_eq(ctx1.get(int_tag), Some(42))
  assert_eq(ctx1.get(str_tag), Some("prod"))
  assert_true(ctx1.get(db_tag) is None)
  assert_eq(ctx2.get(db_tag).map(d => d.dsn), Some("pg://main"))
  assert_eq(ctx2.size(), 3)

  // Slots MUST be immediately reset to None via defer after every read (0 memory retention!)
  assert_true(int_tag.is_slot_empty())
  assert_true(str_tag.is_slot_empty())
  assert_true(db_tag.is_slot_empty())

  // Merge override & remove
  let override_ctx = @Layer.Context::make(int_tag, 99)
  let merged = ctx2.merge(override_ctx).remove(str_tag)
  assert_eq(merged.get(int_tag), Some(99))
  assert_eq(merged.get(str_tag), None)
  assert_eq(merged.get_or_else(str_tag, () => "fallback"), "fallback")
  assert_true(int_tag.is_slot_empty())
  assert_true(str_tag.is_slot_empty())
}

///|
async test "Diamond Layer builds shared dependency once via MemoMap and tears down in strict reverse LIFO order" {
  let db_tag : @Layer.ServiceTag[DbConn] = @Layer.ServiceTag::new("db")
  let repo_a_tag : @Layer.ServiceTag[RepoA] = @Layer.ServiceTag::new("repo-a")
  let repo_b_tag : @Layer.ServiceTag[RepoB] = @Layer.ServiceTag::new("repo-b")

  let db_builds : Ref[Int32] = { val: 0, }
  let log : Array[String] = []

  let db_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    db_tag,
    _ctx => {
      @async.sleep(15)
      db_builds.val = db_builds.val + 1
      let id = db_builds.val
      log.push("acquire:db-\{id}")
      @Concurrent.Outcome::Success({ id, dsn: "sqlite://mem", })
    },
    (conn, _exit) => {
      log.push("release:db-\{conn.id}")
      Ok(())
    },
  )

  let repo_a_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    repo_a_tag,
    ctx => {
      match ctx.get(db_tag) {
        Some(db) => {
          log.push("acquire:repo-a")
          @Concurrent.Outcome::Success({ db_id: db.id, })
        }
        None => @Concurrent.Outcome::Failure("missing db in repo-a")
      }
    },
    (_r, _exit) => {
      log.push("release:repo-a")
      Ok(())
    },
  ).provide(db_layer)

  let repo_b_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    repo_b_tag,
    ctx => {
      match ctx.get(db_tag) {
        Some(db) => {
          log.push("acquire:repo-b")
          @Concurrent.Outcome::Success({ db_id: db.id, })
        }
        None => @Concurrent.Outcome::Failure("missing db in repo-b")
      }
    },
    (_r, _exit) => {
      log.push("release:repo-b")
      Ok(())
    },
  ).provide(db_layer)

  let app_layer = repo_a_layer.merge(repo_b_layer)

  let (out, _cause) : (
    @Concurrent.Outcome[(Int32, Int32), String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(app_layer, ctx => {
    let a = ctx.get(repo_a_tag)
    let b = ctx.get(repo_b_tag)
    match (a, b) {
      (Some(ra), Some(rb)) => @Concurrent.Outcome::Success((ra.db_id, rb.db_id))
      _ => @Concurrent.Outcome::Failure("missing repos")
    }
  })

  // Shared DB built EXACTLY ONCE across concurrent diamond branches
  assert_eq(db_builds.val, 1)
  assert_eq(out, @Concurrent.Outcome::Success((1, 1)))

  // Strict topological build order & reverse LIFO teardown: db acquired FIRST, released LAST!
  assert_eq(log[0], "acquire:db-1")
  assert_eq(log[log.length() - 1], "release:db-1")
  assert_true(log.contains("release:repo-a"))
  assert_true(log.contains("release:repo-b"))

  // Zero memory retention in ServiceTag and Layer memo slots
  assert_true(db_tag.is_slot_empty())
  assert_true(repo_a_tag.is_slot_empty())
  assert_true(repo_b_tag.is_slot_empty())
  assert_true(db_layer.is_memo_slot_empty())
}

///|
async test "Layer::fresh bypasses MemoMap, map_error preserves memoization, and or_else cleans up partial scope" {
  let num_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("counter")
  let calls : Ref[Int32] = { val: 0, }
  let base : @Layer.Layer[String] = @Layer.Layer::sync(num_tag, () => {
    calls.val = calls.val + 1
    calls.val
  })

  // Two fresh branches must build base twice
  let both_fresh = base.fresh().merge(base.fresh())
  let (fresh_out, _) : (
    @Concurrent.Outcome[Int32, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(both_fresh, ctx => {
    match ctx.get(num_tag) {
      Some(v) => @Concurrent.Outcome::Success(v)
      None => @Concurrent.Outcome::Failure("missing")
    }
  })
  assert_true(fresh_out.is_success())
  assert_eq(calls.val, 2)

  // map_error preserves inner memoization across diamond
  let shared_calls : Ref[Int32] = { val: 0, }
  let shared_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("shared")
  let left_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("left")
  let right_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("right")
  let shared : @Layer.Layer[Int32] = @Layer.Layer::sync(shared_tag, () => {
    shared_calls.val = shared_calls.val + 1
    shared_calls.val
  })
  let l1 : @Layer.Layer[String] = @Layer.Layer::from_async(left_tag, ctx => {
    @Concurrent.Outcome::Success(ctx.get(shared_tag).unwrap_or(0))
  }).provide(shared.map_error(e => "err-\{e}"))
  let l2 : @Layer.Layer[String] = @Layer.Layer::from_async(right_tag, ctx => {
    @Concurrent.Outcome::Success(ctx.get(shared_tag).unwrap_or(0))
  }).provide(shared.map_error(e => "err-\{e}"))
  let (mapped_out, _) : (
    @Concurrent.Outcome[(Int32, Int32), String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(@Layer.Layer::merge_all([l1, l2][:]), ctx => {
    @Concurrent.Outcome::Success(
      (ctx.get(left_tag).unwrap_or(0), ctx.get(right_tag).unwrap_or(0)),
    )
  })
  assert_eq(shared_calls.val, 1)
  assert_eq(mapped_out, @Concurrent.Outcome::Success((1, 1)))

  // or_else closes partially acquired resources from failed primary before running fallback
  let events : Array[String] = []
  let res_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("res")
  let primary_dep : @Layer.Layer[String] = @Layer.Layer::scoped(
    res_tag,
    _ctx => {
      events.push("primary-acquire")
      @Concurrent.Outcome::Success("primary-conn")
    },
    (_s, _e) => {
      events.push("primary-release")
      Ok(())
    },
  )
  let primary_fail : @Layer.Layer[String] = @Layer.Layer::from_async(res_tag, _ctx => {
    @Concurrent.Outcome::Failure("primary-init-failed")
  }).provide(primary_dep)

  let fallback : @Layer.Layer[String] = @Layer.Layer::scoped(
    res_tag,
    _ctx => {
      events.push("fallback-acquire")
      @Concurrent.Outcome::Success("fallback-conn")
    },
    (_s, _e) => {
      events.push("fallback-release")
      Ok(())
    },
  )

  let (fb_out, _) : (
    @Concurrent.Outcome[String, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(primary_fail.or_else(() => fallback), ctx => {
    @Concurrent.Outcome::Success(ctx.get(res_tag).unwrap_or("none"))
  })
  assert_eq(fb_out, @Concurrent.Outcome::Success("fallback-conn"))
  assert_eq(events, [
    "primary-acquire", "primary-release", "fallback-acquire", "fallback-release",
  ])
}

///|
async test "Layer partial failure cleans up already-acquired dependencies and from_context works" {
  let released : Ref[Bool] = { val: false, }
  let tag_a : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("a")
  let tag_b : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("b")

  let dep_a : @Layer.Layer[String] = @Layer.Layer::scoped(
    tag_a,
    _ctx => @Concurrent.Outcome::Success("ok-a"),
    (_v, _exit) => {
      released.val = true
      Ok(())
    },
  )
  let failing_b : @Layer.Layer[String] = @Layer.Layer::from_context((
    _ctx,
    _scope,
  ) => @Concurrent.Outcome::Failure("b-boom")).provide(dep_a)

  let (out, cause) : (
    @Concurrent.Outcome[String, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(failing_b, ctx => {
    @Concurrent.Outcome::Success(ctx.get(tag_b).unwrap_or(""))
  })
  assert_eq(out.primary_error(), Some("b-boom"))
  assert_eq(cause.first_failure(), Some("b-boom"))
  assert_true(released.val)
}

///|
async test "MemoMap singleflight leader cancellation wakes follower without hanging" {
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("slow-svc")
  let slow_layer : @Layer.Layer[String] = @Layer.Layer::from_async(tag, _ctx => {
    @async.sleep(60_000)
    @Concurrent.Outcome::Success(1)
  })
  let memo = @Layer.MemoMap::new()
  let scope = @Async.AsyncScope::new()
  let follower_done : Ref[@Concurrent.Exit[@Layer.Context, String]?] = {
    val: None,
  }
  @async.with_task_group(group => {
    let leader = group.spawn(allow_failure=true, () => {
      slow_layer.build_scoped(scope, memo~)
    })
    let follower = group.spawn(allow_failure=true, () => {
      let res = slow_layer.build_scoped(scope, memo~)
      follower_done.val = Some(res)
      res
    })
    @async.sleep(10)
    leader.cancel()
    ignore(
      leader.wait() catch {
        _ => @Concurrent.Exit::ExitSuccess(@Layer.Context::empty())
      },
    )
    ignore(
      follower.wait() catch {
        _ => @Concurrent.Exit::ExitSuccess(@Layer.Context::empty())
      },
    )
  })
  ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
  match follower_done.val {
    Some(ExitFailure(c)) => assert_true(c.has_interrupt())
    _ => fail("follower must settle with interrupt on leader cancellation")
  }
  assert_true(slow_layer.is_memo_slot_empty())
  assert_true(tag.is_slot_empty())
}

///|
test "Context::{require, pick, omit, merge_all} and #alias(make) constructors" {
  let tag_a : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("svc-a")
  let tag_b : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("svc-b")
  let tag_c : @Layer.ServiceTag[Bool] = @Layer.ServiceTag::make("svc-c")
  let memo = @Layer.MemoMap::make()
  assert_eq(memo.size(), 0)

  let c1 = @Layer.Context::make(tag_a, 10).add(tag_b, "one")
  let c2 = @Layer.Context::make(tag_b, "two").add(tag_c, true)
  let c3 = @Layer.Context::make(tag_a, 30)

  // merge_all applies left-to-right overrides
  let merged = @Layer.Context::merge_all([c1, c2, c3][:])
  assert_eq(merged.size(), 3)
  assert_eq(merged.require(tag_a), Ok(30))
  assert_eq(merged.require(tag_b), Ok("two"))
  assert_eq(merged.require(tag_c), Ok(true))
  assert_eq(@Layer.Context::merge_all([][:]).size(), 0)

  // pick retains only specified tag IDs
  let picked = merged.pick([tag_a.id(), tag_c.id()][:])
  assert_eq(picked.size(), 2)
  assert_eq(picked.require(tag_a), Ok(30))
  assert_eq(picked.require(tag_b), Err("missing service: svc-b"))
  assert_eq(picked.require(tag_c), Ok(true))

  // omit drops specified tag IDs
  let omitted = merged.omit([tag_a.id(), tag_c.id()][:])
  assert_eq(omitted.size(), 1)
  assert_eq(omitted.require(tag_a), Err("missing service: svc-a"))
  assert_eq(omitted.require(tag_b), Ok("two"))
  assert_eq(omitted.require(tag_c), Err("missing service: svc-c"))

  // Zero slot retention
  assert_true(tag_a.is_slot_empty())
  assert_true(tag_b.is_slot_empty())
  assert_true(tag_c.is_slot_empty())
}

///|
async test "Layer::{unwrap, tap, tap_error} and make/effect aliases" {
  let mode_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("mode")
  let svc_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("svc")
  let shared_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("shared")

  let events : Array[String] = []
  let shared_builds : Ref[Int32] = { val: 0, }

  let shared_layer : @Layer.Layer[String] = @Layer.Layer::make(shared_tag, _ctx => {
    shared_builds.val = shared_builds.val + 1
    @Concurrent.Outcome::Success(shared_builds.val)
  })

  let mode_layer : @Layer.Layer[String] = @Layer.Layer::effect(mode_tag, _ctx => {
    @Concurrent.Outcome::Success("prod")
  })

  let dynamic_layer : @Layer.Layer[String] = @Layer.Layer::unwrap(ctx => {
      match ctx.get(mode_tag) {
        Some("prod") => {
          let inner = @Layer.Layer::scoped(
            svc_tag,
            inner_ctx => {
              let sid = inner_ctx.get(shared_tag).unwrap_or(0)
              events.push("acquire:prod-\{sid}")
              @Concurrent.Outcome::Success("prod-svc-\{sid}")
            },
            (v, _exit) => {
              events.push("release:\{v}")
              Ok(())
            },
          ).provide(shared_layer)
          @Concurrent.Outcome::Success(inner)
        }
        _ => @Concurrent.Outcome::Failure("unsupported mode")
      }
    })
    .provide(mode_layer)
    .merge(shared_layer)
    .tap(ctx => {
      match ctx.get(svc_tag) {
        Some(v) => events.push("tap:\{v}")
        None => ()
      }
    })
    .tap_error(_cause => events.push("tap_error:unexpected"))

  let (out, _cause) : (
    @Concurrent.Outcome[String, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(dynamic_layer, ctx => {
    @Concurrent.Outcome::Success(ctx.get(svc_tag).unwrap_or("missing"))
  })

  assert_eq(out, @Concurrent.Outcome::Success("prod-svc-1"))
  // shared_layer deduplicated across outer merge and inner unwrap MemoMap
  assert_eq(shared_builds.val, 1)
  assert_eq(events, ["acquire:prod-1", "tap:prod-svc-1", "release:prod-svc-1"])

  // tap_error runs on failure without altering error; tap does not run
  let err_log : Array[String] = []
  let failing : @Layer.Layer[String] = @Layer.Layer::fail("boom")
    .tap(_ctx => err_log.push("tap:should-not-run"))
    .tap_error(cause => {
      err_log.push("tap_error:" + cause.first_failure().unwrap_or("none"))
    })
  let (fail_out, _) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(failing, _ctx => @Concurrent.Outcome::Success(()))
  assert_eq(fail_out.primary_error(), Some("boom"))
  assert_eq(err_log, ["tap_error:boom"])
}

///|
async test "Layer::retry retries on virtual clock and closes partial child scopes cleanly" {
  let tc = @Concurrent.TestClock::new()
  let clk = @Async.AsyncClock::from_test_clock(tc)

  let dep_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("dep")
  let app_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("app")
  let attempts : Ref[Int32] = { val: 0, }
  let events : Array[String] = []

  let dep_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    dep_tag,
    _ctx => {
      let n = attempts.val + 1
      events.push("acquire:dep-\{n}")
      @Concurrent.Outcome::Success(n)
    },
    (id, _exit) => {
      events.push("release:dep-\{id}")
      Ok(())
    },
  )

  let flaky_app : @Layer.Layer[String] = @Layer.Layer::from_async(app_tag, ctx => {
    attempts.val = attempts.val + 1
    let dep_id = ctx.get(dep_tag).unwrap_or(0)
    if attempts.val < 3 {
      @Concurrent.Outcome::Failure("transient-\{dep_id}")
    } else {
      @Concurrent.Outcome::Success("ready-\{dep_id}")
    }
  }).provide(dep_layer)

  let schedule = @Schedule.StepSchedule::spaced(
    @Concurrent.Duration::millis(50L),
  ).both(@Schedule.StepSchedule::recurs(3))
  let retried = flaky_app.retry(schedule, clock=clk)

  let result : Ref[@Concurrent.Outcome[String, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let (out, _c) : (
        @Concurrent.Outcome[String, String],
        @Concurrent.Cause[String],
      ) = @Layer.with_layer(retried, ctx => {
        @Concurrent.Outcome::Success(ctx.get(app_tag).unwrap_or("none"))
      })
      result.val = Some(out)
    })
    for _ in 0..<2 {
      while tc.pending_count() == 0 && result.val is None {
        @async.pause()
      }
      ignore(tc.adjust(50L))
    }
  })

  assert_eq(result.val, Some(@Concurrent.Outcome::Success("ready-3")))
  assert_eq(attempts.val, 3)
  // Partial child scopes for attempts 1 and 2 closed BEFORE subsequent attempts!
  assert_eq(events, [
    "acquire:dep-1", "release:dep-1", "acquire:dep-2", "release:dep-2", "acquire:dep-3",
    "release:dep-3",
  ])
}

///|
async test "Layer::memoize builds once into owner scope and serves lightweight Context" {
  let svc_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("memo-svc")
  let builds : Ref[Int32] = { val: 0, }
  let releases : Ref[Int32] = { val: 0, }

  let base : @Layer.Layer[String] = @Layer.Layer::scoped(
    svc_tag,
    _ctx => {
      builds.val = builds.val + 1
      @Concurrent.Outcome::Success(builds.val * 10)
    },
    (_v, _exit) => {
      releases.val = releases.val + 1
      Ok(())
    },
  )

  let owner_scope = @Async.AsyncScope::new()
  let memoized_layer = match base.memoize(owner_scope) {
    ExitSuccess(l) => l
    ExitFailure(_) => fail("expected Layer::memoize to succeed")
  }
  assert_eq(builds.val, 1)
  assert_eq(releases.val, 0)

  let (out1, _) : (
    @Concurrent.Outcome[Int32, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(memoized_layer, ctx => {
    @Concurrent.Outcome::Success(ctx.get(svc_tag).unwrap_or(0))
  })
  let (out2, _) : (
    @Concurrent.Outcome[Int32, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(memoized_layer.fresh(), ctx => {
    @Concurrent.Outcome::Success(ctx.get(svc_tag).unwrap_or(0))
  })

  assert_eq(out1, @Concurrent.Outcome::Success(10))
  assert_eq(out2, @Concurrent.Outcome::Success(10))
  assert_eq(builds.val, 1)
  // Original resource stays alive until owner_scope closes
  assert_eq(releases.val, 0)
  let cfs = owner_scope.close_sequential(
    @Concurrent.ExitStatus::Succeeded,
    1000,
  )
  assert_eq(cfs.length(), 0)
  assert_eq(releases.val, 1)
}

///|
async test "Layer::launch suspends until external cancellation then runs reverse LIFO teardown" {
  let db_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("launch-db")
  let api_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make(
    "launch-api",
  )
  let events : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()

  let db_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    db_tag,
    _ctx => {
      events.push("acquire:db")
      @Concurrent.Outcome::Success("db-ok")
    },
    (_v, _exit) => {
      events.push("release:db")
      Ok(())
    },
  )
  let api_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    api_tag,
    _ctx => {
      events.push("acquire:api")
      ignore(started.succeed(()))
      @Concurrent.Outcome::Success("api-ok")
    },
    (_v, _exit) => {
      events.push("release:api")
      Ok(())
    },
  ).provide(db_layer)

  let launch_exit : Ref[@Concurrent.Exit[Unit, String]?] = { val: None, }
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      let ex = api_layer.launch()
      launch_exit.val = Some(ex)
      ex
    })
    ignore(started.wait())
    // Still running; nothing released yet
    assert_eq(events, ["acquire:db", "acquire:api"])
    task.cancel()
    ignore(task.wait() catch { _ => @Concurrent.Exit::succeed(()) })
  })

  match launch_exit.val {
    Some(ExitFailure(cause)) => assert_true(cause.has_interrupt())
    _ => fail("expected Layer::launch to exit with interrupt on cancellation")
  }
  assert_eq(events, ["acquire:db", "acquire:api", "release:api", "release:db"])
}

///|
async test "LayerMap ref-counting, TTL eviction, LRU capacity, and invalidation" {
  let tc = @Concurrent.TestClock::new()
  let clk = @Async.AsyncClock::from_test_clock(tc)
  let conn_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make(
    "tenant-conn",
  )

  let builds : Map[String, Int32] = Map([])
  let released : Array[String] = []

  let lmap : @Layer.LayerMap[String, String] = @Layer.LayerMap::make(
    key => {
      @Layer.Layer::scoped(
        conn_tag,
        _ctx => {
          let c = builds.get(key).unwrap_or(0) + 1
          builds[key] = c
          @Concurrent.Outcome::Success("\{key}-\{c}")
        },
        (v, _exit) => {
          released.push(v)
          Ok(())
        },
      )
    },
    idle_ttl=@Concurrent.Duration::millis(100L),
    capacity=2,
    clock=clk,
  )

  // Two borrowers share single build for "alpha"
  let s1 = @Async.AsyncScope::new()
  let s2 = @Async.AsyncScope::new()
  let o1 = lmap.get_scoped(s1, "alpha")
  let o2 = lmap.get_scoped(s2, "alpha")
  assert_eq(o1.value_option().bind(c => c.get(conn_tag)), Some("alpha-1"))
  assert_eq(o2.value_option().bind(c => c.get(conn_tag)), Some("alpha-1"))
  assert_eq(builds.get("alpha"), Some(1))
  assert_eq(lmap.ref_count("alpha"), 2)
  assert_true(lmap.contains("alpha"))
  assert_eq(lmap.size(), 1)
  assert_eq(lmap.keys(), ["alpha"])

  // Releasing one scope keeps ref_count == 1
  ignore(s1.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
  assert_eq(lmap.ref_count("alpha"), 1)
  assert_eq(released.length(), 0)

  // Releasing second scope transitions to idle (retained until TTL)
  ignore(s2.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
  assert_eq(lmap.ref_count("alpha"), 0)
  assert_true(lmap.contains("alpha"))
  assert_eq(released.length(), 0)

  // Advance past TTL and evict
  ignore(tc.adjust(100L))
  assert_eq(lmap.evict_expired(), 1)
  assert_eq(lmap.contains("alpha"), false)
  assert_eq(lmap.size(), 0)
  assert_eq(released, ["alpha-1"])

  // LRU capacity=2 evicts oldest idle entry when 3rd idle entry settles
  for k in ["k1", "k2", "k3"] {
    let sc = @Async.AsyncScope::new()
    assert_true(lmap.get_scoped(sc, k).is_success())
    ignore(sc.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
    ignore(tc.adjust(10L))
  }
  assert_eq(lmap.size(), 2)
  assert_eq(lmap.contains("k1"), false)
  assert_true(lmap.contains("k2"))
  assert_true(lmap.contains("k3"))
  assert_true(released.contains("k1-1"))

  // Explicit invalidate & invalidate_all
  assert_true(lmap.invalidate("k2"))
  assert_eq(lmap.invalidate("missing"), false)
  assert_true(released.contains("k2-1"))
  assert_eq(lmap.invalidate_all(), 1)
  assert_true(released.contains("k3-1"))
  assert_eq(lmap.size(), 0)
}

///|
async test "LayerRef hot-swaps layers atomically and tears down old generation" {
  let svc_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("hot-svc")
  let dep_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("hot-dep")
  let events : Array[String] = []

  let make_ver_layer = (ver : String) => {
    @Layer.Layer::scoped(
      svc_tag,
      _ctx => {
        events.push("acquire:\{ver}")
        @Concurrent.Outcome::Success(ver)
      },
      (v, _exit) => {
        events.push("release:\{v}")
        Ok(())
      },
    )
  }

  let owner = @Async.AsyncScope::new()
  let lref = match
    @Layer.LayerRef::from_layer(owner, svc_tag, make_ver_layer("v1")) {
    Success(r) => r
    _ => fail("expected LayerRef::from_layer to succeed")
  }
  assert_eq(lref.get(owner), @Concurrent.Outcome::Success("v1"))
  assert_eq(events, ["acquire:v1"])

  // Atomic hot-swap: v2 acquired BEFORE v1 released
  let swap_ok = lref.swap_layer(make_ver_layer("v2"))
  assert_eq(swap_ok, @Concurrent.Outcome::Success("v2"))
  assert_eq(lref.get(owner), @Concurrent.Outcome::Success("v2"))
  assert_eq(events, ["acquire:v1", "acquire:v2", "release:v1"])

  // Failed swap cleans up partial dep and leaves v2 intact
  let partial_dep : @Layer.Layer[String] = @Layer.Layer::scoped(
    dep_tag,
    _ctx => {
      events.push("acquire:partial")
      @Concurrent.Outcome::Success("tmp")
    },
    (_v, _exit) => {
      events.push("release:partial")
      Ok(())
    },
  )
  let failing_v3 : @Layer.Layer[String] = @Layer.Layer::fail("bad-config").provide(
    partial_dep,
  )
  let swap_err = lref.swap_layer(failing_v3)
  assert_eq(swap_err.primary_error(), Some("bad-config"))
  assert_eq(lref.get(owner), @Concurrent.Outcome::Success("v2"))
  assert_eq(events, [
    "acquire:v1", "acquire:v2", "release:v1", "acquire:partial", "release:partial",
  ])

  // Explicit close tears down active v2 generation
  let cfs = lref.close()
  assert_eq(cfs.length(), 0)
  assert_eq(events, [
    "acquire:v1", "acquire:v2", "release:v1", "acquire:partial", "release:partial",
    "release:v2",
  ])
  ignore(owner.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
}

///|
async test "ManagedRuntime full lifecycle, env/service/run/run_task, and idempotent dispose" {
  let tc = @Concurrent.TestClock::new()
  let (env, log_sink, _console) = @Async.Env::test_env(tc)

  let db_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("rt-db")
  let api_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("rt-api")
  let missing_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make(
    "rt-missing",
  )
  let events : Array[String] = []
  let db_releases : Ref[Int32] = { val: 0, }

  let db_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    db_tag,
    _ctx => {
      events.push("acquire:db")
      @Concurrent.Outcome::Success("pg://live")
    },
    (_v, _exit) => {
      db_releases.val = db_releases.val + 1
      events.push("release:db")
      Ok(())
    },
  )
  let api_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    api_tag,
    ctx => {
      let dsn = ctx.get(db_tag).unwrap_or("none")
      events.push("acquire:api")
      @Concurrent.Outcome::Success("api(\{dsn})")
    },
    (_v, _exit) => {
      events.push("release:api")
      Ok(())
    },
  ).provide_merge(db_layer)

  let rt = match @Layer.ManagedRuntime::make(api_layer, env~) {
    ExitSuccess(r) => r
    ExitFailure(_) => fail("expected ManagedRuntime::make to succeed")
  }
  // The layer is built lazily on the first build / run (Effect ManagedRuntime.make).
  assert_eq(events, [])
  assert_true(rt.build() is ExitSuccess(_))

  assert_eq(rt.is_disposed(), false)
  assert_eq(rt.context().size(), 2)
  assert_eq(rt.env().now_ms(), 0L)
  assert_eq(rt.service(api_tag), Some("api(pg://live)"))
  assert_eq(rt.require_service(db_tag), Ok("pg://live"))
  assert_eq(rt.require_service(missing_tag), Err("missing service: rt-missing"))

  // run() accesses Context + Env
  let run_res : @Concurrent.Outcome[String, String] = rt.run((ctx, rt_env) => {
    rt_env.log_info("handling request")
    match ctx.get(api_tag) {
      Some(v) => @Concurrent.Outcome::Success(v)
      None => @Concurrent.Outcome::Failure("missing api")
    }
  })
  assert_eq(run_res, @Concurrent.Outcome::Success("api(pg://live)"))
  assert_eq(log_sink.len(), 1)
  assert_eq(log_sink.entries()[0].level, @Observe.LogLevel::Info)

  // run_task() executes lazy Task with Context + Env
  let task_exit : @Concurrent.Exit[String, String] = rt.run_task((ctx, _e) => {
    @Async.Task::succeed(ctx.get(db_tag).unwrap_or("none"))
  })
  assert_eq(task_exit, @Concurrent.Exit::succeed("pg://live"))

  // First dispose runs reverse LIFO teardown
  let cfs1 = rt.dispose()
  assert_eq(cfs1.length(), 0)
  assert_true(rt.is_disposed())
  assert_eq(events, ["acquire:db", "acquire:api", "release:api", "release:db"])
  assert_eq(db_releases.val, 1)

  // Second dispose is idempotent (does not re-run finalizers)
  let cfs2 = rt.dispose()
  assert_eq(cfs2.length(), 0)
  assert_eq(db_releases.val, 1)

  // run and run_task after dispose interrupt cleanly without executing body
  let ran_after_dispose : Ref[Bool] = { val: false, }
  let post_run : @Concurrent.Outcome[Unit, String] = rt.run((_c, _e) => {
    ran_after_dispose.val = true
    @Concurrent.Outcome::Success(())
  })
  // Effect: a run on a disposed runtime dies with "ManagedRuntime disposed".
  assert_eq(
    post_run,
    Defect({ message: "ManagedRuntime disposed", location: "ManagedRuntime", }),
  )
  let post_task : @Concurrent.Exit[Unit, String] = rt.run_task((_c, _e) => {
    ran_after_dispose.val = true
    @Async.Task::succeed(())
  })
  match post_task {
    ExitFailure(cause) =>
      assert_eq(
        cause.reasons.map(r => {
          match r {
            Die(d) => d.message
            _ => "other"
          }
        }),
        ["ManagedRuntime disposed"],
      )
    _ => fail("expected run_task after dispose to interrupt")
  }
  assert_eq(ran_after_dispose.val, false)

  // The lazy first build cleans up partially acquired deps on build failure
  let partial_released : Ref[Bool] = { val: false, }
  let partial_dep : @Layer.Layer[String] = @Layer.Layer::scoped(
    db_tag,
    _ctx => @Concurrent.Outcome::Success("partial-db"),
    (_v, _exit) => {
      partial_released.val = true
      Ok(())
    },
  )
  let broken : @Layer.Layer[String] = @Layer.Layer::fail("init-error").provide(
    partial_dep,
  )
  let broken_rt = match @Layer.ManagedRuntime::new(broken) {
    ExitSuccess(r) => r
    ExitFailure(_) =>
      fail("expected ManagedRuntime::new to succeed (lazy build)")
  }
  assert_false(partial_released.val)
  match broken_rt.build() {
    ExitFailure(cause) => {
      assert_eq(cause.first_failure(), Some("init-error"))
      assert_true(partial_released.val)
    }
    ExitSuccess(_) => fail("expected the first build to fail")
  }
  ignore(broken_rt.dispose())
}

///|
async test "Context::update, Layer::from_config, and ManagedRuntime::fork_task" {
  let port_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("port")
  let ctx1 = @Layer.Context::make(port_tag, 8080)
  let ctx2 = ctx1.update(port_tag, p => p + 1)
  assert_eq(ctx2.get(port_tag), Some(8081))

  let provider = @Config.ConfigProvider::from_entries([("PORT", "9090")][:])
  let cfg_layer : @Layer.Layer[String] = @Layer.Layer::from_config(
    port_tag,
    @Config.Config::int("PORT"),
    provider,
    err => err.pretty(),
  )
  let rt = match @Layer.ManagedRuntime::make(cfg_layer) {
    ExitSuccess(r) => r
    ExitFailure(_) =>
      fail("expected ManagedRuntime::make from_config to succeed")
  }
  assert_true(rt.build() is ExitSuccess(_))
  assert_eq(rt.service(port_tag), Some(9090))

  // fork_task runs bound to the runtime's root scope and gets interrupted on dispose
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let fiber_exit : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    let fib = match
      rt.fork_task(group, (ctx, _env) => {
        let p = ctx.get(port_tag).unwrap_or(0)
        @Async.Task::make(() => {
          ignore(started.succeed(()))
          let slept : Unit? = @async.handle_cancellation(() => {
            @async.sleep(10_000)
          }) catch {
            _ => None
          }
          match slept {
            Some(_) => @Concurrent.Exit::succeed(p)
            None =>
              @Concurrent.Exit::interrupt(
                UserRequested("cancelled by runtime dispose"),
              )
          }
        })
      }) {
      Ok(f) => f
      Err(e) => fail("fork_task failed: \{e}")
    }
    ignore(started.wait())
    ignore(rt.dispose())
    fiber_exit.val = Some(fib.join())
  })
  match fiber_exit.val {
    Some(ExitFailure(cause)) => assert_true(cause.has_interrupt())
    _ => fail("expected forked fiber to be interrupted on runtime dispose")
  }
  // Forking after dispose returns Err
  @async.with_task_group(group => {
    assert_true(
      rt.fork_task(group, (_c, _e) => {
        (@Async.Task::succeed(1) : @Async.Task[Int32, String])
      })
      is Err(_),
    )
  })
}

///|
async test "Layer::retry: defects never retry, failure next to an interruption does (Effect findRecoverableError)" {
  let tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::make("retry-cause")
  let attempts : Ref[Int32] = { val: 0, }
  let mixed : @Layer.Layer[String] = @Layer.Layer::from_build((
    _input,
    _scope,
    _memo,
  ) => {
    attempts.val += 1
    if attempts.val < 3 {
      ExitFailure(
        @Concurrent.Cause::fail("e").combine(
          @Concurrent.Cause::interrupt(UserRequested("child")),
        ),
      )
    } else {
      ExitSuccess(@Layer.Context::empty().add(tag, attempts.val))
    }
  })
  let (out, _) : (@Concurrent.Outcome[Int32, String], @Concurrent.Cause[String]) = @Layer.with_layer(
    mixed.retry(@Schedule.StepSchedule::recurs(5)),
    ctx => Success(ctx.get(tag).unwrap_or(0)),
  )
  assert_eq(out, Success(3))
  attempts.val = 0
  let dying : @Layer.Layer[String] = @Layer.Layer::from_build((
    _input,
    _scope,
    _memo,
  ) => {
    attempts.val += 1
    ExitFailure(
      @Concurrent.Cause::fail("e").combine(
        @Concurrent.Cause::die({ message: "d", location: "test", }),
      ),
    )
  })
  let (died, _) : (
    @Concurrent.Outcome[Int32, String],
    @Concurrent.Cause[String],
  ) = @Layer.with_layer(dying.retry(@Schedule.StepSchedule::recurs(5)), _ctx => {
    Success(0)
  })
  assert_true(died is Defect(_) || died.is_failure())
  assert_eq(attempts.val, 1)
}
