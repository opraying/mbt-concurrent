///|
/// Environment variable that turns the first test of this file into a worker
/// running a CLI with no `Stdio` in its context.
const CLI_ERR_ENV : String = "MBT_CLI_STDERR_WORKER"

///|
fn cli_err_command() -> @Cli.Command[Int32] {
  @Cli.Command::make("tool", @Cli.Flag::integer("count").as_param(), handler=(
    _,
    _,
  ) => @Concurrent.Outcome::Success(()))
}

///|
/// Worker half (test index 0): a no-op unless spawned by the coordinator.
async test "cli stderr worker (no-op unless spawned by the coordinator)" {
  guard @env.get_env_vars().get(CLI_ERR_ENV) is Some(_) else { return }
  // an invalid invocation and a user error, both without a Stdio service
  ignore(cli_err_command().run_with_args(["--count", "abc"][:], version="1"))
  let failing = @Cli.Command::make(
    "fails",
    @Cli.Flag::boolean("x").as_param(),
    handler=(_, _) => Failure(@Cli.CliError::user_error("disk full")),
  )
  ignore(failing.run_with_args(["--x"][:], version="1"))
}

///|
async test "Cli prints diagnostics to stderr and help to stdout without a Stdio service" {
  // what the default presenter writes, captured in-process
  let (stdio, handle) = @Platform.Stdio::memory()
  ignore(
    cli_err_command().run_with_args(
      ["--count", "abc"][:],
      version="1",
      context=@Layer.Context::make(@Platform.Stdio::tag(), stdio),
      // no FORCE_COLOR/TERM from the host: plain text, like the child's
      config_provider=@Config.ConfigProvider::from_entries([][:]),
    ),
  )
  let help = handle.stdout_string().trim().to_owned()
  let diagnostics = handle.stderr_string().trim().to_owned()
  assert_true(help.length() > 0)
  assert_true(diagnostics.length() > 0)
  // the same CLI in a child process with no Stdio in its context
  let args = @env.args()
  guard args.length() > 0 else { fail("no argv[0]") }
  let fs = @Platform.FileSystem::live()
  let tmp = match fs.make_temp_directory(prefix="mbt-cli-stderr") {
    Success(p) => p
    other => fail("temp dir: \{other.map(_ => ())}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  let child = @Platform.ChildProcess::make(
    args[0],
    // the native test driver's selector: test 0 of this file
    args=["cli_stderr_live_test.mbt:0-1"][:],
    stdin=Ignore,
    stdout=ToFile(tmp + "/out"),
    stderr=ToFile(tmp + "/err"),
  ).with_env([(CLI_ERR_ENV, "1")][:])
  match @Platform.ChildProcessSpawner::live().exit_code(child) {
    Success(_) => ()
    other => fail("child: \{other.map(_ => ())}")
  }
  let read = async fn(path : String) -> String {
    match fs.read_file_string(path) {
      Success(s) => s
      other => fail("read \{path}: \{other.map(_ => ())}")
    }
  }
  let out = read(tmp + "/out")
  let err = read(tmp + "/err")
  assert_true(err.contains(diagnostics), msg="stderr: \{err}")
  assert_false(out.contains(diagnostics), msg="stdout: \{out}")
  assert_true(out.contains(help), msg="stdout: \{out}")
  assert_true(err.contains("disk full"), msg="stderr: \{err}")
  assert_false(out.contains("disk full"), msg="stdout: \{out}")
}
