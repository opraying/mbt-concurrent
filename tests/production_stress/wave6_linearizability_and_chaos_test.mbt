///|
async test "wave6 stress 1: STM multi-account conservation & TxReentrantLock contention (20 fibers, 500 transfers)" {
  let num_accounts = 8
  let initial_balance = 1000L
  let initial_sum = num_accounts.to_int64() * initial_balance
  let accounts : Array[@Stm.TxRef[Int64]] = []
  for _ in 0..<num_accounts {
    accounts.push(@Stm.TxRef::new(initial_balance))
  }
  let lock = @Stm.TxReentrantLock::new()
  let num_fibers = 20
  let ops_per_fiber = 25
  let completed_transfers : Ref[Int32] = { val: 0, }
  let or_else_fallbacks : Ref[Int32] = { val: 0, }
  let audit_snapshots : Ref[Int32] = { val: 0, }

  @async.with_task_group(group => {
    for fid in 0..<num_fibers {
      let owner_id = (fid + 1).to_uint64()
      group.spawn_bg(() => {
        let rng = @Concurrent.SimRng::make(
          (fid.to_int64() * 7919L + 104729L).reinterpret_as_uint64(),
        )
        for step in 0..<ops_per_fiber {
          let src_idx = rng.next_int(num_accounts)
          let mut dst_idx = rng.next_int(num_accounts - 1)
          if dst_idx >= src_idx {
            dst_idx += 1
          }
          let amount = (rng.next_int(250) + 1).to_int64()
          if step % 5 == 0 {
            // Periodic read-locked conservation audit while concurrent transfers execute
            let audit_out = @Async.atomically(tx => {
              match
                lock.with_read_lock(
                  tx,
                  () => {
                    let mut total = 0L
                    let mut all_non_neg = true
                    for acc in accounts {
                      let b = acc.get(tx)
                      if b < 0L {
                        all_non_neg = false
                      }
                      total += b
                    }
                    (total, all_non_neg)
                  },
                  owner_id~,
                ) {
                Some(pair) => pair
                None => {
                  tx.retry_tx()
                  (0L, false)
                }
              }
            })
            match audit_out {
              @Concurrent.Outcome::Success((total, ok)) => {
                assert_eq(total, initial_sum)
                assert_true(ok)
                audit_snapshots.val += 1
              }
              other => abort("unexpected STM audit outcome: \{other}")
            }
          }
          if step % 2 == 0 {
            // Transfer via @Async.atomically + TxReentrantLock write lock
            let out = @Async.atomically(tx => {
              match
                lock.with_write_lock(
                  tx,
                  () => {
                    let src_bal = accounts[src_idx].get(tx)
                    let xfer = if src_bal >= amount {
                      amount
                    } else if src_bal > 0L {
                      src_bal
                    } else {
                      0L
                    }
                    if xfer > 0L {
                      accounts[src_idx].set(tx, src_bal - xfer)
                      let dst_bal = accounts[dst_idx].get(tx)
                      accounts[dst_idx].set(tx, dst_bal + xfer)
                    }
                    xfer
                  },
                  owner_id~,
                ) {
                Some(x) => x
                None => {
                  tx.retry_tx()
                  0L
                }
              }
            })
            match out {
              @Concurrent.Outcome::Success(_) => completed_transfers.val += 1
              other =>
                abort("unexpected STM write-lock transfer outcome: \{other}")
            }
          } else {
            // Transfer via @Stm.or_else_watch with primary high-threshold branch & safe fallback
            let mut done = false
            let mut attempts = 0
            while !done && attempts < 64 {
              attempts += 1
              let (status, watch) = @Stm.or_else_watch(
                tx => {
                  // Primary: require full requested amount + extra headroom (triggers fallback often)
                  let src_bal = accounts[src_idx].get(tx)
                  if src_bal < amount + 600L {
                    tx.retry_tx()
                    false
                  } else {
                    accounts[src_idx].set(tx, src_bal - amount)
                    let dst_bal = accounts[dst_idx].get(tx)
                    accounts[dst_idx].set(tx, dst_bal + amount)
                    false
                  }
                },
                tx => {
                  // Fallback: transfer a smaller safe slice or reverse direction if dst has funds
                  let src_bal = accounts[src_idx].get(tx)
                  let dst_bal = accounts[dst_idx].get(tx)
                  let half = if amount / 2L > 0L { amount / 2L } else { 1L }
                  if src_bal >= half {
                    accounts[src_idx].set(tx, src_bal - half)
                    accounts[dst_idx].set(tx, dst_bal + half)
                  } else if dst_bal >= half {
                    accounts[dst_idx].set(tx, dst_bal - half)
                    accounts[src_idx].set(tx, src_bal + half)
                  }
                  true
                },
              )
              match status {
                @Stm.TxStatus::Committed(used_fallback) => {
                  if used_fallback {
                    or_else_fallbacks.val += 1
                  }
                  completed_transfers.val += 1
                  done = true
                }
                @Stm.TxStatus::Retry => {
                  let woken = @Async.Latch::new()
                  let unsub = watch.subscribe(() => ignore(woken.open()))
                  @async.pause()
                  unsub()
                }
                @Stm.TxStatus::Conflict | @Stm.TxStatus::Aborted =>
                  @async.pause()
              }
            }
            assert_true(done)
          }
          if step % 3 == 0 {
            @async.pause()
          }
        }
      })
    }
  })

  // Strict conservation and non-negativity across all 8 accounts
  assert_eq(completed_transfers.val, num_fibers * ops_per_fiber)
  assert_true(or_else_fallbacks.val > 0)
  assert_true(audit_snapshots.val > 0)

  let mut final_sum = 0L
  for acc in accounts {
    let bal = acc.unsafe_get()
    assert_true(bal >= 0L)
    assert_eq(acc.waiter_count(), 0)
    final_sum += bal
  }
  assert_eq(final_sum, initial_sum)

  // Verify lock is cleanly released with 0 held locks
  match @Stm.run_tx(tx => lock.locked(tx)) {
    @Stm.TxStatus::Committed(is_locked) => assert_false(is_locked)
    other => abort("unexpected lock check status: \{other}")
  }
}

