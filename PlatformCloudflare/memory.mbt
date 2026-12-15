///|
/// Pure-MoonBit tri-target in-memory Cloudflare test doubles (`CfMemoryR2`, `CfMemoryKv`,
/// `CfMemoryCache`, `CfMemoryQueue`, `CfMemoryEnv`). Works identically on `native`, `wasm`, and `js`.

///|
priv struct MemoryR2Entry {
  meta : R2ObjectMeta
  data : Bytes
}

///|
priv struct MemoryR2Upload {
  key : String
  content_type : String
  cache_control : String?
  content_disposition : String?
  content_encoding : String?
  content_language : String?
  custom_metadata : Array[(String, String)]
  parts : Map[Int32, (String, Bytes)]
  mut aborted : Bool
}

///|
/// Pure in-memory Cloudflare R2 bucket test double supporting range reads, etag conditionals, list pagination, and multipart uploads.
pub struct CfMemoryR2 {
  priv entries : Map[String, MemoryR2Entry]
  priv uploads : Map[String, MemoryR2Upload]
  priv mut seq : Int32
}

///|
/// Creates an empty `CfMemoryR2`.
pub fn CfMemoryR2::new() -> CfMemoryR2 {
  { entries: Map([]), uploads: Map([]), seq: 0, }
}

///|
fn next_mem_etag(seq : Int32, len : Int32) -> String {
  "mem-etag-" + seq.to_string() + "-" + len.to_string()
}

///|
/// Writes `data` under `key`.
pub fn CfMemoryR2::put(
  self : CfMemoryR2,
  key : String,
  data : Bytes,
  options~ : R2PutOptions = R2PutOptions::make(),
) -> R2ObjectMeta {
  self.seq = self.seq + 1
  let meta : R2ObjectMeta = {
    key,
    size: data.length().to_int64(),
    etag: next_mem_etag(self.seq, data.length()),
    content_type: options.content_type.unwrap_or("application/octet-stream"),
    cache_control: options.cache_control,
    content_disposition: options.content_disposition,
    content_encoding: options.content_encoding,
    content_language: options.content_language,
    uploaded: "2026-01-01T00:00:00.000Z",
    custom_metadata: options.custom_metadata.copy(),
  }
  self.entries[key] = { meta, data, }
  meta
}

///|
/// Writes UTF-8 `text` under `key`.
pub fn CfMemoryR2::put_text(
  self : CfMemoryR2,
  key : String,
  text : String,
  content_type~ : String = "text/plain; charset=utf-8",
) -> R2ObjectMeta {
  self.put(key, @utf8.encode(text), options=R2PutOptions::make(content_type~))
}

///|
/// Heads `key` without copying its payload.
pub fn CfMemoryR2::head(self : CfMemoryR2, key : String) -> R2ObjectMeta? {
  self.entries.get(key).map(e => e.meta)
}

///|
fn apply_memory_range(data : Bytes, range : R2Range?) -> Bytes {
  match range {
    None => data
    Some(r) => {
      let total = data.length()
      match r.suffix {
        Some(suf) => {
          let s = suf.to_int()
          let start = if s >= total { 0 } else { total - s }
          data[start:total].to_owned()
        }
        None => {
          let start = r.offset.map(x => x.to_int()).unwrap_or(0)
          if start < 0 || start >= total {
            b""
          } else {
            let end = match r.length {
              Some(len) => {
                let candidate = start + len.to_int()
                if candidate > total {
                  total
                } else {
                  candidate
                }
              }
              None => total
            }
            data[start:end].to_owned()
          }
        }
      }
    }
  }
}

///|
/// Fetches `key`, honoring optional `R2Range` and `R2Conditional` etag predicates.
pub fn CfMemoryR2::get(
  self : CfMemoryR2,
  key : String,
  options~ : R2GetOptions = R2GetOptions::make(),
) -> R2GetResult {
  match self.entries.get(key) {
    None => NotFound
    Some(entry) => {
      match options.only_if {
        Some(cond) => {
          match cond.etag_matches {
            Some(want) if entry.meta.etag != want =>
              return PreconditionFailed(entry.meta)
            _ => ()
          }
          match cond.etag_does_not_match {
            Some(avoid) if entry.meta.etag == avoid =>
              return PreconditionFailed(entry.meta)
            _ => ()
          }
        }
        None => ()
      }
      Found({
        meta: entry.meta,
        body: apply_memory_range(entry.data, options.range),
      })
    }
  }
}

