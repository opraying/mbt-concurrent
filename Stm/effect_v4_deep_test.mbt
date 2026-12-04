///|
test "Effect v4 deep: exec_tx_journal_typed distinguishes explicit Aborted from Conflict" {
  let r = @Stm.TxRef::new(10)
  let out : @Stm.TxOutcome[Int32, String] = @Stm.run_tx_typed(tx => {
    r.set(tx, 999)
    tx.abort_tx()
    Ok(999)
  })
  assert_eq(out, @Stm.TxOutcome::Aborted)
  assert_eq(r.unsafe_get(), 10)
  assert_eq(r.version(), 0UL)

  // Contrast with optimistic Conflict when concurrent isolated tx mutates a read ref
  let conflict_out : @Stm.TxOutcome[Int32, String] = @Stm.run_tx_typed(tx => {
    let v = r.get(tx)
    ignore(@Stm.run_tx_isolated(other => r.set(other, 42)))
    r.set(tx, v + 1)
    Ok(v)
  })
  assert_eq(conflict_out, @Stm.TxOutcome::Conflict)
  assert_eq(r.unsafe_get(), 42)
}

///|
test "Effect v4 deep: nested or_else_watch propagates Conflict from left and right branches to parent_tx" {
  let a = @Stm.TxRef::new(1)
  let b = @Stm.TxRef::new(2)
  let c = @Stm.TxRef::new(3)

  // Left branch conflicts inside parent_tx -> parent_tx MUST report Conflict (not commit stale state!)
  let parent_left_conflict = @Stm.run_tx(parent_tx => {
    parent_tx.set(c, 99)
    let inner = @Stm.or_else(
      ltx => {
        let v = ltx.get(a)
        ignore(@Stm.run_tx_isolated(other => other.set(a, 10)))
        v
      },
      rtx => rtx.get(b),
    )
    (inner, parent_tx.get(c))
  })
  assert_eq(parent_left_conflict, @Stm.TxStatus::Conflict)
  assert_eq(c.unsafe_get(), 3)

  // Right branch conflicts inside parent_tx after left retries -> parent_tx MUST report Conflict!
  let parent_right_conflict = @Stm.run_tx(parent_tx => {
    parent_tx.set(c, 100)
    let inner = @Stm.or_else(
      ltx => {
        ignore(ltx.get(a))
        ltx.retry_tx()
        0
      },
      rtx => {
        let v = rtx.get(b)
        ignore(@Stm.run_tx_isolated(other => other.set(b, 20)))
        v
      },
    )
    (inner, parent_tx.get(c))
  })
  assert_eq(parent_right_conflict, @Stm.TxStatus::Conflict)
  assert_eq(c.unsafe_get(), 3)
}

///|
test "Effect v4 deep: nested or_else_typed_watch propagates Conflict and merges RetryWatches without duplicate waiters" {
  let a = @Stm.TxRef::new(1)
  let b = @Stm.TxRef::new(2)
  let c = @Stm.TxRef::new(3)

  // Propagate Conflict from right branch to enclosing run_tx_typed
  let inner_seen : Ref[@Stm.TxOutcome[Int32, String]?] = { val: None, }
  let parent_typed : @Stm.TxOutcome[Int32, String] = @Stm.run_tx_typed(ptx => {
    ptx.set(c, 77)
    let inner : @Stm.TxOutcome[Int32, String] = @Stm.or_else_typed(
      ltx => {
        ignore(ltx.get(a))
        ltx.retry_tx()
        Ok(0)
      },
      rtx => {
        let v = rtx.get(b)
        ignore(@Stm.run_tx_isolated(other => other.set(b, 22)))
        Ok(v)
      },
    )
    inner_seen.val = Some(inner)
    Ok(ptx.get(c))
  })
  assert_eq(inner_seen.val, Some(@Stm.TxOutcome::Conflict))
  assert_eq(parent_typed, @Stm.TxOutcome::Conflict)
  assert_eq(c.unsafe_get(), 3)

  // Both retry -> combined watch deduplicates shared ref and wakes on either branch ref
  let (st, watch) : (@Stm.TxOutcome[Int32, String], @Stm.RetryWatch) = @Stm.or_else_typed_watch(
    ltx => {
      ignore(ltx.get(a))
      ltx.retry_tx()
      Ok(0)
    },
    rtx => {
      ignore(rtx.get(a))
      ignore(rtx.get(b))
      rtx.retry_tx()
      Ok(0)
    },
  )
  assert_eq(st, @Stm.TxOutcome::Retry)
  let woke : Ref[Int32] = { val: 0, }
  let unsub = watch.subscribe(() => woke.val = woke.val + 1)
  assert_eq(a.waiter_count(), 1)
  assert_eq(b.waiter_count(), 1)
  ignore(@Stm.run_tx(tx => tx.set(a, 50)))
  assert_eq(woke.val, 1)
  assert_eq(a.waiter_count(), 0)
  assert_eq(b.waiter_count(), 0)
  unsub()
}