///|
async test "wave6 stress 2: Stream + Channel backpressure & early take(k) finalizer accounting (0 leaks)" {
  let acquired_count : Ref[Int32] = { val: 0, }
  let release_counts : Map[Int32, Int32] = Map([])
  let next_res_id : Ref[Int32] = { val: 0, }

  let make_tracked_stream = (tag : Int32, items : Int32) => {
    @Stream.Stream::scoped_acquire_release(
      () => {
        next_res_id.val += 1
        let rid = next_res_id.val
        acquired_count.val += 1
        release_counts[rid] = 0
        @Concurrent.Outcome::Success(rid)
      },
      (rid, _exit) => {
        let prev = release_counts.get(rid).unwrap_or(0)
        release_counts[rid] = prev + 1
        Ok(())
      },
      resource="stream-res-\{tag}",
    ).flat_map(rid => {
      @Stream.Stream::unfold_async(0, i => {
        if i >= items {
          @Concurrent.Outcome::Success(None)
        } else {
          if i % 2 == 0 {
            @async.pause()
          }
          @Concurrent.Outcome::Success(Some(((tag, rid, i), i + 1)))
        }
      })
    })
  }

  // 1. Concurrent merge_all of 6 fast scoped-resource streams with small buffer + slow consumer + early take(12)
  let merged_sources : Array[@Stream.Stream[(Int32, Int32, Int32), String]] = []
  for p in 0..<6 {
    merged_sources.push(make_tracked_stream(p, 40))
  }
  let merged_out = @Stream.Stream::merge_all(merged_sources[:], buffer_size=2)
    .map_async(
      item => {
        @async.pause()
        @Concurrent.Outcome::Success(item)
      },
      max_concurrency=2,
    )
    .take(12)
    .run_collect()
  match merged_out {
    @Concurrent.Outcome::Success(items) => assert_eq(items.length(), 12)
    other => abort("merge_all early take failed: \{other}")
  }

  // 2. flat_map_concurrent(max_concurrency=4) spawning 24 scoped inner streams with early take(15)
  let outer_ids : Array[Int32] = []
  for i in 0..<24 {
    outer_ids.push(i)
  }
  let fm_out = @Stream.Stream::from_view(outer_ids[:], chunk_size=3)
    .flat_map_concurrent(
      id => make_tracked_stream(100 + id, 10),
      max_concurrency=4,
      buffer_size=2,
    )
    .take(15)
    .run_collect()
  match fm_out {
    @Concurrent.Outcome::Success(items) => assert_eq(items.length(), 15)
    other => abort("flat_map_concurrent early take failed: \{other}")
  }

  // 3. Channel::acquire_release bridged via Stream::from_channel + group_by + early take on groups & values
  let chan_stream : @Stream.Stream[Int32, String] = @Stream.Stream::from_channel(
    @Stream.Channel::acquire_release(
      () => {
        next_res_id.val += 1
        let rid = next_res_id.val
        acquired_count.val += 1
        release_counts[rid] = 0
        @Concurrent.Outcome::Success(rid)
      },
      (rid, _exit) => {
        let prev = release_counts.get(rid).unwrap_or(0)
        release_counts[rid] = prev + 1
        Ok(())
      },
      resource="channel-res",
    ).concat_map(_rid => {
      let vals : Array[Int32] = []
      for i in 0..<60 {
        vals.push(i)
      }
      @Stream.Stream::from_view(vals[:], chunk_size=4).to_channel()
    }),
  )
  let grouped_out = chan_stream
    .group_by(
      x => {
        if x % 5 == 0 {
          @async.pause()
        }
        @Concurrent.Outcome::Success((x % 4, x))
      },
      buffer_size=4,
    )
    .flat_map_concurrent(
      pair => {
        let (bucket, sub_stream) = pair
        sub_stream.take(3).map(v => (bucket, v))
      },
      max_concurrency=4,
      buffer_size=2,
    )
    .take(10)
    .run_collect()
  match grouped_out {
    @Concurrent.Outcome::Success(items) => assert_eq(items.length(), 10)
    other => abort("group_by early take failed: \{other}")
  }

  // Allow any finalizer handoff ticks to settle
  @async.pause()
  @async.pause()

  // Strictly assert EVERY acquired resource was released EXACTLY ONCE (0 leaks, 0 double-releases)!
  assert_true(acquired_count.val >= 10)
  assert_eq(release_counts.length(), acquired_count.val)
  for rid, count in release_counts {
    if count != 1 {
      fail("resource \{rid} released \{count} times (expected exactly 1)")
    }
  }
}

