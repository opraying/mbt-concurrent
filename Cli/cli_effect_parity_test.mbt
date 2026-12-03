///|
async test "Effect parity 01: child local_flags may reuse parent local_flags names" {
  let ws_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("ep.ws")
  let messages : Array[String] = []
  let chat = @Cli.Command::make("chat", @Cli.Flag::string("model").as_param(), handler=(
    model,
    ctx,
  ) => {
    let ws = ctx.get(ws_tag).unwrap_or("none")
    messages.push("chat:ws=\{ws}:model=\{model}")
    @Concurrent.Outcome::Success(())
  })
  let root = @Cli.Command::make("tool", @Cli.Flag::string("model").as_param(), handler=(
      model,
      ctx,
    ) => {
      let ws = ctx.get(ws_tag).unwrap_or("none")
      messages.push("root:ws=\{ws}:model=\{model}")
      @Concurrent.Outcome::Success(())
    })
    .with_shared_flags(ws_tag, @Cli.Flag::string("workspace").as_param())
    .with_subcommands([chat.erase()][:])

  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  assert_eq(
    root.run_with_args(
      ["--workspace", "docs", "chat", "--model", "gpt-4o-mini"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    root.run_with_args(
      ["--workspace", "docs", "--model", "gpt-4o"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(messages, [
    "chat:ws=docs:model=gpt-4o-mini", "root:ws=docs:model=gpt-4o",
  ])
}

///|
async test "Effect parity 02: DuplicateOption eagerly rejects shared_flags vs child flags regardless of order" {
  let shared_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "ep.shared",
  )
  let child = @Cli.Command::make(
    "run",
    @Cli.Flag::string("shared").as_param(),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // Case A: with_shared_flags BEFORE with_subcommands, even when invoked with [] (eager)
  let p1 = @Cli.Command::empty("tool")
    .with_shared_flags(shared_tag, @Cli.Flag::string("shared").as_param())
    .with_subcommands([child.erase()][:])
  match p1.run_with_args([], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_eq(
        errors[0],
        @Cli.CliError::duplicate_option(
          "shared",
          parent_command="tool",
          child_command="run",
        ),
      )
    }
    _ => fail("expected eager DuplicateOption before subcommand dispatch")
  }

  // Case B: with_shared_flags AFTER with_subcommands
  let p2 = @Cli.Command::empty("tool")
    .with_subcommands([child.erase()][:])
    .with_shared_flags(shared_tag, @Cli.Flag::string("shared").as_param())
  match
    p2.run_with_args(["run", "--shared", "v"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_eq(
        errors[0],
        @Cli.CliError::duplicate_option(
          "shared",
          parent_command="tool",
          child_command="run",
        ),
      )
    }
    _ =>
      fail(
        "expected DuplicateOption when with_shared_flags follows with_subcommands",
      )
  }
}

///|
async test "Effect parity 03: DuplicateOption eagerly detects grandparent shared_flags colliding with grandchild" {
  let env_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("ep.env")
  let leaf = @Cli.Command::make("apply", @Cli.Flag::string("env").as_param(), handler=(
    _,
    _,
  ) => @Concurrent.Outcome::Success(()))
  let mid = @Cli.Command::empty("infra").with_subcommands([leaf.erase()][:])
  let root = @Cli.Command::empty("cli")
    .with_shared_flags(env_tag, @Cli.Flag::string("env").as_param())
    .with_subcommands([mid.erase()][:])
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  match root.run_with_args(["infra"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_eq(
        errors[0],
        @Cli.CliError::duplicate_option(
          "env",
          parent_command="cli",
          child_command="apply",
        ),
      )
    }
    _ => fail("expected multi-level DuplicateOption")
  }
}

///|
async test "Effect parity 04: UnrecognizedOption strips =value before Levenshtein suggestions and accumulates errors" {
  let cmd = @Cli.Command::make(
    "tool",
    @Cli.Flag::boolean("verbose")
    .with_default(false)
    .as_param()
    .zip(@Cli.Flag::string("secret").with_hidden().optional().as_param()),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // Typo with =value strips =true before computing Levenshtein distance
  match cmd.run_with_args(["--verbos=true"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnrecognizedOption(option~, suggestions~, ..) => {
          assert_eq(option, "--verbos")
          assert_eq(suggestions, ["--verbose"])
        }
        _ => fail("expected UnrecognizedOption")
      }
    }
    _ => fail("expected Failure(ShowHelp)")
  }

  // Hidden flag is never revealed in suggestions, and multiple errors accumulate
  match
    cmd.run_with_args(
      ["--secrt", "--unknown1", "--unknown2"][:],
      version="1.0.0",
      context=ctx,
    ) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 3)
      match errors[0] {
        @Cli.CliError::UnrecognizedOption(option~, suggestions~, ..) => {
          assert_eq(option, "--secrt")
          assert_false(suggestions.contains("--secret"))
        }
        _ => fail("expected UnrecognizedOption")
      }
    }
    _ => fail("expected 3 accumulated UnrecognizedOption errors")
  }
}

///|
async test "Effect parity 05: UnknownSubcommand suggests subcommand alias_name and omits unlisted" {
  let install_cmd = @Cli.Command::empty("install", handler=(_, _) => {
    @Concurrent.Outcome::Success(())
  }).with_alias("add")
  let hidden_cmd = @Cli.Command::empty("adx", handler=(_, _) => {
    @Concurrent.Outcome::Success(())
  }).unlisted()
  let root = @Cli.Command::empty("pkg").with_subcommands(
    [install_cmd.erase(), hidden_cmd.erase()][:],
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  match root.run_with_args(["ad"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnknownSubcommand(subcommand~, suggestions~, ..) => {
          assert_eq(subcommand, "ad")
          assert_eq(suggestions, ["add"])
          assert_false(suggestions.contains("adx"))
        }
        _ => fail("expected UnknownSubcommand")
      }
    }
    _ => fail("expected ShowHelp with UnknownSubcommand")
  }
}

///|
async test "Effect parity 06: missing Choice flag value reports pipe-separated a | b | c" {
  let cmd = @Cli.Command::make(
    "demo",
    @Cli.Flag::choice("size", ["small", "medium", "large"][:])
    .optional()
    .as_param(),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  let (stdio, handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  match cmd.run_with_args(["--size"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::InvalidValue(option~, value~, expected~, kind~) => {
          assert_eq(option, "size")
          assert_eq(value, "")
          assert_eq(expected, "small | medium | large")
          assert_eq(kind, @Cli.ParamKind::Flag)
        }
        _ => fail("expected InvalidValue for missing Choice flag")
      }
      assert_true(
        handle
        .stderr_string()
        .contains(
          "Missing value for flag --size. Expected: small | medium | large",
        ),
      )
    }
    _ => fail("expected ShowHelp for missing choice value")
  }
}

///|
test "Effect parity 07: ANSI and OSC control-character escaping in error formatting" {
  let plain = @Cli.CliOutput::default_formatter(colors=false)
  let colored = @Cli.CliOutput::default_formatter(colors=true)

  let e_flag = @Cli.CliError::unrecognized_option(
    "--foo\u{001b}]52;c;bWFsaWNpb3Vz\u{0007}",
  )
  assert_eq(
    (plain.format_cli_error)(e_flag),
    "Unrecognized flag: --foo\\x1b]52;c;bWFsaWNpb3Vz\\x07",
  )

  let e_sub = @Cli.CliError::unknown_subcommand(
    "deplyo\u{001b}]8;;https://example.com\u{0007}",
  )
  assert_eq(
    (colored.format_error)(e_sub),
    "\n\u{001b}[1m\u{001b}[31mERROR\u{001b}[0m\n  Unknown subcommand \"deplyo\\x1b]8;;https://example.com\\x07\"\u{001b}[0m",
  )

  let e_arg = @Cli.CliError::invalid_value(
    option="count",
    value="12\u{001b}]52;c;bWFsaWNpb3Vz\u{0007}\u{007f}",
    expected="an integer",
    kind=@Cli.ParamKind::Argument,
  )
  assert_eq(
    (plain.format_errors)([e_arg][:]),
    "\nERROR\n  Invalid value for argument <count>: \"12\\x1b]52;c;bWFsaWNpb3Vz\\x07\\x7f\". Expected: an integer",
  )
}

///|
test "Effect parity 08: error formatting preserves multi-line suggestions, line feeds, and tabs" {
  let plain = @Cli.CliOutput::default_formatter(colors=false)
  assert_eq((plain.format_errors)([]), "")

  let errors = [
    @Cli.CliError::unrecognized_option("--deplyo", suggestions=["--deploy"][:]),
    @Cli.CliError::unknown_subcommand(
      "usrs",
      parent=["app"][:],
      suggestions=["users"][:],
    ),
  ]
  let formatted = (plain.format_errors)(errors[:])
  assert_true(formatted.contains("ERRORS"))
  assert_true(
    formatted.contains(
      "Unrecognized flag: --deplyo\n\n  Did you mean this?\n    --deploy",
    ),
  )
  assert_true(
    formatted.contains(
      "Unknown subcommand \"usrs\" for \"app\"\n\n  Did you mean this?\n    users",
    ),
  )

  let e_nl = @Cli.CliError::invalid_value(
    option="count",
    value="twelve",
    expected="one line\n\tcontinuation",
    kind=@Cli.ParamKind::Argument,
  )
  assert_eq(
    (plain.format_cli_error)(e_nl),
    "Invalid value for argument <count>: \"twelve\". Expected: one line\n\tcontinuation",
  )
}

///|
test "Effect parity 09: UserError fallback order and control-character escaping" {
  let plain = @Cli.CliOutput::default_formatter(colors=false)
  let e1 = @Cli.CliError::user_error(
    "raw cause",
    user_message="Friendly\u{001b}[31m",
  )
  assert_eq(e1.user_message(), Some("Friendly\u{001b}[31m"))
  assert_eq((plain.format_cli_error)(e1), "Friendly\\x1b[31m")

  let e2 = @Cli.CliError::user_error("cause only", user_message="")
  assert_eq(e2.message(), "cause only")

  let e3 = @Cli.CliError::user_error("", user_message="")
  assert_eq(e3.message(), "An error occurred")
}

///|
test "Effect parity 10: InvalidValue avoids double Expected prefix and UnexpectedArgument pluralizes" {
  let e1 = @Cli.CliError::invalid_value(
    option="x",
    value="bad",
    expected="Expected: a valid value",
    kind=@Cli.ParamKind::Flag,
  )
  assert_eq(
    e1.message(),
    "Invalid value for flag --x: \"bad\". Expected: a valid value",
  )
  let e2 = @Cli.CliError::invalid_value(
    option="x",
    value="",
    expected="Expected a valid value",
    kind=@Cli.ParamKind::Flag,
  )
  assert_eq(e2.message(), "Missing value for flag --x. Expected a valid value")

  let e_many = @Cli.CliError::unexpected_argument(["one", "two"][:])
  assert_eq(
    e_many.message(),
    "Unexpected positional arguments: \"one\", \"two\"",
  )
}

///|
async test "Effect parity 11: --query=left=right preserves every equals sign" {
  let seen : Ref[String] = { val: "", }
  let cmd = @Cli.Command::make(
    "search",
    @Cli.Flag::string("query").as_param(),
    handler=(q, _) => {
      seen.val = q
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  assert_eq(
    cmd.run_with_args(["--query=left=right"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen.val, "left=right")
}

///|
async test "Effect parity 12: -vn=3 short option cluster assigns inline value to last flag" {
  let seen : Ref[(Bool, Int32)?] = { val: None, }
  let cmd = @Cli.Command::make(
    "tool",
    @Cli.Flag::boolean("verbose")
    .with_alias("v")
    .with_default(false)
    .as_param()
    .zip(@Cli.Flag::integer("num").with_alias("n").as_param()),
    handler=(pair, _) => {
      seen.val = Some(pair)
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  assert_eq(
    cmd.run_with_args(["-vn=3"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen.val, Some((true, 3)))
}

///|
async test "Effect parity 13: --=value is treated as plain positional value" {
  let seen : Ref[String] = { val: "", }
  let cmd = @Cli.Command::make(
    "echo",
    @Cli.Argument::string("word").as_param(),
    handler=(w, _) => {
      seen.val = w
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  assert_eq(
    cmd.run_with_args(["--=value"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen.val, "--=value")
}

///|
async test "Effect parity 14: negative numbers lex as values while -1a lexes as short options" {
  let seen : Ref[(Double, Int32, Double, Double)?] = { val: None, }
  let geo = @Cli.Command::make(
    "geo",
    @Cli.Param::zip4(
      @Cli.Flag::float("lon").as_param(),
      @Cli.Argument::integer("a").as_param(),
      @Cli.Argument::float("b").as_param(),
      @Cli.Argument::float("c").as_param(),
    ),
    handler=(v, _) => {
      seen.val = Some(v)
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  assert_eq(
    geo.run_with_args(
      ["--lon", "-3.70", "-2", "-.5", "-1e3"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen.val, Some((-3.7, -2, -0.5, -1000.0)))

  // -1a is two short options -1 and -a, NOT a negative number
  let short_seen : Ref[(Bool, Bool)?] = { val: None, }
  let opts = @Cli.Command::make(
    "opts",
    @Cli.Flag::boolean("one")
    .with_alias("1")
    .with_default(false)
    .as_param()
    .zip(
      @Cli.Flag::boolean("all").with_alias("a").with_default(false).as_param(),
    ),
    handler=(v, _) => {
      short_seen.val = Some(v)
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(
    opts.run_with_args(["-1a"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(short_seen.val, Some((true, true)))
}

///|
async test "Effect parity 15: rejects parent local_flags before subcommand without leaking value into child args" {
  let ws_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("ep15.ws")
  let child_ran : Ref[Bool] = { val: false, }
  let chat = @Cli.Command::make(
    "chat",
    @Cli.Flag::string("topic")
    .as_param()
    .zip(@Cli.Argument::string("extra").variadic().as_param()),
    handler=(_, _) => {
      child_ran.val = true
      @Concurrent.Outcome::Success(())
    },
  )
  let root = @Cli.Command::make("tool", @Cli.Flag::string("model").as_param())
    .with_shared_flags(ws_tag, @Cli.Flag::string("workspace").as_param())
    .with_subcommands([chat.erase()][:])
  let (stdio, handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  match
    root.run_with_args(
      ["--workspace", "docs", "--model", "gpt-4o", "chat", "--topic", "bugs"][:],
      version="1.0.0",
      context=ctx,
    ) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_false(child_ran.val)
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnrecognizedOption(option~, command~, ..) => {
          assert_eq(option, "--model")
          assert_eq(command, Some(["tool", "chat"]))
        }
        _ => fail("expected UnrecognizedOption for parent local flag")
      }
      assert_true(
        handle
        .stderr_string()
        .contains("Unrecognized flag: --model in command tool chat"),
      )
      assert_false(handle.stderr_string().contains("gpt-4o"))
    }
    _ => fail("expected ShowHelp with UnrecognizedOption")
  }
}

///|
async test "Effect parity 16: consumes explicit boolean literals on --flag <lit> without stealing positional words" {
  let seen : Array[(Bool, Array[String])] = []
  let cmd = @Cli.Command::make(
    "tool",
    @Cli.Flag::boolean("verbose")
    .as_param()
    .zip(@Cli.Argument::string("files").variadic().as_param()),
    handler=(v, _) => {
      seen.push(v)
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  assert_eq(
    cmd.run_with_args(["--verbose", "false"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd.run_with_args(["--verbose", "0"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd.run_with_args(["--verbose", "yes"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd.run_with_args(["--verbose", "off"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd.run_with_args(["--verbose", "1"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd.run_with_args(
      ["--verbose", "readme.md"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen, [
    (false, []),
    (false, []),
    (true, []),
    (false, []),
    (true, []),
    (true, ["readme.md"]),
  ])
}

///|
async test "Effect parity 17: rejects --no-flag=<val> and --no-flag <lit> without leaking literal into subcommands" {
  let invoked : Ref[Bool] = { val: false, }
  let child = @Cli.Command::empty("child", handler=(_, _) => {
    invoked.val = true
    @Concurrent.Outcome::Success(())
  })
  let root = @Cli.Command::make("tool", @Cli.Flag::boolean("open").as_param(), handler=(
    _,
    _,
  ) => {
    invoked.val = true
    @Concurrent.Outcome::Success(())
  }).with_subcommands([child.erase()][:])
  let (stdio, handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // --no-open=true rejected with InvalidValue
  match
    root.run_with_args(["--no-open=true"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::InvalidValue(option~, value~, expected~, ..) => {
          assert_eq(option, "open")
          assert_eq(value, "true")
          assert_true(
            expected.contains("use --no-open by itself to set --open to false"),
          )
        }
        _ => fail("expected InvalidValue for --no-open=true")
      }
    }
    _ => fail("expected Failure(ShowHelp) for --no-open=true")
  }

  // --no-open false child rejects negated literal and does NOT report UnknownSubcommand("false")
  handle.clear()
  match
    root.run_with_args(
      ["--no-open", "false", "child"][:],
      version="1.0.0",
      context=ctx,
    ) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_false(invoked.val)
      let mut has_inv = false
      let mut has_unknown_false = false
      for e in errors {
        match e {
          @Cli.CliError::InvalidValue(option~, value~, ..) if option == "open" &&
            value == "false" => has_inv = true
          @Cli.CliError::UnknownSubcommand(subcommand~, ..) if subcommand ==
            "false" => has_unknown_false = true
          _ => ()
        }
      }
      assert_true(has_inv)
      assert_false(has_unknown_false)
    }
    _ => fail("expected Failure(ShowHelp) for --no-open false child")
  }
}

///|
async test "Effect parity 18: with_optional_value never consumes next token or literal after --no-flag" {
  let seen1 : Array[(String, Array[String])] = []
  let cmd1 = @Cli.Command::make(
    "app",
    @Cli.Flag::choice("watch", ["first-failure", "until-done"][:])
    .with_alias("w")
    .with_optional_value("first-failure")
    .as_param()
    .zip(@Cli.Argument::string("file").variadic().as_param()),
    handler=(v, _) => {
      seen1.push(v)
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  assert_eq(
    cmd1.run_with_args(["-w", "until-done"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd1.run_with_args(["--watch=until-done"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen1, [("first-failure", ["until-done"]), ("until-done", [])])

  // Boolean with_optional_value does not consume a boolean literal after --no-watch
  let seen2 : Array[(Bool, Array[String])] = []
  let cmd2 = @Cli.Command::make(
    "app",
    @Cli.Flag::boolean("watch")
    .with_optional_value("true")
    .as_param()
    .zip(@Cli.Argument::string("file").variadic().as_param()),
    handler=(v, _) => {
      seen2.push(v)
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(
    cmd2.run_with_args(["--no-watch", "false"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen2, [(false, ["false"])])
}

///|
async test "Effect parity 19: canonical negation beats conflicting alias while disabled negation falls through" {
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  let seen_pref : Ref[(Bool, Bool)?] = { val: None, }
  let cmd_pref = @Cli.Command::make(
    "tool",
    @Cli.Flag::boolean("prompt")
    .as_param()
    .zip(
      @Cli.Flag::boolean("force")
      .with_alias("no-prompt")
      .with_default(false)
      .as_param(),
    ),
    handler=(v, _) => {
      seen_pref.val = Some(v)
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(
    cmd_pref.run_with_args(["--no-prompt"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen_pref.val, Some((false, false)))

  let seen_dis : Ref[(Bool, Bool)?] = { val: None, }
  let cmd_dis = @Cli.Command::make(
    "tool",
    @Cli.Flag::boolean("prompt")
    .with_default(true)
    .without_negation()
    .as_param()
    .zip(
      @Cli.Flag::boolean("force")
      .with_alias("no-prompt")
      .with_default(false)
      .as_param(),
    ),
    handler=(v, _) => {
      seen_dis.val = Some(v)
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(
    cmd_dis.run_with_args(["--no-prompt"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen_dis.val, Some((true, true)))
}

///|
async test "Effect parity 20: subcommand-local --version and short alias override global flags" {
  let captured_ver : Array[String] = []
  let release = @Cli.Command::make(
    "release",
    @Cli.Flag::string("version").as_param(),
    handler=(v, _) => {
      captured_ver.push(v)
      @Concurrent.Outcome::Success(())
    },
  )
  let pkg = @Cli.Command::empty("package").with_subcommands(
    [release.erase()][:],
  )
  let global_out = @Cli.GlobalFlag::setting(
    "output",
    @Cli.Flag::choice("output", ["pretty", "json", "yaml"][:])
    .with_alias("o")
    .with_default("pretty"),
  )
  let captured_out : Array[String] = []
  let report = @Cli.Command::make(
    "report",
    @Cli.Flag::choice("output", ["summary", "json", "csv"][:])
    .with_alias("o")
    .with_default("summary")
    .as_param(),
    handler=(o, _) => {
      captured_out.push(o)
      @Concurrent.Outcome::Success(())
    },
  )
  let root = @Cli.Command::empty("tool")
    .with_global_flags([global_out.as_global_flag()][:])
    .with_subcommands([pkg.erase(), report.erase()][:])

  let (stdio, handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  assert_eq(
    root.run_with_args(
      ["package", "release", "--version", "canary"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(captured_ver, ["canary"])
  assert_false(handle.stdout_string().contains("1.0.0"))

  assert_eq(
    root.run_with_args(["report", "-o", "csv"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(captured_out, ["csv"])
}

///|
async test "Effect parity 21: root local --version vs global --version before subcommand and with shared_flags" {
  let root_hits : Array[(String, Bool)] = []
  let child_hits : Ref[Int32] = { val: 0, }
  let child = @Cli.Command::empty("child", handler=(_, _) => {
    child_hits.val += 1
    @Concurrent.Outcome::Success(())
  })
  let root = @Cli.Command::make(
    "tool",
    @Cli.Flag::string("name")
    .with_default("")
    .as_param()
    .zip(@Cli.Flag::boolean("version").with_default(false).as_param()),
    handler=(pair, _) => {
      root_hits.push(pair)
      @Concurrent.Outcome::Success(())
    },
  ).with_subcommands([child.erase()][:])
  let (stdio, handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // --version before subcommand => global --version wins
  assert_eq(
    root.run_with_args(["--version", "child"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_true(handle.stdout_string().contains("1.0.0"))
  assert_eq(root_hits.length(), 0)
  assert_eq(child_hits.val, 0)

  // --version --name child => "child" is value of --name, NOT a subcommand => root local wins
  handle.clear()
  assert_eq(
    root.run_with_args(
      ["--version", "--name", "child"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_false(handle.stdout_string().contains("1.0.0"))
  assert_eq(root_hits, [("child", true)])

  // --version --name value child => subcommand IS selected => global --version wins
  handle.clear()
  assert_eq(
    root.run_with_args(
      ["--version", "--name", "value", "child"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_true(handle.stdout_string().contains("1.0.0"))

  // shared_flags --version beats global --version both before and after subcommand
  let ver_tag : @Layer.ServiceTag[Bool] = @Layer.ServiceTag::new("ep21.ver")
  let shared_hits : Array[Bool] = []
  let s_child = @Cli.Command::empty("child", handler=(_, c) => {
    shared_hits.push(c.get(ver_tag).unwrap_or(false))
    @Concurrent.Outcome::Success(())
  })
  let s_root = @Cli.Command::empty("tool")
    .with_shared_flags(
      ver_tag,
      @Cli.Flag::boolean("version").with_default(false).as_param(),
    )
    .with_subcommands([s_child.erase()][:])
  handle.clear()
  assert_eq(
    s_root.run_with_args(
      ["--version", "child"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    s_root.run_with_args(
      ["child", "--version"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(shared_hits, [true, true])
  assert_false(handle.stdout_string().contains("1.0.0"))
}

///|
async test "Effect parity 22: bounded variadic leaves trailing operands for following fixed argument" {
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  let captured : Ref[(Array[String], String)?] = { val: None, }
  let copy_cmd = @Cli.Command::make(
    "copy",
    @Cli.Argument::string("value")
    .at_most(2)
    .as_param()
    .zip(@Cli.Argument::string("destination").as_param()),
    handler=(v, _) => {
      captured.val = Some(v)
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(
    copy_cmd.run_with_args(
      ["one", "two", "destination"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(captured.val, Some((["one", "two"], "destination")))

  // Without following fixed argument, leftover operand fails with UnexpectedArgument
  let bounded_only = @Cli.Command::make(
    "only",
    @Cli.Argument::string("value").at_most(2).as_param(),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  match
    bounded_only.run_with_args(
      ["one", "two", "three"][:],
      version="1.0.0",
      context=ctx,
    ) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_eq(errors[0], @Cli.CliError::unexpected_argument(["three"][:]))
    }
    _ => fail("expected UnexpectedArgument for leftover bounded variadic")
  }
}

///|
async test "Effect parity 23: npm-style stacked with_shared_flags and -- trailing operands" {
  let env_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("ep23.env")
  let db_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("ep23.db")
  let seen : Array[String] = []
  let migrate = @Cli.Command::make(
    "migrate",
    @Cli.Argument::string("files").variadic().as_param(),
    handler=(files, ctx) => {
      let e = ctx.get(env_tag).unwrap_or("none")
      let d = ctx.get(db_tag).unwrap_or("none")
      let joined = if files.is_empty() { "" } else { files[0] }
      seen.push("env=\{e}:db=\{d}:first=\{joined}:n=\{files.length()}")
      @Concurrent.Outcome::Success(())
    },
  )
  let root = @Cli.Command::empty("cli")
    .with_shared_flags(
      env_tag,
      @Cli.Flag::string("env").with_default("dev").as_param(),
    )
    .with_shared_flags(
      db_tag,
      @Cli.Flag::string("db").with_default("local").as_param(),
    )
    .with_subcommands([migrate.erase()][:])
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // Shared flags split before and after subcommand, plus -- protecting option-like operand
  assert_eq(
    root.run_with_args(
      [
        "--env", "prod", "migrate", "--db", "pg://prod", "--", "--not-a-flag", "-x",
      ][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen, ["env=prod:db=pg://prod:first=--not-a-flag:n=2"])
}

///|
async test "Effect parity 24: Command::wizard_result handles ancestor shared_flags, Choice, Redacted, optional confirm, variadic, and --" {
  let prof_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("ep24.prof")
  let deploy = @Cli.Command::make(
    "deploy",
    @Cli.Param::zip4(
      @Cli.Flag::choice("region", ["us-east", "eu-west"][:]).as_param(),
      @Cli.Flag::redacted("token").as_param(),
      @Cli.Flag::string("note").optional().as_param(),
      @Cli.Flag::string("tag").at_least(1).as_param(),
    ).zip(@Cli.Argument::string("target").as_param()),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  let root = @Cli.Command::empty("app")
    .with_shared_flags(
      prof_tag,
      @Cli.Flag::string("profile").with_default("default").as_param(),
    )
    .with_subcommands([deploy.erase()][:])

  // Inputs:
  // 1. Set --profile? -> yes -> "staging"
  // 2. Choose subcommand -> "1" (deploy)
  // 3. Select --region -> "2" (eu-west)
  // 4. Value for --token (password) -> "-hunter2"
  // 5. Set --note? -> no
  // 6. Count for --tag -> "2", then "-v", then "release"
  // 7. Value for <target> -> "true" (protected by `--`!)
  let (term, handle) = @Platform.Terminal::memory(
    lines=[
        "yes", "staging", "1", "2", "-hunter2", "no", "2", "-v", "release", "true",
      ][:],
  )
  match root.wizard_result(term) {
    @Concurrent.Outcome::Success(res) => {
      assert_eq(res.args, [
        "--profile", "staging", "deploy", "--region", "eu-west", "--token=-hunter2",
        "--tag=-v", "--tag", "release", "--", "true",
      ])
      assert_eq(res.display_args, [
        "--profile", "staging", "deploy", "--region", "eu-west", "--token=<redacted>",
        "--tag=-v", "--tag", "release", "--", "true",
      ])
      assert_false(handle.output().contains("-hunter2"))
      assert_true(handle.output().contains("Set --note?"))
      // Round-trip the generated args through run_with_args!
      let (stdio, _) = @Platform.Stdio::memory()
      let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
      assert_eq(
        root.run_with_args(res.args[:], version="1.0.0", context=ctx),
        @Concurrent.Outcome::Success(()),
      )
    }
    _ => fail("expected wizard_result to succeed")
  }
}

///|
async test "Effect parity 25: built-in --wizard global flag masks secrets in preview, executes, and handles cancellation" {
  let captured : Array[(String, String)] = []
  let login = @Cli.Command::make(
    "login",
    @Cli.Flag::redacted("password")
    .as_param()
    .zip(@Cli.Argument::string("account").as_param()),
    handler=(pair, _) => {
      captured.push((pair.0.value(), pair.1))
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, stdio_handle) = @Platform.Stdio::memory()
  let (term, term_handle) = @Platform.Terminal::memory(
    lines=["-s3cr3t!", "alice", "yes"][:],
  )
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio).add(
    @Platform.Terminal::tag(),
    term,
  )
  assert_eq(
    login.run_with_args(["--wizard"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(captured, [("-s3cr3t!", "alice")])
  assert_true(stdio_handle.stdout_string().contains("--password=<redacted>"))
  assert_false(stdio_handle.stdout_string().contains("-s3cr3t!"))
  assert_false(term_handle.output().contains("-s3cr3t!"))

  // EOF cancels wizard gracefully without running handler
  captured.clear()
  stdio_handle.clear()
  let (term_eof, _) = @Platform.Terminal::memory(lines=[][:])
  let ctx_eof = @Layer.Context::make(@Platform.Stdio::tag(), stdio).add(
    @Platform.Terminal::tag(),
    term_eof,
  )
  assert_eq(
    login.run_with_args(["--wizard"][:], version="1.0.0", context=ctx_eof),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(captured.length(), 0)
  assert_true(stdio_handle.stdout_string().contains("Wizard cancelled."))
}

///|
async test "Effect parity 26: HelpDoc short_description in parent listing vs full description on subcommand page" {
  let build_cmd = @Cli.Command::empty("build")
    .with_description("Build the project and all artifacts")
    .with_short_description("Build artifacts")
    .with_alias("b")
  let root = @Cli.Command::empty("tool").with_subcommands(
    [build_cmd.erase()][:],
  )

  let (stdio, handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  assert_eq(
    root.run_with_args(["--help"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  let parent_help = handle.stdout_string()
  assert_true(parent_help.contains("Build artifacts"))
  assert_false(parent_help.contains("Build the project and all artifacts"))

  handle.clear()
  assert_eq(
    root.run_with_args(["build", "--help"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  let sub_help = handle.stdout_string()
  assert_true(sub_help.contains("Build the project and all artifacts"))
}

///|
test "Effect parity 27: Completions::from_command extracts choices, file-backed paths, variadics, and short descriptions" {
  let leaf = @Cli.Command::make(
      "run",
      @Cli.Param::zip3(
        @Cli.Flag::file_text("config").as_param(),
        @Cli.Flag::choice("mode", ["fast", "safe"][:]).optional().as_param(),
        @Cli.Argument::string("files").at_least(1).as_param(),
      ),
    )
    .with_description("Long run description")
    .with_short_description("Short run")
  let root = @Cli.Command::empty("cli").with_subcommands([leaf.erase()][:])
  let desc = @Cli.Completions::from_command(root.erase())
  assert_eq(desc.subcommands.length(), 1)
  let sub = desc.subcommands[0]
  assert_eq(sub.description, Some("Short run"))
  assert_eq(sub.flags.length(), 2)
  assert_eq(
    sub.flags[0].value_type,
    @Cli.CompletionValueType::Path(@Cli.PathType::File),
  )
  assert_eq(
    sub.flags[1].value_type,
    @Cli.CompletionValueType::Choice(["fast", "safe"]),
  )
  assert_eq(sub.arguments.length(), 1)
  assert_true(sub.arguments[0].variadic)
  assert_true(sub.arguments[0].required)
}

///|
test "Effect parity 28: Bash completions escape tricky choices, skip option values in subcommand scan, and complete positional args" {
  let sub = @Cli.Command::make(
    "start",
    @Cli.Flag::boolean("daemon").with_default(false).as_param(),
  )
  let tricky = [
    "it's-fine", "node:20", "with space", "(whoami)", "$HOME", "a;b",
  ]
  let root = @Cli.Command::make(
    "deploy",
    @Cli.Param::zip3(
      @Cli.Flag::string("config").with_alias("c").optional().as_param(),
      @Cli.Flag::choice("mode", tricky[:]).optional().as_param(),
      @Cli.Argument::choice("target", ["o'clock", "a:b"][:]).as_param(),
    ),
  ).with_subcommands([sub.erase()][:])

  let script = @Cli.Completions::generate(
    "deploy",
    @Cli.Shell::Bash,
    @Cli.Completions::from_command(root.erase()),
  )
  // Helper quotes choice values individually instead of exposing them to compgen -W
  assert_true(script.contains("_deploy--choices()"))
  assert_true(
    script.contains(
      "'it'\\''s-fine' 'node:20' 'with space' '(whoami)' '$HOME' 'a;b'",
    ),
  )
  assert_false(script.contains("compgen -W 'it"))
  // Skips option values while scanning for subcommands
  assert_true(script.contains("--config|-c) _skip_next=1 ;;"))
  assert_true(script.contains("--config=*|-c=*) ;;"))
  // Positional argument completion
  assert_true(script.contains("case \"$_position\" in"))
  assert_true(script.contains("    0)\n      _deploy--choices"))
  assert_true(script.contains("'o'\\''clock' 'a:b'"))
}

///|
test "Effect parity 29: Zsh and Fish completions escape spaces, colons, quotes, and metacharacters plus Fish positional args" {
  let tricky = [
    "it's-fine", "node:20", "with space", "(whoami)", "$HOME", "a;b",
  ]
  let cmd = @Cli.Command::make(
    "deploy",
    @Cli.Flag::choice("mode", tricky[:])
    .with_description("Deploy mode [prod]")
    .as_param()
    .zip(
      @Cli.Argument::choice("target", ["o'clock", "a:b", "with space"][:])
      .with_description("Target env")
      .as_param(),
    ),
  )
  let desc = @Cli.Completions::from_command(cmd.erase())

  let zsh = @Cli.Completions::generate("deploy", @Cli.Shell::Zsh, desc)
  assert_true(zsh.contains("[Deploy mode [prod\\]]"))
  assert_true(
    zsh.contains(
      ":value:(it\\'\\''s-fine node\\:20 with\\ space \\(whoami\\) \\$HOME a\\;b)",
    ),
  )
  assert_true(zsh.contains(":Target env:(o\\'\\''clock a\\:b with\\ space)"))

  let fish = @Cli.Completions::generate("deploy", @Cli.Shell::Fish, desc)
  // Choice flag and positional choice arg both escape spaces, colons, quotes, metacharacters
  assert_true(fish.contains("node\\\\:20"))
  assert_true(fish.contains("with\\\\ space"))
  assert_true(fish.contains("\\\\(whoami\\\\)"))
  assert_true(fish.contains("\\\\$HOME"))
  assert_true(fish.contains("a\\\\;b"))
  // Positional argument completion line emitted in Fish
  assert_true(fish.contains("-r -f -a 'o\\\\\\'clock a\\\\:b with\\\\ space'"))
}

///|
test "Effect parity 30: PowerShell completions recurse nested subcommands, quote tricky choices, and encode non-ASCII/newlines" {
  let leaf = @Cli.Command::make(
    "action",
    @Cli.Flag::choice(
      "mode",
      ["it's-fine", "with space", "line\nbreak", "a😀b"][:],
    )
    .optional()
    .as_param()
    .zip(@Cli.Argument::choice("target", ["o'clock", "node:20"][:]).as_param()),
  ).with_description("Perform action")
  let sub = @Cli.Command::empty("sub")
    .with_description("Middle command")
    .with_subcommands([leaf.erase()][:])
  let root = @Cli.Command::empty("top").with_subcommands([sub.erase()][:])

  let ps = @Cli.Completions::generate(
    "top",
    @Cli.Shell::PowerShell,
    @Cli.Completions::from_command(root.erase()),
  )
  assert_true(
    ps.contains("Register-ArgumentCompleter -Native -CommandName 'top'"),
  )
  // Nested subcommand contexts recursively generated
  assert_true(ps.contains("[''] = @{"))
  assert_true(ps.contains("['sub'] = @{"))
  assert_true(ps.contains("['sub action'] = @{"))
  assert_true(ps.contains("name = 'action'; description = 'Perform action'"))
  // Escaped single quotes, spaces, newlines, and UTF-16 surrogate pair for emoji
  assert_true(ps.contains("'it''s-fine'"))
  assert_true(ps.contains("'with space'"))
  assert_true(ps.contains("('line' + [char]0x000A + 'break')"))
  assert_true(ps.contains("('a' + [char]0xD83D + [char]0xDE00 + 'b')"))
  assert_true(ps.contains("'o''clock'"))
  assert_true(ps.contains("'node:20'"))
}
