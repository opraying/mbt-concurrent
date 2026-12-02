///|
async test "Effect v4 deep: nested uninterruptible_mask and uninterruptible(restore(f)) stay genuinely uninterruptible" {
  // 1. uninterruptible(restore(f)) inside uninterruptible_mask MUST NOT be cancelled!
  let started1 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate1 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let finished1 : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let task : @Async.Task[Int32, String] = @Async.Task::uninterruptible_mask(restore => {
      restore
      .task(
        @Async.Task::make(async fn() -> @Concurrent.Exit[Int32, String] noraise {
          ignore(started1.succeed(()))
          ignore(gate1.wait())
          finished1.val = true
          ExitSuccess(101)
        }),
      )
      .uninterruptible()
    })
    let fib = task.fork_child(group)
    ignore(started1.wait())
    fib.interrupt_fork()
    @async.pause()
    assert_false(finished1.val)
    assert_false(fib.is_done())
    ignore(gate1.succeed(()))
    assert_eq(fib.join(), @Concurrent.Exit::succeed(101))
    assert_true(finished1.val)
  })

  // 2. Inner uninterruptible_mask calling outer_restore.run(f) MUST also stay uninterruptible!
  let started2 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate2 : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let finished2 : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let fib : @Async.Fiber[Int32, String] = @Async.Fiber::fork(group, () => {
      @Async.uninterruptible_mask(outer_restore => {
        @Async.uninterruptible_mask(_inner_restore => {
          outer_restore.run(() => {
            ignore(started2.succeed(()))
            ignore(gate2.wait())
            finished2.val = true
            ExitSuccess(202)
          })
        })
      })
    })
    ignore(started2.wait())
    fib.interrupt_fork()
    @async.pause()
    assert_false(finished2.val)
    assert_false(fib.is_done())
    ignore(gate2.succeed(()))
    assert_eq(fib.join(), @Concurrent.Exit::succeed(202))
    assert_true(finished2.val)
  })
}

///|
async test "Effect v4 deep: concurrent Task::uninterruptible fiber does not suppress sibling restore.run cancellation" {
  let u_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let u_release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let r_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let r_interrupted : Ref[Bool] = { val: false, }

  @async.with_task_group(group => {
    // Fiber 1 sleeps inside Task::uninterruptible
    let fib1 = @Async.Task::make(async fn() -> @Concurrent.Exit[Unit, String] noraise {
        ignore(u_started.succeed(()))
        ignore(u_release.wait())
        ExitSuccess(())
      })
      .uninterruptible()
      .fork_child(group)
    ignore(u_started.wait())

    // Fiber 2 runs uninterruptible_mask + restore.run concurrently and gets cancelled
    let fib2 : @Async.Fiber[Unit, String] = @Async.Fiber::fork(group, () => {
      @Async.uninterruptible_mask(restore => {
        let ex : @Concurrent.Exit[Unit, String] = restore.run(() => {
          ignore(r_started.succeed(()))
          let blocker : @Async.Deferred[Unit, String] = @Async.Deferred::new()
          blocker.wait()
        })
        r_interrupted.val = match ex {
          ExitFailure(c) => c.has_interrupt()
          ExitSuccess(_) => false
        }
        ex
      })
    })
    ignore(r_started.wait())
    let ex2 = fib2.interrupt()
    assert_true(r_interrupted.val)
    assert_true(
      match ex2 {
        ExitFailure(c) => c.has_interrupt()
        ExitSuccess(_) => false
      },
    )

    ignore(u_release.succeed(()))
    assert_eq(fib1.join(), @Concurrent.Exit::succeed(()))
  })
}

