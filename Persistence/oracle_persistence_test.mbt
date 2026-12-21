// Replays the Effect Persistence oracle (scripts/oracle/suites/persistence.mjs):
// KeyValueStore scripts, Persistence-store and PersistedCache scripts over a
// memory store, comparing results and the raw stored bytes.

///|
async fn opers_store(kv : @Persistence.KeyValueStore) -> Json {
  let keys = match kv.keys() {
    Success(ks) => ks
    _ => []
  }
  let entries : Array[Json] = []
  for k in keys {
    let v = match kv.get(k) {
      Success(Some(v)) => Json::string(v)
      _ => Json::null()
    }
    entries.push(Json::array([Json::string(k), v]))
  }
  Json::array(entries)
}

///|
fn opers_int64(j : Json) -> Int64 {
  match j {
    Number(n, ..) => n.to_int64()
    _ => 0L
  }
}

///|
fn opers_str(j : Json) -> String raise {
  guard j is String(s) else { fail("persistence oracle: expected string") }
  s
}

///|
fn opers_opt_str(
  o : @Concurrent.Outcome[String?, @Persistence.StoreError],
) -> Json {
  match o {
    Success(Some(s)) => Json::string(s)
    Success(None) => Json::null()
    _ => { "storeError": true }
  }
}

///|
fn opers_bytes_json(b : Bytes) -> Json {
  Json::array(b.to_array().map(x => Json::number(x.to_int().to_double())))
}

///|
async fn opers_kv(input : Json) -> Json {
  guard input is Object(spec) && spec.get("ops") is Some(Array(ops)) else {
    fail("persistence oracle: bad kv case")
  }
  let root = @Persistence.KeyValueStore::memory()
  let results : Array[Json] = []
  for op in ops {
    guard op is Object(o) && o.get("o") is Some(String(name)) else {
      fail("persistence oracle: op")
    }
    let args = match o.get("args") {
      Some(Array(a)) => a
      _ => []
    }
    let kv = match o.get("prefix") {
      Some(String(p)) => root.prefix_view(p)
      _ => root
    }
    let unit = fn(
      r : @Concurrent.Outcome[Unit, @Persistence.StoreError],
    ) -> Json {
      if r is Success(_) {
        Json::null()
      } else {
        { "storeError": true }
      }
    }
    results.push(
      match name {
        "get" => opers_opt_str(kv.get(opers_str(args[0])))
        "getBytes" =>
          match kv.get_bytes(opers_str(args[0])) {
            Success(Some(b)) => opers_bytes_json(b)
            Success(None) => Json::null()
            _ => { "storeError": true }
          }
        "set" => unit(kv.set(opers_str(args[0]), opers_str(args[1])))
        "setBytes" => {
          guard args[1] is Array(xs) else { fail("persistence oracle: bytes") }
          let bs = Bytes::from_array(
            xs.map(x => {
              if x is Number(n, ..) {
                n.to_int().to_byte()
              } else {
                b'\x00'
              }
            }),
          )
          unit(kv.set_bytes(opers_str(args[0]), bs))
        }
        "remove" =>
          if kv.remove(opers_str(args[0])) is Success(_) {
            Json::null()
          } else {
            { "storeError": true }
          }
        "has" =>
          match kv.has(opers_str(args[0])) {
            Success(b) => Json::boolean(b)
            _ => { "storeError": true }
          }
        "size" =>
          match kv.size() {
            Success(n) => Json::number(n.to_double())
            _ => { "storeError": true }
          }
        "isEmpty" =>
          match kv.is_empty() {
            Success(b) => Json::boolean(b)
            _ => { "storeError": true }
          }
        "keys" =>
          match kv.keys() {
            Success(ks) => Json::array(ks.map(k => Json::string(k)))
            _ => { "storeError": true }
          }
        "clear" => unit(kv.clear())
        "clearPrefix" => unit(kv.clear_prefix(opers_str(args[0])))
        "modify" => {
          let suffix = opers_str(args[1])
          opers_opt_str(
            kv.modify_if_present(opers_str(args[0]), v => v + suffix),
          )
        }
        _ => fail("persistence oracle: unknown kv op \{name}")
      },
    )
  }
  { "results": Json::array(results), "store": opers_store(root) }
}