///|
async test "wave6 stress 3: ScopedCache + AsyncPool + CircuitBreaker + RateLimiter chaos (30 fibers, deterministic TestClock)" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = tc.as_clock()
  let aclk = @Async.AsyncClock::from_test_clock(tc)

  let pool_created : Ref[Int32] = { val: 0, }
  let pool_destroyed : Ref[Int32] = { val: 0, }
  let pool : @State.AsyncPool[Int32, String] = @State.AsyncPool::new(
    max_size=6,
    clock=Some(clock),
    acquire=() => {
      @async.pause()
      pool_created.val += 1
      @Concurrent.Outcome::Success(pool_created.val)
    },
    destroy=_conn => pool_destroyed.val += 1,
  )

  let cache_res_acquired : Ref[Int32] = { val: 0, }
  let cache_res_released : Ref[Int32] = { val: 0, }
  let lookup_seq : Ref[Int32] = { val: 0, }
  let scoped_cache : @State.ScopedCache[String, Int32, String] = @State.ScopedCache::make(
    capacity=6,
    ttl=@Concurrent.Duration::millis(400L),
    clock=Some(clock),
    lookup=(key, entry_scope) => {
      lookup_seq.val += 1
      let seq = lookup_seq.val
      @async.pause()
      if seq % 7 == 0 {
        return @Concurrent.Outcome::Failure("transient-lookup-error:\{key}")
      }
      match
        entry_scope.acquire_release(
          "cache-entry-\{key}-\{seq}",
          () => {
            cache_res_acquired.val += 1
            @Concurrent.Outcome::Success(seq)
          },
          (_v, _exit) => {
            cache_res_released.val += 1
            Ok(())
          },
        ) {
        @Concurrent.Outcome::Success(v) => @Concurrent.Outcome::Success(v)
        other => other
      }
    },
  )

  let breaker = @Resilience.CircuitBreaker::make(
    max_failures=3,
    reset_timeout=@Concurrent.Duration::millis(200L),
    half_open_max_calls=2,
    clock~,
  )
  let limiter = @Resilience.RateLimiter::new(
    @Resilience.RateLimitPolicy::TokenBucket(capacity=8, refill_per_sec=40.0),
    clock~,
    async_clock=aclk,
  )

  // Phase 1: Deterministic CircuitBreaker Open -> HalfOpen -> Closed lifecycle via TestClock
  for _ in 0..<3 {
    let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = breaker.protect_async(() => {
        @Concurrent.Outcome::Failure("upstream-503")
      },
    )
    assert_true(
      r is @Concurrent.Outcome::Failure(@Resilience.BreakerError::Inner(_)),
    )
  }
  assert_true(breaker.is_open())
  let open_rej : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = breaker.protect_async(() => {
      @Concurrent.Outcome::Success(1)
    },
  )
  assert_true(
    open_rej
    is @Concurrent.Outcome::Failure(@Resilience.BreakerError::CircuitOpen(_)),
  )
  // Advance deterministic TestClock past reset_timeout (200ms) -> probes recover to Closed
  ignore(tc.adjust(250L))
  for _ in 0..<2 {
    let probe : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = breaker.protect_async(() => {
        @Concurrent.Outcome::Success(42)
      },
    )
    assert_eq(probe, @Concurrent.Outcome::Success(42))
  }
  assert_true(breaker.is_closed())

  // Phase 2: 30 concurrent fibers exercising ScopedCache + AsyncPool + CircuitBreaker + RateLimiter + mid-flight cancellations
  let throttled_count : Ref[Int32] = { val: 0, }
  let succeeded_ops : Ref[Int32] = { val: 0, }
  let keys = ["k0", "k1", "k2", "k3", "k4", "k5", "k6", "k7"]

  @async.with_task_group(group => {
    // 20 normal chaos worker fibers
    for fid in 0..<20 {
      group.spawn_bg(() => {
        for step in 0..<8 {
          let key = keys[(fid + step) % keys.length()]
          if !limiter.try_acquire() {
            throttled_count.val += 1
            // Deterministically advance virtual time so tokens refill without wall-clock sleeps
            ignore(tc.adjust(35L))
          }
          let scope = @Async.AsyncScope::new()
          let res = scope.use_(s => {
            match scoped_cache.get_scoped(key, s) {
              @Concurrent.Outcome::Success(val) => {
                let p_out = breaker.protect_async(() => {
                  pool.with_item(
                    conn => {
                      @async.pause()
                      if (fid + step) % 11 == 0 {
                        @Concurrent.Outcome::Failure("worker-transient-fail")
                      } else {
                        @Concurrent.Outcome::Success(conn + val)
                      }
                    },
                    invalidate_on_error=(fid + step) % 22 == 0,
                  )
                })
                match p_out {
                  @Concurrent.Outcome::Success(v) => {
                    succeeded_ops.val += 1
                    @Concurrent.Outcome::Success(v)
                  }
                  @Concurrent.Outcome::Failure(
                    @Resilience.BreakerError::CircuitOpen(_),
                  ) => {
                    ignore(tc.adjust(210L))
                    @Concurrent.Outcome::Failure("breaker-open")
                  }
                  _ => @Concurrent.Outcome::Failure("op-failed")
                }
              }
              _ => @Concurrent.Outcome::Failure("cache-failed")
            }
          })
          ignore(res)
          if step % 3 == 0 {
            ignore(tc.adjust(60L))
            @async.pause()
          }
        }
      })
    }

    // 10 cancellation-chaos fibers that acquire ScopedCache leases and AsyncPool items and get cancelled mid-flight!
    for wave in 0..<2 {
      @async.with_task_group(cancel_grp => {
        for cid in 0..<5 {
          cancel_grp.spawn_bg(() => {
            let key = keys[(wave * 3 + cid) % keys.length()]
            let scope = @Async.AsyncScope::new()
            let cancel_res : @Concurrent.Outcome[Unit, String] = scope.use_(s => {
              ignore(scoped_cache.get_scoped(key, s))
              ignore(pool.get_scoped(s))
              // Hold lease and pool checkout across yield so outer return_immediately cancels us mid-flight
              @async.pause()
              @async.pause()
              @async.pause()
              @Concurrent.Outcome::Success(())
            })
            ignore(cancel_res)
          })
        }
        @async.pause()
        cancel_grp.return_immediately()
      })
    }
  })

  // Assert CircuitBreaker saw transitions, RateLimiter throttled, and workers made strong progress
  assert_true(succeeded_ops.val >= 40)
  assert_true(throttled_count.val >= 1)
  assert_true(breaker.transitions().length() >= 3)

  // Assert AsyncPool active/in_use/creating/waiters strictly returned to 0!
  let pstats = pool.stats()
  assert_eq(pstats.in_use, 0)
  assert_eq(pstats.creating, 0)
  assert_eq(pstats.pending_waiters, 0)

  // Assert ScopedCache in_flight is 0 and closing releases 100% of acquired entry scopes (proving all lease ref-counts == 0!)
  assert_eq(scoped_cache.stats().in_flight, 0)
  ignore(scoped_cache.close())
  assert_true(cache_res_acquired.val > 0)
  assert_eq(cache_res_released.val, cache_res_acquired.val)

  // Shutdown pool and assert every created connection was destroyed with 0 leaks
  ignore(pool.shutdown())
  let pstats_after = pool.stats()
  assert_eq(pstats_after.idle, 0)
  assert_eq(pstats_after.in_use, 0)
  assert_eq(pool_destroyed.val, pool_created.val)
}

