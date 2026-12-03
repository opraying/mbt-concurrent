///|
test "CliError variants, messages, exit codes, and user_message" {
  let e_unrec = @Cli.CliError::unrecognized_option(
    "--verbos",
    command=["app", "deploy"][:],
    suggestions=["--verbose"][:],
  )
  assert_true(e_unrec.message().contains("Unrecognized flag: --verbos"))
  assert_true(e_unrec.message().contains("in command app deploy"))
  assert_true(e_unrec.message().contains("Did you mean this?"))
  assert_true(e_unrec.message().contains("--verbose"))
  assert_eq(e_unrec.exit_code(), 1)
  assert_eq(e_unrec.user_message(), None)

  let e_dup = @Cli.CliError::duplicate_option(
    "port",
    parent_command="app",
    child_command="serve",
  )
  assert_true(e_dup.message().contains("Duplicate flag name \"port\""))

  let e_miss_opt = @Cli.CliError::missing_option("api-key")
  assert_eq(e_miss_opt.message(), "Missing required flag: --api-key")

  let e_miss_arg = @Cli.CliError::missing_argument("target")
  assert_eq(e_miss_arg.message(), "Missing required argument: target")

  let e_unexp = @Cli.CliError::unexpected_argument(["extra.txt"][:])
  assert_eq(e_unexp.message(), "Unexpected positional argument: \"extra.txt\"")

  let e_inv_flag = @Cli.CliError::invalid_value(
    option="port",
    value="abc",
    expected="integer",
    kind=@Cli.ParamKind::Flag,
  )
  assert_eq(
    e_inv_flag.message(),
    "Invalid value for flag --port: \"abc\". Expected: integer",
  )
  let e_inv_missing = @Cli.CliError::invalid_value(
    option="port",
    value="",
    expected="integer",
    kind=@Cli.ParamKind::Flag,
  )
  assert_eq(
    e_inv_missing.message(),
    "Missing value for flag --port. Expected: integer",
  )
  let e_inv_arg = @Cli.CliError::invalid_value(
    option="count",
    value="xyz",
    expected="Expected an integer",
    kind=@Cli.ParamKind::Argument,
  )
  assert_eq(
    e_inv_arg.message(),
    "Invalid value for argument <count>: \"xyz\". Expected an integer",
  )

  let e_sub = @Cli.CliError::unknown_subcommand(
    "deplyo",
    parent=["app"][:],
    suggestions=["deploy"][:],
  )
  assert_true(e_sub.message().contains("Unknown subcommand \"deplyo\""))
  assert_true(e_sub.message().contains("deploy"))

  let e_val = @Cli.CliError::validation_error("mutually exclusive flags")
  assert_eq(e_val.message(), "mutually exclusive flags")

  let e_user = @Cli.CliError::user_error(
    "raw stack",
    user_message="friendly msg",
  )
  assert_eq(e_user.user_message(), Some("friendly msg"))
  assert_eq(e_user.get_user_message(), Some("friendly msg"))
  assert_eq(e_user.to_string(), "friendly msg")

  let e_user_fallback = @Cli.CliError::user_error("")
  assert_eq(e_user_fallback.message(), "An error occurred")

  let e_help_ok = @Cli.CliError::show_help(["app"][:])
  assert_eq(e_help_ok.exit_code(), 0)
  let e_help_err = @Cli.CliError::show_help(["app"][:], errors=[e_miss_opt][:])
  assert_eq(e_help_err.exit_code(), 1)
}

///|
async test "TerminalCapabilities detection and Layer resolution" {
  // TERM=dumb disables all capabilities
  let dumb = @Cli.TerminalCapabilities::detect(
    force_color="1",
    term="dumb",
    stdin_is_terminal=true,
    stdout_is_terminal=true,
  )
  assert_eq(dumb, { can_color: false, can_animate: false, can_prompt: false, })

  // NO_COLOR wins over FORCE_COLOR
  let no_col = @Cli.TerminalCapabilities::detect(
    no_color="1",
    force_color="1",
    stdin_is_terminal=true,
    stdout_is_terminal=true,
  )
  assert_eq(no_col, { can_color: false, can_animate: true, can_prompt: true, })

  // FORCE_COLOR=1 enables color even off TTY, FORCE_COLOR=0 does not
  let forced = @Cli.TerminalCapabilities::detect(force_color="1")
  assert_true(forced.can_color)
  assert_false(forced.can_prompt)
  let not_forced = @Cli.TerminalCapabilities::detect(force_color="0")
  assert_false(not_forced.can_color)

  // Layer resolution via Stdio::memory and ConfigProvider
  let (stdio, _) = @Platform.Stdio::memory(
    stdin_is_terminal=true,
    stdout_is_terminal=true,
  )
  let provider = @Config.ConfigProvider::from_entries([("FORCE_COLOR", "1")][:])
  let layer : @Layer.Layer[String] = @Cli.TerminalCapabilities::layer(
    config_provider=provider,
  ).provide_merge(stdio.layer())
  let scope = @Async.AsyncScope::new()
  match layer.build_scoped(scope) {
    @Concurrent.Exit::ExitSuccess(ctx) => {
      let caps = ctx.get(@Cli.TerminalCapabilities::tag())
      assert_eq(
        caps,
        Some({ can_color: true, can_animate: true, can_prompt: true, }),
      )
      ignore(scope.close(@Concurrent.ExitStatus::Succeeded, 1000))
    }
    @Concurrent.Exit::ExitFailure(_) => {
      ignore(scope.close(@Concurrent.ExitStatus::Failed("unexpected"), 1000))
      fail("expected TerminalCapabilities::layer to succeed")
    }
  }
}

