// Replays the Effect Stm oracle (scripts/oracle/suites/stm.mjs): scripts of
// transactions on one transactional structure, each committed or aborted, and
// "blocking" scripts where retried transactions wait for a commit.

///|
priv enum OstmBox {
  BRef(@Stm.TxRef[Int32])
  BQueue(@Stm.TxQueue[Int32])
  BHashMap(@Stm.TxHashMap[String, Int32])
  BHashSet(@Stm.TxHashSet[Int32])
  BChunk(@Stm.TxChunk[Int32])
  BPq(@Stm.TxPriorityQueue[Int32])
  BSem(@Stm.TxSemaphore)
  BDeferred(@Stm.TxDeferred[Int32, String])
  BLock(@Stm.TxReentrantLock)
  BPubSub(@Stm.TxPubSub[Int32])
  BSubRef(@Stm.TxSubscriptionRef[Int32])
  BPair(@Stm.TxRef[Int32], @Stm.TxRef[Int32])
}

///|
fn ostm_ints(xs : Array[Int32]) -> Json {
  Json::array(xs.map(x => Json::number(x.to_double())))
}

///|
fn ostm_sorted_ints(xs : Array[Int32]) -> Json {
  let ys = xs.copy()
  ys.sort()
  ostm_ints(ys)
}

///|
fn ostm_opt(x : Int32?) -> Json {
  match x {
    Some(v) => Json::number(v.to_double())
    None => Json::null()
  }
}

///|
fn ostm_int(j : Json) -> Int32 raise {
  guard j is Number(n, ..) else { fail("stm oracle: expected number") }
  n.to_int()
}

///|
fn ostm_int_list(j : Json) -> Array[Int32] raise {
  guard j is Array(xs) else { fail("stm oracle: expected array") }
  let out : Array[Int32] = []
  for x in xs {
    out.push(ostm_int(x))
  }
  out
}

///|
fn ostm_make(spec : Map[String, Json]) -> OstmBox raise {
  guard spec.get("kind") is Some(String(kind)) else { fail("stm oracle: kind") }
  let init = spec.get("init").unwrap_or(Json::null())
  let cap = match spec.get("cap") {
    Some(c) => ostm_int(c)
    None => 0
  }
  match kind {
    "ref" => BRef(@Stm.TxRef::new(ostm_int(init)))
    "queue" =>
      BQueue(
        match spec.get("strategy") {
          Some(String("dropping")) => @Stm.TxQueue::dropping(cap)
          Some(String("sliding")) => @Stm.TxQueue::sliding(cap)
          Some(String("unbounded")) => @Stm.TxQueue::unbounded()
          _ => @Stm.TxQueue::new(cap)
        },
      )
    "map" => {
      guard init is Array(pairs) else { fail("stm oracle: map init") }
      let entries : Array[(String, Int32)] = []
      for p in pairs {
        guard p is Array([String(k), v]) else { fail("stm oracle: pair") }
        entries.push((k, ostm_int(v)))
      }
      BHashMap(@Stm.TxHashMap::from_entries(entries[:]))
    }
    "set" => BHashSet(@Stm.TxHashSet::from_view(ostm_int_list(init)[:]))
    "chunk" => BChunk(@Stm.TxChunk::from_view(ostm_int_list(init)[:]))
    "pq" =>
      BPq(
        @Stm.TxPriorityQueue::from_iterable(
          (a, b) => a.compare(b),
          ostm_int_list(init)[:],
        ),
      )
    "sem" => BSem(@Stm.TxSemaphore::new(ostm_int(spec.get("permits").unwrap())))
    "lock" => BLock(@Stm.TxReentrantLock::new())
    "pubsub" =>
      BPubSub(
        match spec.get("strategy") {
          Some(String("dropping")) => @Stm.TxPubSub::dropping(cap)
          Some(String("sliding")) => @Stm.TxPubSub::sliding(cap)
          Some(String("unbounded")) => @Stm.TxPubSub::unbounded()
          _ => @Stm.TxPubSub::bounded(cap)
        },
      )
    "subref" => BSubRef(@Stm.TxSubscriptionRef::new(ostm_int(init)))
    "pair" => {
      let xs = ostm_int_list(init)
      BPair(@Stm.TxRef::new(xs[0]), @Stm.TxRef::new(xs[1]))
    }
    _ => BDeferred(@Stm.TxDeferred::new())
  }
}