///|
async test "Effect v4 deep: AsyncScope unified registration-order LIFO across interleaved fork and finalizers" {
  let log : Array[String] = []
  let (out, _) : (@Concurrent.Outcome[Unit, String], @Concurrent.Cause[String]) = @Async.with_async_scope(
    Sequential,
    1000,
    scope => {
      ignore(
        scope.add_finalizer("f1", _ => {
          log.push("f1")
          Ok(())
        }),
      )
      let c1 = match scope.fork() {
        Ok(c) => c
        Err(m) => return @Concurrent.Outcome::Failure(m)
      }
      ignore(
        c1.add_finalizer("c1-a", _ => {
          log.push("c1-a")
          Ok(())
        }),
      )
      ignore(
        c1.add_finalizer("c1-b", _ => {
          log.push("c1-b")
          Ok(())
        }),
      )
      ignore(
        scope.add_finalizer("f2", _ => {
          log.push("f2")
          Ok(())
        }),
      )
      let c2 = match scope.fork() {
        Ok(c) => c
        Err(m) => return @Concurrent.Outcome::Failure(m)
      }
      ignore(
        c2.add_finalizer("c2", _ => {
          log.push("c2")
          Ok(())
        }),
      )
      ignore(
        scope.add_finalizer("f3", _ => {
          log.push("f3")
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success(())
    },
  )
  assert_true(out.is_success())
  assert_eq(log, ["f3", "c2", "f2", "c1-b", "c1-a", "f1"])
}

///|
async test "Effect v4 deep: AsyncScope bounded finalizer timeout is TestClock-aware" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)
  let fin_entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let scope = @Async.AsyncScope::new(clock=vclock)
  ignore(
    scope.add_finalizer("hanging-resource", _exit => {
      ignore(fin_entered.succeed(()))
      // Would hang for 10 hours on real wall clock without TestClock-driven timeout!
      ignore(vclock.sleep_ms(36_000_000L))
      Ok(())
    }),
  )

  let cfs_box : Ref[Array[@Concurrent.CleanupFailure]?] = { val: None, }
  @async.with_task_group(group => {
    let closing = group.spawn(() => {
      cfs_box.val = Some(scope.close_sequential(Succeeded, 5_000))
    })
    ignore(fin_entered.wait())
    // Advance 4999ms: still running
    ignore(tc.adjust(4_999L))
    @async.pause()
    assert_eq(cfs_box.val, None)
    // Advance final 1ms (total 5000ms): finalizer times out instantaneously!
    ignore(tc.adjust(1L))
    closing.wait() catch {
      _ => ()
    }
  })
  match cfs_box.val {
    Some(cfs) => {
      assert_eq(cfs.length(), 1)
      assert_true(cfs[0].timed_out)
      assert_eq(cfs[0].resource, "hanging-resource")
    }
    None => fail("expected cleanup failure list")
  }
}

///|
async test "Effect v4 deep: AsyncScope parallel close runs children and finalizers concurrently on TestClock" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)
  let scope = @Async.AsyncScope::new(clock=vclock)
  let done_count : Ref[Int32] = { val: 0, }

  let child = match scope.fork() {
    Ok(c) => c
    Err(m) => fail(m)
  }
  ignore(
    child.add_finalizer("child-1s", _ => {
      ignore(vclock.sleep_ms(1_000L))
      done_count.val = done_count.val + 1
      Ok(())
    }),
  )
  ignore(
    scope.add_finalizer("fin-1s-a", _ => {
      ignore(vclock.sleep_ms(1_000L))
      done_count.val = done_count.val + 1
      Err("err-a")
    }),
  )
  ignore(
    scope.add_finalizer("fin-1s-b", _ => {
      ignore(vclock.sleep_ms(1_000L))
      done_count.val = done_count.val + 1
      Ok(())
    }),
  )

  let cfs_ref : Ref[Array[@Concurrent.CleanupFailure]?] = { val: None, }
  @async.with_task_group(group => {
    let closing = group.spawn(() => {
      cfs_ref.val = Some(scope.close_parallel(Succeeded, 5_000))
    })
    for _ in 0..<8 {
      @async.pause()
    }
    // All 3 run in parallel so a single 1_000ms advance finishes ALL of them!
    ignore(tc.adjust(1_000L))
    closing.wait() catch {
      _ => ()
    }
  })
  assert_eq(done_count.val, 3)
  match cfs_ref.val {
    Some(cfs) => {
      assert_eq(cfs.length(), 1)
      assert_eq(cfs[0].message, "err-a")
    }
    None => fail("expected parallel close result")
  }
}

///|
async test "Effect v4 deep: FiberHandle only_if_missing interrupts rejected starts and keeps active fiber" {
  let handle : @Async.FiberHandle[Int32, String] = @Async.FiberHandle::new()
  let gate : @Async.Deferred[Int32, String] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let fib_a = handle.run(group, () => gate.wait().to_outcome())
    @async.pause()
    let fib_b = handle.run(
      group,
      () => @Concurrent.Outcome::Success(2),
      only_if_missing=true,
    )
    let fib_c = handle.run(
      group,
      () => @Concurrent.Outcome::Success(3),
      only_if_missing=true,
    )
    let out_b = fib_b.wait() catch { _ => @Concurrent.Outcome::Failure("err") }
    let out_c = fib_c.wait() catch { _ => @Concurrent.Outcome::Failure("err") }
    assert_true(out_b is Interrupted(_))
    assert_true(out_c is Interrupted(_))
    assert_true(handle.is_active())

    ignore(gate.succeed(1))
    let out_a = fib_a.wait() catch { _ => @Concurrent.Outcome::Failure("err") }
    assert_eq(out_a, @Concurrent.Outcome::Success(1))
    assert_true(handle.await_idle())
  })
}

