/// - **Overlay**: builder-values — Effect-v4 `CommandLine` quoting, joining, and secret-safe display formatting for POSIX, PowerShell, and Windows command lines.

///|
/// Shell or runtime command-line syntax targeted by `CommandLine` quoting helpers (Effect
/// `CommandLine.Format`).
#derive(Eq, @debug.Debug)
pub(all) enum CommandLineFormat {
  Posix
  PowerShell
  Windows
}

///|
/// One argument word in a command line, optionally secret (Effect `CommandLine.Word`).
#derive(Eq, @debug.Debug)
pub(all) enum CommandLineWord {
  Plain(String)
  Secret(@Config.Redacted[String])
}

///|
/// Category of failure returned by `CommandLine` formatting functions.
#derive(Eq, @debug.Debug)
pub(all) enum CommandLineErrorReason {
  NulCharacter
  InvalidArgument
  InvalidEscape
  UnterminatedQuote
  UnsupportedSyntax
}

///|
/// Error returned when a command line cannot be safely quoted or joined (Effect
/// `CommandLine.CommandLineError`). Messages never embed secret argument text.
#derive(Eq, @debug.Debug)
pub(all) suberror CommandLineError {
  CommandLineError(reason~ : CommandLineErrorReason, message~ : String)
}

///|
pub impl Show for CommandLineError with fn output(self, logger) {
  let CommandLineError(reason~, message~) = self
  logger.write_string("\{@debug.to_string(reason)}: \{message}")
}

///|
pub extend CommandLineError with Show::{output, to_string}

///|
/// Configured command-line formatter for Effect-v4 `CommandLine` quoting and display
/// helpers.
pub struct CommandLine {
  format : CommandLineFormat
}

///|
/// Construct a `CommandLine` formatter bound to `format` (default `Posix`).
pub fn CommandLine::make(format~ : CommandLineFormat = Posix) -> CommandLine {
  { format, }
}

///|
fn cmdline_is_posix_safe(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for c in s {
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '_' ||
      c == '@' ||
      c == '+' ||
      c == ':' ||
      c == ',' ||
      c == '.' ||
      c == '/' ||
      c == '-'
    if !ok {
      return false
    }
  }
  true
}

///|
/// Words that sh, bash, zsh or fish read as syntax in the program position
/// (Effect's `reservedWords`).
fn cmdline_is_posix_reserved_program(s : String) -> Bool {
  match s {
    "!"
    | "{"
    | "}"
    | "and"
    | "begin"
    | "case"
    | "coproc"
    | "do"
    | "done"
    | "elif"
    | "else"
    | "end"
    | "esac"
    | "fi"
    | "for"
    | "foreach"
    | "function"
    | "if"
    | "in"
    | "nocorrect"
    | "not"
    | "or"
    | "repeat"
    | "select"
    | "switch"
    | "then"
    | "time"
    | "until"
    | "while" => true
    _ => false
  }
}

///|
/// Single quotes keep every character literal; `'` and `\\` are written
/// outside the quotes as `'\\'` and `'\\\\'` (fish reads them as escapes inside).
fn cmdline_quote_posix(value : String) -> String {
  if cmdline_is_posix_safe(value) {
    return value
  }
  let sb = StringBuilder()
  sb.write_char('\'')
  for c in value {
    if c == '\'' || c == '\\' {
      sb.write_string("'\\")
      sb.write_char(c)
      sb.write_char('\'')
    } else {
      sb.write_char(c)
    }
  }
  sb.write_char('\'')
  sb.to_string()
}

///|
fn cmdline_quote_powershell(value : String) -> String {
  let sb = StringBuilder()
  sb.write_char('\'')
  for c in value {
    if c == '\'' ||
      c == '\u{2018}' ||
      c == '\u{2019}' ||
      c == '\u{201A}' ||
      c == '\u{201B}' {
      sb.write_char(c)
      sb.write_char(c)
    } else {
      sb.write_char(c)
    }
  }
  sb.write_char('\'')
  sb.to_string()
}