///|
/// Exits are Json-valued: the Effect side encodes each success / error schema to
/// JSON first, and `Schema::json` keeps that JSON as is.
fn opers_exit_of(j : Json) -> @Concurrent.Exit[Json, Json] raise {
  guard j is Object(m) else { fail("persistence oracle: exit") }
  match (m.get("ok"), m.get("err"), m.get("die")) {
    (Some(v), _, _) => ExitSuccess(v)
    (_, Some(e), _) => ExitFailure(@Concurrent.Cause::fail(e))
    (_, _, Some(String(d))) =>
      ExitFailure(@Concurrent.Cause::die({ message: d, location: "", }))
    _ => fail("persistence oracle: exit")
  }
}

///|
fn opers_exit_json(exit : @Concurrent.Exit[Json, Json]?) -> Json {
  match exit {
    None => Json::null()
    Some(ExitSuccess(v)) => { "ok": v }
    Some(ExitFailure(cause)) =>
      match cause.find_fail() {
        Some(e) => { "err": e }
        None =>
          match cause.find_die() {
            Some(d) => { "die": Json::string(d.message) }
            None => { "interrupted": true }
          }
      }
  }
}

///|
fn opers_persistable() -> @Persistence.Persistable[String, Json, Json] {
  @Persistence.Persistable::from_schema(
    success=@Schema.Schema::json(),
    failure=@Schema.Schema::json(),
    primary_key=k => k,
  )
}

///|
async fn opers_persistence(input : Json) -> Json {
  guard input is Object(spec) &&
    spec.get("ops") is Some(Array(ops)) &&
    spec.get("storeId") is Some(String(store_id)) else {
    fail("persistence oracle: bad persistence case")
  }
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let kv = @Persistence.KeyValueStore::memory()
  let persistence = @Persistence.ResultPersistence::from_kv(
    kv,
    clock=Some(tc.as_clock()),
  )
  let ttl = match spec.get("ttl") {
    Some(Object(t)) => {
      let ok = opers_int64(t.get("ok").unwrap())
      let err = opers_int64(t.get("err").unwrap())
      (exit : @Concurrent.Exit[Json, Json], _ : String) => {
        match exit {
          ExitSuccess(_) => @Concurrent.Duration::millis(ok)
          ExitFailure(_) => @Concurrent.Duration::millis(err)
        }
      }
    }
    _ => (_, _) => @Concurrent.Duration::infinity()
  }
  let store = persistence.make_store(
    store_id~,
    persistable=opers_persistable(),
    time_to_live=ttl,
  )
  let results : Array[Json] = []
  for op in ops {
    guard op is Object(o) && o.get("o") is Some(String(name)) else {
      fail("persistence oracle: op")
    }
    let args = match o.get("args") {
      Some(Array(a)) => a
      _ => []
    }
    results.push(
      match name {
        "set" => {
          ignore(store.set(opers_str(args[0]), opers_exit_of(args[1])))
          Json::null()
        }
        "get" =>
          match store.get(opers_str(args[0])) {
            Success(exit) => opers_exit_json(exit)
            _ => { "storeError": true }
          }
        "remove" => {
          ignore(store.remove(opers_str(args[0])))
          Json::null()
        }
        "clear" => {
          ignore(store.clear())
          Json::null()
        }
        "getMany" => {
          guard args[0] is Array(ks) else {
            fail("persistence oracle: getMany expects array")
          }
          let keys : Array[String] = []
          for k in ks {
            keys.push(opers_str(k))
          }
          match store.get_many(keys[:]) {
            Success(exits) => Json::array(exits.map(opers_exit_json))
            _ => { "storeError": true }
          }
        }
        "setMany" => {
          guard args[0] is Array(pairs) else {
            fail("persistence oracle: setMany expects array")
          }
          let entries : Array[(String, @Concurrent.Exit[Json, Json])] = []
          for pair in pairs {
            guard pair is Array(p) && p.length() == 2 else {
              fail("persistence oracle: setMany pair")
            }
            entries.push((opers_str(p[0]), opers_exit_of(p[1])))
          }
          ignore(store.set_many(entries[:]))
          Json::null()
        }
        "sleep" => {
          ignore(tc.adjust(opers_int64(args[0])))
          Json::null()
        }
        "raw" => {
          ignore(kv.set(opers_str(args[0]), opers_str(args[1])))
          Json::null()
        }
        _ => fail("persistence oracle: unknown op \{name}")
      },
    )
  }
  { "results": Json::array(results), "store": opers_store(kv) }
}

