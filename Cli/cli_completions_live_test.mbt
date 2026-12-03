///|
/// A command tree exercising hyphenated names, nested subcommands, aliases,
/// negations, and choices that need quoting.
fn compl_live_descriptor() -> @Cli.CommandDescriptor {
  let sub = @Cli.Command::make(
    "run-task",
    @Cli.Flag::choice("mode", ["fast", "it's", "a b", "$HOME"][:])
    .with_description("Mode: it's \"quoted\" `x` [y]")
    .as_param()
    .zip(@Cli.Argument::string("target").as_param()),
  ).with_description("Run it's task")
  let nested = @Cli.Command::empty("db").with_subcommands(
    [@Cli.Command::empty("migrate").erase()][:],
  )
  let root = @Cli.Command::make(
    "my-cli",
    @Cli.Flag::boolean("verbose").with_alias("v").as_param(),
  ).with_subcommands([sub.erase(), nested.erase()][:])
  @Cli.Completions::from_command(root.erase())
}

///|
/// Run `program args`; `None` when the program is not installed (the check is
/// skipped), otherwise its exit code and combined output.
async fn compl_run(
  program : String,
  args : ArrayView[String],
) -> (Int32, String)? {
  let cmd = @Platform.ChildProcess::make(program, args~, stdin=Ignore)
  match @Platform.ChildProcessSpawner::live().string(cmd, include_stderr=true) {
    Success(out) =>
      match @Platform.ChildProcessSpawner::live().exit_code(cmd) {
        Success(code) => Some((code, out))
        other => fail("\{program}: \{other.map(_ => ())}")
      }
    Failure(err) if err.is_not_found() => None
    other => fail("\{program}: \{other.map(_ => ())}")
  }
}

///|
async test "Completions: generated bash, zsh and fish scripts pass the shells' syntax check" {
  let fs = @Platform.FileSystem::live()
  let dir = match fs.make_temp_directory(prefix="mbt-cli-compl") {
    Success(d) => d
    other => fail("temp dir: \{other.map(_ => ())}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(dir, recursive=true, force=true))
  })
  let desc = compl_live_descriptor()
  let cases : Array[(@Cli.Shell, String, Array[String])] = [
    (Bash, "bash", ["--norc", "--noprofile", "-n"]),
    (Zsh, "zsh", ["-f", "-n"]),
    (Fish, "fish", ["--no-config", "-n"]),
  ]
  for case in cases {
    let (shell, program, flags) = case
    let path = "\{dir}/completion.\{program}"
    let script = @Cli.Completions::generate("my-cli", shell, desc)
    match fs.write_file_string(path, script) {
      Success(_) => ()
      other => fail("write \{path}: \{other.map(_ => ())}")
    }
    let args = flags.copy()
    args.push(path)
    match compl_run(program, args[:]) {
      None => () // shell not installed on this host: nothing to validate
      Some((code, out)) =>
        if code != 0 {
          fail(
            "\{program} -n rejected the generated script (exit \{code}):\n\{out}\n---\n\{script}",
          )
        }
    }
  }
}

///|
async test "Completions: generated bash script completes subcommands, flags and quoted choices" {
  let fs = @Platform.FileSystem::live()
  let dir = match fs.make_temp_directory(prefix="mbt-cli-compl") {
    Success(d) => d
    other => fail("temp dir: \{other.map(_ => ())}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(dir, recursive=true, force=true))
  })
  let path = "\{dir}/completion.bash"
  let script = @Cli.Completions::generate(
    "my-cli",
    Bash,
    compl_live_descriptor(),
  )
  match fs.write_file_string(path, script) {
    Success(_) => ()
    other => fail("write: \{other.map(_ => ())}")
  }
  // `t WORD...` completes the last word and prints each candidate as [candidate].
  let driver =
    #|source "$1"
    #|t() { COMP_WORDS=("$@"); COMP_CWORD=$(($# - 1)); COMP_LINE="$*"; COMP_POINT=${#COMP_LINE}; COMPREPLY=(); _my_cli "$1" "${COMP_WORDS[COMP_CWORD]}" "${COMP_WORDS[COMP_CWORD-1]}"; printf '[%s]' "${COMPREPLY[@]}"; echo; }
    #|t my-cli ''
    #|t my-cli r
    #|t my-cli run-task --mode ''
    #|t my-cli run-task --mode i
    #|t my-cli -v d
    #|t my-cli db m
    #|t my-cli --verbose run-task --m
    #|t my-cli --v
  match
    compl_run("bash", ["--norc", "--noprofile", "-c", driver, "bash", path][:]) {
    None => ()
    Some((code, out)) => {
      assert_eq(code, 0)
      assert_eq(
        out,
        (
          #|[run-task][db]
          #|[run-task]
          #|[fast][it\'s][a\ b][\$HOME]
          #|[it\'s]
          #|[db]
          #|[migrate]
          #|[--mode]
          #|[--verbose]
          #|
        ),
      )
    }
  }
}