///|
fn ostm_map_entries(
  m : @Stm.TxHashMap[String, Int32],
  j : @Stm.TxJournal,
) -> Json {
  let entries = m.to_array(j)
  entries.sort_by((a, b) => a.0.compare(b.0))
  Json::array(
    entries.map(e => {
      Json::array([Json::string(e.0), Json::number(e.1.to_double())])
    }),
  )
}

///|
fn ostm_op(
  box : OstmBox,
  j : @Stm.TxJournal,
  op : Map[String, Json],
) -> Json raise {
  guard op.get("o") is Some(String(name)) else { fail("stm oracle: op") }
  let args : Array[Json] = match op.get("args") {
    Some(Array(a)) => a
    _ => []
  }
  let arg = fn(i : Int32) -> Int32 raise { ostm_int(args[i]) }
  let key = fn(i : Int32) -> String raise {
    guard args[i] is String(s) else { fail("stm oracle: key") }
    s
  }
  let null = Json::null()
  let num = fn(n : Int32) { Json::number(n.to_double()) }
  match (box, name) {
    (BRef(r), "get") => num(r.get(j))
    (BRef(r), "set") => {
      r.set(j, arg(0))
      null
    }
    (BRef(r), "update") => {
      let d = arg(0)
      r.update(j, x => x + d)
      null
    }
    (BRef(r), "modify") => {
      let d = arg(0)
      num(r.modify(j, x => (x, x + d)))
    }
    (BQueue(q), "offer") => Json::boolean(q.offer(j, arg(0)))
    (BQueue(q), "offerAll") =>
      ostm_ints(q.offer_all(j, ostm_int_list(args[0])[:]))
    (BQueue(q), "poll") => ostm_opt(q.poll(j))
    (BQueue(q), "takeAll") => ostm_ints(q.take_all(j))
    (BQueue(q), "peek") => ostm_opt(q.peek(j))
    (BQueue(q), "size") => num(q.len(j))
    (BQueue(q), "isFull") => Json::boolean(q.is_full(j))
    (BQueue(q), "isEmpty") => Json::boolean(q.is_empty(j))
    (BQueue(q), "isNonEmpty") => Json::boolean(q.is_non_empty(j))
    (BQueue(q), "clear") => ostm_ints(q.clear(j))
    (BHashMap(m), "set") => {
      m.set(j, key(0), arg(1))
      null
    }
    (BHashMap(m), "get") => ostm_opt(m.get(j, key(0)))
    (BHashMap(m), "has") => Json::boolean(m.contains(j, key(0)))
    (BHashMap(m), "remove") => Json::boolean(m.remove(j, key(0)))
    (BHashMap(m), "modify") => {
      let d = arg(1)
      ostm_opt(m.modify(j, key(0), x => x + d))
    }
    (BHashMap(m), "size") => num(m.size(j))
    (BHashMap(m), "isEmpty") => Json::boolean(m.is_empty(j))
    (BHashMap(m), "clear") => {
      m.clear(j)
      null
    }
    (BHashMap(m), "entries") => ostm_map_entries(m, j)
    (BHashMap(m), "removeMany") => {
      guard args[0] is Array(ks) else { fail("stm oracle: keys") }
      let keys = ks.filter_map(k => if k is String(s) { Some(s) } else { None })
      ignore(m.remove_many(j, keys[:]))
      null
    }
    (BHashMap(m), "setMany") => {
      guard args[0] is Array(ps) else { fail("stm oracle: pairs") }
      let entries : Array[(String, Int32)] = []
      for p in ps {
        guard p is Array([String(k), v]) else { fail("stm oracle: pair") }
        entries.push((k, ostm_int(v)))
      }
      m.set_many(j, entries[:])
      null
    }
    (BHashMap(m), "isNonEmpty") => Json::boolean(m.is_non_empty(j))
    (BHashMap(m), "keys") => {
      let ks = m.keys(j)
      ks.sort()
      Json::array(ks.map(k => Json::string(k)))
    }
    (BHashMap(m), "values") => ostm_sorted_ints(m.values(j))
    (BHashMap(m), "everyGt") => {
      let t = arg(0)
      Json::boolean(m.every(j, (v, _k) => v > t))
    }
    (BHashMap(m), "someGt") => {
      let t = arg(0)
      Json::boolean(m.some(j, (v, _k) => v > t))
    }
    (BHashMap(m), "filterGt") => {
      let t = arg(0)
      ostm_map_entries(m.filter(j, (v, _k) => v > t), j)
    }
    (BHashMap(m), "mapAdd") => {
      let d = arg(0)
      ostm_map_entries(m.map(j, (v, _k) => v + d), j)
    }
    (BHashMap(m), "reduceSum") => num(m.reduce(j, 0, (acc, v, _k) => acc + v))
    (BHashSet(s), "add") => {
      ignore(s.add(j, arg(0)))
      null
    }
    (BHashSet(s), "remove") => Json::boolean(s.remove(j, arg(0)))
    (BHashSet(s), "has") => Json::boolean(s.contains(j, arg(0)))
    (BHashSet(s), "size") => num(s.size(j))
    (BHashSet(s), "clear") => {
      s.clear(j)
      null
    }
    (BHashSet(s), "values") => ostm_sorted_ints(s.to_array(j))
    (BHashSet(s), "union") => {
      let other = @Stm.TxHashSet::from_view(ostm_int_list(args[0])[:])
      ostm_sorted_ints(s.union(j, other).to_array(j))
    }
    (BHashSet(s), "intersection") => {
      let other = @Stm.TxHashSet::from_view(ostm_int_list(args[0])[:])
      ostm_sorted_ints(s.inter(j, other).to_array(j))
    }
    (BHashSet(s), "difference") => {
      let other = @Stm.TxHashSet::from_view(ostm_int_list(args[0])[:])
      ostm_sorted_ints(s.diff(j, other).to_array(j))
    }
    (BHashSet(s), "isSubset") => {
      let other = @Stm.TxHashSet::from_view(ostm_int_list(args[0])[:])
      Json::boolean(s.is_subset(j, other))
    }
    (BHashSet(s), "isEmpty") => Json::boolean(s.is_empty(j))
    (BHashSet(s), "isNonEmpty") => Json::boolean(s.is_non_empty(j))
    (BHashSet(s), "everyGt") => {
      let t = arg(0)
      Json::boolean(s.every(j, v => v > t))
    }
    (BHashSet(s), "someGt") => {
      let t = arg(0)
      Json::boolean(s.some(j, v => v > t))
    }
    (BHashSet(s), "filterEven") =>
      ostm_sorted_ints(s.filter(j, v => v % 2 == 0).to_array(j))
    (BHashSet(s), "mapDouble") =>
      ostm_sorted_ints(s.map(j, v => v * 2).to_array(j))
    (BHashSet(s), "reduceSum") => num(s.reduce(j, 0, (acc, v) => acc + v))
    (BChunk(c), "get") => ostm_ints(c.to_array(j))
    (BChunk(c), "append") => {
      c.append(j, arg(0))
      null
    }
    (BChunk(c), "prepend") => {
      c.prepend(j, arg(0))
      null
    }
    (BChunk(c), "appendAll") => {
      c.append_all(j, ostm_int_list(args[0])[:])
      null
    }
    (BChunk(c), "prependAll") => {
      c.prepend_all(j, ostm_int_list(args[0])[:])
      null
    }
    (BChunk(c), "take") => {
      c.take(j, arg(0))
      null
    }
    (BChunk(c), "drop") => {
      c.drop(j, arg(0))
      null
    }
    (BChunk(c), "slice") => {
      c.slice(j, arg(0), arg(1))
      null
    }
    (BChunk(c), "size") => num(c.len(j))
    (BChunk(c), "isEmpty") => Json::boolean(c.is_empty(j))
    (BChunk(c), "isNonEmpty") => Json::boolean(c.is_non_empty(j))
    (BChunk(c), "filterEven") => {
      c.filter(j, x => x % 2 == 0)
      null
    }
    (BChunk(c), "mapDouble") => {
      c.map(j, x => x * 2)
      null
    }
    (BPq(p), "offer") => {
      p.offer(j, arg(0))
      null
    }
    (BPq(p), "offerAll") => {
      p.offer_all(j, ostm_int_list(args[0])[:])
      null
    }
    (BPq(p), "takeOption") => ostm_opt(p.take_option(j))
    (BPq(p), "peekOption") => ostm_opt(p.peek(j))
    (BPq(p), "takeUpTo") => ostm_ints(p.take_up_to(j, arg(0)))
    (BPq(p), "takeAll") => ostm_ints(p.take_all(j))
    (BPq(p), "removeIfEven") => {
      ignore(p.remove_if(j, x => x % 2 == 0))
      null
    }
    (BPq(p), "retainIfLess") => {
      let k = arg(0)
      ignore(p.retain_if(j, x => x < k))
      null
    }
    (BPq(p), "size") => num(p.len(j))
    (BPq(p), "toArray") => ostm_ints(p.to_array(j))
    (BPq(p), "isEmpty") => Json::boolean(p.is_empty(j))
    (BPq(p), "isNonEmpty") => Json::boolean(p.is_non_empty(j))
    (BSem(s), "available") => num(s.available(j))
    (BSem(s), "capacity") => num(s.capacity())
    (BSem(s), "tryAcquire") => Json::boolean(s.try_acquire(j, 1))
    (BSem(s), "tryAcquireN") => Json::boolean(s.try_acquire(j, arg(0)))
    (BSem(s), "release") => {
      s.release(j, 1)
      null
    }
    (BSem(s), "releaseN") => {
      s.release(j, arg(0))
      null
    }
    (BDeferred(d), "succeed") => Json::boolean(d.succeed(j, arg(0)))
    (BDeferred(d), "fail") => Json::boolean(d.fail(j, key(0)))
    (BDeferred(d), "poll") =>
      match d.poll(j) {
        Some(Ok(v)) => { "ok": num(v) }
        Some(Err(e)) => { "err": Json::string(e) }
        None => null
      }
    (BPair(a, b), "get") => ostm_ints([a.get(j), b.get(j)])
    (BPair(a, b), "set") => {
      a.set(j, arg(0))
      b.set(j, arg(1))
      null
    }
    (BPair(a, b), "swap") => {
      let x = a.get(j)
      let y = b.get(j)
      a.set(j, y)
      b.set(j, x)
      ostm_ints([y, x])
    }
    (BPair(a, b), "transferOrFail") => {
      let amt = arg(0)
      let x = a.get(j)
      if x < amt {
        raise OstmFailure({ "aborted": true })
      }
      a.set(j, x - amt)
      b.update(j, y => y + amt)
      ostm_ints([x - amt, b.get(j)])
    }
    _ => fail("stm oracle: unknown op \{name}")
  }
}

