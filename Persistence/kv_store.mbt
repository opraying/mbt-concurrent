///|
/// Error returned by `KeyValueStore` and `PersistedQueue` persistence operations.
#derive(Eq, @debug.Debug)
pub(all) enum StoreError {
  NotFound(String)
  CodecError(String)
  BackendError(String)
  Closed
}

///|
pub impl Show for StoreError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend StoreError with Show::{output}

///|
/// Pluggable asynchronous key-value persistence abstraction supporting in-memory
/// storage, custom external backends (SQLite/FS/Redis), and key-prefixed views.
pub struct KeyValueStore {
  priv get_fn : async (String) -> @Concurrent.Outcome[Bytes?, StoreError]
  priv set_fn : async (String, Bytes) -> @Concurrent.Outcome[Unit, StoreError]
  priv remove_fn : async (String) -> @Concurrent.Outcome[Bool, StoreError]
  priv keys_fn : async () -> @Concurrent.Outcome[Array[String], StoreError]
  priv clear_fn : async () -> @Concurrent.Outcome[Unit, StoreError]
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
  {
    get_fn: key => @Concurrent.Outcome::Success(data.get(key)),
    set_fn: (key, value) => {
      data[key] = value
      @Concurrent.Outcome::Success(())
    },
    remove_fn: key => {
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
      @Concurrent.Outcome::Success(())
    },
  }
}

///|
/// Construct a `KeyValueStore` backed by custom asynchronous backend closures
/// (e.g., SQLite, filesystem, or Redis adapters).
pub fn KeyValueStore::custom(
  get~ : async (String) -> @Concurrent.Outcome[Bytes?, StoreError],
  set~ : async (String, Bytes) -> @Concurrent.Outcome[Unit, StoreError],
  remove~ : async (String) -> @Concurrent.Outcome[Bool, StoreError],
  keys~ : async () -> @Concurrent.Outcome[Array[String], StoreError],
  clear~ : async () -> @Concurrent.Outcome[Unit, StoreError],
) -> KeyValueStore {
  {
    get_fn: get,
    set_fn: set,
    remove_fn: remove,
    keys_fn: keys,
    clear_fn: clear,
  }
}

///|
/// Retrieve the raw `Bytes` stored under `key`, or `None` if absent.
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
/// Returns `StoreError::CodecError` if the stored bytes are not valid UTF-8.
pub async fn KeyValueStore::get(
  self : KeyValueStore,
  key : String,
) -> @Concurrent.Outcome[String?, StoreError] noraise {
  self
  .get_bytes(key)
  .flat_map(opt => {
    match opt {
      None => @Concurrent.Outcome::Success(None)
      Some(bytes) =>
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
  })
}

///|
/// Encode `value` as UTF-8 and store it under `key`.
pub async fn KeyValueStore::set(
  self : KeyValueStore,
  key : String,
  value : String,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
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
  self.keys().map(ks => ks.length())
}

///|
/// Remove all entries from this `KeyValueStore` (scoped to the prefix if this is a `prefix_view`).
pub async fn KeyValueStore::clear(
  self : KeyValueStore,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  run_store_op("KeyValueStore::clear", () => (self.clear_fn)())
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
        None => self.remove(key).map(_ => None)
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
/// Return a namespaced `KeyValueStore` view that prepends `prefix` to all keys
/// on read/write/remove, strips `prefix` from `keys()`, and only deletes matching
/// prefixed keys on `clear()`.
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
  }
}
