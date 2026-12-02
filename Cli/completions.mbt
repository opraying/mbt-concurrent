/// - **Overlay**: builder-values — Effect-v4 `Completions` descriptor extraction and static shell completion generators for Bash, Zsh, Fish, and PowerShell.

///|
/// Target shell for static completion script generation (Effect `Completions.Shell`).
#derive(Eq, @debug.Debug)
pub(all) enum Shell {
  Bash
  Zsh
  Fish
  PowerShell
}

///|
/// Parse a shell name (`bash`, `sh`, `zsh`, `fish`, `powershell`, `pwsh`).
pub fn Shell::parse(name : StringView) -> Shell? {
  match cli_to_lower_ascii(name.to_owned()) {
    "bash" | "sh" => Some(Bash)
    "zsh" => Some(Zsh)
    "fish" => Some(Fish)
    "powershell" | "pwsh" => Some(PowerShell)
    _ => None
  }
}

///|
/// Simplified value type used by completion script generators (Effect `Completions.FlagType` / `ArgumentType`).
#derive(Eq, @debug.Debug)
pub(all) enum CompletionValueType {
  Boolean
  String
  Int
  Finite
  Date
  Choice(Array[String])
  Path(PathType)
}

///|
/// Flag descriptor for shell completion generation (Effect `Completions.FlagDescriptor`).
#derive(Eq, @debug.Debug)
pub(all) struct FlagDescriptor {
  name : String
  aliases : Array[String]
  description : String?
  value_type : CompletionValueType
  optional_value : Bool
  repeatable : Bool
  negation : String?
}

///|
/// Positional argument descriptor for shell completion generation (Effect `Completions.ArgumentDescriptor`).
#derive(Eq, @debug.Debug)
pub(all) struct ArgumentDescriptor {
  name : String
  description : String?
  required : Bool
  variadic : Bool
  value_type : CompletionValueType
}

///|
/// Command tree descriptor for shell completion generation (Effect `Completions.CommandDescriptor`).
#derive(Eq, @debug.Debug)
pub(all) struct CommandDescriptor {
  name : String
  description : String?
  flags : Array[FlagDescriptor]
  arguments : Array[ArgumentDescriptor]
  subcommands : Array[CommandDescriptor]
}

///|
/// Bundled completion script generator holding a `CommandDescriptor` (Effect `Completions`).
pub(all) struct Completions {
  descriptor : CommandDescriptor
}

///|
/// Construct a `Completions` handle from a `CommandDescriptor`.
pub fn Completions::make(descriptor : CommandDescriptor) -> Completions {
  { descriptor, }
}

///|
fn cli_primitive_to_completion_type(
  kind : PrimitiveKind,
) -> CompletionValueType {
  match kind {
    Boolean => Boolean
    Int => Int
    Finite => Finite
    Date => Date
    Choice(vals) => Choice(vals.copy())
    Path(pt) => Path(pt)
    FileText | FileParse | FileSchema => Path(File)
    _ => String
  }
}

///|
fn cli_build_descriptor_rec(
  cmd : AnyCommand,
  inherited_flags : ArrayView[SingleParamMeta],
) -> CommandDescriptor {
  let flags : Array[FlagDescriptor] = []
  let seen : Map[String, Bool] = Map([])
  let add_meta = (m : SingleParamMeta) => {
    if m.hidden || seen.contains(m.name) {
      return
    }
    seen.set(m.name, true)
    flags.push({
      name: m.name,
      aliases: m.aliases.copy(),
      description: m.description,
      value_type: cli_primitive_to_completion_type(m.primitive_kind),
      optional_value: m.optional_value is Some(_),
      repeatable: m.is_variadic,
      negation: m.effective_negation(),
    })
  }
  for m in cmd.local_flags {
    add_meta(m)
  }
  for m in cmd.shared_flags {
    add_meta(m)
  }
  for m in inherited_flags {
    add_meta(m)
  }
  for gf in cmd.global_flags {
    for m in gf.extract_single_params() {
      add_meta(m)
    }
  }
  let arguments : Array[ArgumentDescriptor] = []
  for a in cmd.arguments {
    arguments.push({
      name: a.name,
      description: a.description,
      required: a.required,
      variadic: a.is_variadic,
      value_type: cli_primitive_to_completion_type(a.primitive_kind),
    })
  }
  let next_inherited : Array[SingleParamMeta] = inherited_flags.to_owned()
  for m in cmd.shared_flags {
    next_inherited.push(m)
  }
  let subcommands : Array[CommandDescriptor] = []
  for grp in cmd.subcommands {
    for sub in grp.commands {
      if !sub.unlisted {
        subcommands.push(cli_build_descriptor_rec(sub, next_inherited[:]))
      }
    }
  }
  let desc = match cmd.short_description {
    Some(sd) => Some(sd)
    None => cmd.description
  }
  { name: cmd.name, description: desc, flags, arguments, subcommands, }
}