///|
fn ostm_script(input : Json) -> Json raise {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("stm oracle: bad script")
  }
  let box = ostm_make(spec)
  let results : Array[Json] = []
  for step in steps {
    guard step is Object(st) && st.get("ops") is Some(Array(ops)) else {
      fail("stm oracle: bad step")
    }
    let abort = st.get("abort") is Some(True)
    let error : Ref[String?] = Ref(None)
    let outcome = @Stm.run_tx_typed(j => {
      let rs : Array[Json] = []
      for op in ops {
        guard op is Object(o) else { return Err("bad op") }
        rs.push(
          ostm_op(box, j, o) catch {
            OstmFailure(_) => return Err("abort")
            e => return Err(e.to_string())
          },
        )
      }
      if abort {
        Err("abort")
      } else {
        Ok(Json::array(rs))
      }
    })
    match outcome {
      Committed(rs) => results.push(rs)
      Failed("abort") => results.push({ "aborted": true })
      Failed(e) => error.val = Some(e)
      other => error.val = Some(@debug.to_string(other))
    }
    if error.val is Some(e) {
      fail("stm oracle: \{e}")
    }
  }
  Json::array(results)
}

///|
/// A transaction failure as the suite records it ({aborted}, {done: "end"},
/// {failed: e}, {interrupted: true}).
priv suberror OstmFailure {
  OstmFailure(Json)
}

