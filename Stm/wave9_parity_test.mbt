// Wave 9: Effect 4.2.0 argument validation and lifecycle details of the Tx
// structures that the oracle cannot replay (aborts) or does not record.

///|
test "panic TxSemaphore::new with negative permits aborts (Effect dies)" {
  ignore(@Stm.TxSemaphore::new(-1))
}

///|
/// A journal of a finished transaction: the panic tests abort before using it,
/// outside any transaction, so no journal stays open on the wasm and js
/// targets (where the tests share one instance and its state).
fn w9_spent_journal() -> @Stm.TxJournal {
  let saved : Ref[@Stm.TxJournal?] = Ref(None)
  ignore(@Stm.run_tx(tx => saved.val = Some(tx)))
  saved.val.unwrap()
}

///|
test "panic TxSemaphore::try_acquire(0) aborts (Effect tryAcquireN dies)" {
  let sem = @Stm.TxSemaphore::new(2)
  ignore(sem.try_acquire(w9_spent_journal(), 0))
}

///|
test "panic TxSemaphore::acquire(0) aborts (Effect acquireN dies)" {
  let sem = @Stm.TxSemaphore::new(2)
  ignore(sem.acquire(w9_spent_journal(), 0))
}

///|
test "panic TxSemaphore::release(-1) aborts (Effect releaseN dies)" {
  let sem = @Stm.TxSemaphore::new(2)
  sem.release(w9_spent_journal(), -1)
}

///|
test "panic TxSemaphore::with_permits(0) aborts (Effect withPermits dies)" {
  let sem = @Stm.TxSemaphore::new(2)
  ignore(sem.with_permits(0, () => 1))
}

///|
test "TxSemaphore::new(0) is a zero-capacity semaphore" {
  let sem = @Stm.TxSemaphore::new(0)
  assert_eq(sem.capacity(), 0)
  assert_eq(@Stm.run_tx(tx => sem.acquire(tx, 1)), @Stm.TxStatus::Retry)
  assert_eq(
    @Stm.run_tx(tx => {
      sem.release(tx, 1)
      sem.available(tx)
    }),
    @Stm.TxStatus::Committed(0),
  )
}

///|
test "TxQueue capacity is not normalized; take_n caps at the capacity" {
  let zero : @Stm.TxQueue[Int32] = @Stm.TxQueue::bounded(0)
  assert_eq(zero.capacity, 0)
  assert_eq(@Stm.run_tx(tx => zero.offer(tx, 1)), @Stm.TxStatus::Retry)
  assert_eq(
    @Stm.run_tx(tx => zero.try_offer(tx, 1)),
    @Stm.TxStatus::Committed(false),
  )
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::bounded(2)
  assert_eq(
    @Stm.run_tx(tx => {
      ignore(q.offer_all(tx, [1, 2][:]))
      q.take_n(tx, 5)
    }),
    @Stm.TxStatus::Committed([1, 2]),
  )
  assert_eq(@Stm.run_tx(tx => q.take_all(tx)), @Stm.TxStatus::Retry)
  assert_eq(@Stm.run_tx(tx => q.peek(tx)), @Stm.TxStatus::Retry)
}

///|
test "TxQueue end, fail and shutdown follow Effect's lifecycle" {
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::unbounded()
  assert_eq(
    @Stm.run_tx(tx => {
      ignore(q.offer_all(tx, [1, 2][:]))
      (q.end(tx), q.is_closing(tx), q.offer(tx, 3), q.take(tx), q.take(tx))
    }),
    @Stm.TxStatus::Committed((true, true, false, Some(1), Some(2))),
  )
  assert_eq(
    @Stm.run_tx(tx => (q.is_done(tx), q.is_shutdown(tx), q.take_exit(tx))),
    @Stm.TxStatus::Committed((true, true, None)),
  )
  let f : @Stm.TxQueue[Int32] = @Stm.TxQueue::unbounded()
  assert_eq(
    @Stm.run_tx(tx => {
      ignore(f.offer(tx, 1))
      (f.fail(tx, "boom"), f.len(tx), f.shutdown(tx))
    }),
    @Stm.TxStatus::Committed((true, 0, false)),
  )
  assert_eq(
    @Stm.run_tx(tx => f.take_exit(tx)),
    @Stm.TxStatus::Committed(
      Some(@Concurrent.Exit::fail_cause(@Concurrent.Cause::fail("boom"))),
    ),
  )
}

///|
test "TxSubscription::queue exposes the subscriber queue; update returns Unit" {
  let r = @Stm.TxSubscriptionRef::new(1)
  let sub = match @Stm.run_tx(tx => r.subscribe(tx)) {
    Committed(s) => s
    _ => fail("subscribe")
  }
  assert_eq(
    @Stm.run_tx(tx => {
      r.update(tx, x => x + 1)
      let v = r.update_and_get(tx, x => x * 10)
      (v, sub.queue().len(tx), sub.queue().take_all(tx))
    }),
    @Stm.TxStatus::Committed((20, 3, [1, 2, 20])),
  )
  assert_eq(
    @Stm.run_tx(tx => {
      sub.release(tx)
      sub.queue().is_done(tx)
    }),
    @Stm.TxStatus::Committed(true),
  )
}

///|
test "TxReentrantLock returns Effect's lock counts" {
  let lock = @Stm.TxReentrantLock::new()
  assert_eq(
    @Stm.run_tx(tx => {
      (
        lock.acquire_read(tx, owner_id=1UL),
        lock.acquire_read(tx, owner_id=1UL),
        lock.acquire_write(tx, owner_id=1UL),
        lock.release_read(tx, owner_id=1UL),
        lock.release_write(tx, owner_id=2UL),
        lock.release_write(tx, owner_id=1UL),
        lock.release_read(tx, owner_id=1UL),
        lock.release_read(tx, owner_id=1UL),
      )
    }),
    @Stm.TxStatus::Committed((1, 2, 1, 1, 0, 0, 0, 0)),
  )
}