///|
test "CliOutput display_width, default_formatter, and HelpDoc rendering" {
  assert_eq(@Cli.CliOutput::display_width("file"[:]), 4)
  assert_eq(@Cli.CliOutput::display_width("ファイル"[:]), 8)
  assert_eq(@Cli.CliOutput::display_width("\u{001b}[1mbold\u{001b}[0m"[:]), 4)

  let fmt = @Cli.CliOutput::default_formatter(colors=false)
  assert_eq((fmt.format_version)("my-tool", "1.2.3"), "my-tool v1.2.3")
  let color_fmt = @Cli.CliOutput::default_formatter(colors=true)
  assert_true(
    (color_fmt.format_version)("my-tool", "1.2.3").contains("\u{001b}[1m"),
  )

  let doc = @Cli.HelpDoc::make(
    usage="app deploy [flags] <target>",
    description="Deploy application",
    flags=[
        @Cli.FlagDoc::make(
          "force",
          aliases=["-f"][:],
          value_type="boolean",
          description="Force deploy",
        ),
      ][:],
    inherited_flags=[
        @Cli.FlagDoc::make(
          "profile",
          value_type="string",
          description="Profile",
        ),
      ][:],
    global_flags=[
        @Cli.FlagDoc::make("help", aliases=["-h"][:], value_type="boolean"),
      ][:],
    global_flags_scope=["app"][:],
    command_path=["app", "deploy"][:],
    args=[@Cli.ArgDoc::make("target", description="Environment")][:],
    examples=[
        @Cli.ExampleDoc::make("app deploy prod", description="Deploy to prod"),
      ][:],
  )
  let rendered = (fmt.format_help_doc)(doc)
  assert_true(rendered.contains("DESCRIPTION"))
  assert_true(rendered.contains("USAGE"))
  assert_true(rendered.contains("ARGUMENTS"))
  assert_true(rendered.contains("FLAGS"))
  assert_true(rendered.contains("INHERITED FLAGS"))
  assert_true(rendered.contains("GLOBAL FLAGS"))
  assert_true(rendered.contains("EXAMPLES"))
  assert_true(rendered.contains("--profile"))

  let summary_fmt = @Cli.CliOutput::default_formatter(
    colors=false,
    inherited_flags=@Cli.FlagDisplayMode::Summary,
    global_flags=@Cli.FlagDisplayMode::Hidden,
  )
  let summary_text = (summary_fmt.format_help_doc)(doc)
  assert_true(summary_text.contains("Run 'app --help' for inherited flags"))
  assert_false(summary_text.contains("GLOBAL FLAGS"))

  let multi_err = (fmt.format_errors)(
    [@Cli.CliError::missing_option("a"), @Cli.CliError::missing_option("b")][:],
  )
  assert_true(multi_err.contains("ERRORS"))
  assert_true(multi_err.contains("--a"))
  assert_true(multi_err.contains("--b"))
}

///|
async test "Primitive parsing, type inspection, and FileSystem-backed primitives" {
  assert_true(@Cli.Primitive::is_true_literal("yes"[:]))
  assert_false(@Cli.Primitive::is_true_literal("YES"[:]))
  assert_true(@Cli.Primitive::is_true_literal("1"[:]))
  assert_true(@Cli.Primitive::is_false_literal("off"[:]))
  assert_false(@Cli.Primitive::is_true_literal("maybe"[:]))

  let p_bool = @Cli.Primitive::boolean()
  assert_true(p_bool.is_boolean())
  assert_eq(p_bool.get_type_name(), "boolean")
  assert_eq(p_bool.parse("yes"), @Concurrent.Outcome::Success(true))
  assert_eq(p_bool.parse("0"), @Concurrent.Outcome::Success(false))
  assert_true(p_bool.parse("nope").is_failure())

  let p_int = @Cli.Primitive::integer()
  assert_eq(p_int.get_type_name(), "integer")
  assert_eq(p_int.parse("-42"), @Concurrent.Outcome::Success(-42))
  assert_true(p_int.parse("3.14").is_failure())

  let p_float = @Cli.Primitive::float()
  assert_eq(p_float.get_type_name(), "number")
  assert_eq(p_float.parse("-3.5"), @Concurrent.Outcome::Success(-3.5))

  let p_date = @Cli.Primitive::date()
  assert_eq(
    p_date.parse("2026-12-01"),
    @Concurrent.Outcome::Success("2026-12-01"),
  )
  assert_true(p_date.parse("not-a-date").is_failure())

  let p_choice = @Cli.Primitive::choice([("dev", 1), ("prod", 2)][:])
  assert_eq(p_choice.get_choice_keys(), Some(["dev", "prod"]))
  assert_eq(p_choice.parse("prod"), @Concurrent.Outcome::Success(2))
  assert_true(p_choice.parse("staging").is_failure())

  let p_kv = @Cli.Primitive::key_value_pair()
  assert_eq(
    p_kv.parse("FOO=bar=baz"),
    @Concurrent.Outcome::Success(("FOO", "bar=baz")),
  )
  assert_true(p_kv.parse("noequals").is_failure())

  let fs = @Platform.FileSystem::memory()
  ignore(fs.make_directory("/cfg", recursive=true))
  ignore(fs.write_file_string("/cfg/app.json", "{\"port\":8080}"))
  let env = @Cli.CliEnv::make(file_system=fs, path=@Platform.Path::posix())

  let p_file = @Cli.Primitive::file(must_exist=@Cli.PathMustExist::Yes)
  assert_eq(p_file.get_path_type(), Some(@Cli.PathType::File))
  assert_eq(
    p_file.parse("/cfg/app.json", env~),
    @Concurrent.Outcome::Success("/cfg/app.json"),
  )
  assert_true(p_file.parse("/cfg/missing.json", env~).is_failure())
  assert_true(p_file.parse("/cfg", env~).is_failure())

  let p_dir = @Cli.Primitive::directory(must_exist=@Cli.PathMustExist::Yes)
  assert_eq(p_dir.parse("/cfg", env~), @Concurrent.Outcome::Success("/cfg"))
  assert_true(p_dir.parse("/cfg/app.json", env~).is_failure())

  let p_text = @Cli.Primitive::file_text()
  assert_eq(
    p_text.parse("/cfg/app.json", env~),
    @Concurrent.Outcome::Success("{\"port\":8080}"),
  )

  let p_parse = @Cli.Primitive::file_parse()
  assert_true(p_parse.parse("/cfg/app.json", env~).is_success())

  let port_schema = @Schema.Schema::struct1(
    @Schema.Field::required("port", @Schema.Schema::int()),
    build=p => p,
    deconstruct=p => p,
  )
  let p_schema = @Cli.Primitive::file_schema(port_schema)
  assert_eq(
    p_schema.parse("/cfg/app.json", env~),
    @Concurrent.Outcome::Success(8080),
  )
}

