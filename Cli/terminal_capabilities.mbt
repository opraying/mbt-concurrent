/// - **Overlay**: builder-values — Terminal rendering capability detection (`can_color`, `can_animate`, `can_prompt`) matching Effect `TerminalCapabilities`.

///|
/// Terminal capability flags controlling styling, animations, and interactive prompts (Effect `TerminalCapabilities`).
#derive(Eq, @debug.Debug)
pub(all) struct TerminalCapabilities {
  can_color : Bool
  can_animate : Bool
  can_prompt : Bool
}

///|
let terminal_capabilities_tag : @Layer.ServiceTag[TerminalCapabilities] = @Layer.ServiceTag::new(
  "Cli.TerminalCapabilities",
)

///|
/// The `@Layer.ServiceTag` under which `TerminalCapabilities` is registered in a `@Layer.Context`.
pub fn TerminalCapabilities::tag() -> @Layer.ServiceTag[TerminalCapabilities] {
  terminal_capabilities_tag
}

///|
fn cli_is_non_empty(v : String?) -> Bool {
  match v {
    Some(s) => !s.is_empty()
    None => false
  }
}

///|
fn cli_to_lower_ascii(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      sb.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn cli_is_forcing_color(v : String?) -> Bool {
  match v {
    Some(s) if !s.is_empty() => {
      let lower = cli_to_lower_ascii(s)
      lower != "0" && lower != "false"
    }
    _ => false
  }
}

///|
/// Compute `TerminalCapabilities` from `NO_COLOR`, `FORCE_COLOR`, `TERM`, and TTY state.
///
/// `TERM=dumb` clears all three capabilities. Otherwise `NO_COLOR` disables color and
/// overrides `FORCE_COLOR`. `can_prompt` requires both stdin and stdout to be terminals.
pub fn TerminalCapabilities::detect(
  no_color? : String,
  force_color? : String,
  term? : String,
  stdin_is_terminal~ : Bool = false,
  stdout_is_terminal~ : Bool = false,
) -> TerminalCapabilities {
  if term == Some("dumb") {
    return { can_color: false, can_animate: false, can_prompt: false, }
  }
  {
    can_color: !cli_is_non_empty(no_color) &&
    (cli_is_forcing_color(force_color) || stdout_is_terminal),
    can_animate: stdout_is_terminal,
    can_prompt: stdin_is_terminal && stdout_is_terminal,
  }
}

///|
/// Detect `TerminalCapabilities` from the current process environment variables.
pub fn TerminalCapabilities::from_env(
  stdin_is_terminal~ : Bool = false,
  stdout_is_terminal~ : Bool = false,
) -> TerminalCapabilities {
  TerminalCapabilities::detect(
    no_color?=@env.get_env_var("NO_COLOR"),
    force_color?=@env.get_env_var("FORCE_COLOR"),
    term?=@env.get_env_var("TERM"),
    stdin_is_terminal~,
    stdout_is_terminal~,
  )
}

///|
/// Construct a `TerminalCapabilities` value with explicit flags.
pub fn TerminalCapabilities::make(
  can_color~ : Bool = false,
  can_animate~ : Bool = false,
  can_prompt~ : Bool = false,
) -> TerminalCapabilities {
  { can_color, can_animate, can_prompt, }
}

///|
/// Layer providing a fixed `TerminalCapabilities` value.
pub fn[E] TerminalCapabilities::layer_value(
  self : TerminalCapabilities,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(terminal_capabilities_tag, self)
}

///|
/// Layer that detects `TerminalCapabilities` from `@Platform.Stdio` in the context and
/// `config_provider` (defaulting to process environment variables) (Effect `TerminalCapabilities.layer`).
pub fn[E] TerminalCapabilities::layer(
  config_provider? : @Config.ConfigProvider,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_async(terminal_capabilities_tag, ctx => {
    let (stdin_tty, stdout_tty) = match ctx.get(@Platform.Stdio::tag()) {
      Some(stdio) => {
        let in_tty = match stdio.stdin_is_terminal() {
          Success(b) => b
          _ => false
        }
        let out_tty = match stdio.stdout_is_terminal() {
          Success(b) => b
          _ => false
        }
        (in_tty, out_tty)
      }
      None => (false, false)
    }
    let provider = match config_provider {
      Some(p) => p
      None => @Config.ConfigProvider::from_env()
    }
    let no_color = match
      provider.load(@Config.Config::string("NO_COLOR").option()) {
      Ok(v) => v
      Err(_) => None
    }
    let force_color = match
      provider.load(@Config.Config::string("FORCE_COLOR").option()) {
      Ok(v) => v
      Err(_) => None
    }
    let term = match provider.load(@Config.Config::string("TERM").option()) {
      Ok(v) => v
      Err(_) => None
    }
    Success(
      TerminalCapabilities::detect(
        no_color?,
        force_color?,
        term?,
        stdin_is_terminal=stdin_tty,
        stdout_is_terminal=stdout_tty,
      ),
    )
  })
}
