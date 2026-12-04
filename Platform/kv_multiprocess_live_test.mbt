///|
/// Environment variable that turns the first test of this file into a worker. The
/// coordinator test below runs this same test executable twice with it set.
const KVMP_ENV : String = "MBT_KV_MULTIPROCESS_DIR"

///|
const KVMP_COUNTER_INCREMENTS : Int32 = 60

///|
const KVMP_LIMITER_ATTEMPTS : Int32 = 40

///|
const KVMP_LIMITER_CAPACITY : Int32 = 50

///|
const KVMP_BREAKER_FAILURES : Int32 = 6

///|
fn kvmp_parse(text : String) -> Int32? {
  if text.is_empty() {
    return None
  }
  let mut n = 0
  for c in text {
    guard c >= '0' && c <= '9' else { return None }
    n = n * 10 + (c.to_int() - '0'.to_int())
  }
  Some(n)
}

///|
fn kvmp_ok_or_fail(what : String, ok : Bool) -> Unit raise {
  if !ok {
    fail(what)
  }
}

///|
async fn kvmp_store(dir : String) -> @Persistence.KeyValueStore {
  match
    @Platform.key_value_store_file_system(@Platform.FileSystem::live(), dir) {
    Success(s) => s
    other => fail("open store \{dir}: \{other.map(_ => ())}")
  }
}

///|
/// Worker half (test index 0): a no-op unless started by the coordinator, in which
/// case it waits for the "go" file, then hammers the shared store in `$dir/kv` and
/// writes its results to `$dir/result-<id>`.
async test "kv multiprocess worker (no-op unless spawned by the coordinator)" {
  let env = @env.get_env_vars()
  let dir = match env.get(KVMP_ENV) {
    Some(d) => d
    None => return
  }
  let id = env.get("MBT_KV_MULTIPROCESS_ID").unwrap_or("?")
  let fs = @Platform.FileSystem::live()
  // start together with the other worker to maximize contention
  let mut waited = 0
  while !(fs.exists(dir + "/go") is Success(true)) {
    kvmp_ok_or_fail("no go signal", waited < 2000)
    @async.sleep(5)
    waited = waited + 1
  }
  let kv = kvmp_store(dir + "/kv")
  for _ in 0..<KVMP_COUNTER_INCREMENTS {
    let out = kv.modify_atomic("counter", cur => {
      let n = match cur {
        Some(s) => kvmp_parse(s).unwrap_or(-1_000_000)
        None => 0
      }
      Some((n + 1).to_string())
    })
    kvmp_ok_or_fail("modify_atomic: \{out}", out is Success(_))
  }
  let limiter = @Resilience.PersistedRateLimiter::make(
    store=kv,
    key="limiter",
    policy=TokenBucket(capacity=KVMP_LIMITER_CAPACITY, refill_per_sec=0.0),
  )
  let mut granted = 0
  for _ in 0..<KVMP_LIMITER_ATTEMPTS {
    match limiter.try_acquire() {
      Success(true) => granted = granted + 1
      Success(false) => ()
      other => fail("try_acquire: \{other}")
    }
  }
  let breaker = @Resilience.PersistedCircuitBreaker::make(
    store=kv,
    key="breaker",
    max_failures=2 * KVMP_BREAKER_FAILURES,
    reset_timeout=@Concurrent.Duration::hours(1L),
  )
  for _ in 0..<KVMP_BREAKER_FAILURES {
    let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = breaker.protect_async(
      () => Failure("down"),
      on_store_error=e => e.to_string(),
    )
    kvmp_ok_or_fail("breaker call: \{r}", r is Failure(Inner(_)))
  }
  guard fs.write_file_string(dir + "/result-" + id, granted.to_string())
    is Success(_) else {
    fail("write result")
  }
}

///|
async test "KeyValueStore file system: two processes share counters, a rate limiter and a breaker without lost updates" {
  let args = @env.args()
  guard args.length() > 0 else { fail("no argv[0]") }
  let exe = args[0]
  let fs = @Platform.FileSystem::live()
  let tmp = match fs.make_temp_directory(prefix="mbt-kv-mp") {
    Success(p) => p
    other => fail("temp dir: \{other.map(_ => ())}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  let spawner = @Platform.ChildProcessSpawner::live()
  let worker = (id : String) => {
    @Platform.ChildProcess::make(
      exe,
      // the native test driver's selector: test 0 of this file
      args=["kv_multiprocess_live_test.mbt:0-1"][:],
      stdout=Ignore,
      stderr=Ignore,
    ).with_env([(KVMP_ENV, tmp), ("MBT_KV_MULTIPROCESS_ID", id)][:])
  }
  let (out, _) = @Async.with_async_scope(Sequential, 5000, scope => {
    let a = match spawner.spawn(worker("a"), scope) {
      Success(h) => h
      other => return other.map(_ => (0, 0))
    }
    let b = match spawner.spawn(worker("b"), scope) {
      Success(h) => h
      other => return other.map(_ => (0, 0))
    }
    match fs.write_file_string(tmp + "/go", "go") {
      Success(_) => ()
      other => return other.map(_ => (0, 0))
    }
    match (a.exit_code(), b.exit_code()) {
      (Success(x), Success(y)) => Success((x, y))
      (other, _) => other.map(_ => (0, 0))
    }
  })
  match out {
    Success((0, 0)) => ()
    other => fail("workers: \{other}")
  }
  let read_int = async fn(path : String) -> Int32 {
    match fs.read_file_string(path) {
      Success(text) =>
        match kvmp_parse(text.trim().to_owned()) {
          Some(n) => n
          None => fail("bad result in \{path}: \{text}")
        }
      other => fail("read \{path}: \{other.map(_ => ())}")
    }
  }
  // Both workers finished their run (a failed assertion skips the result file).
  let granted = read_int(tmp + "/result-a") + read_int(tmp + "/result-b")
  // 2 x 40 attempts for 50 tokens: exactly the capacity is granted.
  assert_eq(granted, KVMP_LIMITER_CAPACITY)
  let kv = kvmp_store(tmp + "/kv")
  assert_eq(
    kv.get("counter"),
    Success(Some((2 * KVMP_COUNTER_INCREMENTS).to_string())),
  )
  // 2 x 6 failures reach max_failures = 12 only if none was lost.
  let breaker = @Resilience.PersistedCircuitBreaker::make(
    store=kv,
    key="breaker",
    max_failures=2 * KVMP_BREAKER_FAILURES,
    reset_timeout=@Concurrent.Duration::hours(1L),
  )
  assert_true(breaker.state() is Success(Open(_)))
  // No lock or temporary file is left behind.
  match fs.read_directory(tmp + "/kv") {
    Success(names) => {
      assert_eq(names.length(), 3, msg=@debug.to_string(names))
      for n in names {
        assert_false(n.has_prefix("#kv-"), msg=n)
      }
    }
    other => fail("listing: \{other.map(_ => ())}")
  }
}
