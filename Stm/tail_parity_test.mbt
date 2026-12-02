///|
fn[A] run_tail_tx(f : (@Stm.TxJournal) -> A) -> A {
  match @Stm.run_tx(f) {
    Committed(a) => a
    _ => abort("transaction did not commit")
  }
}

///|
test "TxQueue: fail, fail_cause, and interrupt semantics" {
  // fail discards buffered items and transitions directly to done
  let q1 : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(4)
  let (o1, o2, f1, f2, d1, l1, c1) = run_tail_tx(tx => {
    let o1 = q1.offer(tx, 1)
    let o2 = q1.offer(tx, 2)
    let f1 = q1.fail(tx, "connection lost")
    let f2 = q1.fail(tx, "duplicate")
    (o1, o2, f1, f2, q1.is_done(tx), q1.len(tx), q1.failure_cause(tx))
  })
  assert_true(o1)
  assert_true(o2)
  assert_true(f1)
  assert_false(f2)
  assert_true(d1)
  assert_eq(l1, 0)
  assert_eq(c1, Some(@Concurrent.Cause::fail("connection lost")))

  // fail_cause on non-empty queue allows buffered items to drain before done
  let q2 : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(4)
  let (o3, fc1, cl, d_before, taken, d_after, c2) = run_tail_tx(tx => {
    let o3 = q2.offer(tx, 10)
    let fc1 = q2.fail_cause(tx, @Concurrent.Cause::fail("graceful-err"))
    let cl = q2.is_closing(tx)
    let d_before = q2.is_done(tx)
    let taken = q2.take(tx)
    let d_after = q2.is_done(tx)
    (o3, fc1, cl, d_before, taken, d_after, q2.failure_cause(tx))
  })
  assert_true(o3)
  assert_true(fc1)
  assert_true(cl)
  assert_false(d_before)
  assert_eq(taken, Some(10))
  assert_true(d_after)
  assert_eq(c2, Some(@Concurrent.Cause::fail("graceful-err")))

  // interrupt on empty queue transitions directly to done with Interrupt cause
  let q3 : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(4)
  let (i1, i2, d3, c3) = run_tail_tx(tx => {
    let i1 = q3.interrupt(tx)
    let i2 = q3.interrupt(tx)
    (i1, i2, q3.is_done(tx), q3.failure_cause(tx))
  })
  assert_true(i1)
  assert_false(i2)
  assert_true(d3)
  assert_true(c3 is Some(_))
  assert_true(c3.unwrap().has_interrupt())
}
