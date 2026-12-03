///|
/// A store over `base` whose operations yield before running, so concurrent fibers
/// interleave between a read and the following write. Its compare-and-set delegates to
/// `base` (when `native_cas`) or is left to the non-atomic fallback.
fn kvc_yielding(
  base : @Persistence.KeyValueStore,
  native_cas~ : Bool = true,
) -> @Persistence.KeyValueStore {
  let get = async fn(k : String) {
    @async.pause()
    base.get_bytes(k)
  }
  let set = async fn(k : String, v : Bytes) {
    @async.pause()
    base.set(k, @utf8.decode_lossy(v))
  }
  let remove = async fn(k : String) {
    @async.pause()
    base.remove(k)
  }
  let keys = async fn() { base.keys() }
  let clear = async fn() { base.clear() }
  if native_cas {
    @Persistence.KeyValueStore::custom(get~, set~, remove~, keys~, clear~, compare_and_set=async fn(
      k,
      e,
      n,
    ) {
      @async.pause()
      base.compare_and_set_bytes(k, expected=e, new_value=n)
    })
  } else {
    @Persistence.KeyValueStore::custom(get~, set~, remove~, keys~, clear~)
  }
}

///|
fn kvc_parse(s : String) -> Int32? {
  let mut n = 0
  if s.is_empty() {
    return None
  }
  for c in s {
    guard c >= '0' && c <= '9' else { return None }
    n = n * 10 + (c.to_int() - '0'.to_int())
  }
  Some(n)
}

///|
fn kvc_incr(cur : String?) -> String? {
  let n = match cur {
    Some(s) => kvc_parse(s).unwrap_or(0)
    None => 0
  }
  Some((n + 1).to_string())
}

///|
fn kvc_keys(m : Map[String, String]) -> Array[String] {
  let out : Array[String] = []
  m.each((k, _v) => out.push(k))
  out
}

///|
async test "KeyValueStore::compare_and_set: memory store semantics" {
  let kv = @Persistence.KeyValueStore::memory()
  assert_true(kv.supports_atomic_compare_and_set())
  // create-if-absent
  assert_eq(
    kv.compare_and_set("k", expected=None, new_value=Some("a")),
    Success(true),
  )
  assert_eq(
    kv.compare_and_set("k", expected=None, new_value=Some("b")),
    Success(false),
  )
  assert_eq(kv.get("k"), Success(Some("a")))
  // a mismatch writes nothing
  assert_eq(
    kv.compare_and_set("k", expected=Some("x"), new_value=Some("c")),
    Success(false),
  )
  assert_eq(kv.get("k"), Success(Some("a")))
  // swap
  assert_eq(
    kv.compare_and_set("k", expected=Some("a"), new_value=Some("c")),
    Success(true),
  )
  assert_eq(kv.get("k"), Success(Some("c")))
  // delete-if-equal
  assert_eq(
    kv.compare_and_set("k", expected=Some("a"), new_value=None),
    Success(false),
  )
  assert_eq(
    kv.compare_and_set("k", expected=Some("c"), new_value=None),
    Success(true),
  )
  assert_eq(kv.get("k"), Success(None))
  // absent and expected absent: succeeds without writing
  assert_eq(
    kv.compare_and_set("k", expected=None, new_value=None),
    Success(true),
  )
  assert_eq(kv.keys(), Success([]))
  // raw bytes are compared byte for byte
  let bin = b"\xff\x00\x01"
  assert_eq(
    kv.compare_and_set_bytes("b", expected=None, new_value=Some(bin)),
    Success(true),
  )
  assert_eq(
    kv.compare_and_set_bytes("b", expected=Some(b"\xff\x00"), new_value=None),
    Success(false),
  )
  assert_eq(
    kv.compare_and_set_bytes("b", expected=Some(bin), new_value=None),
    Success(true),
  )
}

///|
async test "KeyValueStore::custom: without compare_and_set the fallback is flagged non-atomic" {
  let base = @Persistence.KeyValueStore::memory()
  let plain = kvc_yielding(base, native_cas=false)
  assert_false(plain.supports_atomic_compare_and_set())
  // Sequentially the fallback still has compare-and-set semantics.
  assert_eq(
    plain.compare_and_set("k", expected=None, new_value=Some("a")),
    Success(true),
  )
  assert_eq(
    plain.compare_and_set("k", expected=None, new_value=Some("b")),
    Success(false),
  )
  assert_eq(
    plain.compare_and_set("k", expected=Some("a"), new_value=None),
    Success(true),
  )
  assert_eq(base.get("k"), Success(None))
  let native = kvc_yielding(base)
  assert_true(native.supports_atomic_compare_and_set())
  // prefix views inherit the parent's guarantee and delegate with the prefix
  assert_true(native.prefix_view("p:").supports_atomic_compare_and_set())
  assert_false(plain.prefix_view("p:").supports_atomic_compare_and_set())
  let view = native.prefix_view("p:")
  assert_eq(
    view.compare_and_set("x", expected=None, new_value=Some("1")),
    Success(true),
  )
  assert_eq(base.get("p:x"), Success(Some("1")))
  assert_eq(
    view.compare_and_set("x", expected=Some("1"), new_value=None),
    Success(true),
  )
  assert_eq(base.get("p:x"), Success(None))
}

///|
async test "KeyValueStore::modify_atomic: concurrent increments never lose an update" {
  let base = @Persistence.KeyValueStore::memory()
  let kv = kvc_yielding(base)
  @async.with_task_group(g => {
    for _ in 0..<8 {
      g.spawn_bg(() => {
        for _ in 0..<25 {
          guard kv.modify_atomic("n", kvc_incr) is Success(Some(_)) else {
            fail("modify_atomic failed")
          }
        }
      })
    }
  })
  assert_eq(base.get("n"), Success(Some("200")))
}