///|
async test "wave6 stress 4: FiberHandle / FiberMap / FiberSet + AsyncScope nested cancellation storm (100 cycles + LIFO)" {
  let live_handle : Ref[Int32] = { val: 0, }
  let live_map : Ref[Int32] = { val: 0, }
  let live_set : Ref[Int32] = { val: 0, }
  let finalizer_log : Array[String] = []

  @async.with_task_group(group => {
    // 1. FiberHandle: 100 rapid replace / interrupt / join cycles
    let handle : @Async.FiberHandle[Int32, String] = @Async.FiberHandle::new()
    for i in 0..<100 {
      let wait_prev = i % 2 == 0
      ignore(
        handle.run(
          group,
          () => {
            live_handle.val += 1
            defer {
              live_handle.val -= 1
            }
            @async.pause()
            if i % 3 == 0 {
              @async.pause()
            }
            @Concurrent.Outcome::Success(i)
          },
          wait_previous=wait_prev,
        ),
      )
      if i % 10 == 9 && i < 99 {
        ignore(handle.cancel_and_wait())
      } else if i % 7 == 0 && i < 99 {
        ignore(handle.join())
      }
    }
    assert_true(handle.cancel_and_wait())
    assert_true(handle.await_idle())
    assert_eq(handle.in_flight_count(), 0)
    assert_false(handle.is_active())
    assert_eq(live_handle.val, 0)

    // 2. FiberMap: 100 rapid keyed replace / remove_and_wait / join cycles across 8 keys
    let fmap : @Async.FiberMap[String, Int32, String] = @Async.FiberMap::new()
    for i in 0..<100 {
      let key = "slot-\{i % 8}"
      ignore(
        fmap.run(
          group,
          key,
          () => {
            live_map.val += 1
            defer {
              live_map.val -= 1
            }
            @async.pause()
            if i % 4 == 0 {
              @async.pause()
            }
            @Concurrent.Outcome::Success(i)
          },
          wait_previous=i % 2 == 0,
        ),
      )
      if i % 9 == 0 {
        ignore(fmap.remove_and_wait("slot-\{(i + 3) % 8}"))
      } else if i % 25 == 24 {
        ignore(fmap.clear())
        assert_true(fmap.await_empty())
      }
    }
    assert_eq(fmap.join(), @Concurrent.Outcome::Success(()))
    assert_true(fmap.await_empty())
    assert_eq(fmap.size(), 0)
    assert_eq(fmap.in_flight_count(), 0)
    assert_eq(live_map.val, 0)

    // 3. FiberSet + nested AsyncScope cascade storm verifying zero zombies and exact LIFO finalizer order
    // Acquire outer resources -> fork mid -> acquire mid resources -> fork leaf -> acquire leaf resources
    let outer_scope = @Async.AsyncScope::new()
    for k in 0..<4 {
      let idx = k
      assert_true(
        outer_scope.add_finalizer("outer-\{idx}", _ => {
          finalizer_log.push("outer-\{idx}")
          Ok(())
        })
        is Ok(_),
      )
    }
    let mid_scope = match outer_scope.fork() {
      Ok(s) => s
      Err(e) => abort("outer_scope.fork failed: \{e}")
    }
    for k in 0..<4 {
      let idx = k
      assert_true(
        mid_scope.add_finalizer("mid-\{idx}", _ => {
          finalizer_log.push("mid-\{idx}")
          Ok(())
        })
        is Ok(_),
      )
    }
    let leaf_scope = match mid_scope.fork() {
      Ok(s) => s
      Err(e) => abort("mid_scope.fork failed: \{e}")
    }
    for k in 0..<4 {
      let idx = k
      assert_true(
        leaf_scope.add_finalizer("leaf-\{idx}", _ => {
          finalizer_log.push("leaf-\{idx}")
          Ok(())
        })
        is Ok(_),
      )
    }

    let fset : @Async.FiberSet[Int32, String] = @Async.FiberSet::new(
      scope=leaf_scope,
    )
    let scoped_handle : @Async.FiberHandle[Int32, String] = @Async.FiberHandle::new(
      scope=mid_scope,
    )
    let scoped_map : @Async.FiberMap[String, Int32, String] = @Async.FiberMap::new(
      scope=mid_scope,
    )

    // Storm 100 fibers into FiberSet with mid-storm clears & joins
    for i in 0..<100 {
      ignore(
        fset.run(group, () => {
          live_set.val += 1
          defer {
            live_set.val -= 1
          }
          @async.pause()
          @async.pause()
          @Concurrent.Outcome::Success(i)
        }),
      )
      if i % 20 == 19 && i < 80 {
        ignore(fset.clear())
        assert_true(fset.await_empty())
      }
    }
    // Also leave live fibers attached to mid_scope's FiberHandle and FiberMap when outer_scope closes!
    ignore(
      scoped_handle.run(group, () => {
        live_handle.val += 1
        defer {
          live_handle.val -= 1
        }
        let never = @Async.Latch::new()
        ignore(never.wait())
        @Concurrent.Outcome::Success(1)
      }),
    )
    ignore(
      scoped_map.run(group, "pinned", () => {
        live_map.val += 1
        defer {
          live_map.val -= 1
        }
        let never = @Async.Latch::new()
        ignore(never.wait())
        @Concurrent.Outcome::Success(2)
      }),
    )
    @async.pause()

    // Closing outer_scope cascades to mid_scope and leaf_scope, cancelling all scoped fibers and running finalizers in strict LIFO order
    let cleanup_failures = outer_scope.close_sequential(
      @Concurrent.ExitStatus::Succeeded,
      1000,
    )
    assert_eq(cleanup_failures.length(), 0)
    assert_true(fset.await_empty())
    assert_true(scoped_handle.await_idle())
    assert_true(scoped_map.await_empty())
    assert_eq(fset.size(), 0)
    assert_eq(fset.in_flight_count(), 0)
    assert_eq(scoped_handle.in_flight_count(), 0)
    assert_eq(scoped_map.in_flight_count(), 0)
  })

  // Zero zombie fibers across all 3 registries
  assert_eq(live_handle.val, 0)
  assert_eq(live_map.val, 0)
  assert_eq(live_set.val, 0)

  // Verify exact LIFO ordering across nested scopes: leaf(3..0) -> mid(3..0) -> outer(3..0)
  assert_eq(finalizer_log, [
    "leaf-3", "leaf-2", "leaf-1", "leaf-0", "mid-3", "mid-2", "mid-1", "mid-0", "outer-3",
    "outer-2", "outer-1", "outer-0",
  ])
}
