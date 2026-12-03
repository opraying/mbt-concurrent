///|
fn cli_edge_ctx() -> (@Layer.Context, @Platform.StdioMemoryHandle) {
  let (stdio, handle) = @Platform.Stdio::memory()
  (@Layer.Context::make(@Platform.Stdio::tag(), stdio), handle)
}

///|
/// An empty provider so the shell's NO_COLOR / FORCE_COLOR / TERM never leak into tests.
fn cli_edge_provider() -> @Config.ConfigProvider {
  @Config.ConfigProvider::from_map(Map([]))
}

///|
fn cli_edge_errors(
  out : @Concurrent.Outcome[Unit, @Cli.CliError],
) -> Array[@Cli.CliError] {
  match out {
    Failure(ShowHelp(errors~, ..)) => errors
    Failure(other) => [other]
    _ => []
  }
}

///|
fn cli_edge_tool(
  seen : Array[String],
) -> @Cli.Command[((String?, Bool, String?, Array[String]), Array[String])] {
  let params = @Cli.Param::zip4(
    @Cli.Flag::string("name").with_alias("n").optional().as_param(),
    @Cli.Flag::boolean("verbose").with_alias("v").with_default(false).as_param(),
    @Cli.Flag::string("名前").with_alias("é").optional().as_param(),
    @Cli.Flag::string("tag").with_alias("t").repeated().as_param(),
  ).zip(@Cli.Argument::string("rest").variadic().as_param())
  @Cli.Command::make("tool", params, handler=(p, _) => {
    let ((name, verbose, uni, tags), rest) = p
    seen.push(
      "name=\{@debug.to_string(name)} v=\{verbose} uni=\{@debug.to_string(uni)} tags=\{@debug.to_string(tags)} rest=\{@debug.to_string(rest)}",
    )
    Success(())
  })
}

///|
async test "Cli edge: repeated non-repeatable flags are rejected like Effect's parseFlag" {
  let seen = []
  let cmd = cli_edge_tool(seen)
  let (ctx, _) = cli_edge_ctx()
  let cp = cli_edge_provider()
  let two = @Cli.CliError::invalid_value(
    option="name",
    value="2 occurrences",
    expected="at most 1 value",
    kind=Flag,
  )
  for
    argv in [
      ["--name", "a", "--name", "b"],
      ["-n", "a", "--name=b"],
      ["-n=a", "-n", "b"],
    ] {
    let out = cmd.run_with_args(
      argv[:],
      version="1",
      context=ctx,
      config_provider=cp,
    )
    assert_eq(cli_edge_errors(out), [two])
  }
  // Boolean flags follow the same rule, including a repeat through the negation
  let out = cmd.run_with_args(
    ["-v", "--no-verbose"][:],
    version="1",
    context=ctx,
    config_provider=cp,
  )
  match cli_edge_errors(out) {
    [InvalidValue(option="verbose", value="2 occurrences", ..)] => ()
    other =>
      fail(
        "expected 2 occurrences of --verbose, got \{@debug.to_string(other)}",
      )
  }
  // Repeatable flags still collect every occurrence in order, across aliases
  assert_eq(
    cmd.run_with_args(
      ["--tag", "x", "-t", "y", "--tag=z"][:],
      version="1",
      context=ctx,
      config_provider=cp,
    ),
    Success(()),
  )
  assert_eq(seen, [
    "name=None v=false uni=None tags=[\"x\", \"y\", \"z\"] rest=[]",
  ])
}