///|
async test "Flag parsing: aliases, clusters, negation, optional value, repeated, key-value, schema, and filter" {
  let captured : Ref[
    (
      String,
      Bool,
      Bool,
      Bool,
      String,
      Array[String],
      Map[String, String],
      Int32,
    )?,
  ] = { val: None, }
  let name_flag = @Cli.Flag::string("name").with_alias("n")
  let verbose_flag = @Cli.Flag::boolean("verbose")
    .with_alias("v")
    .with_default(false)
  let color_flag = @Cli.Flag::boolean("color")
    .with_negation("monochrome")
    .with_default(true)
  let strict_flag = @Cli.Flag::boolean("strict")
    .without_negation()
    .with_default(false)
  let format_flag = @Cli.Flag::string("format")
    .with_optional_value("json")
    .with_default("text")
  let tags_flag = @Cli.Flag::string("tag").with_alias("t").between(1, 3)
  let env_flag = @Cli.Flag::key_value_pair("env").with_alias("e")
  let port_flag = @Cli.Flag::integer("port")
    .with_alias("p")
    .filter(p => p >= 1 && p <= 65535, p => "port out of range: \{p}")
    .with_default(8080)

  let p1 = @Cli.Param::zip4(
    name_flag.as_param(),
    verbose_flag.as_param(),
    color_flag.as_param(),
    strict_flag.as_param(),
  )
  let p2 = @Cli.Param::zip4(
    format_flag.as_param(),
    tags_flag.as_param(),
    env_flag.as_param(),
    port_flag.as_param(),
  )
  let cmd = @Cli.Command::make("build", p1.zip(p2), handler=(val, _) => {
    let ((name, verbose, color, strict), (format, tags, envs, port)) = val
    captured.val = Some(
      (name, verbose, color, strict, format, tags, envs, port),
    )
    @Concurrent.Outcome::Success(())
  })

  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  // Test aliases, negation (--monochrome), optional value (--format without stealing next), repeated, kv, = syntax
  let res = cmd.run_with_args(
    [
      "-n", "svc", "-v", "--monochrome", "--format", "-t", "alpha", "--tag=beta",
      "-e", "A=1", "-e=B=2", "-p=9000",
    ][:],
    version="1.0.0",
    context=ctx,
  )
  assert_eq(res, @Concurrent.Outcome::Success(()))
  match captured.val {
    Some((name, verbose, color, strict, format, tags, envs, port)) => {
      assert_eq(name, "svc")
      assert_true(verbose)
      assert_false(color)
      assert_false(strict)
      assert_eq(format, "json")
      assert_eq(tags, ["alpha", "beta"])
      assert_eq(envs.get("A"), Some("1"))
      assert_eq(envs.get("B"), Some("2"))
      assert_eq(port, 9000)
    }
    None => fail("handler did not execute")
  }

  // Test disabled negation (--no-strict should be UnrecognizedOption)
  let res_bad_neg = cmd.run_with_args(
    ["-n", "svc", "-t", "alpha", "--no-strict"][:],
    version="1.0.0",
    context=ctx,
  )
  match res_bad_neg {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnrecognizedOption(option~, ..) =>
          assert_eq(option, "--no-strict")
        _ => fail("expected UnrecognizedOption")
      }
    }
    _ => fail("expected Failure(ShowHelp)")
  }

  // Test filter failure (--port 70000)
  let res_bad_port = cmd.run_with_args(
    ["-n", "svc", "-t", "alpha", "-e", "K=V", "--port", "70000"][:],
    version="1.0.0",
    context=ctx,
  )
  match res_bad_port {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_true(errors[0].message().contains("port out of range: 70000"))
    }
    _ => fail("expected filter ValidationError")
  }
}

