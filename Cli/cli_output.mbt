/// - **Overlay**: higher-order — Effect-v4 `CliOutput` formatter, presenter, terminal display width measurement, and help/error rendering.

///|
/// Controls how inherited or global flags are displayed in rendered help output.
#derive(Eq, @debug.Debug)
pub(all) enum FlagDisplayMode {
  Full
  Summary
  Hidden
}

///|
/// Why help documentation is being presented.
#derive(Eq, @debug.Debug)
pub(all) enum HelpReason {
  Requested
  Implicit
}

///|
/// Output events produced by the CLI runner and handled by a `Presenter` (Effect `CliOutput.Presenter.Event`).
pub(all) enum PresenterEvent {
  Help(reason~ : HelpReason, command_path~ : Array[String], help_doc~ : HelpDoc)
  InvalidInvocation(
    command_path~ : Array[String],
    help_doc~ : HelpDoc,
    errors~ : Array[CliError],
  )
  Version(name~ : String, version~ : String)
}

///|
/// Service interface for formatting help documents, errors, and version strings (Effect `CliOutput.Formatter`).
pub(all) struct Formatter {
  format_help_doc : (HelpDoc) -> String
  format_cli_error : (CliError) -> String
  format_error : (CliError) -> String
  format_version : (String, String) -> String
  format_errors : (ArrayView[CliError]) -> String
}

///|
/// Service interface deciding where built-in help, version, and invalid-invocation output is written (Effect `CliOutput.Presenter`).
pub(all) struct Presenter {
  present : async (PresenterEvent, @Layer.Context) -> Unit noraise
}

///|
/// Bundled CLI output configuration pairing a `Formatter` and `Presenter` (Effect `CliOutput`).
pub(all) struct CliOutput {
  formatter : Formatter
  presenter : Presenter
}

///|
/// Construct a `CliOutput` bundle from optional custom `formatter` and `presenter`.
pub fn CliOutput::make(
  formatter~ : Formatter = CliOutput::default_formatter(),
  presenter~ : Presenter = CliOutput::default_presenter(),
) -> CliOutput {
  { formatter, presenter, }
}

///|
let cli_formatter_tag : @Layer.ServiceTag[Formatter] = @Layer.ServiceTag::new(
  "Cli.CliOutput.Formatter",
)

///|
let cli_presenter_tag : @Layer.ServiceTag[Presenter] = @Layer.ServiceTag::new(
  "Cli.CliOutput.Presenter",
)

///|
/// The `@Layer.ServiceTag` for `Formatter`.
pub fn CliOutput::formatter_tag() -> @Layer.ServiceTag[Formatter] {
  cli_formatter_tag
}

///|
/// The `@Layer.ServiceTag` for `Presenter`.
pub fn CliOutput::presenter_tag() -> @Layer.ServiceTag[Presenter] {
  cli_presenter_tag
}

///|
/// Create a `@Layer.Layer` providing a custom `Formatter` (Effect `CliOutput.layer`).
pub fn[E] CliOutput::layer(formatter : Formatter) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(cli_formatter_tag, formatter)
}

///|
/// Create a `@Layer.Layer` providing a custom `Presenter` (Effect `CliOutput.layerPresenter`).
pub fn[E] CliOutput::layer_presenter(presenter : Presenter) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(cli_presenter_tag, presenter)
}

///|
fn cli_hex_digit(n : Int32) -> Char {
  if n < 10 {
    Int32::unsafe_to_char(48 + n)
  } else {
    Int32::unsafe_to_char(97 + (n - 10))
  }
}