///|
/// Extract a `CommandDescriptor` tree from `command`, omitting hidden flags and unlisted subcommands (Effect `Completions.fromCommand`).
pub fn Completions::from_command(command : AnyCommand) -> CommandDescriptor {
  cli_build_descriptor_rec(command, [])
}

///|
fn cli_sanitize_ident(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '_'
    sb.write_char(if ok { c } else { '_' })
  }
  sb.to_string()
}

///|
fn cli_is_shell_safe_choice_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_' ||
  c == '.' ||
  c == ',' ||
  c == '/' ||
  c == '@' ||
  c == '%' ||
  c == '+' ||
  c == '-'
}

///|
fn cli_escape_single_quotes(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c == '\'' {
      sb.write_string("'\\''")
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn cli_is_shell_word_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_' ||
  c == '-' ||
  c == '.' ||
  c == '/' ||
  c == '+' ||
  c == '@' ||
  c == ',' ||
  c == ':'
}

///|
fn cli_is_shell_word(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for c in s {
    if !cli_is_shell_word_char(c) {
      return false
    }
  }
  true
}

///|
/// A literal word for Bash/Zsh source (including case patterns): bare when it only
/// contains inert characters, otherwise single-quoted so globs, expansions, and command
/// substitutions in command, subcommand, or flag names are never evaluated.
fn cli_sh_word(s : String) -> String {
  if cli_is_shell_word(s) {
    s
  } else {
    "'\{cli_escape_single_quotes(s)}'"
  }
}

///|
/// A literal word for Fish source: bare when inert, otherwise single-quoted with Fish's
/// backslash escapes for backslash and single quote.
fn cli_fish_word(s : String) -> String {
  if cli_is_shell_word(s) {
    return s
  }
  let sb = StringBuilder()
  sb.write_char('\'')
  for c in s {
    if c == '\\' {
      sb.write_string("\\\\")
    } else if c == '\'' {
      sb.write_string("\\'")
    } else {
      sb.write_char(c)
    }
  }
  sb.write_char('\'')
  sb.to_string()
}

///|
/// Flatten CR/LF so text interpolated into a comment cannot start a new script line.
fn cli_one_line(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    sb.write_char(if c == '\n' || c == '\r' { ' ' } else { c })
  }
  sb.to_string()
}