///|
async test "Argument parsing: variadic, bounds, negative numbers, -- delimiter, and unexpected args" {
  let out : Ref[(Int32, Array[String])?] = { val: None, }
  let params = @Cli.Argument::integer("offset")
    .as_param()
    .zip(@Cli.Argument::string("files").at_least(1).as_param())
  let cmd = @Cli.Command::make("process", params, handler=(v, _) => {
    out.val = Some(v)
    @Concurrent.Outcome::Success(())
  })
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)

  // Negative number -10 is treated as a positional value, and -- passes --weird-file as positional
  let res = cmd.run_with_args(
    ["-10", "a.txt", "--", "--weird-file"][:],
    version="1.0.0",
    context=ctx,
  )
  assert_eq(res, @Concurrent.Outcome::Success(()))
  assert_eq(out.val, Some((-10, ["a.txt", "--weird-file"])))

  // Fixed-arity command rejects extra positional arguments with UnexpectedArgument
  let fixed_cmd = @Cli.Command::make(
    "one",
    @Cli.Argument::string("item").as_param(),
    handler=(_, _) => @Concurrent.Outcome::Success(()),
  )
  match fixed_cmd.run_with_args(["a", "b"][:], version="1.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnexpectedArgument(arguments~) =>
          assert_eq(arguments, ["b"])
        _ => fail("expected UnexpectedArgument")
      }
    }
    _ => fail("expected UnexpectedArgument failure")
  }
}

///|
async test "Config and Prompt fallbacks respect priority and TerminalCapabilities.can_prompt" {
  let captured : Ref[(String, Int32)?] = { val: None, }
  let token_flag = @Cli.Flag::string("token").with_fallback_config(
    @Config.Config::string("APP_TOKEN"),
  )
  let retries_flag = @Cli.Flag::integer("retries").with_fallback_prompt(
    @Cli.Prompt::integer("Retries", min=1, max=10),
  )
  let cmd = @Cli.Command::make(
    "sync",
    token_flag.as_param().zip(retries_flag.as_param()),
    handler=(v, _) => {
      captured.val = Some(v)
      @Concurrent.Outcome::Success(())
    },
  )

  let (stdio, _) = @Platform.Stdio::memory()
  let (term, term_handle) = @Platform.Terminal::memory(lines=["0", "5"][:])
  let provider = @Config.ConfigProvider::from_entries(
    [("APP_TOKEN", "from-env")][:],
  )

  // When can_prompt=true, token comes from Config and retries retries invalid "0" then accepts "5"
  let ctx_prompt = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
    .add(@Platform.Terminal::tag(), term)
    .add(
      @Cli.TerminalCapabilities::tag(),
      @Cli.TerminalCapabilities::make(can_prompt=true),
    )
  let res = cmd.run_with_args(
    [],
    version="1.0.0",
    context=ctx_prompt,
    config_provider=provider,
  )
  assert_eq(res, @Concurrent.Outcome::Success(()))
  assert_eq(captured.val, Some(("from-env", 5)))
  assert_true(term_handle.output().contains("value must be at least 1"))

  // When can_prompt=false, fallback prompt is skipped and MissingOption is reported
  let (term2, _) = @Platform.Terminal::memory(lines=["7"][:])
  let ctx_no_prompt = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
    .add(@Platform.Terminal::tag(), term2)
    .add(
      @Cli.TerminalCapabilities::tag(),
      @Cli.TerminalCapabilities::make(can_prompt=false),
    )
  match
    cmd.run_with_args(
      [],
      version="1.0.0",
      context=ctx_no_prompt,
      config_provider=provider,
    ) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_eq(errors[0], @Cli.CliError::missing_option("retries"))
    }
    _ => fail("expected MissingOption when can_prompt=false")
  }
}

