/// - **Overlay**: raii-async — Redis layers for `ResultPersistence` (Effect `layerBackingRedis` / `layerRedis`).

///|
let persistence_set_many_script : RedisScript = redis_script_with(
  lua_persistence_set_many(),
  (keys, _args) => keys.length(),
)

///|
fn persistence_now_ms(clock : @Concurrent.Clock?) -> Int64 {
  match clock {
    Some(c) => c.now_ms()
    None => @async.now()
  }
}

///|
fn persistence_ttl_ms(expires_at_ms : Int64, now_ms : Int64) -> Int64 {
  let diff = expires_at_ms - now_ms
  if diff < 1L {
    1L
  } else {
    diff
  }
}

///|
fn make_redis_backing_store(
  redis : Redis,
  prefix : String,
  store_id : String,
  clock : @Concurrent.Clock?,
) -> @Persistence.BackingPersistenceStore {
  let ns = prefix + store_namespace(store_id)
  let prefixed = (key : String) => ns + key
  @Persistence.BackingPersistenceStore::make(
    get=(key, _now_ms) => {
      match redis.send("GET", args=[prefixed(key)]) {
        Success(Null) => Success(None)
        Success(v) => Success(redis_value_text(v))
        other => map_store(other).map(_ => None)
      }
    },
    get_many=(keys, _now_ms) => {
      if keys.is_empty() {
        return Success([])
      }
      let args = keys.map(prefixed)
      match redis.send("mget", args=args[:]) {
        Success(value) => {
          let items = redis_array(value)
          let out : Array[String?] = Array(capacity=keys.length())
          for i in 0..<keys.length() {
            match items.get(i) {
              Some(Null) | None => out.push(None)
              Some(v) => out.push(redis_value_text(v))
            }
          }
          Success(out)
        }
        other => map_store(other).map(_ => [])
      }
    },
    set=(key, value, expires_at_ms) => {
      let pkey = prefixed(key)
      let args : Array[String] = match expires_at_ms {
        None => [pkey, value]
        Some(exp) => {
          let ttl = persistence_ttl_ms(exp, persistence_now_ms(clock))
          [pkey, value, "PX", ttl.to_string()]
        }
      }
      map_store(redis.send("SET", args=args[:])).map(_ => ())
    },
    set_many=entries => {
      let now = persistence_now_ms(clock)
      let sets : Map[String, String] = Map([])
      let set_order : Array[String] = []
      let expires : Map[String, Int64] = Map([])
      let expire_order : Array[String] = []
      for entry in entries {
        let (key, value, expires_at_ms) = entry
        let pkey = prefixed(key)
        if !sets.contains(pkey) {
          set_order.push(pkey)
        }
        sets[pkey] = value
        match expires_at_ms {
          Some(exp) => {
            if !expires.contains(pkey) {
              expire_order.push(pkey)
            }
            expires[pkey] = persistence_ttl_ms(exp, now)
          }
          None => ()
        }
      }
      let keys : Array[String] = Array(
        capacity=set_order.length() + expire_order.length(),
      )
      for k in set_order {
        keys.push(k)
      }
      for k in expire_order {
        keys.push(k)
      }
      let args : Array[String] = Array(
        capacity=2 + set_order.length() + expire_order.length(),
      )
      args.push(set_order.length().to_string())
      args.push(expire_order.length().to_string())
      for k in set_order {
        args.push(sets.get(k).unwrap_or(""))
      }
      for k in expire_order {
        args.push(expires.get(k).unwrap_or(1L).to_string())
      }
      map_store(
        redis.eval(persistence_set_many_script, keys=keys[:], args=args[:]),
      ).map(_ => ())
    },
    remove=key => {
      match redis.send("DEL", args=[prefixed(key)]) {
        Success(v) => Success(redis_value_int(v).unwrap_or(0L) > 0L)
        other => map_store(other).map(_ => false)
      }
    },
    clear=() => {
      let pattern = escape_redis_glob(ns) + "*"
      match redis.send("KEYS", args=[pattern]) {
        Success(v) => {
          let found : Array[String] = []
          for item in redis_array(v) {
            match redis_value_text(item) {
              Some(s) => found.push(s)
              None => ()
            }
          }
          if found.is_empty() {
            Success(())
          } else {
            map_store(redis.send("DEL", args=found[:])).map(_ => ())
          }
        }
        other => map_store(other).map(_ => ())
      }
    },
  )
}

///|
/// Provide a `ResultPersistence` backed directly by Redis under `prefix`
/// (Effect `Persistence.layerBackingRedis`), using `GET`, `mget`, `SET ... PX`,
/// the `setManyRedis` Lua script, `DEL`, and `KEYS` + `DEL`.
pub fn ResultPersistenceRedis::layer_backing_redis(
  prefix~ : String = "",
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[@Persistence.ResultPersistence],
) -> @Layer.Layer[RedisError] {
  let resolved = tag.unwrap_or(@Persistence.ResultPersistence::tag())
  @Layer.Layer::sync_outcome(resolved, ctx => {
    match ctx.get(Redis::tag()) {
      Some(redis) =>
        Success(ResultPersistenceRedis::from_redis(redis, prefix~, clock~))
      None => Failure(Connection("Redis service not found in Context"))
    }
  })
}

///|
/// Provide `ResultPersistence` backed by the current `Redis` service
/// (Effect `Persistence.layerRedis`).
pub fn ResultPersistenceRedis::layer_redis(
  prefix~ : String = "",
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[@Persistence.ResultPersistence],
) -> @Layer.Layer[RedisError] {
  ResultPersistenceRedis::layer_backing_redis(prefix~, clock~, tag?)
}

///|
/// Build a `ResultPersistence` backed directly by `redis` (Effect
/// `Persistence.layerBackingRedis`).
pub fn ResultPersistenceRedis::from_redis(
  redis : Redis,
  prefix~ : String = "",
  clock~ : @Concurrent.Clock? = None,
) -> @Persistence.ResultPersistence {
  @Persistence.ResultPersistence::from_backing(
    make_store=store_id => {
      make_redis_backing_store(redis, prefix, store_id, clock)
    },
    clock~,
  )
}
