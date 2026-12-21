///|
test "wave16: Windows shell=true quotes cmd.exe metacharacters via CommandLine::quote_cmd" {
  let tricky = "a&calc|dir<in>out(1)^%PATH%!var!\"q\""
  let spec : StandardCommand = {
    program: "echo",
    arguments: [tricky],
    cwd: None,
    env: {},
    extend_env: true,
    shell: true,
    stdin: Pipe,
    stdout: Pipe,
    stderr: Pipe,
  }
  let (prog, args) = live_resolve_shell_for(spec, windows=true)
  assert_eq(prog, "cmd.exe")
  assert_eq(args.length(), 2)
  assert_eq(args[0], "/C")
  let expected_arg = CommandLine::quote_cmd(tricky[:])
  assert_eq(args[1], "echo \{expected_arg}")
  assert_true(args[1].contains("^&"))
  assert_true(args[1].contains("^|"))
  assert_true(args[1].contains("^<"))
  assert_true(args[1].contains("^>"))
  assert_true(args[1].contains("^("))
  assert_true(args[1].contains("^)"))
  assert_true(args[1].contains("^^"))
  assert_true(args[1].contains("^%"))
  assert_true(args[1].contains("^!"))
}

///|
test "wave16: Windows shell=true rejects newline in arguments" {
  let spec : StandardCommand = {
    program: "echo",
    arguments: ["line1\nline2"],
    cwd: None,
    env: {},
    extend_env: true,
    shell: true,
    stdin: Pipe,
    stdout: Pipe,
    stderr: Pipe,
  }
  let rejected = try {
    ignore(live_resolve_shell_for(spec, windows=true))
    false
  } catch {
    BadArgument(_) => true
    _ => false
  }
  assert_true(rejected)
}
