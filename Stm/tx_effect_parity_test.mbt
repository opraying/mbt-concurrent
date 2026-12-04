///|
fn[A] commit(f : (@Stm.TxJournal) -> A) -> A {
  match @Stm.run_tx(f) {
    Committed(a) => a
    _ => abort("transaction did not commit")
  }
}

///|
test "TxChunk: make/from_iterable, take/drop, append_all/prepend_all, update/modify" {
  let chunk : @Stm.TxChunk[Int32] = @Stm.TxChunk::make([1, 2, 3, 4, 5])
  assert_true(commit(tx => chunk.is_non_empty(tx)))
  assert_eq(commit(tx => chunk.size(tx)), 5)
  commit(tx => chunk.drop(tx, 1))
  commit(tx => chunk.take(tx, 3))
  assert_eq(commit(tx => chunk.to_array(tx)), [2, 3, 4])
  commit(tx => chunk.drop(tx, 0))
  commit(tx => chunk.drop(tx, -4))
  assert_eq(commit(tx => chunk.to_array(tx)), [2, 3, 4])
  commit(tx => {
    chunk.append_all(tx, [8, 9])
    chunk.prepend_all(tx, [0, 1])
  })
  assert_eq(commit(tx => chunk.to_array(tx)), [0, 1, 2, 3, 4, 8, 9])
  commit(tx => chunk.update(tx, xs => xs.filter(x => x % 2 == 0)))
  let sum = commit(tx => {
    chunk.modify(tx, xs => (xs.fold(init=0, (a, b) => a + b), []))
  })
  assert_eq(sum, 14)
  assert_false(commit(tx => chunk.is_non_empty(tx)))
  commit(tx => chunk.take(tx, -1))
  commit(tx => chunk.drop(tx, 99))
  assert_eq(commit(tx => chunk.to_array(tx)), [])
  // an aborted transaction leaves the committed contents untouched
  let other : @Stm.TxChunk[Int32] = @Stm.TxChunk::from_iterable([7])
  let status = @Stm.run_tx(tx => {
    other.append_all(tx, [1, 2])
    other.drop(tx, 1)
    tx.abort_tx()
  })
  assert_eq(status, Aborted)
  assert_eq(commit(tx => other.to_array(tx)), [7])
}

///|
test "TxDeferred::done completes once" {
  let d : @Stm.TxDeferred[Int32, String] = @Stm.TxDeferred::new()
  assert_true(commit(tx => d.done(tx, Err("x"))))
  assert_false(commit(tx => d.done(tx, Ok(1))))
  assert_eq(commit(tx => d.poll(tx)), Some(Err("x")))
}

