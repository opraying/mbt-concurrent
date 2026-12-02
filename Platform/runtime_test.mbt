///|
async test "Runtime exit codes: success, failure, defect, raise, cleanup failure, custom codes" {
  let clock = @Concurrent.TestClock::new()
  let (env, log_sink, _console) = @Async.Env::test_env(clock)
  let run = async fn(
    program : async (@Async.Env, @Async.AsyncScope) -> @Concurrent.Exit[
      Int32,
      String,
    ],
  ) -> (@Concurrent.Exit[Int32, String], Int32) {
    @Platform.Runtime::run_main_with_code(
      program,
      env~,
      install_signals=false,
      cleanup_timeout_ms=1000,
    )
  }
  assert_eq(run((_, _) => @Concurrent.Exit::succeed(1)).1, 0)
  assert_eq(run((_, _) => @Concurrent.Exit::fail("boom")).1, 1)
  assert_eq(
    run((_, _) => @Concurrent.Exit::die({ message: "bug", location: "test", })).1,
    1,
  )
  // A program that raises is reported as a defect, exit code 1
  let (raised_exit, raised_code) = run((_, _) => {
    raise @Platform.PlatformError::bad_argument(
      module_name="Test",
      method_name="raise",
    )
  })
  assert_eq(raised_code, 1)
  assert_true(raised_exit is ExitFailure(_))
  // A failing finalizer turns a success into a failure
  let (cleanup_exit, cleanup_code) = run((_, scope) => {
    ignore(scope.add_finalizer("bad", _ => Err("finalizer failed")))
    @Concurrent.Exit::succeed(1)
  })
  assert_eq(cleanup_code, 1)
  assert_true(cleanup_exit is ExitFailure(_))
  // Custom interrupt exit code
  let (_, int_code) = @Platform.Runtime::run_main_with_code(
    (_, _) => {
      (
        @Concurrent.Exit::interrupt(Shutdown("stop")) :
        @Concurrent.Exit[Int32, String])
    },
    env~,
    install_signals=false,
    interrupt_exit_code=143,
  )
  assert_eq(int_code, 143)
  // disable_error_reporting keeps failures out of the logger
  let before = log_sink.entries().length()
  let (_, quiet_code) = @Platform.Runtime::run_main_with_code(
    (_, _) => {
      (@Concurrent.Exit::fail("quiet") : @Concurrent.Exit[Int32, String])
    },
    env~,
    install_signals=false,
    disable_error_reporting=true,
  )
  assert_eq(quiet_code, 1)
  assert_eq(log_sink.entries().length(), before)
}

///|
async test "Runtime run_main passes the exit code to on_exit, including 0" {
  let clock = @Concurrent.TestClock::new()
  let (env, _log, _console) = @Async.Env::test_env(clock)
  let codes : Array[Int32] = []
  @Platform.Runtime::run_main(
    (_, _) => (@Concurrent.Exit::succeed(()) : @Concurrent.Exit[Unit, String]),
    env~,
    install_signals=false,
    on_exit=c => codes.push(c),
  )
  @Platform.Runtime::run_main(
    (_, _) => (@Concurrent.Exit::fail("x") : @Concurrent.Exit[Unit, String]),
    env~,
    install_signals=false,
    disable_error_reporting=true,
    error_exit_code=_ => 3,
    on_exit=c => codes.push(c),
  )
  assert_eq(codes, [0, 3])
}

///|
async test "Runtime run_main_with_code: external cancellation interrupts the program, runs finalizers, exits 130" {
  let clock = @Concurrent.TestClock::new()
  let (env, _log, _console) = @Async.Env::test_env(clock)
  let finalized = Ref(false)
  let result : Ref[Int32?] = { val: None, }
  let out = @Async.timeout(@Concurrent.Duration::millis(30L), () => {
    let (_, code) = @Platform.Runtime::run_main_with_code(
      (_, scope) => {
        ignore(
          scope.add_finalizer("cleanup", _ => {
            finalized.val = true
            Ok(())
          }),
        )
        @async.sleep(600000)
        (@Concurrent.Exit::succeed(()) : @Concurrent.Exit[Unit, String])
      },
      env~,
      install_signals=false,
      cleanup_timeout_ms=1000,
    )
    result.val = Some(code)
    (Success(()) : @Concurrent.Outcome[Unit, String])
  })
  assert_true(out.is_interrupted())
  assert_true(finalized.val)
  assert_eq(result.val, Some(130))
}

///|
test "Runtime default_exit_code and get_error_reported follow Effect's teardown rules" {
  let fail_exit : @Concurrent.Exit[Unit, String] = @Concurrent.Exit::fail("e")
  let int_exit : @Concurrent.Exit[Unit, String] = @Concurrent.Exit::interrupt(
    Shutdown("sig"),
  )
  let ok_exit : @Concurrent.Exit[Unit, String] = @Concurrent.Exit::succeed(())
  assert_eq(@Platform.Runtime::default_exit_code(ok_exit), 0)
  assert_eq(@Platform.Runtime::default_exit_code(fail_exit), 1)
  assert_eq(@Platform.Runtime::default_exit_code(int_exit), 130)
  assert_eq(
    @Platform.Runtime::default_exit_code(fail_exit, error_exit_code=_ => 9),
    9,
  )
  assert_eq(
    @Platform.Runtime::default_exit_code(int_exit, interrupt_exit_code=0),
    0,
  )
  // A cause mixing an interruption with a failure takes the error path
  let mixed : @Concurrent.Exit[Unit, String] = ExitFailure(
    @Concurrent.Cause::interrupt(Shutdown("sig")).combine(
      @Concurrent.Cause::fail("e"),
    ),
  )
  assert_eq(
    @Platform.Runtime::default_exit_code(mixed, error_exit_code=_ => 4),
    4,
  )
  assert_eq(@Platform.Runtime::get_error_reported(ok_exit), false)
  assert_eq(@Platform.Runtime::get_error_reported(int_exit), false)
  assert_eq(@Platform.Runtime::get_error_reported(fail_exit), true)
  assert_eq(
    @Platform.Runtime::get_error_reported(fail_exit, error_reported=_ => false),
    false,
  )
  let codes : Array[Int32] = []
  @Platform.Runtime::default_teardown(fail_exit, c => codes.push(c))
  @Platform.Runtime::default_teardown(int_exit, c => codes.push(c))
  assert_eq(codes, [1, 130])
}