///|
async test "Effect v4 deep: FiberHandle generation-guarded first_failure ignores retiring generation failure" {
  let handle : @Async.FiberHandle[Int32, String] = @Async.FiberHandle::new()
  let old_started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let old_release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()

  @async.with_task_group(group => {
    // Generation 1: when cancelled, settles with a Failure after teardown
    let _ = handle.run(group, () => {
      ignore(old_started.succeed(()))
      let blocker : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
      ignore(blocker.wait())
      ignore(old_release.wait())
      @Concurrent.Outcome::Failure("stale-gen-failure")
    })
    ignore(old_started.wait())

    // Replace with Generation 2 (succeeds cleanly!)
    let t2 = handle.run(group, () => {
      @async.protect_from_cancel(() => ignore(old_release.succeed(()))) catch {
        _ => ()
      }
      @Concurrent.Outcome::Success(42)
    })
    assert_eq(
      t2.wait() catch {
        _ => @Concurrent.Outcome::Failure("wait")
      },
      @Concurrent.Outcome::Success(42),
    )
    // join() MUST succeed (not be poisoned by retired generation 1!)
    assert_eq(handle.join(), @Concurrent.Outcome::Success(()))
  })
}

///|
async test "Effect v4 deep: FiberHandle owner-scope close awaits retiring cleanup before earlier finalizers" {
  let events : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let scope = @Async.AsyncScope::new()
  ignore(
    scope.add_finalizer("resource", _ => {
      events.push("resource released")
      Ok(())
    }),
  )
  let handle : @Async.FiberHandle[Unit, String] = @Async.FiberHandle::new(
    scope~,
  )

  @async.with_task_group(group => {
    let _ = handle.run(group, () => {
      defer @async.protect_from_cancel(() => {
        ignore(release.wait())
        events.push("worker cleanup done")
      })
      ignore(started.succeed(()))
      let blocker : @Async.Deferred[Unit, String] = @Async.Deferred::new()
      blocker.wait().to_outcome()
    })
    ignore(started.wait())
    // Replace with a second never-ending fiber
    let _ = handle.run(group, () => {
      let blocker : @Async.Deferred[Unit, String] = @Async.Deferred::new()
      blocker.wait().to_outcome()
    })

    let closing = group.spawn(() => {
      ignore(scope.close_sequential(Succeeded, 5_000))
    })
    @async.pause()
    ignore(release.succeed(()))
    closing.wait() catch {
      _ => ()
    }

    // Post-close run returns an interrupted fiber immediately without spawning
    let post = handle.run(group, () => @Concurrent.Outcome::Success(()))
    let post_out = post.wait() catch { _ => @Concurrent.Outcome::Failure("e") }
    assert_true(post_out is Interrupted(_))
  })
  assert_eq(events, ["worker cleanup done", "resource released"])
}

///|
async test "Effect v4 deep: FiberMap only_if_missing, generation-guarded first_failure, and owner-scope cleanup" {
  let events : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let scope = @Async.AsyncScope::new()
  ignore(
    scope.add_finalizer("resource", _ => {
      events.push("resource released")
      Ok(())
    }),
  )
  let fmap : @Async.FiberMap[String, Int32, String] = @Async.FiberMap::new(
    scope~,
  )

  @async.with_task_group(group => {
    let _ = fmap.run(group, "k", () => {
      defer @async.protect_from_cancel(() => {
        ignore(release.wait())
        events.push("worker cleanup done")
      })
      ignore(started.succeed(()))
      let blocker : @Async.Deferred[Int32, String] = @Async.Deferred::new()
      ignore(blocker.wait())
      @Concurrent.Outcome::Failure("stale-map-failure")
    })
    ignore(started.wait())

    // only_if_missing returns interrupted task while keeping "k" alive
    let skipped = fmap.run(
      group,
      "k",
      () => @Concurrent.Outcome::Success(99),
      only_if_missing=true,
    )
    assert_true(
      (skipped.wait() catch { _ => @Concurrent.Outcome::Failure("e") })
      is Interrupted(_),
    )

    // Replace "k" with a clean task -> stale failure must NOT poison map
    let _ = fmap.run(group, "k", () => {
      let blocker : @Async.Deferred[Int32, String] = @Async.Deferred::new()
      blocker.wait().to_outcome()
    })

    let closing = group.spawn(() => {
      ignore(scope.close_sequential(Succeeded, 5_000))
    })
    @async.pause()
    ignore(release.succeed(()))
    closing.wait() catch {
      _ => ()
    }
    assert_eq(fmap.size(), 0)
    assert_eq(fmap.join(), @Concurrent.Outcome::Success(()))
  })
  assert_eq(events, ["worker cleanup done", "resource released"])
}