///|
test "TxHashMap: bulk ops, queries and derived maps" {
  let m : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::from_iterable([
    ("a", 1),
    ("b", 2),
    ("c", 3),
  ])
  assert_true(commit(tx => m.is_non_empty(tx)))
  assert_true(commit(tx => m.has(tx, "a")))
  assert_false(commit(tx => m.has(tx, "z")))
  assert_eq(commit(tx => m.entries(tx)), [("a", 1), ("b", 2), ("c", 3)])
  assert_eq(commit(tx => m.to_entries(tx)), [("a", 1), ("b", 2), ("c", 3)])
  assert_eq(commit(tx => m.to_values(tx)), [1, 2, 3])
  let snap = commit(tx => m.snapshot(tx))
  commit(tx => m.set_many(tx, [("d", 4), ("a", 10)]))
  assert_eq(snap.get("a"), Some(1))
  assert_eq(snap.get("d"), None)
  assert_eq(commit(tx => m.get(tx, "a")), Some(10))
  assert_eq(commit(tx => m.remove_many(tx, ["b", "zz", "d"])), 2)
  assert_eq(commit(tx => m.remove_many(tx, ["nope"])), 0)
  assert_eq(commit(tx => m.keys(tx)), ["a", "c"])
  commit(tx => m.modify_at(tx, "c", v => v.map(x => x + 1)))
  assert_eq(commit(tx => m.get(tx, "c")), Some(4))
  assert_eq(commit(tx => m.modify(tx, "c", x => x * 10)), Some(4))
  assert_eq(commit(tx => m.modify(tx, "zz", x => x * 10)), None)
  assert_eq(commit(tx => m.get(tx, "c")), Some(40))
  commit(tx => m.modify_at(tx, "c", _ => Some(4)))
  assert_eq(
    commit(tx => m.reduce(tx, 0, (acc, v, k) => acc + v + k.length())),
    16,
  )
  let seen : Array[String] = []
  commit(tx => m.each(tx, (v, k) => seen.push("\{k}=\{v}")))
  assert_eq(seen, ["a=10", "c=4"])
  assert_true(commit(tx => m.some(tx, (v, _) => v > 9)))
  assert_true(commit(tx => m.has_by(tx, (_, k) => k == "c")))
  assert_false(commit(tx => m.some(tx, (v, _) => v > 10)))
  assert_true(commit(tx => m.every(tx, (v, _) => v >= 4)))
  assert_false(commit(tx => m.every(tx, (v, _) => v > 4)))
  assert_eq(commit(tx => m.find_first(tx, (v, _) => v < 10)), Some(("c", 4)))
  assert_eq(commit(tx => m.find_first(tx, (v, _) => v < 0)), None)
  let doubled = commit(tx => m.map(tx, (v, k) => "\{k}\{v * 2}"))
  assert_eq(commit(tx => doubled.to_array(tx)), [("a", "a20"), ("c", "c8")])
  let small = commit(tx => m.filter(tx, (v, _) => v < 10))
  assert_eq(commit(tx => small.to_array(tx)), [("c", 4)])
  let opt = commit(tx => {
    m.filter_map(tx, (v, _) => if v > 5 { Some(Some(v)) } else { Some(None) })
  })
  let compacted = commit(tx => opt.compact(tx))
  assert_eq(commit(tx => compacted.to_array(tx)), [("a", 10)])
  let flat : @Stm.TxHashMap[Int32, String] = commit(tx => {
    m.flat_map(tx, (v, k) => @Stm.TxHashMap::from_entries([(v, k), (v + 1, k)]))
  })
  assert_eq(commit(tx => flat.to_array(tx)), [
    (10, "a"),
    (11, "a"),
    (4, "c"),
    (5, "c"),
  ])
  // derived maps are independent of the source
  commit(tx => small.set(tx, "x", 0))
  assert_false(commit(tx => m.has(tx, "x")))
  let extra : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::from_entries([
    ("c", 0),
    ("e", 5),
  ])
  commit(tx => m.union(tx, extra))
  assert_eq(commit(tx => m.to_array(tx)), [("a", 10), ("c", 0), ("e", 5)])
  let empty : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::empty()
  assert_false(commit(tx => empty.is_non_empty(tx)))
  assert_true(commit(tx => empty.every(tx, (_, _) => false)))
  // retry rolls back bulk writes
  let status = @Stm.run_tx(tx => {
    m.set_many(tx, [("q", 1)])
    ignore(m.remove_many(tx, ["a"]))
    tx.retry_tx()
  })
  assert_eq(status, Retry)
  assert_eq(commit(tx => m.keys(tx)), ["a", "c", "e"])
}

///|
test "TxHashSet: conversions, predicates and derived sets" {
  let s : @Stm.TxHashSet[Int32] = @Stm.TxHashSet::from_iterable([1, 2, 3, 4])
  let core : @hashset.HashSet[Int32] = @hashset.HashSet([2, 3])
  let sub = @Stm.TxHashSet::from_hash_set(core)
  assert_true(commit(tx => s.is_non_empty(tx)))
  assert_true(commit(tx => s.has(tx, 4)))
  assert_true(commit(tx => sub.is_subset(tx, s)))
  assert_false(commit(tx => s.is_subset(tx, sub)))
  let inter = commit(tx => s.intersection(tx, sub))
  assert_eq(commit(tx => inter.to_array(tx)), [2, 3])
  let diff = commit(tx => s.difference(tx, sub))
  assert_eq(commit(tx => diff.to_array(tx)), [1, 4])
  assert_true(commit(tx => s.some(tx, x => x == 3)))
  assert_false(commit(tx => s.some(tx, x => x > 4)))
  assert_true(commit(tx => s.every(tx, x => x > 0)))
  assert_false(commit(tx => s.every(tx, x => x > 1)))
  assert_eq(commit(tx => s.reduce(tx, 0, (a, b) => a + b)), 10)
  let parity = commit(tx => s.map(tx, x => x % 2))
  assert_eq(commit(tx => parity.to_array(tx)), [1, 0])
  let evens = commit(tx => s.filter(tx, x => x % 2 == 0))
  assert_eq(commit(tx => evens.to_array(tx)), [2, 4])
  let back = commit(tx => evens.to_hash_set(tx))
  assert_eq(back.length(), 2)
  assert_true(back.contains(2) && back.contains(4))
  commit(tx => evens.clear(tx))
  assert_false(commit(tx => evens.is_non_empty(tx)))
  assert_true(commit(tx => evens.is_subset(tx, sub)))
  assert_true(commit(tx => s.has(tx, 2)))
  let empty : @Stm.TxHashSet[Int32] = @Stm.TxHashSet::empty()
  assert_true(commit(tx => empty.every(tx, _ => false)))
}