///|
fn cmdline_is_windows_cmd_meta(c : Char) -> Bool {
  c == '&' ||
  c == '|' ||
  c == '<' ||
  c == '>' ||
  c == '(' ||
  c == ')' ||
  c == '^' ||
  c == '%' ||
  c == '!'
}

///|
/// Windows argument quoting: 2n backslashes before a quote mean n backslashes,
/// 2n+1 mean n backslashes and a literal quote; other backslashes are literal.
fn cmdline_quote_windows_arg(value : String) -> String {
  cmdline_quote_windows_arg_with(value, false)
}

///|
/// Windows argument quoting, also quoting when `force` is set.
fn cmdline_quote_windows_arg_with(value : String, force : Bool) -> String {
  let needs_quotes = force ||
    value.is_empty() ||
    value
    .iter()
    .any(c => c == ' ' || c == '\t' || c == '\n' || c == '\u{000B}' || c == '"')
  if !needs_quotes {
    return value
  }
  let sb = StringBuilder()
  sb.write_char('"')
  let mut backslashes = 0
  for c in value {
    if c == '\\' {
      backslashes += 1
    } else if c == '"' {
      for k = 0; k < backslashes * 2 + 1; k = k + 1 {
        sb.write_char('\\')
      }
      sb.write_char('"')
      backslashes = 0
    } else {
      for k = 0; k < backslashes; k = k + 1 {
        sb.write_char('\\')
      }
      backslashes = 0
      sb.write_char(c)
    }
  }
  for k = 0; k < backslashes * 2; k = k + 1 {
    sb.write_char('\\')
  }
  sb.write_char('"')
  sb.to_string()
}

///|
/// Program names allow quotes for grouping but no backslash escapes.
fn cmdline_quote_windows_program(value : String) -> String {
  if !value.is_empty() && !value.iter().any(c => c == ' ' || c == '\t') {
    value
  } else {
    "\"\{value}\""
  }
}

///|
fn cmdline_has_nul(s : String) -> Bool {
  for c in s {
    if c == '\u{0000}' {
      return true
    }
  }
  false
}

///|
/// Quotes one word for `format`; the program (first word) follows different
/// rules from the arguments in POSIX shells and Windows programs (Effect
/// `quoteWord`).
fn cmdline_quote_word(
  format : CommandLineFormat,
  value : String,
  is_program : Bool,
) -> String {
  match format {
    Posix =>
      if is_program && cmdline_is_posix_reserved_program(value) {
        "'\{value}'"
      } else {
        cmdline_quote_posix(value)
      }
    PowerShell => cmdline_quote_powershell(value)
    Windows =>
      if is_program && !value.contains("\"") {
        cmdline_quote_windows_program(value)
      } else {
        cmdline_quote_windows_arg(value)
      }
  }
}

///|
fn cmdline_join_quoted(
  format : CommandLineFormat,
  quoted : Array[String],
) -> String {
  let joined = quoted.join(" ")
  if format is PowerShell {
    "& \{joined}"
  } else {
    joined
  }
}