///|
async test "Cli edge: missing flag values, empty inline values, and option-like values" {
  let seen = []
  let cmd = cli_edge_tool(seen)
  let (ctx, _) = cli_edge_ctx()
  let cp = cli_edge_provider()
  let missing = @Cli.CliError::invalid_value(
    option="name",
    value="",
    expected="string",
    kind=Flag,
  )
  for
    argv in [["--name"], ["-n"], ["--name", "--verbose"], ["-vn"], ["-n", "--"]] {
    let out = cmd.run_with_args(
      argv[:],
      version="1",
      context=ctx,
      config_provider=cp,
    )
    assert_eq(cli_edge_errors(out), [missing])
  }
  assert_eq(seen, [])
  // An explicit empty value and a lone "-" are real values
  for argv in [["--name="], ["--name", "-"], ["-n", "-5"]] {
    assert_eq(
      cmd.run_with_args(argv[:], version="1", context=ctx, config_provider=cp),
      Success(()),
    )
  }
  assert_eq(seen, [
    "name=Some(\"\") v=false uni=None tags=[] rest=[]", "name=Some(\"-\") v=false uni=None tags=[] rest=[]",
    "name=Some(\"-5\") v=false uni=None tags=[] rest=[]",
  ])
}

///|
async test "Cli edge: -- ends options, lone - is positional, and clusters split per character" {
  let seen = []
  let cmd = cli_edge_tool(seen)
  let (ctx, _) = cli_edge_ctx()
  let cp = cli_edge_provider()
  let ok = (argv : Array[String]) => {
    cmd.run_with_args(argv[:], version="1", context=ctx, config_provider=cp)
  }
  assert_eq(ok(["-", "--", "--name", "-v", "--", "--help"]), Success(()))
  assert_eq(ok(["-vn", "x", "--", "-vn"]), Success(()))
  assert_eq(ok(["-vt=a=b", "-t", "c"]), Success(()))
  assert_eq(seen, [
    "name=None v=false uni=None tags=[] rest=[\"-\", \"--name\", \"-v\", \"--\", \"--help\"]",
    "name=Some(\"x\") v=true uni=None tags=[] rest=[\"-vn\"]", "name=None v=true uni=None tags=[\"a=b\", \"c\"] rest=[]",
  ])
  // Like Effect's lexer, a cluster never carries an attached value without "=":
  // -tc is -t (missing its value) followed by an unknown -c
  match cli_edge_errors(ok(["-tc"])) {
    [
      InvalidValue(option="tag", value="", ..),
      UnrecognizedOption(option="-c", ..),
    ] => ()
    other =>
      fail(
        "expected -t missing value and unknown -c, got \{@debug.to_string(other)}",
      )
  }
  // --help after -- is an operand, not a request for help
  let (ctx2, handle) = cli_edge_ctx()
  assert_eq(
    cmd.run_with_args(
      ["--", "--help"][:],
      version="1",
      context=ctx2,
      config_provider=cp,
    ),
    Success(()),
  )
  assert_eq(handle.stdout_string(), "")
}

///|
async test "Cli edge: unicode flag names, short aliases, and values round-trip" {
  let seen = []
  let cmd = cli_edge_tool(seen)
  let (ctx, _) = cli_edge_ctx()
  let cp = cli_edge_provider()
  let ok = (argv : Array[String]) => {
    cmd.run_with_args(argv[:], version="1", context=ctx, config_provider=cp)
  }
  assert_eq(ok(["--名前=値", "😀", "ünï"]), Success(()))
  assert_eq(ok(["--名前", "a=b", "--name", "日本語"]), Success(()))
  assert_eq(ok(["-é", "🎉"]), Success(()))
  assert_eq(ok(["-vé=x"]), Success(()))
  assert_eq(seen, [
    "name=None v=false uni=Some(\"値\") tags=[] rest=[\"😀\", \"ünï\"]", "name=Some(\"日本語\") v=false uni=Some(\"a=b\") tags=[] rest=[]",
    "name=None v=false uni=Some(\"🎉\") tags=[] rest=[]", "name=None v=true uni=Some(\"x\") tags=[] rest=[]",
  ])
  // Unknown unicode flags are reported verbatim with suggestions
  match cli_edge_errors(ok(["--名"])) {
    [UnrecognizedOption(option="--名", suggestions~, ..)] =>
      assert_true(suggestions.contains("--名前"))
    other =>
      fail("expected UnrecognizedOption(--名), got \{@debug.to_string(other)}")
  }
}