///|
async test "Subcommand dispatch, aliases, unlisted commands, shared flags, global flags, validation, and providers" {
  let profile_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "test.profile",
  )
  let computed_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "test.computed",
  )
  let custom_setting = @Cli.GlobalFlag::setting(
    "trace-id",
    @Cli.Flag::string("trace-id").optional(),
  )
  let events : Array[String] = []

  let deploy_cmd = @Cli.Command::make(
      "deploy",
      @Cli.Flag::boolean("dry-run")
      .with_default(false)
      .as_param()
      .zip(@Cli.Argument::choice("env", ["staging", "prod"][:]).as_param()),
    )
    .with_alias("d")
    .with_description("Deploy a release")
    .with_short_description("Deploy release")
    .validate((input, _) => {
      let (dry_run, env_name) = input
      if env_name == "prod" && !dry_run {
        // allowed
        @Concurrent.Outcome::Success(())
      } else {
        @Concurrent.Outcome::Success(())
      }
    })
    .provide_sync(computed_tag, (input, _) => "target:\{input.1}")
    .with_handler((input, ctx) => {
      let (dry_run, env_name) = input
      let prof = ctx.get(profile_tag).unwrap_or("none")
      let comp = ctx.get(computed_tag).unwrap_or("none")
      let log_lvl = match ctx.get(@Cli.GlobalFlag::log_level_tag()) {
        Some(Some(l)) => l.to_string()
        _ => "unset"
      }
      let trace = match ctx.get(custom_setting.tag()) {
        Some(Some(t)) => t
        _ => "none"
      }
      events.push(
        "deploy:\{env_name}:dry=\{dry_run}:prof=\{prof}:comp=\{comp}:log=\{log_lvl}:trace=\{trace}",
      )
      @Concurrent.Outcome::Success(())
    })

  let secret_cmd = @Cli.Command::empty("internal-debug", handler=(_, _) => {
    events.push("secret-ran")
    @Concurrent.Outcome::Success(())
  }).unlisted()

  let root = @Cli.Command::empty("myapp")
    .with_description("My CLI")
    .with_shared_flags(
      profile_tag,
      @Cli.Flag::string("profile").with_default("default").as_param(),
    )
    .with_global_flags([custom_setting.as_global_flag()][:])
    .with_subcommands([deploy_cmd.erase(), secret_cmd.erase()][:])

  let (stdio, handle) = @Platform.Stdio::memory()
  // Pin capabilities so host FORCE_COLOR / NO_COLOR / TERM cannot leak into
  // the plain-text assertions below.
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio).add(
    @Cli.TerminalCapabilities::tag(),
    @Cli.TerminalCapabilities::make(),
  )

  // Shared flag AFTER subcommand alias (npm-style) + global log-level + custom setting
  let r1 = root.run_with_args(
    [
      "d", "prod", "--profile", "eu-west", "--dry-run", "--log-level", "debug", "--trace-id",
      "tr-42",
    ][:],
    version="2.3.4",
    context=ctx,
  )
  assert_eq(r1, @Concurrent.Outcome::Success(()))
  assert_eq(events, [
    "deploy:prod:dry=true:prof=eu-west:comp=target:prod:log=Debug:trace=tr-42",
  ])

  // Shared flag BEFORE subcommand
  events.clear()
  let r2 = root.run_with_args(
    ["--profile", "us-east", "deploy", "staging"][:],
    version="2.3.4",
    context=ctx,
  )
  assert_eq(r2, @Concurrent.Outcome::Success(()))
  assert_eq(events, [
    "deploy:staging:dry=false:prof=us-east:comp=target:staging:log=unset:trace=none",
  ])

  // Unlisted subcommand works by exact name
  events.clear()
  let r3 = root.run_with_args(
    ["internal-debug"][:],
    version="2.3.4",
    context=ctx,
  )
  assert_eq(r3, @Concurrent.Outcome::Success(()))
  assert_eq(events, ["secret-ran"])

  // Built-in --help hides unlisted subcommand
  handle.clear()
  let r_help = root.run_with_args(["--help"][:], version="2.3.4", context=ctx)
  assert_eq(r_help, @Concurrent.Outcome::Success(()))
  let help_out = handle.stdout_string()
  assert_true(help_out.contains("deploy, d"))
  assert_false(help_out.contains("internal-debug"))

  // Built-in --version
  handle.clear()
  let r_ver = root.run_with_args(["--version"][:], version="2.3.4", context=ctx)
  assert_eq(r_ver, @Concurrent.Outcome::Success(()))
  assert_true(handle.stdout_string().contains("myapp v2.3.4"))

  // Built-in --completions zsh
  handle.clear()
  let r_comp = root.run_with_args(
    ["--completions", "zsh"][:],
    version="2.3.4",
    context=ctx,
  )
  assert_eq(r_comp, @Concurrent.Outcome::Success(()))
  assert_true(handle.stdout_string().contains("#compdef myapp"))

  // Unknown subcommand produces suggestion for deploy (not unlisted secret)
  handle.clear()
  match root.run_with_args(["deplyo"][:], version="2.3.4", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      match errors[0] {
        @Cli.CliError::UnknownSubcommand(subcommand~, suggestions~, ..) => {
          assert_eq(subcommand, "deplyo")
          assert_eq(suggestions, ["deploy"])
        }
        _ => fail("expected UnknownSubcommand")
      }
      assert_true(handle.stderr_string().contains("Did you mean this?"))
    }
    _ => fail("expected ShowHelp with UnknownSubcommand")
  }

  // Root without handler shows implicit help and returns ShowHelp(errors=[])
  handle.clear()
  match root.run_with_args([], version="2.3.4", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..) as sh) => {
      assert_true(errors.is_empty())
      assert_eq(sh.exit_code(), 0)
      assert_true(handle.stdout_string().contains("USAGE"))
    }
    _ => fail("expected implicit ShowHelp")
  }

  // Command::run reads args from Stdio::memory
  events.clear()
  let (stdio_args, _) = @Platform.Stdio::memory(args=["deploy", "prod"][:])
  let ctx_args = @Layer.Context::make(@Platform.Stdio::tag(), stdio_args)
  let r_run = root.run(version="2.3.4", context=ctx_args)
  assert_eq(r_run, @Concurrent.Outcome::Success(()))
  assert_eq(events.length(), 1)
}

