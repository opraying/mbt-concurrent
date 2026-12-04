/// - **Overlay**: raii-async — File-system backed atomic `@Persistence.KeyValueStore`, `.env`/directory `@Config.ConfigProvider` loaders, and Effect-v4 `UserDirectories`.

///|
let kv_hex_chars : FixedArray[Char] = [
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'A', 'B', 'C', 'D', 'E', 'F',
]

///|
/// The bytes JavaScript's `encodeURIComponent` leaves as they are:
/// `A-Z a-z 0-9 - _ . ! ~ * ' ( )`.
fn kv_is_unreserved_byte(b : Byte) -> Bool {
  let v = b.to_int()
  (v >= 0x30 && v <= 0x39) ||
  (v >= 0x41 && v <= 0x5A) ||
  (v >= 0x61 && v <= 0x7A) ||
  v == 0x2D || // -
  v == 0x5F || // _
  v == 0x2E || // .
  v == 0x21 || // !
  v == 0x7E || // ~
  v == 0x2A || // *
  v == 0x27 || // '
  v == 0x28 || // (
  v == 0x29 // )
}

///|
fn kv_encode_key(key : String) -> Result[String, @Persistence.StoreError] {
  if key.is_empty() || key == "." || key == ".." {
    return Err(@Persistence.StoreError::CodecError("Invalid key \{key}"))
  }
  let bytes = @utf8.encode(key[:])
  let sb = StringBuilder()
  for idx = 0; idx < bytes.length(); idx = idx + 1 {
    let b = bytes[idx]
    let v = b.to_int()
    if kv_is_unreserved_byte(b) {
      sb.write_char(Int32::unsafe_to_char(v))
    } else {
      sb.write_char('%')
      sb.write_char(kv_hex_chars[(v >> 4) & 0x0F])
      sb.write_char(kv_hex_chars[v & 0x0F])
    }
  }
  Ok(sb.to_string())
}

