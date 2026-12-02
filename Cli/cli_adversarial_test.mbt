///|
async test "adversarial: combined short flags, equals-in-values, and -- end-of-options separator" {
  let seen : Array[String] = []
  let cmd = @Cli.Command::make(
    "tool",
    @Cli.Param::zip4(
      @Cli.Flag::boolean("alpha").with_alias("a").with_default(false).as_param(),
      @Cli.Flag::boolean("beta").with_alias("b").with_default(false).as_param(),
      @Cli.Flag::boolean("gamma").with_alias("c").with_default(false).as_param(),
      @Cli.Flag::string("expr").with_alias("e").optional().as_param(),
    ).zip(@Cli.Argument::string("rest").variadic().as_param()),
    handler=(payload, _) => {
      let ((a, b, c, expr), rest) = payload
      let e_str = match expr {
        Some(v) => v
        None => "<none>"
      }
      let joined = rest.join("|")
      seen.push("a=\{a},b=\{b},c=\{c},e=\{e_str},rest=[\{joined}]")
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // 1. Combined short flags -abc
  assert_eq(
    cmd.run_with_args(["-abc"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )

  // 2. Combined short flags with trailing value option -abe=k=v=z
  assert_eq(
    cmd.run_with_args(["-abe=k=v=z"][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )

  // 3. Long flag with multiple '=' in value and empty value
  assert_eq(
    cmd.run_with_args(
      ["--expr=val=with=equals", "--", "-x", "--foo", "--", "-abc"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )

  // 4. Empty value via --expr=
  assert_eq(
    cmd.run_with_args(["--expr="][:], version="1.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )

  // 5. Combined short flags where last option takes next arg: -ae val=1
  assert_eq(
    cmd.run_with_args(
      ["-ae", "val=1", "--", "--help"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )

  assert_eq(seen, [
    "a=true,b=true,c=true,e=<none>,rest=[]", "a=true,b=true,c=false,e=k=v=z,rest=[]",
    "a=false,b=false,c=false,e=val=with=equals,rest=[-x|--foo|--|-abc]", "a=false,b=false,c=false,e=,rest=[]",
    "a=true,b=false,c=false,e=val=1,rest=[--help]",
  ])
}

///|
async test "adversarial: negative numbers as option values and positional args vs unknown flags" {
  let seen : Array[String] = []
  let cmd = @Cli.Command::make(
    "calc",
    @Cli.Param::zip3(
      @Cli.Flag::integer("offset").with_alias("n").with_default(0).as_param(),
      @Cli.Flag::float("scale").with_alias("s").with_default(1.0).as_param(),
      @Cli.Argument::integer("base").optional().as_param(),
    ),
    handler=(payload, _) => {
      let (offset, scale, base) = payload
      let b_str = match base {
        Some(v) => v.to_string()
        None => "none"
      }
      seen.push("offset=\{offset},scale=\{scale},base=\{b_str}")
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // Negative integer & negative float as option values + negative integer positional arg
  assert_eq(
    cmd.run_with_args(
      ["--offset", "-42", "--scale", "-3.14", "-100"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd.run_with_args(
      ["-n", "-7", "-s", "-1.5e-2"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen.length(), 2)
  assert_eq(seen[0], "offset=-42,scale=-3.14,base=-100")
  assert_true(seen[1].has_prefix("offset=-7,scale=-0.015,base=none"))

  // Unknown flags (-x, -4x, --unknown) MUST be rejected as UnrecognizedOption, NOT treated as negative numbers
  match cmd.run_with_args(["-x"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnrecognizedOption(option~, ..) =>
          assert_eq(option, "-x")
        other =>
          fail(
            "expected UnrecognizedOption(-x), got \{@debug.to_string(other)}",
          )
      }
    }
    other => fail("expected Failure for -x, got \{@debug.to_string(other)}")
  }

  match cmd.run_with_args(["-4x"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_true(errors.length() >= 1)
      match errors[0] {
        @Cli.CliError::UnrecognizedOption(..) => ()
        other =>
          fail(
            "expected UnrecognizedOption for -4x, got \{@debug.to_string(other)}",
          )
      }
    }
    other => fail("expected Failure for -4x, got \{@debug.to_string(other)}")
  }

  // Passing an unknown short flag as value of --offset fails as missing value + unrecognized option
  match cmd.run_with_args(["--offset", "-x"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) =>
      assert_true(errors.length() >= 1)
    other =>
      fail("expected Failure for --offset -x, got \{@debug.to_string(other)}")
  }
}

///|
async test "adversarial: boolean flag literals, --no-flag, custom negation, and without_negation" {
  let seen : Array[String] = []
  let cmd = @Cli.Command::make(
    "flags",
    @Cli.Param::zip3(
      @Cli.Flag::boolean("color").with_default(true).as_param(),
      @Cli.Flag::boolean("loud")
      .with_negation("quiet")
      .with_default(false)
      .as_param(),
      @Cli.Flag::boolean("strict")
      .without_negation()
      .with_default(false)
      .as_param(),
    ),
    handler=(payload, _) => {
      let (color, loud, strict) = payload
      seen.push("color=\{color},loud=\{loud},strict=\{strict}")
      @Concurrent.Outcome::Success(())
    },
  )
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  assert_eq(
    cmd.run_with_args(
      ["--color=false", "--loud=true", "--strict=true"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd.run_with_args(
      ["--no-color", "--quiet"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    cmd.run_with_args(
      ["--color", "false", "--loud", "true", "--strict", "false"][:],
      version="1.0.0",
      context=ctx,
    ),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(seen, [
    "color=false,loud=true,strict=true", "color=false,loud=false,strict=false", "color=false,loud=true,strict=false",
  ])

  // --no-color=true MUST fail (negated flag cannot take an explicit boolean value)
  match
    cmd.run_with_args(["--no-color=true"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::InvalidValue(option~, ..) => assert_eq(option, "color")
        other =>
          fail(
            "expected InvalidValue for --no-color=true, got \{@debug.to_string(other)}",
          )
      }
    }
    other =>
      fail(
        "expected Failure for --no-color=true, got \{@debug.to_string(other)}",
      )
  }

  // --color=maybe MUST fail with InvalidValue
  match cmd.run_with_args(["--color=maybe"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::InvalidValue(option~, ..) => assert_eq(option, "color")
        other =>
          fail(
            "expected InvalidValue for --color=maybe, got \{@debug.to_string(other)}",
          )
      }
    }
    other =>
      fail("expected Failure for --color=maybe, got \{@debug.to_string(other)}")
  }

  // --no-strict MUST fail as UnrecognizedOption because of without_negation()
  match cmd.run_with_args(["--no-strict"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnrecognizedOption(option~, ..) =>
          assert_eq(option, "--no-strict")
        other =>
          fail(
            "expected UnrecognizedOption(--no-strict), got \{@debug.to_string(other)}",
          )
      }
    }
    other =>
      fail("expected Failure for --no-strict, got \{@debug.to_string(other)}")
  }
}

///|
async test "adversarial: colliding shared vs local flags (canonical names AND aliases) and Levenshtein suggestions" {
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // 1. Canonical name collision between parent shared flag and child local flag
  let tag_v : @Layer.ServiceTag[Bool] = @Layer.ServiceTag::new("adv.verbose")
  let child_same_name = @Cli.Command::make(
    "build",
    @Cli.Flag::boolean("verbose").with_default(false).as_param(),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  let root_name_col = @Cli.Command::empty("cli")
    .with_shared_flags(
      tag_v,
      @Cli.Flag::boolean("verbose")
      .with_alias("v")
      .with_default(false)
      .as_param(),
    )
    .with_subcommands([child_same_name.erase()][:])
  match
    root_name_col.run_with_args(["build"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_eq(
        errors[0],
        @Cli.CliError::duplicate_option(
          "verbose",
          parent_command="cli",
          child_command="build",
        ),
      )
    }
    other =>
      fail("expected DuplicateOption(verbose), got \{@debug.to_string(other)}")
  }

  // 2. Alias collision: parent shared --verbose (-v) vs child local --verbosity (-v)
  let child_alias_col = @Cli.Command::make(
    "deploy",
    @Cli.Flag::string("verbosity").with_alias("v").optional().as_param(),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  let root_alias_col = @Cli.Command::empty("cli")
    .with_shared_flags(
      tag_v,
      @Cli.Flag::boolean("verbose")
      .with_alias("v")
      .with_default(false)
      .as_param(),
    )
    .with_subcommands([child_alias_col.erase()][:])
  match
    root_alias_col.run_with_args(
      ["deploy", "-v"][:],
      version="1.0.0",
      context=ctx,
    ) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_eq(
        errors[0],
        @Cli.CliError::duplicate_option(
          "v",
          parent_command="cli",
          child_command="deploy",
        ),
      )
    }
    other => fail("expected DuplicateOption(v), got \{@debug.to_string(other)}")
  }

  // 3. Levenshtein typo suggestions on flags AND subcommands (excluding hidden flags & unlisted subcommands)
  let sub_deploy = @Cli.Command::empty("deploy", handler=(_, _) => {
    @Concurrent.Outcome::Success(())
  })
  let sub_secret = @Cli.Command::empty("debugx", handler=(_, _) => {
    @Concurrent.Outcome::Success(())
  }).unlisted()
  let root_sug = @Cli.Command::make(
    "app",
    @Cli.Flag::string("output")
    .with_alias("o")
    .optional()
    .as_param()
    .zip(@Cli.Flag::string("outpat").with_hidden().optional().as_param()),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  ).with_subcommands([sub_deploy.erase(), sub_secret.erase()][:])

  // Flag typo "--outpt=foo.txt" suggests "--output" and NEVER suggests hidden "--outpat"
  match
    root_sug.run_with_args(["--outpt=foo.txt"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnrecognizedOption(suggestions~, ..) => {
          assert_true(suggestions.contains("--output"))
          assert_false(suggestions.contains("--outpat"))
        }
        other =>
          fail("expected UnrecognizedOption, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected Failure, got \{@debug.to_string(other)}")
  }

  // Subcommand typo "deplpy" suggests "deploy"
  match root_sug.run_with_args(["deplpy"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnknownSubcommand(suggestions~, ..) =>
          assert_eq(suggestions, ["deploy"])
        other =>
          fail("expected UnknownSubcommand, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected Failure, got \{@debug.to_string(other)}")
  }

  // Typo near unlisted subcommand "debugx" must NOT leak "debugx"
  match root_sug.run_with_args(["debugy"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnknownSubcommand(suggestions~, ..) =>
          assert_false(suggestions.contains("debugx"))
        other =>
          fail("expected UnknownSubcommand, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected Failure, got \{@debug.to_string(other)}")
  }
}

///|
test "adversarial: shell completion quoting across Bash, Zsh, Fish, PowerShell with ', \", $, `, and \\n" {
  let hostile_desc = "It's a \"quoted\" $HOME `whoami` [test]\nline2\r\nline3:end"
  let hostile_choices = [
    "it's", "say\"hi\"", "$PATH", "`id`", "a\nb", "x:y", "with space",
  ]
  let sub = @Cli.Command::make(
    "run",
    @Cli.Flag::choice("mode", hostile_choices[:])
    .with_description(hostile_desc)
    .as_param()
    .zip(
      @Cli.Argument::choice("target", hostile_choices[:])
      .with_description(hostile_desc)
      .as_param(),
    ),
  ).with_description(hostile_desc)
  let root = @Cli.Command::empty("mycli")
    .with_description(hostile_desc)
    .with_subcommands([sub.erase()][:])
  let desc = @Cli.Completions::from_command(root.erase())

  // 1. Bash: single-quoted choices escape single quotes and never break out of single quotes
  let bash = @Cli.Completions::generate("mycli", @Cli.Shell::Bash, desc)
  assert_true(bash.contains("'it'\\''s'"))
  assert_true(bash.contains("'$PATH'"))
  assert_true(bash.contains("'`id`'"))
  assert_true(bash.contains("'say\"hi\"'"))

  // 2. Zsh: descriptions keep single-line integrity (no raw \n or \r inside specs), escape ', :, ], \
  let zsh = @Cli.Completions::generate("mycli", @Cli.Shell::Zsh, desc)
  assert_false(zsh.contains("\r"))
  assert_true(
    zsh.contains(
      "It'\\''s a \"quoted\" $HOME `whoami` [test\\] line2 line3\\:end",
    ),
  )
  // Verify every single-quoted line in Zsh specs has balanced single quotes
  for line_view in zsh.split("\n") {
    let line = line_view.to_owned()
    if line.has_prefix("    '") {
      assert_true(line.has_suffix("'"))
    }
  }

  // 3. Fish: descriptions stay on a single line (no raw newline inside -d '...'), escape ' and \
  let fish = @Cli.Completions::generate("mycli", @Cli.Shell::Fish, desc)
  assert_false(fish.contains("\r"))
  assert_true(
    fish.contains(
      "-d 'It\\'s a \"quoted\" $HOME `whoami` [test] line2 line3:end'",
    ),
  )
  for line_view in fish.split("\n") {
    let line = line_view.to_owned()
    if !line.is_empty() && !line.has_prefix("#") {
      assert_true(line.has_prefix("complete -c mycli"))
    }
  }

  // 4. PowerShell: single-quoted literals double ', keep $, `, " literal, and encode \n/\r via [char]0x000A/[char]0x000D
  let ps = @Cli.Completions::generate("mycli", @Cli.Shell::PowerShell, desc)
  assert_false(ps.contains("\r"))
  assert_true(ps.contains("It''s a \"quoted\" $HOME `whoami` [test]"))
  assert_true(ps.contains("[char]0x000A"))
  assert_true(ps.contains("[char]0x000D"))
}

///|
async test "fuzz: arbitrary CLI argument vectors never panic or hang" {
  let env_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("fuzz.env")
  let sub_a = @Cli.Command::make(
    "build",
    @Cli.Param::zip3(
      @Cli.Flag::boolean("release")
      .with_alias("r")
      .with_default(false)
      .as_param(),
      @Cli.Flag::integer("jobs").with_alias("j").with_default(1).as_param(),
      @Cli.Argument::string("targets").variadic().as_param(),
    ),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  let sub_b = @Cli.Command::make(
    "check",
    @Cli.Flag::float("threshold")
    .with_default(0.5)
    .as_param()
    .zip(
      @Cli.Flag::boolean("strict")
      .without_negation()
      .with_default(false)
      .as_param(),
    ),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  let root = @Cli.Command::make(
      "fuzzcli",
      @Cli.Flag::boolean("verbose")
      .with_alias("v")
      .with_default(false)
      .as_param(),
      handler=(_, _) => @Concurrent.Outcome::Success(()),
    )
    .with_shared_flags(
      env_tag,
      @Cli.Flag::string("env").with_alias("e").with_default("dev").as_param(),
    )
    .with_subcommands([sub_a.erase(), sub_b.erase()][:])

  let token_pool = [
    "", "-", "--", "---", "--=", "-=", "-v", "-r", "-j", "-vr", "-vrj", "-vrj=4",
    "--verbose", "--no-verbose", "--verbose=true", "--verbose=false", "--verbose=bogus",
    "--no-verbose=true", "--env", "--env=a=b=c", "--env=", "--jobs", "-42", "-3.14",
    "-1e-3", "-0", "-999999999999", "-x", "-abc", "build", "check", "buil", "chek",
    "--release", "--no-release", "--strict", "--no-strict", "--threshold", "--threshold=-0.25",
    "--unknown=1=2", "true", "false", "pos1", "😀=1", "--help", "--version",
  ]
  let argv_gen = @Testing.Gen::array_of(
    @Testing.Gen::one_of(token_pool[:]),
    max_len=10,
  )
  let report = @Testing.check_async(
    argv_gen,
    (argv, _harness) => {
      let (stdio, _) = @Platform.Stdio::memory()
      let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
      let res : @Concurrent.Outcome[Bool, String] = match
        root.run_with_args(argv[:], version="0.1.0", context=ctx) {
        @Concurrent.Outcome::Success(_) => @Concurrent.Outcome::Success(true)
        @Concurrent.Outcome::Failure(err) => {
          // Ensure error formatting never panics and produces a non-empty message or ShowHelp
          let _ = err.message()
          @Concurrent.Outcome::Success(true)
        }
        @Concurrent.Outcome::Defect(_) => @Concurrent.Outcome::Success(false)
        _ => @Concurrent.Outcome::Success(true)
      }
      res
    },
    runs=180,
    seed=909UL,
  )
  assert_true(report.is_passed())
}

///|
test "fuzz: shell completion generators safely escape arbitrary hostile descriptions and choices" {
  let chars_pool = [
    "a", "Z", "0", " ", "'", "\"", "$", "`", "\\", ":", "[", "]", "\n", "\r", ";",
    "(", ")", "|", "&", "😀",
  ]
  let str_gen = @Testing.Gen::array_of(
    @Testing.Gen::one_of(chars_pool[:]),
    max_len=12,
  ).map(parts => parts.join(""))
  let report = @Testing.check(
    str_gen.zip(str_gen),
    pair => {
      let (hostile_desc, hostile_choice) = pair
      let cmd = @Cli.Command::make(
        "fuzzer",
        @Cli.Flag::choice("opt", [hostile_choice, "plain"][:])
        .with_description(hostile_desc)
        .as_param()
        .zip(
          @Cli.Argument::string("arg")
          .with_description(hostile_desc)
          .optional()
          .as_param(),
        ),
      ).with_description(hostile_desc)
      let desc = @Cli.Completions::from_command(cmd.erase())
      let bash = @Cli.Completions::generate("fuzzer", @Cli.Shell::Bash, desc)
      let zsh = @Cli.Completions::generate("fuzzer", @Cli.Shell::Zsh, desc)
      let fish = @Cli.Completions::generate("fuzzer", @Cli.Shell::Fish, desc)
      let ps = @Cli.Completions::generate(
        "fuzzer",
        @Cli.Shell::PowerShell,
        desc,
      )
      // Zsh, Fish, and PowerShell must never emit raw carriage returns
      if zsh.contains("\r") || fish.contains("\r") || ps.contains("\r") {
        return false
      }
      // Every non-empty non-comment Fish line must begin with "complete -c fuzzer"
      // (proving no newline broke out of `-d '...'` or `-a '...'`)
      for line_view in fish.split("\n") {
        let line = line_view.to_owned()
        if !line.is_empty() && !line.has_prefix("#") {
          if !line.has_prefix("complete -c fuzzer") {
            return false
          }
        }
      }
      // Every Zsh spec line starting with `    '` must terminate with `'` on the same line
      for line_view in zsh.split("\n") {
        let line = line_view.to_owned()
        if line.has_prefix("    '") && !line.has_suffix("'") {
          return false
        }
      }
      bash.length() > 0 && ps.length() > 0
    },
    runs=160,
    seed=707UL,
  )
  assert_true(report.is_passed())
}
