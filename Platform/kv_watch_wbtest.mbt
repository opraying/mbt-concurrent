///|
async test "fs_watch_bind_to_scope: a closed scope releases the watcher and reports an error" {
  let scope = @Async.AsyncScope::new()
  ignore(scope.close_sequential(Succeeded, 1000))
  let released = Ref(0)
  match fs_watch_bind_to_scope(scope, "/w", () => released.val += 1) {
    Some(err) => {
      assert_eq(err.kind(), Some(BadResource))
      assert_true(err.message().contains("already closed"), msg=err.message())
    }
    None => fail("registration on a closed scope must fail")
  }
  // regression: the watcher leaked when the registration error was ignored
  assert_eq(released.val, 1)
}

///|
async test "fs_watch_bind_to_scope: an open scope releases the watcher once, when it closes" {
  let scope = @Async.AsyncScope::new()
  let released = Ref(0)
  assert_eq(fs_watch_bind_to_scope(scope, "/w", () => released.val += 1), None)
  assert_eq(released.val, 0)
  ignore(scope.close_sequential(Succeeded, 1000))
  assert_eq(released.val, 1)
}

///|
test "kv_lock_name: fixed-length, case-folded hash of the encoded key" {
  let a = kv_lock_name("Key")
  assert_eq(a, kv_lock_name("key"))
  assert_true(a.has_prefix(".kv-lock-"))
  assert_eq(a.length(), ".kv-lock-".length() + 16)
  assert_true(kv_lock_name("other") != a)
  let long = StringBuilder()
  for _ in 0..<500 {
    long.write_char('x')
  }
  assert_eq(kv_lock_name(long.to_string()).length(), a.length())
  // lock, temp and stale files never decode as keys
  assert_eq(kv_decode_key(a), None)
  assert_eq(kv_decode_key(".kv-tmp-1"), None)
  assert_eq(kv_decode_key(".kv-stale-1"), None)
  assert_eq(kv_decode_key("%2Ekv-lock-x"), Some(".kv-lock-x"))
}