///|
fn kv_hex_nibble(c : Char) -> Int32? {
  if c >= '0' && c <= '9' {
    Some(c.to_int() - '0'.to_int())
  } else if c >= 'a' && c <= 'f' {
    Some(c.to_int() - 'a'.to_int() + 10)
  } else if c >= 'A' && c <= 'F' {
    Some(c.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn kv_decode_key(filename : String) -> String? {
  // `#kv-*` names are the store's own temporary, lock and stale-lock files; a key
  // never maps to one, because `encodeURIComponent` writes '#' as "%23".
  if filename.has_prefix("#kv-") {
    return None
  }
  let chars : Array[Char] = []
  for c in filename {
    chars.push(c)
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '%' {
      if i + 2 >= chars.length() {
        return None
      }
      match (kv_hex_nibble(chars[i + 1]), kv_hex_nibble(chars[i + 2])) {
        (Some(hi), Some(lo)) => {
          out.push((hi * 16 + lo).to_byte())
          i += 3
        }
        _ => return None
      }
    } else {
      let encoded = @utf8.encode(chars[i].to_string()[:])
      for b in encoded {
        out.push(b)
      }
      i += 1
    }
  }
  Some(@utf8.decode(Bytes::from_array(out))) catch {
    _ => None
  }
}

///|
fn[A] kv_map_fs_outcome(
  out : @Concurrent.Outcome[A, PlatformError],
) -> @Concurrent.Outcome[A, @Persistence.StoreError] {
  out.map_error(err => @Persistence.StoreError::BackendError(err.message()))
}

///|
/// Remove the temporary file `tmp` of a `set` that did not commit, shielded from
/// cancellation by the caller's `defer` so a cancelled write cannot leave it behind.
async fn kv_discard_uncommitted(
  fs : FileSystem,
  tmp : String,
  committed : Ref[Bool],
) -> Unit noraise {
  if !committed.val {
    ignore(fs.remove(tmp, force=true))
  }
}

///|
/// Default `stale_lock_timeout` of `key_value_store_file_system` (10 s).
const KV_DEFAULT_STALE_LOCK_MS : Int64 = 10_000L

///|
/// Default `lock_timeout` of `key_value_store_file_system` (60 s).
const KV_DEFAULT_LOCK_TIMEOUT_MS : Int64 = 60_000L

///|
/// Shared configuration of one file-system store's lock protocol.
priv struct KvFsCtx {
  fs : FileSystem
  directory : String
  stale_ms : Int64
  timeout_ms : Int64
}

///|
fn kv_duration_ms(d : @Concurrent.Duration) -> Int64 {
  match d.to_millis() {
    Some(ms) => if ms < 0L { 0L } else { ms }
    None => 9_223_372_036_854_775_807L
  }
}

///|
/// 64-bit FNV-1a of the ASCII-lowercased encoded key, as 16 hex digits. Lock files are
/// named by this hash so their names stay short whatever the key length; folding case
/// makes keys that a case-insensitive volume stores in one file share one lock. A hash
/// collision only makes two keys share a lock, which is safe.
fn kv_lock_name(encoded : String) -> String {
  let mut hash = 0xcbf29ce484222325UL
  for c in encoded {
    let code = c.to_int()
    let lowered = if code >= 0x41 && code <= 0x5A { code + 32 } else { code }
    hash = hash ^ (lowered & 0xFF).to_uint64()
    hash = hash * 0x100000001b3UL
  }
  let hex = hash.to_string(radix=16)
  let sb = StringBuilder()
  sb.write_string("#kv-lock-")
  for _ in hex.length()..<16 {
    sb.write_char('0')
  }
  sb.write_string(hex)
  sb.to_string()
}

///|
fn kv_is_already_exists(err : PlatformError) -> Bool {
  err.kind() == Some(AlreadyExists)
}

///|
/// Create a uniquely named `#kv-tmp-*` file holding `value` with an exclusive create
/// (`O_CREAT|O_EXCL`), retrying on a name clash. Exclusive creation makes the name
/// unique among all live writers, so it doubles as the lock token.
async fn kv_create_temp(
  ctx : KvFsCtx,
  value : Bytes,
) -> @Concurrent.Outcome[String, @Persistence.StoreError] noraise {
  for _ in 0..<16 {
    let path = fs_join(ctx.directory, "#kv-tmp-\{fs_unique_name()}")
    match ctx.fs.write_file(path, value[:], flag=WX) {
      Success(_) => return Success(path)
      Failure(err) if kv_is_already_exists(err) => continue
      other => {
        // Anything but "already exists" means the file is ours (or was never created).
        @async.protect_from_cancel(() => ignore(ctx.fs.remove(path, force=true))) catch {
          _ => ()
        }
        return kv_map_fs_outcome(other.map(_ => path))
      }
    }
  }
  Failure(
    @Persistence.StoreError::BackendError(
      "could not create a unique temporary file in \{ctx.directory}",
    ),
  )
}

///|
/// Move a lock file judged stale out of the way (rename is atomic, so exactly one
/// breaker wins) and delete it. If the lock changed hands between the staleness check
/// and the rename, a live lock is removed; its holder notices when it re-checks
/// ownership before committing and fails its operation instead of writing.
async fn kv_lock_break(ctx : KvFsCtx, lock_path : String) -> Unit noraise {
  let stale = fs_join(ctx.directory, "#kv-stale-\{fs_unique_name()}")
  if ctx.fs.rename(lock_path, stale) is Success(_) {
    ignore(ctx.fs.remove(stale, force=true))
  }
}

///|
/// Acquire the lock file `lock_path` by creating it exclusively with `token` as
/// content. A holder is presumed dead once the lock content stays unchanged for
/// `stale_ms` of this waiter's monotonic clock; its lock is then broken. Gives up with
/// a `BackendError` after `timeout_ms`.
async fn kv_lock_acquire(
  ctx : KvFsCtx,
  lock_path : String,
  token : Bytes,
  key : String,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let start = @async.now()
  let mut observed : Bytes? = None
  let mut observed_since = start
  let mut attempt = 0
  let salt = token.length() +
    (if token.length() > 0 { token[token.length() - 1].to_int() } else { 0 })
  while true {
    match ctx.fs.write_file(lock_path, token[:], flag=WX) {
      Success(_) => return Success(())
      Failure(err) if kv_is_already_exists(err) => ()
      Failure(err) =>
        return Failure(
          @Persistence.StoreError::BackendError(
            "locking key '\{key}' failed: \{err.message()}",
          ),
        )
      other => return kv_map_fs_outcome(other)
    }
    let now = @async.now()
    match ctx.fs.read_file(lock_path) {
      Success(holder) =>
        if observed != Some(holder) {
          observed = Some(holder)
          observed_since = now
        } else if now - observed_since >= ctx.stale_ms {
          kv_lock_break(ctx, lock_path)
          observed = None
          continue
        }
      Failure(err) if err.is_not_found() => continue
      other => return kv_map_fs_outcome(other.map(_ => ()))
    }
    if now - start >= ctx.timeout_ms {
      return Failure(
        @Persistence.StoreError::BackendError(
          "timed out after \{ctx.timeout_ms} ms waiting for the lock on key '\{key}' (\{lock_path})",
        ),
      )
    }
    let base = 1 << (if attempt > 4 { 4 } else { attempt })
    let delay = base + (salt + attempt * 7) % base
    let slept : Unit? = @async.handle_cancellation(() => @async.sleep(delay)) catch {
      _ => None
    }
    if slept is None {
      return Interrupted(UserRequested("KeyValueStore lock wait cancelled"))
    }
    attempt = attempt + 1
  }
  Success(())
}

///|
/// Confirm this writer still owns `lock_path` right before committing.
async fn kv_lock_check(
  ctx : KvFsCtx,
  lock_path : String,
  token : Bytes,
  key : String,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let lost = @Persistence.StoreError::BackendError(
    "lost the lock on key '\{key}': it was held longer than stale_lock_timeout and broken by another writer",
  )
  match ctx.fs.read_file(lock_path) {
    Success(holder) => if holder == token { Success(()) } else { Failure(lost) }
    Failure(err) if err.is_not_found() => Failure(lost)
    other => kv_map_fs_outcome(other.map(_ => ()))
  }
}

///|
/// Release `lock_path` if this writer still owns it.
async fn kv_lock_release(
  ctx : KvFsCtx,
  lock_path : String,
  token : Bytes,
) -> Unit noraise {
  if ctx.fs.read_file(lock_path) is Success(holder) && holder == token {
    ignore(ctx.fs.remove(lock_path, force=true))
  }
}

///|
/// In-process FIFO queue in front of one lock file. Writers of a key in this
/// process wait here in arrival order instead of polling the lock file with
/// backoff, so only writers in other processes ever contend on the file.
priv struct KvKeyGate {
  mutex : @async.Mutex
  mut users : Int32
}

///|
/// Gates by `directory` and lock-file name; an entry lives while some writer
/// of this process uses it, so the map holds only keys being written.
let kv_key_gates : Map[String, KvKeyGate] = Map([])

///|
fn kv_gate_enter(id : String) -> KvKeyGate {
  let gate = match kv_key_gates.get(id) {
    Some(g) => g
    None => {
      let g : KvKeyGate = { mutex: @async.Mutex(), users: 0, }
      kv_key_gates[id] = g
      g
    }
  }
  gate.users = gate.users + 1
  gate
}

///|
fn kv_gate_leave(id : String, gate : KvKeyGate) -> Unit {
  gate.users = gate.users - 1
  if gate.users <= 0 {
    kv_key_gates.remove(id)
  }
}

///|
/// Run `body` holding the lock of `encoded`, with a fresh temporary file holding
/// `staged` (the value to commit, if any). `body` receives the temporary path, a flag
/// to set once the temporary file was renamed into place, and an ownership check to
/// call right before committing. The temporary file and the lock are always cleaned
/// up, even under cancellation.
async fn[A] kv_with_key_lock(
  ctx : KvFsCtx,
  key : String,
  encoded : String,
  staged : Bytes,
  body : async (
    String,
    Ref[Bool],
    async () -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise,
  ) -> @Concurrent.Outcome[A, @Persistence.StoreError] noraise,
) -> @Concurrent.Outcome[A, @Persistence.StoreError] noraise {
  match ctx.fs.make_directory(ctx.directory, recursive=true) {
    Success(_) => ()
    other => return kv_map_fs_outcome(other.map(_ => panic()))
  }
  let tmp = match kv_create_temp(ctx, staged) {
    Success(p) => p
    other => return other.map(_ => panic())
  }
  // Until the rename commits, any exit (a failed or partial write, a failed rename,
  // or cancellation) removes the temporary file so no `#kv-tmp-*` debris is left.
  let committed = Ref(false)
  defer (@async.protect_from_cancel(() => {
    kv_discard_uncommitted(ctx.fs, tmp, committed)
  }) catch {
    _ => ()
  })
  let token = @utf8.encode(Path::posix().basename(tmp))
  let lock_name = kv_lock_name(encoded)
  let lock_path = fs_join(ctx.directory, lock_name)
  // Queue behind the other writers of this key in this process first; the lock
  // file below then only arbitrates between processes.
  let gate_id = ctx.directory + "\u{0}" + lock_name
  let gate = kv_gate_enter(gate_id)
  defer kv_gate_leave(gate_id, gate)
  let entered : Unit? = @async.handle_cancellation(() => gate.mutex.acquire()) catch {
    _ => None
  }
  if entered is None {
    return Interrupted(UserRequested("KeyValueStore lock wait cancelled"))
  }
  defer gate.mutex.release()
  match kv_lock_acquire(ctx, lock_path, token, key) {
    Success(_) => ()
    other => return other.map(_ => panic())
  }
  defer (@async.protect_from_cancel(() => kv_lock_release(ctx, lock_path, token)) catch {
    _ => ()
  })
  body(tmp, committed, () => kv_lock_check(ctx, lock_path, token, key))
}

///|
/// Read the committed value of the key file `target` (`None` when absent).
async fn kv_read_target(
  ctx : KvFsCtx,
  target : String,
) -> @Concurrent.Outcome[Bytes?, @Persistence.StoreError] noraise {
  match ctx.fs.read_file(target) {
    Success(bytes) => Success(Some(bytes))
    Failure(err) if err.is_not_found() => Success(None)
    other => kv_map_fs_outcome(other.map(b => Some(b)))
  }
}

///|
/// Remove the key file `target` while holding its lock.
async fn kv_locked_remove(
  ctx : KvFsCtx,
  key : String,
  encoded : String,
  target : String,
) -> @Concurrent.Outcome[Bool, @Persistence.StoreError] noraise {
  kv_with_key_lock(ctx, key, encoded, b"", (_tmp, _committed, check) => {
    match check() {
      Success(_) => ()
      other => return other.map(_ => false)
    }
    match ctx.fs.remove(target, force=false) {
      Success(_) => Success(true)
      Failure(err) if err.is_not_found() => Success(false)
      other => kv_map_fs_outcome(other.map(_ => false))
    }
  })
}

///|
/// Read-modify-write of the key file `target` while holding its lock: `f` runs
/// once on the committed value; an unchanged result writes nothing.
async fn kv_locked_modify(
  ctx : KvFsCtx,
  key : String,
  encoded : String,
  target : String,
  f : (Bytes?) -> Bytes?,
) -> @Concurrent.Outcome[Bytes?, @Persistence.StoreError] noraise {
  kv_with_key_lock(ctx, key, encoded, b"", (tmp, committed, check) => {
    let current = match kv_read_target(ctx, target) {
      Success(v) => v
      other => return other
    }
    let next = f(current)
    if next == current {
      return Success(current)
    }
    match next {
      Some(bytes) => {
        match ctx.fs.write_file(tmp, bytes[:]) {
          Success(_) => ()
          other => return kv_map_fs_outcome(other.map(_ => next))
        }
        match check() {
          Success(_) => ()
          other => return other.map(_ => next)
        }
        match ctx.fs.rename(tmp, target) {
          Success(_) => {
            committed.val = true
            Success(next)
          }
          other => kv_map_fs_outcome(other.map(_ => next))
        }
      }
      None => {
        match check() {
          Success(_) => ()
          other => return other.map(_ => next)
        }
        match ctx.fs.remove(target, force=true) {
          Success(_) => Success(None)
          other => kv_map_fs_outcome(other.map(_ => next))
        }
      }
    }
  })
}

///|
/// Build a crash-safe, file-system backed `@Persistence.KeyValueStore` storing each key
/// as a file inside `directory` named like Effect `KeyValueStore.layerFileSystem`
/// (`encodeURIComponent(key)`; the keys `""`, `.` and `..` fail with
/// `CodecError("Invalid key <key>")`) and holding the raw value bytes, so the two
/// read each other's directories. The store's own temporary and lock files start with
/// `#kv-`, a name no key maps to. Works identically over `FileSystem::live()` and
/// `FileSystem::memory()`.
///
/// ## Guarantees
///
/// - **Crash safety**: a value is written to a temporary file and renamed over the key
///   file, so readers (in any process) see either the old or the new value, never a
///   torn one, and a crash leaves the previous value intact.
/// - **Cross-process atomicity**: `set`, `remove` and `compare_and_set` serialize per
///   key through a lock file (`#kv-lock-<hash>`) created with `O_CREAT|O_EXCL`, so
///   `compare_and_set` (and everything built on it: `modify_atomic`,
///   `@Resilience.PersistedRateLimiter`, `@Resilience.PersistedCircuitBreaker`) is
///   atomic across fibers, store instances and processes sharing `directory`.
///   `supports_atomic_compare_and_set()` is `true`. `get` and `keys` take no lock.
/// - **Hot keys**: writers of one key in the same process first queue in FIFO
///   order on an in-process per-key mutex, so only writers in other processes
///   ever wait on (and poll) the lock file. `modify_atomic` reads, applies its
///   function once and writes under the key's lock instead of retrying a
///   compare-and-set, so concurrent updates of a counter neither starve nor
///   fail with `Conflict`.
/// - **Stale locks**: a lock whose content stays unchanged for `stale_lock_timeout`
///   (default 10 s) of a waiter's monotonic clock is presumed abandoned by a crashed
///   process and broken. Mutual exclusion therefore holds as long as no writer stays
///   inside its critical section (a read, a compare and a rename) for longer than
///   `stale_lock_timeout`, for example because the process was suspended; a writer
///   whose lock was broken detects it before committing and fails instead of writing,
///   except in the narrow window between that check and its rename. After a crash, the
///   first writer of the affected key waits up to `stale_lock_timeout`.
/// - **Lock timeout**: an operation that cannot take the lock within `lock_timeout`
///   (default 60 s) fails with `BackendError`. Keep it above `stale_lock_timeout`.
/// - `clear` removes the keys one at a time (each under its lock); it is not atomic as
///   a whole. Files of other writers (`#kv-tmp-*`, `#kv-lock-*`) are left alone.
/// - The protocol needs a local file system with atomic rename and exclusive create;
///   NFS before v3 is not supported. On `js` the live file system is unsupported.
///
/// Key case follows the underlying file system. On a case-insensitive volume (the
/// macOS APFS default) keys that differ only in letter case, such as `"Key"` and
/// `"key"`, map to the same file and share one entry. Case-sensitive volumes and
/// `FileSystem::memory()` keep them apart.
pub async fn key_value_store_file_system(
  fs : FileSystem,
  directory : String,
  stale_lock_timeout? : @Concurrent.Duration,
  lock_timeout? : @Concurrent.Duration,
) -> @Concurrent.Outcome[@Persistence.KeyValueStore, PlatformError] noraise {
  match fs.exists(directory) {
    Success(true) => ()
    Success(false) =>
      match fs.make_directory(directory, recursive=true) {
        Success(_) => ()
        other => return other.map(_ => @Persistence.KeyValueStore::memory())
      }
    other => return other.map(_ => @Persistence.KeyValueStore::memory())
  }
  let ctx : KvFsCtx = {
    fs,
    directory,
    stale_ms: match stale_lock_timeout {
      Some(d) => kv_duration_ms(d)
      None => KV_DEFAULT_STALE_LOCK_MS
    },
    timeout_ms: match lock_timeout {
      Some(d) => kv_duration_ms(d)
      None => KV_DEFAULT_LOCK_TIMEOUT_MS
    },
  }
  let store = @Persistence.KeyValueStore::custom(
    get=key => {
      let encoded = match kv_encode_key(key) {
        Ok(k) => k
        Err(e) => return Failure(e)
      }
      kv_read_target(ctx, fs_join(directory, encoded))
    },
    set=(key, value) => {
      let encoded = match kv_encode_key(key) {
        Ok(k) => k
        Err(e) => return Failure(e)
      }
      let target = fs_join(directory, encoded)
      kv_with_key_lock(ctx, key, encoded, value, (tmp, committed, check) => {
        match check() {
          Success(_) => ()
          other => return other
        }
        match fs.rename(tmp, target) {
          Success(_) => {
            committed.val = true
            Success(())
          }
          other => kv_map_fs_outcome(other)
        }
      })
    },
    remove=key => {
      let encoded = match kv_encode_key(key) {
        Ok(k) => k
        Err(e) => return Failure(e)
      }
      kv_locked_remove(ctx, key, encoded, fs_join(directory, encoded))
    },
    keys=() => {
      match fs.read_directory(directory) {
        Success(files) => {
          let out : Array[String] = []
          for file in files {
            if kv_decode_key(file) is Some(decoded) {
              out.push(decoded)
            }
          }
          out.sort()
          Success(out)
        }
        Failure(err) =>
          if err.is_not_found() {
            Success([])
          } else {
            Failure(@Persistence.StoreError::BackendError(err.message()))
          }
        other => kv_map_fs_outcome(other)
      }
    },
    clear=() => {
      let files = match fs.read_directory(directory) {
        Success(files) => files
        Failure(err) if err.is_not_found() => return Success(())
        other => return kv_map_fs_outcome(other.map(_ => ()))
      }
      for file in files {
        if kv_decode_key(file) is Some(key) {
          match kv_locked_remove(ctx, key, file, fs_join(directory, file)) {
            Success(_) => ()
            other => return other.map(_ => ())
          }
        }
      }
      Success(())
    },
    compare_and_set=(key, expected, new_value) => {
      let encoded = match kv_encode_key(key) {
        Ok(k) => k
        Err(e) => return Failure(e)
      }
      let target = fs_join(directory, encoded)
      let staged = match new_value {
        Some(v) => v
        None => b""
      }
      kv_with_key_lock(ctx, key, encoded, staged, (tmp, committed, check) => {
        let current = match kv_read_target(ctx, target) {
          Success(v) => v
          other => return other.map(_ => false)
        }
        if current != expected {
          return Success(false)
        }
        match check() {
          Success(_) => ()
          other => return other.map(_ => false)
        }
        match new_value {
          Some(_) =>
            match fs.rename(tmp, target) {
              Success(_) => {
                committed.val = true
                Success(true)
              }
              other => kv_map_fs_outcome(other.map(_ => false))
            }
          None =>
            match current {
              None => Success(true)
              Some(_) =>
                match fs.remove(target, force=true) {
                  Success(_) => Success(true)
                  other => kv_map_fs_outcome(other.map(_ => false))
                }
            }
        }
      })
    },
    modify_atomic=(key, f) => {
      let encoded = match kv_encode_key(key) {
        Ok(k) => k
        Err(e) => return Failure(e)
      }
      kv_locked_modify(ctx, key, encoded, fs_join(directory, encoded), f)
    },
  )
  Success(store)
}

///|
let kv_service_tag : @Layer.ServiceTag[@Persistence.KeyValueStore] = @Layer.ServiceTag::new(
  "Platform.KeyValueStore",
)

///|
/// The `@Layer.ServiceTag` under which a `@Persistence.KeyValueStore` is registered in a
/// `@Layer.Context`.
pub fn key_value_store_tag() -> @Layer.ServiceTag[@Persistence.KeyValueStore] {
  kv_service_tag
}

///|
/// Build a `@Layer.Layer[PlatformError]` providing a file-system backed
/// `@Persistence.KeyValueStore` at `directory`, resolving `FileSystem` from the layer
/// context (Effect `KeyValueStore.layerFileSystem`). The lock options are those of
/// `key_value_store_file_system`.
#alias(layer_file_system)
pub fn layer_kv_file_system(
  directory : String,
  stale_lock_timeout? : @Concurrent.Duration,
  lock_timeout? : @Concurrent.Duration,
) -> @Layer.Layer[PlatformError] {
  @Layer.Layer::from_async(kv_service_tag, ctx => {
    match ctx.get(FileSystem::tag()) {
      Some(fs) =>
        key_value_store_file_system(
          fs,
          directory,
          stale_lock_timeout?,
          lock_timeout?,
        )
      None =>
        Failure(
          PlatformError::bad_argument(
            module_name="KeyValueStore",
            method_name="layer_kv_file_system",
            description="FileSystem service is missing from Layer Context",
          ),
        )
    }
  })
}

///|
/// Open (or create) `path` on `fs` in append mode and return a scoped `@Observe.Logger`
/// that formats each `LogEntry` with `format` (default `LogEntry::to_console_line`),
/// buffers lines synchronously, and flushes all buffered lines before closing the file
/// handle when `scope` closes (Effect `Logger.toFile` parity).
#alias(to_file)
pub async fn logger_to_file(
  fs : FileSystem,
  path : String,
  scope : @Async.AsyncScope,
  format? : (@Observe.LogEntry) -> String,
) -> @Concurrent.Outcome[@Observe.Logger, PlatformError] noraise {
  let buffer : Array[String] = []
  let acquired = scope.acquire_release(
    "Platform.logger_to_file",
    () => fs.call("open", path, () => (fs.ops.open)(path, A, None)),
    (file, _exit) => {
      let mut flush_err : String? = None
      if !buffer.is_empty() {
        let sb = StringBuilder()
        for line in buffer {
          sb.write_string(line)
          sb.write_char('\n')
        }
        buffer.clear()
        let payload = @utf8.encode(sb.to_string()[:])
        match file.write_all(payload[:]) {
          Success(_) => ()
          Failure(err) | FailureWithCleanup(err, _) =>
            flush_err = Some(
              "flushing log file \{path} failed: \{err.message()}",
            )
          Interrupted(_) | InterruptedWithCleanup(_, _) =>
            flush_err = Some("flushing log file \{path} interrupted")
          Defect(d) =>
            flush_err = Some("flushing log file \{path} defected: \{d.message}")
        }
      }
      let close_err : String? = try {
        (file.backend.close)()
        None
      } catch {
        err => Some("closing \{path} failed: \{@debug.to_string(err)}")
      }
      match (flush_err, close_err) {
        (Some(fe), Some(ce)) => Err("\{fe}; \{ce}")
        (Some(fe), None) => Err(fe)
        (None, Some(ce)) => Err(ce)
        (None, None) => Ok(())
      }
    },
  )
  acquired.map(_file => {
    @Observe.Logger::from_sink(line => buffer.push(line), format?)
  })
}

///|
/// Load a `.env` file via `fs` and construct a pure `@Config.ConfigProvider` by
/// delegating parsing and optional variable expansion to `@Config` (Effect
/// `ConfigProvider.fromDotEnv`).
pub async fn config_provider_from_dot_env_file(
  fs : FileSystem,
  path~ : String = ".env",
  expand_variables~ : Bool = true,
  preserve_empty_strings~ : Bool = false,
) -> @Concurrent.Outcome[@Config.ConfigProvider, PlatformError] noraise {
  match fs.read_file_string(path) {
    Success(contents) =>
      Success(
        @Config.ConfigProvider::from_dot_env_contents(
          contents[:],
          expand_variables~,
          preserve_empty_strings~,
        ),
      )
    other => other.map(_ => @Config.ConfigProvider::from_entries([][:]))
  }
}

///|
/// Load a directory tree of files via `fs` (e.g. mounted Kubernetes secrets) into a pure
/// `@Config.ConfigProvider` where each file's relative path segments form the config path
/// and its trimmed UTF-8 content is the value (Effect `ConfigProvider.fromDir`).
pub async fn config_provider_from_dir(
  fs : FileSystem,
  root_path~ : String = "/",
) -> @Concurrent.Outcome[@Config.ConfigProvider, PlatformError] noraise {
  let p = Path::posix()
  let entries = match fs.read_directory(root_path, recursive=true) {
    Success(es) => es
    other => return other.map(_ => @Config.ConfigProvider::from_entries([][:]))
  }
  let pairs : Array[(String, String)] = []
  for rel in entries {
    let full = p.join([root_path, rel][:])
    match fs.stat(full) {
      Success(info) =>
        if info.file_type is File {
          match fs.read_file_string(full) {
            Success(text) => pairs.push((rel, text.trim().to_owned()))
            other =>
              return other.map(_ => @Config.ConfigProvider::from_entries([][:]))
          }
        }
      other =>
        return other.map(_ => @Config.ConfigProvider::from_entries([][:]))
    }
  }
  Success(@Config.ConfigProvider::from_entries(pairs[:], path_delim="/"))
}

///|
/// Host operating-system family used by `UserDirectories` path resolution.
#derive(Eq, @debug.Debug)
pub(all) enum HostPlatform {
  Linux
  MacOS
  Windows
}

///|
/// Detect the current host platform from `moonbitlang/core/async` (defaults to `Linux` on `js`).
pub fn HostPlatform::current() -> HostPlatform {
  host_platform_current()
}

///|
/// Parse a platform identifier (`"linux"`, `"darwin"` / `"macos"`, `"win32"` / `"windows"`).
pub fn HostPlatform::from_name(name : StringView) -> HostPlatform? {
  match name {
    "linux" => Some(Linux)
    "darwin" | "macos" => Some(MacOS)
    "win32" | "windows" => Some(Windows)
    _ => None
  }
}

///|
/// Service resolving standard per-user application directories (`home`, `config`, `data`,
/// `cache`, `state`) following XDG / macOS / Windows conventions (Effect
/// `persistence/UserDirectories`).
pub struct UserDirectories {
  priv platform : HostPlatform
  priv env_override : Map[String, String]?
}

///|
/// Construct a `UserDirectories` resolver for `platform` (defaults to the host platform)
/// using `env` when provided or `@env.get_env_vars()` on each call (Effect
/// `UserDirectories.make`).
pub fn UserDirectories::make(
  platform~ : HostPlatform = HostPlatform::current(),
  env? : Map[String, String],
) -> UserDirectories {
  { platform, env_override: env.map(m => m.copy()), }
}

///|
/// Construct a `UserDirectories` resolver from a platform name string, as Effect
/// `UserDirectories.make({ platform })`: `"win32"` uses the Windows rules, `"darwin"`
/// the macOS ones, and every other name (`"linux"`, `"freebsd"`, ...) the XDG ones.
pub fn UserDirectories::from_platform(
  platform : StringView,
  env? : Map[String, String],
) -> UserDirectories {
  UserDirectories::make(
    platform=HostPlatform::from_name(platform).unwrap_or(Linux),
    env?,
  )
}

///|
fn ud_is_absolute(platform : HostPlatform, path : String) -> Bool {
  match platform {
    Windows => {
      if path.has_prefix("\\") || path.has_prefix("/") {
        return true
      }
      let chars : Array[Char] = []
      for c in path {
        chars.push(c)
        if chars.length() >= 3 {
          break
        }
      }
      chars.length() >= 3 &&
      (
        (chars[0] >= 'a' && chars[0] <= 'z') ||
        (chars[0] >= 'A' && chars[0] <= 'Z')
      ) &&
      chars[1] == ':' &&
      (chars[2] == '\\' || chars[2] == '/')
    }
    Linux | MacOS => Path::posix().is_absolute(path)
  }
}

///|
fn ud_trim_trailing_seps(platform : HostPlatform, path : String) -> String {
  let chars : Array[Char] = []
  for c in path {
    chars.push(c)
  }
  let mut end = chars.length()
  while end > 0 {
    let c = chars[end - 1]
    let is_sep = match platform {
      Windows => c == '\\' || c == '/'
      Linux | MacOS => c == '/'
    }
    if is_sep {
      end -= 1
    } else {
      break
    }
  }
  let sb = StringBuilder()
  for i = 0; i < end; i = i + 1 {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn ud_join(
  platform : HostPlatform,
  base : String,
  segments : ArrayView[String],
) -> String {
  let sep = match platform {
    Windows => "\\"
    Linux | MacOS => "/"
  }
  let sb = StringBuilder()
  sb.write_string(ud_trim_trailing_seps(platform, base))
  for seg in segments {
    sb.write_string(sep)
    sb.write_string(seg)
  }
  sb.to_string()
}

///|
fn UserDirectories::read_env(self : UserDirectories, key : String) -> String? {
  let vars = match self.env_override {
    Some(m) => m
    None => @env.get_env_vars()
  }
  match vars.get(key) {
    Some(v) => if v.is_empty() { None } else { Some(v) }
    None => None
  }
}

///|
fn UserDirectories::home_var(self : UserDirectories) -> String {
  match self.platform {
    Windows => "USERPROFILE"
    Linux | MacOS => "HOME"
  }
}

///|
fn UserDirectories::not_found(
  self : UserDirectories,
  method_name : String,
) -> PlatformError {
  PlatformError::system_error(
    NotFound,
    module_name="UserDirectories",
    method_name~,
    description="\{self.home_var()} is not set",
  )
}

///|
/// Resolve the current user's home directory (`HOME` on POSIX, `USERPROFILE` on Windows).
pub fn UserDirectories::home(
  self : UserDirectories,
) -> String raise PlatformError {
  match self.read_env(self.home_var()) {
    Some(h) => h
    None => raise self.not_found("home")
  }
}

///|
fn UserDirectories::resolve_kind(
  self : UserDirectories,
  kind : String,
  xdg_var : String,
  app_name : StringView,
) -> String raise PlatformError {
  let app = app_name.to_owned()
  if self.read_env(xdg_var) is Some(xdg) && ud_is_absolute(self.platform, xdg) {
    return ud_join(self.platform, xdg, [app][:])
  }
  match self.platform {
    Windows => {
      let app_data_var = if kind == "config" || kind == "data" {
        "APPDATA"
      } else {
        "LOCALAPPDATA"
      }
      let base = match self.read_env(app_data_var) {
        Some(v) if ud_is_absolute(Windows, v) => v
        _ =>
          match self.read_env("USERPROFILE") {
            Some(home) =>
              ud_join(
                Windows,
                home,
                [
                  "AppData",
                  if kind == "config" || kind == "data" {
                    "Roaming"
                  } else {
                    "Local"
                  },
                ][:],
              )
            None => raise self.not_found(kind)
          }
      }
      if kind == "cache" {
        ud_join(Windows, base, [app, "Cache"][:])
      } else {
        ud_join(Windows, base, [app][:])
      }
    }
    MacOS =>
      match self.read_env("HOME") {
        Some(home) => {
          let sub = if kind == "cache" {
            "Caches"
          } else {
            "Application Support"
          }
          ud_join(MacOS, home, ["Library", sub, app][:])
        }
        None => raise self.not_found(kind)
      }
    Linux =>
      match self.read_env("HOME") {
        Some(home) => {
          let segs : Array[String] = match kind {
            "config" => [".config", app]
            "data" => [".local", "share", app]
            "cache" => [".cache", app]
            _ => [".local", "state", app]
          }
          ud_join(Linux, home, segs[:])
        }
        None => raise self.not_found(kind)
      }
  }
}

///|
/// Resolve the per-user configuration directory for `app_name`.
pub fn UserDirectories::config(
  self : UserDirectories,
  app_name : StringView,
) -> String raise PlatformError {
  self.resolve_kind("config", "XDG_CONFIG_HOME", app_name)
}

///|
/// Resolve the per-user persistent data directory for `app_name`.
pub fn UserDirectories::data(
  self : UserDirectories,
  app_name : StringView,
) -> String raise PlatformError {
  self.resolve_kind("data", "XDG_DATA_HOME", app_name)
}

///|
/// Resolve the per-user cache directory for `app_name`.
pub fn UserDirectories::cache(
  self : UserDirectories,
  app_name : StringView,
) -> String raise PlatformError {
  self.resolve_kind("cache", "XDG_CACHE_HOME", app_name)
}

///|
/// Resolve the per-user state directory for `app_name`.
pub fn UserDirectories::state(
  self : UserDirectories,
  app_name : StringView,
) -> String raise PlatformError {
  self.resolve_kind("state", "XDG_STATE_HOME", app_name)
}

///|
let user_directories_tag : @Layer.ServiceTag[UserDirectories] = @Layer.ServiceTag::new(
  "Platform.UserDirectories",
)

///|
/// The `@Layer.ServiceTag` under which `UserDirectories` is registered in a `@Layer.Context`.
pub fn UserDirectories::tag() -> @Layer.ServiceTag[UserDirectories] {
  user_directories_tag
}

///|
/// A layer providing this `UserDirectories` resolver under `UserDirectories::tag()`.
pub fn[E] UserDirectories::layer(self : UserDirectories) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(user_directories_tag, self)
}

///|
/// A layer providing `UserDirectories` for the host platform under `UserDirectories::tag()`.
pub fn[E] UserDirectories::layer_live() -> @Layer.Layer[E] {
  @Layer.Layer::sync(user_directories_tag, () => UserDirectories::make())
}

///|
/// A layer providing `UserDirectories` for an explicit `platform` (Effect
/// `UserDirectories.layerPlatform`).
pub fn[E] UserDirectories::layer_platform(
  platform : HostPlatform,
) -> @Layer.Layer[E] {
  @Layer.Layer::sync(user_directories_tag, () => {
    UserDirectories::make(platform~)
  })
}