///|
fn ostm_cause(cause : @Concurrent.Cause[String]) -> Json {
  match cause.find_fail() {
    Some(e) => { "failed": Json::string(e) }
    None => { "interrupted": true }
  }
}

///|
/// Effect fails these operations with the queue's cause once it is done; ours
/// return an empty result there, so the harness reads the cause back.
fn ostm_check_done(q : @Stm.TxQueue[Int32], j : @Stm.TxJournal) -> Unit raise {
  if q.is_done(j) {
    raise OstmFailure(
      match q.failure_cause(j) {
        Some(c) => ostm_cause(c)
        None => { "done": "end" }
      },
    )
  }
}

///|
fn ostm_take(q : @Stm.TxQueue[Int32], j : @Stm.TxJournal) -> Json raise {
  match q.take_exit(j) {
    Some(ExitSuccess(v)) => Json::number(v.to_double())
    Some(ExitFailure(c)) => raise OstmFailure(ostm_cause(c))
    None =>
      if j.retry_requested {
        Json::null()
      } else {
        raise OstmFailure({ "done": "end" })
      }
  }
}

///|
/// TxSemaphore aborts on a non-positive count (Effect dies); an abort cannot be
/// caught, so the harness reports it instead of calling (cases tagged "die").
fn ostm_permits(n : Int32) -> Int32 raise {
  if n <= 0 {
    raise OstmFailure({ "aborts": true })
  }
  n
}

