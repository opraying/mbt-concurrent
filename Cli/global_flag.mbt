/// - **Overlay**: higher-order — Effect-v4 `GlobalFlag` action/setting flags and built-ins (`help`, `version`, `completions`, `log_level`).

///|
/// Whether a global flag is an action (short-circuits execution) or a setting (configures context).
#derive(Eq, @debug.Debug)
pub(all) enum GlobalFlagKind {
  Action
  Setting
}

///|
/// Log level parsed by the built-in `--log-level` global flag.
#derive(Eq, @debug.Debug)
pub(all) enum CliLogLevel {
  All
  Trace
  Debug
  Info
  Warn
  Error
  Fatal
  Off
}

///|
pub impl Show for CliLogLevel with fn output(self, logger) {
  match self {
    All => logger.write_string("All")
    Trace => logger.write_string("Trace")
    Debug => logger.write_string("Debug")
    Info => logger.write_string("Info")
    Warn => logger.write_string("Warn")
    Error => logger.write_string("Error")
    Fatal => logger.write_string("Fatal")
    Off => logger.write_string("None")
  }
}

///|
pub extend CliLogLevel with Show::{output, to_string}

///|
/// Context delivered to global action flag handlers (Effect `GlobalFlag.HandlerContext`).
pub(all) struct GlobalFlagHandlerContext {
  command : AnyCommand
  command_path : Array[String]
  version : String
  built_ins : Array[GlobalFlag]
  context : @Layer.Context
}

///|
/// Type-erased global flag (action or setting) attached to `CliConfig` or a command tree (Effect `GlobalFlag`).
pub struct GlobalFlag {
  priv id : String
  priv kind : GlobalFlagKind
  priv metas : Array[SingleParamMeta]
  priv run_action : async (ParsedArgs, CliEnv, GlobalFlagHandlerContext) -> @Concurrent.Outcome[
    Bool,
    CliError,
  ] noraise
  priv apply_setting : async (ParsedArgs, CliEnv, @Layer.Context) -> @Concurrent.Outcome[
    @Layer.Context,
    CliError,
  ] noraise
}

///|
/// Inspect the `GlobalFlagKind` (`Action` or `Setting`).
pub fn GlobalFlag::kind(self : GlobalFlag) -> GlobalFlagKind {
  self.kind
}

///|
/// Inspect the identifier of this global flag.
pub fn GlobalFlag::id(self : GlobalFlag) -> String {
  self.id
}

///|
/// Extract underlying single flag metadata entries for this global flag.
pub fn GlobalFlag::extract_single_params(
  self : GlobalFlag,
) -> Array[SingleParamMeta] {
  let out : Array[SingleParamMeta] = Array(capacity=self.metas.length())
  for m in self.metas {
    out.push(cli_clone_single_meta(m))
  }
  out
}

///|
/// Typed handle for a setting global flag exposing its `@Layer.ServiceTag[A]` (Effect `GlobalFlag.Setting`).
pub struct GlobalSetting[A] {
  priv id : String
  priv tag : @Layer.ServiceTag[A]
  priv flag : Flag[A]
}

///|
/// Return the `@Layer.ServiceTag[A]` under which this setting's parsed value is stored in `@Layer.Context`.
pub fn[A] GlobalSetting::tag(self : GlobalSetting[A]) -> @Layer.ServiceTag[A] {
  self.tag
}

///|
/// Return the identifier of this global setting flag.
pub fn[A] GlobalSetting::id(self : GlobalSetting[A]) -> String {
  self.id
}

