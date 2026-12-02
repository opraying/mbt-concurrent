///|
fn kvb_parse(s : String) -> Int32 {
  let mut n = 0
  for c in s {
    n = n * 10 + (c.to_int() - '0'.to_int())
  }
  n
}

///|
/// Hot-key benchmark of the file-system KeyValueStore: N fibers of one
/// process run `modify_atomic` on one key. Opt-in (wall-clock numbers, not
/// assertions): `MBT_KV_BENCH=1 moon test Platform/kv_hot_key_bench_live_test.mbt --target native --release`.
async test "bench: file-system KeyValueStore hot key, one process" {
  guard @env.get_env_vars().get("MBT_KV_BENCH") is Some("1") else { return }
  let fs = @Platform.FileSystem::live()
  let tmp = match fs.make_temp_directory(prefix="mbt-kv-bench") {
    Success(p) => p
    other => fail("temp dir: \{other.map(_ => ())}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  let kv = match @Platform.key_value_store_file_system(fs, tmp) {
    Success(s) => s
    other => fail("open: \{other.map(_ => ())}")
  }
  let total = 800
  for writers in [1, 4, 16, 64] {
    let per = total / writers
    let lat : Array[Int64] = []
    ignore(kv.remove("hot"))
    let start = @async.now()
    @async.with_task_group(g => {
      for _ in 0..<writers {
        g.spawn_bg(() => {
          for _ in 0..<per {
            let t0 = @async.now()
            let out = kv.modify_atomic("hot", cur => {
              let n = match cur {
                Some(s) => kvb_parse(s)
                None => 0
              }
              Some((n + 1).to_string())
            })
            guard out is Success(_) else { fail("modify_atomic: \{out}") }
            lat.push(@async.now() - t0)
          }
        })
      }
    })
    let elapsed = @async.now() - start
    lat.sort()
    let pct = fn(p : Int32) { lat[(lat.length() - 1) * p / 100] }
    let ops = lat.length()
    guard kv.get("hot") is Success(Some(v)) && kvb_parse(v) == ops else {
      fail("lost updates")
    }
    println(
      "kv hot key: writers=\{writers} ops=\{ops} elapsed_ms=\{elapsed} ops_per_s=\{ops.to_int64() * 1000L / (if elapsed > 0L { elapsed } else { 1L })} p50_ms=\{pct(50)} p99_ms=\{pct(99)} max_ms=\{lat[lat.length() - 1]}",
    )
  }
}