///|
fn ostm_bop(
  box : OstmBox,
  subs : Array[@Stm.TxSubscription[Int32]],
  owner : UInt64,
  j : @Stm.TxJournal,
  op : Map[String, Json],
) -> Json raise {
  guard op.get("o") is Some(String(name)) else { fail("stm oracle: op") }
  let args : Array[Json] = match op.get("args") {
    Some(Array(a)) => a
    _ => []
  }
  let arg = fn(i : Int32) -> Int32 raise { ostm_int(args[i]) }
  let null = Json::null()
  let num = fn(n : Int32) { Json::number(n.to_double()) }
  let sub = fn() -> @Stm.TxSubscription[Int32] raise { subs[arg(0)] }
  match (box, name) {
    (BPq(p), "take") =>
      match p.take(j) {
        Some(v) => num(v)
        None => null
      }
    (BPair(a, b), "transfer") => {
      let amt = arg(0)
      let x = a.get(j)
      if x < amt {
        j.retry_tx()
        null
      } else {
        a.set(j, x - amt)
        b.update(j, y => y + amt)
        ostm_ints([x - amt, b.get(j)])
      }
    }
    (BPair(a, b), "awaitSumAtLeast") => {
      let sum = a.get(j) + b.get(j)
      if sum < arg(0) {
        j.retry_tx()
        null
      } else {
        num(sum)
      }
    }
    (BRef(r), "awaitAtLeast") => {
      let v = r.get(j)
      if v >= arg(0) {
        num(v)
      } else {
        j.retry_tx()
        null
      }
    }
    (BQueue(q), "take") => ostm_take(q, j)
    (BQueue(q), "peek") => {
      ostm_check_done(q, j)
      ostm_opt(q.peek(j))
    }
    (BQueue(q), "takeAll") => {
      ostm_check_done(q, j)
      ostm_ints(q.take_all(j))
    }
    (BQueue(q), "takeN") => {
      ostm_check_done(q, j)
      ostm_ints(q.take_n(j, arg(0)))
    }
    (BQueue(q), "takeBetween") => {
      ostm_check_done(q, j)
      ostm_ints(q.take_between(j, arg(0), arg(1)))
    }
    (BQueue(q), "clear") => {
      if q.is_done(j) && q.failure_cause(j) is Some(c) {
        raise OstmFailure(ostm_cause(c))
      }
      ostm_ints(q.clear(j))
    }
    (BQueue(q), "end") => Json::boolean(q.end(j))
    (BQueue(q), "fail") => {
      guard args[0] is String(e) else { fail("stm oracle: error") }
      Json::boolean(q.fail(j, e))
    }
    (BQueue(q), "interrupt") => Json::boolean(q.interrupt(j))
    (BQueue(q), "shutdown") => Json::boolean(q.shutdown(j))
    (BQueue(q), "isOpen") => Json::boolean(q.is_open(j))
    (BQueue(q), "isClosing") => Json::boolean(q.is_closing(j))
    (BQueue(q), "isDone") => Json::boolean(q.is_done(j))
    (BQueue(q), "isShutdown") => Json::boolean(q.is_shutdown(j))
    (BQueue(q), "awaitCompletion") => {
      ignore(q.await_completion(j))
      null
    }
    (BSem(s), "acquire") => {
      ignore(s.acquire(j, 1))
      null
    }
    (BSem(s), "acquireN") => {
      ignore(s.acquire(j, ostm_permits(arg(0))))
      null
    }
    (BSem(s), "tryAcquireN") =>
      Json::boolean(s.try_acquire(j, ostm_permits(arg(0))))
    (BSem(s), "releaseN") => {
      s.release(j, ostm_permits(arg(0)))
      null
    }
    (BDeferred(d), "await") =>
      match d.await_tx(j) {
        Some(Ok(v)) => num(v)
        Some(Err(e)) => raise OstmFailure({ "failed": Json::string(e) })
        None => null
      }
    (BLock(l), "acquireRead") => num(l.acquire_read(j, owner_id=owner))
    (BLock(l), "acquireWrite") => num(l.acquire_write(j, owner_id=owner))
    (BLock(l), "releaseRead") => num(l.release_read(j, owner_id=owner))
    (BLock(l), "releaseWrite") => num(l.release_write(j, owner_id=owner))
    (BLock(l), "readLocks") => num(l.read_locks(j))
    (BLock(l), "writeLocks") => num(l.write_locks(j))
    (BLock(l), "locked") => Json::boolean(l.locked(j))
    (BLock(l), "readLocked") => Json::boolean(l.read_locked(j))
    (BLock(l), "writeLocked") => Json::boolean(l.write_locked(j))
    (BPubSub(p), "subscribe") => {
      subs.push(p.subscribe(j))
      num(subs.length() - 1)
    }
    (BPubSub(p), "publish") => Json::boolean(p.publish(j, arg(0)))
    (BPubSub(p), "publishAll") =>
      Json::boolean(p.publish_all(j, ostm_int_list(args[0])[:]))
    (BPubSub(p), "size") => num(p.size(j))
    (BPubSub(p), "capacity") =>
      // Unbounded hubs report Int32 max where Effect reports Infinity.
      if p.capacity() == 2147483647 {
        Json::string("Infinity")
      } else {
        num(p.capacity())
      }
    (BPubSub(p), "isEmpty") => Json::boolean(p.is_empty(j))
    (BPubSub(p), "isFull") => Json::boolean(p.is_full(j))
    (BPubSub(p), "isShutdown") => Json::boolean(p.is_shutdown(j))
    (BPubSub(p), "shutdown") => {
      p.shutdown(j)
      null
    }
    (BPubSub(p), "awaitShutdown") => {
      ignore(p.await_shutdown(j))
      null
    }
    (BSubRef(r), "get") => num(r.get(j))
    (BSubRef(r), "set") => {
      r.set(j, arg(0))
      null
    }
    (BSubRef(r), "update") => {
      let d = arg(0)
      r.update(j, x => x + d)
      null
    }
    (BSubRef(r), "modify") => {
      let d = arg(0)
      num(r.modify(j, x => (x, x + d)))
    }
    (BSubRef(r), "getAndSet") => num(r.get_and_set(j, arg(0)))
    (BSubRef(r), "getAndUpdate") => {
      let d = arg(0)
      num(r.get_and_update(j, x => x + d))
    }
    (BSubRef(r), "updateAndGet") => {
      let d = arg(0)
      num(r.update_and_get(j, x => x + d))
    }
    (BSubRef(r), "subscribe") => {
      subs.push(r.subscribe(j))
      num(subs.length() - 1)
    }
    (BPubSub(_) | BSubRef(_), "unsubscribe") => {
      sub().unsubscribe(j)
      null
    }
    (BPubSub(_) | BSubRef(_), "take") => ostm_take(sub().queue(), j)
    (BPubSub(_) | BSubRef(_), "poll") => ostm_opt(sub().queue().poll(j))
    (BPubSub(_) | BSubRef(_), "takeAll") => {
      let q = sub().queue()
      ostm_check_done(q, j)
      ostm_ints(q.take_all(j))
    }
    (BPubSub(_) | BSubRef(_), "subSize") => num(sub().queue().len(j))
    _ => ostm_op(box, j, op)
  }
}

