///|
suberror TxBoom {
  TxBoom(String)
}

///|
test "Stm staged read-your-writes, nested savepoints, and optimistic conflict" {
  let a = @Stm.TxRef::new(10)
  let b = @Stm.TxRef::new(20)
  let status = @Stm.run_tx(tx => {
    tx.set(a, 15)
    let read_back = tx.get(a)
    // Inner savepoint rolls back ONLY its own staged writes on abort.
    let inner_abort = @Stm.run_tx(inner => {
      inner.set(a, 999)
      inner.set(b, 888)
      inner.abort_tx()
      0
    })
    // Inner savepoint commits and merges into outer tx without bumping version early.
    let inner_ok = @Stm.run_tx(inner => {
      let cur = inner.get(a)
      inner.set(b, cur + 5)
      cur
    })
    (read_back, inner_abort, inner_ok)
  })
  assert_eq(
    status,
    @Stm.TxStatus::Committed(
      (15, @Stm.TxStatus::Aborted, @Stm.TxStatus::Committed(15)),
    ),
  )
  assert_eq(a.unsafe_get(), 15)
  assert_eq(b.unsafe_get(), 20)
  assert_eq(a.version(), 1UL)
  assert_eq(b.version(), 1UL)
  assert_eq(@Stm.active_tx_depth(), 0)

  // Optimistic conflict via isolated concurrent writer
  let conflict_status = @Stm.run_tx(tx => {
    let before = tx.get(a)
    let _ = @Stm.run_tx_isolated(other => other.set(a, 77))
    tx.set(a, before + 1)
    before
  })
  assert_eq(conflict_status, @Stm.TxStatus::Conflict)
  assert_eq(a.unsafe_get(), 77)
}

///|
test "Stm run_tx_raising unwinds active_tx_stack and rolls back staged writes on raise" {
  let r = @Stm.TxRef::new(1)
  let caught = try {
    let _ : @Stm.TxStatus[Int32] = @Stm.run_tx_raising(tx => {
      tx.set(r, 999)
      raise TxBoom("abort via raise")
    })
    false
  } catch {
    TxBoom(_) => true
  }
  assert_true(caught)
  assert_eq(@Stm.active_tx_depth(), 0)
  assert_eq(r.unsafe_get(), 1)
  assert_eq(r.version(), 0UL)
}

///|
test "Stm RetryWatch notifies on commit and unsubscribes cleanly" {
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(2)
  let (st, watch) = @Stm.run_tx_watch(tx => q.take(tx))
  assert_eq(st, @Stm.TxStatus::Retry)
  assert_false(watch.is_empty())

  let woke : Ref[Int32] = { val: 0, }
  let unsub = watch.subscribe(() => woke.val = woke.val + 1)
  assert_eq(woke.val, 0)
  let _ = @Stm.run_tx(tx => q.offer_all(tx, [42, 43][:]))
  assert_eq(woke.val, 1)
  unsub()

  // Already-changed ref triggers immediately upon subscribe.
  let woke2 : Ref[Int32] = { val: 0, }
  let unsub2 = watch.subscribe(() => woke2.val = woke2.val + 1)
  assert_eq(woke2.val, 1)
  unsub2()

  // Verify TxSemaphore + scheduled retry with TestClock
  let sem = @Stm.TxSemaphore::new(2)
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let _ = tc.schedule_after(15L, () => {
    ignore(@Stm.run_tx(tx => sem.release(tx, 2)))
  })
  let _ = @Stm.run_tx(tx => sem.acquire(tx, 2))
  let sched = @Concurrent.Schedule::spaced(10L).intersect(
    @Concurrent.Schedule::recurs(5),
  )
  let retry_res = @Stm.run_tx_retry_scheduled(sched, tc.as_clock(), tx => {
    ignore(sem.acquire(tx, 2))
    "acquired"
  })
  assert_eq(retry_res, @Stm.TxStatus::Committed("acquired"))
  assert_eq(tc.now_ms(), 20L)
}

///|
test "TxSemaphore release saturates instead of overflowing negative" {
  // Regression: `avail + n` wrapped negative for huge n, and the
  // `next > max` clamp then missed, leaving available negative.
  let sem = @Stm.TxSemaphore::new(2)
  ignore(
    @Stm.run_tx(tx => {
      sem.release(tx, 2147483647)
      sem.available(tx)
    }),
  )
  let avail = @Stm.run_tx(tx => sem.available(tx))
  assert_eq(avail, @Stm.TxStatus::Committed(2))
  let acquired = @Stm.run_tx(tx => sem.try_acquire(tx, 2))
  assert_eq(acquired, @Stm.TxStatus::Committed(true))
  ignore(@Stm.run_tx(tx => sem.release(tx, 2147483647)))
  assert_eq(@Stm.run_tx(tx => sem.available(tx)), @Stm.TxStatus::Committed(2))
}

