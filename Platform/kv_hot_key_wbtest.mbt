///|
/// A memory file system that counts lock-file creations refused because the
/// lock was held, and whose writes and renames yield, so concurrent writers
/// really interleave.
fn kvh_counting_fs(contended : Ref[Int32]) -> FileSystem {
  let base = FileSystem::memory()
  let ops = base.ops
  FileSystem::make({
    ..ops,
    write_file: async fn(path, bytes, flag, mode) {
      @async.pause()
      let mut ok = false
      defer (if !ok && path.contains("#kv-lock-") {
        contended.val = contended.val + 1
      })
      (ops.write_file)(path, bytes, flag, mode)
      ok = true
    },
    rename: async fn(from, to) {
      @async.pause()
      (ops.rename)(from, to)
    },
  })
}

///|
/// Gates still registered for `directory` (tests of this file run concurrently
/// and share the process-wide gate map).
fn kvh_gates(directory : String) -> Int32 {
  let mut n = 0
  for id, _ in kv_key_gates {
    if id.has_prefix(directory + "\u{0}") {
      n = n + 1
    }
  }
  n
}

///|
async test "kv file system: writers of one key in one process queue in FIFO order without lock-file contention" {
  let contended = Ref(0)
  let dir = "/kv-fifo"
  let kv = match key_value_store_file_system(kvh_counting_fs(contended), dir) {
    Success(s) => s
    other => fail("open: \{other.map(_ => ())}")
  }
  let writers = 8
  let rounds = 5
  let finished : Array[Int32] = []
  @async.with_task_group(g => {
    for w in 0..<writers {
      g.spawn_bg(() => {
        for r in 0..<rounds {
          let out = kv.set("hot", "\{w}/\{r}")
          guard out is Success(_) else { fail("set: \{out}") }
        }
        finished.push(w)
      })
    }
  })
  // FIFO hand-off: writers take turns round by round, so they finish in order
  assert_eq(finished, Array::makei(writers, i => i))
  assert_eq(kv.get("hot"), Success(Some("\{writers - 1}/\{rounds - 1}")))
  // no in-process writer ever found the lock file taken (and polled it)
  assert_eq(contended.val, 0)
  // the per-key queue is dropped once no writer uses it
  assert_eq(kvh_gates(dir), 0)
}

///|
async test "kv file system: concurrent modify_atomic on one key loses no update" {
  let contended = Ref(0)
  let dir = "/kv-counter"
  let kv = match key_value_store_file_system(kvh_counting_fs(contended), dir) {
    Success(s) => s
    other => fail("open: \{other.map(_ => ())}")
  }
  let writers = 8
  let rounds = 5
  @async.with_task_group(g => {
    for _ in 0..<writers {
      g.spawn_bg(() => {
        for _ in 0..<rounds {
          // the value grows by one "x" per update: its length counts them
          let out = kv.modify_atomic("counter", cur => {
            Some(cur.unwrap_or("") + "x")
          })
          guard out is Success(_) else { fail("modify_atomic: \{out}") }
        }
      })
    }
  })
  match kv.get("counter") {
    Success(Some(v)) => assert_eq(v.length(), writers * rounds)
    other => fail("counter: \{other}")
  }
  assert_eq(contended.val, 0)
  assert_eq(kvh_gates(dir), 0)
}

///|
async test "kv file system: a writer cancelled while queued leaves the queue usable" {
  let contended = Ref(0)
  let dir = "/kv-cancel"
  let kv = match key_value_store_file_system(kvh_counting_fs(contended), dir) {
    Success(s) => s
    other => fail("open: \{other.map(_ => ())}")
  }
  @async.with_task_group(g => {
    g.spawn_bg(() => ignore(kv.set("k", "first")))
    let queued = g.spawn(() => kv.set("k", "cancelled"))
    @async.pause()
    queued.cancel()
    g.spawn_bg(() => ignore(kv.set("k", "last")))
  })
  assert_eq(kv.get("k"), Success(Some("last")))
  assert_eq(kvh_gates(dir), 0)
}

///|
async test "kv file system: modify_atomic under the lock removes, keeps and leaves no debris" {
  let contended = Ref(0)
  let dir = "/kv-modify"
  let fs = kvh_counting_fs(contended)
  let kv = match key_value_store_file_system(fs, dir) {
    Success(s) => s
    other => fail("open: \{other.map(_ => ())}")
  }
  assert_eq(kv.modify_atomic("a", _ => Some("1")), Success(Some("1")))
  // unchanged: nothing written, the committed value is returned
  assert_eq(kv.modify_atomic("a", cur => cur), Success(Some("1")))
  assert_eq(kv.modify_atomic("missing", _ => None), Success(None))
  assert_eq(kv.modify_atomic("b", _ => Some("2")), Success(Some("2")))
  // None removes the key
  assert_eq(kv.modify_atomic("b", _ => None), Success(None))
  assert_eq(kv.get("b"), Success(None))
  assert_eq(kv.keys(), Success(["a"]))
  match fs.read_directory(dir) {
    Success(names) => assert_eq(names, ["a"])
    other => fail("listing: \{other.map(_ => ())}")
  }
  assert_eq(kvh_gates(dir), 0)
}
