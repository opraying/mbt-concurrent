///|
fn[A] kva_raise(
  out : @Concurrent.Outcome[A, @Platform.PlatformError],
) -> A raise {
  match out {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => raise e
    other => fail("unexpected outcome: \{other.map(_ => ())}")
  }
}

///|
/// A file system that delegates to `base` but lets a test break `write_file` (after
/// writing half of the payload) or `rename`, or make `write_file` hang after a partial
/// write, to exercise the crash-safety of the file-system KeyValueStore.
fn kva_faulty(
  base : @Platform.FileSystem,
  mode : Ref[String],
) -> @Platform.FileSystem {
  let noop = @Platform.FileSystem::noop_impl()
  @Platform.FileSystem::make({
    ..noop,
    access: (p, r, w) => kva_raise(base.access(p, readable=r, writable=w)),
    make_directory: (p, rec, m) => {
      kva_raise(base.make_directory(p, recursive=rec, mode?=m))
    },
    read_file: p => kva_raise(base.read_file(p)),
    read_directory_entries: p => kva_raise(base.read_directory_entries(p)),
    remove: (p, rec, force) => kva_raise(base.remove(p, recursive=rec, force~)),
    rename: (a, b) => {
      if mode.val == "rename" {
        raise @Platform.PlatformError::system_error(
          Busy,
          module_name="FileSystem",
          method_name="rename",
          description="injected rename failure",
        )
      }
      kva_raise(base.rename(a, b))
    },
    write_file: (p, data, flag, m) => {
      match mode.val {
        "write" | "hang" => {
          let half = data[:data.length() / 2]
          kva_raise(base.write_file(p, half, flag~, mode?=m))
          if mode.val == "hang" {
            @async.sleep(600000)
          }
          raise @Platform.PlatformError::system_error(
            WriteZero,
            module_name="FileSystem",
            method_name="write_file",
            description="injected short write",
          )
        }
        _ => kva_raise(base.write_file(p, data[:], flag~, mode?=m))
      }
    },
  })
}

///|
async fn kva_listing(fs : @Platform.FileSystem, dir : String) -> Array[String] {
  match fs.read_directory(dir) {
    Success(names) => names
    other => fail("read_directory: \{other.map(_ => ())}")
  }
}

///|
async test "KeyValueStore file system: failed, short, and cancelled writes leave the old value and no temp files" {
  let base = @Platform.FileSystem::memory()
  let mode = Ref("ok")
  let fs = kva_faulty(base, mode)
  let dir = "/tmp/kv-atomic"
  let kv = match @Platform.key_value_store_file_system(fs, dir) {
    Success(s) => s
    other => fail("open store: \{other.map(_ => ())}")
  }
  assert_eq(kv.set("key", "original"), Success(()))
  assert_eq(kva_listing(base, dir), ["key"])
  // A short write fails the set, keeps the committed value, removes the temp file
  mode.val = "write"
  assert_true(kv.set("key", "replacement value") is Failure(_))
  mode.val = "ok"
  assert_eq(kv.get("key"), Success(Some("original")))
  assert_eq(kva_listing(base, dir), ["key"])
  // A failed rename also cleans up
  mode.val = "rename"
  assert_true(kv.set("key", "replacement value") is Failure(_))
  mode.val = "ok"
  assert_eq(kv.get("key"), Success(Some("original")))
  assert_eq(kva_listing(base, dir), ["key"])
  // Cancellation in the middle of the write removes the partial temp file
  mode.val = "hang"
  let out = @Async.timeout(@Concurrent.Duration::millis(50L), () => {
    kv.set("key", "replacement value")
  })
  assert_true(out.is_interrupted())
  mode.val = "ok"
  assert_eq(kv.get("key"), Success(Some("original")))
  assert_eq(kva_listing(base, dir), ["key"])
  // A new key that never committed is simply absent
  mode.val = "write"
  assert_true(kv.set("fresh", "value") is Failure(_))
  mode.val = "ok"
  assert_eq(kv.get("fresh"), Success(None))
  assert_eq(kv.keys(), Success(["key"]))
}

///|
async test "KeyValueStore file system: arbitrary keys round-trip through percent-encoded file names" {
  let fs = @Platform.FileSystem::memory()
  let kv = match @Platform.key_value_store_file_system(fs, "/tmp/kv-keys") {
    Success(s) => s
    other => fail("open store: \{other.map(_ => ())}")
  }
  let keys = [
    "plain", "with space", "a/b/c", "../escape", ".hidden", "..x", "%41", "100%",
    "ünïcødé", "emoji 🎉", "tab\there", "new\nline", "#kv-tmp-looks-internal",
    "~tilde",
  ]
  for k in keys {
    assert_eq(kv.set(k, "v:" + k), Success(()))
  }
  for k in keys {
    assert_eq(kv.get(k), Success(Some("v:" + k)))
  }
  let listed = match kv.keys() {
    Success(ks) => ks
    other => fail("keys: \{other.map(_ => ())}")
  }
  assert_eq(listed.length(), keys.length())
  for k in keys {
    assert_true(listed.contains(k))
  }
  // Every key lives directly inside the store directory (no traversal)
  let files = kva_listing(fs, "/tmp/kv-keys")
  assert_eq(files.length(), keys.length())
  for f in files {
    assert_true(!f.contains("/"))
    assert_true(!f.has_prefix("#kv-") && f != "." && f != "..")
  }
  // Keys that cannot be encoded are rejected without touching the directory
  for bad in ["", ".", ".."] {
    assert_true(kv.set(bad, "x") is Failure(_))
  }
  assert_eq(kva_listing(fs, "/tmp/kv-keys").length(), keys.length())
}

///|
async test "KeyValueStore file system: property — set/get/remove agree with an in-memory model" {
  let key_gen = @Testing.Gen::one_of(
    ["a", "b", "a/b", ".", "..x", "k%", "é", " ", "Z"][:],
  )
  let op_gen = @Testing.Gen::zip(@Testing.Gen::int_between(0, 2), key_gen)
  let ops_gen = @Testing.Gen::array_of(op_gen, max_len=24)
  let samples = ops_gen.sample(seed=0x5EEDUL, count=40)
  for ops in samples {
    let fs = @Platform.FileSystem::memory()
    let kv = match @Platform.key_value_store_file_system(fs, "/tmp/kv-prop") {
      Success(s) => s
      other => fail("open store: \{other.map(_ => ())}")
    }
    let model : Map[String, String] = Map([])
    for i, op in ops {
      let (kind, key) = op
      match kind {
        0 => {
          let value = "v\{i}"
          let res = kv.set(key, value)
          if key == "." {
            assert_true(res is Failure(_))
          } else {
            assert_eq(res, Success(()))
            model[key] = value
          }
        }
        1 =>
          if key != "." {
            assert_eq(kv.remove(key), Success(model.contains(key)))
            model.remove(key)
          }
        _ => if key != "." { assert_eq(kv.get(key), Success(model.get(key))) }
      }
    }
    let expected = model.keys().collect()
    expected.sort()
    assert_eq(kv.keys(), Success(expected))
  }
}
