///|
fn[A] kvl_ok(out : @Concurrent.Outcome[A, @Platform.PlatformError]) -> A raise {
  match out {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => raise e
    other => fail("unexpected outcome: \{other.map(_ => ())}")
  }
}

///|
/// A file system over `base` that yields before every operation (so concurrent
/// writers interleave inside the lock protocol) and can simulate another process
/// stealing a lock: while `steal` is set, every read of a lock file first overwrites
/// it with `"intruder"`. `lock_paths` records the lock files created.
fn kvl_fs(
  base : @Platform.FileSystem,
  steal~ : Ref[Bool] = Ref(false),
  lock_paths~ : Array[String] = [],
) -> @Platform.FileSystem {
  let noop = @Platform.FileSystem::noop_impl()
  @Platform.FileSystem::make({
    ..noop,
    access: (p, r, w) => {
      @async.pause()
      kvl_ok(base.access(p, readable=r, writable=w))
    },
    stat: p => {
      @async.pause()
      kvl_ok(base.stat(p))
    },
    make_directory: (p, rec, m) => {
      @async.pause()
      kvl_ok(base.make_directory(p, recursive=rec, mode?=m))
    },
    read_file: p => {
      @async.pause()
      if steal.val && p.contains(".kv-lock-") {
        kvl_ok(base.write_file(p, b"intruder"))
      }
      kvl_ok(base.read_file(p))
    },
    read_directory_entries: p => {
      @async.pause()
      kvl_ok(base.read_directory_entries(p))
    },
    remove: (p, rec, force) => {
      @async.pause()
      kvl_ok(base.remove(p, recursive=rec, force~))
    },
    rename: (a, b) => {
      @async.pause()
      kvl_ok(base.rename(a, b))
    },
    write_file: (p, data, flag, m) => {
      @async.pause()
      if p.contains(".kv-lock-") && !lock_paths.contains(p) {
        lock_paths.push(p)
      }
      kvl_ok(base.write_file(p, data[:], flag~, mode?=m))
    },
  })
}

///|
async fn kvl_store(
  fs : @Platform.FileSystem,
  dir : String,
  stale_lock_timeout? : @Concurrent.Duration,
  lock_timeout? : @Concurrent.Duration,
) -> @Persistence.KeyValueStore {
  match
    @Platform.key_value_store_file_system(
      fs,
      dir,
      stale_lock_timeout?,
      lock_timeout?,
    ) {
    Success(s) => s
    other => fail("open store: \{other.map(_ => ())}")
  }
}

///|
async fn kvl_listing(fs : @Platform.FileSystem, dir : String) -> Array[String] {
  let names = kvl_ok(fs.read_directory(dir))
  names.sort()
  names
}

///|
fn kvl_incr(cur : String?) -> String? {
  let mut n = 0
  if cur is Some(s) {
    for c in s {
      n = n * 10 + (c.to_int() - '0'.to_int())
    }
  }
  Some((n + 1).to_string())
}

///|
async test "KeyValueStore file system: compare_and_set semantics leave no lock or temp files" {
  let fs = @Platform.FileSystem::memory()
  let kv = kvl_store(fs, "/kv/cas")
  assert_true(kv.supports_atomic_compare_and_set())
  assert_eq(
    kv.compare_and_set("k", expected=None, new_value=Some("a")),
    Success(true),
  )
  assert_eq(
    kv.compare_and_set("k", expected=None, new_value=Some("b")),
    Success(false),
  )
  assert_eq(
    kv.compare_and_set("k", expected=Some("x"), new_value=Some("b")),
    Success(false),
  )
  assert_eq(
    kv.compare_and_set("k", expected=Some("a"), new_value=Some("b")),
    Success(true),
  )
  assert_eq(kv.get("k"), Success(Some("b")))
  assert_eq(
    kv.compare_and_set("gone", expected=None, new_value=None),
    Success(true),
  )
  assert_eq(
    kv.compare_and_set("k", expected=Some("b"), new_value=None),
    Success(true),
  )
  assert_eq(kv.get("k"), Success(None))
  assert_eq(kv.set("a", "1"), Success(()))
  assert_eq(kv.remove("a"), Success(true))
  assert_eq(kv.remove("a"), Success(false))
  assert_eq(kv.set("z", "26"), Success(()))
  // only committed key files remain
  assert_eq(kvl_listing(fs, "/kv/cas"), ["z"])
  // the prefix view of the file store is atomic too
  assert_true(kv.prefix_view("ns:").supports_atomic_compare_and_set())
}

///|
async test "KeyValueStore file system: two store instances on one directory never lose an update" {
  let base = @Platform.FileSystem::memory()
  let fs = kvl_fs(base)
  // Two independent stores, as two processes would open, sharing only the files.
  let stores = [kvl_store(fs, "/kv/shared"), kvl_store(fs, "/kv/shared")]
  @async.with_task_group(g => {
    for kv in stores {
      for _ in 0..<4 {
        g.spawn_bg(() => {
          for _ in 0..<10 {
            guard kv.modify_atomic("counter", kvl_incr) is Success(_) else {
              fail("modify_atomic failed")
            }
          }
        })
      }
    }
  })
  assert_eq(stores[1].get("counter"), Success(Some("80")))
  assert_eq(kvl_listing(base, "/kv/shared"), ["counter"])
  // Control: the plain read-modify-write on the same file system loses updates.
  @async.with_task_group(g => {
    for kv in stores {
      for _ in 0..<4 {
        g.spawn_bg(() => ignore(kv.modify("plain", kvl_incr)))
      }
    }
  })
  match stores[0].get("plain") {
    Success(Some(v)) => assert_true(v != "8", msg="expected lost updates")
    other => fail("plain: \{other}")
  }
}

