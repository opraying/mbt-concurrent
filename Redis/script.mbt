/// - **Overlay**: builder-values — Typed Redis Lua script descriptors and EVALSHA loading (Effect `Redis.script`).

///|
/// How `EVAL` / `EVALSHA` counts Redis keys in a script's argument list.
pub(all) enum RedisScriptKeys {
  /// A fixed `numberOfKeys`.
  Fixed(Int32)
  /// Computed from the key and argument lists just before evaluation
  /// (Effect `numberOfKeys` as a function).
  Dynamic((Array[String], Array[String]) -> Int32)
}

///|
/// A Lua script loaded once with `SCRIPT LOAD` and later run with `EVALSHA`
/// (Effect `Script`).
pub struct RedisScript {
  lua : String
  keys : RedisScriptKeys
}

///|
/// Construct a Lua script with a fixed Redis key count (Effect `Redis.script`).
pub fn redis_script(lua : String, number_of_keys~ : Int32) -> RedisScript {
  { lua, keys: Fixed(number_of_keys), }
}

///|
/// Construct a Lua script whose key count depends on the arguments.
pub fn redis_script_with(
  lua : String,
  number_of_keys : (Array[String], Array[String]) -> Int32,
) -> RedisScript {
  { lua, keys: Dynamic(number_of_keys), }
}

///|
fn RedisScript::number_of_keys(
  self : RedisScript,
  keys : ArrayView[String],
  args : ArrayView[String],
) -> Int32 {
  match self.keys {
    Fixed(n) => n
    Dynamic(f) => f(keys.to_owned(), args.to_owned())
  }
}

///|
pub fn lua_sha1(lua : String) -> String {
  @Crypto.Digest::make().digest_hex(
    @Crypto.DigestAlgorithm::sha1(),
    @utf8.encode(lua)[:],
  )
}