///|
/// Escape one word for a Bash `compgen -W` word list, which re-expands its words
/// (parameter expansion and command substitution included): every non-inert character
/// is backslash-escaped so the word completes literally and never executes.
fn cli_bash_compgen_word(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c == '\n' || c == '\r' {
      sb.write_string("\\ ")
    } else if cli_is_shell_safe_choice_char(c) {
      sb.write_char(c)
    } else {
      sb.write_char('\\')
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn cli_sh_words(words : ArrayView[String]) -> Array[String] {
  words.map(cli_sh_word)
}

///|
fn cli_fish_words(words : ArrayView[String]) -> Array[String] {
  words.map(cli_fish_word)
}

///|
fn cli_zsh_escape_all(words : ArrayView[String]) -> Array[String] {
  words.map(cli_escape_zsh)
}

///|
fn cli_escape_zsh(s : String) -> String {
  let sb = StringBuilder()
  let mut prev_cr = false
  for c in s {
    if c == '\r' {
      sb.write_char(' ')
      prev_cr = true
    } else if c == '\n' {
      if !prev_cr {
        sb.write_char(' ')
      }
      prev_cr = false
    } else {
      prev_cr = false
      if c == '\\' {
        sb.write_string("\\\\")
      } else if c == '\'' {
        sb.write_string("'\\''")
      } else if c == ':' {
        sb.write_string("\\:")
      } else if c == ']' {
        sb.write_string("\\]")
      } else {
        sb.write_char(c)
      }
    }
  }
  sb.to_string()
}

///|
fn cli_escape_zsh_choice(s : String) -> String {
  let sb = StringBuilder()
  let mut prev_cr = false
  for c in s {
    if c == '\r' {
      sb.write_string("\\ ")
      prev_cr = true
    } else if c == '\n' {
      if !prev_cr {
        sb.write_string("\\ ")
      }
      prev_cr = false
    } else {
      prev_cr = false
      if c == '\'' {
        sb.write_string("\\'\\''")
      } else if cli_is_shell_safe_choice_char(c) {
        sb.write_char(c)
      } else {
        sb.write_char('\\')
        sb.write_char(c)
      }
    }
  }
  sb.to_string()
}

///|
fn cli_escape_fish(s : String) -> String {
  let sb = StringBuilder()
  let mut prev_cr = false
  for c in s {
    if c == '\r' {
      sb.write_char(' ')
      prev_cr = true
    } else if c == '\n' {
      if !prev_cr {
        sb.write_char(' ')
      }
      prev_cr = false
    } else {
      prev_cr = false
      if c == '\\' {
        sb.write_string("\\\\")
      } else if c == '\'' {
        sb.write_string("\\'")
      } else {
        sb.write_char(c)
      }
    }
  }
  sb.to_string()
}

///|
fn cli_escape_fish_choice(s : String) -> String {
  let escaped = StringBuilder()
  let mut prev_cr = false
  for c in s {
    if c == '\r' {
      escaped.write_string("\\ ")
      prev_cr = true
    } else if c == '\n' {
      if !prev_cr {
        escaped.write_string("\\ ")
      }
      prev_cr = false
    } else {
      prev_cr = false
      if cli_is_shell_safe_choice_char(c) {
        escaped.write_char(c)
      } else {
        escaped.write_char('\\')
        escaped.write_char(c)
      }
    }
  }
  cli_escape_fish(escaped.to_string())
}

///|
fn cli_hex_upper_4(code : Int32) -> String {
  let digits = "0123456789ABCDEF"
  let arr : Array[Char] = []
  for c in digits {
    arr.push(c)
  }
  let sb = StringBuilder()
  sb.write_char(arr[(code >> 12) & 0xF])
  sb.write_char(arr[(code >> 8) & 0xF])
  sb.write_char(arr[(code >> 4) & 0xF])
  sb.write_char(arr[code & 0xF])
  sb.to_string()
}

///|
fn cli_quote_ps(s : String) -> String {
  let parts : Array[String] = []
  let lit = StringBuilder()
  let mut lit_len = 0
  for c in s {
    let cp = c.to_int()
    if cp >= 0x20 && cp < 0x7F {
      if c == '\'' {
        lit.write_string("''")
      } else {
        lit.write_char(c)
      }
      lit_len += 1
    } else {
      if lit_len > 0 || parts.is_empty() {
        parts.push("'\{lit.to_string()}'")
        lit.reset()
        lit_len = 0
      }
      if cp <= 0xFFFF {
        parts.push("[char]0x\{cli_hex_upper_4(cp)}")
      } else {
        let u = cp - 0x10000
        let hi = 0xD800 + (u >> 10)
        let lo = 0xDC00 + (u & 0x3FF)
        parts.push("[char]0x\{cli_hex_upper_4(hi)}")
        parts.push("[char]0x\{cli_hex_upper_4(lo)}")
      }
    }
  }
  if lit_len > 0 || parts.is_empty() {
    parts.push("'\{lit.to_string()}'")
  }
  if parts.length() == 1 {
    parts[0]
  } else {
    "(\{cli_join_words(parts[:], " + ")})"
  }
}

///|
fn cli_ps_array(items : ArrayView[String]) -> String {
  let quoted : Array[String] = Array(capacity=items.length())
  for it in items {
    quoted.push(cli_quote_ps(it))
  }
  "@(\{cli_join_words(quoted[:], ", ")})"
}

///|
fn cli_ps_optional(s : String?) -> String {
  match s {
    Some(v) if !v.is_empty() => cli_quote_ps(v)
    _ => "$null"
  }
}

///|
fn cli_flag_all_forms(flag : FlagDescriptor) -> Array[String] {
  let out : Array[String] = ["--\{flag.name}"]
  for al in flag.aliases {
    if al.length() == 1 {
      out.push("-\{al}")
    } else {
      out.push("--\{al}")
    }
  }
  match flag.negation {
    Some(neg) => out.push("--\{neg}")
    None => ()
  }
  out
}

///|
fn cli_flag_non_negated_forms(flag : FlagDescriptor) -> Array[String] {
  let out : Array[String] = ["--\{flag.name}"]
  for al in flag.aliases {
    if al.length() == 1 {
      out.push("-\{al}")
    } else {
      out.push("--\{al}")
    }
  }
  out
}

///|
fn cli_flag_takes_separate_value(flag : FlagDescriptor) -> Bool {
  flag.value_type != Boolean && !flag.optional_value
}

///|
fn cli_bash_choices_helper(helper_name : String, lines : Array[String]) -> Unit {
  lines.push("\{helper_name}() {")
  lines.push("  local _cur=\"$1\" _word=\"$2\"; shift 2")
  lines.push("  COMPREPLY=()")
  lines.push("  local _choice _match")
  lines.push("  for _choice in \"$@\"; do")
  lines.push("    [[ \"$_choice\" == \"$_cur\"* ]] || continue")
  lines.push("    printf -v _match '%q' \"$_choice\"")
  lines.push("    COMPREPLY+=(\"$_match\")")
  lines.push("  done")
  lines.push("}")
  lines.push("")
}

///|
fn cli_bash_choices_call(
  helper_name : String,
  vals : ArrayView[String],
) -> String {
  let quoted : Array[String] = Array(capacity=vals.length())
  for v in vals {
    quoted.push("'\{cli_escape_single_quotes(v)}'")
  }
  if quoted.is_empty() {
    "\{helper_name} \"$cur\" \"$cur\""
  } else {
    "\{helper_name} \"$cur\" \"$cur\" \{cli_join_words(quoted[:], " ")}"
  }
}

///|
fn cli_bash_value_completion(
  vt : CompletionValueType,
  helper_name : String,
) -> String? {
  match vt {
    Choice(vals) => Some(cli_bash_choices_call(helper_name, vals[:]))
    Path(Directory) => Some("COMPREPLY=( $(compgen -d -- \"$cur\") )")
    Path(_) => Some("COMPREPLY=( $(compgen -f -- \"$cur\") )")
    _ => None
  }
}

///|
fn cli_generate_bash_fn(
  desc : CommandDescriptor,
  path : ArrayView[String],
  helper_name : String,
  lines : Array[String],
) -> Unit {
  let cur_path = path.to_owned()
  cur_path.push(desc.name)
  let fn_parts : Array[String] = []
  for seg in cur_path {
    fn_parts.push(cli_sanitize_ident(seg))
  }
  let fn_name = "_\{cli_join_words(fn_parts[:], "_")}"
  // Pre-escaped for `compgen -W`, which re-expands its word list.
  let all_flags : Array[String] = []
  for f in desc.flags {
    for form in cli_flag_all_forms(f) {
      all_flags.push(cli_bash_compgen_word(form))
    }
  }
  let sub_names : Array[String] = []
  for sub in desc.subcommands {
    sub_names.push(sub.name)
  }
  lines.push("\{fn_name}() {")
  lines.push("  local cur prev i")
  if path.is_empty() {
    lines.push("  local _command_index=0")
  } else {
    lines.push("  local _command_index=\"$1\"")
  }
  lines.push("  cur=\"${COMP_WORDS[COMP_CWORD]}\"")
  lines.push("  prev=\"${COMP_WORDS[COMP_CWORD-1]}\"")
  // Subcommand delegation skipping option values
  if !desc.subcommands.is_empty() {
    lines.push("  local _skip_next=0")
    lines.push("  for ((i = _command_index + 1; i < COMP_CWORD; i++)); do")
    lines.push("    if (( _skip_next )); then")
    lines.push("      _skip_next=0")
    lines.push("      continue")
    lines.push("    fi")
    lines.push("    case \"${COMP_WORDS[i]}\" in")
    for f in desc.flags {
      if cli_flag_takes_separate_value(f) {
        let forms = cli_sh_words(cli_flag_non_negated_forms(f)[:])
        let eq_forms : Array[String] = []
        for fm in forms {
          eq_forms.push("\{fm}=*")
        }
        lines.push("      \{cli_join_words(forms[:], "|")}) _skip_next=1 ;;")
        lines.push("      \{cli_join_words(eq_forms[:], "|")}) ;;")
      }
    }
    for sub in desc.subcommands {
      let sub_fn = "\{fn_name}_\{cli_sanitize_ident(sub.name)}"
      lines.push("      \{cli_sh_word(sub.name)}) \{sub_fn} \"$i\"; return ;;")
    }
    lines.push("    esac")
    lines.push("  done")
  }
  // Flag value completion
  let mut has_value_flags = false
  for f in desc.flags {
    if cli_flag_takes_separate_value(f) &&
      cli_bash_value_completion(f.value_type, helper_name) is Some(_) {
      has_value_flags = true
    }
  }
  if has_value_flags {
    lines.push("  case \"$prev\" in")
    for f in desc.flags {
      if !cli_flag_takes_separate_value(f) {
        continue
      }
      match cli_bash_value_completion(f.value_type, helper_name) {
        Some(comp) => {
          let forms = cli_sh_words(cli_flag_non_negated_forms(f)[:])
          let pattern = cli_join_words(forms[:], "|")
          lines.push("    \{pattern}) \{comp}; return ;;")
        }
        None => ()
      }
    }
    lines.push("  esac")
  }
  // Complete flags when cur starts with '-'
  if !all_flags.is_empty() {
    let flag_list = cli_join_words(all_flags[:], " ")
    lines.push("  if [[ \"$cur\" == -* ]]; then")
    lines.push(
      "    COMPREPLY=( $(compgen -W '\{cli_escape_single_quotes(flag_list)}' -- \"$cur\") )",
    )
    lines.push("    return")
    lines.push("  fi")
  }
  // Positional argument completions
  let arg_completions : Array[(Int32, ArgumentDescriptor, String)] = []
  for idx in 0..<desc.arguments.length() {
    let a = desc.arguments[idx]
    match cli_bash_value_completion(a.value_type, helper_name) {
      Some(comp) => arg_completions.push((idx, a, comp))
      None => ()
    }
  }
  if !arg_completions.is_empty() {
    lines.push("  local _position=0 _arg_skip=0 _end_of_options=0")
    lines.push("  for ((i = _command_index + 1; i < COMP_CWORD; i++)); do")
    lines.push("    if (( _arg_skip )); then")
    lines.push("      _arg_skip=0")
    lines.push("      continue")
    lines.push("    fi")
    lines.push("    if (( _end_of_options )); then")
    lines.push("      ((_position += 1))")
    lines.push("      continue")
    lines.push("    fi")
    lines.push("    case \"${COMP_WORDS[i]}\" in")
    lines.push("      --) _end_of_options=1 ;;")
    for f in desc.flags {
      let forms = cli_sh_words(cli_flag_all_forms(f)[:])
      if !cli_flag_takes_separate_value(f) {
        lines.push("      \{cli_join_words(forms[:], "|")}) ;;")
      } else {
        let nf = cli_sh_words(cli_flag_non_negated_forms(f)[:])
        let eq_forms : Array[String] = []
        for fm in nf {
          eq_forms.push("\{fm}=*")
        }
        lines.push("      \{cli_join_words(nf[:], "|")}) _arg_skip=1 ;;")
        lines.push("      \{cli_join_words(eq_forms[:], "|")}) ;;")
      }
    }
    lines.push("      -*) ;;")
    lines.push("      *) ((_position += 1)) ;;")
    lines.push("    esac")
    lines.push("  done")
    lines.push("  case \"$_position\" in")
    for entry in arg_completions {
      if !entry.1.variadic {
        lines.push("    \{entry.0}) \{entry.2}; return ;;")
      }
    }
    lines.push("  esac")
    for entry in arg_completions {
      if entry.1.variadic {
        lines.push("  if (( _position >= \{entry.0} )); then")
        lines.push("    \{entry.2}")
        lines.push("    return")
        lines.push("  fi")
        break
      }
    }
  } else if !sub_names.is_empty() {
    lines.push("  \{cli_bash_choices_call(helper_name, sub_names[:])}")
  } else {
    let joined = cli_join_words(all_flags[:], " ")
    lines.push(
      "  COMPREPLY=( $(compgen -W '\{cli_escape_single_quotes(joined)}' -- \"$cur\") )",
    )
  }
  lines.push("}")
  lines.push("")
  for sub in desc.subcommands {
    cli_generate_bash_fn(sub, cur_path[:], helper_name, lines)
  }
}

///|
fn cli_generate_bash(
  executable_name : String,
  descriptor : CommandDescriptor,
) -> String {
  let safe_exe = cli_sanitize_ident(executable_name)
  let helper_name = "_\{safe_exe}--choices"
  let lines : Array[String] = [
    "# bash completion for \{cli_one_line(executable_name)}",
    "",
  ]
  cli_bash_choices_helper(helper_name, lines)
  cli_generate_bash_fn(descriptor, [], helper_name, lines)
  let root_fn = "_\{cli_sanitize_ident(descriptor.name)}"
  lines.push("complete -F \{root_fn} \{cli_sh_word(executable_name)}")
  cli_join_words(lines[:], "\n")
}

///|
fn cli_zsh_value_action(vt : CompletionValueType) -> String {
  match vt {
    Boolean => ""
    Choice(vals) => {
      let escaped : Array[String] = Array(capacity=vals.length())
      for v in vals {
        escaped.push(cli_escape_zsh_choice(v))
      }
      ":value:(\{cli_join_words(escaped[:], " ")})"
    }
    Path(Directory) => ":directory:_directories"
    Path(_) => ":file:_files"
    Int => ":integer:"
    Finite => ":float:"
    Date => ":date:"
    String => ":value:"
  }
}

///|
fn cli_generate_zsh_fn(
  desc : CommandDescriptor,
  path : ArrayView[String],
  lines : Array[String],
) -> Unit {
  let cur_path = path.to_owned()
  cur_path.push(desc.name)
  let fn_parts : Array[String] = []
  for seg in cur_path {
    fn_parts.push(cli_sanitize_ident(seg))
  }
  let fn_name = "_\{cli_join_words(fn_parts[:], "_")}"
  lines.push("\{fn_name}() {")
  if !desc.subcommands.is_empty() {
    lines.push("  local context state state_descr line")
    lines.push("  typeset -A opt_args")
    lines.push("  local -a commands")
    lines.push("  commands=(")
    for sub in desc.subcommands {
      let d = match sub.description {
        Some(s) => cli_escape_zsh(s)
        None => ""
      }
      lines.push("    '\{cli_escape_zsh(sub.name)}:\{d}'")
    }
    lines.push("  )")
  }
  lines.push("  local -a specs")
  lines.push("  specs=(")
  for f in desc.flags {
    let d = match f.description {
      Some(s) => "[\{cli_escape_zsh(s)}]"
      None => ""
    }
    let is_opt = f.optional_value && f.value_type != Boolean
    let val_suffix = if is_opt { "=-" } else { "" }
    let raw_action = cli_zsh_value_action(f.value_type)
    let action = if is_opt { ":\{raw_action}" } else { raw_action }
    let excl = if f.repeatable {
      "*"
    } else {
      "(\{cli_join_words(cli_zsh_escape_all(cli_flag_all_forms(f)[:])[:], " ")})"
    }
    lines.push(
      "    '\{excl}--\{cli_escape_zsh(f.name)}\{val_suffix}\{d}\{action}'",
    )
    for al in f.aliases {
      let pref = if al.length() == 1 { "-" } else { "--" }
      lines.push(
        "    '\{excl}\{pref}\{cli_escape_zsh(al)}\{val_suffix}\{d}\{action}'",
      )
    }
    match f.negation {
      Some(neg) => {
        let neg_d = "[Disable \{cli_escape_zsh(f.name)}]"
        lines.push("    '\{excl}--\{cli_escape_zsh(neg)}\{neg_d}'")
      }
      None => ()
    }
  }
  for a in desc.arguments {
    let d = match a.description {
      Some(s) => cli_escape_zsh(s)
      None => cli_escape_zsh(a.name)
    }
    let pref = if a.variadic { "*" } else { "" }
    let act = match a.value_type {
      Choice(vals) => {
        let escaped : Array[String] = Array(capacity=vals.length())
        for v in vals {
          escaped.push(cli_escape_zsh_choice(v))
        }
        "(\{cli_join_words(escaped[:], " ")})"
      }
      Path(Directory) => "_directories"
      Path(_) => "_files"
      _ => ""
    }
    lines.push("    '\{pref}:\{d}:\{act}'")
  }
  if !desc.subcommands.is_empty() {
    lines.push("    '1:command:->command'")
    lines.push("    '*::arg:->args'")
  }
  lines.push("  )")
  if !desc.subcommands.is_empty() {
    lines.push("  _arguments -C \"${specs[@]}\"")
    lines.push("  case \"$state\" in")
    lines.push("    command)")
    lines.push("      _describe -t commands 'commands' commands")
    lines.push("      ;;")
    lines.push("    args)")
    lines.push("      case \"$words[1]\" in")
    for sub in desc.subcommands {
      let sub_fn = "\{fn_name}_\{cli_sanitize_ident(sub.name)}"
      lines.push("        \{cli_sh_word(sub.name)}) \{sub_fn} ;;")
    }
    lines.push("      esac")
    lines.push("      ;;")
    lines.push("  esac")
  } else {
    lines.push("  _arguments \"${specs[@]}\"")
  }
  lines.push("}")
  lines.push("")
  for sub in desc.subcommands {
    cli_generate_zsh_fn(sub, cur_path[:], lines)
  }
}

///|
fn cli_generate_zsh(
  executable_name : String,
  descriptor : CommandDescriptor,
) -> String {
  let lines : Array[String] = ["#compdef \{cli_one_line(executable_name)}", ""]
  cli_generate_zsh_fn(descriptor, [], lines)
  let root_fn = "_\{cli_sanitize_ident(descriptor.name)}"
  lines.push("\{root_fn} \"$@\"")
  cli_join_words(lines[:], "\n")
}

///|
fn cli_generate_fish_rec(
  executable_name : String,
  desc : CommandDescriptor,
  parent_path : ArrayView[String],
  lines : Array[String],
) -> Unit {
  let sub_names : Array[String] = []
  for sub in desc.subcommands {
    sub_names.push(sub.name)
  }
  let cond = if parent_path.is_empty() {
    if !sub_names.is_empty() {
      "__fish_use_subcommand"
    } else {
      ""
    }
  } else {
    let seen_parts : Array[String] = []
    for p in parent_path {
      seen_parts.push("__fish_seen_subcommand_from \{cli_fish_word(p)}")
    }
    let base = cli_join_words(seen_parts[:], "; and ")
    if !sub_names.is_empty() {
      "\{base}; and not __fish_seen_subcommand_from \{cli_join_words(cli_fish_words(sub_names[:])[:], " ")}"
    } else {
      base
    }
  }
  let cond_arg = if cond.is_empty() {
    ""
  } else {
    " -n '\{cli_escape_fish(cond)}'"
  }
  let exe = cli_fish_word(executable_name)
  let mut has_path_args = false
  for a in desc.arguments {
    match a.value_type {
      Path(_) => has_path_args = true
      _ => ()
    }
  }
  if !has_path_args {
    lines.push("complete -c \{exe}\{cond_arg} -f")
  }
  for sub in desc.subcommands {
    let d_part = match sub.description {
      Some(s) if !s.is_empty() => " -d '\{cli_escape_fish(s)}'"
      _ => ""
    }
    lines.push(
      "complete -c \{exe}\{cond_arg} -f -a '\{cli_escape_fish_choice(sub.name)}'\{d_part}",
    )
  }
  for f in desc.flags {
    let sb = StringBuilder()
    sb.write_string("complete -c \{exe}\{cond_arg} -l \{cli_fish_word(f.name)}")
    for al in f.aliases {
      if al.length() == 1 {
        sb.write_string(" -s \{cli_fish_word(al)}")
      } else {
        sb.write_string(" -l \{cli_fish_word(al)}")
      }
    }
    match f.description {
      Some(s) if !s.is_empty() => sb.write_string(" -d '\{cli_escape_fish(s)}'")
      _ => ()
    }
    if cli_flag_takes_separate_value(f) {
      match f.value_type {
        Boolean => ()
        Choice(vals) => {
          let escaped : Array[String] = Array(capacity=vals.length())
          for v in vals {
            escaped.push(cli_escape_fish_choice(v))
          }
          sb.write_string(" -r -f -a '\{cli_join_words(escaped[:], " ")}'")
        }
        Path(_) => sb.write_string(" -r -F")
        _ => sb.write_string(" -r -f")
      }
    }
    lines.push(sb.to_string())
    match f.negation {
      Some(neg) =>
        lines.push(
          "complete -c \{exe}\{cond_arg} -l \{cli_fish_word(neg)} -d 'Disable \{cli_escape_fish(f.name)}'",
        )
      None => ()
    }
  }
  // Positional argument completions
  for a in desc.arguments {
    let val_arg = match a.value_type {
      Choice(vals) => {
        let escaped : Array[String] = Array(capacity=vals.length())
        for v in vals {
          escaped.push(cli_escape_fish_choice(v))
        }
        Some("-r -f -a '\{cli_join_words(escaped[:], " ")}'")
      }
      Path(_) => Some("-r -F")
      _ => None
    }
    match val_arg {
      Some(va) => {
        let d_part = match a.description {
          Some(s) if !s.is_empty() => " -d '\{cli_escape_fish(s)}'"
          _ => ""
        }
        lines.push("complete -c \{exe}\{cond_arg} \{va}\{d_part}")
      }
      None => ()
    }
  }
  for sub in desc.subcommands {
    let next_path = parent_path.to_owned()
    next_path.push(sub.name)
    cli_generate_fish_rec(executable_name, sub, next_path[:], lines)
  }
}

///|
fn cli_generate_fish(
  executable_name : String,
  descriptor : CommandDescriptor,
) -> String {
  let lines : Array[String] = [
    "# fish completion for \{cli_one_line(executable_name)}",
  ]
  cli_generate_fish_rec(executable_name, descriptor, [], lines)
  cli_join_words(lines[:], "\n")
}

///|
fn cli_ps_value_fields(vt : CompletionValueType) -> String {
  let vals_str = match vt {
    Choice(vals) => cli_ps_array(vals[:])
    _ => "@()"
  }
  let pt_str = match vt {
    Path(File) => cli_quote_ps("file")
    Path(Directory) => cli_quote_ps("directory")
    Path(Either) => cli_quote_ps("either")
    _ => "$null"
  }
  "values = \{vals_str}; pathType = \{pt_str}"
}

///|
fn cli_ps_flag_entry(flag : FlagDescriptor) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "@{ name = \{cli_quote_ps(flag.name)}; forms = \{cli_ps_array(cli_flag_non_negated_forms(flag)[:])}; ",
  )
  let takes_val = if flag.value_type != Boolean { "$true" } else { "$false" }
  sb.write_string("takesValue = \{takes_val}; ")
  match flag.negation {
    Some(neg) => sb.write_string("negation = \{cli_quote_ps("--\{neg}")}; ")
    None => ()
  }
  if flag.optional_value {
    sb.write_string("optionalValue = $true; ")
  }
  if flag.repeatable {
    sb.write_string("repeatable = $true; ")
  }
  sb.write_string("\{cli_ps_value_fields(flag.value_type)}; ")
  sb.write_string("description = \{cli_ps_optional(flag.description)} }")
  sb.to_string()
}