///|
test "Effect v4 deep: nested or_else_watch inside parent tx merges both branch read sets" {
  let a = @Stm.TxRef::new(0)
  let b = @Stm.TxRef::new(0)
  let (outer_st, outer_watch) = @Stm.run_tx_watch(ptx => {
    let (inner_st, _) = @Stm.or_else_watch(
      ltx => {
        let v = ltx.get(a)
        if v == 0 {
          ltx.retry_tx()
        }
        v
      },
      rtx => {
        let v = rtx.get(b)
        if v == 0 {
          rtx.retry_tx()
        }
        v
      },
    )
    if inner_st is Retry {
      ptx.retry_tx()
    }
    0
  })
  assert_eq(outer_st, @Stm.TxStatus::Retry)
  let woke : Ref[Int32] = { val: 0, }
  let unsub = outer_watch.subscribe(() => woke.val = woke.val + 1)
  assert_eq(a.waiter_count(), 1)
  assert_eq(b.waiter_count(), 1)
  ignore(@Stm.run_tx(tx => tx.set(b, 9)))
  assert_eq(woke.val, 1)
  assert_eq(a.waiter_count(), 0)
  assert_eq(b.waiter_count(), 0)
  unsub()
}

///|
test "Effect v4 deep: TxReentrantLock owner-scoped reentrant read and write depths" {
  let lock = @Stm.TxReentrantLock::new()
  let st = @Stm.run_tx(tx => {
    let r1 = lock.acquire_read(tx, owner_id=10UL)
    let r2 = lock.acquire_read(tx, owner_id=10UL)
    let d1 = lock.read_locks_for(tx, 10UL)
    let d_other = lock.read_locks_for(tx, 20UL)
    ignore(lock.release_read(tx, owner_id=10UL))
    let d2 = lock.read_locks_for(tx, 10UL)
    ignore(lock.release_read(tx, owner_id=10UL))
    let d3 = lock.read_locks_for(tx, 10UL)

    let w1 = lock.acquire_write(tx, owner_id=10UL)
    let w2 = lock.acquire_write(tx, owner_id=10UL)
    let wd1 = lock.write_locks_for(tx, 10UL)
    let wd_other = lock.write_locks_for(tx, 20UL)
    ignore(lock.release_write(tx, owner_id=10UL))
    let wd2 = lock.write_locks_for(tx, 10UL)
    ignore(lock.release_write(tx, owner_id=10UL))
    let wd3 = lock.write_locks_for(tx, 10UL)
    (r1, r2, d1, d_other, d2, d3, w1, w2, wd1, wd_other, wd2, wd3)
  })
  assert_eq(st, @Stm.TxStatus::Committed((1, 2, 2, 0, 1, 0, 1, 2, 2, 0, 1, 0)))
}

