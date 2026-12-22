/// - **Overlay**: raii-async — Pluggable async KeyValueStore, prefix views, string-only adapter, typed codec store, and Layer providers.

///|
/// Error returned by `KeyValueStore` and `PersistedQueue` persistence operations.
#derive(Eq, @debug.Debug)
pub(all) enum StoreError {
  NotFound(String)
  CodecError(String)
  BackendError(String)
  /// An atomic update (`KeyValueStore::modify_atomic` or a persisted resilience
  /// primitive) lost its compare-and-set race more times than its retry budget allows.
  Conflict(String)
  Closed
}

///|
pub impl Show for StoreError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend StoreError with Show::{output, to_string}

///|
/// Pluggable asynchronous key-value persistence abstraction supporting in-memory
/// storage, custom external backends (SQLite/FS/Redis), and key-prefixed views.
///
/// ## Atomicity
///
/// Single-key `get` / `set` / `remove` are each atomic in every built-in backend, but a
/// read followed by a write (`modify`, `modify_bytes`, ...) is not: two writers can
/// interleave and one update is lost. For read-modify-write cycles shared between fibers,
/// instances or processes, use `compare_and_set` / `compare_and_set_bytes` (or the
/// `modify_atomic` retry loop built on them). `supports_atomic_compare_and_set` reports
/// whether the backend provides a native atomic compare-and-set:
///
/// - `KeyValueStore::memory()` and `layer_storage` are atomic within the process.
/// - `@Platform.key_value_store_file_system` is atomic across processes sharing the
///   directory (lock-file protocol; see its documentation).
/// - `prefix_view` inherits the parent's guarantee.
/// - `custom` / `make_string_only` are atomic only when given `compare_and_set`;
///   otherwise a documented **non-atomic** fallback (read, compare, write) is used.
pub struct KeyValueStore {
  priv get_fn : async (String) -> @Concurrent.Outcome[Bytes?, StoreError]
  priv set_fn : async (String, Bytes) -> @Concurrent.Outcome[Unit, StoreError]
  priv remove_fn : async (String) -> @Concurrent.Outcome[Bool, StoreError]
  priv keys_fn : async () -> @Concurrent.Outcome[Array[String], StoreError]
  priv clear_fn : async () -> @Concurrent.Outcome[Unit, StoreError]
  priv cas_fn : async (String, Bytes?, Bytes?) -> @Concurrent.Outcome[
    Bool,
    StoreError,
  ]
  priv atomic_cas : Bool
  // a backend's own locked read-modify-write; replaces the CAS retry loop
  priv modify_fn : (async (String, (Bytes?) -> Bytes?) -> @Concurrent.Outcome[
    Bytes?,
    StoreError,
  ])?
  // string-level overrides (the memory store remembers which values were
  // written as bytes and reads those back as Base64, like Effect's layerMemory)
  priv get_string_fn : (async (String) -> @Concurrent.Outcome[
    String?,
    StoreError,
  ])?
  priv set_string_fn : (async (String, String) -> @Concurrent.Outcome[
    Unit,
    StoreError,
  ])?
  priv clear_prefix_fn : (async (String) -> @Concurrent.Outcome[
    Unit,
    StoreError,
  ])?
  priv size_fn : (async () -> @Concurrent.Outcome[Int32, StoreError])?
}

///|
/// The non-atomic compare-and-set used by backends that provide none: read the key,
/// compare it with `expected`, then write `new_value` (or remove the key). Another
/// writer can slip in between the read and the write.
fn kv_fallback_cas(
  get_fn : async (String) -> @Concurrent.Outcome[Bytes?, StoreError],
  set_fn : async (String, Bytes) -> @Concurrent.Outcome[Unit, StoreError],
  remove_fn : async (String) -> @Concurrent.Outcome[Bool, StoreError],
) -> async (String, Bytes?, Bytes?) -> @Concurrent.Outcome[Bool, StoreError] {
  async fn(key, expected, new_value) {
    let current = match get_fn(key) {
      Success(v) => v
      other => return other.map(_ => false)
    }
    if current != expected {
      return Success(false)
    }
    match new_value {
      Some(v) => set_fn(key, v).map(_ => true)
      None =>
        match current {
          None => Success(true)
          Some(_) => remove_fn(key).map(_ => true)
        }
    }
  }
}

///|
async fn[A] run_store_op(
  op_name : String,
  f : async () -> @Concurrent.Outcome[A, StoreError],
) -> @Concurrent.Outcome[A, StoreError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("\{op_name} cancelled before start"),
    )
  }
  match
    (@async.handle_cancellation(() => f()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Failure(
            StoreError::BackendError(
              "\{op_name} raised: \{@debug.to_string(err)}",
            ),
          ),
        )
    }) {
    Some(out) => out
    None =>
      @Concurrent.Outcome::Interrupted(UserRequested("\{op_name} cancelled"))
  }
}