///|
async test "Effect v4 deep: FiberSet clear detaches fibers from first_failure and owner-scope awaits teardown" {
  let events : Array[String] = []
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let scope = @Async.AsyncScope::new()
  ignore(
    scope.add_finalizer("outer-res", _ => {
      events.push("outer-res")
      Ok(())
    }),
  )
  let fset : @Async.FiberSet[Unit, String] = @Async.FiberSet::new(scope~)

  @async.with_task_group(group => {
    let _ = fset.run(group, () => {
      defer @async.protect_from_cancel(() => {
        ignore(release.wait())
        events.push("set-fiber-cleanup")
      })
      ignore(started.succeed(()))
      let blocker : @Async.Deferred[Unit, String] = @Async.Deferred::new()
      blocker.wait().to_outcome()
    })
    ignore(started.wait())
    assert_eq(fset.size(), 1)

    let closing = group.spawn(() => {
      ignore(scope.close_sequential(Succeeded, 5_000))
    })
    @async.pause()
    ignore(release.succeed(()))
    closing.wait() catch {
      _ => ()
    }
    assert_eq(fset.size(), 0)
    assert_eq(fset.join_all(), @Concurrent.Outcome::Success(()))
  })
  assert_eq(events, ["set-fiber-cleanup", "outer-res"])
}

///|
async test "Effect v4 deep: AsyncRcRef proactive TestClock TTL eviction, get_option, and owner-scope shutdown" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)
  let acquired : Ref[Int32] = { val: 0, }
  let released : Array[Int32] = []
  let owner = @Async.AsyncScope::new(clock=vclock)

  @async.with_task_group(group => {
    let rc : @Async.AsyncRcRef[Int32, String] = @Async.AsyncRcRef::new(
      () => {
        acquired.val = acquired.val + 1
        @Concurrent.Outcome::Success(acquired.val)
      },
      v => {
        released.push(v)
        Ok(())
      },
      idle_ttl_ms=500L,
      clock=vclock,
      group~,
      scope=owner,
    )

    // get_option does NOT trigger acquisition when unacquired
    let s0 = @Async.AsyncScope::new()
    assert_eq(rc.get_option(s0), @Concurrent.Outcome::Success(None))
    assert_eq(acquired.val, 0)
    ignore(s0.close_sequential(Succeeded, 1000))

    // Borrow and release -> idle timer armed for 500ms
    let s1 = @Async.AsyncScope::new()
    assert_eq(rc.get_scoped(s1), @Concurrent.Outcome::Success(1))
    assert_eq(rc.get_option(s1), @Concurrent.Outcome::Success(Some(1)))
    ignore(s1.close_sequential(Succeeded, 1000))
    assert_eq(rc.ref_count(), 0)
    assert_true(rc.is_acquired())

    for _ in 0..<4 {
      @async.pause()
    }
    // Advance 499ms: still cached
    ignore(tc.adjust(499L))
    @async.pause()
    assert_true(rc.is_acquired())
    assert_eq(released, [])

    // Advance final 1ms (500ms): PROACTIVELY evicted without manual evict_expired()!
    ignore(tc.adjust(1L))
    for _ in 0..<8 {
      @async.pause()
    }
    assert_false(rc.is_acquired())
    assert_eq(released, [1])

    // Re-acquire and close owner scope -> closes live resource and blocks future gets
    let s2 = @Async.AsyncScope::new()
    assert_eq(rc.get_scoped(s2), @Concurrent.Outcome::Success(2))
    ignore(owner.close_sequential(Succeeded, 1000))
    assert_eq(released, [1, 2])
    let post = rc.get_scoped(s2)
    assert_true(post is Interrupted(_))
    ignore(s2.close_sequential(Succeeded, 1000))
  })
}

