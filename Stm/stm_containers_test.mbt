///|
test "Stm or_else, or_else_watch, RetryWatch::combine, and zero waiter leaks" {
  let a = @Stm.TxRef::new(0)
  let b = @Stm.TxRef::new(0)
  let side = @Stm.TxRef::new(0)

  // Left commits -> right never executes
  let right_ran : Ref[Bool] = { val: false, }
  let res1 = @Stm.or_else(
    tx => {
      tx.set(a, 10)
      "left"
    },
    _tx => {
      right_ran.val = true
      "right"
    },
  )
  assert_eq(res1, @Stm.TxStatus::Committed("left"))
  assert_false(right_ran.val)
  assert_eq(a.unsafe_get(), 10)

  // Left stages writes then retries -> left writes rolled back, right commits
  let res2 = @Stm.or_else(
    tx => {
      tx.set(side, 999)
      tx.retry_tx()
      "left"
    },
    tx => {
      tx.set(b, 20)
      "right"
    },
  )
  assert_eq(res2, @Stm.TxStatus::Committed("right"))
  assert_eq(side.unsafe_get(), 0)
  assert_eq(side.version(), 0UL)
  assert_eq(b.unsafe_get(), 20)

  // Left aborts -> Aborted without running right
  let right_ran2 : Ref[Bool] = { val: false, }
  let res_abort = @Stm.or_else(
    tx => {
      tx.abort_tx()
      "left"
    },
    _tx => {
      right_ran2.val = true
      "right"
    },
  )
  assert_eq(res_abort, @Stm.TxStatus::Aborted)
  assert_false(right_ran2.val)

  // Left conflicts -> Conflict without running right
  let right_ran3 : Ref[Bool] = { val: false, }
  let res_conflict = @Stm.or_else(
    tx => {
      let cur = tx.get(a)
      ignore(@Stm.run_tx_isolated(other => other.set(a, cur + 1)))
      tx.set(a, cur + 2)
      "left"
    },
    _tx => {
      right_ran3.val = true
      "right"
    },
  )
  assert_eq(res_conflict, @Stm.TxStatus::Conflict)
  assert_false(right_ran3.val)

  // Both retry -> combined watch wakes on LEFT commit and leaves 0 waiters on BOTH refs
  let (st_both1, w_both1) = @Stm.or_else_watch(
    tx => {
      let v = tx.get(a)
      if v < 100 {
        tx.retry_tx()
      }
      v
    },
    tx => {
      let v = tx.get(b)
      if v < 100 {
        tx.retry_tx()
      }
      v
    },
  )
  assert_eq(st_both1, @Stm.TxStatus::Retry)
  assert_false(w_both1.is_empty())
  let woke_left : Ref[Int32] = { val: 0, }
  let unsub1 = w_both1.subscribe(() => woke_left.val = woke_left.val + 1)
  assert_eq(a.waiter_count(), 1)
  assert_eq(b.waiter_count(), 1)
  ignore(@Stm.run_tx(tx => tx.set(a, 100)))
  assert_eq(woke_left.val, 1)
  // Auto-unsubscribed from b as well upon wakeup (zero waiter leaks!)
  assert_eq(a.waiter_count(), 0)
  assert_eq(b.waiter_count(), 0)
  unsub1()

  // Both retry -> combined watch wakes on RIGHT commit and leaves 0 waiters on BOTH refs
  let (st_both2, w_both2) = @Stm.or_else_watch(
    tx => {
      let v = tx.get(a)
      if v < 200 {
        tx.retry_tx()
      }
      v
    },
    tx => {
      let v = tx.get(b)
      if v < 200 {
        tx.retry_tx()
      }
      v
    },
  )
  assert_eq(st_both2, @Stm.TxStatus::Retry)
  let woke_right : Ref[Int32] = { val: 0, }
  let unsub2 = w_both2.subscribe(() => woke_right.val = woke_right.val + 1)
  assert_eq(a.waiter_count(), 1)
  assert_eq(b.waiter_count(), 1)
  ignore(@Stm.run_tx(tx => tx.set(b, 200)))
  assert_eq(woke_right.val, 1)
  assert_eq(a.waiter_count(), 0)
  assert_eq(b.waiter_count(), 0)
  unsub2()

  // Nested or_else inside run_tx_watch propagates BOTH branch reads to outer RetryWatch
  let q1 : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(2)
  let q2 : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(2)
  let (st_nested, w_nested) = @Stm.run_tx_watch(tx => {
    match @Stm.or_else(l => q1.take(l), r => q2.take(r)) {
      Committed(v) => v
      Retry => {
        tx.retry_tx()
        None
      }
      _ => None
    }
  })
  assert_eq(st_nested, @Stm.TxStatus::Retry)
  assert_false(w_nested.is_empty())
  let woke_nested : Ref[Int32] = { val: 0, }
  let unsub_nested = w_nested.subscribe(() => {
    woke_nested.val = woke_nested.val + 1
  })
  ignore(@Stm.run_tx(tx => q2.offer(tx, 77)))
  assert_eq(woke_nested.val, 1)
  unsub_nested()

  // Explicit RetryWatch::combine + clean unsubscribe before commit
  let x = @Stm.TxRef::new(1)
  let y = @Stm.TxRef::new(2)
  let (_, wx) = @Stm.run_tx_watch(tx => {
    ignore(tx.get(x))
    tx.retry_tx()
  })
  let (_, wy) = @Stm.run_tx_watch(tx => {
    ignore(tx.get(y))
    tx.retry_tx()
  })
  let combined = wx.combine(wy)
  let unsub_c = combined.subscribe(() => ())
  assert_eq(x.waiter_count(), 1)
  assert_eq(y.waiter_count(), 1)
  unsub_c()
  assert_eq(x.waiter_count(), 0)
  assert_eq(y.waiter_count(), 0)
  assert_eq(@Stm.active_tx_depth(), 0)
}