///|
/// Deletes `key` (returning whether it existed).
pub fn CfMemoryR2::delete(self : CfMemoryR2, key : String) -> Bool {
  match self.entries.get(key) {
    Some(_) => {
      self.entries.remove(key)
      true
    }
    None => false
  }
}

///|
/// Lists stored entries filtered by optional prefix and limit.
pub fn CfMemoryR2::list(
  self : CfMemoryR2,
  options~ : R2ListOptions = R2ListOptions::make(),
) -> R2ListResult {
  let keys : Array[String] = []
  for k, _ in self.entries {
    match options.prefix {
      Some(p) => if k.has_prefix(p) { keys.push(k) }
      None => keys.push(k)
    }
  }
  keys.sort()
  let max_n = options.limit.unwrap_or(keys.length())
  let objects : Array[R2ObjectMeta] = []
  let mut truncated = false
  for i, k in keys {
    if i >= max_n {
      truncated = true
      break
    }
    match self.entries.get(k) {
      Some(e) => objects.push(e.meta)
      None => ()
    }
  }
  { objects, truncated, cursor: None, delimited_prefixes: [], }
}

///|
/// Starts an in-memory multipart upload and returns its `upload_id`.
pub fn CfMemoryR2::create_multipart(
  self : CfMemoryR2,
  key : String,
  options~ : R2PutOptions = R2PutOptions::make(),
) -> String {
  self.seq = self.seq + 1
  let upload_id = "mem-upload-" + self.seq.to_string()
  self.uploads[upload_id] = {
    key,
    content_type: options.content_type.unwrap_or("application/octet-stream"),
    cache_control: options.cache_control,
    content_disposition: options.content_disposition,
    content_encoding: options.content_encoding,
    content_language: options.content_language,
    custom_metadata: options.custom_metadata.copy(),
    parts: Map([]),
    aborted: false,
  }
  upload_id
}

///|
/// Uploads one part for an active in-memory multipart upload.
pub fn CfMemoryR2::upload_part(
  self : CfMemoryR2,
  upload_id : String,
  part_number : Int32,
  data : Bytes,
) -> R2UploadedPart raise CfError {
  match self.uploads.get(upload_id) {
    None => raise R2Error(message="unknown multipart upload: " + upload_id)
    Some(up) =>
      if up.aborted {
        raise R2Error(message="multipart upload aborted: " + upload_id)
      } else {
        let etag = "part-" +
          part_number.to_string() +
          "-" +
          data.length().to_string()
        up.parts[part_number] = (etag, data)
        { part_number, etag, }
      }
  }
}

///|
/// Aborts an active in-memory multipart upload.
pub fn CfMemoryR2::abort_multipart(
  self : CfMemoryR2,
  upload_id : String,
) -> Unit raise CfError {
  match self.uploads.get(upload_id) {
    None => raise R2Error(message="unknown multipart upload: " + upload_id)
    Some(up) => up.aborted = true
  }
}

///|
/// Completes an in-memory multipart upload and commits the combined bytes.
pub fn CfMemoryR2::complete_multipart(
  self : CfMemoryR2,
  upload_id : String,
  parts : ArrayView[R2UploadedPart],
) -> R2ObjectMeta raise CfError {
  match self.uploads.get(upload_id) {
    None => raise R2Error(message="unknown multipart upload: " + upload_id)
    Some(up) => {
      if up.aborted {
        raise R2Error(message="multipart upload aborted: " + upload_id)
      }
      let buf : Array[Byte] = []
      for p in parts {
        match up.parts.get(p.part_number) {
          Some((stored_etag, bytes)) if stored_etag == p.etag =>
            for b in bytes {
              buf.push(b)
            }
          _ =>
            raise R2Error(
              message="invalid or missing part #" + p.part_number.to_string(),
            )
        }
      }
      self.uploads.remove(upload_id)
      self.put(
        up.key,
        Bytes::from_array(buf[:]),
        options=R2PutOptions::make(
          content_type=up.content_type,
          cache_control?=up.cache_control,
          content_disposition?=up.content_disposition,
          content_encoding?=up.content_encoding,
          content_language?=up.content_language,
          custom_metadata=up.custom_metadata[:],
        ),
      )
    }
  }
}

///|
priv struct MemoryKvEntry {
  bytes : Bytes
  expiration : Int64?
  metadata : @json.Json?
}