///|
fn cli_ps_arg_entry(arg : ArgumentDescriptor) -> String {
  let var_str = if arg.variadic { "$true" } else { "$false" }
  "@{ name = \{cli_quote_ps(arg.name)}; variadic = \{var_str}; \{cli_ps_value_fields(arg.value_type)}; description = \{cli_ps_optional(arg.description)} }"
}

///|
fn cli_ps_push_list(
  lines : Array[String],
  field : String,
  entries : ArrayView[String],
) -> Unit {
  if entries.is_empty() {
    lines.push("  \{field} = @()")
    return
  }
  lines.push("  \{field} = @(")
  for e in entries {
    lines.push("    \{e}")
  }
  lines.push("  )")
}

///|
fn cli_generate_ps_contexts(
  data_name : String,
  desc : CommandDescriptor,
  path : ArrayView[String],
  lines : Array[String],
  seen : Map[String, Bool],
) -> Unit {
  let key = cli_join_words(path, " ")
  if seen.contains(key) {
    return
  }
  seen.set(key, true)
  lines.push("\{data_name}[\{cli_quote_ps(key)}] = @{")
  let sub_entries : Array[String] = []
  for sub in desc.subcommands {
    sub_entries.push(
      "@{ name = \{cli_quote_ps(sub.name)}; description = \{cli_ps_optional(sub.description)} }",
    )
  }
  cli_ps_push_list(lines, "subcommands", sub_entries[:])
  let flag_entries : Array[String] = []
  for f in desc.flags {
    flag_entries.push(cli_ps_flag_entry(f))
  }
  cli_ps_push_list(lines, "flags", flag_entries[:])
  let arg_entries : Array[String] = []
  for a in desc.arguments {
    arg_entries.push(cli_ps_arg_entry(a))
  }
  cli_ps_push_list(lines, "arguments", arg_entries[:])
  lines.push("}")
  for sub in desc.subcommands {
    let next_path = path.to_owned()
    next_path.push(sub.name)
    cli_generate_ps_contexts(data_name, sub, next_path[:], lines, seen)
  }
}

