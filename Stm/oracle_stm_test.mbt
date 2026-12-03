// Replays the Effect Stm oracle (scripts/oracle/suites/stm.mjs): scripts of
// transactions on one transactional structure, each committed or aborted.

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
        rs.push(ostm_op(box, j, o) catch { e => return Err(e.to_string()) })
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
test "oracle: Stm transactional structures match Effect" {
  oracle_check("stm", oracle_stm_fixture, oracle_stm_allowlist, (_, input) => {
    ostm_script(input)
  })
}
