///|
test "Stm nested run_tx Retry folds its reads into the parent RetryWatch" {
  let r = @Stm.TxRef::new(0)
  let (status, watch) = @Stm.run_tx_watch(tx => {
    match
      @Stm.run_tx(inner => {
        if inner.get(r) == 0 {
          inner.retry_tx()
        }
        1
      }) {
      Retry => tx.retry_tx()
      _ => ()
    }
    0
  })
  assert_true(status is Retry)
  // Before the fix the parent watch was empty, so Async::atomically reported a
  // spurious "would deadlock" failure (or slept on unrelated refs forever).
  assert_false(watch.is_empty())
  let fired : Ref[Bool] = { val: false, }
  let unsub = watch.subscribe(() => fired.val = true)
  assert_eq(r.waiter_count(), 1)
  ignore(@Stm.run_tx(tx => r.set(tx, 1)))
  assert_true(fired.val)
  unsub()
  assert_eq(r.waiter_count(), 0)
  assert_eq(@Stm.active_tx_depth(), 0)
}

///|
test "Stm nested run_tx_typed Retry folds its reads into the parent RetryWatch" {
  let r = @Stm.TxRef::new(0)
  let (status, watch) = @Stm.run_tx_typed_watch(tx => {
    match
      @Stm.run_tx_typed(inner => {
        if inner.get(r) == 0 {
          inner.retry_tx()
        }
        (Ok(1) : Result[Int32, String])
      }) {
      Retry => tx.retry_tx()
      _ => ()
    }
    (Ok(0) : Result[Int32, String])
  })
  assert_true(status is Retry)
  assert_false(watch.is_empty())
  let fired : Ref[Bool] = { val: false, }
  let unsub = watch.subscribe(() => fired.val = true)
  ignore(@Stm.run_tx(tx => r.set(tx, 7)))
  assert_true(fired.val)
  unsub()
  assert_eq(r.waiter_count(), 0)
}

///|
test "Stm nested Conflict invalidates the enclosing transaction" {
  let c = @Stm.TxRef::new(0)
  let d = @Stm.TxRef::new(0)
  let status = @Stm.run_tx(tx => {
    let inner = @Stm.run_tx(itx => {
      let v = itx.get(c)
      // a concurrent writer commits between the nested read and its commit
      ignore(@Stm.run_tx_isolated(o => c.set(o, v + 10)))
      v
    })
    match inner {
      Conflict => tx.set(d, -1)
      Committed(v) => tx.set(d, v)
      _ => ()
    }
  })
  // The parent acted on a stale nested snapshot, so it must not commit.
  assert_true(status is Conflict)
  assert_eq(d.unsafe_get(), 0)
  assert_eq(c.unsafe_get(), 10)
  // A rerun observes the committed value and succeeds.
  let rerun = @Stm.run_tx(tx => {
    match @Stm.run_tx(itx => itx.get(c)) {
      Committed(v) => tx.set(d, v)
      _ => ()
    }
  })
  assert_true(rerun is Committed(_))
  assert_eq(d.unsafe_get(), 10)
}

///|
test "Stm nested Aborted and Failed keep their reads in the parent validation set" {
  let a = @Stm.TxRef::new(1)
  let out = @Stm.TxRef::new(0)
  let status = @Stm.run_tx(tx => {
    let seen = @Stm.run_tx(itx => {
      let v = itx.get(a)
      itx.abort_tx()
      v
    })
    // the nested read is invalidated before the parent commits
    ignore(@Stm.run_tx_isolated(o => a.set(o, 2)))
    if seen is Aborted {
      tx.set(out, 1)
    }
  })
  assert_true(status is Conflict)
  assert_eq(out.unsafe_get(), 0)
  let typed = @Stm.run_tx_typed(_tx => {
    let inner : @Stm.TxOutcome[Int32, String] = @Stm.run_tx_typed(itx => {
      if itx.get(a) > 0 {
        Err("positive")
      } else {
        Ok(0)
      }
    })
    ignore(@Stm.run_tx_isolated(o => a.set(o, 3)))
    match inner {
      Failed(e) => (Err(e) : Result[Unit, String])
      _ => Ok(())
    }
  })
  // typed failure wins over validation: nothing is committed either way
  assert_true(typed is Failed("positive"))
}

///|
test "Stm RetryWatch subscriptions are idempotent and never leak waiters" {
  let w = @Stm.TxRef::new(0)
  let (status, watch) = @Stm.run_tx_watch(tx => {
    ignore(tx.get(w))
    tx.retry_tx()
  })
  assert_true(status is Retry)
  let u1 = watch.subscribe(() => ())
  let u2 = watch.subscribe(() => ())
  assert_eq(w.waiter_count(), 2)
  u1()
  u1()
  assert_eq(w.waiter_count(), 1)
  ignore(@Stm.run_tx(tx => w.set(tx, 5)))
  assert_eq(w.waiter_count(), 0)
  u2()
  assert_eq(w.waiter_count(), 0)
  // A stale watch fires synchronously and registers nothing.
  let fired : Ref[Bool] = { val: false, }
  let u3 = watch.subscribe(() => fired.val = true)
  assert_true(fired.val)
  assert_eq(w.waiter_count(), 0)
  u3()
  assert_eq(@Stm.active_tx_depth(), 0)
}

///|
test "Stm or_else inside a nested transaction rolls back the left branch writes" {
  let r = @Stm.TxRef::new(0)
  let log = @Stm.TxRef::new("")
  let status = @Stm.run_tx(_tx => {
    let choice = @Stm.or_else(
      ltx => {
        ltx.set(log, "left")
        if ltx.get(r) == 0 {
          ltx.retry_tx()
        }
        "left"
      },
      rtx => {
        ignore(rtx.update(log, s => s + "right"))
        "right"
      },
    )
    match choice {
      Committed(v) => v
      _ => "none"
    }
  })
  assert_eq(status, Committed("right"))
  // the left branch's staged write never leaked into the right branch or the commit
  assert_eq(log.unsafe_get(), "right")
}
