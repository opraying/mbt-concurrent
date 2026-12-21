// Replays the Effect State oracle (scripts/oracle/suites/state.mjs): Ref /
// SynchronizedRef / SubscriptionRef operation scripts and Cache / ScopedCache
// scripts on a TestClock.

///|
fn ostate_int(j : Json) -> Int32 raise {
  guard j is Number(n, ..) else { fail("state oracle: expected number") }
  n.to_int()
}

///|
fn ostate_num(n : Int32) -> Json {
  Json::number(n.to_double())
}

///|
fn ostate_even(x : Int32) -> Bool {
  x % 2 == 0
}

///|
/// One ref operation over a uniform async interface.
priv struct OstateRef {
  get : async () -> Int32
  set : async (Int32) -> Unit
  get_and_set : async (Int32) -> Int32
  set_and_get : async (Int32) -> Int32
  get_and_update : async ((Int32) -> Int32) -> Int32
  get_and_update_some : async ((Int32) -> Int32?) -> Int32
  update : async ((Int32) -> Int32) -> Unit
  update_and_get : async ((Int32) -> Int32) -> Int32
  update_some : async ((Int32) -> Int32?) -> Unit
  update_some_and_get : async ((Int32) -> Int32?) -> Int32
  modify : async ((Int32) -> (Int32, Int32)) -> Int32
  modify_some : async ((Int32) -> (Int32, Int32?)) -> Int32
}

///|
fn ostate_plain_ref(r : @State.Ref[Int32]) -> OstateRef {
  {
    get: () => r.get(),
    set: v => r.set(v),
    get_and_set: v => r.get_and_set(v),
    set_and_get: v => r.set_and_get(v),
    get_and_update: f => r.get_and_update(f),
    get_and_update_some: f => r.get_and_update_some(f),
    update: f => r.update(f),
    update_and_get: f => r.update_and_get(f),
    update_some: f => r.update_some(f),
    update_some_and_get: f => r.update_some_and_get(f),
    modify: f => r.modify(f),
    modify_some: f => r.modify_some(f),
  }
}

///|
fn ostate_sync_ref(r : @Async.SynchronizedRef[Int32]) -> OstateRef {
  {
    get: () => r.get(),
    set: v => r.set(v),
    get_and_set: v => r.get_and_set(v),
    set_and_get: v => r.set_and_get(v),
    get_and_update: f => r.get_and_update(f),
    get_and_update_some: f => r.get_and_update_some(f),
    update: f => r.update(f),
    update_and_get: f => r.update_and_get(f),
    update_some: f => r.update_some(f),
    update_some_and_get: f => r.update_some_and_get(f),
    modify: f => r.modify(f),
    modify_some: f => r.modify_some(f),
  }
}

///|
fn ostate_sub_ref(r : @State.SubscriptionRef[Int32]) -> OstateRef {
  {
    get: () => r.get(),
    set: v => ignore(r.set(v)),
    get_and_set: v => r.get_and_set(v),
    set_and_get: v => r.set_and_get(v),
    get_and_update: f => r.get_and_update(f),
    get_and_update_some: f => r.get_and_update_some(f),
    update: f => r.update(f),
    update_and_get: f => r.update_and_get(f),
    update_some: f => r.update_some(f),
    update_some_and_get: f => r.update_some_and_get(f),
    modify: f => r.modify(f),
    modify_some: f => r.modify_some(f),
  }
}

///|
async fn ostate_ref_op(r : OstateRef, op : Map[String, Json]) -> Json {
  guard op.get("o") is Some(String(name)) else { fail("state oracle: op") }
  let a = match op.get("args") {
    Some(Array([x, ..])) => ostate_int(x)
    _ => 0
  }
  let some = fn(x : Int32) -> Int32? {
    if ostate_even(x) {
      Some(x + a)
    } else {
      None
    }
  }
  match name {
    "get" => ostate_num((r.get)())
    "set" => {
      (r.set)(a)
      Json::null()
    }
    "getAndSet" => ostate_num((r.get_and_set)(a))
    "setAndGet" => ostate_num((r.set_and_get)(a))
    "getAndUpdate" => ostate_num((r.get_and_update)(x => x + a))
    "getAndUpdateSome" => ostate_num((r.get_and_update_some)(some))
    "update" => {
      (r.update)(x => x + a)
      Json::null()
    }
    "updateAndGet" => ostate_num((r.update_and_get)(x => x * a))
    "updateSome" => {
      (r.update_some)(some)
      Json::null()
    }
    "updateSomeAndGet" => ostate_num((r.update_some_and_get)(some))
    "modify" => ostate_num((r.modify)(x => (x * 10, x + a)))
    "modifySome" => ostate_num((r.modify_some)(x => (x * 10, some(x))))
    _ => fail("state oracle: unknown ref op \{name}")
  }
}

///|
async fn ostate_ref(input : Json) -> Json {
  guard input is Object(spec) &&
    spec.get("kind") is Some(String(kind)) &&
    spec.get("ops") is Some(Array(ops)) &&
    spec.get("subscribeAt") is Some(Array(sub_at_json)) else {
    fail("state oracle: bad ref case")
  }
  let init = ostate_int(spec.get("init").unwrap())
  let sub_at = sub_at_json.map(x => ostate_int(x))
  let sub_ref = @State.SubscriptionRef::new(init)
  let r = match kind {
    "ref" => ostate_plain_ref(@State.Ref::new(init))
    "synchronized" => ostate_sync_ref(@Async.SynchronizedRef::new(init))
    _ => ostate_sub_ref(sub_ref)
  }
  let subs : Array[@State.PubSubSubscription[Int32]] = []
  let results : Array[Json] = []
  for i in 0..<=ops.length() {
    if kind == "subscription" && sub_at.contains(i) {
      subs.push(sub_ref.subscribe())
    }
    if i < ops.length() {
      guard ops[i] is Object(o) else { fail("state oracle: op") }
      results.push(ostate_ref_op(r, o))
    }
  }
  let out : Map[String, Json] = {
    "results": Json::array(results),
    "final": ostate_num((r.get)()),
  }
  if kind == "subscription" {
    out["seen"] = Json::array(
      subs.map(s => Json::array(s.take_up_to(1000).map(ostate_num))),
    )
  }
  Json::object(out)
}

