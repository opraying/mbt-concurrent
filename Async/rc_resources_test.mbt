///|
async test "AsyncRcRef singleflight, leader-cancel safety, TTL eviction, and invalidation" {
  let tc = @Concurrent.TestClock::new(start_ms=100L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let acquired_count : Ref[Int32] = { val: 0, }
  let acquires_started : Ref[Int32] = { val: 0, }
  // Acquisition parks on the current gate; the first gate is already open.
  let open_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  ignore(open_gate.succeed(()))
  let acquire_gate : Ref[@Async.Deferred[Unit, Unit]] = { val: open_gate, }
  let released : Array[Int32] = []
  let rc : @Async.AsyncRcRef[Int32, String] = @Async.AsyncRcRef::new(
    () => {
      acquires_started.val = acquires_started.val + 1
      @async.sleep(10)
      ignore(acquire_gate.val.wait())
      acquired_count.val = acquired_count.val + 1
      @Concurrent.Outcome::Success(acquired_count.val)
    },
    v => {
      released.push(v)
      Ok(())
    },
    idle_ttl_ms=500L,
    clock~,
  )

  // 10 concurrent borrowers trigger acquire exact once.
  let seen : Array[Int32] = []
  let (out, _) = @Async.with_async_scope(Sequential, 5000, scope => {
    let res = @Async.for_each_concurrent(
      [0, 1, 2, 3, 4, 5, 6, 7, 8, 9][:],
      concurrency=Unbounded,
      (_item, _idx) => rc.get_scoped(scope),
    )
    match res {
      Success(vals) => {
        for v in vals {
          seen.push(v)
        }
        assert_eq(rc.ref_count(), 10)
        @Concurrent.Outcome::Success(())
      }
      other =>
        @Concurrent.Outcome::from_cause(
          other.to_cause(),
          location="test_rcref_singleflight",
        )
    }
  })
  assert_true(out.is_success())
  assert_eq(acquired_count.val, 1)
  assert_eq(seen.length(), 10)
  for v in seen {
    assert_eq(v, 1)
  }
  // Idle with TTL=500ms -> still cached, not released yet.
  assert_eq(rc.ref_count(), 0)
  assert_true(rc.is_acquired())
  assert_eq(released, [])

  // Advance clock by 400ms (< 500ms): still not expired.
  ignore(tc.adjust(400L))
  assert_false(rc.evict_expired())
  assert_eq(released, [])

  // Advance clock by another 100ms (total 500ms): evicted and released!
  ignore(tc.adjust(100L))
  assert_true(rc.evict_expired())
  assert_eq(released, [1])
  assert_false(rc.is_acquired())

  // Leader cancellation during singleflight MUST NOT strand or hang follower!
  let leader_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  let follower_out : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  let s_leader = @Async.AsyncScope::new()
  let s_follower = @Async.AsyncScope::new()
  let follower_joining : Ref[Bool] = { val: false, }
  acquire_gate.val = @Async.Deferred::new()
  @async.with_task_group(group => {
    let t_leader = group.spawn(allow_failure=true, () => {
      let o = rc.get_scoped(s_leader)
      leader_out.val = Some(o)
    })
    let t_follower = group.spawn(allow_failure=true, () => {
      @async.pause()
      follower_joining.val = true
      let o = rc.get_scoped(s_follower)
      follower_out.val = Some(o)
    })
    // cancel the leader while its acquisition is provably still in flight
    async_wait_until("leader acquisition in flight", () => {
      acquires_started.val == 2 && follower_joining.val
    })
    t_leader.cancel()
    ignore(acquire_gate.val.succeed(()))
    ignore(t_leader.wait() catch { _ => () })
    ignore(t_follower.wait() catch { _ => () })
  })
  assert_eq(acquired_count.val, 2)
  assert_eq(follower_out.val, Some(@Concurrent.Outcome::Success(2)))
  assert_eq(rc.ref_count(), 1)
  // Invalidate while follower still borrows: old generation closes only when follower closes.
  rc.invalidate()
  assert_eq(released, [1])
  ignore(s_follower.close_sequential(Succeeded, 5000))
  ignore(s_leader.close_sequential(Succeeded, 5000))
  assert_eq(released, [1, 2])
}

///|
async test "AsyncRcMap singleflight per key and 200-key zero-retention TTL eviction" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let acquire_counts : Map[String, Int32] = Map([])
  let destroy_count : Ref[Int32] = { val: 0, }

  let rmap : @Async.AsyncRcMap[String, String, String] = @Async.AsyncRcMap::new(
    key => {
      @async.sleep(5)
      let prev = match acquire_counts.get(key) {
        Some(n) => n
        None => 0
      }
      acquire_counts[key] = prev + 1
      @Concurrent.Outcome::Success("res:\{key}:\{prev + 1}")
    },
    (_key, _val) => {
      destroy_count.val = destroy_count.val + 1
      Ok(())
    },
    idle_ttl_ms=0L,
    clock~,
  )

  // 12 concurrent callers across 2 keys -> each key acquired exact once; ttl=0 releases immediately.
  let (sf_out, _) = @Async.with_async_scope(Sequential, 5000, scope => {
    let keys = ["a", "b", "a", "b", "a", "b", "a", "b", "a", "b", "a", "b"]
    let res = @Async.for_each_concurrent(keys[:], concurrency=Unbounded, (k, _i) => {
      rmap.get_scoped(scope, k)
    })
    match res {
      Success(vals) => {
        assert_eq(vals.length(), 12)
        assert_eq(rmap.ref_count("a"), 6)
        assert_eq(rmap.ref_count("b"), 6)
        @Concurrent.Outcome::Success(())
      }
      other =>
        @Concurrent.Outcome::from_cause(
          other.to_cause(),
          location="test_rcmap_sf",
        )
    }
  })
  assert_true(sf_out.is_success())
  assert_eq(acquire_counts.get("a"), Some(1))
  assert_eq(acquire_counts.get("b"), Some(1))
  assert_eq(rmap.size(), 0)
  assert_eq(destroy_count.val, 2)

  // High-cardinality TTL retention test: 200 distinct keys -> evict_expired drops size to 0.
  let ttl_destroyed : Ref[Int32] = { val: 0, }
  let ttl_map : @Async.AsyncRcMap[Int32, Int32, String] = @Async.AsyncRcMap::new(
    k => @Concurrent.Outcome::Success(k * 10),
    (_k, _v) => {
      ttl_destroyed.val = ttl_destroyed.val + 1
      Ok(())
    },
    idle_ttl_ms=100L,
    clock~,
  )
  for k in 0..<200 {
    let s = @Async.AsyncScope::new()
    let got = ttl_map.get_scoped(s, k)
    assert_eq(got, @Concurrent.Outcome::Success(k * 10))
    ignore(s.close_sequential(Succeeded, 5000))
  }
  assert_eq(ttl_map.size(), 200)
  assert_eq(ttl_destroyed.val, 0)
  ignore(tc.adjust(100L))
  let evicted = ttl_map.evict_expired()
  assert_eq(evicted, 200)
  assert_eq(ttl_map.size(), 0)
  assert_eq(ttl_destroyed.val, 200)

  // Failed acquire leaves 0 retained entries
  let fail_map : @Async.AsyncRcMap[String, Int32, String] = @Async.AsyncRcMap::new(
    _k => @Concurrent.Outcome::Failure("connect-failed"),
    (_k, _v) => Ok(()),
    idle_ttl_ms=1000L,
    clock~,
  )
  let fs = @Async.AsyncScope::new()
  assert_eq(
    fail_map.get_scoped(fs, "bad").primary_error(),
    Some("connect-failed"),
  )
  ignore(fs.close_sequential(Succeeded, 5000))
  assert_eq(fail_map.size(), 0)
  assert_false(fail_map.contains("bad"))
}