///|
/// Erase this `GlobalSetting[A]` into a `GlobalFlag` for `Command::with_global_flags` or `CliConfig`.
pub fn[A] GlobalSetting::as_global_flag(self : GlobalSetting[A]) -> GlobalFlag {
  let param = self.flag.as_param()
  let tag = self.tag
  {
    id: self.id,
    kind: Setting,
    metas: param.extract_single_params(),
    run_action: (_, _, _) => Success(false),
    apply_setting: (parsed, env, ctx) => {
      match param.parse(parsed, env~) {
        Success(v) => Success(ctx.add(tag, v))
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Construct a custom action `GlobalFlag` that runs `run` and short-circuits normal execution when `should_run(value)` is `true` (Effect `GlobalFlag.Action`).
pub fn[A] GlobalFlag::action(
  flag : Flag[A],
  should_run : (A) -> Bool,
  run : async (A, GlobalFlagHandlerContext) -> Unit,
  id? : String,
) -> GlobalFlag {
  let param = flag.as_param()
  let metas = param.extract_single_params()
  let resolved_id = match id {
    Some(s) => s
    None => if !metas.is_empty() { metas[0].name } else { "action" }
  }
  {
    id: resolved_id,
    kind: Action,
    metas,
    run_action: (parsed, env, handler_ctx) => {
      // Only trigger when at least one of this flag's canonical names was supplied
      let mut present = false
      for m in metas {
        match parsed.flags.get(m.name) {
          Some(vs) if !vs.is_empty() => {
            present = true
            break
          }
          _ => ()
        }
      }
      if !present {
        return Success(false)
      }
      match param.parse(parsed, env~) {
        Success(v) =>
          if should_run(v) {
            match
              (@async.handle_cancellation(() => run(v, handler_ctx)) catch {
                err =>
                  return Defect({
                    message: @debug.to_string(err),
                    location: "GlobalFlag.action",
                  })
              }) {
              Some(_) => Success(true)
              None => Interrupted(UserRequested("GlobalFlag.action cancelled"))
            }
          } else {
            Success(false)
          }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
    apply_setting: (_, _, ctx) => Success(ctx),
  }
}

///|
/// Construct a typed setting global flag providing its value in `@Layer.Context` (Effect `GlobalFlag.Setting`).
pub fn[A] GlobalFlag::setting(id : String, flag : Flag[A]) -> GlobalSetting[A] {
  { id, tag: @Layer.ServiceTag::new("Cli.GlobalFlag.\{id}"), flag, }
}

///|
let cli_log_level_tag : @Layer.ServiceTag[CliLogLevel?] = @Layer.ServiceTag::new(
  "Cli.GlobalFlag.log-level",
)

///|
/// Built-in `--help` / `-h` global action flag (Effect `GlobalFlag.Help`).
pub fn GlobalFlag::help() -> GlobalFlag {
  let flag = Flag::boolean("help")
    .with_alias("h")
    .with_description("Show help information")
    .without_negation()
    .with_default(false)
  GlobalFlag::action(
    flag,
    v => v,
    (_, hctx) => {
      let presenter = match hctx.context.get(cli_presenter_tag) {
        Some(p) => p
        None => CliOutput::default_presenter()
      }
      let help_doc = cli_build_help_for_path(
        hctx.command,
        hctx.command_path[:],
        hctx.built_ins[:],
      )
      (presenter.present)(
        Help(reason=Requested, command_path=hctx.command_path, help_doc~),
        hctx.context,
      )
    },
    id="help",
  )
}

///|
/// Built-in `--version` / `-v` global action flag (Effect `GlobalFlag.Version`).
pub fn GlobalFlag::version() -> GlobalFlag {
  let flag = Flag::boolean("version")
    .with_alias("v")
    .with_description("Show version information")
    .without_negation()
    .with_default(false)
  GlobalFlag::action(
    flag,
    v => v,
    (_, hctx) => {
      let presenter = match hctx.context.get(cli_presenter_tag) {
        Some(p) => p
        None => CliOutput::default_presenter()
      }
      (presenter.present)(
        Version(name=hctx.command.name, version=hctx.version),
        hctx.context,
      )
    },
    id="version",
  )
}

///|
/// Built-in `--wizard` global action flag starting interactive wizard mode (Effect `GlobalFlag.Wizard`).
pub fn GlobalFlag::wizard() -> GlobalFlag {
  let flag = Flag::boolean("wizard")
    .with_description("Start wizard mode for a command")
    .without_negation()
    .with_default(false)
  GlobalFlag::action(flag, v => v, (_, _) => (), id="wizard")
}

///|
/// Built-in `--completions <shell>` global action flag printing shell completion scripts (Effect `GlobalFlag.Completions`).
pub fn GlobalFlag::completions() -> GlobalFlag {
  let flag = Flag::choice_with_value(
      "completions",
      [
        ("bash", Shell::Bash),
        ("zsh", Shell::Zsh),
        ("fish", Shell::Fish),
        ("powershell", Shell::PowerShell),
        ("sh", Shell::Bash),
        ("pwsh", Shell::PowerShell),
      ][:],
    )
    .optional()
    .with_metavar("<bash|zsh|fish|powershell|sh|pwsh>")
    .with_description("Print shell completion script")
  GlobalFlag::action(
    flag,
    opt => opt is Some(_),
    (opt, hctx) => {
      match opt {
        Some(shell) => {
          let desc = Completions::from_command(hctx.command)
          let script = Completions::generate(hctx.command.name, shell, desc)
          cli_write_out(hctx.context, script)
        }
        None => ()
      }
    },
    id="completions",
  )
}

///|
/// Built-in `--log-level` global setting flag configuring `CliLogLevel?` in `@Layer.Context` (Effect `GlobalFlag.LogLevel`).
pub fn GlobalFlag::log_level() -> GlobalSetting[CliLogLevel?] {
  let flag = Flag::choice_with_value(
      "log-level",
      [
        ("all", CliLogLevel::All),
        ("trace", CliLogLevel::Trace),
        ("debug", CliLogLevel::Debug),
        ("info", CliLogLevel::Info),
        ("warn", CliLogLevel::Warn),
        ("warning", CliLogLevel::Warn),
        ("error", CliLogLevel::Error),
        ("fatal", CliLogLevel::Fatal),
        ("none", CliLogLevel::Off),
      ][:],
    )
    .optional()
    .with_description("Sets the minimum log level")
    .with_metavar("<all|trace|debug|info|warn|warning|error|fatal|none>")
  { id: "log-level", tag: cli_log_level_tag, flag, }
}

///|
/// The `@Layer.ServiceTag` for the built-in `--log-level` global setting value.
pub fn GlobalFlag::log_level_tag() -> @Layer.ServiceTag[CliLogLevel?] {
  cli_log_level_tag
}

///|
/// Default ordered built-in global flags (`help`, `version`, `wizard`, `completions`, `log_level`) (Effect `GlobalFlag.BuiltIns`).
pub fn GlobalFlag::built_ins() -> Array[GlobalFlag] {
  [
    GlobalFlag::help(),
    GlobalFlag::version(),
    GlobalFlag::wizard(),
    GlobalFlag::completions(),
    GlobalFlag::log_level().as_global_flag(),
  ]
}