///|
async fn opers_persisted_cache(input : Json) -> Json {
  guard input is Object(spec) && spec.get("ops") is Some(Array(ops)) else {
    fail("persistence oracle: bad cache case")
  }
  let num = fn(k : String) -> Int64 { opers_int64(spec.get(k).unwrap()) }
  let ok_ttl = num("ttl")
  let err_ttl = num("errTtl")
  let mem_ttl = num("memTtl")
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let kv = @Persistence.KeyValueStore::memory()
  let persistence = @Persistence.ResultPersistence::from_kv(
    kv,
    clock=Some(tc.as_clock()),
  )
  let log : Array[Json] = []
  let cache = @Persistence.PersistedCache::from_persistence(
    persistence~,
    store_id="pc",
    persistable=opers_persistable(),
    lookup=async fn(key) {
      @async.pause()
      log.push(Json::string("lookup:" + key))
      if key.has_prefix("e") {
        Failure(Json::string("E" + key))
      } else {
        Success(Json::string("v-" + key))
      }
    },
    time_to_live=(exit, _) => {
      match exit {
        ExitSuccess(_) => @Concurrent.Duration::millis(ok_ttl)
        ExitFailure(_) => @Concurrent.Duration::millis(err_ttl)
      }
    },
    in_memory_capacity=num("capacity").to_int(),
    in_memory_ttl=(_, _) => @Concurrent.Duration::millis(mem_ttl),
  )
  let results : Array[Json] = []
  for op in ops {
    guard op is Object(o) && o.get("o") is Some(String(name)) else {
      fail("persistence oracle: op")
    }
    let args = match o.get("args") {
      Some(Array(a)) => a
      _ => []
    }
    results.push(
      match name {
        "get" =>
          match cache.get(opers_str(args[0])) {
            Success(v) => { "ok": v }
            Failure(e) => { "err": e }
            _ => { "die": true }
          }
        "invalidate" => {
          ignore(cache.invalidate(opers_str(args[0])))
          Json::null()
        }
        "sleep" => {
          ignore(tc.adjust(opers_int64(args[0])))
          Json::null()
        }
        _ => fail("persistence oracle: unknown op \{name}")
      },
    )
  }
  {
    "results": Json::array(results),
    "log": Json::array(log),
    "store": opers_store(kv),
  }
}

///|
async test "oracle: Persistence stores match Effect byte for byte" {
  let fixture = @json.parse(oracle_persistence_fixture)
  guard fixture is Object(f) && f.get("cases") is Some(Array(cases)) else {
    fail("persistence oracle: bad fixture")
  }
  // The harness runner is synchronous, so the async cases run here first.
  let outs : Map[String, Json] = Map([])
  for c in cases {
    guard c is Object(cc) && cc.get("op") is Some(String(op)) else { continue }
    let input = cc.get("in").unwrap()
    let res = try {
      match op {
        "kv" => opers_kv(input)
        "persistence" => opers_persistence(input)
        _ => opers_persisted_cache(input)
      }
    } catch {
      e => { "raised": Json::string(e.to_string()) }
    }
    outs[input.stringify()] = res
  }
  oracle_check(
    "persistence",
    oracle_persistence_fixture,
    oracle_persistence_allowlist,
    (_, input) => outs.get(input.stringify()).unwrap_or(Json::null()),
  )
}