///|
async test "ScopedRef acquires new resource BEFORE closing old scope and serializes updates" {
  let events : Array[String] = []
  let (out, _) = @Async.with_async_scope(Sequential, 5000, owner => {
    let sref : @Async.ScopedRef[String, String] = match
      @Async.ScopedRef::from_acquire(owner, gen_scope => {
        events.push("acquire:v1")
        ignore(
          gen_scope.add_finalizer("v1", _exit => {
            events.push("release:v1")
            Ok(())
          }),
        )
        @Concurrent.Outcome::Success("v1")
      }) {
      Success(r) => r
      other =>
        return @Concurrent.Outcome::from_cause(
          other.to_cause(),
          location="test_scopedref_init",
        )
    }
    assert_eq(sref.get(), "v1")

    // Successful replacement: acquire:v2 MUST precede release:v1!
    let r2 = sref.set_async(gen_scope => {
      @async.sleep(5)
      events.push("acquire:v2")
      ignore(
        gen_scope.add_finalizer("v2", _exit => {
          events.push("release:v2")
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success("v2")
    })
    assert_eq(r2, @Concurrent.Outcome::Success("v2"))
    assert_eq(sref.get(), "v2")

    // Failed replacement: partial resource cleaned immediately, v2 stays live!
    let r_fail = sref.set_async(gen_scope => {
      events.push("acquire:v3-partial")
      ignore(
        gen_scope.add_finalizer("v3-partial", _exit => {
          events.push("release:v3-partial")
          Ok(())
        }),
      )
      @Concurrent.Outcome::Failure("v3-broken")
    })
    assert_eq(r_fail.primary_error(), Some("v3-broken"))
    assert_eq(sref.get(), "v2")

    // Serialized concurrent set_async: 4 concurrent updates never overlap.
    let active_sets : Ref[Int32] = { val: 0, }
    let max_overlap : Ref[Int32] = { val: 0, }
    let seq_num : Ref[Int32] = { val: 2, }
    let par = @Async.for_each_discard_concurrent(
      [0, 1, 2, 3][:],
      concurrency=Unbounded,
      (_item, _idx) => {
        sref
        .set_async(gen_scope => {
          active_sets.val = active_sets.val + 1
          if active_sets.val > max_overlap.val {
            max_overlap.val = active_sets.val
          }
          @async.sleep(5)
          seq_num.val = seq_num.val + 1
          let tag = "v\{seq_num.val}"
          ignore(gen_scope.add_finalizer(tag, _exit => Ok(())))
          active_sets.val = active_sets.val - 1
          @Concurrent.Outcome::Success(tag)
        })
        .map(_ => ())
      },
    )
    assert_true(par.is_success())
    assert_eq(max_overlap.val, 1)
    assert_eq(sref.get(), "v6")
    @Concurrent.Outcome::Success(())
  })
  assert_true(out.is_success())
  // Verify exact acquire-before-close sequence for v1 -> v2 -> failed v3
  assert_eq(events[0], "acquire:v1")
  assert_eq(events[1], "acquire:v2")
  assert_eq(events[2], "release:v1")
  assert_eq(events[3], "acquire:v3-partial")
  assert_eq(events[4], "release:v3-partial")
  assert_eq(events[5], "release:v2")
}

///|
async test "Supervisor tracks active/completed counts and handles cancellation storms" {
  let started : Array[String] = []
  let ended : Array[(String, @Concurrent.ExitStatus)] = []
  let sup = @Async.Supervisor::new(on_start=name => started.push(name), on_end=(
    name,
    exit,
  ) => ended.push((name, exit)))

  let ok : @Concurrent.Outcome[Int32, String] = sup.supervise("direct", () => {
    assert_eq(sup.active_count(), 1)
    @Concurrent.Outcome::Success(9)
  })
  assert_eq(ok, @Concurrent.Outcome::Success(9))
  assert_eq(sup.active_count(), 0)
  assert_eq(sup.completed_count(), 1)

  // Spawn 40 supervised tasks, cancel 20 mid-flight -> active returns to 0, completed == 41!
  @async.with_task_group(group => {
    let to_cancel : Array[@async.Task[@Concurrent.Outcome[Int32, String]]] = []
    for i in 0..<40 {
      if i % 2 == 0 {
        to_cancel.push(
          sup.spawn_supervised(group, "cancel-\{i}", () => {
            @async.sleep(500)
            @Concurrent.Outcome::Success(i)
          }),
        )
      } else {
        let _ : @async.Task[@Concurrent.Outcome[Int32, String]] = sup.spawn_supervised(
          group,
          "fast-\{i}",
          () => {
            @async.sleep(5)
            @Concurrent.Outcome::Success(i)
          },
        )
      }
    }
    assert_eq(sup.active_count(), 40)
    @async.pause()
    for t in to_cancel {
      t.cancel()
    }
    assert_true(sup.await_idle())
  })
  assert_eq(sup.active_count(), 0)
  assert_eq(sup.completed_count(), 41)
  assert_eq(started.length(), 41)
  assert_eq(ended.length(), 41)
  // Verify every cancelled task reported ExitStatus::Interrupted (never Defected).
  let mut interrupted_ends = 0
  let mut succeeded_ends = 0
  for entry in ended {
    let (name, status) = entry
    if name.has_prefix("cancel-") {
      assert_true(status is Interrupted(_))
      interrupted_ends = interrupted_ends + 1
    } else {
      assert_true(status is Succeeded)
      succeeded_ends = succeeded_ends + 1
    }
  }
  assert_eq(interrupted_ends, 20)
  assert_eq(succeeded_ends, 21)
}
