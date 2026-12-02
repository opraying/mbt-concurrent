///|
/// A store whose `modify_atomic` hook counts its calls and has no
/// compare-and-set, so the generic retry loop would be non-atomic.
fn kmh_store(calls : Ref[Int32]) -> @Persistence.KeyValueStore {
  let data : Map[String, Bytes] = Map([])
  @Persistence.KeyValueStore::custom(
    get=key => Success(data.get(key)),
    set=(key, value) => {
      data[key] = value
      Success(())
    },
    remove=key => {
      let had = data.contains(key)
      data.remove(key)
      Success(had)
    },
    keys=() => Success(data.keys().to_array()),
    clear=() => {
      data.clear()
      Success(())
    },
    modify_atomic=(key, f) => {
      calls.val = calls.val + 1
      let next = f(data.get(key))
      match next {
        Some(v) => data[key] = v
        None => data.remove(key)
      }
      Success(next)
    },
  )
}

///|
async test "custom modify_atomic hook replaces the compare-and-set loop" {
  let calls = Ref(0)
  let kv = kmh_store(calls)
  assert_eq(
    kv.modify_atomic("n", cur => Some(cur.unwrap_or("") + "x")),
    Success(Some("x")),
  )
  assert_eq(
    kv.modify_atomic("n", cur => Some(cur.unwrap_or("") + "x")),
    Success(Some("xx")),
  )
  assert_eq(calls.val, 2)
  // prefix views forward the hook with the prefixed key
  let view = kv.prefix_view("p/")
  assert_eq(view.modify_atomic("n", _ => Some("v")), Success(Some("v")))
  assert_eq(calls.val, 3)
  assert_eq(kv.get("p/n"), Success(Some("v")))
}