///|
fn ostate_exit(o : @Concurrent.Outcome[String, String]) -> Json {
  match o {
    Success(v) => { "ok": Json::string(v) }
    Failure(e) | FailureWithCleanup(e, _) => { "err": Json::string(e) }
    _ => { "die": true }
  }
}

///|
fn ostate_opt(o : @Concurrent.Outcome[String?, String]) -> Json {
  match o {
    Success(Some(v)) => Json::string(v)
    Success(None) => Json::null()
    Failure(e) | FailureWithCleanup(e, _) => { "err": Json::string(e) }
    _ => { "die": true }
  }
}

///|
fn ostate_str_opt(o : String?) -> Json {
  match o {
    Some(v) => Json::string(v)
    None => Json::null()
  }
}

///|
fn ostate_sorted(xs : Array[String]) -> Json {
  let ys = xs.copy()
  ys.sort()
  Json::array(ys.map(s => Json::string(s)))
}

///|
fn ostate_sorted_entries(xs : Array[(String, String)]) -> Json {
  let ys = xs.copy()
  ys.sort_by((a, b) => a.0.compare(b.0))
  Json::array(ys.map(e => Json::array([Json::string(e.0), Json::string(e.1)])))
}

///|
/// The TTL of a case: a fixed number of milliseconds, or per-exit `{ok, err}`.
fn ostate_ttl(
  spec : Map[String, Json],
) -> ((@Concurrent.Exit[String, String], String) -> @Concurrent.Duration)? raise {
  match spec.get("ttl") {
    None => None
    Some(Object(t)) => {
      let ok = ostate_int(t.get("ok").unwrap())
      let err = ostate_int(t.get("err").unwrap())
      Some((exit, _) => {
        match exit {
          ExitSuccess(_) => @Concurrent.Duration::millis(ok.to_int64())
          ExitFailure(_) => @Concurrent.Duration::millis(err.to_int64())
        }
      })
    }
    Some(ms) => {
      let ms = ostate_int(ms)
      Some((_, _) => @Concurrent.Duration::millis(ms.to_int64()))
    }
  }
}