///|
async test "Effect v4 deep: AsyncRcMap proactive TestClock TTL eviction, invalidated timer safety, and get_option" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let vclock = @Async.AsyncClock::from_test_clock(tc)
  let seq : Ref[Int32] = { val: 0, }
  let released : Array[Int32] = []

  @async.with_task_group(group => {
    let rmap : @Async.AsyncRcMap[String, Int32, String] = @Async.AsyncRcMap::new(
      _k => {
        seq.val = seq.val + 1
        @Concurrent.Outcome::Success(seq.val)
      },
      (_k, v) => {
        released.push(v)
        Ok(())
      },
      idle_ttl_ms=1_000L,
      clock=vclock,
      group~,
    )

    // get_option on absent key returns None without acquiring
    let s0 = @Async.AsyncScope::new()
    assert_eq(rmap.get_option(s0, "k"), @Concurrent.Outcome::Success(None))
    assert_eq(seq.val, 0)
    ignore(s0.close_sequential(Succeeded, 1000))

    // Borrow v1, release -> idle timer armed for 1000ms
    let s1 = @Async.AsyncScope::new()
    assert_eq(rmap.get_scoped(s1, "k"), @Concurrent.Outcome::Success(1))
    ignore(s1.close_sequential(Succeeded, 1000))
    for _ in 0..<4 {
      @async.pause()
    }
    ignore(tc.adjust(500L))
    @async.pause()

    // Re-borrow v1, invalidate "k", borrow v2, release v1 -> old timer MUST NOT evict v2!
    let s_old = @Async.AsyncScope::new()
    let s_new = @Async.AsyncScope::new()
    assert_eq(rmap.get_scoped(s_old, "k"), @Concurrent.Outcome::Success(1))
    assert_true(rmap.invalidate("k"))
    assert_eq(released, [])
    assert_eq(rmap.get_scoped(s_new, "k"), @Concurrent.Outcome::Success(2))
    ignore(s_old.close_sequential(Succeeded, 1000))
    assert_eq(released, [1])

    // Advancing 1000ms while s_new still borrows v2 leaves v2 intact
    ignore(tc.adjust(1_000L))
    @async.pause()
    let s_check = @Async.AsyncScope::new()
    assert_eq(
      rmap.get_option(s_check, "k"),
      @Concurrent.Outcome::Success(Some(2)),
    )
    ignore(s_check.close_sequential(Succeeded, 1000))
    ignore(s_new.close_sequential(Succeeded, 1000))
    assert_eq(released, [1])

    // Advancing 1000ms after v2 becomes idle proactively evicts v2!
    for _ in 0..<4 {
      @async.pause()
    }
    ignore(tc.adjust(1_000L))
    for _ in 0..<8 {
      @async.pause()
    }
    assert_false(rmap.contains("k"))
    assert_eq(released, [1, 2])
  })
}

///|
async test "Effect v4 deep: AsyncRcMap enforces ExceededCapacity when all capacity slots are actively borrowed" {
  let acquired : Array[String] = []
  let rmap : @Async.AsyncRcMap[String, String, String] = @Async.AsyncRcMap::new(
    k => {
      acquired.push(k)
      @Concurrent.Outcome::Success("val:" + k)
    },
    (_k, _v) => Ok(()),
    idle_ttl_ms=1_000L,
    capacity=2,
  )
  let s1 = @Async.AsyncScope::new()
  let s2 = @Async.AsyncScope::new()
  let s3 = @Async.AsyncScope::new()
  assert_eq(rmap.get_scoped(s1, "a"), @Concurrent.Outcome::Success("val:a"))
  assert_eq(rmap.get_scoped(s2, "b"), @Concurrent.Outcome::Success("val:b"))
  // Re-borrowing an existing key at capacity succeeds
  assert_eq(rmap.get_scoped(s3, "a"), @Concurrent.Outcome::Success("val:a"))
  // Requesting a 3rd distinct key while both "a" and "b" are actively borrowed fails with ExceededCapacity!
  let over = rmap.get_scoped(s3, "c")
  match over {
    Defect(d) => assert_true(d.message.contains("capacity"))
    other => fail("expected ExceededCapacity Defect, got \{other}")
  }
  assert_eq(acquired, ["a", "b"])
  assert_false(rmap.contains("c"))

  // Once "b" is released (idle), "c" evicts "b" and succeeds!
  ignore(s2.close_sequential(Succeeded, 1000))
  assert_eq(rmap.get_scoped(s3, "c"), @Concurrent.Outcome::Success("val:c"))
  assert_true(rmap.contains("c"))
  assert_false(rmap.contains("b"))
  ignore(s1.close_sequential(Succeeded, 1000))
  ignore(s3.close_sequential(Succeeded, 1000))
}

