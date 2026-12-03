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
/// Whether a flag can be given more than once: the outermost variadic decides,
/// unless it allows at most one value (Effect `repeatableSingles`).
fn cli_meta_repeatable(m : SingleParamMeta) -> Bool {
  m.is_variadic && !(m.variadic_max is Some(max) && max <= 1)
}

///|
fn cli_build_descriptor_rec(
  cmd : AnyCommand,
  inherited_flags : ArrayView[SingleParamMeta],
) -> CommandDescriptor {
  let flags : Array[FlagDescriptor] = []
  let seen : Map[String, Bool] = Map([])
  // Local flags first, then ancestors' shared flags root to leaf (as in help).
  let own = cmd.local_flags.copy()
  for m in cmd.shared_flags {
    if !own.iter().any(o => o.name == m.name) {
      own.push(m)
    }
  }
  for i, m in [..own, ..inherited_flags] {
    if m.hidden || (i >= own.length() && seen.contains(m.name)) {
      continue
    }
    seen.set(m.name, true)
    flags.push({
      name: m.name,
      aliases: m.aliases.copy(),
      description: m.description,
      value_type: cli_primitive_to_completion_type(m.primitive_kind),
      optional_value: m.optional_value is Some(_),
      repeatable: cli_meta_repeatable(m),
      negation: m.effective_negation(),
    })
  }
  let arguments : Array[ArgumentDescriptor] = []
  for a in cmd.arguments {
    arguments.push({
      name: a.name,
      description: a.description,
      required: a.required &&
      (!a.is_variadic || (a.variadic_min is Some(min) && min > 0)),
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
      if sub.unlisted {
        continue
      }
      let descriptor = cli_build_descriptor_rec(sub, next_inherited[:])
      subcommands.push(descriptor)
      if sub.alias_name is Some(alias_name) && alias_name != sub.name {
        subcommands.push({ ..descriptor, name: alias_name, })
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
/// Extract a `CommandDescriptor` tree from `command`: local and shared flags, then
/// flags shared by ancestors, positional arguments, and listed subcommands
/// (an aliased subcommand appears once more under its alias). Hidden flags and
/// unlisted subcommands are omitted (Effect `Completions.fromCommand`).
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
  c is ('_' | '.' | ',' | '/' | '@' | '%' | '+' | '-')
}

///|
fn cli_escape_single_quotes(s : String) -> String {
  s.replace_all(old="'", new="'\\''")
}

///|
fn cli_is_shell_word(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for c in s {
    if !(cli_is_shell_safe_choice_char(c) || c == ':') {
      return false
    }
  }
  true
}

///|
/// A name in shell source where Effect writes it verbatim: kept bare when it
/// only contains inert characters (every real command and flag name), else
/// single-quoted so globs and expansions in it are never evaluated.
fn cli_sh_word(s : String) -> String {
  if cli_is_shell_word(s) {
    s
  } else {
    "'\{cli_escape_single_quotes(s)}'"
  }
}

///|
/// Backslash-escape every character outside `[A-Za-z0-9_.,/@%+-]`. A line
/// break (CR, LF or CRLF) becomes an escaped space: escaping it would join
/// lines instead (Effect writes it raw).
fn cli_escape_unsafe_chars(s : String) -> String {
  let sb = StringBuilder()
  for c in cli_flatten_newlines(s) {
    if !cli_is_shell_safe_choice_char(c) {
      sb.write_char('\\')
    }
    sb.write_char(c)
  }
  sb.to_string()
}

///|
/// Replace each line break (CRLF, CR or LF) with one space, so text cannot
/// start a new script line or leave a raw carriage return.
fn cli_flatten_newlines(s : String) -> String {
  s
  .replace_all(old="\r\n", new=" ")
  .replace_all(old="\r", new=" ")
  .replace_all(old="\n", new=" ")
}

///|
/// A name in Fish source: bare when inert, else single-quoted with Fish's
/// escapes for backslash and single quote.
fn cli_fish_word(s : String) -> String {
  if cli_is_shell_word(s) {
    s
  } else {
    "'\{cli_escape_fish(s)}'"
  }
}

///|
/// A name inside a single-quoted Fish condition (`-n '...'`), which Fish
/// evaluates again: quoted as a word first, then escaped for the outer quotes.
fn cli_fish_cond_word(s : String) -> String {
  cli_escape_fish(cli_fish_word(s))
}

///|
/// A name in a `complete -a '...'` candidate list, which Fish expands again:
/// verbatim when inert (as Effect writes it), else escaped like a choice.
fn cli_fish_candidate(s : String) -> String {
  if cli_is_shell_word(s) {
    cli_escape_fish(s)
  } else {
    cli_escape_fish_choice(s)
  }
}

///|
fn cli_flag_form(alias_name : String) -> String {
  if alias_name.length() == 1 {
    "-\{alias_name}"
  } else {
    "--\{alias_name}"
  }
}

///|
/// `--name`, then each alias as `-a` / `--alias`.
fn cli_flag_forms(flag : FlagDescriptor) -> Array[String] {
  ["--\{flag.name}", ..flag.aliases.map(cli_flag_form)]
}

///|
/// Long name that sets a boolean flag to false, if it has one.
fn cli_flag_negation(flag : FlagDescriptor) -> String? {
  match flag.value_type {
    Boolean => flag.negation
    _ => None
  }
}

///|
/// Every form of a flag, its negation included.
fn cli_flag_all_forms(flag : FlagDescriptor) -> Array[String] {
  let forms = cli_flag_forms(flag)
  if cli_flag_negation(flag) is Some(neg) {
    forms.push("--\{neg}")
  }
  forms
}

///|
/// Whether the flag reads its value from the next word.
fn cli_flag_takes_separate_value(flag : FlagDescriptor) -> Bool {
  !(flag.value_type is Boolean) && !flag.optional_value
}

// ---------------------------------------------------------------------------
// Bash (Effect internal/completions/bash.ts)
// ---------------------------------------------------------------------------

///|
let cli_bash_static : String =
  #|if ! type _init_completion &>/dev/null; then
  #|  _init_completion()
  #|  {
  #|    COMPREPLY=()
  #|    local _i _j=0 _piece _line="$COMP_LINE"
  #|    words=("${COMP_WORDS[0]}")
  #|    cword=0
  #|    _line="${_line#*"${COMP_WORDS[0]}"}"
  #|    for ((_i = 1; _i < ${#COMP_WORDS[@]}; _i++)); do
  #|      _piece="${COMP_WORDS[_i]}"
  #|      if [[ "$_line" == [[:blank:]]* ]]; then
  #|        ((_j++))
  #|        words[_j]="$_piece"
  #|      else
  #|        words[_j]="${words[_j]}$_piece"
  #|      fi
  #|      ((_i == COMP_CWORD)) && cword=$_j
  #|      _line="${_line#*"$_piece"}"
  #|    done
  #|    cur="${words[cword]}"
  #|    prev=""
  #|    ((cword > 0)) && prev="${words[cword-1]}"
  #|    return 0
  #|  }
  #|fi
  #|
  #|@CHOICES@()
  #|{
  #|  local _cur="$1" _word="$2"; shift 2
  #|
  #|  local _head="${_cur%"$_word"}"
  #|  local _open=""
  #|  case "$_head" in
  #|    *\') _open="'" ;;
  #|    *\") _open='"' ;;
  #|  esac
  #|
  #|  local _prefix="$_cur" _committed="$_head"
  #|  _prefix=${_prefix//\\/}; _prefix=${_prefix//\"/}; _prefix=${_prefix//\'/}
  #|  _committed=${_committed//\\/}; _committed=${_committed//\"/}; _committed=${_committed//\'/}
  #|
  #|  COMPREPLY=()
  #|  local _choice _rest _match
  #|  for _choice in "$@"; do
  #|    [[ "$_choice" == "$_prefix"* ]] || continue
  #|    _rest="${_choice#"$_committed"}"
  #|    case "$_open" in
  #|      "'")
  #|        if [[ "$_head" == "'" ]]; then
  #|          _match=${_rest//\'/\'\\\'\'}
  #|        else
  #|          [[ "$_rest" == *\'* ]] && continue
  #|          _match="$_rest"
  #|        fi
  #|        ;;
  #|      '"')
  #|        _match="${_rest//\\/\\\\}"
  #|        _match="${_match//\$/\\$}"
  #|        _match="${_match//\`/\\\`}"
  #|        _match="${_match//\"/\\\"}"
  #|        ;;
  #|      *)
  #|        printf -v _match '%q' "$_rest"
  #|        [[ -z "$_head" && "$_match" == '~'* ]] && _match="\\$_match"
  #|        ;;
  #|    esac
  #|    [[ -n "$_open" && "$_match" == *"$_open" ]] && _match+="$_open"
  #|    COMPREPLY+=("$_match")
  #|  done
  #|}
  #|
  #|@PATHS@()
  #|{
  #|  local _kind="$1" _cur="$2" _word="$3"
  #|
  #|  local _prefix="$_cur" _committed="${_cur%"$_word"}"
  #|  _prefix=${_prefix//\\/}; _prefix=${_prefix//\"/}; _prefix=${_prefix//\'/}
  #|  _committed=${_committed//\\/}; _committed=${_committed//\"/}; _committed=${_committed//\'/}
  #|
  #|  local _typed="" _dir="$_committed" _open="" _i
  #|  if [[ "$_word" == */* ]]; then
  #|    _typed="${_word%/*}/"
  #|    _dir="${_prefix%/*}/"
  #|    if [[ "$_cur" == "$_word" ]]; then
  #|      for ((_i = 0; _i < ${#_typed}; _i++)); do
  #|        case "$_open${_typed:_i:1}" in
  #|          \\|\"\\) ((_i += 1)) ;;
  #|          \"|\') _open="${_typed:_i:1}" ;;
  #|          \"\"|\'\') _open="" ;;
  #|        esac
  #|      done
  #|    fi
  #|  fi
  #|
  #|  local _path _names=() _rest="${_word#"$_typed"}"
  #|  while IFS= read -r _path; do
  #|    if [[ "$_path" == "$_dir"* ]]; then
  #|      _names+=("$_committed${_path#"$_dir"}")
  #|    elif [[ -z "$_committed" ]]; then
  #|      _names+=("$_path")
  #|      _typed="" _rest="" _open=""
  #|    fi
  #|  done < <(compgen "$_kind" -- "$_prefix")
  #|  if [[ -n "$_open" ]]; then
  #|    _typed+="$_open"
  #|    _rest="${_prefix##*/}"
  #|  fi
  #|
  #|  @CHOICES@ "${_cur%"$_word"}$_rest" "$_rest" "${_names[@]}"
  #|  for ((_i = 0; _i < ${#COMPREPLY[@]}; _i++)); do
  #|    COMPREPLY[_i]="$_typed${COMPREPLY[_i]}"
  #|  done
  #|}
  #|

///|
priv struct CliBashHelpers {
  choices : String
  paths : String
}

///|
fn cli_bash_choices_completion(
  values : ArrayView[String],
  helpers : CliBashHelpers,
) -> String {
  let quoted = values.map(v => "'\{cli_escape_single_quotes(v)}'")
  "\{helpers.choices} \"$cur\" \"$_comp_word\" \{cli_join_words(quoted[:], " ")}"
}

///|
fn cli_bash_value_completion(
  value_type : CompletionValueType,
  helpers : CliBashHelpers,
) -> String? {
  match value_type {
    Choice(values) => Some(cli_bash_choices_completion(values[:], helpers))
    Path(path_type) => {
      let kind = if path_type == Directory { "-d" } else { "-f" }
      Some("\{helpers.paths} \{kind} \"$cur\" \"$_comp_word\"")
    }
    _ => None
  }
}

///|
fn cli_bash_function_name(path : ArrayView[String]) -> String {
  "_" + cli_join_words(path.map(cli_sanitize_ident)[:], "_")
}

///|
fn cli_generate_bash_fn(
  descriptor : CommandDescriptor,
  parent_path : ArrayView[String],
  lines : Array[String],
  helpers : CliBashHelpers,
) -> Unit {
  let current_path = [..parent_path, descriptor.name]
  let is_root = parent_path.is_empty()
  lines.push("\{cli_bash_function_name(current_path[:])}()")
  lines.push("{")
  lines.push("  local cur prev words cword i")
  lines.push(
    if is_root {
      "  local _command_index=0"
    } else {
      "  local _command_index=\"$1\""
    },
  )
  lines.push("  _init_completion -n \"$COMP_WORDBREAKS\" || return")
  if is_root {
    lines.push("  local _comp_word=\"$2\"")
  }
  lines.push("")
  let flags_with_values = descriptor.flags.filter(cli_flag_takes_separate_value)
  if !flags_with_values.is_empty() {
    lines.push("  # Flag value completions")
    lines.push("  case \"$prev\" in")
    for flag in flags_with_values {
      if cli_bash_value_completion(flag.value_type, helpers) is Some(completion) {
        let forms = cli_flag_forms(flag).map(cli_sh_word)
        lines.push("    \{cli_join_words(forms[:], "|")})")
        lines.push("      \{completion}")
        lines.push("      return")
        lines.push("      ;;")
      }
    }
    lines.push("  esac")
    lines.push("")
  }
  if !descriptor.subcommands.is_empty() {
    lines.push("  # Subcommand dispatch")
    lines.push("  local cmd _skip_next=0")
    lines.push("  for ((i = _command_index + 1; i < cword; i++)); do")
    lines.push("    if (( _skip_next )); then")
    lines.push("      _skip_next=0")
    lines.push("      continue")
    lines.push("    fi")
    lines.push("    case \"${words[i]}\" in")
    for flag in flags_with_values {
      let forms = cli_flag_all_forms(flag).map(cli_sh_word)
      lines.push("      \{cli_join_words(forms[:], "|")}) _skip_next=1 ;;")
      let with_value = forms.map(f => f + "=*")
      lines.push("      \{cli_join_words(with_value[:], "|")}) ;;")
    }
    for sub in descriptor.subcommands {
      let sub_fn = cli_bash_function_name([..current_path, sub.name][:])
      lines.push("      \{cli_sh_word(sub.name)})")
      lines.push("        \{sub_fn} \"$i\"")
      lines.push("        return")
      lines.push("        ;;")
    }
    lines.push("    esac")
    lines.push("  done")
    lines.push("")
  }
  // Filter already-used flags (the whole alias group goes once any form is used).
  if !descriptor.flags.is_empty() {
    let groups = descriptor.flags.map(cli_flag_all_forms)
    let used = groups.mapi((i, _) => "_used_\{i}=\"\"")
    lines.push("  local \{cli_join_words(used[:], " ")}")
    lines.push("  for ((i = 1; i < cword; i++)); do")
    lines.push("    case \"${words[i]%%=*}\" in")
    for i, forms in groups {
      lines.push(
        "      \{cli_join_words(forms.map(cli_sh_word)[:], "|")}) _used_\{i}=1 ;;",
      )
    }
    lines.push("    esac")
    lines.push("  done")
    lines.push("  local _filtered_flags=\"\"")
    for i, forms in groups {
      let words = forms.map(cli_bash_compgen_word)
      let guard_text = if descriptor.flags[i].repeatable {
        ""
      } else {
        "[[ -n \"$_used_\{i}\" ]] || "
      }
      lines.push(
        "  \{guard_text}_filtered_flags+=\" \{cli_join_words(words[:], " ")}\"",
      )
    }
    lines.push("")
  }
  if !descriptor.flags.is_empty() || !descriptor.subcommands.is_empty() {
    lines.push("  # Complete flags (filtered) and subcommands")
    lines.push("  if [[ \"$cur\" == -* ]]; then")
    if !descriptor.flags.is_empty() {
      lines.push(
        "    COMPREPLY=( $(compgen -W \"$_filtered_flags\" -- \"$cur\") )",
      )
    }
    lines.push("    return")
    lines.push("  fi")
    lines.push("")
  }
  let args_with_completions : Array[(ArgumentDescriptor, String, Int32)] = []
  for i, argument in descriptor.arguments {
    if cli_bash_value_completion(argument.value_type, helpers) is Some(c) {
      args_with_completions.push((argument, c, i))
    }
  }
  if !args_with_completions.is_empty() {
    lines.push("  # Positional argument completions")
    lines.push("  local _position=0 _skip_next=0 _end_of_options=0")
    lines.push("  for ((i = _command_index + 1; i < cword; i++)); do")
    lines.push("    if (( _skip_next )); then")
    lines.push("      _skip_next=0")
    lines.push("      continue")
    lines.push("    fi")
    lines.push("    if (( _end_of_options )); then")
    lines.push("      ((_position += 1))")
    lines.push("      continue")
    lines.push("    fi")
    lines.push("    case \"${words[i]}\" in")
    lines.push("      --) _end_of_options=1 ;;")
    for flag in descriptor.flags {
      let forms = cli_flag_all_forms(flag).map(cli_sh_word)
      if cli_flag_takes_separate_value(flag) {
        lines.push("      \{cli_join_words(forms[:], "|")}) _skip_next=1 ;;")
        let with_value = forms.map(f => f + "=*")
        lines.push("      \{cli_join_words(with_value[:], "|")}) ;;")
      } else {
        lines.push("      \{cli_join_words(forms[:], "|")}) ;;")
      }
    }
    lines.push("      -*) ;;")
    lines.push("      *) ((_position += 1)) ;;")
    lines.push("    esac")
    lines.push("  done")
    lines.push("  case \"$_position\" in")
    for entry in args_with_completions {
      let (argument, completion, index) = entry
      if argument.variadic {
        continue
      }
      lines.push("    \{index})")
      lines.push("      \{completion}")
      lines.push("      return")
      lines.push("      ;;")
    }
    lines.push("  esac")
    if args_with_completions.iter().find_first(e => e.0.variadic)
      is Some((_, completion, index)) {
      lines.push("  if (( _position >= \{index} )); then")
      lines.push("    \{completion}")
      lines.push("    return")
      lines.push("  fi")
    }
  } else if !descriptor.subcommands.is_empty() {
    let names = descriptor.subcommands.map(s => s.name)
    lines.push("  \{cli_bash_choices_completion(names[:], helpers)}")
  }
  lines.push("}")
  lines.push("")
  for sub in descriptor.subcommands {
    cli_generate_bash_fn(sub, current_path[:], lines, helpers)
  }
}

///|
/// Escape one word of the double-quoted `_filtered_flags` list, which
/// `compgen -W` expands again: inert names stay bare (as Effect writes
/// them); any other character is escaped for both passes, so the word
/// completes literally and never runs an expansion.
fn cli_bash_compgen_word(s : String) -> String {
  if cli_is_shell_word(s) {
    return s
  }
  let sb = StringBuilder()
  for c in cli_flatten_newlines(s) {
    if cli_is_shell_safe_choice_char(c) {
      sb.write_char(c)
    } else {
      sb.write_string("\\\\")
      if c is ('$' | '`' | '"' | '\\') {
        sb.write_char('\\')
      }
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn cli_generate_bash(name : String, descriptor : CommandDescriptor) -> String {
  let safe = cli_sanitize_ident(name)
  let helpers : CliBashHelpers = {
    choices: "_\{safe}--choices",
    paths: "_\{safe}--paths",
  }
  let escaped = cli_one_line(cli_escape_single_quotes(name))
  let lines : Array[String] = [
    "###-begin-\{escaped}-completions-###",
    "#",
    "# Static completion script for Bash",
    "#",
    "# Installation:",
    "#   \{escaped} --completions bash >> ~/.bashrc",
    "#",
    "",
  ]
  lines.push(
    cli_bash_static
    .replace_all(old="@CHOICES@", new=helpers.choices)
    .replace_all(old="@PATHS@", new=helpers.paths),
  )
  cli_generate_bash_fn(descriptor, [], lines, helpers)
  lines.push("complete -F _\{safe} \{cli_sh_word(name)}")
  lines.push("###-end-\{escaped}-completions-###")
  cli_join_words(lines[:], "\n")
}

// ---------------------------------------------------------------------------
// Zsh (Effect internal/completions/zsh.ts)
// ---------------------------------------------------------------------------

///|
fn cli_escape_zsh(s : String) -> String {
  cli_flatten_newlines(s)
  .replace_all(old="\\", new="\\\\")
  .replace_all(old="'", new="'\\''")
  .replace_all(old=":", new="\\:")
}

///|
fn cli_escape_zsh_explanation(s : String) -> String {
  cli_escape_zsh(s).replace_all(old="]", new="\\]")
}

///|
fn cli_escape_zsh_choice(s : String) -> String {
  cli_escape_unsafe_chars(s).replace_all(old="'", new="'\\''")
}

///|
fn cli_zsh_value_action(value_type : CompletionValueType) -> String {
  match value_type {
    Boolean => ""
    Choice(values) =>
      ":value:(\{cli_join_words(values.map(cli_escape_zsh_choice)[:], " ")})"
    Path(Directory) => ":directory:_directories"
    Path(_) => ":file:_files"
    Int => ":integer:"
    Finite => ":float:"
    Date => ":date:"
    String => ":value:"
  }
}

///|
fn cli_zsh_arg_action(value_type : CompletionValueType) -> String {
  match value_type {
    Choice(values) =>
      "(\{cli_join_words(values.map(cli_escape_zsh_choice)[:], " ")})"
    Path(Directory) => "_directories"
    Path(_) => "_files"
    _ => ""
  }
}

///|
fn cli_zsh_flag_specs(flag : FlagDescriptor) -> Array[String] {
  let desc = match flag.description {
    Some(d) if !d.is_empty() => "[\{cli_escape_zsh_explanation(d)}]"
    _ => ""
  }
  let optional = flag.optional_value && !(flag.value_type is Boolean)
  let value_suffix = if optional { "=-" } else { "" }
  let action = if optional {
    ":" + cli_zsh_value_action(flag.value_type)
  } else {
    cli_zsh_value_action(flag.value_type)
  }
  let excl = if flag.repeatable {
    "*"
  } else {
    "(\{cli_join_words(cli_flag_all_forms(flag).map(cli_escape_zsh)[:], " ")})"
  }
  let specs = [
    "'\{excl}--\{cli_escape_zsh(flag.name)}\{value_suffix}\{desc}\{action}'",
  ]
  for a in flag.aliases {
    specs.push(
      "'\{excl}\{cli_escape_zsh(cli_flag_form(a))}\{value_suffix}\{desc}\{action}'",
    )
  }
  if cli_flag_negation(flag) is Some(neg) {
    let neg_desc = match flag.description {
      Some(d) if !d.is_empty() =>
        "[\{cli_escape_zsh_explanation("Disable " + flag.name)}]"
      _ => ""
    }
    specs.push("'\{excl}--\{cli_escape_zsh(neg)}\{neg_desc}'")
  }
  specs
}

///|
fn cli_zsh_arg_spec(arg : ArgumentDescriptor) -> String {
  let desc = match arg.description {
    Some(d) if !d.is_empty() => cli_escape_zsh(d)
    _ => cli_escape_zsh(arg.name)
  }
  let prefix = if arg.variadic { "*" } else { "" }
  "'\{prefix}:\{desc}:\{cli_zsh_arg_action(arg.value_type)}'"
}

///|
fn cli_generate_zsh_fn(
  descriptor : CommandDescriptor,
  parent_path : ArrayView[String],
  lines : Array[String],
) -> Unit {
  let current_path = [..parent_path, descriptor.name]
  lines.push("\{cli_bash_function_name(current_path[:])}() {")
  if !descriptor.subcommands.is_empty() {
    lines.push("  local context state state_descr line")
    lines.push("  typeset -A opt_args")
    lines.push("")
    lines.push("  local -a commands")
    lines.push("  commands=(")
    for sub in descriptor.subcommands {
      let desc = match sub.description {
        Some(d) if !d.is_empty() => cli_escape_zsh(d)
        _ => ""
      }
      lines.push("    '\{cli_escape_zsh(sub.name)}:\{desc}'")
    }
    lines.push("  )")
    lines.push("")
    lines.push("  local -a specs")
    lines.push("  specs=(")
    for flag in descriptor.flags {
      for spec in cli_zsh_flag_specs(flag) {
        lines.push("    \{spec}")
      }
    }
    if !descriptor.arguments.is_empty() {
      lines.push("    -")
      lines.push("    parent-arguments")
      for arg in descriptor.arguments {
        lines.push("    \{cli_zsh_arg_spec(arg)}")
      }
      lines.push("    -")
      lines.push("    subcommands")
    }
    lines.push("    '1:command:->command'")
    lines.push("    '*::arg:->args'")
    lines.push("  )")
    lines.push("")
    lines.push("  _arguments -C \"${specs[@]}\"")
    lines.push("")
    lines.push("  case \"$state\" in")
    lines.push("    command)")
    lines.push("      _describe -t commands 'commands' commands")
    lines.push("      ;;")
    lines.push("    args)")
    lines.push("      case \"$words[1]\" in")
    for sub in descriptor.subcommands {
      lines.push("        \{cli_sh_word(sub.name)})")
      lines.push(
        "          \{cli_bash_function_name([..current_path, sub.name][:])}",
      )
      lines.push("          ;;")
    }
    lines.push("      esac")
    lines.push("      ;;")
    lines.push("  esac")
  } else {
    let specs : Array[String] = []
    for flag in descriptor.flags {
      for spec in cli_zsh_flag_specs(flag) {
        specs.push(spec)
      }
    }
    for arg in descriptor.arguments {
      specs.push(cli_zsh_arg_spec(arg))
    }
    if !specs.is_empty() {
      lines.push("  local -a specs")
      lines.push("  specs=(")
      for spec in specs {
        lines.push("    \{spec}")
      }
      lines.push("  )")
      lines.push("  _arguments \"${specs[@]}\"")
    }
  }
  lines.push("}")
  lines.push("")
  for sub in descriptor.subcommands {
    cli_generate_zsh_fn(sub, current_path[:], lines)
  }
}

///|
fn cli_generate_zsh(name : String, descriptor : CommandDescriptor) -> String {
  let safe = cli_sanitize_ident(name)
  let word = cli_sh_word(name)
  let comment = cli_one_line(name)
  let lines : Array[String] = [
    "#compdef \{comment}",
    "###-begin-\{comment}-completions-###",
    "#",
    "# Static completion script for Zsh",
    "#",
    "# Installation:",
    "#   \{comment} --completions zsh > ~/.zsh/completions/_\{comment}",
    "#   then add ~/.zsh/completions to your fpath",
    "#",
    "",
  ]
  cli_generate_zsh_fn(descriptor, [], lines)
  lines.push("# Handle both direct invocation and autoload")
  lines.push("if [[ \"${zsh_eval_context[-1]}\" == \"loadautofunc\" ]]; then")
  lines.push("  _\{safe} \"$@\"")
  lines.push("else")
  lines.push("  compdef _\{safe} \{word}")
  lines.push("fi")
  lines.push("###-end-\{comment}-completions-###")
  cli_join_words(lines[:], "\n")
}

///|
/// Flatten CR/LF so text interpolated into a comment cannot start a new line.
fn cli_one_line(s : String) -> String {
  cli_flatten_newlines(s)
}

// ---------------------------------------------------------------------------
// Fish (Effect internal/completions/fish.ts)
// ---------------------------------------------------------------------------

///|
fn cli_escape_fish(s : String) -> String {
  cli_flatten_newlines(s)
  .replace_all(old="\\", new="\\\\")
  .replace_all(old="'", new="\\'")
}

///|
fn cli_escape_fish_choice(s : String) -> String {
  cli_escape_fish(cli_escape_unsafe_chars(s))
}

///|
fn cli_fish_subcommand_condition(
  parent_path : ArrayView[String],
  child_names : ArrayView[String],
) -> String {
  if parent_path.is_empty() {
    return if child_names.is_empty() { "" } else { "__fish_use_subcommand" }
  }
  let parent = cli_join_words(
    parent_path.map(p => "__fish_seen_subcommand_from \{cli_fish_cond_word(p)}")[:],
    "; and ",
  )
  if child_names.is_empty() {
    parent
  } else {
    let children = cli_join_words(child_names.map(cli_fish_cond_word)[:], " ")
    "\{parent}; and not __fish_seen_subcommand_from \{children}"
  }
}

///|
fn cli_fish_contains_opt(flag : FlagDescriptor) -> String {
  let opt_args : Array[String] = []
  for a in flag.aliases {
    if a.length() == 1 {
      opt_args.push("-s \{cli_fish_cond_word(a)}")
    }
  }
  opt_args.push(cli_fish_cond_word(flag.name))
  for a in flag.aliases {
    if a.length() > 1 {
      opt_args.push(cli_fish_cond_word(a))
    }
  }
  if cli_flag_negation(flag) is Some(neg) {
    opt_args.push(cli_fish_cond_word(neg))
  }
  "not __fish_contains_opt \{cli_join_words(opt_args[:], " ")}"
}

///|
fn cli_fish_value_flag_dedup(flag : FlagDescriptor) -> String {
  let forms = cli_join_words(
    cli_flag_forms(flag).map(cli_fish_cond_word)[:],
    " ",
  )
  "begin; \{cli_fish_contains_opt(flag)}; or contains -- (commandline -poc)[-1] \{forms}; end"
}

///|
fn cli_fish_value_args(
  value_type : CompletionValueType,
  is_flag : Bool,
) -> String? {
  match value_type {
    Boolean => None
    Choice(values) =>
      Some(
        "-r -f -a '\{cli_join_words(values.map(cli_escape_fish_choice)[:], " ")}'",
      )
    Path(_) => Some("-r -F")
    _ => if is_flag { Some("-r -f") } else { None }
  }
}

///|
fn cli_fish_flag_args(flag : FlagDescriptor) -> Array[String] {
  let args = ["-l \{cli_fish_word(flag.name)}"]
  for a in flag.aliases {
    args.push(
      if a.length() == 1 {
        "-s \{cli_fish_word(a)}"
      } else {
        "-l \{cli_fish_word(a)}"
      },
    )
  }
  if flag.description is Some(d) && !d.is_empty() {
    args.push("-d '\{cli_escape_fish(d)}'")
  }
  if cli_flag_takes_separate_value(flag) &&
    cli_fish_value_args(flag.value_type, true) is Some(v) {
    args.push(v)
  }
  args
}

///|
fn cli_generate_fish_rec(
  exe : String,
  descriptor : CommandDescriptor,
  parent_path : ArrayView[String],
  lines : Array[String],
) -> Unit {
  let sub_names = descriptor.subcommands.map(s => s.name)
  let condition = cli_fish_subcommand_condition(parent_path, sub_names[:])
  let base = "complete -c \{exe}"
  let with_condition = if condition.is_empty() {
    base
  } else {
    "\{base} -n '\{condition}'"
  }
  if !descriptor.arguments.iter().any(a => a.value_type is Path(_)) {
    lines.push("\{with_condition} -f")
  }
  for sub in descriptor.subcommands {
    let line = "\{with_condition} -f -a '\{cli_fish_candidate(sub.name)}'"
    lines.push(
      match sub.description {
        Some(d) if !d.is_empty() => "\{line} -d '\{cli_escape_fish(d)}'"
        _ => line
      },
    )
  }
  for flag in descriptor.flags {
    let dedup = if flag.repeatable {
      ""
    } else if cli_flag_takes_separate_value(flag) {
      cli_fish_value_flag_dedup(flag)
    } else {
      cli_fish_contains_opt(flag)
    }
    let parts = [condition, dedup].filter(p => !p.is_empty())
    let flag_condition = cli_join_words(parts[:], "; and ")
    let prefix = if flag_condition.is_empty() {
      base
    } else {
      "\{base} -n '\{flag_condition}'"
    }
    lines.push("\{prefix} \{cli_join_words(cli_fish_flag_args(flag)[:], " ")}")
    if cli_flag_negation(flag) is Some(neg) {
      let line = "\{prefix} -l \{cli_fish_word(neg)}"
      lines.push(
        match flag.description {
          Some(d) if !d.is_empty() =>
            "\{line} -d '\{cli_escape_fish("Disable " + flag.name)}'"
          _ => line
        },
      )
    }
  }
  if !descriptor.flags.is_empty() {
    let not_dash = "not string match -q -- \"-*\" (commandline -ct)"
    let bare_base = if condition.is_empty() {
      not_dash
    } else {
      "\{condition}; and \{not_dash}"
    }
    for flag in descriptor.flags {
      let bare_condition = if flag.repeatable {
        bare_base
      } else {
        "\{bare_base}; and \{cli_fish_contains_opt(flag)}"
      }
      let described = (line : String, text : String) => {
        match flag.description {
          Some(d) if !d.is_empty() => "\{line} -d '\{cli_escape_fish(text)}'"
          _ => line
        }
      }
      let line = "\{base} -n '\{bare_condition}' -f -a '\{cli_fish_candidate("--" + flag.name)}'"
      lines.push(described(line, flag.description.unwrap_or("")))
      if cli_flag_negation(flag) is Some(neg) {
        let neg_line = "\{base} -n '\{bare_condition}' -f -a '\{cli_fish_candidate("--" + neg)}'"
        lines.push(described(neg_line, "Disable " + flag.name))
      }
    }
  }
  for arg in descriptor.arguments {
    if cli_fish_value_args(arg.value_type, false) is Some(v) {
      let line = "\{with_condition} \{v}"
      lines.push(
        match arg.description {
          Some(d) if !d.is_empty() => "\{line} -d '\{cli_escape_fish(d)}'"
          _ => line
        },
      )
    }
  }
  for sub in descriptor.subcommands {
    cli_generate_fish_rec(exe, sub, [..parent_path, sub.name][:], lines)
  }
}

///|
fn cli_generate_fish(name : String, descriptor : CommandDescriptor) -> String {
  let comment = cli_one_line(name)
  let lines : Array[String] = [
    "###-begin-\{comment}-completions-###",
    "#",
    "# Static completion script for Fish",
    "#",
    "# Installation:",
    "#   \{comment} --completions fish > ~/.config/fish/completions/\{comment}.fish",
    "#",
    "",
  ]
  let exe = if cli_is_shell_word(name) {
    name
  } else {
    // Fish allows a line break inside single quotes; keep the name exact.
    "'\{name.replace_all(old="\\", new="\\\\").replace_all(old="'", new="\\'")}'"
  }
  cli_generate_fish_rec(exe, descriptor, [], lines)
  lines.push("")
  lines.push("###-end-\{comment}-completions-###")
  cli_join_words(lines[:], "\n")
}

// ---------------------------------------------------------------------------
// PowerShell (Effect internal/completions/powershell.ts)
// ---------------------------------------------------------------------------

///|
let cli_ps_completer : String =
  #|  param($wordToComplete, $commandAst, $cursorPosition)
  #|
  #|  $spec = @DATA@
  #|  $results = [System.Collections.Generic.List[System.Management.Automation.CompletionResult]]::new()
  #|  $booleanLiterals = @('true', 'yes', 'on', '1', 'y', 'false', 'no', 'off', '0', 'n')
  #|
  #|  $index = {
  #|    param($context)
  #|    $lookup = [hashtable]::new([System.StringComparer]::Ordinal)
  #|    foreach ($flag in $context.flags) {
  #|      foreach ($form in $flag.forms) { $lookup[$form] = $flag }
  #|    }
  #|    $lookup
  #|  }
  #|
  #|  $add = {
  #|    param([string]$value, [string]$type, $tooltip, [string]$typed, [string]$textPrefix)
  #|    if (-not $value.StartsWith($typed, [System.StringComparison]::OrdinalIgnoreCase)) { return }
  #|    $text = $value
  #|    if ($value -notmatch '^[\w./:%+=\\-]+$') { $text = "'" + ($value -replace "['\u2018-\u201b]", '$0$0') + "'" }
  #|    $text = $textPrefix + $text
  #|    $label = $value
  #|    if (-not $label) { $label = $text }
  #|    if (-not $tooltip) { $tooltip = $label }
  #|    $results.Add([System.Management.Automation.CompletionResult]::new($text, $label, $type, $tooltip))
  #|  }
  #|
  #|  $addValues = {
  #|    param($entry, [string]$typed, [string]$textPrefix)
  #|    foreach ($value in $entry.values) {
  #|      if ($textPrefix -eq '' -and (& $optionLike $value)) { continue }
  #|      & $add $value 'ParameterValue' $entry.description $typed $textPrefix
  #|    }
  #|    if ($entry.pathType) {
  #|      foreach ($file in [System.Management.Automation.CompletionCompleters]::CompleteFilename($typed)) {
  #|        if ($entry.pathType -eq 'directory' -and $file.ResultType -ne 'ProviderContainer') { continue }
  #|        $results.Add([System.Management.Automation.CompletionResult]::new($textPrefix + $file.CompletionText, $file.ListItemText, $file.ResultType, $file.ToolTip))
  #|      }
  #|    }
  #|  }
  #|
  #|  $addFlags = {
  #|    param([string]$typed)
  #|    foreach ($flag in $context.flags) {
  #|      if (-not $flag.repeatable -and $used.ContainsKey($flag.name)) { continue }
  #|      foreach ($form in $flag.forms) {
  #|        & $add $form 'ParameterName' $flag.description $typed ''
  #|      }
  #|      if ($flag.negation) {
  #|        $tooltip = $null
  #|        if ($flag.description) { $tooltip = 'Disable ' + $flag.name }
  #|        & $add $flag.negation 'ParameterName' $tooltip $typed ''
  #|      }
  #|    }
  #|  }
  #|
  #|  # As in the CLI lexer, nothing after '--' is an option, and negative numbers
  #|  # and a lone '-' are values.
  #|  $optionLike = {
  #|    param([string]$word)
  #|    -not $endOfOptions -and $word -match '^-.' -and $word -notmatch '^-(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$'
  #|  }
  #|
  #|  # A typed value that has no candidates completes to itself, so the engine
  #|  # does not fall back to listing files.
  #|  $keepTyped = {
  #|    if ($results.Count -eq 0 -and $current) {
  #|      $results.Add([System.Management.Automation.CompletionResult]::new($current, $current, 'ParameterValue', $current))
  #|    }
  #|  }
  #|
  #|  $path = ''
  #|  $context = $spec[$path]
  #|  $lookup = & $index $context
  #|  $used = [hashtable]::new([System.StringComparer]::Ordinal)
  #|  $pending = $null
  #|  $endOfOptions = $false
  #|  $position = 0
  #|
  #|  # The engine strips the quotes from a quoted word.
  #|  $typed = [string]$wordToComplete
  #|  if ($typed -match '^([''"])(.*?)\1?$') { $typed = $Matches[2] }
  #|  $current = $null
  #|
  #|  $elements = $commandAst.CommandElements
  #|  for ($i = 1; $i -lt $elements.Count; $i++) {
  #|    $element = $elements[$i]
  #|    $word = $element.Extent.Text
  #|    if ($element -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $word = $element.Value }
  #|    if ($element.Extent.EndOffset -ge $cursorPosition) {
  #|      if ($element -is [System.Management.Automation.Language.ConstantExpressionAst] -and $element.Extent.StartOffset -le $cursorPosition) {
  #|        $current = $element.Extent.Text
  #|        if ($element.Extent.EndOffset -eq $cursorPosition) { $typed = $word }
  #|      }
  #|      break
  #|    }
  #|
  #|    # A flag takes the next word as its value unless it is an option or '--';
  #|    # a boolean flag only takes a boolean literal.
  #|    $isOption = & $optionLike $word
  #|    if ($null -ne $pending) {
  #|      $flag = $pending
  #|      $pending = $null
  #|      if ($flag.takesValue) {
  #|        if (-not $isOption) { continue }
  #|      } elseif ($booleanLiterals -ccontains $word) { continue }
  #|    }
  #|    if ($endOfOptions) { $position++; continue }
  #|    if ($word -ceq '--') { $endOfOptions = $true; continue }
  #|
  #|    if ($isOption) {
  #|      $hasValue = $word.Contains('=')
  #|      if ($hasValue) {
  #|        $forms = @($word.Substring(0, $word.IndexOf('=')))
  #|      } elseif ($word.StartsWith('--')) {
  #|        $forms = @($word)
  #|      } else {
  #|        $forms = @(foreach ($char in $word.Substring(1).ToCharArray()) { '-' + $char })
  #|      }
  #|      foreach ($form in $forms) {
  #|        $pending = $null
  #|        $flag = $lookup[$form]
  #|        # As in the CLI parser, a negation wins over an alias but not over a
  #|        # canonical name.
  #|        if ($null -eq $flag -or $form -cne ('--' + $flag.name)) {
  #|          $negated = $null
  #|          foreach ($candidate in $context.flags) {
  #|            if ($candidate.negation -ceq $form) { $negated = $candidate }
  #|          }
  #|          if ($null -ne $negated) {
  #|            $used[$negated.name] = $true
  #|            continue
  #|          }
  #|        }
  #|        if ($null -eq $flag) { continue }
  #|        $used[$flag.name] = $true
  #|        # A flag with an optional value only takes a value attached with '='.
  #|        if (-not $hasValue -and -not $flag.optionalValue) { $pending = $flag }
  #|      }
  #|      continue
  #|    }
  #|
  #|    if ($position -eq 0 -and $context.subcommands.name -ccontains $word) {
  #|      if ($path) { $path = $path + ' ' + $word } else { $path = $word }
  #|      $context = $spec[$path]
  #|      $lookup = & $index $context
  #|      $used = [hashtable]::new([System.StringComparer]::Ordinal)
  #|      continue
  #|    }
  #|    $position++
  #|  }
  #|
  #|  $typedIsOption = & $optionLike $typed
  #|  if ($null -ne $pending -and $pending.takesValue -and -not $typedIsOption) {
  #|    & $addValues $pending $typed ''
  #|    & $keepTyped
  #|    return $results
  #|  }
  #|
  #|  if ($typedIsOption) {
  #|    if ($typed -match '^(-[^=]+)=(.*)$') {
  #|      $form = $Matches[1]
  #|      $flag = $lookup[$form]
  #|      if ($null -ne $flag -and $flag.takesValue) {
  #|        & $addValues $flag $Matches[2] ($form + '=')
  #|        & $keepTyped
  #|      }
  #|    } else {
  #|      & $addFlags $typed
  #|    }
  #|    return $results
  #|  }
  #|
  #|  if (-not $endOfOptions -and $position -eq 0) {
  #|    foreach ($sub in $context.subcommands) {
  #|      & $add $sub.name 'Command' $sub.description $typed ''
  #|    }
  #|  }
  #|
  #|  $arguments = $context.arguments
  #|  if ($position -lt $arguments.Count) {
  #|    & $addValues $arguments[$position] $typed ''
  #|  } elseif ($arguments.Count -gt 0 -and $arguments[-1].variadic) {
  #|    & $addValues $arguments[-1] $typed ''
  #|  }
  #|
  #|  if (-not $endOfOptions) {
  #|    & $addFlags $typed
  #|  }
  #|  return $results

///|
fn cli_hex_upper_4(code : Int32) -> String {
  let digits = "0123456789ABCDEF"
  let sb = StringBuilder()
  for shift in [12, 8, 4, 0] {
    sb.write_char(digits[(code >> shift) & 0xF].unsafe_to_char())
  }
  sb.to_string()
}

///|
/// Quote for PowerShell, encoding non-ASCII and control UTF-16 code units as
/// `[char]0xXXXX` (Windows PowerShell 5.1 may misread BOM-less UTF-8).
fn cli_quote_ps(s : String) -> String {
  let parts : Array[String] = []
  let literal = StringBuilder()
  for i in 0..<s.length() {
    let code = s.unsafe_get(i).to_int()
    if code >= 0x20 && code < 0x80 {
      if code == 0x27 {
        literal.write_string("''")
      } else {
        literal.write_char(code.unsafe_to_char())
      }
      continue
    }
    let text = literal.to_string()
    if text != "" || parts.is_empty() {
      parts.push("'\{text}'")
    }
    literal.reset()
    parts.push("[char]0x\{cli_hex_upper_4(code)}")
  }
  let text = literal.to_string()
  if text != "" || parts.is_empty() {
    parts.push("'\{text}'")
  }
  if parts.length() == 1 {
    parts[0]
  } else {
    "(\{cli_join_words(parts[:], " + ")})"
  }
}

///|
fn cli_ps_array(items : ArrayView[String]) -> String {
  "@(\{cli_join_words(items.map(cli_quote_ps)[:], ", ")})"
}

///|
fn cli_ps_optional(s : String?) -> String {
  match s {
    Some(v) if !v.is_empty() => cli_quote_ps(v)
    _ => "$null"
  }
}

///|
fn cli_ps_value_fields(value_type : CompletionValueType) -> String {
  let values = match value_type {
    Choice(vs) => vs
    _ => []
  }
  let path_type = match value_type {
    Path(File) => cli_quote_ps("file")
    Path(Directory) => cli_quote_ps("directory")
    Path(Either) => cli_quote_ps("either")
    _ => "$null"
  }
  "values = \{cli_ps_array(values[:])}; pathType = \{path_type}"
}

///|
fn cli_ps_bool(b : Bool) -> String {
  if b {
    "$true"
  } else {
    "$false"
  }
}

///|
fn cli_ps_flag_entry(flag : FlagDescriptor) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "@{ name = \{cli_quote_ps(flag.name)}; forms = \{cli_ps_array(cli_flag_forms(flag)[:])}; ",
  )
  sb.write_string(
    "takesValue = \{cli_ps_bool(!(flag.value_type is Boolean))}; ",
  )
  if cli_flag_negation(flag) is Some(neg) {
    sb.write_string("negation = \{cli_quote_ps("--" + neg)}; ")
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
  "@{ name = \{cli_quote_ps(arg.name)}; variadic = \{cli_ps_bool(arg.variadic)}; \{cli_ps_value_fields(arg.value_type)}; description = \{cli_ps_optional(arg.description)} }"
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
  for entry in entries {
    lines.push("    \{entry}")
  }
  lines.push("  )")
}

///|
fn cli_generate_ps_contexts(
  data_name : String,
  descriptor : CommandDescriptor,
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
  let subs = descriptor.subcommands.map(sub => {
    "@{ name = \{cli_quote_ps(sub.name)}; description = \{cli_ps_optional(sub.description)} }"
  })
  cli_ps_push_list(lines, "subcommands", subs[:])
  cli_ps_push_list(lines, "flags", descriptor.flags.map(cli_ps_flag_entry)[:])
  cli_ps_push_list(
    lines,
    "arguments",
    descriptor.arguments.map(cli_ps_arg_entry)[:],
  )
  lines.push("}")
  for sub in descriptor.subcommands {
    cli_generate_ps_contexts(data_name, sub, [..path, sub.name][:], lines, seen)
  }
}

///|
fn cli_generate_powershell(
  name : String,
  descriptor : CommandDescriptor,
) -> String {
  let data_name = "$global:_\{cli_sanitize_ident(name)}_Completions"
  let comment = cli_one_line(name)
  let lines : Array[String] = [
    "###-begin-\{comment}-completions-###",
    "#",
    "# Static completion script for PowerShell",
    "#",
    "# Installation:",
    "#   \{comment} --completions powershell > \{comment}-completion.ps1",
    "#   then add this line to your $PROFILE (use the full path to the file):",
    "#   . <PATH>\\\{comment}-completion.ps1",
    "#",
    "",
    "\{data_name} = [hashtable]::new([System.StringComparer]::Ordinal)",
  ]
  cli_generate_ps_contexts(data_name, descriptor, [], lines, Map([]))
  lines.push("")
  lines.push(
    "Register-ArgumentCompleter -Native -CommandName \{cli_quote_ps(name)} -ScriptBlock {",
  )
  lines.push(cli_ps_completer.replace_all(old="@DATA@", new=data_name))
  lines.push("}")
  lines.push("")
  lines.push("###-end-\{comment}-completions-###")
  cli_join_words(lines[:], "\n")
}

///|
/// Generate a static, self-contained completion script for `shell` from
/// `descriptor`, byte-for-byte as Effect's generators do; names containing
/// shell-active characters are additionally quoted (Effect `Completions.generate`).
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