///|
async fn ostate_cache(input : Json) -> Json {
  guard input is Object(spec) && spec.get("ops") is Some(Array(ops)) else {
    fail("state oracle: bad cache case")
  }
  let scoped = spec.get("scoped") is Some(True)
  let capacity = ostate_int(spec.get("capacity").unwrap())
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = tc.as_clock()
  let log : Array[Json] = []
  let calls = Ref(0)
  let next_value = fn(key : String) -> String? {
    calls.val += 1
    log.push(Json::string("lookup:" + key))
    if key.has_prefix("e") {
      None
    } else {
      Some(key + ":" + calls.val.to_string())
    }
  }
  let lookup = async fn(key : String) -> @Concurrent.Outcome[String, String] {
    @async.pause()
    match next_value(key) {
      Some(v) => Success(v)
      None => Failure("E" + key)
    }
  }
  let scoped_lookup = async fn(
    key : String,
    scope : @Async.AsyncScope,
  ) -> @Concurrent.Outcome[String, String] {
    @async.pause()
    match next_value(key) {
      Some(v) => {
        log.push(Json::string("acquire:" + v))
        ignore(
          scope.add_finalizer("oracle", _ => {
            log.push(Json::string("release:" + v))
            Ok(())
          }),
        )
        Success(v)
      }
      None => Failure("E" + key)
    }
  }
  let ttl = ostate_ttl(spec)
  let fixed_ttl = match spec.get("ttl") {
    Some(Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
  let results : Array[Json] = []
  if scoped {
    let cache : @State.ScopedCache[String, String, String] = match
      (fixed_ttl, ttl) {
      (Some(ms), _) =>
        @State.ScopedCache::make(
          capacity~,
          lookup=scoped_lookup,
          ttl=@Concurrent.Duration::millis(ms),
          clock=Some(clock),
        )
      (None, Some(f)) =>
        @State.ScopedCache::make_with(
          capacity~,
          lookup=scoped_lookup,
          time_to_live=f,
          clock=Some(clock),
        )
      (None, None) =>
        @State.ScopedCache::make(
          capacity~,
          lookup=scoped_lookup,
          clock=Some(clock),
        )
    }
    for op in ops {
      guard op is Object(o) && o.get("o") is Some(String(name)) else {
        fail("state oracle: op")
      }
      let args = match o.get("args") {
        Some(Array(a)) => a
        _ => []
      }
      let key = fn(i : Int32) -> String raise {
        guard args[i] is String(s) else { fail("state oracle: key") }
        s
      }
      results.push(
        match name {
          "get" => ostate_exit(cache.get(key(0)))
          "getOption" => ostate_opt(cache.get_option(key(0)))
          "getSuccess" => ostate_str_opt(cache.get_success(key(0)))
          "set" => {
            cache.set(key(0), key(1))
            Json::null()
          }
          "has" => Json::boolean(cache.contains(key(0)))
          "invalidate" => {
            ignore(cache.invalidate(key(0)))
            Json::null()
          }
          "invalidateWhen" => {
            let suffix = key(1)
            Json::boolean(
              cache.invalidate_when(key(0), v => v.has_suffix(suffix)),
            )
          }
          "refresh" => ostate_exit(cache.refresh(key(0)))
          "invalidateAll" => {
            ignore(cache.invalidate_all())
            Json::null()
          }
          "size" => ostate_num(cache.size())
          "keys" => ostate_sorted(cache.keys())
          "values" => ostate_sorted(cache.values())
          "entries" => ostate_sorted_entries(cache.entries())
          "sleep" => {
            ignore(tc.adjust(ostate_int(args[0]).to_int64()))
            Json::null()
          }
          _ => fail("state oracle: unknown cache op \{name}")
        },
      )
    }
    ignore(cache.close())
  } else {
    let cache : @State.Cache[String, String, String] = match (fixed_ttl, ttl) {
      (Some(ms), _) =>
        @State.Cache::new(capacity~, lookup~, ttl_ms=ms, clock=Some(clock))
      (None, Some(f)) =>
        @State.Cache::make_with(
          capacity~,
          lookup~,
          time_to_live=f,
          clock=Some(clock),
        )
      (None, None) => @State.Cache::new(capacity~, lookup~, clock=Some(clock))
    }
    for op in ops {
      guard op is Object(o) && o.get("o") is Some(String(name)) else {
        fail("state oracle: op")
      }
      let args = match o.get("args") {
        Some(Array(a)) => a
        _ => []
      }
      let key = fn(i : Int32) -> String raise {
        guard args[i] is String(s) else { fail("state oracle: key") }
        s
      }
      results.push(
        match name {
          "get" => ostate_exit(cache.get(key(0)))
          "getOption" => ostate_opt(cache.get_option(key(0)))
          "getSuccess" => ostate_str_opt(cache.get_success(key(0)))
          "set" => {
            cache.set(key(0), key(1))
            Json::null()
          }
          "has" => Json::boolean(cache.contains(key(0)))
          "invalidate" => {
            ignore(cache.invalidate(key(0)))
            Json::null()
          }
          "invalidateWhen" => {
            let suffix = key(1)
            Json::boolean(
              cache.invalidate_when(key(0), v => v.has_suffix(suffix)),
            )
          }
          "refresh" => ostate_exit(cache.refresh(key(0)))
          "invalidateAll" => {
            cache.invalidate_all()
            Json::null()
          }
          "size" => ostate_num(cache.size())
          "keys" => ostate_sorted(cache.keys())
          "values" => ostate_sorted(cache.values())
          "entries" => ostate_sorted_entries(cache.entries())
          "sleep" => {
            ignore(tc.adjust(ostate_int(args[0]).to_int64()))
            Json::null()
          }
          _ => fail("state oracle: unknown cache op \{name}")
        },
      )
    }
  }
  { "results": Json::array(results), "log": Json::array(log) }
}

///|
/// Replays a "cacheConc" script: gated lookups (counted when they start, then
/// waiting for the script to open the key's gate), gets forked into background
/// tasks, "settle" (let every runnable task run until it blocks) and "join".
async fn ostate_cache_conc(input : Json) -> Json {
  guard input is Object(spec) &&
    spec.get("steps") is Some(Array(steps)) &&
    spec.get("gated") is Some(Array(gated)) else {
    fail("state oracle: bad cacheConc case")
  }
  let scoped = spec.get("scoped") is Some(True)
  let capacity = ostate_int(spec.get("capacity").unwrap())
  let fixed_ttl = match spec.get("ttl") {
    Some(Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = tc.as_clock()
  let calls = Ref(0)
  let gates : Map[String, @Async.Deferred[Unit, Unit]] = Map([])
  for g in gated {
    if g is String(k) {
      gates[k] = @Async.Deferred::new()
    }
  }
  let run_lookup = async fn(
    key : String,
  ) -> @Concurrent.Outcome[String, String] {
    calls.val += 1
    let n = calls.val
    if gates.get(key) is Some(gate) {
      ignore(gate.wait())
    }
    if key.has_prefix("e") {
      Failure("E" + key)
    } else {
      Success(key + ":" + n.to_string())
    }
  }
  let ttl = fixed_ttl.map(ms => @Concurrent.Duration::millis(ms))
  let plain : @State.Cache[String, String, String]? = if scoped {
    None
  } else {
    Some(
      @State.Cache::new(
        capacity~,
        lookup=run_lookup,
        ttl_ms?=fixed_ttl,
        clock=Some(clock),
      ),
    )
  }
  let scoped_cache : @State.ScopedCache[String, String, String]? = if scoped {
    Some(
      @State.ScopedCache::make(
        capacity~,
        lookup=(key, _) => run_lookup(key),
        ttl?,
        clock=Some(clock),
      ),
    )
  } else {
    None
  }
  let get = async fn(key : String) -> @Concurrent.Outcome[String, String] {
    match (plain, scoped_cache) {
      (Some(c), _) => c.get(key)
      (_, Some(c)) => c.get(key)
      _ => Failure("no cache")
    }
  }
  let joined : Map[String, Json] = Map([])
  let tasks : Map[String, @async.Task[Unit]] = Map([])
  let results : Array[Json] = []
  let refresh = async fn(key : String) -> @Concurrent.Outcome[String, String] {
    match (plain, scoped_cache) {
      (Some(c), _) => c.refresh(key)
      (_, Some(c)) => c.refresh(key)
      _ => Failure("no cache")
    }
  }
  @async.with_task_group(tg => {
    for step in steps {
      guard step is Array(s) && s[0] is String(name) else {
        fail("state oracle: conc step")
      }
      let arg = (i : Int32) => {
        if s.length() > i && s[i] is String(v) {
          v
        } else {
          ""
        }
      }
      results.push(
        match name {
          "fork" => {
            let id = arg(1)
            let key = arg(2)
            tasks[id] = tg.spawn(allow_failure=true, () => {
              joined[id] = ostate_exit(get(key))
            })
            Json::null()
          }
          "forkRefresh" => {
            let id = arg(1)
            let key = arg(2)
            tasks[id] = tg.spawn(allow_failure=true, () => {
              joined[id] = ostate_exit(refresh(key))
            })
            Json::null()
          }
          "cancel" => {
            match tasks.get(arg(1)) {
              Some(t) => t.cancel()
              None => fail("state oracle: cancel missing fiber \{arg(1)}")
            }
            Json::null()
          }
          "settle" => {
            for _ in 0..<25 {
              @async.pause()
            }
            Json::null()
          }
          "open" => {
            ignore(gates[arg(1)].succeed(()))
            Json::null()
          }
          "join" => {
            let id = arg(1)
            while joined.get(id) is None {
              @async.pause()
            }
            joined[id]
          }
          "calls" => ostate_num(calls.val)
          "get" => ostate_exit(get(arg(1)))
          "refresh" => ostate_exit(refresh(arg(1)))
          "has" =>
            Json::boolean(
              match (plain, scoped_cache) {
                (Some(c), _) => c.contains(arg(1))
                (_, Some(c)) => c.contains(arg(1))
                _ => false
              },
            )
          "set" => {
            match (plain, scoped_cache) {
              (Some(c), _) => c.set(arg(1), arg(2))
              (_, Some(c)) => c.set(arg(1), arg(2))
              _ => ()
            }
            Json::null()
          }
          "invalidate" => {
            match (plain, scoped_cache) {
              (Some(c), _) => ignore(c.invalidate(arg(1)))
              (_, Some(c)) => ignore(c.invalidate(arg(1)))
              _ => ()
            }
            Json::null()
          }
          "invalidateAll" => {
            match (plain, scoped_cache) {
              (Some(c), _) => c.invalidate_all()
              (_, Some(c)) => ignore(c.invalidate_all())
              _ => ()
            }
            Json::null()
          }
          "size" =>
            ostate_num(
              match (plain, scoped_cache) {
                (Some(c), _) => c.size()
                (_, Some(c)) => c.size()
                _ => 0
              },
            )
          "keys" =>
            ostate_sorted(
              match (plain, scoped_cache) {
                (Some(c), _) => c.keys()
                (_, Some(c)) => c.keys()
                _ => []
              },
            )
          "sleep" => {
            ignore(tc.adjust(ostate_int(s[1]).to_int64()))
            Json::null()
          }
          other => fail("state oracle: unknown conc step \{other}")
        },
      )
    }
  })
  if scoped_cache is Some(c) {
    ignore(c.close())
  }
  { "results": Json::array(results) }
}

///|
fn ostate_ints(xs : Array[Int32]) -> Json {
  Json::array(xs.map(x => ostate_num(x)))
}

///|
fn ostate_int_list(j : Json) -> Array[Int32] raise {
  guard j is Array(xs) else { fail("state oracle: expected int array") }
  let out : Array[Int32] = []
  for x in xs {
    out.push(ostate_int(x))
  }
  out
}

///|
fn ostate_qitem_int(item : @State.QueueItem[Int32, String]) -> Json {
  match item {
    Value(v) => { "ok": ostate_num(v) }
    Done => { "done": Json::boolean(true) }
    Failed(c) =>
      match c.first_failure() {
        Some(e) => { "err": Json::string(e) }
        None => { "die": Json::boolean(true) }
      }
    Interrupted(_) => { "interrupted": Json::boolean(true) }
  }
}

///|
fn ostate_qitem_ints(item : @State.QueueItem[Array[Int32], String]) -> Json {
  match item {
    Value(vs) => { "ok": ostate_ints(vs) }
    Done => { "done": Json::boolean(true) }
    Failed(c) =>
      match c.first_failure() {
        Some(e) => { "err": Json::string(e) }
        None => { "die": Json::boolean(true) }
      }
    Interrupted(_) => { "interrupted": Json::boolean(true) }
  }
}

///|
async fn ostate_queue(input : Json) -> Json {
  guard input is Object(spec) &&
    spec.get("strategy") is Some(String(strategy)) &&
    spec.get("steps") is Some(Array(steps)) else {
    fail("state oracle: bad queue spec")
  }
  let cap = match spec.get("cap") {
    Some(c) => ostate_int(c)
    None => 16
  }
  let q : @State.Queue[Int32, String] = match strategy {
    "unbounded" => @State.Queue::unbounded()
    "dropping" => @State.Queue::dropping(cap)
    "sliding" => @State.Queue::sliding(cap)
    _ => @State.Queue::bounded(cap)
  }
  let joined : Map[String, Json] = Map([])
  let results : Array[Json] = []
  let run_q_op = async fn(s : Array[Json]) -> Json {
    guard s[0] is String(op) else { fail("state oracle: bad queue op") }
    match op {
      "offer" => Json::boolean(q.offer(ostate_int(s[1])))
      "offerAll" => ostate_ints(q.offer_all(ostate_int_list(s[1])[:]))
      "take" => ostate_qitem_int(q.take())
      "takeAll" =>
        if q.size() > 0 {
          { "ok": ostate_ints(q.take_all()) }
        } else {
          match q.take() {
            Value(first) => {
              let rest = q.take_all()
              let all : Array[Int32] = [first]
              for x in rest {
                all.push(x)
              }
              { "ok": ostate_ints(all) }
            }
            Done => { "done": Json::boolean(true) }
            Failed(c) =>
              match c.first_failure() {
                Some(e) => { "err": Json::string(e) }
                None => { "die": Json::boolean(true) }
              }
            Interrupted(_) => { "interrupted": Json::boolean(true) }
          }
        }
      "takeBetween" =>
        ostate_qitem_ints(q.take_between(ostate_int(s[1]), ostate_int(s[2])))
      "takeN" => ostate_qitem_ints(q.take_n(ostate_int(s[1])))
      "await" =>
        match q.await_exit() {
          ExitSuccess(_) => { "ok": Json::boolean(true) }
          ExitFailure(c) =>
            match c.first_failure() {
              Some(e) => { "err": Json::string(e) }
              None =>
                if c.is_interrupted_only() {
                  { "interrupted": Json::boolean(true) }
                } else {
                  { "die": Json::boolean(true) }
                }
            }
        }
      other => fail("state oracle: unknown queue fork op \{other}")
    }
  }
  @async.with_task_group(tg => {
    for step in steps {
      guard step is Array(s) && s[0] is String(name) else {
        fail("state oracle: queue step")
      }
      results.push(
        match name {
          "offer" | "offerAll" | "take" | "takeAll" | "takeBetween" | "takeN" =>
            run_q_op(s)
          "clear" => ostate_ints(q.clear())
          "size" => ostate_num(q.size())
          "isFull" => Json::boolean(q.is_full())
          "end" => Json::boolean(q.end())
          "fail" => {
            guard s[1] is String(e) else {
              fail("state oracle: queue fail err")
            }
            Json::boolean(q.fail(e))
          }
          "interrupt" => Json::boolean(q.interrupt())
          "shutdown" => Json::boolean(q.shutdown())
          "fork" => {
            guard s[1] is String(id) else { fail("state oracle: fork id") }
            let sub : Array[Json] = []
            for i in 2..<s.length() {
              sub.push(s[i])
            }
            tg.spawn_bg(allow_failure=true, () => joined[id] = run_q_op(sub))
            Json::null()
          }
          "settle" => {
            for _ in 0..<30 {
              @async.pause()
            }
            Json::null()
          }
          "join" => {
            guard s[1] is String(id) else { fail("state oracle: join id") }
            while joined.get(id) is None {
              @async.pause()
            }
            joined[id]
          }
          other => fail("state oracle: unknown queue step \{other}")
        },
      )
    }
  })
  { "results": Json::array(results) }
}

///|
async fn ostate_pubsub(input : Json) -> Json {
  guard input is Object(spec) &&
    spec.get("strategy") is Some(String(strategy)) &&
    spec.get("steps") is Some(Array(steps)) else {
    fail("state oracle: bad pubsub spec")
  }
  let cap = match spec.get("cap") {
    Some(c) => ostate_int(c)
    None => 16
  }
  let p : @State.BackpressurePubSub[Int32] = match strategy {
    "unbounded" => @State.BackpressurePubSub::unbounded()
    "dropping" => @State.BackpressurePubSub::dropping(cap)
    "sliding" => @State.BackpressurePubSub::sliding(cap)
    _ => @State.BackpressurePubSub::bounded(cap)
  }
  let subs : Array[@State.PubSubSubscription[Int32]] = []
  let joined : Map[String, Json] = Map([])
  let results : Array[Json] = []
  let run_p_op = async fn(s : Array[Json]) -> Json {
    guard s[0] is String(op) else { fail("state oracle: bad pubsub op") }
    match op {
      "publish" => Json::boolean(p.publish(ostate_int(s[1])))
      "publishAll" => Json::boolean(p.publish_all(ostate_int_list(s[1])[:]))
      "take" =>
        match subs[ostate_int(s[1])].take() {
          Some(v) => ostate_num(v)
          None => Json::null()
        }
      "takeAll" => ostate_ints(subs[ostate_int(s[1])].take_all())
      "takeBetween" =>
        ostate_ints(
          subs[ostate_int(s[1])].take_between(
            ostate_int(s[2]),
            ostate_int(s[3]),
          ),
        )
      "awaitShutdown" => Json::boolean(p.await_shutdown())
      other => fail("state oracle: unknown pubsub fork op \{other}")
    }
  }
  @async.with_task_group(tg => {
    for step in steps {
      guard step is Array(s) && s[0] is String(name) else {
        fail("state oracle: pubsub step")
      }
      results.push(
        match name {
          "subscribe" => {
            subs.push(p.subscribe())
            ostate_num(subs.length() - 1)
          }
          "unsubscribe" => {
            subs[ostate_int(s[1])].unsubscribe()
            Json::null()
          }
          "publish" | "publishAll" | "take" | "takeAll" | "takeBetween" =>
            run_p_op(s)
          "takeUpTo" =>
            ostate_ints(subs[ostate_int(s[1])].take_up_to(ostate_int(s[2])))
          "size" => ostate_num(p.size())
          "isEmpty" => Json::boolean(p.is_empty())
          "isFull" => Json::boolean(p.is_full())
          "isShutdown" => Json::boolean(p.is_shutdown())
          "shutdown" => {
            ignore(p.shutdown())
            Json::null()
          }
          "end" => Json::boolean(p.end(ostate_int(s[1])))
          "fork" => {
            guard s[1] is String(id) else { fail("state oracle: fork id") }
            let sub : Array[Json] = []
            for i in 2..<s.length() {
              sub.push(s[i])
            }
            tg.spawn_bg(allow_failure=true, () => joined[id] = run_p_op(sub))
            Json::null()
          }
          "settle" => {
            for _ in 0..<30 {
              @async.pause()
            }
            Json::null()
          }
          "join" => {
            guard s[1] is String(id) else { fail("state oracle: join id") }
            while joined.get(id) is None {
              @async.pause()
            }
            joined[id]
          }
          other => fail("state oracle: unknown pubsub step \{other}")
        },
      )
    }
  })
  for sub in subs {
    sub.unsubscribe()
  }
  { "results": Json::array(results) }
}

///|
// Wave 20: PartitionedSemaphore scripts (shared permit pool, partitions served
// round-robin, partial grants, cancellation, withPermits, withPermitsIfAvailable).

///|
async fn ostate_psem_settle() -> Unit {
  for _ in 0..<30 {
    @async.pause()
  }
}

///|
fn ostate_psem_status(t : @async.Task[Json]) -> Json {
  try {
    match t.try_wait() {
      None => Json::string("pending")
      Some(v) => v
    }
  } catch {
    _ => { "interrupted": true }
  }
}

///|
fn ostate_step_str(s : Array[Json], i : Int32) -> String raise {
  guard i < s.length() && s[i] is String(v) else {
    fail("state oracle: psem step string")
  }
  v
}

///|
fn ostate_step_int(s : Array[Json], i : Int32) -> Int32 raise {
  guard i < s.length() && s[i] is Number(v, ..) else {
    fail("state oracle: psem step int")
  }
  v.to_int()
}

///|
async fn ostate_psem(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("state oracle: bad psem spec")
  }
  let permits = ostate_int(spec.get("permits").unwrap())
  let s : @State.PartitionedSemaphore[String] = @State.PartitionedSemaphore::new(
    permits,
  )
  let log : Array[Json] = []
  let mut out : Json = Json::null()
  @async.with_task_group(tg => {
    let tasks : Map[String, @async.Task[Json]] = Map([])
    let gates : Map[String, @Async.Deferred[Unit, String]] = Map([])
    let order : Array[String] = []
    let snapshot = fn() -> Json {
      let ids = order.copy()
      ids.sort()
      let m : Map[String, Json] = Map([])
      for id in ids {
        m[id] = ostate_psem_status(tasks[id])
      }
      Json::object(m)
    }
    for step in steps {
      guard step is Array(st) else { fail("state oracle: psem step") }
      let t = ostate_step_str(st, 0)
      match t {
        "take" => {
          let id = ostate_step_str(st, 1)
          let key = ostate_step_str(st, 2)
          let n = ostate_step_int(st, 3)
          let label = id
          tasks[id] = tg.spawn(allow_failure=true, () => {
            if s.acquire(key, n) {
              { "ok": Json::string(label) }
            } else {
              { "interrupted": true }
            }
          })
          order.push(id)
          ostate_psem_settle()
        }
        "with" => {
          let id = ostate_step_str(st, 1)
          let key = ostate_step_str(st, 2)
          let n = ostate_step_int(st, 3)
          let now = ostate_step_str(st, 4) == "now"
          let label = id
          let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
          gates[id] = gate
          tasks[id] = tg.spawn(allow_failure=true, () => {
            let o : @Concurrent.Outcome[String, String] = s.with_permits(
              key,
              n,
              () => {
                log.push(Json::string("start:" + label))
                if !now {
                  ignore(gate.wait())
                  if @async.is_being_cancelled() {
                    return @Concurrent.Outcome::Interrupted(
                      UserRequested("gate cancelled"),
                    )
                  }
                }
                @Concurrent.Outcome::Success(label)
              },
            )
            match o {
              Success(v) => { "ok": Json::string(v) }
              Failure(e) => { "err": Json::string(e) }
              Interrupted(_) | InterruptedWithCleanup(_, _) =>
                { "interrupted": true }
              _ => { "die": true }
            }
          })
          order.push(id)
          ostate_psem_settle()
        }
        "open" => {
          ignore(gates[ostate_step_str(st, 1)].succeed(()))
          ostate_psem_settle()
        }
        "release" => {
          let n = ostate_step_int(st, 1)
          let after = s.release_permits(n)
          log.push(
            Json::array([
              Json::string("release"),
              ostate_num(n),
              ostate_num(after),
            ]),
          )
          ostate_psem_settle()
        }
        "available" =>
          log.push(
            Json::array([
              Json::string("available"),
              ostate_num(s.available_permits("")),
            ]),
          )
        "ifAvail" => {
          let n = ostate_step_int(st, 1)
          let label = ostate_step_str(st, 2)
          let o : @Concurrent.Outcome[String?, String] = s.with_permits_if_available(
            "",
            n,
            () => {
              log.push(Json::string("ran:" + label))
              @Concurrent.Outcome::Success(label)
            },
          )
          let v = match o {
            Success(Some(x)) => Json::string(x)
            _ => Json::null()
          }
          log.push(Json::array([Json::string("ifAvail"), ostate_num(n), v]))
        }
        "interrupt" => {
          tasks[ostate_step_str(st, 1)].cancel()
          ostate_psem_settle()
        }
        "settle" => ostate_psem_settle()
        "status" => {
          ostate_psem_settle()
          log.push(Json::array([Json::string("status"), snapshot()]))
        }
        other => fail("state oracle: unknown psem step \{other}")
      }
    }
    ostate_psem_settle()
    out = {
      "log": Json::array(log),
      "final": snapshot(),
      "available": ostate_num(s.available_permits("")),
      "capacity": ostate_num(s.capacity()),
    }
    // Stop leftover waiters so the task group can finish.
    for id in order {
      tasks[id].cancel()
    }
  })
  out
}

///|

///|
// Wave 21 Stage 2A: Pool / Resource scripts.

///|
async fn ostate_settle() -> Unit {
  for _ in 0..<40 {
    @async.pause()
  }
}

///|
fn ostate_log(log : Array[String]) -> Json {
  Json::array(log.map(Json::string))
}

///|
fn ostate_pool_exit(o : @Concurrent.Outcome[String, String]) -> Json {
  match o {
    Success(v) => { "ok": Json::string(v) }
    Failure(e) | FailureWithCleanup(e, _) =>
      {
        "fail": Json::array([
          Json::array([Json::string("Fail"), Json::string(e)]),
        ]),
      }
    Defect(d) =>
      {
        "fail": Json::array([
          Json::array([Json::string("Die"), Json::string(d.message)]),
        ]),
      }
    Interrupted(_) | InterruptedWithCleanup(_, _) => { "interrupted": true }
  }
}

///|
fn ostate_task_status(t : @async.Task[Json]) -> Json {
  try {
    match t.try_wait() {
      None => Json::string("pending")
      Some(v) => v
    }
  } catch {
    _ => { "interrupted": true }
  }
}

///|
fn ostate_spec_int(spec : Map[String, Json], key : String) -> Int32? {
  match spec.get(key) {
    Some(Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
async fn ostate_pool(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("state oracle: bad pool spec")
  }
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = tc.as_clock()
  let log : Array[String] = []
  let n = Ref(0)
  let fail_on : Array[Int32] = match spec.get("failOn") {
    Some(Array(xs)) => xs.map(x => ostate_int(x))
    _ => []
  }
  let acquire = async fn() -> @Concurrent.Outcome[String, String] {
    @async.pause()
    n.val += 1
    let id = n.val
    log.push("acq" + id.to_string())
    if fail_on.contains(id) {
      @Concurrent.Outcome::Failure("acqfail" + id.to_string())
    } else {
      @Concurrent.Outcome::Success("i" + id.to_string())
    }
  }
  let destroy = async fn(v : String) -> Unit {
    @async.pause()
    log.push("rel:" + v)
  }
  let conc = ostate_spec_int(spec, "concurrency")
  let mut out : Json = Json::null()
  @async.with_task_group(tg => {
    let pool : @State.AsyncPool[String, String] = match
      ostate_spec_int(spec, "ttl") {
      Some(ttl) =>
        @State.AsyncPool::make_duration(
          max_size=ostate_spec_int(spec, "max").unwrap(),
          min_size=ostate_spec_int(spec, "min").unwrap(),
          idle_ttl=@Concurrent.Duration::millis(ttl.to_int64()),
          acquire~,
          destroy~,
          concurrency=conc.unwrap_or(1),
          clock=Some(clock),
        )
      None => {
        let size = ostate_spec_int(spec, "size").unwrap()
        @State.AsyncPool::make(
          max_size=size,
          min_size=size,
          acquire~,
          destroy~,
          concurrency=conc.unwrap_or(1),
          clock=Some(clock),
        )
      }
    }
    // Blackbox test: the pool's internals are private, so "used" (items with at
    // least one lease, Effect Pool.stats.used) is tracked from the replay's own
    // get/close bookkeeping.
    let held : Map[String, String] = Map([])
    let record_held = fn(name : String, r : Json) -> Unit {
      if r is Object(o) && o.get("ok") is Some(String(v)) {
        held[name] = v
      }
    }
    let stats = fn() -> Json {
      let s = pool.stats()
      let items : Array[String] = []
      for _, v in held {
        if !items.contains(v) {
          items.push(v)
        }
      }
      {
        "idle": ostate_num(s.idle),
        "used": ostate_num(items.length()),
        "acquiring": ostate_num(s.creating),
        "pending": ostate_num(s.pending_waiters),
        "min": ostate_num(s.min_size),
        "max": ostate_num(s.max_size),
      }
    }
    ostate_settle()
    let records : Array[Json] = [
      {
        "t": Json::array([Json::string("init")]),
        "log": ostate_log(log),
        "stats": stats(),
      },
    ]
    let scopes : Map[String, @Async.AsyncScope] = Map([])
    let fibers : Map[String, @async.Task[Json]] = Map([])
    // forkGet results are recorded into `held` exactly once, when the fork first
    // finishes, so a scope closed later is not re-marked as holding its item.
    let recorded : Map[String, Bool] = Map([])
    let scope_for = fn(name : String) -> @Async.AsyncScope {
      match scopes.get(name) {
        Some(s) => s
        None => {
          let s = @Async.AsyncScope::new()
          scopes[name] = s
          s
        }
      }
    }
    let use_once = async fn() -> Json {
      ostate_pool_exit(pool.with_item(x => @Concurrent.Outcome::Success(x)))
    }
    for step in steps {
      guard step is Array(st) else { fail("state oracle: pool step") }
      let t = ostate_step_str(st, 0)
      let e : Map[String, Json] = Map([])
      e["t"] = step
      match t {
        "use" => e["r"] = use_once()
        "useFail" =>
          e["r"] = ostate_pool_exit(
            pool.with_item(_ => @Concurrent.Outcome::Failure("body")),
          )
        "get" => {
          let sc = scope_for(ostate_step_str(st, 1))
          let r = ostate_pool_exit(pool.get_scoped(sc))
          record_held(ostate_step_str(st, 1), r)
          e["r"] = r
        }
        "close" => {
          let name = ostate_step_str(st, 1)
          if scopes.get(name) is Some(sc) {
            ignore(sc.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
            ignore(scopes.remove(name))
            ignore(held.remove(name))
          }
        }
        "invalidate" => ignore(pool.invalidate(ostate_step_str(st, 1)))
        "adjust" => {
          ignore(tc.adjust(ostate_step_int(st, 1).to_int64()))
          ostate_settle()
          ignore(pool.reap_idle_now())
        }
        "forkUse" => {
          let id = ostate_step_str(st, 1)
          fibers[id] = tg.spawn(allow_failure=true, () => use_once())
        }
        "forkGet" => {
          let id = ostate_step_str(st, 1)
          let sc = scope_for(ostate_step_str(st, 2))
          fibers[id] = tg.spawn(allow_failure=true, () => {
            ostate_pool_exit(pool.get_scoped(sc))
          })
        }
        "interrupt" => fibers[ostate_step_str(st, 1)].cancel()
        "join" => {
          let id = ostate_step_str(st, 1)
          let task = fibers[id]
          e["r"] = task.wait() catch { _ => { "interrupted": true } }
        }
        "poll" => e["r"] = ostate_task_status(fibers[ostate_step_str(st, 1)])
        "shutdown" =>
          fibers["shutdown"] = tg.spawn(allow_failure=true, () => {
            ignore(pool.shutdown())
            while pool.stats().in_use > 0 || pool.stats().creating > 0 {
              @async.pause()
            }
            { "ok": Json::null() }
          })
        "settle" => ()
        other => fail("state oracle: unknown pool step \{other}")
      }
      ostate_settle()
      for step2 in steps {
        if step2 is Array(st2) &&
          st2.length() == 3 &&
          st2[0] is String("forkGet") &&
          st2[1] is String(fid) &&
          st2[2] is String(sname) &&
          fibers.get(fid) is Some(task) &&
          !recorded.get(fid).unwrap_or(false) {
          let stt = ostate_task_status(task)
          if stt != Json::string("pending") {
            recorded[fid] = true
            record_held(sname, stt)
          }
        }
      }
      e["stats"] = stats()
      e["log"] = ostate_log(log)
      records.push(Json::object(e))
    }
    for _, sc in scopes {
      ignore(sc.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
    }
    if !pool.is_shutdown() {
      ignore(pool.shutdown())
    }
    ostate_settle()
    for _, task in fibers {
      task.cancel()
    }
    out = { "steps": Json::array(records), "end": ostate_log(log) }
  })
  out
}

///|
fn ostate_refresh_exit(o : @Concurrent.Outcome[String, String]) -> Json {
  match o {
    Success(_) => { "ok": Json::null() }
    other => ostate_pool_exit(other)
  }
}

///|
async fn ostate_resource(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("state oracle: bad resource spec")
  }
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let aclock = @Async.AsyncClock::from_test_clock(tc)
  let log : Array[String] = []
  let n = Ref(0)
  let mode = Ref(
    match spec.get("mode") {
      Some(String(m)) => m
      _ => "ok"
    },
  )
  let acquire = async fn(
    gen_scope : @Async.AsyncScope,
  ) -> @Concurrent.Outcome[String, String] {
    @async.pause()
    n.val += 1
    let id = n.val
    log.push("acq" + id.to_string())
    if mode.val == "fail" {
      @Concurrent.Outcome::Failure("bad" + id.to_string())
    } else if mode.val == "die" {
      @Concurrent.Outcome::Defect({
        message: "die" + id.to_string(),
        location: "state oracle resource",
      })
    } else {
      let v = "r" + id.to_string()
      ignore(
        gen_scope.add_finalizer(v, _exit => {
          log.push("rel:" + v)
          Ok(())
        }),
      )
      @Concurrent.Outcome::Success(v)
    }
  }
  let mut out : Json = Json::null()
  @async.with_task_group(tg => {
    let outer = @Async.AsyncScope::new()
    let made : @Concurrent.Outcome[@State.Resource[String, String], String] = match
      ostate_spec_int(spec, "auto") {
      Some(period) =>
        @State.Resource::auto_refresh(
          tg,
          outer,
          acquire,
          @Schedule.StepSchedule::spaced(
            @Concurrent.Duration::millis(period.to_int64()),
          ),
          clock=aclock,
        )
      None => @State.Resource::manual(outer, acquire)
    }
    ostate_settle()
    let records : Array[Json] = [
      {
        "t": Json::array([Json::string("init")]),
        "r": ostate_refresh_exit(made.map(_ => "")),
        "log": ostate_log(log),
      },
    ]
    if made is Success(res) {
      for step in steps {
        guard step is Array(st) else { fail("state oracle: resource step") }
        let t = ostate_step_str(st, 0)
        let e : Map[String, Json] = Map([])
        e["t"] = step
        match t {
          "get" => e["r"] = { "ok": Json::string(res.get()) }
          "refresh" => e["r"] = ostate_refresh_exit(res.refresh())
          "mode" => mode.val = ostate_step_str(st, 1)
          "adjust" => {
            // Effect's TestClock runs due timers in order and lets fibers settle
            // between them, so a refresh scheduled by an earlier timer can fire
            // within the same adjustment. Step millisecond by millisecond.
            let delta = ostate_step_int(st, 1)
            for _ in 0..<delta {
              ignore(tc.adjust(1L))
              ostate_settle()
            }
            if delta <= 0 {
              ignore(tc.adjust(delta.to_int64()))
            }
          }
          "closeScope" =>
            ignore(
              outer.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000),
            )
          "settle" => ()
          other => fail("state oracle: unknown resource step \{other}")
        }
        ostate_settle()
        e["log"] = ostate_log(log)
        records.push(Json::object(e))
      }
    }
    if !outer.is_closed() {
      ignore(outer.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
    }
    ostate_settle()
    out = { "steps": Json::array(records), "end": ostate_log(log) }
  })
  out
}

///|
async test "oracle: State refs and caches match Effect" {
  let fixture = @json.parse(oracle_state_fixture)
  guard fixture is Object(f) && f.get("cases") is Some(Array(cases)) else {
    fail("state oracle: bad fixture")
  }
  // The harness runner is synchronous, so the async cases are evaluated here
  // first and the harness then compares the recorded results.
  let outs : Map[String, Json] = Map([])
  for c in cases {
    guard c is Object(cc) &&
      cc.get("id") is Some(String(id)) &&
      cc.get("op") is Some(String(op)) else {
      continue
    }
    let input = cc.get("in").unwrap()
    let res = try {
      match op {
        "ref" => ostate_ref(input)
        "cacheConc" => ostate_cache_conc(input)
        "queue" => ostate_queue(input)
        "pubsub" => ostate_pubsub(input)
        "psem" => ostate_psem(input)
        "pool" => ostate_pool(input)
        "resource" => ostate_resource(input)
        _ => ostate_cache(input)
      }
    } catch {
      e => { "raised": Json::string(e.to_string()) }
    }
    ignore(id)
    outs[input.stringify()] = res
  }
  oracle_check("state", oracle_state_fixture, oracle_state_allowlist, (_, input) => {
    outs.get(input.stringify()).unwrap_or(Json::null())
  })
}