///|
test "TxPriorityQueue: from_iterable, to_array, retain_if/remove_if, peek_option" {
  let q : @Stm.TxPriorityQueue[Int32] = @Stm.TxPriorityQueue::from_iterable(
    (a, b) => a.compare(b),
    [5, 1, 4, 2, 3],
  )
  assert_true(commit(tx => q.is_non_empty(tx)))
  assert_eq(commit(tx => q.size(tx)), 5)
  assert_eq(commit(tx => q.to_array(tx)), [1, 2, 3, 4, 5])
  assert_eq(commit(tx => q.size(tx)), 5)
  assert_eq(commit(tx => q.remove_if(tx, x => x % 2 == 0)), 2)
  assert_eq(commit(tx => q.to_array(tx)), [1, 3, 5])
  assert_eq(commit(tx => q.retain_if(tx, x => x > 1)), 1)
  assert_eq(commit(tx => q.retain_if(tx, _ => true)), 0)
  assert_eq(commit(tx => q.peek_option(tx)), Some(3))
  assert_eq(commit(tx => q.take(tx)), Some(3))
  assert_eq(commit(tx => q.take(tx)), Some(5))
  assert_eq(commit(tx => q.peek_option(tx)), None)
  let empty : @Stm.TxPriorityQueue[Int32] = @Stm.TxPriorityQueue::empty((a, b) => {
    a.compare(b)
  })
  assert_false(commit(tx => empty.is_non_empty(tx)))
  assert_eq(commit(tx => empty.to_array(tx)), [])
}

///|
test "TxPubSub: strategies, size/is_full and await_shutdown wake-up" {
  let bounded : @Stm.TxPubSub[Int32] = @Stm.TxPubSub::bounded(2)
  assert_eq(bounded.capacity(), 2)
  assert_true(commit(tx => bounded.is_empty(tx)))
  let sub = commit(tx => bounded.acquire_subscriber(tx))
  assert_true(commit(tx => bounded.publish(tx, 1)))
  assert_true(commit(tx => bounded.is_non_empty(tx)))
  assert_false(commit(tx => bounded.is_full(tx)))
  assert_true(commit(tx => bounded.publish(tx, 2)))
  assert_eq(commit(tx => bounded.size(tx)), 2)
  assert_true(commit(tx => bounded.is_full(tx)))
  // back-pressure: a full bounded hub retries the publisher and wakes it when drained
  let (status, watch) = @Stm.run_tx_watch(tx => bounded.publish(tx, 3))
  assert_eq(status, Retry)
  let woke : Ref[Int32] = { val: 0, }
  let cancel = watch.subscribe(() => woke.val += 1)
  assert_eq(commit(tx => sub.recv(tx)), Some(1))
  assert_true(woke.val >= 1)
  cancel()
  assert_true(commit(tx => bounded.publish(tx, 3)))

  let dropping : @Stm.TxPubSub[Int32] = @Stm.TxPubSub::dropping(1)
  let dsub = commit(tx => dropping.subscribe(tx))
  assert_true(commit(tx => dropping.publish(tx, 1)))
  assert_false(commit(tx => dropping.publish(tx, 2)))
  assert_eq(commit(tx => dsub.try_recv(tx)), Some(1))
  assert_eq(commit(tx => dsub.try_recv(tx)), None)

  let sliding : @Stm.TxPubSub[Int32] = @Stm.TxPubSub::sliding(1)
  let ssub = commit(tx => sliding.subscribe(tx))
  assert_true(commit(tx => sliding.publish(tx, 1)))
  assert_true(commit(tx => sliding.publish(tx, 2)))
  assert_eq(commit(tx => ssub.try_recv(tx)), Some(2))

  let unbounded : @Stm.TxPubSub[Int32] = @Stm.TxPubSub::unbounded()
  assert_eq(unbounded.capacity(), 2147483647)
  assert_false(commit(tx => unbounded.is_full(tx)))
  let (waiting, shutdown_watch) = @Stm.run_tx_watch(tx => {
    unbounded.await_shutdown(tx)
  })
  assert_eq(waiting, Retry)
  let notified : Ref[Bool] = { val: false, }
  let stop = shutdown_watch.subscribe(() => notified.val = true)
  commit(tx => unbounded.shutdown(tx))
  assert_true(notified.val)
  stop()
  assert_true(commit(tx => unbounded.await_shutdown(tx)))
}