///|
/// Escapes C0 / C1 control characters and U+2028 / U+2029 for display
/// (`\\n`, `\\r`, `\\t`, otherwise `\\uXXXX`).
fn cmdline_escape_control(value : String) -> String {
  let sb = StringBuilder()
  for c in value {
    let code = c.to_int()
    if code <= 0x1f ||
      (code >= 0x7f && code <= 0x9f) ||
      code == 0x2028 ||
      code == 0x2029 {
      match c {
        '\n' => sb.write_string("\\n")
        '\r' => sb.write_string("\\r")
        '\t' => sb.write_string("\\t")
        _ => {
          let hex = code.to_string(radix=16)
          sb.write_string("\\u")
          for _ in hex.length()..<4 {
            sb.write_char('0')
          }
          sb.write_string(hex)
        }
      }
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Quote a single plain argument for `format` (default `Posix`; Effect
/// `CommandLine.quote`). Raises `NulCharacter` for a NUL.
pub fn CommandLine::quote(
  word : StringView,
  format~ : CommandLineFormat = Posix,
) -> String raise CommandLineError {
  let value = word.to_owned()
  if cmdline_has_nul(value) {
    raise CommandLineError(
      reason=NulCharacter,
      message="The argument contains a NUL character",
    )
  }
  cmdline_quote_word(format, value, false)
}

///|
/// Quote a `CommandLineWord` as an argument (unwrapping `Secret` values for
/// execution), like `CommandLine::quote`.
pub fn CommandLine::quote_word(
  word : CommandLineWord,
  format~ : CommandLineFormat = Posix,
) -> String raise CommandLineError {
  let raw = match word {
    Plain(s) => s
    Secret(r) => r.value()
  }
  CommandLine::quote(raw, format~)
}

///|
/// Join a program and its arguments into a single command line for `format` (Effect
/// `CommandLine.join`).
pub fn CommandLine::join(
  words : ArrayView[String],
  format~ : CommandLineFormat = Posix,
) -> String raise CommandLineError {
  let wrapped : Array[CommandLineWord] = Array(capacity=words.length())
  for w in words {
    wrapped.push(Plain(w))
  }
  CommandLine::join_words(wrapped[:], format~)
}

///|
/// Join `CommandLineWord` values into a single runnable command line, unwrapping any
/// `Secret` arguments, with Effect `CommandLine.join`'s checks: a NUL in argument
/// i, PowerShell's `--%` after the program, and a double quote in a Windows program
/// name. Use `CommandLine::display` for log-safe output.
pub fn CommandLine::join_words(
  words : ArrayView[CommandLineWord],
  format~ : CommandLineFormat = Posix,
) -> String raise CommandLineError {
  let values : Array[String] = []
  for i, w in words {
    let value = match w {
      Plain(s) => s
      Secret(r) => r.value()
    }
    if cmdline_has_nul(value) {
      raise CommandLineError(
        reason=NulCharacter,
        message="Argument \{i} contains a NUL character",
      )
    }
    values.push(value)
  }
  if values.is_empty() {
    return ""
  }
  match format {
    PowerShell =>
      for i = 1; i < values.length(); i = i + 1 {
        if values[i] == "--%" {
          raise CommandLineError(
            reason=InvalidArgument,
            message="Argument \{i} is \"--%\", which PowerShell drops when it calls a program",
          )
        }
      }
    Windows =>
      if values[0].contains("\"") {
        raise CommandLineError(
          reason=InvalidArgument,
          message="A Windows program name cannot contain a double quote",
        )
      }
    Posix => ()
  }
  cmdline_join_quoted(
    format,
    values.mapi((i, v) => cmdline_quote_word(format, v, i == 0)),
  )
}

///|
/// Format a command line for logging and diagnostics (Effect `CommandLine.display`):
/// `Secret` words become `<redacted>`, and control characters in the quoted words are
/// escaped. Never fails.
pub fn CommandLine::display(
  words : ArrayView[CommandLineWord],
  format~ : CommandLineFormat = Posix,
) -> String {
  if words.is_empty() {
    return ""
  }
  let quoted : Array[String] = []
  for i, w in words {
    quoted.push(
      match w {
        Secret(_) => "<redacted>"
        Plain(s) =>
          cmdline_escape_control(cmdline_quote_word(format, s, i == 0))
      },
    )
  }
  cmdline_join_quoted(format, quoted)
}

///|
/// Quote a single argument for Windows `cmd.exe`, applying CRT backslash quoting and
/// caret-escaping `cmd.exe` metacharacters (`&`, `|`, `<`, `>`, `(`, `)`, `^`, `%`, `!`, `"`).
/// Rejects NUL and newline/CR characters which `cmd.exe` cannot safely pass.
pub fn CommandLine::quote_cmd(
  word : StringView,
) -> String raise CommandLineError {
  let raw = word.to_owned()
  if cmdline_has_nul(raw) {
    raise CommandLineError(
      reason=NulCharacter,
      message="The argument contains a NUL character",
    )
  }
  for c in raw {
    if c == '\n' || c == '\r' {
      raise CommandLineError(
        reason=InvalidArgument,
        message="cmd.exe arguments cannot contain newline characters",
      )
    }
  }
  let crt = cmdline_quote_windows_arg_with(
    raw,
    raw.iter().any(cmdline_is_windows_cmd_meta),
  )
  let sb = StringBuilder()
  for c in crt {
    if cmdline_is_windows_cmd_meta(c) || c == '"' {
      sb.write_char('^')
      sb.write_char(c)
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn cmdline_is_blank(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n'
}

///|
fn cmdline_is_expansion_start(c : Char, quoted : Bool) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_' ||
  c == '{' ||
  c == '(' ||
  c == '@' ||
  c == '*' ||
  c == '#' ||
  c == '?' ||
  c == '$' ||
  c == '!' ||
  c == '-' ||
  (!quoted && (c == '\'' || c == '"'))
}

///|
fn cmdline_is_assignment_name(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let first = chars[0]
  let first_ok = (first >= 'a' && first <= 'z') ||
    (first >= 'A' && first <= 'Z') ||
    first == '_'
  if !first_ok {
    return false
  }
  let limit = if chars.length() > 1 && chars[chars.length() - 1] == '+' {
    chars.length() - 1
  } else {
    chars.length()
  }
  for i = 1; i < limit; i = i + 1 {
    let c = chars[i]
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '_'
    if !ok {
      return false
    }
  }
  true
}

///|
fn cmdline_unsupported_unquoted(
  c : Char,
  next : Char?,
  word_start : Bool,
) -> String? {
  if c == '|' ||
    c == '&' ||
    c == ';' ||
    c == '<' ||
    c == '>' ||
    c == '(' ||
    c == ')' {
    return Some("The operator \"\{c}\" needs a shell")
  }
  if c == '`' {
    return Some("Command substitution needs a shell")
  }
  if c == '$' && next is Some(nc) && cmdline_is_expansion_start(nc, false) {
    return Some("The expansion \"$\{nc}\" needs a shell")
  }
  if c == '*' || c == '?' || c == '[' {
    return Some("The glob character \"\{c}\" needs a shell")
  }
  if !word_start {
    return None
  }
  if c == '#' {
    return Some("A comment needs a shell")
  }
  if c == '~' {
    return Some("Tilde expansion needs a shell")
  }
  if c == '=' && next is Some(nc) && !cmdline_is_blank(nc) {
    return Some("A leading \"=\" is expanded by zsh")
  }
  None
}

///|
fn cmdline_template_error(
  reason : CommandLineErrorReason,
  message : String,
  at : Int32,
) -> CommandLineError {
  CommandLineError(reason~, message="\{message} in template part \{at}")
}

///|
/// Parse a POSIX-style command line string into individual argument words with quote
/// and backslash-escape removal. Raises `InvalidEscape` on a trailing unquoted
/// backslash, `UnterminatedQuote` on an unclosed single or double quote, and
/// `UnsupportedSyntax` on shell operators, expansions, globs, comments, or assignments.
pub fn CommandLine::parse(
  input : StringView,
) -> Array[String] raise CommandLineError {
  let words = CommandLine::template([input.to_owned()][:], [][:])
  let out : Array[String] = Array(capacity=words.length())
  for w in words {
    match w {
      Plain(s) => out.push(s)
      Secret(r) => out.push(r.value())
    }
  }
  out
}

///|
/// Build an argument word list from literal template text segments interleaved with
/// interpolated `CommandLineWord` values (`texts.length()` should be `values.length() + 1`
/// or `values.length()`). Interpolated values are never split or unquoted; any word
/// containing a `Secret` becomes `Secret` as a whole (Effect `CommandLine.template`).
pub fn CommandLine::template(
  texts : ArrayView[String],
  values : ArrayView[CommandLineWord],
) -> Array[CommandLineWord] raise CommandLineError {
  let words : Array[CommandLineWord] = []
  let mut cur_parts : Array[CommandLineWord] = []
  let mut plain = true
  let mut brace_depth = 0
  // 0 = none, 1 = single quote, 2 = double quote
  let mut quote_mode = 0
  let mut quote_part = 0
  let mut part = 0

  let end_word = () => {
    if cur_parts.is_empty() {
      return
    }
    if cur_parts.length() == 1 && cur_parts[0] is Secret(_) {
      words.push(cur_parts[0])
    } else {
      let mut has_secret = false
      let sb = StringBuilder()
      for p in cur_parts {
        match p {
          Plain(s) => sb.write_string(s)
          Secret(r) => {
            has_secret = true
            sb.write_string(r.value())
          }
        }
      }
      let joined = sb.to_string()
      if has_secret {
        words.push(Secret(@Config.Redacted::make(joined)))
      } else {
        words.push(Plain(joined))
      }
    }
    cur_parts = []
    plain = true
    brace_depth = 0
  }

  let cur_plain_text = () => {
    let sb = StringBuilder()
    for p in cur_parts {
      match p {
        Plain(s) => sb.write_string(s)
        Secret(r) => sb.write_string(r.value())
      }
    }
    sb.to_string()
  }

  while part < texts.length() {
    let chars : Array[Char] = []
    for c in texts[part] {
      chars.push(c)
    }
    let mut i = 0
    while i < chars.length() {
      let c = chars[i]
      let next : Char? = if i + 1 < chars.length() {
        Some(chars[i + 1])
      } else {
        None
      }
      if quote_mode == 1 {
        if c == '\'' {
          quote_mode = 0
        } else {
          cur_parts.push(Plain(c.to_string()))
        }
      } else if quote_mode == 2 {
        if c == '"' {
          quote_mode = 0
        } else if c == '\\' {
          match next {
            Some(nc) if nc == '$' ||
              nc == '`' ||
              nc == '"' ||
              nc == '\\' ||
              nc == '\n' => {
              if nc != '\n' {
                cur_parts.push(Plain(nc.to_string()))
              }
              i += 1
            }
            _ => cur_parts.push(Plain("\\"))
          }
        } else if c == '`' {
          raise cmdline_template_error(
            UnsupportedSyntax,
            "Command substitution needs a shell",
            part,
          )
        } else if c == '$' &&
          next is Some(nc) &&
          cmdline_is_expansion_start(nc, true) {
          raise cmdline_template_error(
            UnsupportedSyntax,
            "The expansion \"$\{nc}\" needs a shell",
            part,
          )
        } else {
          cur_parts.push(Plain(c.to_string()))
        }
      } else if cmdline_is_blank(c) {
        end_word()
      } else if c == '\\' {
        match next {
          None =>
            raise cmdline_template_error(
              InvalidEscape,
              "A trailing backslash escapes nothing",
              part,
            )
          Some(nc) => {
            if nc != '\n' {
              cur_parts.push(Plain(nc.to_string()))
              plain = false
            }
            i += 1
          }
        }
      } else if c == '\'' {
        quote_mode = 1
        quote_part = part
        cur_parts.push(Plain(""))
        plain = false
      } else if c == '"' {
        quote_mode = 2
        quote_part = part
        cur_parts.push(Plain(""))
        plain = false
      } else {
        if cmdline_unsupported_unquoted(c, next, cur_parts.is_empty())
          is Some(msg) {
          raise cmdline_template_error(UnsupportedSyntax, msg, part)
        }
        if c == '{' {
          brace_depth += 1
        } else if c == '}' {
          if brace_depth > 0 {
            brace_depth -= 1
          }
        } else if brace_depth > 0 &&
          (c == ',' || (c == '.' && next is Some('.'))) {
          raise cmdline_template_error(
            UnsupportedSyntax,
            "Brace expansion needs a shell",
            part,
          )
        } else if c == '=' &&
          words.is_empty() &&
          plain &&
          cmdline_is_assignment_name(cur_plain_text()) {
          raise cmdline_template_error(
            UnsupportedSyntax,
            "A variable assignment needs a shell",
            part,
          )
        }
        cur_parts.push(Plain(c.to_string()))
      }
      i += 1
    }
    if part == values.length() {
      break
    }
    cur_parts.push(values[part])
    plain = false
    part = part + 1
  }
  if quote_mode != 0 {
    raise cmdline_template_error(
      UnterminatedQuote,
      "The quote is not closed",
      quote_part,
    )
  }
  end_word()
  words
}