///|
test "Stm TxQueue strategies (unbounded, dropping, sliding), take_up_to, take_between, shutdown, and O(1) stress" {
  // Dropping strategy
  let dq : @Stm.TxQueue[Int32] = @Stm.TxQueue::dropping(2)
  let d_res = @Stm.run_tx(tx => {
    let o1 = dq.offer(tx, 1)
    let o2 = dq.offer(tx, 2)
    let o3 = dq.offer(tx, 3)
    (o1, o2, o3, dq.take_all(tx))
  })
  assert_eq(d_res, @Stm.TxStatus::Committed((true, true, false, [1, 2])))

  // Sliding strategy
  let sq : @Stm.TxQueue[Int32] = @Stm.TxQueue::sliding(2)
  let s_res = @Stm.run_tx(tx => {
    ignore(sq.offer(tx, 1))
    ignore(sq.offer(tx, 2))
    ignore(sq.offer(tx, 3))
    ignore(sq.offer(tx, 4))
    sq.take_all(tx)
  })
  assert_eq(s_res, @Stm.TxStatus::Committed([3, 4]))

  // Bounded try_offer does NOT retry when full
  let bq : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(1)
  let b_res = @Stm.run_tx(tx => {
    let a1 = bq.try_offer(tx, 10)
    let a2 = bq.try_offer(tx, 20)
    (a1, a2, bq.is_full(tx), bq.peek(tx))
  })
  assert_eq(b_res, @Stm.TxStatus::Committed((true, false, true, Some(10))))

  // Unbounded queue + take_up_to + take_between
  let uq : @Stm.TxQueue[Int32] = @Stm.TxQueue::unbounded()
  assert_eq(@Stm.run_tx(tx => uq.is_full(tx)), @Stm.TxStatus::Committed(false))
  ignore(@Stm.run_tx(tx => uq.offer_all(tx, [1, 2, 3, 4, 5][:])))
  assert_eq(
    @Stm.run_tx(tx => uq.take_up_to(tx, 2)),
    @Stm.TxStatus::Committed([1, 2]),
  )
  // Remaining: [3, 4, 5]. Asking for min=4 retries.
  assert_eq(@Stm.run_tx(tx => uq.take_between(tx, 4, 6)), @Stm.TxStatus::Retry)
  // Asking for min=2, max=2 takes [3, 4].
  assert_eq(
    @Stm.run_tx(tx => uq.take_between(tx, 2, 2)),
    @Stm.TxStatus::Committed([3, 4]),
  )
  assert_eq(@Stm.run_tx(tx => uq.take(tx)), @Stm.TxStatus::Committed(Some(5)))

  // Shutdown wakes retrying take and stops future offers/takes from retrying
  let (st_wait, w_wait) = @Stm.run_tx_watch(tx => uq.take(tx))
  assert_eq(st_wait, @Stm.TxStatus::Retry)
  let woke : Ref[Int32] = { val: 0, }
  let unsub = w_wait.subscribe(() => woke.val = woke.val + 1)
  ignore(@Stm.run_tx(tx => uq.shutdown(tx)))
  assert_eq(woke.val, 1)
  unsub()
  assert_eq(
    @Stm.run_tx(tx => (uq.is_shutdown(tx), uq.offer(tx, 99), uq.take(tx))),
    @Stm.TxStatus::Committed((true, false, None)),
  )

  // O(1) FIFO stress test: 2000 offers and 2000 takes in exact order
  let big : @Stm.TxQueue[Int32] = @Stm.TxQueue::unbounded()
  let stress_ok = @Stm.run_tx(tx => {
    for i in 0..<2000 {
      ignore(big.offer(tx, i))
    }
    let mut ok = big.len(tx) == 2000
    for i in 0..<2000 {
      match big.take(tx) {
        Some(v) => if v != i { ok = false }
        None => ok = false
      }
    }
    ok && big.is_empty(tx)
  })
  assert_eq(stress_ok, @Stm.TxStatus::Committed(true))
}

///|
test "Stm TxDeferred write-once settlement, await_tx retry wakeup, and rollback" {
  let d : @Stm.TxDeferred[Int32, String] = @Stm.TxDeferred::new()
  assert_eq(
    @Stm.run_tx(tx => (d.is_done(tx), d.poll(tx))),
    @Stm.TxStatus::Committed((false, None)),
  )

  // Aborted completion leaves deferred unsettled
  ignore(
    @Stm.run_tx(tx => {
      ignore(d.succeed(tx, 1))
      tx.abort_tx()
    }),
  )
  assert_eq(@Stm.run_tx(tx => d.is_done(tx)), @Stm.TxStatus::Committed(false))

  // await_tx retries and wakes upon succeed
  let (st, watch) = @Stm.run_tx_watch(tx => d.await_tx(tx))
  assert_eq(st, @Stm.TxStatus::Retry)
  let woke : Ref[Int32] = { val: 0, }
  let unsub = watch.subscribe(() => woke.val = woke.val + 1)
  let settle_res = @Stm.run_tx(tx => {
    let first = d.succeed(tx, 42)
    let second = d.fail(tx, "too late")
    let third = d.complete(tx, Ok(99))
    (first, second, third)
  })
  assert_eq(settle_res, @Stm.TxStatus::Committed((true, false, false)))
  assert_eq(woke.val, 1)
  unsub()
  assert_eq(
    @Stm.run_tx(tx => (d.is_done(tx), d.await_tx(tx))),
    @Stm.TxStatus::Committed((true, Some(Ok(42)))),
  )

  // Fail branch
  let d2 : @Stm.TxDeferred[Int32, String] = @Stm.TxDeferred::new()
  assert_eq(
    @Stm.run_tx(tx => d2.fail(tx, "boom")),
    @Stm.TxStatus::Committed(true),
  )
  assert_eq(
    @Stm.run_tx(tx => d2.await_tx(tx)),
    @Stm.TxStatus::Committed(Some(Err("boom"))),
  )
}

