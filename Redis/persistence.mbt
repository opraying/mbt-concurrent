/// - **Overlay**: raii-async — Redis layers for `ResultPersistence` (Effect `layerBackingRedis` / `layerRedis`).

///|
/// Provide a `ResultPersistence` backed by a Redis `KeyValueStore` under
/// `prefix` (Effect `Persistence.layerBackingRedis`). Values use MoonBit's
/// `[encodedExit, expires]` envelope, not Redis `PX`.
pub fn ResultPersistenceRedis::layer_backing_redis(
  prefix~ : String = "",
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[@Persistence.ResultPersistence],
) -> @Layer.Layer[RedisError] {
  let resolved = tag.unwrap_or(@Persistence.ResultPersistence::tag())
  @Layer.Layer::sync_outcome(resolved, ctx => {
    match ctx.get(Redis::tag()) {
      Some(redis) =>
        Success(
          @Persistence.ResultPersistence::from_kv(
            redis.key_value_store(prefix~),
            clock~,
          ),
        )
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
/// Build a `ResultPersistence` over a Redis key-value store.
pub fn ResultPersistenceRedis::from_redis(
  redis : Redis,
  prefix~ : String = "",
  clock~ : @Concurrent.Clock? = None,
) -> @Persistence.ResultPersistence {
  @Persistence.ResultPersistence::from_kv(
    redis.key_value_store(prefix~),
    clock~,
  )
}
