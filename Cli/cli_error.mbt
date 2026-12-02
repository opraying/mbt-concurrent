/// - **Overlay**: sum-view — Structured `CliError` error hierarchy, parameter kinds, and Effect-v4 formatted CLI diagnostics.

///|
/// Distinguishes flag parameters from positional arguments in parser metadata and errors.
#derive(Eq, @debug.Debug)
pub(all) enum ParamKind {
  Flag
  Argument
}

///|
pub impl Show for ParamKind with fn output(self, logger) {
  match self {
    Flag => logger.write_string("flag")
    Argument => logger.write_string("argument")
  }
}

///|
pub extend ParamKind with Show::{output, to_string}

///|
/// Structured CLI parsing, validation, help-request, and user-handler error (Effect `CliError`).
#derive(Eq, @debug.Debug)
pub(all) suberror CliError {
  UnrecognizedOption(
    option~ : String,
    command~ : Array[String]?,
    suggestions~ : Array[String],
  )
  DuplicateOption(
    option~ : String,
    parent_command~ : String,
    child_command~ : String,
  )
  MissingOption(option~ : String)
  MissingArgument(argument~ : String)
  UnexpectedArgument(arguments~ : Array[String])
  InvalidValue(
    option~ : String,
    value~ : String,
    expected~ : String,
    kind~ : ParamKind,
  )
  UnknownSubcommand(
    subcommand~ : String,
    parent~ : Array[String]?,
    suggestions~ : Array[String],
  )
  ValidationError(message~ : String)
  UserError(cause~ : String, user_message~ : String?)
  ShowHelp(command_path~ : Array[String], errors~ : Array[CliError])
}

///|
/// Construct an `UnrecognizedOption` error with optional command path and suggestions.
pub fn CliError::unrecognized_option(
  option : String,
  command? : ArrayView[String],
  suggestions~ : ArrayView[String] = [],
) -> CliError {
  let cmd = match command {
    Some(xs) => Some(xs.to_owned())
    None => None
  }
  UnrecognizedOption(option~, command=cmd, suggestions=suggestions.to_owned())
}

///|
/// Construct a `DuplicateOption` error for colliding parent/child flags.
pub fn CliError::duplicate_option(
  option : String,
  parent_command~ : String,
  child_command~ : String,
) -> CliError {
  DuplicateOption(option~, parent_command~, child_command~)
}

///|
/// Construct a `MissingOption` error for an absent required flag.
pub fn CliError::missing_option(option : String) -> CliError {
  MissingOption(option~)
}

///|
/// Construct a `MissingArgument` error for an absent required positional argument.
pub fn CliError::missing_argument(argument : String) -> CliError {
  MissingArgument(argument~)
}

///|
/// Construct an `UnexpectedArgument` error for leftover positional arguments.
pub fn CliError::unexpected_argument(arguments : ArrayView[String]) -> CliError {
  UnexpectedArgument(arguments=arguments.to_owned())
}

///|
/// Construct an `InvalidValue` error for a flag or positional argument value that failed parsing.
pub fn CliError::invalid_value(
  option~ : String,
  value~ : String,
  expected~ : String,
  kind~ : ParamKind = Flag,
) -> CliError {
  InvalidValue(option~, value~, expected~, kind~)
}

///|
/// Construct an `UnknownSubcommand` error with optional parent path and suggestions.
pub fn CliError::unknown_subcommand(
  subcommand : String,
  parent? : ArrayView[String],
  suggestions~ : ArrayView[String] = [],
) -> CliError {
  let par = match parent {
    Some(xs) => Some(xs.to_owned())
    None => None
  }
  UnknownSubcommand(subcommand~, parent=par, suggestions=suggestions.to_owned())
}

///|
/// Construct a `ValidationError` for cross-flag or domain validation failures.
pub fn CliError::validation_error(message : String) -> CliError {
  ValidationError(message~)
}

///|
/// Construct a `UserError` wrapping a handler failure with an optional user-facing message.
pub fn CliError::user_error(cause : String, user_message? : String) -> CliError {
  UserError(cause~, user_message~)
}

///|
/// Construct a `ShowHelp` control error carrying the active command path and any parse errors.
pub fn CliError::show_help(
  command_path : ArrayView[String],
  errors~ : ArrayView[CliError] = [],
) -> CliError {
  ShowHelp(command_path=command_path.to_owned(), errors=errors.to_owned())
}

///|
fn cli_join_words(words : ArrayView[String], sep : String) -> String {
  let sb = StringBuilder()
  for i in 0..<words.length() {
    if i > 0 {
      sb.write_string(sep)
    }
    sb.write_string(words[i])
  }
  sb.to_string()
}