///|
test "Stm TxHashMap and TxHashSet operations, rollback isolation, and conflict detection" {
  let m : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::from_entries(
    [("a", 1), ("b", 2)][:],
  )
  let res = @Stm.run_tx(tx => {
    m.set(tx, "c", 3)
    let u = m.update(tx, "a", v => v + 10)
    let u_miss = m.update(tx, "z", v => v + 1)
    m.modify_at(tx, "d", _ => Some(4))
    let mod_ins = m.get(tx, "d")
    m.modify_at(tx, "b", _ => None)
    let mod_del = m.get(tx, "b")
    let rem_ok = m.remove(tx, "c")
    let rem_miss = m.remove(tx, "c")
    (
      u,
      u_miss,
      mod_ins,
      mod_del,
      rem_ok,
      rem_miss,
      m.size(tx),
      m.contains(tx, "a"),
      m.get(tx, "d"),
    )
  })
  assert_eq(
    res,
    @Stm.TxStatus::Committed(
      (Some(11), None, Some(4), None, true, false, 2, true, Some(4)),
    ),
  )

  // Rollback isolation on TxHashMap
  ignore(
    @Stm.run_tx(tx => {
      m.clear(tx)
      tx.abort_tx()
    }),
  )
  assert_eq(
    @Stm.run_tx(tx => {
      (
        m.is_empty(tx),
        m.keys(tx).length(),
        m.values(tx).length(),
        m.to_array(tx).length(),
      )
    }),
    @Stm.TxStatus::Committed((false, 2, 2, 2)),
  )

  // Optimistic conflict detection on TxHashMap
  let m_conflict = @Stm.run_tx(tx => {
    let v = m.get(tx, "a").unwrap_or(0)
    ignore(@Stm.run_tx_isolated(other => m.set(other, "a", 500)))
    m.set(tx, "a", v + 1)
    v
  })
  assert_eq(m_conflict, @Stm.TxStatus::Conflict)
  assert_eq(
    @Stm.run_tx(tx => m.get(tx, "a")),
    @Stm.TxStatus::Committed(Some(500)),
  )

  // TxHashSet operations
  let s1 : @Stm.TxHashSet[Int32] = @Stm.TxHashSet::from_view([1, 2, 2, 3][:])
  let s2 : @Stm.TxHashSet[Int32] = @Stm.TxHashSet::new()
  let set_res = @Stm.run_tx(tx => {
    let a1 = s2.add(tx, 2)
    let a2 = s2.add(tx, 2)
    let a3 = s2.add(tx, 3)
    let a4 = s2.add(tx, 4)
    let u = s1.union(tx, s2)
    let i = s1.inter(tx, s2)
    let d = s1.diff(tx, s2)
    let rem = s1.remove(tx, 1)
    (
      a1,
      a2,
      a3,
      a4,
      u.size(tx),
      i.size(tx),
      d.size(tx),
      d.contains(tx, 1),
      rem,
      s1.contains(tx, 1),
      s1.is_empty(tx),
      s2.to_array(tx).length(),
    )
  })
  assert_eq(
    set_res,
    @Stm.TxStatus::Committed(
      (true, false, true, true, 4, 2, 1, true, true, false, false, 3),
    ),
  )

  // TxHashSet rollback isolation & optimistic conflict detection
  ignore(
    @Stm.run_tx(tx => {
      ignore(s1.add(tx, 999))
      tx.abort_tx()
    }),
  )
  assert_eq(
    @Stm.run_tx(tx => s1.contains(tx, 999)),
    @Stm.TxStatus::Committed(false),
  )
  let s_conflict = @Stm.run_tx(tx => {
    let had = s1.contains(tx, 2)
    ignore(@Stm.run_tx_isolated(other => s1.add(other, 777)))
    ignore(s1.add(tx, 888))
    had
  })
  assert_eq(s_conflict, @Stm.TxStatus::Conflict)
  assert_eq(
    @Stm.run_tx(tx => (s1.contains(tx, 777), s1.contains(tx, 888))),
    @Stm.TxStatus::Committed((true, false)),
  )
}