///|
test "CommandSpec::resolve and Completions generation for bash, zsh, fish, powershell" {
  let profile_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "spec.profile",
  )
  let hidden_flag = @Cli.Flag::string("debug-token").with_hidden().optional()
  let port_flag = @Cli.Flag::integer("port")
    .with_alias("p")
    .with_description("HTTP port")
    .with_default(8080)
  let start_cmd = @Cli.Command::make(
      "start",
      port_flag.as_param().zip(hidden_flag.as_param()),
    )
    .with_alias("s")
    .with_description("Start the server")
  let hidden_sub = @Cli.Command::empty("secret").unlisted()
  let root = @Cli.Command::empty("srv")
    .with_description("Server CLI")
    .with_shared_flags(
      profile_tag,
      @Cli.Flag::choice("env", ["dev", "prod"][:])
      .with_default("dev")
      .as_param(),
    )
    .with_subcommands([start_cmd.erase(), hidden_sub.erase()][:])

  let erased = root.erase()
  // Canonical path resolves losslessly (includes hidden flag & inherited flag)
  let spec = match @Cli.CommandSpec::resolve(erased, ["srv", "start"][:]) {
    Some(s) => s
    None => fail("expected CommandSpec for srv start")
  }
  assert_eq(spec.name, "start")
  assert_eq(spec.alias_name, Some("s"))
  let mut saw_hidden = false
  let mut saw_inherited = false
  let mut saw_global_help = false
  for f in spec.flags {
    if f.name == "debug-token" && f.hidden {
      saw_hidden = true
    }
    if f.name == "env" {
      match f.scope {
        @Cli.FlagScope::Inherited(declared_by~) => {
          assert_eq(declared_by, ["srv"])
          saw_inherited = true
        }
        _ => ()
      }
    }
    if f.name == "help" {
      match f.scope {
        @Cli.FlagScope::Global(kind=@Cli.GlobalFlagKind::Action, ..) =>
          saw_global_help = true
        _ => ()
      }
    }
  }
  assert_true(saw_hidden)
  assert_true(saw_inherited)
  assert_true(saw_global_help)

  // Root spec includes unlisted subcommand losslessly
  let root_spec = match @Cli.CommandSpec::resolve(erased, ["srv"][:]) {
    Some(s) => s
    None => fail("expected root CommandSpec")
  }
  assert_eq(root_spec.subcommands.length(), 2)

  // Alias path and unknown path return None
  assert_true(@Cli.CommandSpec::resolve(erased, ["srv", "s"][:]) is None)
  assert_true(@Cli.CommandSpec::resolve(erased, ["srv", "nope"][:]) is None)
  assert_true(@Cli.CommandSpec::resolve(erased, []) is None)

  // Completions omit hidden flags and unlisted subcommands
  let desc = @Cli.Completions::from_command(erased)
  // The aliased subcommand is listed again under its alias "s".
  assert_eq(desc.subcommands.map(s => s.name), ["start", "s"])
  for f in desc.subcommands[0].flags {
    assert_true(f.name != "debug-token")
  }

  let bash = @Cli.Completions::generate("srv", @Cli.Shell::Bash, desc)
  assert_true(bash.contains("complete -F _srv srv"))
  assert_true(bash.contains("start"))
  assert_true(bash.contains("--port"))

  let zsh = @Cli.Completions::generate("srv", @Cli.Shell::Zsh, desc)
  assert_true(zsh.has_prefix("#compdef srv"))
  assert_true(zsh.contains("_srv_start"))

  let fish = @Cli.Completions::generate("srv", @Cli.Shell::Fish, desc)
  assert_true(fish.contains("complete -c srv"))
  assert_true(fish.contains("-l port"))

  let ps = @Cli.Completions::generate("srv", @Cli.Shell::PowerShell, desc)
  assert_true(
    ps.contains("Register-ArgumentCompleter -Native -CommandName 'srv'"),
  )
}

///|
async test "Interactive Prompt suite over deterministic Terminal::memory on all targets" {
  let theme = @Cli.Prompt::make_theme(prefix=">", tick="OK")

  // text with default & validator retry
  let (t1, h1) = @Platform.Terminal::memory(lines=["bad", "good"][:])
  let p_text = @Cli.Prompt::text("Username", validate=s => {
    if s == "bad" {
      Err("invalid username")
    } else {
      Ok(s)
    }
  })
  assert_eq(p_text.run(t1, theme~), @Concurrent.Outcome::Success("good"))
  assert_true(h1.output().contains("invalid username"))

  // confirm with default on empty line and invalid retry
  let (t2, _) = @Platform.Terminal::memory(lines=["maybe", ""][:])
  assert_eq(
    @Cli.Prompt::confirm("Continue?", initial=true).run(t2, theme~),
    @Concurrent.Outcome::Success(true),
  )

  // integer & float with bounds
  let (t3, _) = @Platform.Terminal::memory(lines=["abc", "99", "42", "3.25"][:])
  let p_nums = @Cli.Prompt::integer("Age", min=1, max=80).zip(
    @Cli.Prompt::float("Ratio", min=0.0, max=10.0),
  )
  assert_eq(p_nums.run(t3, theme~), @Concurrent.Outcome::Success((42, 3.25)))

  // select by index, title, and disabled retry
  let choices = [
    @Cli.PromptChoice::make("Alpha", "a", description="First"),
    @Cli.PromptChoice::make("Beta", "b", disabled=true),
    @Cli.PromptChoice::make("Gamma", "g"),
  ]
  let (t4, h4) = @Platform.Terminal::memory(lines=["2", "gamma"][:])
  assert_eq(
    @Cli.Prompt::select("Pick one", choices[:]).run(t4, theme~),
    @Concurrent.Outcome::Success("g"),
  )
  assert_true(h4.output().contains("disabled"))

  // multi_select with min validation
  let (t5, _) = @Platform.Terminal::memory(lines=["", "1,3"][:])
  assert_eq(
    @Cli.Prompt::multi_select("Pick many", choices[:], min=2).run(t5, theme~),
    @Concurrent.Outcome::Success(["a", "g"]),
  )

  // password masks secret in output and returns Redacted
  let (t6, h6) = @Platform.Terminal::memory(lines=["s3cr3t!"][:])
  match @Cli.Prompt::password("Password").run(t6, theme~) {
    @Concurrent.Outcome::Success(redacted) => {
      assert_eq(redacted.value(), "s3cr3t!")
      assert_false(h6.output().contains("s3cr3t!"))
      assert_true(h6.output().contains("*******"))
    }
    _ => fail("expected redacted password")
  }

  // Prompt::succeed, map, flat_map, all
  let (t7, _) = @Platform.Terminal::memory(lines=["alice", "bob"][:])
  let p_all = @Cli.Prompt::all(
    [@Cli.Prompt::text("First"), @Cli.Prompt::text("Second")][:],
  ).map(xs => xs.length())
  assert_eq(p_all.run(t7, theme~), @Concurrent.Outcome::Success(2))

  let p_chain = @Cli.Prompt::succeed("hi").flat_map(s => {
    @Cli.Prompt::succeed("\{s}!")
  })
  assert_eq(p_chain.run(t7, theme~), @Concurrent.Outcome::Success("hi!"))

  // EOF produces QuitError
  let (t_eof, _) = @Platform.Terminal::memory(lines=[][:])
  match @Cli.Prompt::text("Name").run(t_eof, theme~) {
    @Concurrent.Outcome::Failure(@Platform.QuitError(_)) => ()
    _ => fail("expected QuitError on EOF")
  }

  // Command::wizard over Terminal::memory
  let sub = @Cli.Command::make(
    "greet",
    @Cli.Flag::boolean("loud")
    .with_default(false)
    .as_param()
    .zip(@Cli.Argument::string("who").as_param()),
  )
  let cli = @Cli.Command::empty("app").with_subcommands([sub.erase()][:])
  let (t_wiz, _) = @Platform.Terminal::memory(lines=["1", "yes", "world"][:])
  assert_eq(
    cli.wizard(t_wiz, theme~),
    @Concurrent.Outcome::Success(["greet", "--loud", "--", "world"]),
  )
}