///|
test "Effect v4 deep: TxReentrantLock reader-to-writer upgrade succeeds for sole reader and blocks with other readers" {
  let lock = @Stm.TxReentrantLock::new()
  // Owner 1 and Owner 2 both hold read locks
  assert_eq(
    @Stm.run_tx(tx => {
      (lock.acquire_read(tx, owner_id=1UL), lock.acquire_read(tx, owner_id=2UL))
    }),
    @Stm.TxStatus::Committed((1, 1)),
  )

  // Owner 1 cannot upgrade while Owner 2 holds a read lock
  assert_eq(
    @Stm.run_tx(tx => lock.try_acquire_write(tx, owner_id=1UL)),
    @Stm.TxStatus::Committed(false),
  )
  let (up_st, up_watch) = @Stm.run_tx_watch(tx => {
    lock.acquire_write(tx, owner_id=1UL)
  })
  assert_eq(up_st, @Stm.TxStatus::Retry)
  let woke : Ref[Int32] = { val: 0, }
  let unsub = up_watch.subscribe(() => woke.val = woke.val + 1)

  // Owner 2 releases -> Owner 1 wakes and upgrades to write lock cleanly!
  ignore(@Stm.run_tx(tx => lock.release_read(tx, owner_id=2UL)))
  assert_eq(woke.val, 1)
  unsub()

  assert_eq(
    @Stm.run_tx(tx => {
      let ok = lock.acquire_write(tx, owner_id=1UL)
      let other_r = lock.try_acquire_read(tx, owner_id=2UL)
      (ok, other_r, lock.write_locks_for(tx, 1UL), lock.read_locks_for(tx, 1UL))
    }),
    @Stm.TxStatus::Committed((1, false, 1, 1)),
  )

  // Clean release of both write and read locks unlocks completely
  ignore(
    @Stm.run_tx(tx => {
      ignore(lock.release_write(tx, owner_id=1UL))
      ignore(lock.release_read(tx, owner_id=1UL))
    }),
  )
  assert_eq(@Stm.run_tx(tx => lock.locked(tx)), @Stm.TxStatus::Committed(false))
}

///|
test "Effect v4 deep: TxReentrantLock writer-to-reader downgrade holds read lock and wakes writers only when total_readers == 0" {
  let lock = @Stm.TxReentrantLock::new()
  // Owner 1 acquires write lock then downgrades by acquiring read lock
  assert_eq(
    @Stm.run_tx(tx => {
      let w = lock.acquire_write(tx, owner_id=1UL)
      let r = lock.acquire_read(tx, owner_id=1UL)
      (w, r, lock.write_locks(tx), lock.read_locks(tx))
    }),
    @Stm.TxStatus::Committed((1, 1, 1, 1)),
  )

  // Release write lock -> still read-locked by Owner 1; another writer CANNOT acquire!
  ignore(@Stm.run_tx(tx => lock.release_write(tx, owner_id=1UL)))
  assert_eq(
    @Stm.run_tx(tx => {
      (
        lock.write_locked(tx),
        lock.read_locked(tx),
        lock.read_locks(tx),
        lock.try_acquire_write(tx, owner_id=2UL),
        lock.try_acquire_read(tx, owner_id=3UL),
      )
    }),
    @Stm.TxStatus::Committed((false, true, 1, false, true)),
  )

  // Owner 2 waits for write; releasing Owner 1's read still leaves Owner 3 holding read (total_readers == 1)
  ignore(@Stm.run_tx(tx => lock.release_read(tx, owner_id=1UL)))
  assert_eq(
    @Stm.run_tx(tx => {
      (lock.read_locks(tx), lock.try_acquire_write(tx, owner_id=2UL))
    }),
    @Stm.TxStatus::Committed((1, false)),
  )

  // Releasing final reader (Owner 3) brings total_readers to 0 -> Owner 2 can now acquire write
  ignore(@Stm.run_tx(tx => lock.release_read(tx, owner_id=3UL)))
  assert_eq(
    @Stm.run_tx(tx => lock.acquire_write(tx, owner_id=2UL)),
    @Stm.TxStatus::Committed(1),
  )
  ignore(@Stm.run_tx(tx => lock.release_write(tx, owner_id=2UL)))
  assert_eq(@Stm.run_tx(tx => lock.locked(tx)), @Stm.TxStatus::Committed(false))
}

