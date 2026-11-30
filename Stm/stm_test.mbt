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
