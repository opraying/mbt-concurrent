// PersistedCache (Effect PersistedCache.make): in-memory tier, persisted exits in
// Effect's format, TTLs, failures, interruption and sharing a store.

///|
fn pc_persistable() -> @Persistence.Persistable[String, String, String] {
  @Persistence.Persistable::from_schema(
    success=@Schema.Schema::string(),
    failure=@Schema.Schema::string(),
    primary_key=k => k,
  )
}

///|
fn pc_make(
  persistence : @Persistence.ResultPersistence,
  calls : Ref[Int32],
  ttl_ms~ : Int64 = 1000L,
  mem_ttl_ms~ : Int64 = 100L,
) -> @Persistence.PersistedCache[String, String, String] {
  @Persistence.PersistedCache::make(
    persistence~,
    store_id="pc",
    persistable=pc_persistable(),
    lookup=k => {
      calls.val = calls.val + 1
      if k.has_prefix("e") {
        @Concurrent.Outcome::Failure("E" + k)
      } else if k.has_prefix("d") {
        @Concurrent.Outcome::Defect({ message: "boom", location: "", })
      } else {
        @Concurrent.Outcome::Success("v-" + k)
      }
    },
    time_to_live=(_, _) => @Concurrent.Duration::millis(ttl_ms),
    in_memory_capacity=4,
    in_memory_ttl=(_, _) => @Concurrent.Duration::millis(mem_ttl_ms),
  )
}

///|
async test "PersistedCache stores Effect's [exit, expiresAt] entries and serves them after a restart" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let kv = @Persistence.KeyValueStore::memory()
  let persistence = @Persistence.ResultPersistence::from_kv(
    kv,
    clock=Some(tc.as_clock()),
  )
  let calls = Ref(0)
  let cache = pc_make(persistence, calls)
  assert_eq(cache.size(), 0)
  assert_false(cache.contains("a"))
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success("v-a"))
  assert_eq(cache.get("e1"), @Concurrent.Outcome::Failure("Ee1"))
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success("v-a"))
  assert_eq(calls.val, 2)
  assert_eq(cache.size(), 2)
  assert_true(cache.contains("a"))
  // Byte for byte what Effect writes (scripts/oracle/fixtures/persistence.json).
  assert_eq(
    kv.get("pc:a"),
    @Concurrent.Outcome::Success(
      Some("[{\"_tag\":\"Success\",\"value\":\"v-a\"},1000]"),
    ),
  )
  assert_eq(
    kv.get("pc:e1"),
    @Concurrent.Outcome::Success(
      Some(
        "[{\"_tag\":\"Failure\",\"cause\":[{\"_tag\":\"Fail\",\"error\":\"Ee1\"}]},1000]",
      ),
    ),
  )
  // A second instance over the same store (a restart, or another process).
  let other = pc_make(persistence, calls)
  assert_eq(other.get("a"), @Concurrent.Outcome::Success("v-a"))
  assert_eq(other.get("e1"), @Concurrent.Outcome::Failure("Ee1"))
  assert_eq(calls.val, 2)
  // Past the persisted TTL the lookup runs again.
  ignore(tc.adjust(1500L))
  assert_false(cache.contains("a"))
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success("v-a"))
  assert_eq(calls.val, 3)
}

///|
async test "PersistedCache invalidate, refresh, set_exit, defects and undecodable entries" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let kv = @Persistence.KeyValueStore::memory()
  let persistence = @Persistence.ResultPersistence::from_kv(
    kv,
    clock=Some(tc.as_clock()),
  )
  let calls = Ref(0)
  let cache = pc_make(persistence, calls)
  assert_eq(cache.get("a"), @Concurrent.Outcome::Success("v-a"))
  assert_true(cache.invalidate("a"))
  assert_eq(kv.get("pc:a"), @Concurrent.Outcome::Success(None))
  assert_false(cache.invalidate("a"))
  assert_eq(cache.refresh("a"), @Concurrent.Outcome::Success("v-a"))
  assert_eq(calls.val, 2)
  assert_true(cache.get("d1") is Defect(_))
  assert_true(pc_make(persistence, calls).get("d1") is Defect(_))
  assert_eq(calls.val, 3)
  cache.set_exit("seeded", @Concurrent.Exit::fail("seeded-err"))
  assert_eq(cache.get("seeded"), @Concurrent.Outcome::Failure("seeded-err"))
  cache.set("s2", "manual")
  assert_eq(
    pc_make(persistence, calls).get("s2"),
    @Concurrent.Outcome::Success("manual"),
  )
  // An entry that no longer decodes counts as a miss and is replaced.
  ignore(kv.set("pc:old", "not json"))
  assert_eq(cache.get("old"), @Concurrent.Outcome::Success("v-old"))
  assert_eq(
    kv.get("pc:old"),
    @Concurrent.Outcome::Success(
      Some("[{\"_tag\":\"Success\",\"value\":\"v-old\"},1000]"),
    ),
  )
  cache.invalidate_all()
  assert_eq(cache.size(), 0)
  assert_eq(kv.get("pc:s2"), @Concurrent.Outcome::Success(None))
  assert_eq(cache.in_memory().size(), 0)
}

///|
async test "PersistedCache deduplicates concurrent misses and lets a cancelled lookup go" {
  let kv = @Persistence.KeyValueStore::memory()
  let persistence = @Persistence.ResultPersistence::from_kv(kv)
  let gate : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let calls = Ref(0)
  let cache : @Persistence.PersistedCache[String, String, String] = @Persistence.PersistedCache::make(
    persistence~,
    store_id="dedup",
    persistable=pc_persistable(),
    lookup=async fn(k) {
      calls.val = calls.val + 1
      ignore(gate.wait())
      @Concurrent.Outcome::Success("v-" + k)
    },
    time_to_live=(_, _) => @Concurrent.Duration::minutes(5L),
  )
  let results : Array[@Concurrent.Outcome[String, String]] = []
  @async.with_task_group(group => {
    for _ in 0..<3 {
      group.spawn_bg(() => results.push(cache.get("k")))
    }
    @async.pause()
    ignore(gate.succeed(()))
  })
  assert_eq(calls.val, 1)
  assert_eq(results.length(), 3)
  assert_true(results.iter().all(r => r == @Concurrent.Outcome::Success("v-k")))

  let started : @Async.Deferred[Unit, String] = @Async.Deferred::new()
  let interrupted = Ref(false)
  let slow : @Persistence.PersistedCache[String, String, String] = @Persistence.PersistedCache::make(
    persistence~,
    store_id="slow",
    persistable=pc_persistable(),
    lookup=async fn(_k) {
      ignore(started.succeed(()))
      let res = @async.handle_cancellation(() => @async.sleep(60_000)) catch {
        _ => None
      }
      if res is None {
        interrupted.val = true
        return @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
      }
      @Concurrent.Outcome::Success("late")
    },
    time_to_live=(_, _) => @Concurrent.Duration::minutes(5L),
  )
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => slow.get("k"))
    ignore(started.wait())
    task.cancel()
    let out = task.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("task cancelled"))
    }
    assert_true(out.is_interrupted())
  })
  assert_true(interrupted.val)
  assert_false(slow.contains("k"))
}