///|
test "Stm TxChunk and TxPriorityQueue operations and rollback isolation" {
  let c : @Stm.TxChunk[Int32] = @Stm.TxChunk::from_view([2, 3][:])
  let extra : @Stm.TxChunk[Int32] = @Stm.TxChunk::from_view([5, 6][:])
  let c_res = @Stm.run_tx(tx => {
    c.prepend(tx, 1)
    c.append(tx, 4)
    c.concat(tx, extra)
    let set_ok = c.set(tx, 0, 10)
    let set_oob = c.set(tx, 99, 0)
    let g0 = c.get(tx, 0)
    c.slice(tx, 1, 5) // [2, 3, 4, 5]
    c.map(tx, x => x * 2) // [4, 6, 8, 10]
    c.filter(tx, x => x >= 6) // [6, 8, 10]
    let sum = c.fold(tx, 0, (acc, x) => acc + x)
    (set_ok, set_oob, g0, c.len(tx), c.is_empty(tx), sum, c.to_array(tx))
  })
  assert_eq(
    c_res,
    @Stm.TxStatus::Committed((true, false, Some(10), 3, false, 24, [6, 8, 10])),
  )
  let empty_c : @Stm.TxChunk[Int32] = @Stm.TxChunk::empty()
  assert_eq(
    @Stm.run_tx(tx => (empty_c.is_empty(tx), empty_c.get(tx, 0))),
    @Stm.TxStatus::Committed((true, None)),
  )

  // Rollback isolation & optimistic conflict detection on TxChunk
  ignore(
    @Stm.run_tx(tx => {
      c.append(tx, 999)
      tx.abort_tx()
    }),
  )
  assert_eq(
    @Stm.run_tx(tx => c.to_array(tx)),
    @Stm.TxStatus::Committed([6, 8, 10]),
  )
  let c_conflict = @Stm.run_tx(tx => {
    let cur_len = c.len(tx)
    ignore(@Stm.run_tx_isolated(other => c.append(other, 12)))
    c.append(tx, 14)
    cur_len
  })
  assert_eq(c_conflict, @Stm.TxStatus::Conflict)
  assert_eq(
    @Stm.run_tx(tx => c.to_array(tx)),
    @Stm.TxStatus::Committed([6, 8, 10, 12]),
  )

  // TxPriorityQueue min-heap + retry wakeup + take_option + take_up_to + take_all
  let pq : @Stm.TxPriorityQueue[Int32] = @Stm.TxPriorityQueue::new((a, b) => {
    a.compare(b)
  })
  assert_eq(
    @Stm.run_tx(tx => (pq.is_empty(tx), pq.take_option(tx))),
    @Stm.TxStatus::Committed((true, None)),
  )
  let (pq_st, pq_watch) = @Stm.run_tx_watch(tx => pq.take(tx))
  assert_eq(pq_st, @Stm.TxStatus::Retry)
  let pq_woke : Ref[Int32] = { val: 0, }
  let pq_unsub = pq_watch.subscribe(() => pq_woke.val = pq_woke.val + 1)
  ignore(
    @Stm.run_tx(tx => {
      pq.offer_all(tx, [5, 1, 4, 1, 3][:])
      pq.offer(tx, 2)
    }),
  )
  assert_eq(pq_woke.val, 1)
  pq_unsub()
  // Aborted take leaves heap intact
  ignore(
    @Stm.run_tx(tx => {
      ignore(pq.take(tx))
      tx.abort_tx()
    }),
  )
  let pq_res = @Stm.run_tx(tx => {
    let pk = pq.peek(tx)
    let first = pq.take(tx)
    let next2 = pq.take_up_to(tx, 2)
    let rest = pq.take_all(tx)
    (pk, first, next2, rest, pq.len(tx), pq.is_empty(tx))
  })
  assert_eq(
    pq_res,
    @Stm.TxStatus::Committed((Some(1), Some(1), [1, 2], [3, 4, 5], 0, true)),
  )

  // Max-heap custom comparator + optimistic conflict detection
  let max_pq : @Stm.TxPriorityQueue[Int32] = @Stm.TxPriorityQueue::new((a, b) => {
    b.compare(a)
  })
  ignore(@Stm.run_tx(tx => max_pq.offer_all(tx, [3, 10, 1, 7][:])))
  let pq_conflict = @Stm.run_tx(tx => {
    let top = max_pq.peek(tx)
    ignore(@Stm.run_tx_isolated(other => max_pq.offer(other, 20)))
    ignore(max_pq.take(tx))
    top
  })
  assert_eq(pq_conflict, @Stm.TxStatus::Conflict)
  assert_eq(
    @Stm.run_tx(tx => max_pq.take_all(tx)),
    @Stm.TxStatus::Committed([20, 10, 7, 3, 1]),
  )
}

///|
test "Stm TxPubSub atomic broadcast, backpressure rollback, and TxSubscriptionRef" {
  // Unbounded TxPubSub
  let hub : @Stm.TxPubSub[String] = @Stm.TxPubSub::new()
  let sub_res = @Stm.run_tx(tx => {
    let s1 = hub.subscribe(tx)
    let s2 = hub.subscribe(tx)
    (s1, s2, hub.subscriber_count(tx))
  })
  guard sub_res is @Stm.TxStatus::Committed((s1, s2, count)) else {
    abort("expected commit")
  }
  assert_eq(count, 2)

  // Aborted subscribe does not leak subscriber
  ignore(
    @Stm.run_tx(tx => {
      ignore(hub.subscribe(tx))
      tx.abort_tx()
    }),
  )
  assert_eq(
    @Stm.run_tx(tx => hub.subscriber_count(tx)),
    @Stm.TxStatus::Committed(2),
  )

  // recv retries when empty and wakes on publish
  assert_eq(@Stm.run_tx(tx => s1.try_recv(tx)), @Stm.TxStatus::Committed(None))
  let (r_st, r_watch) = @Stm.run_tx_watch(tx => s1.recv(tx))
  assert_eq(r_st, @Stm.TxStatus::Retry)
  let r_woke : Ref[Int32] = { val: 0, }
  let r_unsub = r_watch.subscribe(() => r_woke.val = r_woke.val + 1)
  assert_eq(
    @Stm.run_tx(tx => hub.publish_all(tx, ["m1", "m2"][:])),
    @Stm.TxStatus::Committed(true),
  )
  assert_eq(r_woke.val, 1)
  r_unsub()

  assert_eq(
    @Stm.run_tx(tx => (s1.recv(tx), s1.recv(tx), s2.recv(tx), s2.try_recv(tx))),
    @Stm.TxStatus::Committed((Some("m1"), Some("m2"), Some("m1"), Some("m2"))),
  )

  // Unsubscribe removes subscriber and prevents recv retry
  ignore(@Stm.run_tx(tx => s2.unsubscribe(tx)))
  assert_eq(
    @Stm.run_tx(tx => (hub.subscriber_count(tx), s2.recv(tx))),
    @Stm.TxStatus::Committed((1, None)),
  )

  // Bounded TxPubSub: atomic rollback when ANY subscriber queue is full
  let bhub : @Stm.TxPubSub[Int32] = @Stm.TxPubSub::new(capacity=1)
  guard @Stm.run_tx(tx => (bhub.subscribe(tx), bhub.subscribe(tx)))
    is @Stm.TxStatus::Committed((bs1, bs2)) else {
    abort("expected commit")
  }
  assert_eq(
    @Stm.run_tx(tx => bhub.publish(tx, 10)),
    @Stm.TxStatus::Committed(true),
  )
  // bs1 drains its item, bs2 is still full -> publishing 20 MUST retry & roll back bs1!
  assert_eq(@Stm.run_tx(tx => bs1.recv(tx)), @Stm.TxStatus::Committed(Some(10)))
  assert_eq(@Stm.run_tx(tx => bhub.publish(tx, 20)), @Stm.TxStatus::Retry)
  assert_eq(@Stm.run_tx(tx => bs1.try_recv(tx)), @Stm.TxStatus::Committed(None))
  // Once bs2 drains, publish succeeds atomically for both
  assert_eq(@Stm.run_tx(tx => bs2.recv(tx)), @Stm.TxStatus::Committed(Some(10)))
  assert_eq(
    @Stm.run_tx(tx => bhub.publish(tx, 20)),
    @Stm.TxStatus::Committed(true),
  )
  assert_eq(
    @Stm.run_tx(tx => (bs1.recv(tx), bs2.recv(tx))),
    @Stm.TxStatus::Committed((Some(20), Some(20))),
  )

  // TxSubscriptionRef: initial value + committed updates, aborted updates hidden
  let sref = @Stm.TxSubscriptionRef::new(100)
  guard @Stm.run_tx(tx => sref.subscribe(tx)) is @Stm.TxStatus::Committed(sub) else {
    abort("expected commit")
  }
  ignore(
    @Stm.run_tx(tx => {
      sref.set(tx, 999)
      tx.abort_tx()
    }),
  )
  ignore(
    @Stm.run_tx(tx => {
      sref.set(tx, 101)
      ignore(sref.update(tx, v => v + 9))
    }),
  )
  assert_eq(
    @Stm.run_tx(tx => {
      (sref.get(tx), sub.recv(tx), sub.recv(tx), sub.recv(tx), sub.try_recv(tx))
    }),
    @Stm.TxStatus::Committed((110, Some(100), Some(101), Some(110), None)),
  )
}