///|
test "Effect v4 deep: TxReentrantLock concurrent readers block writers until all readers release" {
  let lock = @Stm.TxReentrantLock::new()
  assert_eq(
    @Stm.run_tx(tx => {
      (
        lock.acquire_read(tx, owner_id=1UL),
        lock.acquire_read(tx, owner_id=2UL),
        lock.acquire_read(tx, owner_id=3UL),
        lock.read_locks(tx),
        lock.try_acquire_write(tx, owner_id=4UL),
      )
    }),
    @Stm.TxStatus::Committed((1, 1, 1, 3, false)),
  )
  ignore(
    @Stm.run_tx(tx => {
      ignore(lock.release_read(tx, owner_id=1UL))
      ignore(lock.release_read(tx, owner_id=2UL))
    }),
  )
  assert_eq(
    @Stm.run_tx(tx => lock.try_acquire_write(tx, owner_id=4UL)),
    @Stm.TxStatus::Committed(false),
  )
  ignore(@Stm.run_tx(tx => lock.release_read(tx, owner_id=3UL)))
  assert_eq(
    @Stm.run_tx(tx => lock.try_acquire_write(tx, owner_id=4UL)),
    @Stm.TxStatus::Committed(true),
  )
}

///|
test "Effect v4 deep: TxQueue take and poll honor cause_ref on fail and wake parked RetryWatch" {
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::bounded(4)
  // Parked take on empty queue returns Retry and watches cause_ref
  let (st, watch) = @Stm.run_tx_watch(tx => q.take(tx))
  assert_eq(st, @Stm.TxStatus::Retry)
  let woke : Ref[Int32] = { val: 0, }
  let unsub = watch.subscribe(() => woke.val = woke.val + 1)

  // Failing the queue immediately wakes parked take
  assert_eq(
    @Stm.run_tx(tx => q.fail(tx, "upstream-reset")),
    @Stm.TxStatus::Committed(true),
  )
  assert_eq(woke.val, 1)
  unsub()

  // take and poll return None without retrying; take_exit / poll_exit surface the Cause
  assert_eq(@Stm.run_tx(tx => q.take(tx)), @Stm.TxStatus::Committed(None))
  assert_eq(@Stm.run_tx(tx => q.poll(tx)), @Stm.TxStatus::Committed(None))
  assert_eq(
    @Stm.run_tx(tx => q.take_exit(tx)),
    @Stm.TxStatus::Committed(Some(@Concurrent.Exit::fail("upstream-reset"))),
  )
  assert_eq(
    @Stm.run_tx(tx => q.poll_exit(tx)),
    @Stm.TxStatus::Committed(Some(@Concurrent.Exit::fail("upstream-reset"))),
  )
}