///|
async test "Param combinators: or_else, or_else_result, map_async, map_try_catch, filter_map, with_schema" {
  let primary = @Cli.Flag::string("config").as_param()
  let fallback = @Cli.Flag::string("config-url")
    .with_default("https://default")
    .as_param()
  let combined = primary.or_else(() => fallback)
  let args_empty = @Cli.ParsedArgs::make()
  assert_eq(
    combined.parse(args_empty),
    @Concurrent.Outcome::Success("https://default"),
  )

  let flags_map : Map[String, Array[String]] = Map([("config", ["local.json"])])
  let args_primary = @Cli.ParsedArgs::make(flags=flags_map)
  assert_eq(
    combined.parse(args_primary),
    @Concurrent.Outcome::Success("local.json"),
  )

  let either_param = @Cli.Flag::integer("id")
    .as_param()
    .or_else_result(() => @Cli.Flag::string("slug").as_param())
  let args_slug = @Cli.ParsedArgs::make(flags=Map([("slug", ["my-post"])]))
  assert_eq(
    either_param.parse(args_slug),
    @Concurrent.Outcome::Success(Err("my-post")),
  )

  let async_param = @Cli.Flag::integer("n")
    .as_param()
    .map_async(x => @Concurrent.Outcome::Success(x * 2))
  assert_eq(
    async_param.parse(@Cli.ParsedArgs::make(flags=Map([("n", ["21"])]))),
    @Concurrent.Outcome::Success(42),
  )

  let try_param = @Cli.Flag::string("word")
    .as_param()
    .map_try_catch(
      s => {
        if s == "boom" {
          fail("exploded")
        }
        s.length()
      },
      _ => "cannot be boom",
    )
  assert_eq(
    try_param.parse(@Cli.ParsedArgs::make(flags=Map([("word", ["hello"])]))),
    @Concurrent.Outcome::Success(5),
  )
  assert_true(
    try_param
    .parse(@Cli.ParsedArgs::make(flags=Map([("word", ["boom"])])))
    .is_failure(),
  )

  let fm_param = @Cli.Flag::integer("even")
    .as_param()
    .filter_map(n => if n % 2 == 0 { Some(n / 2) } else { None }, n => {
      "\{n} is odd"
    })
  assert_eq(
    fm_param.parse(@Cli.ParsedArgs::make(flags=Map([("even", ["10"])]))),
    @Concurrent.Outcome::Success(5),
  )
  assert_true(
    fm_param
    .parse(@Cli.ParsedArgs::make(flags=Map([("even", ["7"])])))
    .is_failure(),
  )

  let schema_param = @Cli.Flag::string("email")
    .with_schema(@Schema.Schema::string().check(@Schema.is_email()))
    .as_param()
  assert_eq(
    schema_param.parse(
      @Cli.ParsedArgs::make(flags=Map([("email", ["a@b.com"])])),
    ),
    @Concurrent.Outcome::Success("a@b.com"),
  )
  assert_true(
    schema_param
    .parse(@Cli.ParsedArgs::make(flags=Map([("email", ["invalid"])])))
    .is_failure(),
  )
}