///|
test "Stm TxRef receiver methods, make alias, and typed TxOutcome rollback & or_else_typed" {
  let r = @Stm.TxRef::make(10)
  let st = @Stm.run_tx(tx => {
    let v0 = r.get(tx)
    r.set(tx, 20)
    r.update(tx, x => x + 5)
    let v1 = r.update_and_get(tx, x => x * 2) // 50
    let v2 = r.get_and_set(tx, 100) // returns 50, sets 100
    let v3 = r.get_and_update(tx, x => x - 30) // returns 100, sets 70
    let tag = r.modify(tx, x => ("was-\{x}", x + 1)) // returns "was-70", sets 71
    (v0, v1, v2, v3, tag, r.get(tx))
  })
  assert_eq(st, @Stm.TxStatus::Committed((10, 50, 50, 100, "was-70", 71)))
  assert_eq(r.unsafe_get(), 71)
  assert_eq(r.version(), 1UL)

  // Typed transaction: Ok commits, Err rolls back all speculative writes cleanly
  let bal = @Stm.TxRef::make(50)
  let audit = @Stm.TxRef::make(0)
  let failed : @Stm.TxOutcome[Int32, String] = @Stm.run_tx_typed(tx => {
    bal.set(tx, 0)
    audit.update(tx, n => n + 1)
    Err("insufficient-funds")
  })
  assert_eq(failed, @Stm.TxOutcome::Failed("insufficient-funds"))
  assert_true(Show::to_string(failed).contains("insufficient-funds"))
  assert_eq(bal.unsafe_get(), 50)
  assert_eq(audit.unsafe_get(), 0)
  assert_eq(bal.version(), 0UL)
  assert_eq(audit.version(), 0UL)
  assert_eq(@Stm.active_tx_depth(), 0)

  // Nested typed rollback preserves outer writes
  let nested : @Stm.TxOutcome[(Int32, @Stm.TxOutcome[Int32, String]), String] = @Stm.run_tx_typed(tx => {
      bal.set(tx, 80)
      let inner : @Stm.TxOutcome[Int32, String] = @Stm.run_tx_typed(itx => {
        bal.set(itx, 999)
        Err("inner-denied")
      })
      Ok((bal.get(tx), inner))
    },
  )
  assert_eq(
    nested,
    @Stm.TxOutcome::Committed((80, @Stm.TxOutcome::Failed("inner-denied"))),
  )
  assert_eq(bal.unsafe_get(), 80)

  // Retry takes precedence over Err(e) when tx.retry_tx() was called
  let (retry_out, retry_watch) : (
    @Stm.TxOutcome[Int32, String],
    @Stm.RetryWatch,
  ) = @Stm.run_tx_typed_watch(tx => {
    let cur = bal.get(tx)
    bal.set(tx, cur + 10)
    tx.retry_tx()
    Err("ignored-because-retry")
  })
  assert_eq(retry_out, @Stm.TxOutcome::Retry)
  assert_eq(bal.unsafe_get(), 80)
  assert_false(retry_watch.is_empty())
  let woke : Ref[Int32] = { val: 0, }
  let unsub = retry_watch.subscribe(() => woke.val = woke.val + 1)
  let ok_out : @Stm.TxOutcome[Int32, String] = @Stm.run_tx_typed(tx => {
    Ok(bal.update_and_get(tx, x => x + 20))
  })
  assert_eq(ok_out, @Stm.TxOutcome::Committed(100))
  assert_eq(woke.val, 1)
  unsub()

  // Optimistic conflict in run_tx_typed_watch
  let (conflict_out, conflict_watch) : (
    @Stm.TxOutcome[Int32, String],
    @Stm.RetryWatch,
  ) = @Stm.run_tx_typed_watch(tx => {
    let before = bal.get(tx)
    ignore(@Stm.run_tx_isolated(other => bal.set(other, 200)))
    bal.set(tx, before + 1)
    Ok(before)
  })
  assert_eq(conflict_out, @Stm.TxOutcome::Conflict)
  assert_false(conflict_watch.is_empty())
  assert_eq(bal.unsafe_get(), 200)

  // or_else_typed: left Retry falls back to right (rolling back left writes)
  let x = @Stm.TxRef::make(0)
  let y = @Stm.TxRef::make(5)
  let fallback_res : @Stm.TxOutcome[Int32, String] = @Stm.or_else_typed(
    tx => {
      x.set(tx, 999)
      tx.retry_tx()
      Ok(0)
    },
    tx => Ok(y.update_and_get(tx, v => v + 1)),
  )
  assert_eq(fallback_res, @Stm.TxOutcome::Committed(6))
  assert_eq(x.unsafe_get(), 0)
  assert_eq(y.unsafe_get(), 6)

  // or_else_typed: left Failed short-circuits and does NOT execute right
  let right_ran : Ref[Bool] = { val: false, }
  let short_circuit : @Stm.TxOutcome[Int32, String] = @Stm.or_else_typed(
    tx => {
      x.set(tx, 42)
      Err("fatal-left")
    },
    _tx => {
      right_ran.val = true
      Ok(1)
    },
  )
  assert_eq(short_circuit, @Stm.TxOutcome::Failed("fatal-left"))
  assert_false(right_ran.val)
  assert_eq(x.unsafe_get(), 0)

  // or_else_typed_watch: both Retry combines both read sets into watch
  let (both_retry, both_watch) : (
    @Stm.TxOutcome[Int32, String],
    @Stm.RetryWatch,
  ) = @Stm.or_else_typed_watch(
    tx => {
      ignore(x.get(tx))
      tx.retry_tx()
      Ok(0)
    },
    tx => {
      ignore(y.get(tx))
      tx.retry_tx()
      Ok(0)
    },
  )
  assert_eq(both_retry, @Stm.TxOutcome::Retry)
  let both_woke : Ref[Int32] = { val: 0, }
  let unsub_both = both_watch.subscribe(() => both_woke.val = both_woke.val + 1)
  ignore(@Stm.run_tx(tx => x.set(tx, 1)))
  assert_eq(both_woke.val, 1)
  unsub_both()
  assert_eq(@Stm.active_tx_depth(), 0)
}