///|
/// Construct a `KeyValueStore` backed by an in-memory hash map.
pub fn KeyValueStore::memory() -> KeyValueStore {
  let data : Map[String, Bytes] = Map([])
  // keys whose value was written as bytes: `get` reads them back as Base64
  let binary : Map[String, Bool] = Map([])
  {
    get_fn: key => @Concurrent.Outcome::Success(data.get(key)),
    set_fn: (key, value) => {
      data[key] = value
      binary[key] = true
      @Concurrent.Outcome::Success(())
    },
    remove_fn: key => {
      ignore(binary.remove(key))
      match data.get(key) {
        Some(_) => {
          ignore(data.remove(key))
          @Concurrent.Outcome::Success(true)
        }
        None => @Concurrent.Outcome::Success(false)
      }
    },
    keys_fn: () => {
      let out : Array[String] = []
      data.each((k, _v) => out.push(k))
      @Concurrent.Outcome::Success(out)
    },
    clear_fn: () => {
      data.clear()
      binary.clear()
      @Concurrent.Outcome::Success(())
    },
    get_string_fn: Some(key => {
      match data.get(key) {
        None => @Concurrent.Outcome::Success(None)
        Some(bytes) =>
          if binary.get(key) is Some(true) {
            @Concurrent.Outcome::Success(Some(@base64.encode(bytes)))
          } else {
            kv_decode_utf8(key, bytes)
          }
      }
    }),
    set_string_fn: Some((key, value) => {
      data[key] = @utf8.encode(value)
      binary[key] = false
      @Concurrent.Outcome::Success(())
    }),
    // Synchronous: nothing can run between the comparison and the write.
    cas_fn: (key, expected, new_value) => {
      if data.get(key) != expected {
        return @Concurrent.Outcome::Success(false)
      }
      match new_value {
        Some(v) => {
          data[key] = v
          ignore(binary.remove(key))
        }
        None => {
          ignore(data.remove(key))
          ignore(binary.remove(key))
        }
      }
      @Concurrent.Outcome::Success(true)
    },
    atomic_cas: true,
    modify_fn: None,
    clear_prefix_fn: None,
    size_fn: None,
  }
}

///|
/// Construct a `KeyValueStore` backed by custom asynchronous backend closures
/// (e.g., SQLite, filesystem, or Redis adapters).
///
/// `compare_and_set(key, expected, new_value)` must atomically replace the value at
/// `key` with `new_value` (`None` removes it) when the current value equals
/// `expected` (`None` = absent), returning whether it did (for example SQL
/// `UPDATE ... WHERE value = ?` or a Redis script). When it is omitted, the store
/// falls back to a read-compare-write sequence that is **not atomic**, and
/// `supports_atomic_compare_and_set()` returns `false`.
///
/// `modify_atomic(key, f)`, when given, is the backend's own atomic
/// read-modify-write: it applies `f` exactly once to the current value under
/// exclusive access to `key`, stores `Some(b)` (`None` removes the key; a
/// result equal to the current value writes nothing) and returns the committed
/// value. `modify_atomic`/`modify_bytes_atomic` then use it instead of the
/// compare-and-set retry loop, so concurrent writers of a hot key queue for the
/// key instead of retrying lost races.
#alias(make)
pub fn KeyValueStore::custom(
  get~ : async (String) -> @Concurrent.Outcome[Bytes?, StoreError],
  set~ : async (String, Bytes) -> @Concurrent.Outcome[Unit, StoreError],
  remove~ : async (String) -> @Concurrent.Outcome[Bool, StoreError],
  keys~ : async () -> @Concurrent.Outcome[Array[String], StoreError],
  clear~ : async () -> @Concurrent.Outcome[Unit, StoreError],
  compare_and_set? : async (String, Bytes?, Bytes?) -> @Concurrent.Outcome[
    Bool,
    StoreError,
  ],
  modify_atomic? : async (String, (Bytes?) -> Bytes?) -> @Concurrent.Outcome[
    Bytes?,
    StoreError,
  ],
  get_string? : async (String) -> @Concurrent.Outcome[String?, StoreError],
  set_string? : async (String, String) -> @Concurrent.Outcome[Unit, StoreError],
  clear_prefix? : async (String) -> @Concurrent.Outcome[Unit, StoreError],
  size? : async () -> @Concurrent.Outcome[Int32, StoreError],
) -> KeyValueStore {
  let (cas_fn, atomic_cas) = match compare_and_set {
    Some(f) => (f, true)
    None => (kv_fallback_cas(get, set, remove), false)
  }
  {
    get_fn: get,
    set_fn: set,
    remove_fn: remove,
    keys_fn: keys,
    clear_fn: clear,
    cas_fn,
    atomic_cas,
    modify_fn: modify_atomic,
    get_string_fn: get_string,
    set_string_fn: set_string,
    clear_prefix_fn: clear_prefix,
    size_fn: size,
  }
}

///|
/// Whether `compare_and_set` is natively atomic for this store (see the
/// `KeyValueStore` "Atomicity" notes). `false` means the non-atomic
/// read-compare-write fallback is in use, so concurrent writers can lose updates.
pub fn KeyValueStore::supports_atomic_compare_and_set(
  self : KeyValueStore,
) -> Bool {
  self.atomic_cas
}

///|
/// Atomically replace the raw bytes at `key` with `new_value` (`None` removes the
/// key) if and only if its current value equals `expected` (`None` = the key is
/// absent). Returns `Success(true)` when the swap happened and `Success(false)` when
/// the current value differed (nothing is written). Values are compared byte for byte,
/// so a value that changed and changed back is indistinguishable from an unchanged one.
/// Atomic only when `supports_atomic_compare_and_set()` is `true`.
pub async fn KeyValueStore::compare_and_set_bytes(
  self : KeyValueStore,
  key : String,
  expected~ : Bytes?,
  new_value~ : Bytes?,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  run_store_op("KeyValueStore::compare_and_set_bytes", () => {
    (self.cas_fn)(key, expected, new_value)
  })
}