///|
/// Pure in-memory Cloudflare KV test double supporting TTL/expiration, metadata, and `@Persistence.KeyValueStore`.
pub struct CfMemoryKv {
  priv entries : Map[String, MemoryKvEntry]
  priv clock : @Concurrent.Clock?
}

///|
/// Creates an empty `CfMemoryKv`, optionally driven by a deterministic `@Concurrent.Clock`.
pub fn CfMemoryKv::new(clock? : @Concurrent.Clock) -> CfMemoryKv {
  { entries: Map([]), clock, }
}

///|
fn CfMemoryKv::now_sec(self : CfMemoryKv) -> Int64 {
  match self.clock {
    Some(c) => c.now_ms() / 1000L
    None => 0L
  }
}

///|
fn CfMemoryKv::purge_if_expired(
  self : CfMemoryKv,
  key : String,
) -> MemoryKvEntry? {
  match self.entries.get(key) {
    None => None
    Some(entry) =>
      match entry.expiration {
        Some(exp) if self.clock is Some(_) && self.now_sec() >= exp => {
          self.entries.remove(key)
          None
        }
        _ => Some(entry)
      }
  }
}

///|
/// Puts bytes + optional expiration / TTL (`>= 60s`) / JSON metadata.
pub fn CfMemoryKv::put_bytes(
  self : CfMemoryKv,
  key : String,
  value : Bytes,
  options~ : KvPutOptions = KvPutOptions::make(),
) -> Unit raise CfError {
  match validate_kv_put_options(options) {
    Some(err) => raise err
    None => ()
  }
  let exp = match options.expiration {
    Some(e) => Some(e)
    None => options.expiration_ttl.map(ttl => self.now_sec() + ttl.to_int64())
  }
  self.entries[key] = {
    bytes: value,
    expiration: exp,
    metadata: options.metadata,
  }
}

///|
/// Puts UTF-8 text + optional expiration / TTL (`>= 60s`) / JSON metadata.
pub fn CfMemoryKv::put_text(
  self : CfMemoryKv,
  key : String,
  value : String,
  options~ : KvPutOptions = KvPutOptions::make(),
) -> Unit raise CfError {
  self.put_bytes(key, @utf8.encode(value), options~)
}

///|
/// Reads raw bytes from `CfMemoryKv`.
pub fn CfMemoryKv::get_bytes(self : CfMemoryKv, key : String) -> Bytes? {
  self.purge_if_expired(key).map(e => e.bytes)
}

///|
/// Reads UTF-8 text from `CfMemoryKv`.
pub fn CfMemoryKv::get_text(self : CfMemoryKv, key : String) -> String? {
  self.purge_if_expired(key).map(e => @utf8.decode_lossy(e.bytes))
}

///|
/// Reads UTF-8 text + metadata from `CfMemoryKv`.
pub fn CfMemoryKv::get_with_metadata(
  self : CfMemoryKv,
  key : String,
) -> KvValueWithMetadata[String] {
  match self.purge_if_expired(key) {
    Some(e) =>
      { value: Some(@utf8.decode_lossy(e.bytes)), metadata: e.metadata, }
    None => { value: None, metadata: None, }
  }
}

///|
/// Deletes `key` from `CfMemoryKv`, returning whether it existed.
pub fn CfMemoryKv::delete(self : CfMemoryKv, key : String) -> Bool {
  match self.purge_if_expired(key) {
    Some(_) => {
      self.entries.remove(key)
      true
    }
    None => false
  }
}

///|
/// Lists non-expired keys matching `options`.
pub fn CfMemoryKv::list(
  self : CfMemoryKv,
  options~ : KvListOptions = KvListOptions::make(),
) -> KvListResult {
  let names : Array[String] = []
  for k, _ in self.entries {
    names.push(k)
  }
  names.sort()
  let max_n = options.limit.unwrap_or(names.length())
  let out : Array[KvKeyInfo] = []
  let mut complete = true
  for k in names {
    match self.purge_if_expired(k) {
      Some(entry) => {
        let matches_prefix = match options.prefix {
          Some(p) => k.has_prefix(p)
          None => true
        }
        if matches_prefix {
          if out.length() >= max_n {
            complete = false
            break
          }
          out.push({
            name: k,
            expiration: entry.expiration,
            metadata: entry.metadata,
          })
        }
      }
      None => ()
    }
  }
  { keys: out, list_complete: complete, cursor: None, }
}