///|
/// Run the steps of a "blocking" case like the suite's fibers: each step is a
/// transaction of its owner (steps of one owner run in order); a transaction
/// that retries waits on its RetryWatch and runs again, in wake-up order, once
/// a TxRef it read is committed. Each step records the transactions that
/// completed while it ran, as [stepIndex, result].
fn ostm_blocking(input : Json) -> Json raise {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("stm oracle: bad script")
  }
  if spec.get("kind") is Some(String("sem")) &&
    spec.get("permits") is Some(p) &&
    ostm_int(p) < 0 {
    // TxSemaphore::new aborts on negative permits (Effect dies).
    return { "make": { "aborts": true } }
  }
  let box = ostm_make(spec)
  let subs : Array[@Stm.TxSubscription[Int32]] = []
  let owner_ids : Map[String, UInt64] = Map([])
  let owners : Array[String] = []
  for i, step in steps {
    let name = match step {
      Object(st) =>
        match st.get("as") {
          Some(String(o)) => o
          _ => "#\{i}"
        }
      _ => "#\{i}"
    }
    if owner_ids.get(name) is None {
      owner_ids[name] = (owner_ids.length() + 1).to_uint64()
    }
    owners.push(name)
  }
  let waiting : Map[String, Array[Int32]] = Map([])
  let busy : Map[String, Bool] = Map([])
  let runq : Array[Int32] = []
  let log : Array[Json] = []
  let errors : Array[String] = []
  let attempt = fn(first : Int32) {
    let mut i = first
    while i >= 0 {
      let idx = i
      i = -1
      guard steps[idx] is Object(st) && st.get("ops") is Some(Array(ops)) else {
        errors.push("bad step \{idx}")
        break
      }
      let abort = st.get("abort") is Some(True)
      let owner = owner_ids.get(owners[idx]).unwrap_or(0UL)
      let (outcome, watch) = @Stm.run_tx_typed_watch(j => {
        let rs : Array[Json] = []
        for op in ops {
          guard op is Object(o) else { return Err(Json::string("bad op")) }
          let r = ostm_bop(box, subs, owner, j, o) catch {
            OstmFailure(f) => return Err(f)
            e => return Err(Json::string("error: " + e.to_string()))
          }
          if j.retry_requested {
            return Ok(Json::null())
          }
          rs.push(r)
        }
        if abort {
          Err({ "aborted": true })
        } else {
          Ok(Json::array(rs))
        }
      })
      let result : Json? = match outcome {
        Committed(rs) => Some(rs)
        Failed(f) => Some(f)
        Aborted => Some({ "aborted": true })
        Retry => {
          ignore(watch.subscribe(() => runq.push(idx)))
          None
        }
        Conflict => {
          runq.push(idx)
          None
        }
      }
      if result is Some(r) {
        log.push(Json::array([Json::number(idx.to_double()), r]))
        // The owner's fiber goes on with its next step at once.
        match waiting.get(owners[idx]) {
          Some(q) if q.length() > 0 => i = q.remove(0)
          _ => busy[owners[idx]] = false
        }
      }
    }
  }
  let out : Array[Json] = []
  for i in 0..<steps.length() {
    let name = owners[i]
    if busy.get(name).unwrap_or(false) {
      match waiting.get(name) {
        Some(q) => q.push(i)
        None => waiting[name] = [i]
      }
    } else {
      busy[name] = true
      attempt(i)
    }
    while runq.length() > 0 {
      attempt(runq.remove(0))
    }
    if errors.length() > 0 {
      fail("stm oracle: \{errors[0]}")
    }
    out.push(Json::array(log.copy()))
    log.clear()
  }
  Json::array(out)
}

///|
test "oracle: Stm transactional structures match Effect" {
  oracle_check("stm", oracle_stm_fixture, oracle_stm_allowlist, (op, input) => {
    if op == "blocking" {
      ostm_blocking(input)
    } else {
      ostm_script(input)
    }
  })
}