///|
async test "Effect v4 deep: ScopedRef set_async releases replacement and preserves old value when old finalizer fails" {
  let old_released : Ref[Int32] = { val: 0, }
  let rep_acquired : Ref[Int32] = { val: 0, }
  let rep_released : Ref[Int32] = { val: 0, }
  let owner = @Async.AsyncScope::new()

  let sref : @Async.ScopedRef[Int32, String] = match
    @Async.ScopedRef::from_acquire(owner, gen_scope => {
      ignore(
        gen_scope.add_finalizer("old-gen", _ => {
          old_released.val = old_released.val + 1
          Err("old-release-defect")
        }),
      )
      @Concurrent.Outcome::Success(0)
    }) {
    Success(r) => r
    _ => fail("unexpected ScopedRef::from_acquire failure")
  }

  let set_out = sref.set_async(gen_scope => {
    rep_acquired.val = rep_acquired.val + 1
    let v = rep_acquired.val
    ignore(
      gen_scope.add_finalizer("rep-gen", _ => {
        rep_released.val = rep_released.val + 1
        Ok(())
      }),
    )
    @Concurrent.Outcome::Success(v)
  })
  match set_out {
    Defect(d) => assert_true(d.message.contains("old-release-defect"))
    other => fail("expected Defect from old finalizer failure, got \{other}")
  }
  // Value stays 0 and the newly acquired replacement was already released!
  assert_eq(sref.get(), 0)
  assert_eq(old_released.val, 1)
  assert_eq(rep_acquired.val, 1)
  assert_eq(rep_released.val, 1)
  // Closing owner succeeds cleanly with 0 remaining cleanup failures
  assert_eq(owner.close_sequential(Succeeded, 1000), [])
}

///|
async test "Effect v4 deep: MultiSemaphore strict FIFO prevents small-permit barging and atomically_typed aborts immediately" {
  // 1. MultiSemaphore strict FIFO: 3 permits total, 2 held (1 available).
  //    Waiter A requests 3 permits (parks); Waiter B requests 1 permit (MUST park behind A, not barge!).
  let sem = @Async.MultiSemaphore::new(3)
  assert_true(sem.try_acquire(2))
  assert_eq(sem.available_permits(), 1)
  let order : Array[String] = []
  let a_parked : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let b_parked : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()

  @async.with_task_group(group => {
    let t_a = group.spawn(() => {
      ignore(a_parked.succeed(()))
      assert_true(sem.acquire(3))
      order.push("A-3")
      sem.release(3)
    })
    ignore(a_parked.wait())
    @async.pause()

    // try_acquire(1) MUST NOT barge while A-3 is parked!
    assert_false(sem.try_acquire(1))

    let t_b = group.spawn(() => {
      ignore(b_parked.succeed(()))
      assert_true(sem.acquire(1))
      order.push("B-1")
      sem.release(1)
    })
    ignore(b_parked.wait())
    @async.pause()
    // Even with 1 permit available, B-1 did NOT barge ahead of A-3!
    assert_eq(order, [])

    // Release remaining 2 permits (available = 3) -> A-3 runs FIRST, then B-1!
    sem.release(2)
    t_a.wait() catch {
      _ => ()
    }
    t_b.wait() catch {
      _ => ()
    }
  })
  assert_eq(order, ["A-3", "B-1"])
  assert_eq(sem.available_permits(), 3)

  // 2. Async::atomically_typed aborts immediately on attempt 1 (not spinning 1024 times)
  let attempts : Ref[Int32] = { val: 0, }
  let abort_exit : @Concurrent.Exit[Int32, String] = @Async.atomically_typed(tx => {
    attempts.val = attempts.val + 1
    tx.abort_tx()
    Ok(1)
  })
  assert_eq(attempts.val, 1)
  match abort_exit {
    ExitFailure(c) => assert_true(c.is_die_only())
    ExitSuccess(_) => fail("expected Exit::die on explicit abort")
  }
}