///|
test "Effect v4 deep: TxQueue fail_cause drains buffered items then surfaces lossless Cause via take_exit and poll_exit" {
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::bounded(4)
  let cause : @Concurrent.Cause[String] = @Concurrent.Cause::fail("disk-full").append_reason(
    Die({ message: "io-panic", location: "txq", }),
  )
  ignore(
    @Stm.run_tx(tx => {
      ignore(q.offer(tx, 10))
      ignore(q.offer(tx, 20))
      ignore(q.fail_cause(tx, cause))
    }),
  )
  // First two pops drain buffered items cleanly
  assert_eq(
    @Stm.run_tx(tx => q.take_exit(tx)),
    @Stm.TxStatus::Committed(Some(@Concurrent.Exit::succeed(10))),
  )
  assert_eq(
    @Stm.run_tx(tx => q.is_shutdown(tx)),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(
    @Stm.run_tx(tx => q.poll_exit(tx)),
    @Stm.TxStatus::Committed(Some(@Concurrent.Exit::succeed(20))),
  )
  // Final pop transitioned shutdown_ref to true and subsequent take_exit/poll_exit surface cause
  assert_eq(
    @Stm.run_tx(tx => (q.is_done(tx), q.is_shutdown(tx))),
    @Stm.TxStatus::Committed((true, true)),
  )
  assert_eq(
    @Stm.run_tx(tx => q.take_exit(tx)),
    @Stm.TxStatus::Committed(Some(@Concurrent.Exit::fail_cause(cause))),
  )
  assert_eq(
    @Stm.run_tx(tx => q.poll_exit(tx)),
    @Stm.TxStatus::Committed(Some(@Concurrent.Exit::fail_cause(cause))),
  )
}

///|
test "Effect v4 deep: TxQueue interrupt drains buffered items and records Interrupt cause" {
  let q : @Stm.TxQueue[String] = @Stm.TxQueue::unbounded()
  ignore(
    @Stm.run_tx(tx => {
      ignore(q.offer(tx, "last"))
      ignore(q.interrupt(tx, reason=UserRequested("stop-stream")))
    }),
  )
  assert_eq(
    @Stm.run_tx(tx => q.offer(tx, "rejected")),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(
    @Stm.run_tx(tx => q.take(tx)),
    @Stm.TxStatus::Committed(Some("last")),
  )
  assert_eq(
    @Stm.run_tx(tx => q.is_shutdown(tx)),
    @Stm.TxStatus::Committed(true),
  )
  match @Stm.run_tx(tx => q.take_exit(tx)) {
    Committed(Some(ExitFailure(c))) => {
      assert_true(c.has_interrupt())
      assert_eq(
        c.find_interrupt(),
        Some(@Concurrent.CancelReason::UserRequested("stop-stream")),
      )
    }
    other => fail("expected Interrupt cause from take_exit, got \{other}")
  }
}

///|
test "Effect v4 deep: TxDeferred single-settlement and RetryWatch wakeup on await_tx" {
  let d : @Stm.TxDeferred[Int32, String] = @Stm.TxDeferred::new()
  assert_eq(@Stm.run_tx(tx => d.poll(tx)), @Stm.TxStatus::Committed(None))
  assert_eq(@Stm.run_tx(tx => d.is_done(tx)), @Stm.TxStatus::Committed(false))

  let (st, watch) = @Stm.run_tx_watch(tx => d.await_tx(tx))
  assert_eq(st, @Stm.TxStatus::Retry)
  let woke : Ref[Int32] = { val: 0, }
  let unsub = watch.subscribe(() => woke.val = woke.val + 1)

  // First completion wins; subsequent completions return false without overwriting
  assert_eq(
    @Stm.run_tx(tx => {
      let first = d.succeed(tx, 42)
      let second = d.fail(tx, "ignored")
      (first, second, d.is_done(tx), d.poll(tx))
    }),
    @Stm.TxStatus::Committed((true, false, true, Some(Ok(42)))),
  )
  assert_eq(woke.val, 1)
  unsub()
  assert_eq(
    @Stm.run_tx(tx => d.await_tx(tx)),
    @Stm.TxStatus::Committed(Some(Ok(42))),
  )
}

///|
test "Effect v4 deep: TxPubSub multi-subscriber fan-out, late subscriber isolation, and shutdown" {
  let bus : @Stm.TxPubSub[String] = @Stm.TxPubSub::bounded(8)
  let sub1 = match @Stm.run_tx(tx => bus.subscribe(tx)) {
    Committed(s) => s
    _ => fail("subscribe failed")
  }
  let sub2 = match @Stm.run_tx(tx => bus.subscribe(tx)) {
    Committed(s) => s
    _ => fail("subscribe failed")
  }
  assert_eq(
    @Stm.run_tx(tx => bus.publish_all(tx, ["m1", "m2"][:])),
    @Stm.TxStatus::Committed(true),
  )

  // Late subscriber does NOT receive earlier published messages
  let sub3 = match @Stm.run_tx(tx => bus.subscribe(tx)) {
    Committed(s) => s
    _ => fail("subscribe failed")
  }
  assert_eq(
    @Stm.run_tx(tx => bus.publish(tx, "m3")),
    @Stm.TxStatus::Committed(true),
  )
  assert_eq(
    @Stm.run_tx(tx => {
      (
        sub1.recv(tx),
        sub1.recv(tx),
        sub1.recv(tx),
        sub2.recv(tx),
        sub3.recv(tx),
      )
    }),
    @Stm.TxStatus::Committed(
      (Some("m1"), Some("m2"), Some("m3"), Some("m1"), Some("m3")),
    ),
  )

  // Shutdown wakes parked subscriber without retrying
  let (wait_st, wait_watch) = @Stm.run_tx_watch(tx => sub3.recv(tx))
  assert_eq(wait_st, @Stm.TxStatus::Retry)
  let woke : Ref[Int32] = { val: 0, }
  let unsub = wait_watch.subscribe(() => woke.val = woke.val + 1)
  ignore(@Stm.run_tx(tx => bus.shutdown(tx)))
  assert_eq(woke.val, 1)
  unsub()
  assert_eq(@Stm.run_tx(tx => sub3.recv(tx)), @Stm.TxStatus::Committed(None))
}