///|
fn cli_generate_powershell(
  executable_name : String,
  descriptor : CommandDescriptor,
) -> String {
  let data_name = "$global:_\{cli_sanitize_ident(executable_name)}_Completions"
  let lines : Array[String] = [
    "# PowerShell completion for \{executable_name}",
    "\{data_name} = [hashtable]::new([System.StringComparer]::Ordinal)",
  ]
  let seen : Map[String, Bool] = Map([])
  cli_generate_ps_contexts(data_name, descriptor, [], lines, seen)
  lines.push("")
  lines.push(
    "Register-ArgumentCompleter -Native -CommandName \{cli_quote_ps(executable_name)} -ScriptBlock {",
  )
  lines.push("  param($wordToComplete, $commandAst, $cursorPosition)")
  lines.push("  $spec = \{data_name}")
  lines.push(
    "  $results = [System.Collections.Generic.List[System.Management.Automation.CompletionResult]]::new()",
  )
  lines.push("  $add = {")
  lines.push(
    "    param([string]$value, [string]$type, $tooltip, [string]$typed)",
  )
  lines.push(
    "    if (-not $value.StartsWith($typed, [System.StringComparison]::OrdinalIgnoreCase)) { return }",
  )
  lines.push("    $text = $value")
  lines.push(
    "    if ($value -notmatch '^[\\w./:%+=\\\\-]+$') { $text = \"'\" + ($value -replace \"'\", \"''\") + \"'\" }",
  )
  lines.push("    if (-not $tooltip) { $tooltip = $value }")
  lines.push(
    "    $results.Add([System.Management.Automation.CompletionResult]::new($text, $value, $type, $tooltip))",
  )
  lines.push("  }")
  lines.push("  $path = ''")
  lines.push("  $context = $spec[$path]")
  lines.push("  $position = 0")
  lines.push("  $endOfOptions = $false")
  lines.push("  $pending = $null")
  lines.push("  $elements = $commandAst.CommandElements")
  lines.push("  for ($i = 1; $i -lt $elements.Count; $i++) {")
  lines.push("    $word = $elements[$i].Extent.Text")
  lines.push(
    "    if ($elements[$i].Extent.EndOffset -ge $cursorPosition) { break }",
  )
  lines.push("    if ($null -ne $pending) { $pending = $null; continue }")
  lines.push("    if ($word -ceq '--') { $endOfOptions = $true; continue }")
  lines.push("    if (-not $endOfOptions -and $word.StartsWith('-')) {")
  lines.push("      foreach ($f in $context.flags) {")
  lines.push(
    "        if ($f.takesValue -and -not $f.optionalValue -and ($f.forms -ccontains $word)) { $pending = $f }",
  )
  lines.push("      }")
  lines.push("      continue")
  lines.push("    }")
  lines.push(
    "    if (-not $endOfOptions -and $position -eq 0 -and ($context.subcommands.name -ccontains $word)) {",
  )
  lines.push(
    "      if ($path) { $path = $path + ' ' + $word } else { $path = $word }",
  )
  lines.push("      $context = $spec[$path]")
  lines.push("      continue")
  lines.push("    }")
  lines.push("    $position++")
  lines.push("  }")
  lines.push("  if ($null -ne $pending) {")
  lines.push("    foreach ($v in $pending.values) {")
  lines.push(
    "      & $add $v 'ParameterValue' $pending.description $wordToComplete",
  )
  lines.push("    }")
  lines.push("    return $results")
  lines.push("  }")
  lines.push("  if (-not $endOfOptions -and $position -eq 0) {")
  lines.push("    foreach ($sub in $context.subcommands) {")
  lines.push(
    "      & $add $sub.name 'Command' $sub.description $wordToComplete",
  )
  lines.push("    }")
  lines.push("  }")
  lines.push("  if ($position -lt $context.arguments.Count) {")
  lines.push("    foreach ($v in $context.arguments[$position].values) {")
  lines.push(
    "      & $add $v 'ParameterValue' $context.arguments[$position].description $wordToComplete",
  )
  lines.push("    }")
  lines.push("  }")
  lines.push("  if (-not $endOfOptions) {")
  lines.push("    foreach ($f in $context.flags) {")
  lines.push("      foreach ($form in $f.forms) {")
  lines.push(
    "        & $add $form 'ParameterName' $f.description $wordToComplete",
  )
  lines.push("      }")
  lines.push("      if ($f.negation) {")
  lines.push(
    "        & $add $f.negation 'ParameterName' ('Disable ' + $f.name) $wordToComplete",
  )
  lines.push("      }")
  lines.push("    }")
  lines.push("  }")
  lines.push("  return $results")
  lines.push("}")
  cli_join_words(lines[:], "\n")
}

///|
/// Generate a static shell completion script for `executable_name` and `shell` from `descriptor` (Effect `Completions.generate`).
pub fn Completions::generate(
  executable_name : String,
  shell : Shell,
  descriptor : CommandDescriptor,
) -> String {
  match shell {
    Bash => cli_generate_bash(executable_name, descriptor)
    Zsh => cli_generate_zsh(executable_name, descriptor)
    Fish => cli_generate_fish(executable_name, descriptor)
    PowerShell => cli_generate_powershell(executable_name, descriptor)
  }
}