///|
/// Adapts `CfMemoryKv` as a `@Persistence.KeyValueStore`.
#warnings("-unused_async")
pub fn CfMemoryKv::as_key_value_store(
  self : CfMemoryKv,
) -> @Persistence.KeyValueStore {
  let kv = self
  @Persistence.KeyValueStore::custom(
    get=async fn(key) { Success(kv.get_bytes(key)) },
    set=async fn(key, val) {
      kv.put_bytes(key, val)
      Success(())
    },
    remove=async fn(key) { Success(kv.delete(key)) },
    keys=async fn() { Success(kv.list().keys.map(k => k.name)) },
    clear=async fn() {
      kv.entries.clear()
      Success(())
    },
  )
}

///|
/// Pure in-memory Cloudflare Cache API test double.
pub struct CfMemoryCache {
  priv entries : Map[String, @Http.HttpServerResponse]
}

///|
/// Creates an empty `CfMemoryCache`.
pub fn CfMemoryCache::new() -> CfMemoryCache {
  { entries: Map([]), }
}

///|
/// Looks up a cached response by URL.
pub fn CfMemoryCache::match_url(
  self : CfMemoryCache,
  url : String,
) -> @Http.HttpServerResponse? {
  self.entries.get(url)
}

///|
/// Stores a cached response under `url`.
pub fn CfMemoryCache::put(
  self : CfMemoryCache,
  url : String,
  response : @Http.HttpServerResponse,
) -> Unit {
  self.entries[url] = response
}

///|
/// Deletes a cached response under `url`.
pub fn CfMemoryCache::delete(self : CfMemoryCache, url : String) -> Bool {
  match self.entries.get(url) {
    Some(_) => {
      self.entries.remove(url)
      true
    }
    None => false
  }
}

///|
/// Pure in-memory queue capture double for testing producers & batch handlers without JS runtime.
pub struct CfMemoryQueue {
  name : String
  priv items : Array[CfQueueSendItem]
}

///|
/// Creates a `CfMemoryQueue` named `name`.
pub fn CfMemoryQueue::new(name~ : String = "default-queue") -> CfMemoryQueue {
  { name, items: [], }
}

///|
/// Enqueues a single item into this in-memory queue.
pub fn CfMemoryQueue::send(
  self : CfMemoryQueue,
  body : @json.Json,
  content_type~ : String = "json",
  delay_seconds? : Int32,
) -> Unit {
  self.items.push({ body, content_type, delay_seconds, })
}

///|
/// Returns all queued items so far.
pub fn CfMemoryQueue::sent_items(
  self : CfMemoryQueue,
) -> Array[CfQueueSendItem] {
  self.items.copy()
}

///|
/// Pure in-memory Cloudflare Worker environment harness aggregating plaintext vars, `ConfigProvider`, KV, R2, Cache, and Queue.
pub struct CfMemoryEnv {
  vars : Map[String, String]
  r2_buckets : Map[String, CfMemoryR2]
  kv_namespaces : Map[String, CfMemoryKv]
  queues : Map[String, CfMemoryQueue]
  cache : CfMemoryCache
  mut wait_until_count : Int32
}

///|
/// Creates a `CfMemoryEnv` with optional initial plaintext `vars`.
pub fn CfMemoryEnv::new(vars~ : Map[String, String] = Map([])) -> CfMemoryEnv {
  {
    vars,
    r2_buckets: Map([]),
    kv_namespaces: Map([]),
    queues: Map([]),
    cache: CfMemoryCache::new(),
    wait_until_count: 0,
  }
}

///|
/// Builds an `@Config.ConfigProvider` backed by `self.vars`.
pub fn CfMemoryEnv::config_provider(
  self : CfMemoryEnv,
) -> @Config.ConfigProvider {
  @Config.ConfigProvider::from_env_record(self.vars)
}

///|
/// Provides `@Layer.config_provider_tag` backed by `self.config_provider()`.
pub fn[E] CfMemoryEnv::config_layer(self : CfMemoryEnv) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(@Layer.config_provider_tag, self.config_provider())
}

///|
/// Records and awaits a background `wait_until` task in test harness mode.
pub async fn CfMemoryEnv::wait_until(
  self : CfMemoryEnv,
  task : async () -> Unit noraise,
) -> Unit {
  self.wait_until_count = self.wait_until_count + 1
  task()
}
