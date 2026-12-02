///|
/// Environment variable that turns the first test of this file into a
/// `Runtime::run_main` worker; the coordinator test runs this same test
/// executable with it set and checks the process exit code.
const RTX_ENV : String = "MBT_RUNTIME_EXIT_DIR"

///|
/// Worker half (test index 0): a no-op unless started by the coordinator.
/// `MBT_RUNTIME_EXIT_MODE` picks the program run under `run_main`.
async test "runtime exit worker (no-op unless spawned by the coordinator)" {
  let env = @env.get_env_vars()
  let dir = match env.get(RTX_ENV) {
    Some(d) => d
    None => return
  }
  let mode = env.get("MBT_RUNTIME_EXIT_MODE").unwrap_or("")
  let fs = @Platform.FileSystem::live()
  @Platform.Runtime::run_main(
    (_env, _scope) => {
      match mode {
        // handles SIGTERM itself and returns success
        "handled" => {
          ignore(fs.write_file_string(dir + "/ready", "1"))
          let _ = @async.handle_cancellation(() => @async.sleep(60000))
          ExitSuccess(())
        }
        // lets the cancellation interrupt it
        "interrupted" => {
          ignore(fs.write_file_string(dir + "/ready", "1"))
          @async.sleep(60000)
          ExitSuccess(())
        }
        "fail" => ExitFailure(@Concurrent.Cause::fail("boom"))
        "custom" => ExitFailure(@Concurrent.Cause::fail("usage"))
        _ => ExitSuccess(())
      }
    },
    disable_error_reporting=true,
    error_exit_code=e => if e == "usage" { 2 } else { 1 },
  )
}

///|
async fn rtx_run(mode : String, signal : Bool) -> Int32 {
  let args = @env.args()
  guard args.length() > 0 else { fail("no argv[0]") }
  let fs = @Platform.FileSystem::live()
  let tmp = match fs.make_temp_directory(prefix="mbt-rt-exit") {
    Success(p) => p
    other => fail("temp dir: \{other.map(_ => ())}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  let child = @Platform.ChildProcess::make(
    args[0],
    // the native test driver's selector: test 0 of this file
    args=["runtime_exit_live_test.mbt:0-1"][:],
    stdout=Ignore,
    stderr=Ignore,
  ).with_env([(RTX_ENV, tmp), ("MBT_RUNTIME_EXIT_MODE", mode)][:])
  let spawner = @Platform.ChildProcessSpawner::live()
  let (out, _) = @Async.with_async_scope(Sequential, 5000, scope => {
    let h = match spawner.spawn(child, scope) {
      Success(h) => h
      other => return other.map(_ => 0)
    }
    if signal {
      // signal only once run_main has installed its handlers
      let mut waited = 0
      while !(fs.exists(tmp + "/ready") is Success(true)) {
        if waited > 3000 {
          ignore(h.kill(signal=SigKill))
          return Success(-1)
        }
        @async.sleep(5)
        waited = waited + 1
      }
      match h.kill(signal=SigTerm) {
        Success(_) => ()
        other => return other.map(_ => 0)
      }
    }
    h.exit_code()
  })
  match out {
    Success(code) => code
    other => fail("child \{mode}: \{other}")
  }
}

///|
async test "run_main exit code follows Effect runMain: signal handled -> 0, interrupted -> 130, failure -> 1" {
  // SIGTERM handled by the program, which returns success: exit 0, not 143
  assert_eq(rtx_run("handled", true), 0)
  // SIGTERM interrupts the program: the interrupt exit code
  assert_eq(rtx_run("interrupted", true), 130)
  // no signal: success ends normally, failures use error_exit_code
  assert_eq(rtx_run("ok", false), 0)
  assert_eq(rtx_run("fail", false), 1)
  assert_eq(rtx_run("custom", false), 2)
}
