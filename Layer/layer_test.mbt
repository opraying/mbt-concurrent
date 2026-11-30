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
    @async.sleep(300)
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
  ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 100))
  match follower_done.val {
    Some(ExitFailure(c)) => assert_true(c.has_interrupt())
    _ => fail("follower must settle with interrupt on leader cancellation")
  }
  assert_true(slow_layer.is_memo_slot_empty())
  assert_true(tag.is_slot_empty())
}