///|
/// UTF-8 form of `compare_and_set_bytes`: atomically replace the value at `key` with
/// `new_value` (`None` removes it) only if it currently equals `expected` (`None` =
/// absent), returning whether the swap happened.
pub async fn KeyValueStore::compare_and_set(
  self : KeyValueStore,
  key : String,
  expected~ : String?,
  new_value~ : String?,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  self.compare_and_set_bytes(
    key,
    expected=expected.map(s => @utf8.encode(s)),
    new_value=new_value.map(s => @utf8.encode(s)),
  )
}

///|
/// Wait before retrying a lost compare-and-set race: yield for the first attempts,
/// then back off exponentially (1 ms doubling to 32 ms). Returns `false` when the
/// caller was cancelled while waiting.
async fn kv_cas_backoff(attempt : Int32) -> Bool noraise {
  if @async.is_being_cancelled() {
    return false
  }
  let waited : Unit? = @async.handle_cancellation(() => {
    if attempt < 2 {
      @async.pause()
    } else {
      let shift = if attempt - 2 > 5 { 5 } else { attempt - 2 }
      @async.sleep(1 << shift)
    }
  }) catch {
    _ => None
  }
  waited is Some(_)
}

///|
/// Default retry budget of `modify_atomic` / `modify_bytes_atomic`.
const KV_DEFAULT_CAS_ATTEMPTS : Int32 = 100

///|
/// Atomically apply `f` to the raw bytes at `key` with a compare-and-set retry loop:
/// read the value, compute `f(current)` (`Some(b)` stores `b`; `None` removes the
/// key), and commit only if the value is still `current`, retrying otherwise. `f` may
/// therefore run several times and must be pure. Returns the committed value, or
/// `Failure(Conflict(_))` after `max_attempts` lost races (default 100, minimum 1).
/// Linearizable when `supports_atomic_compare_and_set()` is `true`. A backend
/// with its own locked read-modify-write (`custom(modify_atomic=...)`, such as
/// the file-system store) runs `f` once under the key's lock instead.
pub async fn KeyValueStore::modify_bytes_atomic(
  self : KeyValueStore,
  key : String,
  f : (Bytes?) -> Bytes?,
  max_attempts~ : Int32 = KV_DEFAULT_CAS_ATTEMPTS,
) -> @Concurrent.Outcome[Bytes?, StoreError] noraise {
  if self.modify_fn is Some(m) {
    return run_store_op("KeyValueStore::modify_bytes_atomic", () => m(key, f))
  }
  let attempts = if max_attempts < 1 { 1 } else { max_attempts }
  for attempt in 0..<attempts {
    let current = match self.get_bytes(key) {
      Success(v) => v
      other => return other
    }
    let next = f(current)
    if next == current {
      return Success(next)
    }
    match self.compare_and_set_bytes(key, expected=current, new_value=next) {
      Success(true) => return Success(next)
      Success(false) =>
        if !kv_cas_backoff(attempt) {
          return Interrupted(
            UserRequested("KeyValueStore::modify_bytes_atomic cancelled"),
          )
        }
      other => return other.map(_ => next)
    }
  }
  Failure(
    StoreError::Conflict(
      "KeyValueStore::modify_bytes_atomic: key '\{key}' changed concurrently \{attempts} times in a row",
    ),
  )
}

///|
/// Atomically apply `f` to the UTF-8 value at `key` with a compare-and-set retry
/// loop (see `modify_bytes_atomic`): `Some(v)` stores `v`, `None` removes the key.
/// `f` may run several times and must be pure. Returns the committed value, a
/// `CodecError` if the stored bytes are not UTF-8, or `Conflict` after
/// `max_attempts` lost races.
pub async fn KeyValueStore::modify_atomic(
  self : KeyValueStore,
  key : String,
  f : (String?) -> String?,
  max_attempts~ : Int32 = KV_DEFAULT_CAS_ATTEMPTS,
) -> @Concurrent.Outcome[String?, StoreError] noraise {
  let codec_error : Ref[StoreError?] = Ref(None)
  let last_next : Ref[String?] = Ref(None)
  let out = self.modify_bytes_atomic(
    key,
    cur => {
      codec_error.val = None
      last_next.val = None
      let decoded : String? = match cur {
        None => None
        Some(bytes) =>
          try @utf8.decode(bytes) catch {
            err => {
              codec_error.val = Some(
                StoreError::CodecError(
                  "UTF-8 decode failed for key '\{key}': \{@debug.to_string(err)}",
                ),
              )
              return cur
            }
          } noraise {
            s => Some(s)
          }
      }
      let next = f(decoded)
      last_next.val = next
      next.map(s => @utf8.encode(s))
    },
    max_attempts~,
  )
  if codec_error.val is Some(e) {
    return Failure(e)
  }
  out.map(_ => last_next.val)
}

///|
/// Retrieve the raw `Bytes` stored under `key`, or `None` if absent.
#alias(get_uint8_array)
pub async fn KeyValueStore::get_bytes(
  self : KeyValueStore,
  key : String,
) -> @Concurrent.Outcome[Bytes?, StoreError] noraise {
  run_store_op("KeyValueStore::get_bytes", () => (self.get_fn)(key))
}

///|
/// Store raw `Bytes` under `key`, overwriting any existing value.
pub async fn KeyValueStore::set_bytes(
  self : KeyValueStore,
  key : String,
  value : Bytes,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  run_store_op("KeyValueStore::set_bytes", () => (self.set_fn)(key, value))
}