///|
async test "Cli edge: boolean negation forms and literal values" {
  let seen = []
  let cmd = cli_edge_tool(seen)
  let (ctx, _) = cli_edge_ctx()
  let cp = cli_edge_provider()
  let ok = (argv : Array[String]) => {
    cmd.run_with_args(argv[:], version="1", context=ctx, config_provider=cp)
  }
  for
    argv in [
      ["--verbose"],
      ["--no-verbose"],
      ["--verbose=false"],
      ["--verbose", "yes"],
      ["-v", "0"],
      ["--verbose", "word"],
    ] {
    assert_eq(ok(argv), Success(()))
  }
  let vs = seen.map(s => s.contains("v=true"))
  assert_eq(vs, [true, false, false, true, false, true])
  // "word" is not a boolean literal, so it stays positional
  assert_true(seen[5].has_suffix("rest=[\"word\"]"))
  match cli_edge_errors(ok(["--no-verbose=true"])) {
    [InvalidValue(option="verbose", value="true", ..)] => ()
    other =>
      fail(
        "expected InvalidValue for --no-verbose=true, got \{@debug.to_string(other)}",
      )
  }
  match cli_edge_errors(ok(["--verbose=maybe"])) {
    [InvalidValue(option="verbose", value="maybe", ..)] => ()
    other =>
      fail(
        "expected InvalidValue for --verbose=maybe, got \{@debug.to_string(other)}",
      )
  }
}

///|
async test "Cli edge: help output is plain text unless colour is explicitly configured" {
  let cmd = @Cli.Command::make(
    "tool",
    @Cli.Flag::string("name")
    .with_alias("n")
    .with_description("Who to greet")
    .optional()
    .as_param(),
    handler=(_, _) => Success(()),
  ).with_description("Greets people")
  // Empty provider: no colour, regardless of the process environment
  let (ctx, handle) = cli_edge_ctx()
  assert_eq(
    cmd.run_with_args(
      ["--help"][:],
      version="1",
      context=ctx,
      config_provider=cli_edge_provider(),
    ),
    Success(()),
  )
  let plain = handle.stdout_string()
  assert_false(plain.contains("\u{1b}"))
  assert_true(plain.contains("Greets people"))
  assert_true(plain.contains("--name"))
  assert_true(plain.contains("-n"))
  assert_true(plain.contains("Who to greet"))
  // -h is the same request
  let (ctx_h, handle_h) = cli_edge_ctx()
  assert_eq(
    cmd.run_with_args(
      ["-h"][:],
      version="1",
      context=ctx_h,
      config_provider=cli_edge_provider(),
    ),
    Success(()),
  )
  assert_eq(handle_h.stdout_string(), plain)
  // FORCE_COLOR from an explicit provider turns colour on even without a TTY
  let (ctx2, handle2) = cli_edge_ctx()
  let forced = @Config.ConfigProvider::from_map(Map([("FORCE_COLOR", "1")]))
  assert_eq(
    cmd.run_with_args(
      ["--help"][:],
      version="1",
      context=ctx2,
      config_provider=forced,
    ),
    Success(()),
  )
  assert_true(handle2.stdout_string().contains("\u{1b}["))
  // Pinned capabilities in the context win over the provider
  let (ctx3, handle3) = cli_edge_ctx()
  let pinned = ctx3.add(
    @Cli.TerminalCapabilities::tag(),
    @Cli.TerminalCapabilities::make(),
  )
  assert_eq(
    cmd.run_with_args(
      ["--help"][:],
      version="1",
      context=pinned,
      config_provider=forced,
    ),
    Success(()),
  )
  assert_eq(handle3.stdout_string(), plain)
  // NO_COLOR beats FORCE_COLOR
  let (ctx4, handle4) = cli_edge_ctx()
  let both = @Config.ConfigProvider::from_map(
    Map([("FORCE_COLOR", "1"), ("NO_COLOR", "1")]),
  )
  assert_eq(
    cmd.run_with_args(
      ["--help"][:],
      version="1",
      context=ctx4,
      config_provider=both,
    ),
    Success(()),
  )
  assert_eq(handle4.stdout_string(), plain)
}