///|
async test "KeyValueStore::modify: the non-atomic read-modify-write loses updates on the same store" {
  // Control for the test above: the harness really interleaves writers.
  let base = @Persistence.KeyValueStore::memory()
  let kv = kvc_yielding(base)
  @async.with_task_group(g => {
    for _ in 0..<8 {
      g.spawn_bg(() => ignore(kv.modify("n", kvc_incr)))
    }
  })
  let n = match base.get("n") {
    Success(Some(s)) => kvc_parse(s).unwrap_or(-1)
    other => fail("unexpected \{other}")
  }
  assert_true(n < 8, msg="expected lost updates, got \{n}")
}

///|
async test "KeyValueStore::modify_atomic: Conflict after max_attempts, removal, and codec errors" {
  let base = @Persistence.KeyValueStore::memory()
  let never = @Persistence.KeyValueStore::custom(
    get=k => base.get_bytes(k),
    set=(k, v) => base.set(k, @utf8.decode_lossy(v)),
    remove=k => base.remove(k),
    keys=() => base.keys(),
    clear=() => base.clear(),
    compare_and_set=(_k, _e, _n) => Success(false),
  )
  match never.modify_atomic("k", kvc_incr, max_attempts=3) {
    Failure(Conflict(msg)) => assert_true(msg.contains("3 times"), msg~)
    other => fail("expected Conflict, got \{other}")
  }
  assert_eq(base.get("k"), Success(None))
  // None removes the key; an unchanged value writes nothing
  assert_eq(base.set("k", "v"), Success(()))
  assert_eq(base.modify_atomic("k", cur => cur), Success(Some("v")))
  assert_eq(base.modify_atomic("k", _ => None), Success(None))
  assert_eq(base.get("k"), Success(None))
  // a non-UTF-8 value is a CodecError and is left untouched
  assert_eq(base.set_bytes("bin", b"\xff\xfe"), Success(()))
  assert_true(
    base.modify_atomic("bin", _ => Some("x")) is Failure(CodecError(_)),
  )
  assert_eq(base.get_bytes("bin"), Success(Some(b"\xff\xfe")))
  // the bytes variant works on any payload
  assert_eq(
    base.modify_bytes_atomic("bin", _ => Some(b"\x00")),
    Success(Some(b"\x00")),
  )
}

///|
async test "TypedKeyValueStore::modify_atomic: concurrent typed updates are linearizable" {
  let base = @Persistence.KeyValueStore::memory()
  let typed : @Persistence.TypedKeyValueStore[Int32] = kvc_yielding(base).for_codec(
    encode=n => n.to_string(),
    decode=s => {
      match kvc_parse(s) {
        Some(n) => Ok(n)
        None => Err("not a number: \{s}")
      }
    },
  )
  @async.with_task_group(g => {
    for _ in 0..<5 {
      g.spawn_bg(() => {
        for _ in 0..<10 {
          guard typed.modify_atomic("n", cur => Some(cur.unwrap_or(0) + 1))
            is Success(_) else {
            fail("typed modify_atomic failed")
          }
        }
      })
    }
  })
  assert_eq(typed.get("n"), Success(Some(50)))
  assert_eq(base.set("bad", "nope"), Success(()))
  assert_true(
    typed.modify_atomic("bad", _ => Some(1)) is Failure(CodecError(_)),
  )
}

///|
async test "KeyValueStore::make_string_only and layer_storage: compare_and_set over string backends" {
  let backing : Map[String, String] = Map([])
  let cas_calls = Ref(0)
  let kv = @Persistence.KeyValueStore::make_string_only(
    get=k => Success(backing.get(k)),
    set=(k, v) => {
      backing[k] = v
      Success(())
    },
    remove=k => {
      let existed = backing.contains(k)
      backing.remove(k)
      Success(existed)
    },
    keys=() => Success(kvc_keys(backing)),
    clear=() => {
      backing.clear()
      Success(())
    },
    compare_and_set=(k, e, n) => {
      cas_calls.val += 1
      if backing.get(k) != e {
        return Success(false)
      }
      match n {
        Some(v) => backing[k] = v
        None => backing.remove(k)
      }
      Success(true)
    },
  )
  assert_true(kv.supports_atomic_compare_and_set())
  // binary payloads go through the same deterministic encoding as set
  let bin = b"\xff\x01"
  assert_eq(kv.set_bytes("b", bin), Success(()))
  assert_eq(
    kv.compare_and_set_bytes("b", expected=Some(bin), new_value=Some(b"ok")),
    Success(true),
  )
  assert_eq(backing.get("b"), Some("ok"))
  assert_eq(cas_calls.val, 1)
  // layer_storage provides an in-process atomic compare-and-set
  let storage : Map[String, String] = Map([])
  let layer : @Layer.Layer[String] = @Persistence.KeyValueStore::layer_storage(
    get=k => storage.get(k),
    set=(k, v) => storage[k] = v,
    remove=k => ignore(storage.remove(k)),
    clear=() => storage.clear(),
    keys=() => kvc_keys(storage),
  )
  let (out, _cause) = @Layer.with_layer(layer, ctx => {
    let store = ctx.get(@Persistence.KeyValueStore::tag()).unwrap()
    assert_true(store.supports_atomic_compare_and_set())
    assert_eq(
      store.compare_and_set("a", expected=None, new_value=Some("1")),
      Success(true),
    )
    assert_eq(
      store.compare_and_set("a", expected=Some("2"), new_value=Some("3")),
      Success(false),
    )
    assert_eq(
      store.compare_and_set("a", expected=Some("1"), new_value=None),
      Success(true),
    )
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(out, Success(true))
  assert_eq(storage.get("a"), None)
}