///|
/// Retrieve the UTF-8 string value stored under `key`, or `None` if absent.
/// Returns `StoreError::CodecError` if the stored bytes are not valid UTF-8. Like
/// Effect's `layerMemory`, the memory store returns a value written with
/// `set_bytes` as its Base64 text.
pub async fn KeyValueStore::get(
  self : KeyValueStore,
  key : String,
) -> @Concurrent.Outcome[String?, StoreError] noraise {
  if self.get_string_fn is Some(f) {
    return run_store_op("KeyValueStore::get", () => f(key))
  }
  self
  .get_bytes(key)
  .flat_map(opt => {
    match opt {
      None => @Concurrent.Outcome::Success(None)
      Some(bytes) => kv_decode_utf8(key, bytes)
    }
  })
}

///|
fn kv_decode_utf8(
  key : String,
  bytes : Bytes,
) -> @Concurrent.Outcome[String?, StoreError] {
  try @utf8.decode(bytes) catch {
    err =>
      @Concurrent.Outcome::Failure(
        StoreError::CodecError(
          "UTF-8 decode failed for key '\{key}': \{@debug.to_string(err)}",
        ),
      )
  } noraise {
    decoded => @Concurrent.Outcome::Success(Some(decoded))
  }
}

///|
/// Encode `value` as UTF-8 and store it under `key`.
pub async fn KeyValueStore::set(
  self : KeyValueStore,
  key : String,
  value : String,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  if self.set_string_fn is Some(f) {
    return run_store_op("KeyValueStore::set", () => f(key, value))
  }
  let encoded = @utf8.encode(value)
  self.set_bytes(key, encoded)
}

///|
/// Remove `key` from the store, returning `true` if an entry existed.
pub async fn KeyValueStore::remove(
  self : KeyValueStore,
  key : String,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  run_store_op("KeyValueStore::remove", () => (self.remove_fn)(key))
}

///|
/// Return `true` if `key` currently exists in the store.
pub async fn KeyValueStore::has(
  self : KeyValueStore,
  key : String,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  self.get_bytes(key).map(opt => opt is Some(_))
}

///|
/// Return all keys currently stored in this `KeyValueStore`.
pub async fn KeyValueStore::keys(
  self : KeyValueStore,
) -> @Concurrent.Outcome[Array[String], StoreError] noraise {
  run_store_op("KeyValueStore::keys", () => (self.keys_fn)())
}

///|
/// Return the number of keys currently stored in this `KeyValueStore`.
pub async fn KeyValueStore::size(
  self : KeyValueStore,
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  if self.size_fn is Some(f) {
    run_store_op("KeyValueStore::size", f)
  } else {
    self.keys().map(ks => ks.length())
  }
}

///|
/// Return `true` if this `KeyValueStore` contains zero entries.
pub async fn KeyValueStore::is_empty(
  self : KeyValueStore,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  self.size().map(n => n == 0)
}

///|
/// Remove all entries from this `KeyValueStore` (scoped to the prefix if this is a `prefix_view`).
pub async fn KeyValueStore::clear(
  self : KeyValueStore,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  run_store_op("KeyValueStore::clear", () => (self.clear_fn)())
}

///|
/// Remove all entries whose keys start with `prefix`.
/// Invokes a custom `clear_prefix` handler when provided (matching Effect `KeyValueStore.make`
/// option override semantics); otherwise delegates to `clear()` when `prefix` is empty.
pub async fn KeyValueStore::clear_prefix(
  self : KeyValueStore,
  prefix : String,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  if self.clear_prefix_fn is Some(f) {
    run_store_op("KeyValueStore::clear_prefix", () => f(prefix))
  } else if prefix.is_empty() {
    self.clear()
  } else {
    self.prefix_view(prefix).clear()
  }
}