///|
fn cli_edge_hostile_descriptor() -> @Cli.CommandDescriptor {
  {
    name: "tool",
    description: None,
    flags: [
      {
        name: "out$(touch PWNED)",
        aliases: ["o"],
        description: None,
        value_type: String,
        optional_value: false,
        repeatable: false,
        negation: None,
      },
      {
        name: "v*",
        aliases: [],
        description: None,
        value_type: Boolean,
        optional_value: false,
        repeatable: false,
        negation: Some("no-v*"),
      },
    ],
    arguments: [],
    subcommands: [
      {
        name: "$(touch PWNED)|*",
        description: None,
        flags: [],
        arguments: [],
        subcommands: [
          {
            name: "it's",
            description: None,
            flags: [],
            arguments: [],
            subcommands: [],
          },
        ],
      },
    ],
  }
}

///|
test "Cli edge: completion scripts never evaluate command, subcommand, or flag names" {
  let d = cli_edge_hostile_descriptor()
  let exe = "my tool\n$(touch PWNED)"
  let bash = @Cli.Completions::generate(exe, Bash, d)
  let bash_lines = bash.split("\n").map(l => l.to_owned()).collect()
  // A newline in the executable name cannot escape the header comment
  assert_eq(bash_lines[0], "###-begin-my tool $(touch PWNED)-completions-###")
  // case patterns are quoted literals
  assert_true(
    bash.contains(
      "      '$(touch PWNED)|*')\n        _tool___touch_PWNED___ \"$i\"",
    ),
  )
  assert_true(bash.contains("      'it'\\''s')\n"))
  assert_true(bash.contains("      '--out$(touch PWNED)'|-o) _skip_next=1 ;;"))
  assert_true(bash.contains("      '--out$(touch PWNED)'=*|-o=*) ;;"))
  // compgen -W re-expands its word list, so every metacharacter is backslash-escaped
  assert_true(
    bash.contains(
      "_filtered_flags+=\" --out\\\\\\$\\\\(touch\\\\ PWNED\\\\) -o\"",
    ),
  )
  assert_true(bash.contains("_filtered_flags+=\" --v\\\\* --no-v\\\\*\""))
  assert_true(
    bash.contains(
      "complete -F _my_tool___touch_PWNED_ 'my tool\n$(touch PWNED)'\n",
    ),
  )
  // Ordinary names stay bare so existing scripts are unchanged
  let plain_bash = @Cli.Completions::generate("tool", Bash, {
    ..d,
    flags: [],
    subcommands: [{ ..d.subcommands[0], name: "sub", }],
  })
  assert_true(plain_bash.contains("      sub)\n        _tool_sub \"$i\""))
  assert_true(plain_bash.contains("complete -F _tool tool\n"))
  let zsh = @Cli.Completions::generate(exe, Zsh, d)
  assert_true(zsh.has_prefix("#compdef my tool $(touch PWNED)\n"))
  assert_true(
    zsh.contains(
      "        '$(touch PWNED)|*')\n          _tool___touch_PWNED___",
    ),
  )
  assert_true(zsh.contains("        'it'\\''s')\n"))
  let fish = @Cli.Completions::generate(exe, Fish, d)
  assert_true(
    fish.has_prefix("###-begin-my tool $(touch PWNED)-completions-###\n"),
  )
  assert_true(fish.contains("-l 'out$(touch PWNED)' -s o -r -f"))
  assert_true(fish.contains("-l 'v*'"))
  assert_true(fish.contains("-l 'no-v*'"))
  assert_true(
    fish.contains("-n '__fish_seen_subcommand_from \\'$(touch PWNED)|*\\'"),
  )
  assert_true(fish.contains("-a '\\\\$\\\\(touch\\\\ PWNED\\\\)\\\\|\\\\*'"))
}