///|
async test "Command validate failure, UserError, DuplicateOption, custom Presenter, CliConfig, and providers" {
  let svc_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("test.svc")
  let async_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new(
    "test.async",
  )
  let log : Array[String] = []
  let presented : Array[String] = []

  let custom_presenter : @Cli.Presenter = {
    present: (ev, _) => {
      match ev {
        @Cli.PresenterEvent::Help(command_path~, ..) =>
          presented.push("help:\{command_path.length()}")
        @Cli.PresenterEvent::Version(name~, version~) =>
          presented.push("version:\{name}@\{version}")
        @Cli.PresenterEvent::InvalidInvocation(errors~, ..) =>
          presented.push("invalid:\{errors.length()}")
      }
    },
  }

  let cmd = @Cli.Command::make(
      "run-job",
      @Cli.Flag::boolean("a")
      .with_default(false)
      .as_param()
      .zip(@Cli.Flag::boolean("b").with_default(false).as_param()),
    )
    .validate((input, _) => {
      if input.0 && input.1 {
        @Concurrent.Outcome::Failure(
          @Cli.CliError::validation_error("--a and --b are mutually exclusive"),
        )
      } else {
        @Concurrent.Outcome::Success(())
      }
    })
    .provide(@Layer.Layer::succeed(svc_tag, "injected"))
    .provide_async(async_tag, (_, _) => @Concurrent.Outcome::Success(99))
    .provide_effect_discard((_, _) => {
      log.push("before")
      @Concurrent.Outcome::Success(())
    })
    .with_handler((input, ctx) => {
      if input.0 {
        return @Concurrent.Outcome::Failure(
          @Cli.CliError::user_error(
            "db down",
            user_message="Database unavailable",
          ),
        )
      }
      log.push(
        "svc=\{ctx.get(svc_tag).unwrap_or("")}:n=\{ctx.get(async_tag).unwrap_or(0)}",
      )
      @Concurrent.Outcome::Success(())
    })

  let (stdio, handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
    .add(@Cli.CliOutput::presenter_tag(), custom_presenter)
    .add(
      @Cli.CliConfig::tag(),
      @Cli.CliConfig::make(built_ins=[@Cli.GlobalFlag::version()][:]),
    )

  // Happy path runs provide, provide_async, provide_effect_discard, and handler
  assert_eq(
    cmd.run_with_args(["--b"][:], version="9.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(log, ["before", "svc=injected:n=99"])

  // Validation error triggers custom presenter InvalidInvocation
  match cmd.run_with_args(["--a", "--b"][:], version="9.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      assert_eq(errors.length(), 1)
      assert_true(errors[0].message().contains("mutually exclusive"))
    }
    _ => fail("expected validation ShowHelp")
  }
  assert_true(presented.contains("invalid:1"))

  // Custom version built-in triggers custom presenter Version
  assert_eq(
    cmd.run_with_args(["--version"][:], version="9.0.0", context=ctx),
    @Concurrent.Outcome::Success(()),
  )
  assert_true(presented.contains("version:run-job@9.0.0"))

  // UserError formats error to stderr and returns Failure(UserError)
  handle.clear()
  match cmd.run_with_args(["--a"][:], version="9.0.0", context=ctx) {
    @Concurrent.Outcome::Failure(@Cli.CliError::UserError(user_message~, ..)) => {
      assert_eq(user_message, Some("Database unavailable"))
      assert_true(handle.stderr_string().contains("Database unavailable"))
    }
    _ => fail("expected UserError")
  }

  // DuplicateOption detection between parent shared flags and child flags
  let dup_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("test.dup")
  let child = @Cli.Command::make("child", @Cli.Flag::string("dup").as_param())
  let parent = @Cli.Command::empty("parent")
    .with_shared_flags(dup_tag, @Cli.Flag::string("dup").as_param())
    .with_subcommands([child.erase()][:])
  match
    parent.run_with_args(
      ["child", "--dup", "x"][:],
      version="1.0.0",
      context=ctx,
    ) {
    @Concurrent.Outcome::Failure(@Cli.CliError::ShowHelp(errors~, ..)) => {
      let mut found_dup = false
      for e in errors {
        match e {
          @Cli.CliError::DuplicateOption(option~, ..) if option == "dup" =>
            found_dup = true
          _ => ()
        }
      }
      assert_true(found_dup)
    }
    _ => fail("expected DuplicateOption")
  }
}

///|
async test "Prompt toggle, list, date, hidden, and FileSystem-validated file prompt" {
  let fs = @Platform.FileSystem::memory()
  ignore(fs.write_file_string("/ok.txt", "hi"))
  let (term, handle) = @Platform.Terminal::memory(
    lines=[
        "yes", "a, b , c", "bad-date", "2026-05-01", "topsecret", "/nope.txt", "/ok.txt",
      ][:],
  )
  assert_eq(
    @Cli.Prompt::toggle("Active?", active="on", inactive="off").run(term),
    @Concurrent.Outcome::Success(true),
  )
  assert_eq(
    @Cli.Prompt::list("Tags").run(term),
    @Concurrent.Outcome::Success(["a", "b", "c"]),
  )
  assert_eq(
    @Cli.Prompt::date("Release date").run(term),
    @Concurrent.Outcome::Success("2026-05-01"),
  )
  match @Cli.Prompt::hidden("Secret").run(term) {
    @Concurrent.Outcome::Success(r) => {
      assert_eq(r.value(), "topsecret")
      assert_false(handle.output().contains("topsecret"))
    }
    _ => fail("expected hidden secret")
  }
  assert_eq(
    @Cli.Prompt::file("Config file", must_exist=true).run(term, file_system=fs),
    @Concurrent.Outcome::Success("/ok.txt"),
  )
  assert_true(handle.output().contains("path does not exist: /nope.txt"))
}
