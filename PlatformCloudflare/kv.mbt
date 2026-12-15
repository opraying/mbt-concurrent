///|
/// Options for `KvNamespace::put_text` and `KvNamespace::put_bytes`.
#derive(Eq, @debug.Debug)
pub(all) struct KvPutOptions {
  expiration : Int64?
  expiration_ttl : Int32?
  metadata : @json.Json?
}

///|
/// Creates `KvPutOptions`.
pub fn KvPutOptions::make(
  expiration? : Int64,
  expiration_ttl? : Int32,
  metadata? : @json.Json,
) -> KvPutOptions {
  { expiration, expiration_ttl, metadata, }
}

///|
/// Options for `KvNamespace::list`.
#derive(Eq, @debug.Debug)
pub(all) struct KvListOptions {
  prefix : String?
  limit : Int32?
  cursor : String?
}

///|
/// Creates `KvListOptions`.
pub fn KvListOptions::make(
  prefix? : String,
  limit? : Int32,
  cursor? : String,
) -> KvListOptions {
  { prefix, limit, cursor, }
}

///|
/// Entry returned inside `KvListResult`.
#derive(Eq, @debug.Debug)
pub(all) struct KvKeyInfo {
  name : String
  expiration : Int64?
  metadata : @json.Json?
}

///|
/// Paginated listing result from `KvNamespace::list`.
#derive(Eq, @debug.Debug)
pub(all) struct KvListResult {
  keys : Array[KvKeyInfo]
  list_complete : Bool
  cursor : String?
}

///|
/// Pair of KV value and attached JSON metadata returned by `get_with_metadata`.
#derive(Eq, @debug.Debug)
pub(all) struct KvValueWithMetadata[T] {
  value : T?
  metadata : @json.Json?
}

///|
/// Cloudflare Workers KV Namespace binding (`env.CACHE`).
#warnings("-struct_never_constructed")
pub struct KvNamespace {
  priv raw : RawKv
  name : String
}

///|
/// Reads a UTF-8 string value from KV (`None` when missing).
pub async fn KvNamespace::get_text(
  self : KvNamespace,
  key : String,
) -> @Concurrent.Outcome[String?, CfError] noraise {
  raw_kv_get_text(self.raw, key)
}

///|
/// Reads raw bytes from KV (`None` when missing).
pub async fn KvNamespace::get_bytes(
  self : KvNamespace,
  key : String,
) -> @Concurrent.Outcome[Bytes?, CfError] noraise {
  raw_kv_get_bytes(self.raw, key)
}

///|
/// Reads both UTF-8 text value and attached JSON metadata from KV.
pub async fn KvNamespace::get_with_metadata(
  self : KvNamespace,
  key : String,
) -> @Concurrent.Outcome[KvValueWithMetadata[String], CfError] noraise {
  raw_kv_get_with_metadata(self.raw, key)
}

///|
fn validate_kv_put_options(options : KvPutOptions) -> CfError? {
  match options.expiration_ttl {
    Some(ttl) if ttl < 60 =>
      Some(
        KvError(
          message="KV expiration_ttl must be at least 60 seconds, got " +
            ttl.to_string(),
        ),
      )
    _ => None
  }
}

///|
/// Writes a UTF-8 string value into KV with optional TTL / expiration / metadata.
pub async fn KvNamespace::put_text(
  self : KvNamespace,
  key : String,
  value : String,
  options~ : KvPutOptions = KvPutOptions::make(),
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  match validate_kv_put_options(options) {
    Some(err) => Failure(err)
    None => raw_kv_put_text(self.raw, key, value, options)
  }
}

///|
/// Writes binary bytes into KV with optional TTL / expiration / metadata.
pub async fn KvNamespace::put_bytes(
  self : KvNamespace,
  key : String,
  value : Bytes,
  options~ : KvPutOptions = KvPutOptions::make(),
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  match validate_kv_put_options(options) {
    Some(err) => Failure(err)
    None => raw_kv_put_bytes(self.raw, key, value, options)
  }
}