///|
test "TxQueue: bounded alias, is_open/is_closing and await_completion wake-up" {
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::bounded(2)
  assert_eq(q.capacity, 2)
  assert_true(commit(tx => q.is_open(tx)))
  assert_false(commit(tx => q.is_non_empty(tx)))
  assert_true(commit(tx => q.offer(tx, 1)))
  assert_true(commit(tx => q.is_non_empty(tx)))
  assert_eq(commit(tx => q.size(tx)), 1)
  assert_false(commit(tx => q.is_closing(tx)))
  assert_true(commit(tx => q.end(tx)))
  assert_false(commit(tx => q.is_open(tx)))
  assert_true(commit(tx => q.is_closing(tx)))
  let (status, watch) = @Stm.run_tx_watch(tx => q.await_completion(tx))
  assert_eq(status, Retry)
  let woke : Ref[Bool] = { val: false, }
  let cancel = watch.subscribe(() => woke.val = true)
  assert_eq(commit(tx => q.take(tx)), Some(1))
  assert_true(woke.val)
  cancel()
  assert_false(commit(tx => q.is_closing(tx)))
  assert_true(commit(tx => q.await_completion(tx)))
  let s : @Stm.TxQueue[Int32] = @Stm.TxQueue::unbounded()
  ignore(commit(tx => s.offer(tx, 1)))
  assert_true(commit(tx => s.shutdown(tx)))
  assert_false(commit(tx => s.is_open(tx)))
  assert_false(commit(tx => s.is_closing(tx)))
  assert_true(commit(tx => s.await_completion(tx)))
}

///|
test "TxReentrantLock: write_locks, read_locked and with_lock" {
  let lock = @Stm.TxReentrantLock::new()
  assert_eq(commit(tx => lock.write_locks(tx)), 0)
  assert_false(commit(tx => lock.read_locked(tx)))
  assert_eq(commit(tx => lock.acquire_write(tx, owner_id=7UL)), 1)
  assert_eq(commit(tx => lock.acquire_write(tx, owner_id=7UL)), 2)
  assert_eq(commit(tx => lock.write_locks(tx)), 2)
  assert_eq(commit(tx => lock.release_write(tx, owner_id=7UL)), 1)
  assert_eq(commit(tx => lock.release_write(tx, owner_id=7UL)), 0)
  assert_eq(commit(tx => lock.write_locks(tx)), 0)
  assert_eq(commit(tx => lock.acquire_read(tx)), 1)
  assert_true(commit(tx => lock.read_locked(tx)))
  assert_eq(commit(tx => lock.release_read(tx)), 0)
  assert_false(commit(tx => lock.read_locked(tx)))
  let inside = commit(tx => lock.with_lock(tx, () => lock.write_locks(tx)))
  assert_eq(inside, Some(1))
  assert_eq(commit(tx => lock.write_locks(tx)), 0)
}

///|
test "TxSemaphore: try_acquire_n and with_permit(s) release on return and raise" {
  let sem = @Stm.TxSemaphore::new(3)
  assert_true(commit(tx => sem.try_acquire_n(tx, 2)))
  assert_false(commit(tx => sem.try_acquire_n(tx, 2)))
  commit(tx => sem.release(tx, 2))
  let seen = sem.with_permits(2, () => commit(tx => sem.available(tx)))
  assert_eq(seen, Some(1))
  assert_eq(commit(tx => sem.available(tx)), 3)
  let nested = sem.with_permit(() => sem.with_permits(3, () => 1))
  assert_eq(nested, Some(None))
  assert_eq(commit(tx => sem.available(tx)), 3)
  let ran : Ref[Bool] = { val: false, }
  let too_many = sem.with_permits(4, () => ran.val = true)
  assert_eq(too_many, None)
  assert_false(ran.val)
  let raised = try {
    let _ : Unit? = sem.with_permit(() => raise Failure("boom"))
    false
  } catch {
    _ => true
  }
  assert_true(raised)
  assert_eq(commit(tx => sem.available(tx)), 3)
}

///|
test "TxSubscriptionRef: modify/get_and_set/get_and_update broadcast to changes" {
  let r = @Stm.TxSubscriptionRef::new(1)
  let sub = commit(tx => r.changes(tx))
  assert_eq(commit(tx => r.modify(tx, x => ("was \{x}", x + 1))), "was 1")
  assert_eq(commit(tx => r.get_and_set(tx, 10)), 2)
  assert_eq(commit(tx => r.get_and_update(tx, x => x * 2)), 10)
  assert_eq(commit(tx => r.update_and_get(tx, x => x + 1)), 21)
  let got : Array[Int32] = []
  while commit(tx => sub.try_recv(tx)) is Some(v) {
    got.push(v)
  }
  assert_eq(got, [1, 2, 10, 20, 21])
  // an aborted modify neither changes the value nor publishes
  let status = @Stm.run_tx(tx => {
    ignore(r.get_and_set(tx, 99))
    tx.abort_tx()
  })
  assert_eq(status, Aborted)
  assert_eq(commit(tx => r.get(tx)), 21)
  assert_eq(commit(tx => sub.try_recv(tx)), None)
}