///|
test "Stm TxReentrantLock RW semantics, reentrancy, and writer-starvation avoidance" {
  let lock = @Stm.TxReentrantLock::new()
  assert_eq(
    @Stm.run_tx(tx => {
      (lock.read_locks(tx), lock.write_locked(tx), lock.locked(tx))
    }),
    @Stm.TxStatus::Committed((0, false, false)),
  )

  // Multiple concurrent readers block writers
  assert_eq(
    @Stm.run_tx(tx => {
      let r1 = lock.acquire_read(tx)
      let r2 = lock.try_acquire_read(tx)
      let w = lock.try_acquire_write(tx)
      (r1, r2, w, lock.read_locks(tx), lock.write_locked(tx), lock.locked(tx))
    }),
    @Stm.TxStatus::Committed((true, true, false, 2, false, true)),
  )

  // Writer waits via RetryWatch -> prevents writer starvation (new readers blocked!)
  let (w_st, w_watch) = @Stm.run_tx_watch(tx => lock.acquire_write(tx))
  assert_eq(w_st, @Stm.TxStatus::Retry)
  let writer_woke : Ref[Int32] = { val: 0, }
  let w_unsub = w_watch.subscribe(() => writer_woke.val = writer_woke.val + 1)

  // New anonymous reader is blocked while writer is waiting
  assert_eq(
    @Stm.run_tx(tx => lock.try_acquire_read(tx)),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(@Stm.run_tx(tx => lock.acquire_read(tx)), @Stm.TxStatus::Retry)

  // Releasing first reader wakes writer to re-check; writer re-subscribes while 1 reader remains
  // and continues blocking new readers until the second reader releases!
  ignore(@Stm.run_tx(tx => lock.release_read(tx)))
  assert_eq(writer_woke.val, 1)
  w_unsub()
  assert_eq(@Stm.run_tx(tx => lock.read_locks(tx)), @Stm.TxStatus::Committed(1))
  let (w_st2, w_watch2) = @Stm.run_tx_watch(tx => lock.acquire_write(tx))
  assert_eq(w_st2, @Stm.TxStatus::Retry)
  let writer_woke2 : Ref[Int32] = { val: 0, }
  let w_unsub2 = w_watch2.subscribe(() => {
    writer_woke2.val = writer_woke2.val + 1
  })
  assert_eq(
    @Stm.run_tx(tx => lock.try_acquire_read(tx)),
    @Stm.TxStatus::Committed(false),
  )
  ignore(@Stm.run_tx(tx => lock.release_read(tx)))
  assert_eq(writer_woke2.val, 1)
  w_unsub2()

  // Writer now acquires exclusive lock; readers & other writers blocked
  assert_eq(
    @Stm.run_tx(tx => {
      (
        lock.acquire_write(tx),
        lock.write_locked(tx),
        lock.locked(tx),
        lock.try_acquire_read(tx),
        lock.try_acquire_write(tx),
      )
    }),
    @Stm.TxStatus::Committed((true, true, true, false, false)),
  )
  ignore(@Stm.run_tx(tx => lock.release_write(tx)))
  assert_eq(@Stm.run_tx(tx => lock.locked(tx)), @Stm.TxStatus::Committed(false))

  // Owner-scoped reentrancy + writer starvation cancel hygiene
  let r_owner1 = @Stm.run_tx(tx => {
    let w1 = lock.acquire_write(tx, owner_id=1UL)
    let w2 = lock.acquire_write(tx, owner_id=1UL)
    let r1 = lock.acquire_read(tx, owner_id=1UL)
    let other_r = lock.try_acquire_read(tx, owner_id=2UL)
    let other_w = lock.try_acquire_write(tx, owner_id=2UL)
    (w1, w2, r1, other_r, other_w, lock.read_locks(tx), lock.write_locked(tx))
  })
  assert_eq(
    r_owner1,
    @Stm.TxStatus::Committed((true, true, true, false, false, 1, true)),
  )
  // Release one write lock -> still write-locked (reentrant count 2 -> 1)
  ignore(@Stm.run_tx(tx => lock.release_write(tx, owner_id=1UL)))
  assert_eq(
    @Stm.run_tx(tx => lock.write_locked(tx)),
    @Stm.TxStatus::Committed(true),
  )
  // Release second write lock -> write unlocked, still 1 read lock held by owner 1
  ignore(@Stm.run_tx(tx => lock.release_write(tx, owner_id=1UL)))
  assert_eq(
    @Stm.run_tx(tx => (lock.write_locked(tx), lock.read_locks(tx))),
    @Stm.TxStatus::Committed((false, 1)),
  )

  // Owner 2 waits for write lock -> owner 1 can still re-enter read lock (no deadlock),
  // while new owner 3 is blocked; cancelling owner 2's watch immediately unblocks owner 3!
  let (_, w2_watch) = @Stm.run_tx_watch(tx => {
    lock.acquire_write(tx, owner_id=2UL)
  })
  let w2_unsub = w2_watch.subscribe(() => ())
  assert_eq(
    @Stm.run_tx(tx => {
      (
        lock.try_acquire_read(tx, owner_id=1UL),
        lock.try_acquire_read(tx, owner_id=3UL),
      )
    }),
    @Stm.TxStatus::Committed((true, false)),
  )
  w2_unsub()
  // After writer 2 cancels, owner 3 can immediately acquire read lock (zero waiter leaks!)
  assert_eq(
    @Stm.run_tx(tx => lock.try_acquire_read(tx, owner_id=3UL)),
    @Stm.TxStatus::Committed(true),
  )
  ignore(
    @Stm.run_tx(tx => {
      lock.release_read(tx, owner_id=1UL)
      lock.release_read(tx, owner_id=1UL)
      lock.release_read(tx, owner_id=3UL)
    }),
  )
  assert_eq(@Stm.run_tx(tx => lock.locked(tx)), @Stm.TxStatus::Committed(false))
  assert_eq(@Stm.active_tx_depth(), 0)
}

///|
test "Stm adversarial commit atomicity, sibling unsubscribe, or_else conflict, take_between min=0, and cancelled-writer read wakeup" {
  // 1. Atomic multi-ref commit & active_tx_depth() == 0 during notify_waiters
  let ra = @Stm.TxRef::new(0)
  let rb = @Stm.TxRef::new(0)
  let (_, watch_a) = @Stm.run_tx_watch(tx => {
    ignore(tx.get(ra))
    tx.retry_tx()
  })
  let observed_a : Ref[Int32] = { val: -1, }
  let observed_b : Ref[Int32] = { val: -1, }
  let observed_depth : Ref[Int32] = { val: -1, }
  let nested_tx_ok : Ref[Bool] = { val: false, }
  let unsub_a = watch_a.subscribe(() => {
    observed_a.val = ra.unsafe_get()
    observed_b.val = rb.unsafe_get()
    observed_depth.val = @Stm.active_tx_depth()
    let fresh = @Stm.run_tx(tx => tx.get(ra) + tx.get(rb))
    nested_tx_ok.val = fresh == @Stm.TxStatus::Committed(30)
  })
  assert_eq(
    @Stm.run_tx(tx => {
      tx.set(ra, 10)
      tx.set(rb, 20)
    }),
    @Stm.TxStatus::Committed(()),
  )
  assert_eq(observed_a.val, 10)
  assert_eq(observed_b.val, 20)
  assert_eq(observed_depth.val, 0)
  assert_true(nested_tx_ok.val)
  unsub_a()

  // 2. Sibling RetryWatch unsubscribed inside another waiter callback must NOT fire
  let shared = @Stm.TxRef::new(0)
  let (_, w1) = @Stm.run_tx_watch(tx => {
    ignore(tx.get(shared))
    tx.retry_tx()
  })
  let (_, w2) = @Stm.run_tx_watch(tx => {
    ignore(tx.get(shared))
    tx.retry_tx()
  })
  let fired1 : Ref[Int32] = { val: 0, }
  let fired2 : Ref[Int32] = { val: 0, }
  let unsub2_holder : Ref[() -> Unit] = { val: () => (), }
  let unsub1 = w1.subscribe(() => {
    fired1.val = fired1.val + 1
    (unsub2_holder.val)()
  })
  let unsub2 = w2.subscribe(() => fired2.val = fired2.val + 1)
  unsub2_holder.val = unsub2
  ignore(@Stm.run_tx(tx => tx.set(shared, 1)))
  assert_eq(fired1.val, 1)
  assert_eq(fired2.val, 0)
  assert_eq(shared.waiter_count(), 0)
  unsub1()
  unsub2()

  // 3. Top-level or_else_watch validates left's read set when right attempts commit
  let left_ref = @Stm.TxRef::new(0)
  let right_ref = @Stm.TxRef::new(0)
  let (oe_st, _) = @Stm.or_else_watch(
    tx => {
      if tx.get(left_ref) == 0 {
        tx.retry_tx()
      }
      "left"
    },
    tx => {
      // Concurrent writer invalidates left_ref before right commits!
      ignore(@Stm.run_tx_isolated(other => other.set(left_ref, 1)))
      tx.set(right_ref, 42)
      "right"
    },
  )
  assert_eq(oe_st, @Stm.TxStatus::Conflict)
  assert_eq(right_ref.unsafe_get(), 0)
  assert_eq(right_ref.version(), 0UL)

  // 4. TxQueue::take_between with min == 0 and max > 0 takes available items without retrying
  let tq : @Stm.TxQueue[Int32] = @Stm.TxQueue::unbounded()
  assert_eq(
    @Stm.run_tx(tx => tq.take_between(tx, 0, 3)),
    @Stm.TxStatus::Committed([]),
  )
  ignore(@Stm.run_tx(tx => tq.offer_all(tx, [10, 20, 30, 40][:])))
  assert_eq(
    @Stm.run_tx(tx => tq.take_between(tx, 0, 2)),
    @Stm.TxStatus::Committed([10, 20]),
  )
  assert_eq(
    @Stm.run_tx(tx => tq.take_between(tx, 3, 2)),
    @Stm.TxStatus::Committed([]),
  )
  assert_eq(
    @Stm.run_tx(tx => tq.take_between(tx, 0, 0)),
    @Stm.TxStatus::Committed([]),
  )
  assert_eq(
    @Stm.run_tx(tx => tq.take_all(tx)),
    @Stm.TxStatus::Committed([30, 40]),
  )

  // 5. TxReentrantLock: parked acquire_read RetryWatch wakes immediately when waiting
  // writer cancels while Reader 1 still holds the read lock (zero deadlock!)
  let rw = @Stm.TxReentrantLock::new()
  assert_eq(
    @Stm.run_tx(tx => rw.acquire_read(tx, owner_id=1UL)),
    @Stm.TxStatus::Committed(true),
  )
  // Writer 1 parks on acquire_write
  let (w_st, w_watch) = @Stm.run_tx_watch(tx => {
    rw.acquire_write(tx, owner_id=2UL)
  })
  assert_eq(w_st, @Stm.TxStatus::Retry)
  let w_unsub = w_watch.subscribe(() => ())
  // Reader 2 parks on acquire_read because Writer 1 is waiting
  let (r2_st, r2_watch) = @Stm.run_tx_watch(tx => {
    rw.acquire_read(tx, owner_id=3UL)
  })
  assert_eq(r2_st, @Stm.TxStatus::Retry)
  let r2_woke : Ref[Int32] = { val: 0, }
  let r2_unsub = r2_watch.subscribe(() => r2_woke.val = r2_woke.val + 1)
  assert_eq(r2_woke.val, 0)
  // Writer 1 cancels while Reader 1 STILL holds the read lock!
  w_unsub()
  // Reader 2 MUST wake immediately and be able to acquire the read lock!
  assert_eq(r2_woke.val, 1)
  r2_unsub()
  assert_eq(
    @Stm.run_tx(tx => (rw.acquire_read(tx, owner_id=3UL), rw.read_locks(tx))),
    @Stm.TxStatus::Committed((true, 2)),
  )
  ignore(
    @Stm.run_tx(tx => {
      rw.release_read(tx, owner_id=1UL)
      rw.release_read(tx, owner_id=3UL)
    }),
  )
  assert_eq(@Stm.run_tx(tx => rw.locked(tx)), @Stm.TxStatus::Committed(false))
  assert_eq(@Stm.active_tx_depth(), 0)
}

///|
suberror LockBodyFail {
  LockBodyFail(String)
}

///|
test "Stm make aliases, TxQueue end/is_done/clear/take_n/poll, TxSemaphore, TxReentrantLock with_locks, TxPubSub shutdown" {
  // Verify #alias(make) across all transactional containers
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::make(4)
  let sem = @Stm.TxSemaphore::make(3)
  let def : @Stm.TxDeferred[Int32, String] = @Stm.TxDeferred::make()
  let map : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::make()
  let set : @Stm.TxHashSet[Int32] = @Stm.TxHashSet::make()
  let pq : @Stm.TxPriorityQueue[Int32] = @Stm.TxPriorityQueue::make((a, b) => {
    a.compare(b)
  })
  let ps : @Stm.TxPubSub[Int32] = @Stm.TxPubSub::make()
  let rw = @Stm.TxReentrantLock::make()
  let sref = @Stm.TxSubscriptionRef::make(7)
  ignore(
    @Stm.run_tx(tx => {
      ignore(def.succeed(tx, 1))
      map.set(tx, "k", 1)
      ignore(set.add(tx, 1))
      pq.offer(tx, 1)
      sref.set(tx, 8)
    }),
  )
  assert_eq(@Stm.run_tx(tx => sref.get(tx)), @Stm.TxStatus::Committed(8))

  // TxQueue: poll (non-blocking), take_n, clear, end, is_done
  assert_eq(@Stm.run_tx(tx => q.poll(tx)), @Stm.TxStatus::Committed(None))
  assert_eq(
    @Stm.run_tx(tx => q.offer_all(tx, [1, 2][:])),
    @Stm.TxStatus::Committed([]),
  )
  assert_eq(@Stm.run_tx(tx => q.take_n(tx, 3)), @Stm.TxStatus::Retry)
  assert_eq(@Stm.run_tx(tx => q.offer(tx, 3)), @Stm.TxStatus::Committed(true))
  assert_eq(
    @Stm.run_tx(tx => q.take_n(tx, 3)),
    @Stm.TxStatus::Committed([1, 2, 3]),
  )
  assert_eq(
    @Stm.run_tx(tx => q.offer_all(tx, [10, 20, 30][:])),
    @Stm.TxStatus::Committed([]),
  )
  assert_eq(@Stm.run_tx(tx => q.poll(tx)), @Stm.TxStatus::Committed(Some(10)))
  assert_eq(@Stm.run_tx(tx => q.clear(tx)), @Stm.TxStatus::Committed([20, 30]))
  assert_eq(@Stm.run_tx(tx => q.is_empty(tx)), @Stm.TxStatus::Committed(true))

  // Graceful end allows draining buffered items before is_done becomes true
  assert_eq(
    @Stm.run_tx(tx => q.offer_all(tx, [100, 200, 300][:])),
    @Stm.TxStatus::Committed([]),
  )
  assert_eq(@Stm.run_tx(tx => q.end(tx)), @Stm.TxStatus::Committed(true))
  assert_eq(@Stm.run_tx(tx => q.end(tx)), @Stm.TxStatus::Committed(false))
  assert_eq(
    @Stm.run_tx(tx => (q.is_shutdown(tx), q.is_done(tx))),
    @Stm.TxStatus::Committed((false, false)),
  )
  assert_eq(
    @Stm.run_tx(tx => q.offer(tx, 400)),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(
    @Stm.run_tx(tx => q.try_offer(tx, 400)),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(
    @Stm.run_tx(tx => q.offer_all(tx, [400][:])),
    @Stm.TxStatus::Committed([400]),
  )
  assert_eq(
    @Stm.run_tx(tx => q.take_n(tx, 2)),
    @Stm.TxStatus::Committed([100, 200]),
  )
  assert_eq(@Stm.run_tx(tx => q.is_done(tx)), @Stm.TxStatus::Committed(false))
  // Ended queue with fewer than n items drains remaining without retrying
  assert_eq(@Stm.run_tx(tx => q.take_n(tx, 5)), @Stm.TxStatus::Committed([300]))
  assert_eq(@Stm.run_tx(tx => q.is_done(tx)), @Stm.TxStatus::Committed(true))
  assert_eq(@Stm.run_tx(tx => q.take(tx)), @Stm.TxStatus::Committed(None))

  // TxSemaphore: capacity, try_acquire, acquire_n, release_n
  assert_eq(sem.capacity(), 3)
  assert_eq(
    @Stm.run_tx(tx => sem.try_acquire(tx, 4)),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(
    @Stm.run_tx(tx => (sem.try_acquire(tx, 2), sem.available(tx))),
    @Stm.TxStatus::Committed((true, 1)),
  )
  assert_eq(@Stm.run_tx(tx => sem.acquire_n(tx, 2)), @Stm.TxStatus::Retry)
  assert_eq(
    @Stm.run_tx(tx => {
      sem.release_n(tx, 10)
      sem.available(tx)
    }),
    @Stm.TxStatus::Committed(3),
  )
  assert_eq(
    @Stm.run_tx(tx => (sem.acquire_n(tx, 3), sem.available(tx))),
    @Stm.TxStatus::Committed((true, 0)),
  )

  // TxReentrantLock: with_read_lock & with_write_lock guaranteed defer release
  let read_res = @Stm.run_tx(tx => {
    let val = rw.with_read_lock(tx, owner_id=10UL, () => (rw.read_locks(tx), 42))
    (val, rw.locked(tx))
  })
  assert_eq(read_res, @Stm.TxStatus::Committed((Some((1, 42)), false)))

  // Raising inside with_write_lock releases the write lock via defer even when caught in tx
  let write_caught = @Stm.run_tx(tx => {
    let mut threw = false
    let mut held_inside = false
    try {
      let _ : Unit? = rw.with_write_lock(tx, owner_id=20UL, () => {
        held_inside = rw.write_locked(tx)
        raise LockBodyFail("boom")
      })
    } catch {
      LockBodyFail(_) => threw = true
    }
    (held_inside, threw, rw.locked(tx))
  })
  assert_eq(write_caught, @Stm.TxStatus::Committed((true, true, false)))

  // Raising all the way out of run_tx_raising unwinds lock and tx cleanly
  let outer_caught = try {
    let _ : @Stm.TxStatus[Int32?] = @Stm.run_tx_raising(tx => {
      rw.with_write_lock(tx, owner_id=20UL, () => raise LockBodyFail("outer"))
    })
    false
  } catch {
    LockBodyFail(_) => true
  }
  assert_true(outer_caught)
  assert_eq(@Stm.run_tx(tx => rw.locked(tx)), @Stm.TxStatus::Committed(false))

  // Contention returns Retry from with_read_lock
  assert_eq(
    @Stm.run_tx(tx => rw.acquire_write(tx, owner_id=1UL)),
    @Stm.TxStatus::Committed(true),
  )
  assert_eq(
    @Stm.run_tx(tx => rw.with_read_lock(tx, owner_id=2UL, () => 99)),
    @Stm.TxStatus::Retry,
  )
  ignore(@Stm.run_tx(tx => rw.release_write(tx, owner_id=1UL)))

  // TxPubSub: shutdown & is_shutdown
  let sub1 = match @Stm.run_tx(tx => ps.subscribe(tx)) {
    Committed(s) => s
    _ => fail("expected sub1")
  }
  assert_eq(
    @Stm.run_tx(tx => ps.is_shutdown(tx)),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(
    @Stm.run_tx(tx => ps.publish(tx, 77)),
    @Stm.TxStatus::Committed(true),
  )
  ignore(@Stm.run_tx(tx => ps.shutdown(tx)))
  assert_eq(
    @Stm.run_tx(tx => (ps.is_shutdown(tx), ps.subscriber_count(tx))),
    @Stm.TxStatus::Committed((true, 0)),
  )
  assert_eq(
    @Stm.run_tx(tx => ps.publish(tx, 88)),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(
    @Stm.run_tx(tx => ps.publish_all(tx, [89][:])),
    @Stm.TxStatus::Committed(false),
  )
  assert_eq(@Stm.run_tx(tx => sub1.recv(tx)), @Stm.TxStatus::Committed(None))
  let sub_after = match @Stm.run_tx(tx => ps.subscribe(tx)) {
    Committed(s) => s
    _ => fail("expected sub_after")
  }
  assert_eq(
    @Stm.run_tx(tx => sub_after.recv(tx)),
    @Stm.TxStatus::Committed(None),
  )
  assert_eq(@Stm.active_tx_depth(), 0)
}
