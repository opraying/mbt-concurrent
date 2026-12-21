/// - **Overlay**: raii-async — Redis-backed `@Persistence.KeyValueStore` with a Lua compare-and-set.

///|
fn redis_store_error(error : RedisError) -> @Persistence.StoreError {
  @Persistence.StoreError::BackendError(error.message())
}

///|
fn[A] map_store(
  o : @Concurrent.Outcome[A, RedisError],
) -> @Concurrent.Outcome[A, @Persistence.StoreError] {
  match o {
    Success(v) => Success(v)
    Failure(e) => Failure(redis_store_error(e))
    FailureWithCleanup(e, c) => FailureWithCleanup(redis_store_error(e), c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
fn bytes_to_utf8(bytes : Bytes) -> String? {
  Some(@utf8.decode(bytes)) catch {
    _ => None
  }
}

///|
fn redis_value_bytes(value : RedisValue) -> Bytes? {
  match value {
    Null => None
    Bulk(b) => Some(b)
    Simple(s) => Some(@utf8.encode(s))
    _ => None
  }
}

///|
fn redis_value_int(value : RedisValue) -> Int64? {
  match value {
    Integer(n) => Some(n)
    Simple(s) | Error(s) => Some(@string.parse_int64(s)) catch { _ => None }
    Bulk(b) => Some(@string.parse_int64(@utf8.decode(b))) catch { _ => None }
    _ => None
  }
}

///|
fn redis_value_text(value : RedisValue) -> String? {
  match value {
    Null => None
    Simple(s) => Some(s)
    Error(s) => Some(s)
    Integer(n) => Some(n.to_string())
    Bulk(b) => bytes_to_utf8(b)
    Array(_) => None
  }
}

///|
fn redis_value_float(value : RedisValue) -> Double? {
  match redis_value_text(value) {
    Some(s) => Some(@string.parse_double(s)) catch { _ => None }
    None =>
      match value {
        Integer(n) => Some(n.to_double())
        _ => None
      }
  }
}

///|
fn redis_array(value : RedisValue) -> Array[RedisValue] {
  match value {
    Array(items) => items
    Null => []
    _ => []
  }
}

///|
let cas_script : RedisScript = redis_script(lua_cas(), number_of_keys=1)

///|
/// A `@Persistence.KeyValueStore` over `self` using raw Redis `GET`/`SET`/`DEL`
/// and a Lua compare-and-set. Keys are stored under `prefix`.
pub fn Redis::key_value_store(
  self : Redis,
  prefix~ : String = "",
) -> @Persistence.KeyValueStore {
  let redis = self
  @Persistence.KeyValueStore::custom(
    get=key => {
      let full = prefix + key
      match redis.send("GET", args=[full]) {
        Success(v) => Success(redis_value_bytes(v))
        other => map_store(other).map(_ => None)
      }
    },
    set=(key, value) => {
      let full = prefix + key
      match
        redis.send_bytes([@utf8.encode("SET"), @utf8.encode(full), value][:]) {
        Success(_) => Success(())
        other => other_unit(map_store(other))
      }
    },
    remove=key => {
      let full = prefix + key
      match redis.send("DEL", args=[full]) {
        Success(v) =>
          Success(
            match redis_value_int(v) {
              Some(n) => n > 0L
              None => false
            },
          )
        other => map_store(other).map(_ => false)
      }
    },
    keys=() => {
      redis_scan_keys(redis, prefix).map(ks => {
        if prefix == "" {
          ks
        } else {
          let plen = prefix.length()
          let out : Array[String] = []
          for k in ks {
            if k.has_prefix(prefix) {
              out.push(k[plen:].to_owned())
            } else {
              out.push(k)
            }
          }
          out
        }
      })
    },
    clear=() => {
      match redis_scan_keys(redis, prefix) {
        Success(ks) =>
          if ks.is_empty() {
            Success(())
          } else {
            let args : Array[String] = []
            for k in ks {
              args.push(k)
            }
            other_unit(map_store(redis.send("DEL", args=args[:])))
          }
        other => other_unit(other)
      }
    },
    compare_and_set=(key, expected, new_value) => {
      redis_cas(redis, prefix + key, expected, new_value)
    },
  )
}

///|
async fn redis_cas(
  redis : Redis,
  key : String,
  expected : Bytes?,
  new_value : Bytes?,
) -> @Concurrent.Outcome[Bool, @Persistence.StoreError] noraise {
  let has_exp = if expected is Some(_) { "1" } else { "0" }
  let has_new = if new_value is Some(_) { "1" } else { "0" }
  let exp = match expected {
    Some(b) => b
    None => b""
  }
  let nv = match new_value {
    Some(b) => b
    None => b""
  }
  // SCRIPT LOAD + EVALSHA with binary args: go through send_bytes after ensuring
  // the script is loaded, using the SHA-1 of the Lua source (matches Redis).
  let sha = lua_sha1(cas_script.lua)
  match redis.send("SCRIPT", args=["LOAD", cas_script.lua]) {
    Success(_) => ()
    other => return map_store(other).map(_ => false)
  }
  let ev : Array[Bytes] = [
    @utf8.encode("EVALSHA"),
    @utf8.encode(sha),
    @utf8.encode("1"),
    @utf8.encode(key),
    @utf8.encode(has_exp),
    exp,
    @utf8.encode(has_new),
    nv,
  ]
  let mut reply = redis.send_bytes(ev[:])
  // NOSCRIPT: the server dropped its script cache (SCRIPT FLUSH / restart)
  // between SCRIPT LOAD and EVALSHA. Reload once and retry.
  let missing = match reply {
    Failure(e) | FailureWithCleanup(e, _) => e.is_noscript()
    _ => false
  }
  if missing {
    match redis.send("SCRIPT", args=["LOAD", cas_script.lua]) {
      Success(_) => ()
      other => return map_store(other).map(_ => false)
    }
    reply = redis.send_bytes(ev[:])
  }
  match reply {
    Success(v) =>
      Success(
        match redis_value_int(v) {
          Some(n) => n == 1L
          None => false
        },
      )
    other => map_store(other).map(_ => false)
  }
}

///|
async fn redis_scan_keys(
  redis : Redis,
  prefix : String,
) -> @Concurrent.Outcome[Array[String], @Persistence.StoreError] noraise {
  let pattern = escape_redis_glob(prefix) + "*"
  let out : Array[String] = []
  let mut cursor = "0"
  while true {
    match redis.send("SCAN", args=[cursor, "MATCH", pattern, "COUNT", "100"]) {
      Success(value) => {
        let items = redis_array(value)
        if items.length() < 2 {
          return Failure(
            @Persistence.StoreError::BackendError(
              "SCAN returned an unexpected reply",
            ),
          )
        }
        cursor = redis_value_text(items[0]).unwrap_or("0")
        for k in redis_array(items[1]) {
          match redis_value_text(k) {
            Some(s) => out.push(s)
            None => ()
          }
        }
        if cursor == "0" {
          break
        }
      }
      other => return map_store(other).map(_ => [])
    }
  }
  Success(out)
}

///|
fn[A, E] other_unit(
  o : @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[Unit, E] {
  match o {
    Success(_) => Success(())
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}