///|
/// Deletes a key from KV.
pub async fn KvNamespace::delete(
  self : KvNamespace,
  key : String,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_kv_delete(self.raw, key)
}

///|
/// Lists keys from KV matching `options`.
pub async fn KvNamespace::list(
  self : KvNamespace,
  options~ : KvListOptions = KvListOptions::make(),
) -> @Concurrent.Outcome[KvListResult, CfError] noraise {
  raw_kv_list(self.raw, options)
}

///|
fn kv_to_store_err(err : CfError) -> @Persistence.StoreError {
  @Persistence.StoreError::BackendError(err.message())
}

///|
/// Adapts this `KvNamespace` into a standard `@Persistence.KeyValueStore`.
pub fn KvNamespace::as_key_value_store(
  self : KvNamespace,
) -> @Persistence.KeyValueStore {
  let kv = self
  @Persistence.KeyValueStore::custom(
    get=async fn(key) { kv.get_bytes(key).map_error(kv_to_store_err) },
    set=async fn(key, bytes) {
      kv.put_bytes(key, bytes).map_error(kv_to_store_err)
    },
    remove=async fn(key) {
      let existed = match
        kv.list(options=KvListOptions::make(prefix=key, limit=1)) {
        Success(page) => page.keys.length() > 0 && page.keys[0].name == key
        Failure(e) | FailureWithCleanup(e, _) =>
          return Failure(kv_to_store_err(e))
        Interrupted(i) => return Interrupted(i)
        InterruptedWithCleanup(i, c) => return InterruptedWithCleanup(i, c)
        Defect(d) => return Defect(d)
      }
      if !existed {
        return Success(false)
      }
      kv.delete(key).map(_ => true).map_error(kv_to_store_err)
    },
    keys=async fn() {
      let out : Array[String] = []
      let mut cursor : String? = None
      while true {
        match kv.list(options=KvListOptions::make(cursor?, limit=1000)) {
          Success(page) => {
            for info in page.keys {
              out.push(info.name)
            }
            if page.list_complete || page.cursor is None {
              break
            }
            cursor = page.cursor
          }
          Failure(e) | FailureWithCleanup(e, _) =>
            return Failure(kv_to_store_err(e))
          Interrupted(i) => return Interrupted(i)
          InterruptedWithCleanup(i, c) => return InterruptedWithCleanup(i, c)
          Defect(d) => return Defect(d)
        }
      }
      Success(out)
    },
    clear=async fn() {
      let mut cursor : String? = None
      while true {
        match kv.list(options=KvListOptions::make(cursor?, limit=1000)) {
          Success(page) => {
            for info in page.keys {
              match kv.delete(info.name) {
                Success(_) => ()
                Failure(e) | FailureWithCleanup(e, _) =>
                  return Failure(kv_to_store_err(e))
                Interrupted(i) => return Interrupted(i)
                InterruptedWithCleanup(i, c) =>
                  return InterruptedWithCleanup(i, c)
                Defect(d) => return Defect(d)
              }
            }
            if page.list_complete || page.cursor is None {
              break
            }
            cursor = page.cursor
          }
          Failure(e) | FailureWithCleanup(e, _) =>
            return Failure(kv_to_store_err(e))
          Interrupted(i) => return Interrupted(i)
          InterruptedWithCleanup(i, c) => return InterruptedWithCleanup(i, c)
          Defect(d) => return Defect(d)
        }
      }
      Success(())
    },
  )
}

///|
/// Provides `@Persistence.KeyValueStore::tag()` backed by `self.as_key_value_store()`.
pub fn[E] KvNamespace::key_value_store_layer(
  self : KvNamespace,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(
    @Persistence.KeyValueStore::tag(),
    self.as_key_value_store(),
  )
}