///|
fn cli_quote_json_string(s : String) -> String {
  @json.Json::string(s).stringify()
}

///|
/// Tag name identifying the concrete `CliError` variant (used for grouping errors).
pub fn CliError::tag(self : CliError) -> String {
  match self {
    UnrecognizedOption(..) => "UnrecognizedOption"
    DuplicateOption(..) => "DuplicateOption"
    MissingOption(..) => "MissingOption"
    MissingArgument(..) => "MissingArgument"
    UnexpectedArgument(..) => "UnexpectedArgument"
    InvalidValue(..) => "InvalidValue"
    UnknownSubcommand(..) => "UnknownSubcommand"
    ValidationError(..) => "ValidationError"
    UserError(..) => "UserError"
    ShowHelp(..) => "ShowHelp"
  }
}

///|
/// Process exit code associated with this `CliError` (`0` for explicit/empty `ShowHelp`, `1` otherwise).
pub fn CliError::exit_code(self : CliError) -> Int32 {
  match self {
    ShowHelp(errors~, ..) => if errors.is_empty() { 0 } else { 1 }
    _ => 1
  }
}

///|
/// Format this `CliError` into its human-readable diagnostic message (Effect `CliError.message`).
pub fn CliError::message(self : CliError) -> String {
  match self {
    UnrecognizedOption(option~, command~, suggestions~) => {
      let base = match command {
        Some(cmd) if !cmd.is_empty() =>
          "Unrecognized flag: \{option} in command \{cli_join_words(cmd[:], " ")}"
        _ => "Unrecognized flag: \{option}"
      }
      if suggestions.is_empty() {
        base
      } else {
        let sug = cli_join_words(suggestions[:], "\n    ")
        "\{base}\n\n  Did you mean this?\n    \{sug}"
      }
    }
    DuplicateOption(option~, parent_command~, child_command~) =>
      "Duplicate flag name \"\{option}\" in parent command \"\{parent_command}\" and subcommand \"\{child_command}\". Parent will always claim this flag (Mode A semantics). Consider renaming one of them to avoid confusion."
    MissingOption(option~) => "Missing required flag: --\{option}"
    MissingArgument(argument~) => "Missing required argument: \{argument}"
    UnexpectedArgument(arguments~) => {
      let label = if arguments.length() == 1 { "argument" } else { "arguments" }
      let quoted : Array[String] = []
      for a in arguments {
        quoted.push(cli_quote_json_string(a))
      }
      "Unexpected positional \{label}: \{cli_join_words(quoted[:], ", ")}"
    }
    InvalidValue(option~, value~, expected~, kind~) => {
      let expectation = if expected.has_prefix("Expected ") ||
        expected.has_prefix("Expected:") {
        expected
      } else {
        "Expected: \{expected}"
      }
      match kind {
        Argument =>
          "Invalid value for argument <\{option}>: \"\{value}\". \{expectation}"
        Flag =>
          if value.is_empty() {
            "Missing value for flag --\{option}. \{expectation}"
          } else {
            "Invalid value for flag --\{option}: \"\{value}\". \{expectation}"
          }
      }
    }
    UnknownSubcommand(subcommand~, parent~, suggestions~) => {
      let base = match parent {
        Some(p) if !p.is_empty() =>
          "Unknown subcommand \"\{subcommand}\" for \"\{cli_join_words(p[:], " ")}\""
        _ => "Unknown subcommand \"\{subcommand}\""
      }
      if suggestions.is_empty() {
        base
      } else {
        let sug = cli_join_words(suggestions[:], "\n    ")
        "\{base}\n\n  Did you mean this?\n    \{sug}"
      }
    }
    ValidationError(message~) => message
    UserError(cause~, user_message~) =>
      match user_message {
        Some(m) if !m.is_empty() => m
        _ => if !cause.is_empty() { cause } else { "An error occurred" }
      }
    ShowHelp(..) => "Help requested"
  }
}

///|
/// Return the explicit or derived user-facing message for a `UserError`, or `None` for other variants (Effect `CliError.userMessage`).
pub fn CliError::user_message(self : CliError) -> String? {
  match self {
    UserError(..) => Some(self.message())
    _ => None
  }
}

///|
/// Read the user-facing message from a `CliError` when present (Effect `CliError.getUserMessage`).
pub fn CliError::get_user_message(self : CliError) -> String? {
  self.user_message()
}

///|
pub impl Show for CliError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
pub extend CliError with Show::{output, to_string}