///|
/// Read the current UTF-8 value at `key`, apply `f`, and persist the resulting
/// value (`Some(v)` stores `v`; `None` removes `key`), returning the new value.
pub async fn KeyValueStore::modify(
  self : KeyValueStore,
  key : String,
  f : (String?) -> String?,
) -> @Concurrent.Outcome[String?, StoreError] noraise {
  match self.get(key) {
    Success(cur) => {
      let next = f(cur)
      match next {
        Some(v) => self.set(key, v).map(_ => Some(v))
        None =>
          match cur {
            None => @Concurrent.Outcome::Success(None)
            Some(_) => self.remove(key).map(_ => None)
          }
      }
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}

///|
/// Update an existing UTF-8 value at `key` using `f`, leaving the store untouched and
/// returning `Success(None)` when `key` does not exist (Effect `KeyValueStore.modify` parity).
pub async fn KeyValueStore::modify_if_present(
  self : KeyValueStore,
  key : String,
  f : (String) -> String,
) -> @Concurrent.Outcome[String?, StoreError] noraise {
  match self.get(key) {
    Success(Some(cur)) => {
      let next = f(cur)
      self.set(key, next).map(_ => Some(next))
    }
    Success(None) => @Concurrent.Outcome::Success(None)
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}

///|
/// Read the current raw `Bytes` at `key`, apply `f`, and persist the resulting
/// bytes (`Some(b)` stores `b`; `None` removes `key`), returning the new value.
#alias(modify_uint8_array)
pub async fn KeyValueStore::modify_bytes(
  self : KeyValueStore,
  key : String,
  f : (Bytes?) -> Bytes?,
) -> @Concurrent.Outcome[Bytes?, StoreError] noraise {
  match self.get_bytes(key) {
    Success(cur) => {
      let next = f(cur)
      match next {
        Some(v) => self.set_bytes(key, v).map(_ => Some(v))
        None =>
          match cur {
            None => @Concurrent.Outcome::Success(None)
            Some(_) => self.remove(key).map(_ => None)
          }
      }
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}

///|
/// Update existing raw `Bytes` at `key` using `f`, leaving the store untouched and
/// returning `Success(None)` when `key` does not exist (Effect `modifyUint8Array` parity).
pub async fn KeyValueStore::modify_bytes_if_present(
  self : KeyValueStore,
  key : String,
  f : (Bytes) -> Bytes,
) -> @Concurrent.Outcome[Bytes?, StoreError] noraise {
  match self.get_bytes(key) {
    Success(Some(cur)) => {
      let next = f(cur)
      self.set_bytes(key, next).map(_ => Some(next))
    }
    Success(None) => @Concurrent.Outcome::Success(None)
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}

///|
/// Return a namespaced `KeyValueStore` view that prepends `prefix` to all keys
/// on read/write/remove, strips `prefix` from `keys()`, and only deletes matching
/// prefixed keys on `clear()`.
#alias(prefix)
pub fn KeyValueStore::prefix_view(
  self : KeyValueStore,
  prefix : String,
) -> KeyValueStore {
  if prefix.is_empty() {
    return self
  }
  let parent = self
  {
    get_fn: async fn(key) { parent.get_bytes(prefix + key) },
    set_fn: async fn(key, value) { parent.set_bytes(prefix + key, value) },
    get_string_fn: Some(async fn(key) { parent.get(prefix + key) }),
    set_string_fn: Some(async fn(key, value) { parent.set(prefix + key, value) }),
    remove_fn: async fn(key) { parent.remove(prefix + key) },
    keys_fn: async fn() {
      parent
      .keys()
      .map(all_keys => {
        let out : Array[String] = []
        for k in all_keys {
          if k.strip_prefix(prefix) is Some(rest) {
            out.push(rest.to_owned())
          }
        }
        out
      })
    },
    clear_fn: async fn() {
      match parent.keys() {
        Success(all_keys) => {
          for k in all_keys {
            if k.has_prefix(prefix) {
              match parent.remove(k) {
                Success(_) => ()
                Failure(e) => return Failure(e)
                FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
                Interrupted(r) => return Interrupted(r)
                InterruptedWithCleanup(r, cfs) =>
                  return InterruptedWithCleanup(r, cfs)
                Defect(d) => return Defect(d)
              }
            }
          }
          @Concurrent.Outcome::Success(())
        }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
        Defect(d) => Defect(d)
      }
    },
    cas_fn: async fn(key, expected, new_value) {
      parent.compare_and_set_bytes(prefix + key, expected~, new_value~)
    },
    atomic_cas: parent.atomic_cas,
    modify_fn: match parent.modify_fn {
      Some(m) => Some(async fn(key, f) { m(prefix + key, f) })
      None => None
    },
    clear_prefix_fn: match parent.clear_prefix_fn {
      Some(f) => Some(async fn(sub) { f(prefix + sub) })
      None => None
    },
    size_fn: None,
  }
}

///|
fn kv_hex_digit(n : Int32) -> Char {
  match n {
    0 => '0'
    1 => '1'
    2 => '2'
    3 => '3'
    4 => '4'
    5 => '5'
    6 => '6'
    7 => '7'
    8 => '8'
    9 => '9'
    10 => 'a'
    11 => 'b'
    12 => 'c'
    13 => 'd'
    14 => 'e'
    _ => 'f'
  }
}

///|
fn kv_hex_nibble(cu : UInt16) -> Int32? {
  let code = cu.to_int()
  if code >= 48 && code <= 57 {
    Some(code - 48)
  } else if code >= 97 && code <= 102 {
    Some(code - 97 + 10)
  } else if code >= 65 && code <= 70 {
    Some(code - 65 + 10)
  } else {
    None
  }
}

///|
fn kv_bytes_to_hex(bytes : Bytes) -> String {
  let len = bytes.length()
  let buf = StringBuilder(capacity=len * 2)
  for i in 0..<len {
    let b = bytes[i].to_int()
    buf.write_char(kv_hex_digit((b >> 4) & 0xF))
    buf.write_char(kv_hex_digit(b & 0xF))
  }
  buf.to_string()
}

///|
fn kv_hex_to_bytes(hex : StringView) -> Bytes? {
  let len = hex.length()
  if len % 2 != 0 {
    return None
  }
  let out_len = len / 2
  let arr : Array[Byte] = Array(capacity=out_len)
  let mut i = 0
  while i < len {
    let hi = match kv_hex_nibble(hex.code_unit_at(i)) {
      Some(v) => v
      None => return None
    }
    let lo = match kv_hex_nibble(hex.code_unit_at(i + 1)) {
      Some(v) => v
      None => return None
    }
    arr.push(((hi << 4) | lo).to_byte())
    i = i + 2
  }
  Some(Bytes::from_array(arr[:]))
}

///|
/// Retrieve multiple UTF-8 string values for `keys` in input order, returning `(key, value?)` pairs.
pub async fn KeyValueStore::get_many(
  self : KeyValueStore,
  keys : ArrayView[String],
) -> @Concurrent.Outcome[Array[(String, String?)], StoreError] noraise {
  let out : Array[(String, String?)] = Array(capacity=keys.length())
  for k in keys {
    match self.get(k) {
      Success(v) => out.push((k, v))
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(out)
}

///|
/// Encode and store all `(key, value)` UTF-8 entries in `entries` sequentially.
pub async fn KeyValueStore::set_many(
  self : KeyValueStore,
  entries : ArrayView[(String, String)],
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  for entry in entries {
    let (k, v) = entry
    match self.set(k, v) {
      Success(_) => ()
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(())
}

///|
/// Remove all `keys` from this store, returning the number of keys that existed and were removed.
pub async fn KeyValueStore::remove_many(
  self : KeyValueStore,
  keys : ArrayView[String],
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  let mut removed = 0
  for k in keys {
    match self.remove(k) {
      Success(existed) => if existed { removed = removed + 1 }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(removed)
}

///|
/// Export all entries in this store as a deterministic JSON object string mapping each key
/// to its lowercase hex-encoded raw `Bytes` value, preserving arbitrary binary data losslessly.
pub async fn KeyValueStore::export_json(
  self : KeyValueStore,
) -> @Concurrent.Outcome[String, StoreError] noraise {
  let ks = match self.keys() {
    Success(ks) => ks
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
    Defect(d) => return Defect(d)
  }
  ks.sort()
  let obj : Map[String, @json.Json] = Map([])
  for k in ks {
    match self.get_bytes(k) {
      Success(Some(bs)) => obj[k] = @json.Json::string(kv_bytes_to_hex(bs))
      Success(None) => ()
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(@json.Json::object(obj).stringify())
}

///|
/// Parse a JSON object string produced by `export_json`, hex-decode each entry into raw `Bytes`,
/// and write all entries into this store. Returns the number of imported entries, or
/// `StoreError::CodecError` if the JSON or any hex payload is invalid (without partial writes).
pub async fn KeyValueStore::import_json(
  self : KeyValueStore,
  json_str : StringView,
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  let parsed = @json.parse(json_str) catch {
    err =>
      return @Concurrent.Outcome::Failure(
        StoreError::CodecError(
          "invalid JSON in KeyValueStore::import_json: \{@debug.to_string(err)}",
        ),
      )
  }
  let obj = match parsed {
    Object(m) => m
    _ =>
      return @Concurrent.Outcome::Failure(
        StoreError::CodecError(
          "KeyValueStore::import_json expects a JSON object",
        ),
      )
  }
  let decoded : Array[(String, Bytes)] = []
  let mut decode_err : String? = None
  obj.each((k, v) => {
    if decode_err is None {
      match v {
        String(hex_str) =>
          match kv_hex_to_bytes(hex_str[:]) {
            Some(bs) => decoded.push((k, bs))
            None =>
              decode_err = Some(
                "invalid hex value for key '\{k}' in KeyValueStore::import_json",
              )
          }
        _ =>
          decode_err = Some(
            "expected hex string value for key '\{k}' in KeyValueStore::import_json",
          )
      }
    }
  })
  if decode_err is Some(msg) {
    return @Concurrent.Outcome::Failure(StoreError::CodecError(msg))
  }
  let mut imported = 0
  for pair in decoded {
    let (k, bs) = pair
    // Text values are restored as text so `get` reads them back unchanged.
    let written = try @utf8.decode(bs) catch {
      _ => self.set_bytes(k, bs)
    } noraise {
      text => self.set(k, text)
    }
    match written {
      Success(_) => imported = imported + 1
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(imported)
}

///|
const KV_BINARY_HEX_PREFIX : String = "__mbt_kv_hex__:"

///|
/// Encode raw bytes for a string-only backend: valid UTF-8 verbatim, anything else
/// (or text that would be mistaken for the binary marker) hex-encoded behind the marker.
/// Deterministic, so equal bytes always map to equal strings (compare-and-set relies on it).
fn kv_bytes_to_backend_string(value : Bytes) -> String {
  try @utf8.decode(value) catch {
    _ => KV_BINARY_HEX_PREFIX + kv_bytes_to_hex(value)
  } noraise {
    s =>
      if s.has_prefix(KV_BINARY_HEX_PREFIX) {
        KV_BINARY_HEX_PREFIX + kv_bytes_to_hex(value)
      } else {
        s
      }
  }
}

///|
/// Adapt a string-only asynchronous backing store into a full `KeyValueStore`.
/// Valid UTF-8 values are stored verbatim as strings, while arbitrary non-UTF-8
/// binary payloads are hex-encoded with an internal marker so `get_bytes` / `set_bytes`
/// round-trip losslessly. `compare_and_set` (string form of
/// `KeyValueStore::custom`'s) makes compare-and-set atomic; without it the
/// non-atomic fallback is used.
pub fn KeyValueStore::make_string_only(
  get~ : async (String) -> @Concurrent.Outcome[String?, StoreError],
  set~ : async (String, String) -> @Concurrent.Outcome[Unit, StoreError],
  remove~ : async (String) -> @Concurrent.Outcome[Bool, StoreError],
  keys~ : async () -> @Concurrent.Outcome[Array[String], StoreError],
  clear~ : async () -> @Concurrent.Outcome[Unit, StoreError],
  compare_and_set? : async (String, String?, String?) -> @Concurrent.Outcome[
    Bool,
    StoreError,
  ],
) -> KeyValueStore {
  let cas : (async (String, Bytes?, Bytes?) -> @Concurrent.Outcome[
    Bool,
    StoreError,
  ])? = compare_and_set.map(f => {
    async fn(key, expected, new_value) {
      f(
        key,
        expected.map(kv_bytes_to_backend_string),
        new_value.map(kv_bytes_to_backend_string),
      )
    }
  })
  KeyValueStore::custom(
    compare_and_set?=cas,
    get=async fn(key) {
      get(key).flat_map(opt => {
        match opt {
          None => @Concurrent.Outcome::Success(None)
          Some(raw) =>
            match raw.strip_prefix(KV_BINARY_HEX_PREFIX) {
              Some(hex_view) =>
                match kv_hex_to_bytes(hex_view) {
                  Some(bs) => @Concurrent.Outcome::Success(Some(bs))
                  None =>
                    @Concurrent.Outcome::Failure(
                      StoreError::CodecError(
                        "invalid encoded binary payload for key '\{key}'",
                      ),
                    )
                }
              None => @Concurrent.Outcome::Success(Some(@utf8.encode(raw)))
            }
        }
      })
    },
    set=async fn(key, value) { set(key, kv_bytes_to_backend_string(value)) },
    remove~,
    keys~,
    clear~,
  )
}

///|
let kv_store_service_tag : @Layer.ServiceTag[KeyValueStore] = @Layer.ServiceTag::new(
  "opraying/concurrent/Persistence/KeyValueStore",
)

///|
/// Return the canonical `@Layer.ServiceTag[KeyValueStore]` used by `KeyValueStore::layer`
/// and `KeyValueStore::layer_memory`.
pub fn KeyValueStore::tag() -> @Layer.ServiceTag[KeyValueStore] {
  kv_store_service_tag
}

///|
/// Construct a `@Layer.Layer[E]` providing a fresh in-memory `KeyValueStore`.
pub fn[E] KeyValueStore::layer_memory(
  tag? : @Layer.ServiceTag[KeyValueStore],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(kv_store_service_tag)
  @Layer.Layer::sync(resolved, () => KeyValueStore::memory())
}

///|
/// Construct a `@Layer.Layer[E]` providing an existing `KeyValueStore` instance.
pub fn[E] KeyValueStore::layer(
  store : KeyValueStore,
  tag? : @Layer.ServiceTag[KeyValueStore],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(kv_store_service_tag)
  @Layer.Layer::succeed(resolved, store)
}

///|
/// Build a `@Layer.Layer[E]` adapting a synchronous string key-value storage backend
/// (such as Web Storage `localStorage` / `sessionStorage` or an in-process map) into a
/// full `KeyValueStore` (Effect `KeyValueStore.layerStorage` parity). The callbacks are
/// synchronous, so `compare_and_set` is atomic within this process (not across
/// browser tabs or processes sharing the storage).
pub fn[E] KeyValueStore::layer_storage(
  get~ : (String) -> String?,
  set~ : (String, String) -> Unit,
  remove~ : (String) -> Unit,
  clear~ : () -> Unit,
  keys~ : () -> Array[String],
  tag? : @Layer.ServiceTag[KeyValueStore],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(kv_store_service_tag)
  @Layer.Layer::sync(resolved, () => {
    KeyValueStore::make_string_only(
      get=key => @Concurrent.Outcome::Success(get(key)),
      set=(key, value) => {
        set(key, value)
        @Concurrent.Outcome::Success(())
      },
      remove=key => {
        let existed = get(key) is Some(_)
        remove(key)
        @Concurrent.Outcome::Success(existed)
      },
      keys=() => @Concurrent.Outcome::Success(keys()),
      clear=() => {
        clear()
        @Concurrent.Outcome::Success(())
      },
      compare_and_set=(key, expected, new_value) => {
        let current = get(key)
        if current != expected {
          return @Concurrent.Outcome::Success(false)
        }
        match new_value {
          Some(v) => set(key, v)
          None => if current is Some(_) { remove(key) }
        }
        @Concurrent.Outcome::Success(true)
      },
    )
  })
}

///|
/// Codec-backed typed view over a `KeyValueStore`, providing typed `get`, `set`,
/// `modify`, and key-prefixed views without requiring a separate schema runtime.
pub struct TypedKeyValueStore[A] {
  priv store : KeyValueStore
  priv encode : (A) -> Result[String, String]
  priv decode : (String) -> Result[A, String]
}

///|
/// Wrap this `KeyValueStore` in a codec-backed `TypedKeyValueStore[A]`.
#alias(to_typed_store)
pub fn[A] KeyValueStore::for_codec(
  self : KeyValueStore,
  encode~ : (A) -> String,
  decode~ : (String) -> Result[A, String],
) -> TypedKeyValueStore[A] {
  { store: self, encode: v => Ok(encode(v)), decode, }
}

///|
/// Wrap this `KeyValueStore` in a schema-validated `TypedKeyValueStore[A]` that
/// encodes and decodes JSON strings via `schema`, mapping `@Schema.Issue` errors
/// into `StoreError::CodecError` (Effect `KeyValueStore.toSchemaStore` parity).
pub fn[A] KeyValueStore::to_schema_store(
  self : KeyValueStore,
  schema : @Schema.Schema[A],
) -> TypedKeyValueStore[A] {
  {
    store: self,
    encode: value => {
      schema.encode_json_string_result(value).map_err(issue => issue.format())
    },
    decode: raw => {
      schema.decode_json_string_result(raw).map_err(issue => issue.format())
    },
  }
}

///|
/// Retrieve and decode the typed value stored under `key`, or `None` if absent.
pub async fn[A] TypedKeyValueStore::get(
  self : TypedKeyValueStore[A],
  key : String,
) -> @Concurrent.Outcome[A?, StoreError] noraise {
  self.store
  .get(key)
  .flat_map(opt => {
    match opt {
      None => @Concurrent.Outcome::Success(None)
      Some(raw) =>
        match (self.decode)(raw) {
          Ok(v) => @Concurrent.Outcome::Success(Some(v))
          Err(msg) =>
            @Concurrent.Outcome::Failure(
              StoreError::CodecError(
                "TypedKeyValueStore::get failed for key '\{key}': \{msg}",
              ),
            )
        }
    }
  })
}

///|
/// Encode and store `value` under `key`.
pub async fn[A] TypedKeyValueStore::set(
  self : TypedKeyValueStore[A],
  key : String,
  value : A,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  match (self.encode)(value) {
    Ok(encoded) => self.store.set(key, encoded)
    Err(msg) =>
      @Concurrent.Outcome::Failure(
        StoreError::CodecError(
          "TypedKeyValueStore::set failed for key '\{key}': \{msg}",
        ),
      )
  }
}

///|
/// Read the current typed value at `key`, apply `f`, and persist the resulting
/// value (`Some(v)` stores `v`; `None` removes `key`), returning the new value.
pub async fn[A] TypedKeyValueStore::modify(
  self : TypedKeyValueStore[A],
  key : String,
  f : (A?) -> A?,
) -> @Concurrent.Outcome[A?, StoreError] noraise {
  match self.get(key) {
    Success(cur) => {
      let next = f(cur)
      match next {
        Some(v) => self.set(key, v).map(_ => Some(v))
        None =>
          match cur {
            None => @Concurrent.Outcome::Success(None)
            Some(_) => self.store.remove(key).map(_ => None)
          }
      }
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}

///|
/// Update an existing typed value at `key` using `f`, leaving the store untouched and
/// returning `Success(None)` when `key` does not exist (Effect `SchemaStore.modify` parity).
pub async fn[A] TypedKeyValueStore::modify_if_present(
  self : TypedKeyValueStore[A],
  key : String,
  f : (A) -> A,
) -> @Concurrent.Outcome[A?, StoreError] noraise {
  match self.get(key) {
    Success(Some(cur)) => {
      let next = f(cur)
      self.set(key, next).map(_ => Some(next))
    }
    Success(None) => @Concurrent.Outcome::Success(None)
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}

///|
/// Atomically apply `f` to the typed value at `key` with a compare-and-set retry loop
/// over the encoded representation (see `KeyValueStore::modify_atomic`): `Some(v)`
/// stores `v`, `None` removes the key. `f` may run several times and must be pure.
/// Returns the committed value, a `CodecError` when decoding or encoding fails, or
/// `Conflict` after `max_attempts` lost races.
pub async fn[A] TypedKeyValueStore::modify_atomic(
  self : TypedKeyValueStore[A],
  key : String,
  f : (A?) -> A?,
  max_attempts~ : Int32 = KV_DEFAULT_CAS_ATTEMPTS,
) -> @Concurrent.Outcome[A?, StoreError] noraise {
  let attempts = if max_attempts < 1 { 1 } else { max_attempts }
  for attempt in 0..<attempts {
    let raw = match self.store.get(key) {
      Success(r) => r
      other => return other.map(_ => None)
    }
    let current : A? = match raw {
      None => None
      Some(text) =>
        match (self.decode)(text) {
          Ok(v) => Some(v)
          Err(msg) =>
            return Failure(
              StoreError::CodecError(
                "TypedKeyValueStore::modify_atomic failed to decode key '\{key}': \{msg}",
              ),
            )
        }
    }
    let next = f(current)
    let encoded : String? = match next {
      None => None
      Some(v) =>
        match (self.encode)(v) {
          Ok(s) => Some(s)
          Err(msg) =>
            return Failure(
              StoreError::CodecError(
                "TypedKeyValueStore::modify_atomic failed to encode key '\{key}': \{msg}",
              ),
            )
        }
    }
    match self.store.compare_and_set(key, expected=raw, new_value=encoded) {
      Success(true) => return Success(next)
      Success(false) =>
        if !kv_cas_backoff(attempt) {
          return Interrupted(
            UserRequested("TypedKeyValueStore::modify_atomic cancelled"),
          )
        }
      other => return other.map(_ => next)
    }
  }
  Failure(
    StoreError::Conflict(
      "TypedKeyValueStore::modify_atomic: key '\{key}' changed concurrently \{attempts} times in a row",
    ),
  )
}

///|
/// Remove `key` from the typed store, returning `true` if an entry existed.
pub async fn[A] TypedKeyValueStore::remove(
  self : TypedKeyValueStore[A],
  key : String,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  self.store.remove(key)
}

///|
/// Return `true` if `key` currently exists in the typed store.
pub async fn[A] TypedKeyValueStore::has(
  self : TypedKeyValueStore[A],
  key : String,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  self.store.has(key)
}

///|
/// Return all keys currently stored in this typed store.
pub async fn[A] TypedKeyValueStore::keys(
  self : TypedKeyValueStore[A],
) -> @Concurrent.Outcome[Array[String], StoreError] noraise {
  self.store.keys()
}

///|
/// Return the number of keys currently stored in this typed store.
pub async fn[A] TypedKeyValueStore::size(
  self : TypedKeyValueStore[A],
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  self.store.size()
}

///|
/// Return `true` if this typed store contains zero entries.
pub async fn[A] TypedKeyValueStore::is_empty(
  self : TypedKeyValueStore[A],
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  self.store.is_empty()
}

///|
/// Remove all entries from this typed store.
pub async fn[A] TypedKeyValueStore::clear(
  self : TypedKeyValueStore[A],
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  self.store.clear()
}

///|
/// Return a key-prefixed `TypedKeyValueStore[A]` sharing the same codec.
#alias(prefix)
pub fn[A] TypedKeyValueStore::prefix_view(
  self : TypedKeyValueStore[A],
  prefix : String,
) -> TypedKeyValueStore[A] {
  {
    store: self.store.prefix_view(prefix),
    encode: self.encode,
    decode: self.decode,
  }
}