///|
async test "KeyValueStore file system: a stale lock is broken, a live one times out" {
  let base = @Platform.FileSystem::memory()
  let lock_paths : Array[String] = []
  let fs = kvl_fs(base, lock_paths~)
  let dir = "/kv/stale"
  let quick = kvl_store(
    fs,
    dir,
    stale_lock_timeout=@Concurrent.Duration::millis(30L),
  )
  assert_eq(quick.set("key", "v1"), Success(()))
  assert_eq(lock_paths.length(), 1)
  let lock = lock_paths[0]
  // A crashed writer left its lock behind.
  kvl_ok(base.write_file(lock, b"dead-writer", flag=WX))
  // A store with a long stale timeout and a short lock timeout gives up, leaving
  // the foreign lock and no temporary file behind.
  let patient = kvl_store(
    fs,
    dir,
    lock_timeout=@Concurrent.Duration::millis(40L),
  )
  match patient.set("key", "v2") {
    Failure(BackendError(msg)) => assert_true(msg.contains("timed out"), msg~)
    other => fail("expected a lock timeout, got \{other}")
  }
  assert_eq(kvl_listing(base, dir).length(), 2)
  // Cancelling a writer that waits for the lock also leaves no temporary file.
  // Its own lock timeout is far away, so only the cancellation can end it.
  let stuck = kvl_store(
    fs,
    dir,
    lock_timeout=@Concurrent.Duration::seconds(60L),
  )
  let cancelled = @Async.timeout(@Concurrent.Duration::millis(20L), () => {
    stuck.set("key", "v3")
  })
  assert_true(cancelled.is_interrupted())
  assert_eq(kvl_listing(base, dir).length(), 2)
  // The store with a 30 ms stale timeout breaks the abandoned lock and writes.
  assert_eq(quick.set("key", "v4"), Success(()))
  assert_eq(quick.get("key"), Success(Some("v4")))
  assert_eq(kvl_listing(base, dir), ["key"])
}

///|
async test "KeyValueStore file system: a writer whose lock was taken over does not commit" {
  let base = @Platform.FileSystem::memory()
  let steal = Ref(false)
  let fs = kvl_fs(base, steal~)
  let dir = "/kv/steal"
  let kv = kvl_store(fs, dir)
  assert_eq(kv.set("key", "kept"), Success(()))
  steal.val = true
  match kv.set("key", "lost") {
    Failure(BackendError(msg)) =>
      assert_true(msg.contains("lost the lock"), msg~)
    other => fail("expected a lost lock, got \{other}")
  }
  match
    kv.compare_and_set("key", expected=Some("kept"), new_value=Some("lost")) {
    Failure(BackendError(msg)) =>
      assert_true(msg.contains("lost the lock"), msg~)
    other => fail("expected a lost lock, got \{other}")
  }
  steal.val = false
  assert_eq(kv.get("key"), Success(Some("kept")))
  // The intruder's lock is not released by the losing writer; no temp file remains.
  let names = kvl_listing(base, dir)
  assert_eq(names.length(), 2)
  assert_true(names.contains("key"))
  assert_true(names.iter().any(n => n.has_prefix(".kv-lock-")))
}

///|
async test "KeyValueStore file system: keys and clear ignore lock, stale and temp files" {
  let fs = @Platform.FileSystem::memory()
  let dir = "/kv/clear"
  let kv = kvl_store(fs, dir)
  assert_eq(kv.set("a", "1"), Success(()))
  assert_eq(kv.set(".hidden", "2"), Success(()))
  kvl_ok(fs.write_file(dir + "/.kv-tmp-other-writer", b"partial"))
  kvl_ok(fs.write_file(dir + "/.kv-lock-0123456789abcdef", b"other"))
  kvl_ok(fs.write_file(dir + "/.kv-stale-1", b"x"))
  match kv.keys() {
    Success(ks) => {
      assert_eq(ks.length(), 2)
      assert_true(ks.contains("a") && ks.contains(".hidden"))
    }
    other => fail("keys: \{other}")
  }
  assert_eq(kv.clear(), Success(()))
  assert_eq(kv.keys(), Success([]))
  let expected = [
    ".kv-lock-0123456789abcdef", ".kv-stale-1", ".kv-tmp-other-writer",
  ]
  expected.sort()
  assert_eq(kvl_listing(fs, dir), expected)
}

///|
async test "KeyValueStore file system: rate limiters on two store instances share one bucket" {
  let fs = kvl_fs(@Platform.FileSystem::memory())
  let clock = @Concurrent.TestClock::new(start_ms=0L).as_clock()
  let limiters = [
    @Resilience.PersistedRateLimiter::make(
      store=kvl_store(fs, "/kv/limiter"),
      key="api",
      policy=TokenBucket(capacity=12, refill_per_sec=0.0),
      clock~,
    ),
    @Resilience.PersistedRateLimiter::make(
      store=kvl_store(fs, "/kv/limiter"),
      key="api",
      policy=TokenBucket(capacity=12, refill_per_sec=0.0),
      clock~,
    ),
  ]
  let granted = Ref(0)
  @async.with_task_group(g => {
    for rl in limiters {
      for _ in 0..<3 {
        g.spawn_bg(() => {
          for _ in 0..<6 {
            match rl.try_acquire() {
              Success(true) => granted.val += 1
              Success(false) => ()
              other => fail("try_acquire: \{other}")
            }
          }
        })
      }
    }
  })
  assert_eq(granted.val, 12)
}