///|
fn cli_escape_control_chars(text : String) -> String {
  let sb = StringBuilder()
  for c in text {
    let code = c.to_int()
    if (code >= 0 && code <= 8) ||
      code == 11 ||
      code == 12 ||
      (code >= 14 && code <= 31) ||
      code == 127 {
      sb.write_string("\\x")
      sb.write_char(cli_hex_digit((code >> 4) & 0xF))
      sb.write_char(cli_hex_digit(code & 0xF))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn cli_strip_ansi(text : StringView) -> String {
  let chars : Array[Char] = []
  for c in text {
    chars.push(c)
  }
  let sb = StringBuilder()
  let mut i = 0
  let n = chars.length()
  while i < n {
    if chars[i].to_int() == 0x1B && i + 1 < n && chars[i + 1] == '[' {
      i += 2
      while i < n && chars[i] != 'm' {
        i += 1
      }
      if i < n && chars[i] == 'm' {
        i += 1
      }
    } else {
      sb.write_char(chars[i])
      i += 1
    }
  }
  sb.to_string()
}

///|
fn cli_is_zero_width(cp : Int32) -> Bool {
  (cp >= 0x0000 && cp <= 0x001F) ||
  (cp >= 0x007F && cp <= 0x009F) ||
  (cp >= 0x0300 && cp <= 0x036F) ||
  (cp >= 0x1AB0 && cp <= 0x1AFF) ||
  (cp >= 0x1DC0 && cp <= 0x1DFF) ||
  (cp >= 0x20D0 && cp <= 0x20FF) ||
  (cp >= 0xFE20 && cp <= 0xFE2F) ||
  cp == 0x200B ||
  cp == 0x200C ||
  cp == 0x200D ||
  cp == 0xFE0E ||
  cp == 0xFE0F ||
  cp == 0xFEFF
}

///|
fn cli_is_full_width(cp : Int32) -> Bool {
  if cp < 0x1100 {
    return false
  }
  cp <= 0x115F ||
  cp == 0x2329 ||
  cp == 0x232A ||
  (cp >= 0x2E80 && cp <= 0x303E) ||
  (cp >= 0x3040 && cp <= 0xA4CF) ||
  (cp >= 0xAC00 && cp <= 0xD7A3) ||
  (cp >= 0xF900 && cp <= 0xFAFF) ||
  (cp >= 0xFE10 && cp <= 0xFE19) ||
  (cp >= 0xFE30 && cp <= 0xFE6F) ||
  (cp >= 0xFF00 && cp <= 0xFF60) ||
  (cp >= 0xFFE0 && cp <= 0xFFE6) ||
  (cp >= 0x1B000 && cp <= 0x1B2FF) ||
  (cp >= 0x1F200 && cp <= 0x1F251) ||
  (cp >= 0x1F300 && cp <= 0x1FAFF) ||
  (cp >= 0x20000 && cp <= 0x3FFFD)
}

///|
/// Whether cp is an emoji skin-tone modifier (U+1F3FB..U+1F3FF).
fn cli_is_emoji_modifier(cp : Int32) -> Bool {
  cp >= 0x1F3FB && cp <= 0x1F3FF
}

///|
/// Measure the number of terminal cells text occupies after stripping ANSI SGR codes (Effect CliOutput.displayWidth).
///
/// Like Effect, the text is split into grapheme clusters (skin-tone modifiers,
/// variation selectors, combining marks and ZWJ-joined emoji stay with their
/// base), and each cluster counts as 0, 1 or 2 cells.
pub fn CliOutput::display_width(text : StringView) -> Int32 {
  let plain = cli_strip_ansi(text)
  let chars : Array[Char] = []
  for c in plain {
    chars.push(c)
  }
  let mut width : Int32 = 0
  let mut i = 0
  let n = chars.length()
  while i < n {
    let cp = chars[i].to_int()
    // Collect one grapheme cluster [i, j).
    let mut j = i + 1
    let mut joined = false
    let mut emoji_seq = false
    while j < n {
      let next_cp = chars[j].to_int()
      if next_cp == 0xFE0F || next_cp == 0x20E3 {
        emoji_seq = true
        j += 1
      } else if next_cp == 0x200D {
        joined = true
        j += 1
      } else if cli_is_zero_width(next_cp) || cli_is_emoji_modifier(next_cp) {
        j += 1
      } else if joined {
        joined = false
        j += 1
      } else {
        break
      }
    }
    if cli_is_zero_width(cp) {
      // A cluster made only of zero-width code points.
    } else if emoji_seq || cli_is_full_width(cp) {
      width += 2
    } else {
      width += 1
    }
    i = j
  }
  width
}

///|
fn cli_pad_right(text : String, target_width : Int32) -> String {
  let w = CliOutput::display_width(text[:])
  if w >= target_width {
    return text
  }
  let sb = StringBuilder()
  sb.write_string(text)
  let mut pad = target_width - w
  while pad > 0 {
    sb.write_char(' ')
    pad -= 1
  }
  sb.to_string()
}

///|
priv struct CliStyle {
  bold : (String) -> String
  dim : (String) -> String
  cyan : (String) -> String
  green : (String) -> String
}

///|
fn cli_make_style(use_color : Bool) -> CliStyle {
  if use_color {
    {
      bold: s => "\u{001b}[1m\{s}\u{001b}[0m",
      dim: s => "\u{001b}[2m\{s}\u{001b}[0m",
      cyan: s => "\u{001b}[36m\{s}\u{001b}[0m",
      green: s => "\u{001b}[32m\{s}\u{001b}[0m",
    }
  } else {
    { bold: s => s, dim: s => s, cyan: s => s, green: s => s, }
  }
}

///|
/// One row of a two-column help table.
priv struct CliHelpRow {
  left : String
  right : String
}

///|
/// Render aligned rows: the right column starts at the widest left cell plus
/// four (capped at `width_cap`), and a left cell wider than the column
/// keeps one space before its description (Effect `renderTable`).
fn cli_render_help_table(
  rows : ArrayView[CliHelpRow],
  width_cap? : Int32,
) -> String {
  let mut max_column = 0
  for row in rows {
    let w = CliOutput::display_width(row.left[:])
    if w > max_column {
      max_column = w
    }
  }
  max_column = max_column + 4
  let col = match width_cap {
    Some(cap) if cap < max_column => cap
    _ => max_column
  }
  let lines : Array[String] = []
  for row in rows {
    let w = CliOutput::display_width(row.left[:])
    let target = if col > w + 1 { col } else { w + 1 }
    lines.push("  " + cli_pad_right(row.left, target) + row.right)
  }
  cli_join_words(lines[:], "\n")
}

///|
fn cli_subcommand_label(sub : SubcommandDoc) -> String {
  match sub.alias_name {
    Some(al) if !al.is_empty() => "\{sub.name}, \{al}"
    _ => sub.name
  }
}

///|
fn cli_help_flag_rows(
  flags : ArrayView[FlagDoc],
  style : CliStyle,
) -> Array[CliHelpRow] {
  flags
  .iter()
  .map(flag => {
    let names = ["--\{flag.name}"]
    for a in flag.aliases {
      names.push(a)
    }
    let colored = names.map(n => (style.green)(n))
    let type_part = if flag.value_type != "boolean" {
      " " + (style.dim)(flag.value_type)
    } else {
      ""
    }
    {
      left: cli_join_words(colored[:], ", ") + type_part,
      right: flag.description.unwrap_or(""),
    }
  })
  .collect()
}

///|
/// Render a `HelpDoc` exactly as Effect's default formatter does
/// (`formatHelpDocImpl`): DESCRIPTION, USAGE, ARGUMENTS, FLAGS, INHERITED
/// FLAGS, GLOBAL FLAGS (or a one-line pointer in summary mode), SUBCOMMANDS
/// and grouped subcommands, then EXAMPLES.
fn cli_format_help_doc_impl(
  doc : HelpDoc,
  use_color : Bool,
  inherited_mode : FlagDisplayMode,
  global_mode : FlagDisplayMode,
) -> String {
  let style = cli_make_style(use_color)
  let sections : Array[String] = []
  if !doc.description.is_empty() {
    sections.push((style.bold)("DESCRIPTION"))
    sections.push("  \{doc.description}")
    sections.push("")
  }
  sections.push((style.bold)("USAGE"))
  sections.push("  \{(style.cyan)(doc.usage)}")
  sections.push("")
  if !doc.args.is_empty() {
    sections.push((style.bold)("ARGUMENTS"))
    let rows = doc.args.map(arg => {
      let name = if arg.variadic { arg.name + "..." } else { arg.name }
      let optional_suffix = if arg.required {
        ""
      } else {
        (style.dim)(" (optional)")
      }
      {
        left: "\{(style.green)(name)} \{(style.dim)(arg.value_type)}",
        right: arg.description.unwrap_or("") + optional_suffix,
      }
    })
    sections.push(cli_render_help_table(rows[:], width_cap=25))
    sections.push("")
  }
  fn render_flags(title : String, flags : ArrayView[FlagDoc]) {
    sections.push((style.bold)(title))
    sections.push(cli_render_help_table(cli_help_flag_rows(flags, style)[:]))
    sections.push("")
  }

  let summaries : Array[String] = []
  fn render_flag_section(
    title : String,
    flags : ArrayView[FlagDoc],
    mode : FlagDisplayMode,
    summary_path : Array[String]?,
  ) {
    if flags.is_empty() || mode == Hidden {
      return
    }
    match (mode, summary_path) {
      (Summary, Some(path)) if !path.is_empty() =>
        summaries.push(
          "Run '\{cli_join_words(path[:], " ")} --help' for \{cli_to_lower_ascii(title)}",
        )
      _ => render_flags(title, flags)
    }
  }

  if !doc.flags.is_empty() {
    render_flags("FLAGS", doc.flags[:])
  }
  let command_path = doc.command_path
  let parent_path = command_path.map(p => p[:p.length() - 1].to_owned())
  render_flag_section(
    "INHERITED FLAGS",
    doc.inherited_flags[:],
    inherited_mode,
    parent_path,
  )
  // Keep globals discoverable on their declaring command, even in "none" mode.
  let global_scope = match doc.global_flags_scope {
    Some(scope) => Some(scope)
    None =>
      command_path.map(p => {
        p[:if p.length() < 1 { p.length() } else { 1 }].to_owned()
      })
  }
  let declares_global_flags = match (command_path, global_scope) {
    (None, _) => true
    (Some(p), Some(scope)) => scope.length() == p.length()
    (Some(_), None) => false
  }
  render_flag_section(
    "GLOBAL FLAGS",
    doc.global_flags[:],
    if declares_global_flags {
      Full
    } else {
      global_mode
    },
    global_scope,
  )
  if !summaries.is_empty() {
    for s in summaries {
      sections.push(s)
    }
    sections.push("")
  }
  let groups = doc.subcommands.filter(g => !g.commands.is_empty())
  if !groups.is_empty() {
    let ungrouped = groups.iter().find_first(g => g.group is None)
    if ungrouped is Some(g) {
      sections.push((style.bold)("SUBCOMMANDS"))
      let rows = g.commands.map(sub => {
        left: (style.cyan)(cli_subcommand_label(sub)),
        right: sub.short_description.unwrap_or(sub.description),
      })
      sections.push(cli_render_help_table(rows[:], width_cap=20))
      if groups.length() > 1 {
        sections.push("")
      }
    }
    for group in groups {
      guard group.group is Some(name) else { continue }
      sections.push((style.bold)("\{name}:"))
      let rows = group.commands.map(sub => {
        left: (style.cyan)(cli_subcommand_label(sub)),
        right: sub.short_description.unwrap_or(sub.description),
      })
      sections.push(cli_render_help_table(rows[:], width_cap=20))
      sections.push("")
    }
  }
  if !doc.examples.is_empty() {
    sections.push((style.bold)("EXAMPLES"))
    let mut first = true
    let mut previous_had_description = false
    for example in doc.examples {
      let description = match example.description {
        Some(d) if !d.is_empty() => Some(d)
        _ => None
      }
      match description {
        Some(d) => {
          if !first {
            sections.push("")
          }
          sections.push("  \{(style.dim)("# " + d)}")
        }
        None => if previous_had_description { sections.push("") }
      }
      sections.push("  \{(style.cyan)(example.command)}")
      first = false
      previous_had_description = description is Some(_)
    }
    sections.push("")
  }
  if sections.last() is Some("") {
    ignore(sections.pop())
  }
  cli_join_words(sections[:], "\n")
}

///|
/// Create the default `Formatter` with configurable color and flag display modes (Effect `CliOutput.defaultFormatter`).
pub fn CliOutput::default_formatter(
  colors~ : Bool = false,
  inherited_flags~ : FlagDisplayMode = Full,
  global_flags~ : FlagDisplayMode = Full,
) -> Formatter {
  let style = cli_make_style(colors)
  let reset = if colors { "\u{001b}[0m" } else { "" }
  let red = if colors { "\u{001b}[31m" } else { "" }
  let bold = if colors { "\u{001b}[1m" } else { "" }
  {
    format_help_doc: doc => {
      cli_format_help_doc_impl(doc, colors, inherited_flags, global_flags)
    },
    format_cli_error: err => cli_escape_control_chars(err.message()),
    format_error: err => {
      "\n\{bold}\{red}ERROR\{reset}\n  \{cli_escape_control_chars(err.message())}\{reset}"
    },
    format_version: (name, version) => {
      "\{(style.bold)(name)} \{(style.dim)("v")}\{(style.bold)(version)}"
    },
    format_errors: errors => {
      if errors.is_empty() {
        return ""
      }
      if errors.length() == 1 {
        return "\n\{bold}\{red}ERROR\{reset}\n  \{cli_escape_control_chars(errors[0].message())}\{reset}"
      }
      let tag_order : Array[String] = []
      let grouped : Map[String, Array[CliError]] = Map([])
      for err in errors {
        let t = err.tag()
        match grouped.get(t) {
          Some(xs) => xs.push(err)
          None => {
            tag_order.push(t)
            grouped.set(t, [err])
          }
        }
      }
      let lines : Array[String] = ["\n\{bold}\{red}ERRORS\{reset}"]
      for t in tag_order {
        match grouped.get(t) {
          Some(xs) =>
            for err in xs {
              lines.push("  \{cli_escape_control_chars(err.message())}\{reset}")
            }
          None => ()
        }
      }
      cli_join_words(lines[:], "\n")
    },
  }
}

///|
async fn cli_write_out(ctx : @Layer.Context, text : String) -> Unit noraise {
  match ctx.get(@Platform.Stdio::tag()) {
    Some(stdio) => ignore(stdio.write_stdout("\{text}\n"[:]))
    None =>
      match ctx.get(@Platform.Terminal::tag()) {
        Some(term) => ignore(term.display("\{text}\n"[:]))
        None => println(text)
      }
  }
}

///|
/// Diagnostics go to standard error, as Effect's `Console.error`: the
/// context's `Stdio`, else the process's own stderr (never the terminal's
/// display or stdout, which belong to the program's normal output).
async fn cli_write_err(ctx : @Layer.Context, text : String) -> Unit noraise {
  let stdio = match ctx.get(@Platform.Stdio::tag()) {
    Some(s) => s
    None => @Platform.Stdio::live()
  }
  ignore(stdio.write_stderr("\{text}\n"[:]))
}

///|
fn cli_resolve_formatter(ctx : @Layer.Context) -> Formatter {
  match ctx.get(cli_formatter_tag) {
    Some(f) => f
    None => {
      let use_color = match ctx.get(terminal_capabilities_tag) {
        Some(caps) => caps.can_color
        None => false
      }
      CliOutput::default_formatter(colors=use_color)
    }
  }
}

///|
/// Default `Presenter` rendering events through the installed `Formatter` to `@Platform.Stdio`
/// (or `@Platform.Terminal` / stdout fallback) (Effect `CliOutput.defaultPresenter`).
pub fn CliOutput::default_presenter() -> Presenter {
  {
    present: (event, ctx) => {
      let formatter = cli_resolve_formatter(ctx)
      match event {
        Help(help_doc~, ..) =>
          cli_write_out(ctx, (formatter.format_help_doc)(help_doc))
        InvalidInvocation(help_doc~, errors~, ..) => {
          cli_write_out(ctx, (formatter.format_help_doc)(help_doc))
          cli_write_err(ctx, (formatter.format_errors)(errors[:]))
        }
        Version(name~, version~) =>
          cli_write_out(ctx, (formatter.format_version)(name, version))
      }
    },
  }
}
